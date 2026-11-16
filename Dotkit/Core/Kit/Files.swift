import Foundation
import UniformTypeIdentifiers

enum Look {
    /// The app's name. A working name: change it here and in the project's settings.
    static let name = "Dotkit"
    static let background: UInt32 = 0x060607
    static let panel: UInt32 = 0x0D0E10
    static let raised: UInt32 = 0x17181C
    static let bad: UInt32 = 0xE5534B
}

enum Bytes {
    /// A size the way Finder writes it: "2.4 MB".
    static func text(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: count)
    }
}

extension URL {
    /// The size of a file, or of everything inside a folder. Asked afresh every time: a URL remembers
    /// the sizes it has been asked for, and a file that has since been replaced would read wrong.
    var bytes: Int64 {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return 0 }
        func size(_ path: String) -> Int64 {
            ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        if !isFolder.boolValue { return size(path) }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(atPath: path)
        while walker?.nextObject() != nil {
            if walker?.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
                total += (walker?.fileAttributes?[.size] as? NSNumber)?.int64Value ?? 0
            }
        }
        return total
    }

    var isFolder: Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// A folder that Finder shows as one thing, such as an app.
    var isPackage: Bool {
        isFolder && kind?.conforms(to: .package) == true
    }

    /// The kind of file this is, going by its name. Some kinds are folders that Finder shows as one
    /// thing, such as a text document with pictures (.rtfd), and are only found when asked for as such.
    var kind: UTType? {
        let plain = UTType(filenameExtension: pathExtension)
        if let plain, !plain.isDynamic { return plain }
        if let bundle = UTType(filenameExtension: pathExtension, conformingTo: .package), !bundle.isDynamic { return bundle }
        return plain
    }

    /// Whether this file is one of `kinds`.
    func isOne(of kinds: [UTType]) -> Bool {
        if kinds.contains(.item) || kinds.contains(.data) { return true }
        guard let kind else { return false }
        return kinds.contains { kind.conforms(to: $0) }
    }
}

/// Moving things to the Trash, where they can be put back from. Every tool that bins something goes
/// through here, so that the checks can send their made-up files to a folder of their own and never
/// touch the real Trash.
enum Bin {
    /// Where things go instead of the Trash, when set. Only the checks set it.
    static var standIn: URL?

    /// Moves a file or folder to the Trash and says where it landed.
    @discardableResult
    static func move(_ url: URL) throws -> URL? {
        if let standIn {
            try FileManager.default.createDirectory(at: standIn, withIntermediateDirectories: true)
            let place = standIn.appendingPathComponent(UUID().uuidString + " " + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: place)
            return place
        }
        var landed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
        return landed as URL?
    }
}

enum FileList {
    /// The files to work on from what was dropped: files of the right kind, and those inside dropped
    /// folders, in a steady order. Hidden files and the insides of packages are left out.
    static func gather(_ dropped: [URL], kinds: [UTType]) -> [URL] {
        var found: [URL] = []
        for url in dropped {
            if url.isFolder, url.kind?.conforms(to: .package) != true {
                let walker = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                )
                var inside: [URL] = []
                while let file = walker?.nextObject() as? URL {
                    if !file.isFolder, file.isOne(of: kinds) { inside.append(file) }
                }
                found += inside.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            } else if url.isOne(of: kinds) {
                found.append(url)
            }
        }
        return found
    }
}
