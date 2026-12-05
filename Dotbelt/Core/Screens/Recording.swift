import Foundation

/// The words and names a screen recording needs: what its file is called, and how its length is shown.
enum Recording {
    /// The name a recording begun at `date` is given: "Recording 2026-11-15 21.40.12".
    static func name(at date: Date, in zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Recording " + format.string(from: date)
    }

    /// A length of time as a clock shows it: "0:07", "12:40", "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let whole = max(Int(seconds), 0), hours = whole / 3600, minutes = whole % 3600 / 60, rest = whole % 60
        let tail = (rest < 10 ? "0" : "") + String(rest)
        return hours > 0 ? "\(hours):" + (minutes < 10 ? "0" : "") + "\(minutes):" + tail : "\(minutes):" + tail
    }
}
