import CryptoKit
import Foundation

/// Finds files that are the same, byte for byte.
enum Duplicates {
    /// Files with exactly the same contents.
    struct Match: Identifiable {
        let id = UUID()
        /// The size of each one.
        let bytes: Int64
        /// The copies, the one worth keeping first: the one nearest the top of the folders, then the oldest.
        let files: [URL]

        /// The space freed by removing all but one.
        var spare: Int64 { bytes * Int64(files.count - 1) }
    }

    /// Looks through `folders` and everything in them. Hidden files, empty files, links and the insides
    /// of packages (apps, photo libraries) are left out. Two names for one file (hard links) are not
    /// counted as copies. `progress` goes from 0 to 1.
    static func find(
        in folders: [URL], progress: (Double, String) -> Void = { _, _ in }, stopped: () -> Bool = { false }
    ) throws -> [Match] {
        struct Found {
            let url: URL
            let bytes: Int64
            let node: UInt64
            let made: Date
        }
        var bySize: [Int64: [Found]] = [:]
        var seen: Set<String> = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey, .isSymbolicLinkKey]
        var count = 0
        for folder in folders {
            let walker = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
            while let url = walker?.nextObject() as? URL {
                if stopped() { throw Stopped() }
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      values.isSymbolicLink != true, let size = values.fileSize, size > 0,
                      seen.insert(url.standardizedFileURL.path).inserted
                else { continue }
                let node = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                bySize[Int64(size), default: []].append(Found(url: url, bytes: Int64(size), node: node, made: values.creationDate ?? .distantPast))
                count += 1
                if count % 500 == 0 { progress(0, "\(count) files") }
            }
        }

        // Only files of the same size can be the same. One name per file on disk.
        var groups: [[Found]] = []
        for (_, files) in bySize where files.count > 1 {
            var nodes: Set<UInt64> = []
            let single = files.filter { $0.node == 0 || nodes.insert($0.node).inserted }
            if single.count > 1 { groups.append(single) }
        }
        let total = groups.reduce(0) { $0 + $1.count }
        var checked = 0
        var matches: [Match] = []
        for group in groups {
            // First the start of each file, which settles most of them quickly, then the whole file.
            var byStart: [String: [Found]] = [:]
            for file in group {
                if stopped() { throw Stopped() }
                if let digest = hash(file.url, limit: 64 * 1024) { byStart[digest, default: []].append(file) }
                checked += 1
                progress(Double(checked) / Double(max(total, 1)) * 0.5, "\(checked) of \(total)")
            }
            for (_, alike) in byStart where alike.count > 1 {
                var byAll: [String: [Found]] = [:]
                for file in alike {
                    if stopped() { throw Stopped() }
                    let digest = file.bytes <= 64 * 1024 ? "small" : hash(file.url, limit: nil)
                    if let digest { byAll[digest, default: []].append(file) }
                }
                for (_, same) in byAll where same.count > 1 {
                    let ordered = same.sorted {
                        let a = $0.url.pathComponents.count, b = $1.url.pathComponents.count
                        if a != b { return a < b }
                        if $0.made != $1.made { return $0.made < $1.made }
                        return $0.url.path < $1.url.path
                    }
                    matches.append(Match(bytes: ordered[0].bytes, files: ordered.map(\.url)))
                }
            }
            progress(0.5 + Double(checked) / Double(max(total, 1)) * 0.5, "\(checked) of \(total)")
        }
        progress(1, "")
        return matches.sorted { $0.spare != $1.spare ? $0.spare > $1.spare : $0.files[0].path < $1.files[0].path }
    }

    /// The SHA-256 of a file, or of its first `limit` bytes, read a piece at a time.
    private static func hash(_ url: URL, limit: Int?) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var left = limit ?? Int.max
        while left > 0 {
            guard let piece = try? handle.read(upToCount: min(left, 1 << 20)), !piece.isEmpty else { break }
            hasher.update(data: piece)
            left -= piece.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Moves files to the Trash, where they can be put back from. Returns how many could not be moved.
    static func trash(_ files: [URL]) -> Int {
        files.reduce(0) { failed, file in
            ((try? FileManager.default.trashItem(at: file, resultingItemURL: nil)) != nil) ? failed : failed + 1
        }
    }
}
