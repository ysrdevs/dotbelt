import Foundation
import UniformTypeIdentifiers

/// Puts files and folders into a locked disk image: one file that opens like a disk when it is
/// double-clicked, and only for someone who knows the password. Everything in it is scrambled with
/// AES-256. The originals are left where they are.
struct LockFolder: FileTool {
    let info = ToolInfo(
        id: "lock-folder", name: "Lock Folder", summary: "Lock files and folders away behind a password.",
        group: .files, symbol: "lock.square.fill",
        words: ["encrypt", "password", "protect", "secure", "private", "hide", "vault", "safe", "dmg", "disk image", "aes"]
    )
    let accepts: [UTType] = [.item]
    let takesFolders = true
    let verb = "Lock"
    let doing = "Locking"
    let together = true
    // What is locked away is not joined end to end, so the order it is listed in is nothing to choose.
    let inOrder = false
    let options = [
        Option(
            key: "password", label: "Password", kind: .secret(prompt: "The password that will open it"), start: "",
            hint: "Your originals stay as they are. Delete them yourself once you have opened the locked copy."
        ),
    ]

    func run(_ job: Job) throws -> [Output] {
        // Typed on a keyboard, an accented letter is one character; pasted, it can be a letter
        // followed by its accent. Both are sent the first way, the way the Finder will send them
        // when the image is opened.
        let password = job.settings["password"].precomposedStringWithCanonicalMapping
        guard !password.isEmpty else { throw Problem("Type a password to lock these with.") }
        guard !password.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw Problem("A password cannot have a line break or a tab in it.")
        }

        var seen: Set<String> = []
        let items = job.inputs.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
        guard let first = items.first else { throw Problem("There is nothing to lock.") }
        // Inside the image, two things with one name would land on top of each other and only the
        // last would be kept. Nothing is copied under another name to get round this: the copy
        // would be left lying about unlocked if the work were cut short.
        var names: Set<String> = []
        for item in items where !names.insert(item.lastPathComponent.lowercased()).inserted {
            throw Problem("Two of these are called \(item.lastPathComponent). Rename one, or lock them one at a time.")
        }
        let count = try LockFolder.look(through: items, job)
        guard count > 0 else { throw Problem("\(first.lastPathComponent) is empty, so there is nothing to lock.") }

        let name = first.isFolder ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
        let place = job.place(name, "dmg")
        do {
            // -anyowners and -skipunreadable stop hdiutil from asking for an administrator's password,
            // which it otherwise does for a file it may not read or that belongs to someone else.
            let made = try LockFolder.hdiutil(
                ["create", "-encryption", "AES-256", "-stdinpass", "-format", "UDZO", "-volname", LockFolder.clean(name),
                 "-anyowners", "-skipunreadable", "-puppetstrings"] + items.flatMap { ["-srcfolder", $0.path] } + [place.path],
                password: password, job: job
            ) { job.progress(0.04 + $0 * 0.9) }
            guard made.status == 0, place.bytes > 0 else {
                throw Problem(made.complaint.contains("No space left")
                    ? "There is not enough room on the disk for the locked copy."
                    : "The locked copy could not be made.")
            }
            // Read once more with the password, so that nobody deletes the originals of a copy that
            // will not open.
            let opened = try LockFolder.hdiutil(["imageinfo", "-stdinpass", place.path], password: password, job: job)
            guard opened.status == 0 else { throw Problem("The locked copy did not open again with the password, so it was not kept.") }
        } catch {
            LockFolder.letGo(of: place)
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        job.progress(1)
        return [Output(file: place, note: count == 1 ? "1 item, locked" : "\(count) items, locked")]
    }

    /// Looks at everything that will go in, and counts it. hdiutil leaves out what it may not read
    /// without a word, so anything like that is found first and nothing is locked.
    private static func look(through items: [URL], _ job: Job) throws -> Int {
        let keys: Set<URLResourceKey> = [.isReadableKey, .isDirectoryKey, .isSymbolicLinkKey]
        func refuse(_ url: URL) -> Problem {
            Problem("\(url.lastPathComponent) may not be read, so nothing was locked. Check that you are allowed to open everything in here.")
        }
        /// A link is copied as a link, whatever it leads to.
        func readable(_ url: URL) -> (ok: Bool, folder: Bool) {
            guard let values = try? url.resourceValues(forKeys: keys) else { return (false, false) }
            if values.isSymbolicLink == true { return (true, false) }
            return (values.isReadable == true, values.isDirectory == true)
        }

        var count = 0
        for item in items {
            guard (try? FileManager.default.attributesOfItem(atPath: item.path)) != nil else {
                throw Problem("\(item.lastPathComponent) is no longer there.")
            }
            let top = readable(item)
            guard top.ok else { throw refuse(item) }
            // One folder alone becomes the image itself, with what was in it at the top.
            if items.count > 1 || !top.folder { count += 1 }
            guard top.folder else { continue }
            var shut: URL?
            let walker = FileManager.default.enumerator(at: item, includingPropertiesForKeys: Array(keys), options: []) { url, _ in
                shut = url
                return true
            }
            while let url = walker?.nextObject() as? URL {
                try job.check()
                guard readable(url).ok else { throw refuse(url) }
                count += 1
            }
            if let shut { throw refuse(shut) }
        }
        return count
    }

    /// While it copies, hdiutil has the half-made image open as a disk. Cut short, it can leave that
    /// disk behind, in the Finder and all. This puts away any disk that comes from the image at `place`.
    static func letGo(of place: URL) {
        func run(_ arguments: [String]) -> Data? {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let said = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return said
        }
        guard let said = run(["info", "-plist"]),
              let list = try? PropertyListSerialization.propertyList(from: said, format: nil) as? [String: Any],
              let images = list["images"] as? [[String: Any]]
        else { return }
        let mine = place.resolvingSymlinksInPath().path
        for image in images {
            guard let path = image["image-path"] as? String, URL(fileURLWithPath: path).resolvingSymlinksInPath().path == mine else { continue }
            // The first of its parts is the whole disk; putting that away puts the rest away with it.
            let parts = (image["system-entities"] as? [[String: Any]] ?? []).compactMap { $0["dev-entry"] as? String }.sorted { $0.count < $1.count }
            if let whole = parts.first { _ = run(["detach", whole, "-force"]) }
        }
    }

    /// A name a disk can have.
    private static func clean(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return cleaned.isEmpty ? "Locked" : String(cleaned.prefix(120))
    }

    /// What hdiutil has said so far, added to from other threads.
    private final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func add(_ more: Data) {
            lock.lock()
            data.append(more)
            lock.unlock()
        }

        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Runs hdiutil, the program that makes and reads disk images, and waits for it to end. The
    /// password goes in through its standard input, ended with a zero as it asks; on the command line
    /// any other program could read it. `tick` is told how far along it says it is, from 0 to 1.
    static func hdiutil(
        _ arguments: [String], password: String, job: Job, tick: (Double) -> Void = { _ in }
    ) throws -> (status: Int32, printed: String, complaint: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw Problem("Disk images cannot be made on this Mac.")
        }
        // If hdiutil has already given up, writing to it must fail quietly, not end this program.
        let door = input.fileHandleForWriting
        _ = fcntl(door.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? door.write(contentsOf: Data(password.utf8) + [0])
        try? door.close()

        // Both pipes are emptied as they fill. A program blocks when a pipe it writes to is full.
        let printed = Said(), complained = Said(), reading = DispatchGroup()
        for (pipe, said) in [(output, printed), (errors, complained)] {
            reading.enter()
            DispatchQueue.global().async {
                while true {
                    let more = pipe.fileHandleForReading.availableData
                    if more.isEmpty { break }
                    said.add(more)
                }
                reading.leave()
            }
        }
        while process.isRunning {
            do {
                try job.check()
            } catch {
                // Asked nicely first. One that is waiting for something does not always listen.
                process.terminate()
                let patience = Date().addingTimeInterval(3)
                while process.isRunning, Date() < patience { usleep(20000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                reading.wait()
                throw error
            }
            // It says how far it is in lines like PERCENT:42.5, and -1 while it cannot tell.
            if let line = printed.text.split(separator: "\n").last(where: { $0.hasPrefix("PERCENT:") && !$0.hasPrefix("PERCENT:-") }),
               let percent = Double(line.dropFirst(8)) {
                tick(min(max(percent / 100, 0), 1))
            }
            usleep(20000)
        }
        reading.wait()
        return (process.terminationStatus, printed.text, complained.text)
    }
}
