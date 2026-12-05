import Foundation
import UniformTypeIdentifiers

/// Opens archives, each into a new folder of its own. Nothing is ever written outside that folder.
struct Unzip: EachFileTool {
    let info = ToolInfo(
        id: "unzip", name: "Unzip", summary: "Open zip, rar, 7z, tar and other archives.",
        group: .files, symbol: "arrow.up.bin",
        words: ["extract", "unpack", "expand", "decompress", "untar", "unrar", "archive", "tgz", "gz", "gunzip", "iso"]
    )
    let accepts: [UTType] = Unzip.endings.compactMap { UTType(filenameExtension: $0) }
    let verb = "Unzip"
    /// Mostly reading and writing the disk.
    let lanes = 4
    let doing = "Unzipping"

    /// The endings of the archives that bsdtar on this Mac is known to open. A tar squeezed with
    /// gzip, bzip2, xz and the like goes by its last ending, as in "notes.tar.gz".
    static let endings = [
        "zip", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "tzst", "lz4", "lzma", "lz", "Z", "7z", "cpio", "cpgz",
        "xar", "iso", "rar",
    ]

    /// Endings that may also be one file squeezed by itself, with no archive inside, such as
    /// "notes.txt.gz". bsdtar will not open those; gunzip on this Mac reads all four.
    static let singles: Set<String> = ["gz", "bz2", "xz", "z"]

    func make(_ input: URL, _ job: Job) throws -> Output {
        var name = input.deletingPathExtension().lastPathComponent
        for inner in [".tar", ".cpio"] where name.lowercased().hasSuffix(inner) && name.count > inner.count {
            name = String(name.dropLast(inner.count))
        }
        let folder = job.newFolder(name)
        do {
            // bsdtar leaves out anything that would land outside the folder it is given: names
            // that climb out with "..", and names that pass through a link. The folders of spare
            // parts that a Mac's own archives carry are left out too. The password stops it from
            // asking for one at a terminal, which nobody would see: a locked archive just fails.
            let ended = try Program.run(
                "/usr/bin/bsdtar", ["-x", "-f", input.path, "-C", folder.path, "--exclude", "__MACOSX", "--passphrase", "no password"],
                job: job
            )
            if ended.status != 0, ended.complaint.contains("Unrecognized archive format"), Unzip.singles.contains(input.pathExtension.lowercased()) {
                _ = Unzip.settle(folder, from: input)
                try? FileManager.default.removeItem(at: folder)
                job.release(folder)
                return try single(input, job)
            }
            guard ended.status == 0 else { throw Problem(Unzip.reason(ended.complaint)) }
            let count = Unzip.settle(folder, from: input)
            guard count > 0 else { throw Problem("There is nothing inside this archive.") }
            return Output(source: input, file: folder, note: count == 1 ? "1 item" : "\(count) items")
        } catch {
            // What did come out is cleared away. Its folders are made changeable first, or they could not be.
            _ = Unzip.settle(folder, from: input)
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Opens one file that was squeezed by itself: "notes.txt.gz" becomes "notes.txt".
    private func single(_ input: URL, _ job: Job) throws -> Output {
        let inner = URL(fileURLWithPath: input.deletingPathExtension().lastPathComponent)
        let place = job.place(inner.deletingPathExtension().lastPathComponent, inner.pathExtension)
        do {
            let ended = try Program.run("/usr/bin/gunzip", ["-c", input.path], into: place, job: job)
            guard ended.status == 0 else { throw Problem("This file is damaged, or is not a kind that can be opened.") }
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        if let mark = try? input.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties {
            var values = URLResourceValues(), made = place
            values.quarantineProperties = mark
            try? made.setResourceValues(values)
        }
        return Output(source: input, file: place, note: Bytes.text(place.bytes))
    }

    /// Why an archive could not be opened, in plain words, going by what bsdtar complained of.
    private static func reason(_ complaint: String) -> String {
        if complaint.contains("'..'") || complaint.contains("through symlink") {
            return "This archive tries to put files outside its own folder, so it was not opened."
        }
        if complaint.localizedCaseInsensitiveContains("passphrase") || complaint.localizedCaseInsensitiveContains("encrypt") {
            return "This archive is locked with a password, so it cannot be opened here."
        }
        return "This archive is damaged, or is not a kind that can be opened."
    }

    /// Goes through what came out of an archive and counts it. On the way, every folder is made one
    /// its owner can change (an archive can hold folders that not even their owner may alter, and
    /// they could not be tidied away), and the mark macOS puts on a downloaded archive is passed on
    /// to all that was inside, so that an app from the internet is still checked before it first runs.
    private static func settle(_ folder: URL, from archive: URL) -> Int {
        let files = FileManager.default
        let mark = try? archive.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        var count = 0
        guard let walker = files.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return 0 }
        while var item = walker.nextObject() as? URL {
            count += 1
            let kind = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if kind?.isSymbolicLink == true { continue }
            if kind?.isDirectory == true, let mode = (try? files.attributesOfItem(atPath: item.path))?[.posixPermissions] as? Int, mode & 0o700 != 0o700 {
                try? files.setAttributes([.posixPermissions: mode | 0o700], ofItemAtPath: item.path)
            }
            if let mark {
                var values = URLResourceValues()
                values.quarantineProperties = mark
                try? item.setResourceValues(values)
            }
        }
        return count
    }
}
