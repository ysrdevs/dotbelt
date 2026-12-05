import Foundation

/// Runs one of the programs that come with the Mac and waits for it to end. If the job is stopped, so
/// is the program.
enum Program {
    struct Ended {
        /// Zero when all went well.
        let status: Int32
        /// What it printed, line by line.
        let lines: [String]
        /// What it complained of.
        let complaint: String
    }

    /// What a program has said so far, added to from another thread.
    private final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var breaks = 0

        func add(_ more: Data) {
            lock.lock()
            data.append(more)
            breaks += more.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
            lock.unlock()
        }

        var lineCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return breaks
        }

        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Runs the program at `path` inside `folder`. `tick` is called a few times a second with the
    /// number of lines it has printed so far, for showing how far along it is. With `into`, what the
    /// program prints goes straight to that file instead, however much there is of it.
    static func run(
        _ path: String, _ arguments: [String], in folder: URL? = nil, into file: URL? = nil, job: Job, tick: (Int) -> Void = { _ in }
    ) throws -> Ended {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let folder { process.currentDirectoryURL = folder }
        let output = Pipe(), errors = Pipe()
        // Nothing to read from, so that a program which wants to ask a question gets no answer and gives up.
        process.standardInput = FileHandle.nullDevice
        var written: FileHandle?
        if let file {
            guard FileManager.default.createFile(atPath: file.path, contents: nil), let handle = try? FileHandle(forWritingTo: file) else {
                throw Problem("\(file.lastPathComponent) could not be made.")
            }
            written = handle
        }
        defer { try? written?.close() }
        process.standardOutput = written ?? output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw Problem("\(process.executableURL?.lastPathComponent ?? path) could not be started on this Mac.")
        }

        // Both pipes are emptied as they fill. A program blocks when a pipe it writes to is full.
        let printed = Said(), complained = Said(), reading = DispatchGroup()
        for (pipe, said) in (written == nil ? [(output, printed)] : []) + [(errors, complained)] {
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
                process.terminate()
                process.waitUntilExit()
                reading.wait()
                throw error
            }
            tick(printed.lineCount)
            usleep(20000)
        }
        reading.wait()
        return Ended(
            status: process.terminationStatus, lines: printed.text.split(separator: "\n").map(String.init), complaint: complained.text
        )
    }
}
