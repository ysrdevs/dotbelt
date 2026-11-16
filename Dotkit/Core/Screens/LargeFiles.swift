import Foundation
import UniformTypeIdentifiers

/// Finds what takes up the most room in a folder.
enum LargeFiles {
    /// A file, a folder, or a package such as an app or a photo library, and the room it takes.
    struct Item: Identifiable, Hashable {
        enum Kind { case file, folder, package }

        let url: URL
        /// The room it takes on the disk, with everything inside it.
        var bytes: Int64
        let kind: Kind
        /// How many files are inside a folder or a package. 1 for a file.
        var files: Int

        var id: URL { url }
    }

    /// What was found in one folder.
    struct Found {
        let folder: URL
        /// The room everything in the folder takes on the disk.
        var total: Int64
        /// How many files there are in it, however deep.
        var files: Int
        /// What is directly inside the folder, biggest first.
        var items: [Item]
        /// The biggest files anywhere inside it, biggest first. A package counts as one file.
        var largest: [Item]
        /// Folders that could not be opened, and so are not counted.
        var skipped: Int

        /// The same, once `gone` has been taken away: out of both lists, and out of the totals of
        /// the folder it was in.
        func without(_ gone: Item) -> Found {
            var left = self
            let inside = gone.url.path + "/"
            left.items.removeAll { $0.url == gone.url }
            left.largest.removeAll { $0.url == gone.url || $0.url.path.hasPrefix(inside) }
            if let index = left.items.firstIndex(where: { gone.url.path.hasPrefix($0.url.path + "/") }) {
                left.items[index].bytes = max(left.items[index].bytes - gone.bytes, 0)
                left.items[index].files = max(left.items[index].files - gone.files, 0)
                left.items.sort(by: LargeFiles.bigger)
            }
            left.total = max(total - gone.bytes, 0)
            left.files = max(files - gone.files, 0)
            return left
        }
    }

    /// How many of the biggest files are kept.
    static let most = 200

    /// Measures everything in `folder`. Sizes are the room taken on the disk, not the length of the
    /// files. A file with several names (hard links) is counted once, under the first of its names.
    /// A package is one item, however much is in it. Links are not followed, and other disks joined
    /// on inside the folder are left out. A folder that may not be opened is skipped and counted.
    /// Copies that share their room on the disk, as copies made in the Finder do, are each counted
    /// in full, the way the Finder counts them.
    /// `progress` goes from 0 to 1, with how many files have been seen so far.
    static func find(
        in folder: URL, progress: (Double, String) -> Void = { _, _ in }, stopped: () -> Bool = { false }
    ) throws -> Found {
        // The path is used as it was given, so that what is found is named the way the folder was.
        let root = folder.path
        let walk = Walk()
        guard let here = Reader().read(root, device: nil) else {
            let name = folder.lastPathComponent
            if !FileManager.default.fileExists(atPath: root) { throw Problem("\(name) is no longer there.") }
            throw Problem(folder.isFolder ? "\(name) could not be opened." : "\(name) is not a folder.")
        }
        walk.device = here.device

        // What is directly inside is read here. Each folder among them is then walked by the helpers.
        var tops: [Top] = []
        var links: [Link] = []
        for entry in here.entries {
            let path = (root == "/" ? "" : root) + "/" + entry.name
            switch entry.type {
            case .folder:
                let pack = isPackage(entry.name) ? Pack(path: path) : nil
                if let pack { walk.packs.append(pack) }
                walk.pending.append(Folder(path: path, top: tops.count, pack: pack))
                tops.append(Top(path: path, kind: pack == nil ? .folder : .package))
            case .file where entry.names > 1:
                links.append(Link(node: entry.node, bytes: entry.bytes, path: path, top: tops.count, pack: nil))
                tops.append(Top(path: path, kind: .file))
            default:
                tops.append(Top(path: path, kind: .file, bytes: entry.bytes, files: 1))
            }
        }
        walk.left = tops.map { $0.kind == .file ? 0 : 1 }
        let folders = max(walk.pending.count, 1)

        // The helpers do the walking. This thread only watches, so that `progress` and `stopped`
        // are never called from two threads at once.
        let helpers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 16, walk.pending.count * 4))
        var tallies = (0..<helpers).map { _ in Tally(tops: tops.count) }
        let done = DispatchGroup()
        if !walk.pending.isEmpty {
            tallies.withUnsafeMutableBufferPointer { all in
                let shared = Shared(all.baseAddress!)
                for index in 0..<helpers {
                    DispatchQueue.global(qos: .userInitiated).async(group: done) {
                        walk.work(into: &shared.tallies[index])
                    }
                }
                while done.wait(timeout: .now() + .milliseconds(25)) == .timedOut {
                    if stopped() { walk.halt() }
                    let (seen, finished) = walk.state
                    progress(Double(finished) / Double(folders), "\(grouped(seen + here.entries.count)) files")
                }
            }
        }
        if walk.isHalted || stopped() { throw Stopped() }

        // Everything the helpers found is added up.
        var skipped = 0
        var best: [Candidate] = []
        for tally in tallies {
            for index in tops.indices {
                tops[index].bytes += tally.bytes[index]
                tops[index].files += tally.files[index]
            }
            skipped += tally.skipped
            links += tally.links
            best += tally.best
        }
        // A file with several names is counted under the first of them, in the order of the
        // alphabet, so the answer is the same however the walk happened to go.
        var owners: [UInt64: Link] = [:]
        for link in links {
            if let owner = owners[link.node], owner.path <= link.path { continue }
            owners[link.node] = link
        }
        for link in owners.values {
            tops[link.top].bytes += link.bytes
            tops[link.top].files += 1
            if let pack = link.pack {
                pack.bytes += link.bytes
                pack.files += 1
            } else if tops[link.top].kind != .file {
                best.append(Candidate(bytes: link.bytes, path: link.path, kind: .file, files: 1))
            }
        }
        for top in tops where top.kind == .file && top.files == 1 {
            best.append(Candidate(bytes: top.bytes, path: top.path, kind: .file, files: 1))
        }
        for pack in walk.packs {
            best.append(Candidate(bytes: pack.bytes, path: pack.path, kind: .package, files: pack.files))
        }

        let items = tops.filter { $0.kind != .file || $0.files == 1 }.map { top in
            Item(url: URL(fileURLWithPath: top.path, isDirectory: top.kind != .file), bytes: top.bytes, kind: top.kind, files: top.files)
        }
        let largest = best.sorted(by: Candidate.bigger).prefix(most).map { found in
            Item(url: URL(fileURLWithPath: found.path, isDirectory: found.kind != .file), bytes: found.bytes, kind: found.kind, files: found.files)
        }
        progress(1, "")
        return Found(
            folder: folder, total: items.reduce(0) { $0 + $1.bytes }, files: items.reduce(0) { $0 + $1.files },
            items: items.sorted(by: bigger), largest: Array(largest), skipped: skipped
        )
    }

    /// How something is binned: moved to the Trash, where it can be put back from. The answer is
    /// where it landed, if macOS says. Everything this tool removes goes through here, so the
    /// checks can put a stand-in in its place and never reach the real Trash.
    static var bin: (URL) throws -> URL? = { url in
        var landed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
        return landed as URL?
    }

    /// Bins `item`, and gives back what was found without it. Throws, with nothing changed, if it
    /// could not be moved.
    static func remove(_ item: Item, from found: Found) throws -> Found {
        do {
            _ = try bin(item.url)
        } catch {
            throw Problem("\(item.url.lastPathComponent) could not be moved to the Trash.")
        }
        return found.without(item)
    }

    /// The order of the lists: biggest first, and by name among things of one size.
    static func bigger(_ a: Item, _ b: Item) -> Bool {
        a.bytes != b.bytes ? a.bytes > b.bytes : a.url.path < b.url.path
    }

    /// A number with commas between the thousands.
    static func grouped(_ number: Int) -> String {
        var digits = String(abs(number)), parts: [String] = []
        while digits.count > 3 {
            parts.insert(String(digits.suffix(3)), at: 0)
            digits.removeLast(3)
        }
        return (number < 0 ? "-" : "") + ([digits] + parts).joined(separator: ",")
    }

    // MARK: Packages

    private static var packages: [String: Bool] = [:]
    private static let packagesLock = NSLock()

    /// Whether a folder with this name is shown by the Finder as one thing: an app, a photo library.
    /// Asked once for each ending.
    private static func isPackage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ending = name[name.index(after: dot)...].lowercased()
        guard !ending.isEmpty, ending.count < 24 else { return false }
        packagesLock.lock()
        defer { packagesLock.unlock() }
        if let known = packages[ending] { return known }
        let answer = UTType(filenameExtension: ending, conformingTo: .directory)?.conforms(to: .package) == true
        packages[ending] = answer
        return answer
    }

    // MARK: The walk

    /// One of the things directly inside the folder, and what has been added up for it.
    private struct Top {
        let path: String
        let kind: Item.Kind
        var bytes: Int64 = 0
        var files = 0
    }

    /// A folder waiting to be read: which of the top things it belongs to, and the package it is in.
    private struct Folder {
        let path: String
        let top: Int
        let pack: Pack?
    }

    /// A package being added up. Helpers add to it one folder at a time.
    private final class Pack: @unchecked Sendable {
        let path: String
        var bytes: Int64 = 0
        var files = 0

        init(path: String) { self.path = path }
    }

    /// One name of a file that has several.
    private struct Link {
        let node: UInt64
        let bytes: Int64
        let path: String
        let top: Int
        let pack: Pack?
    }

    /// A file or package that may be among the biggest.
    private struct Candidate {
        let bytes: Int64
        let path: String
        let kind: Item.Kind
        let files: Int

        static func bigger(_ a: Candidate, _ b: Candidate) -> Bool {
            a.bytes != b.bytes ? a.bytes > b.bytes : a.path < b.path
        }
    }

    /// What one helper has found. Nothing here is shared, so nothing needs a lock.
    private struct Tally {
        var bytes: [Int64]
        var files: [Int]
        var skipped = 0
        var links: [Link] = []
        var best: [Candidate] = []
        /// The smallest of `best` once it is full. Nothing smaller is worth keeping.
        var floor: Candidate?
        let reader = Reader()

        init(tops: Int) {
            bytes = Array(repeating: 0, count: tops)
            files = Array(repeating: 0, count: tops)
        }

        /// Keeps a file if it is among the biggest this helper has seen.
        mutating func offer(_ bytes: Int64, _ name: String, in folder: String) {
            if let floor, bytes < floor.bytes { return }
            let found = Candidate(bytes: bytes, path: folder + "/" + name, kind: .file, files: 1)
            if let floor, !Candidate.bigger(found, floor) { return }
            best.append(found)
            if best.count >= LargeFiles.most * 2 {
                best.sort(by: Candidate.bigger)
                best.removeLast(best.count - LargeFiles.most)
                floor = best.last
            }
        }
    }

    /// Lets the helpers reach their own tallies. Each helper touches only its own.
    private struct Shared: @unchecked Sendable {
        let tallies: UnsafeMutablePointer<Tally>
        init(_ tallies: UnsafeMutablePointer<Tally>) { self.tallies = tallies }
    }

    /// The folders still to be read, shared by the helpers.
    private final class Walk: @unchecked Sendable {
        var device: dev_t = 0
        private let turn = NSCondition()
        var pending: [Folder] = []
        /// How many folders of each top thing are still to be read. At none, that one is finished.
        var left: [Int] = []
        private var busy = 0
        private var halted = false
        private var seen = 0
        private var finished = 0
        /// Every package met so far.
        var packs: [Pack] = []

        var isHalted: Bool {
            turn.lock()
            defer { turn.unlock() }
            return halted
        }

        /// How many files have been seen, and how many of the top folders are finished.
        var state: (Int, Int) {
            turn.lock()
            defer { turn.unlock() }
            return (seen, finished)
        }

        func halt() {
            turn.lock()
            halted = true
            turn.broadcast()
            turn.unlock()
        }

        /// Reads folders until there are none left for anyone.
        func work(into tally: inout Tally) {
            turn.lock()
            while true {
                while pending.isEmpty, busy > 0, !halted { turn.wait() }
                guard let folder = pending.popLast(), !halted else {
                    turn.broadcast()
                    turn.unlock()
                    return
                }
                busy += 1
                turn.unlock()

                var inside: [Folder] = []
                var found = 0, weight: Int64 = 0
                if let read = tally.reader.read(folder.path, device: device) {
                    for entry in read.entries {
                        switch entry.type {
                        case .folder:
                            let pack = folder.pack ?? (LargeFiles.isPackage(entry.name) ? Pack(path: folder.path + "/" + entry.name) : nil)
                            inside.append(Folder(path: folder.path + "/" + entry.name, top: folder.top, pack: pack))
                        case .file where entry.names > 1:
                            tally.links.append(Link(
                                node: entry.node, bytes: entry.bytes, path: folder.path + "/" + entry.name, top: folder.top, pack: folder.pack
                            ))
                        default:
                            found += 1
                            weight += entry.bytes
                            if folder.pack == nil { tally.offer(entry.bytes, entry.name, in: folder.path) }
                        }
                    }
                    tally.bytes[folder.top] += weight
                    tally.files[folder.top] += found
                } else if tally.reader.refused {
                    tally.skipped += 1
                }

                turn.lock()
                if let pack = folder.pack {
                    pack.bytes += weight
                    pack.files += found
                }
                for child in inside where child.pack != nil && folder.pack == nil { packs.append(child.pack!) }
                seen += found
                busy -= 1
                left[folder.top] += inside.count - 1
                if left[folder.top] == 0 { finished += 1 }
                pending.append(contentsOf: inside)
                if !inside.isEmpty || busy == 0 { turn.broadcast() }
            }
        }
    }

    // MARK: Reading one folder

    /// Reads what is in a folder, many entries at a time, with the size on disk of each.
    private final class Reader {
        enum Kind { case file, folder }

        struct Entry {
            let name: String
            let type: Kind
            /// The number that tells one file from another, whatever it is called.
            let node: UInt64
            /// How many names the file has.
            let names: UInt32
            let bytes: Int64
        }

        /// True when the last folder could not be read because it may not be opened.
        private(set) var refused = false
        private let buffer = UnsafeMutableRawPointer.allocate(byteCount: Reader.room, alignment: 16)
        private static let room = 256 * 1024

        deinit { buffer.deallocate() }

        /// Everything in the folder at `path`, and the disk it is on. Nil if it cannot be opened, or
        /// if it is on another disk than `device`.
        func read(_ path: String, device: dev_t?) -> (entries: [Entry], device: dev_t)? {
            refused = false
            let handle = open(path, O_RDONLY | O_DIRECTORY | (device == nil ? 0 : O_NOFOLLOW))
            guard handle >= 0 else {
                refused = errno == EACCES || errno == EPERM
                return nil
            }
            defer { close(handle) }
            var status = stat()
            guard fstat(handle, &status) == 0, device == nil || status.st_dev == device else { return nil }

            var wanted = attrlist()
            wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_ERROR)
                | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_FILEID)
            wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)

            var entries: [Entry] = []
            while true {
                let count = getattrlistbulk(handle, &wanted, buffer, Reader.room, 0)
                if count <= 0 {
                    if count < 0, entries.isEmpty {
                        refused = errno == EACCES || errno == EPERM
                        return nil
                    }
                    break
                }
                var entry = UnsafeRawPointer(buffer)
                for _ in 0..<count {
                    // Each entry says how long it is, then which of the things asked for it holds,
                    // then those things in a fixed order.
                    let length = Int(entry.loadUnaligned(as: UInt32.self))
                    var field = entry + 4
                    let returned = field.loadUnaligned(as: attribute_set_t.self)
                    field += MemoryLayout<attribute_set_t>.size
                    var failed: UInt32 = 0
                    if returned.commonattr & attrgroup_t(ATTR_CMN_ERROR) != 0 {
                        failed = field.loadUnaligned(as: UInt32.self)
                        field += 4
                    }
                    var name = ""
                    if returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
                        let place = field.loadUnaligned(as: attrreference_t.self)
                        name = String(cString: (field + Int(place.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                        field += MemoryLayout<attrreference_t>.size
                    }
                    var type = UInt32(VREG.rawValue)
                    if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
                        type = field.loadUnaligned(as: UInt32.self)
                        field += 4
                    }
                    var node: UInt64 = 0
                    if returned.commonattr & attrgroup_t(ATTR_CMN_FILEID) != 0 {
                        node = field.loadUnaligned(as: UInt64.self)
                        field += 8
                    }
                    var names: UInt32 = 1
                    var bytes: Int64 = 0
                    if type != UInt32(VDIR.rawValue) {
                        if returned.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 {
                            names = field.loadUnaligned(as: UInt32.self)
                            field += 4
                        }
                        if returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
                            bytes = field.loadUnaligned(as: Int64.self)
                        }
                    }
                    if failed == 0, !name.isEmpty {
                        entries.append(Entry(
                            name: name, type: type == UInt32(VDIR.rawValue) ? .folder : .file, node: node,
                            names: type == UInt32(VREG.rawValue) ? names : 1, bytes: bytes
                        ))
                    }
                    entry += length
                }
            }
            return (entries, status.st_dev)
        }
    }
}
