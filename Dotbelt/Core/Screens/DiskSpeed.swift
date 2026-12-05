import Foundation

/// Measures how fast a disk writes and reads: a file of a chosen size is written into a hidden
/// folder on it and read back, both with the system's cache switched off for that file, so that it
/// is the disk that is timed and not the Mac's memory. The file is removed whatever happens.
enum DiskSpeed {
    static let info = ToolInfo(
        id: "disk-speed", name: "Disk Speed Test", summary: "Measure how fast a disk writes and reads.",
        group: .mac, symbol: "internaldrive.fill",
        words: ["benchmark", "ssd", "hard drive", "external", "usb", "read", "write", "mb/s", "throughput", "performance", "storage", "fast", "slow"]
    )

    /// What a test found, in megabytes a second.
    struct Reading: Equatable {
        var write: Double
        var read: Double
    }

    enum Step { case writing, reading }

    /// How a test is getting on.
    struct Moment {
        let step: Step
        /// How much of this step is done, from 0 to 1.
        let done: Double
        /// Megabytes a second since the step began.
        let speed: Double
        /// Megabytes a second over the last piece alone.
        let latest: Double
    }

    /// The sizes of file on offer.
    static let sizes: [(bytes: Int64, name: String)] = [(256_000_000, "256 MB"), (1_000_000_000, "1 GB"), (4_000_000_000, "4 GB")]

    /// The file is written and read this much at a time.
    static let piece = 4 * 1024 * 1024

    /// The start of the name of the hidden folder the file is written in.
    static let folderName = ".Dotbelt Speed Test "

    /// How much room must be left on a disk besides the file: a gigabyte, or for a disk too small
    /// for that, a tenth of it.
    static func margin(capacity: Int64) -> Int64 {
        min(1_000_000_000, capacity / 10)
    }

    /// Whether a file of `bytes` can be written with the margin still left.
    static func fits(_ bytes: Int64, free: Int64, capacity: Int64) -> Bool {
        bytes > 0 && bytes + margin(capacity: capacity) <= free
    }

    /// How much is free on the disk that holds `folder`, and how large that disk is.
    static func room(at folder: URL) -> (free: Int64, capacity: Int64)? {
        var status = statfs()
        guard statfs(folder.path, &status) == 0 else { return nil }
        return (Int64(status.f_bavail) * Int64(status.f_bsize), Int64(status.f_blocks) * Int64(status.f_bsize))
    }

    /// Writes a file of `bytes` into a hidden folder inside `folder`, reads it back, and says how
    /// fast each went. `progress` is told after every piece; when `stopped` says yes the test ends
    /// with `Stopped`. However it ends, the file and its folder are gone afterwards.
    static func run(
        in folder: URL, bytes: Int64, progress: (Moment) -> Void = { _ in }, stopped: () -> Bool = { false }
    ) throws -> Reading {
        let files = FileManager.default
        let place = folder.lastPathComponent.isEmpty || folder.path == "/" ? "that disk" : folder.lastPathComponent
        guard folder.isFolder else { throw Problem("\(place) is not a folder.") }
        sweep(folder)
        guard let space = room(at: folder) else { throw Problem("\(place) could not be measured.") }
        guard fits(bytes, free: space.free, capacity: space.capacity) else {
            let disk = (try? folder.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "this disk"
            throw Problem(
                "There is not enough room on \(disk) for this test. It needs \(Bytes.text(bytes)) and \(Bytes.text(margin(capacity: space.capacity))) to spare, and \(Bytes.text(space.free)) is free."
            )
        }

        let home = folder.appendingPathComponent(folderName + UUID().uuidString.prefix(8), isDirectory: true)
        do {
            try files.createDirectory(at: home, withIntermediateDirectories: false)
        } catch {
            throw Problem("\(Look.name) may not write in \(place). Choose another folder.")
        }
        let file = home.appendingPathComponent("test.bin")
        var handle: Int32 = -1
        // Whatever happens from here on, nothing is left behind.
        defer {
            if handle >= 0 { close(handle) }
            unlink(file.path)
            rmdir(home.path)
            if files.fileExists(atPath: home.path) { try? files.removeItem(at: home) }
        }

        // What is written cannot be squeezed, and no two blocks of it are the same, so a drive that
        // squeezes or shares what it stores is not flattered. It is made once and numbered as it goes.
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: piece, alignment: 16384)
        defer { buffer.deallocate() }
        arc4random_buf(buffer, piece)
        func number(_ index: Int) {
            for block in stride(from: 0, to: piece, by: 4096) {
                buffer.storeBytes(of: UInt64(index) << 20 | UInt64(block >> 12), toByteOffset: block, as: UInt64.self)
            }
        }
        func seconds(since start: UInt64) -> Double {
            max(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000, 0.000_001)
        }

        // Writing.
        handle = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard handle >= 0 else { throw Problem("\(Look.name) may not write in \(place). Choose another folder.") }
        _ = fcntl(handle, F_NOCACHE, 1)
        var written: Int64 = 0, index = 0
        let began = DispatchTime.now().uptimeNanoseconds
        while written < bytes {
            if stopped() { throw Stopped() }
            number(index)
            let count = Int(min(Int64(piece), bytes - written))
            let before = DispatchTime.now().uptimeNanoseconds
            var sent = 0
            while sent < count {
                let result = write(handle, buffer + sent, count - sent)
                if result < 0, errno == EINTR { continue }
                guard result > 0 else {
                    throw Problem(errno == ENOSPC ? "The disk filled up before the test was done." : "The disk stopped taking the file part of the way through.")
                }
                sent += result
            }
            written += Int64(count)
            index += 1
            progress(Moment(
                step: .writing, done: Double(written) / Double(bytes), speed: Double(written) / 1_000_000 / seconds(since: began),
                latest: Double(count) / 1_000_000 / seconds(since: before)
            ))
        }
        // With the cache off each piece has gone to the disk before the next is sent, so the time
        // is the disk's own. Handing over what little the system still holds is part of it.
        fsync(handle)
        let writing = seconds(since: began)
        // The drive is left to put the last of it down before it is asked for it back, or reading
        // would be slowed by the end of the writing. That wait is no part of either time.
        _ = fcntl(handle, F_FULLFSYNC)
        close(handle)
        handle = -1

        // Reading it back.
        handle = open(file.path, O_RDONLY)
        guard handle >= 0 else { throw Problem("The file could not be read back.") }
        _ = fcntl(handle, F_NOCACHE, 1)
        var taken: Int64 = 0
        index = 0
        let start = DispatchTime.now().uptimeNanoseconds
        while taken < bytes {
            if stopped() { throw Stopped() }
            let count = Int(min(Int64(piece), bytes - taken))
            let before = DispatchTime.now().uptimeNanoseconds
            var got = 0
            while got < count {
                let result = read(handle, buffer + got, count - got)
                if result < 0, errno == EINTR { continue }
                guard result > 0 else { throw Problem("The disk stopped giving the file back part of the way through.") }
                got += result
            }
            // The number each piece was given is still at its head, if the disk kept what it was told.
            guard buffer.load(as: UInt64.self) == UInt64(index) << 20 else {
                throw Problem("What was read back is not what was written. This disk may be failing.")
            }
            taken += Int64(count)
            index += 1
            progress(Moment(
                step: .reading, done: Double(taken) / Double(bytes), speed: Double(taken) / 1_000_000 / seconds(since: start),
                latest: Double(count) / 1_000_000 / seconds(since: before)
            ))
        }
        let reading = seconds(since: start)
        return Reading(write: Double(bytes) / 1_000_000 / writing, read: Double(bytes) / 1_000_000 / reading)
    }

    /// Removes what an earlier test left in `folder`, if the app was quit in the middle of one: a
    /// hidden folder with this tool's name that holds the test file and nothing else.
    static func sweep(_ folder: URL) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(folderName) {
            let home = folder.appendingPathComponent(name, isDirectory: true)
            guard let inside = try? files.contentsOfDirectory(atPath: home.path), inside.allSatisfy({ $0 == "test.bin" }) else { continue }
            unlink(home.appendingPathComponent("test.bin").path)
            rmdir(home.path)
        }
    }

    /// A speed in a few characters, in megabytes a second: "2847", "94.6", "7.25".
    static func short(_ speed: Double) -> String {
        speed >= 100 ? String(Int(speed.rounded())) : String(format: speed >= 10 ? "%.1f" : "%.2f", speed)
    }
}
