import Foundation

/// Measures the connection with the test that comes with macOS (`networkQuality`), which talks to
/// Apple's servers.
enum SpeedTest {
    struct Reading: Equatable {
        /// Megabits a second.
        var down: Double
        var up: Double
        /// Round trips a minute under load: Apple's measure of how the connection holds up when busy.
        var responsiveness: Int?
        /// Milliseconds to the server and back when idle.
        var delay: Double?
    }

    /// About how long a test takes, for the bar.
    static let usual = 22.0

    /// Runs the test and waits for it. `stopped` is asked now and then; when it says yes the test ends.
    static func run(stopped: @escaping () -> Bool = { false }) throws -> Reading {
        let tool = URL(fileURLWithPath: "/usr/bin/networkQuality")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else {
            throw Problem("This Mac does not have Apple's network test. It needs macOS 12 or later.")
        }
        let process = Process(), output = Pipe()
        process.executableURL = tool
        process.arguments = ["-c"]
        process.standardOutput = output
        process.standardError = Pipe()
        try process.run()
        let watcher = DispatchSource.makeTimerSource(queue: .global())
        watcher.schedule(deadline: .now() + 0.2, repeating: 0.2)
        watcher.setEventHandler { if stopped(), process.isRunning { process.terminate() } }
        watcher.resume()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watcher.cancel()
        if stopped() { throw Stopped() }
        return try read(data)
    }

    /// Reads what the test printed.
    static func read(_ data: Data) throws -> Reading {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let down = (json["dl_throughput"] as? NSNumber)?.doubleValue,
              let up = (json["ul_throughput"] as? NSNumber)?.doubleValue
        else { throw Problem("The test did not finish. Check that this Mac is online.") }
        return Reading(
            down: down / 1_000_000, up: up / 1_000_000,
            responsiveness: (json["responsiveness"] as? NSNumber).map { Int($0.doubleValue.rounded()) },
            delay: (json["base_rtt"] as? NSNumber)?.doubleValue
        )
    }

    /// A speed in a few characters: "412", "38.5", "0.82".
    static func short(_ megabits: Double) -> String {
        megabits >= 100 ? String(Int(megabits.rounded())) : String(format: megabits >= 10 ? "%.1f" : "%.2f", megabits)
    }
}
