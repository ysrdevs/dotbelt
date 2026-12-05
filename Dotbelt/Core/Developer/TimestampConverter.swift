import Foundation

/// Reads a moment written as a Unix time or as a date and shows it every way: local time and UTC, Unix
/// seconds and milliseconds, ISO 8601, and how long ago or ahead it is. Nothing typed means now.
struct TimestampConverter: TextTool {
    let info = ToolInfo(
        id: "timestamp-converter", name: "Timestamp Converter", summary: "Turn Unix times into dates, and dates into Unix times.",
        group: .developer, symbol: "clock", words: ["unix", "epoch", "date", "time", "iso 8601", "utc", "milliseconds", "seconds"]
    )
    let slots = [TextSlot(key: "time", label: "Time", prompt: "A Unix time or a date", tall: false)]
    let options = [
        Option(key: "first", label: "Show first", kind: .pick([("local", "Local"), ("utc", "UTC")]), start: "local"),
    ]
    // Rows that line up and are never broken: the date and the time of day each have a line.
    let table = true

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        run(input, settings, now: Date(), zone: .current)
    }

    /// The same, at a moment and in a time zone that are given.
    func run(_ input: [String: String], _ settings: Settings, now: Date, zone: TimeZone) -> TextResult {
        let typed = (input["time"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let moment = TimestampConverter.read(typed, now: now, zone: zone) else {
            return TextResult(
                text: "That is not a time this can read. Try a Unix time such as 1794753000, or a date such as 2026-11-15 14:30.",
                status: "NOT A TIME", failed: true
            )
        }
        let seconds = TimestampConverter.floored(moment.millis, by: 1000), part = moment.millis - seconds * 1000
        let date = Date(timeIntervalSince1970: Double(seconds))
        let away = TimestampConverter.away(from: now, to: Date(timeIntervalSince1970: Double(moment.millis) / 1000))
        // The day on one line and the time of day under it, short enough to be whole in the narrowest pane.
        let local = [
            ("Local time", TimestampConverter.written(date, "EEE d MMMM yyyy", in: zone)),
            ("", TimestampConverter.written(date, "HH:mm:ss", in: zone) + " " + TimestampConverter.offset(of: zone, at: date)),
        ]
        let utc = [
            ("UTC", TimestampConverter.written(date, "EEE d MMMM yyyy", in: TimestampConverter.utc)),
            ("", TimestampConverter.written(date, "HH:mm:ss", in: TimestampConverter.utc)),
        ]
        let iso = TimestampConverter.written(date, "yyyy-MM-dd'T'HH:mm:ss", in: TimestampConverter.utc) + (part == 0 ? "" : String(format: ".%03d", Int(part))) + "Z"
        let rows = (settings["first"] == "utc" ? utc + local : local + utc) + [
            ("Unix seconds", String(seconds)), ("Milliseconds", String(moment.millis)), ("ISO 8601", iso),
            ("From now", away), ("Read as", moment.how),
        ]
        let text = rows.map { $0.0 + String(repeating: " ", count: 14 - $0.0.count) + $0.1 }.joined(separator: "\n")
        return TextResult(text: text, status: away.uppercased())
    }

    static let utc = TimeZone(identifier: "UTC")!

    /// A whole division that rounds down for times before 1970 too.
    static func floored(_ value: Int64, by divisor: Int64) -> Int64 {
        value >= 0 ? value / divisor : -((-value + divisor - 1) / divisor)
    }

    /// A date written out in English in a time zone.
    static func written(_ date: Date, _ format: String, in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    /// How far a time zone is from UTC at a moment: "UTC+1", "UTC-3:30", "UTC".
    static func offset(of zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date), minutes = abs(seconds) / 60
        if minutes == 0 { return "UTC" }
        return "UTC" + (seconds < 0 ? "-" : "+") + "\(minutes / 60)" + (minutes % 60 == 0 ? "" : String(format: ":%02d", minutes % 60))
    }

    /// How far `date` is from `now`, in the largest unit that fits: "3 days ago", "in 2 hours", "now".
    static func away(from now: Date, to date: Date) -> String {
        let gap = date.timeIntervalSince(now)
        guard abs(gap) >= 1 else { return "now" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: min(now, date), to: max(now, date))
        let units = [(parts.year, "year"), (parts.month, "month"), (parts.day, "day"), (parts.hour, "hour"), (parts.minute, "minute"), (parts.second, "second")]
        for (count, unit) in units {
            guard let count, count > 0 else { continue }
            let words = "\(count) \(unit)\(count == 1 ? "" : "s")"
            return gap < 0 ? words + " ago" : "in " + words
        }
        return "now"
    }

    /// The moment a text stands for, in milliseconds since 1970, and how the text was understood.
    static func read(_ text: String, now: Date, zone: TimeZone) -> (millis: Int64, how: String)? {
        if text.isEmpty || text.lowercased() == "now" {
            return (Int64((now.timeIntervalSince1970 * 1000).rounded(.down)), "the present moment")
        }
        // Nothing longer than this is one moment, and reading a long text as a date takes a long time.
        guard text.utf8.count <= 100 else { return nil }
        if let unix = unix(text) { return unix }
        if let date = date(text, zone: zone) {
            return (date.millis, date.zoned ? "a date with its own time zone" : "a date in local time")
        }
        return nil
    }

    /// A Unix time. Its size says what it counts: up to eleven digits are seconds, up to fourteen
    /// milliseconds, up to seventeen microseconds, and more are nanoseconds.
    static func unix(_ text: String) -> (millis: Int64, how: String)? {
        var digits = Substring(text), sign: Int64 = 1
        if digits.hasPrefix("-") {
            sign = -1
            digits.removeFirst()
        } else if digits.hasPrefix("+") {
            digits.removeFirst()
        }
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }),
              let whole = Int64(parts[0])
        else { return nil }
        switch whole {
        case ..<100_000_000_000:
            let part = parts.count == 2 ? Int64((parts[1] + "000").prefix(3)) ?? 0 : 0
            return (sign * (whole * 1000 + part), "seconds since 1970")
        case ..<100_000_000_000_000: return (sign * whole, "milliseconds since 1970")
        case ..<100_000_000_000_000_000: return (floored(sign * whole, by: 1000), "microseconds since 1970")
        default: return (floored(sign * whole, by: 1_000_000), "nanoseconds since 1970")
        }
    }

    /// A written date. `zoned` says whether it named its own time zone; one that did not is taken to be
    /// in `zone`.
    static func date(_ text: String, zone: TimeZone) -> (millis: Int64, zoned: Bool)? {
        let whole = NSRange(location: 0, length: text.utf16.count)
        // A date in numbers with the year first is either right or wrong. Nothing below guesses at it.
        if let match = spaced.firstMatch(in: text, range: whole) ?? packed.firstMatch(in: text, range: whole) {
            return numbered(text, match, zone: zone)
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.isLenient = false
        for (format, zoned) in formats {
            formatter.dateFormat = format
            var parsed: AnyObject?, used = whole
            guard (try? formatter.getObjectValue(&parsed, for: text, range: &used)) != nil, used.length == whole.length,
                  let date = parsed as? Date
            else { continue }
            // A year written with two digits would be read as the year 26. Leave those to the reader below.
            guard formatter.calendar.component(.year, from: date) >= 1000 else { break }
            return (Int64(date.timeIntervalSince1970.rounded(.down)) * 1000, zoned)
        }

        // Anything else the system can read as a date, as long as the whole text is the date.
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let match = detector.matches(in: text, range: whole).first, match.range.length == whole.length, var date = match.date
        else { return nil }
        // It was read in its own time zone, or in this Mac's. Move the same clock time to the zone
        // asked for, and a date with no time of day to midnight, like the dates above.
        var here = Calendar(identifier: .gregorian)
        here.timeZone = match.timeZone ?? .current
        var parts = here.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date), there = here
        if clock.firstMatch(in: text, range: whole) == nil { (parts.hour, parts.minute, parts.second) = (0, 0, 0) }
        if match.timeZone == nil { there.timeZone = zone }
        date = there.date(from: parts) ?? date
        return (Int64(date.timeIntervalSince1970.rounded(.down)) * 1000, match.timeZone != nil)
    }

    /// Dates written in numbers, year first: ISO 8601 and its relatives, such as "2026-11-15T14:30:00Z",
    /// "2026-11-15 14:30", "2026/11/15" and "20261115T143000+0100".
    private static func numbered(_ text: String, _ match: NSTextCheckingResult, zone: TimeZone) -> (millis: Int64, zoned: Bool)? {
        func group(_ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : (text as NSString).substring(with: range)
        }
        func number(_ index: Int) -> Int { group(index).flatMap { Int($0) } ?? 0 }
        let year = number(1), month = number(2), day = number(3), hour = number(4), minute = number(5), second = number(6)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        if let named = group(8)?.uppercased() {
            if named == "Z" || named == "UTC" || named == "GMT" {
                calendar.timeZone = utc
            } else {
                let digits = named.dropFirst().filter { $0 != ":" }
                let hours = Int(digits.prefix(2)) ?? 0, minutes = Int(digits.dropFirst(2)) ?? 0
                guard hours <= 18, minutes < 60, let fixed = TimeZone(secondsFromGMT: (named.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60))
                else { return nil }
                calendar.timeZone = fixed
            }
        }
        guard (1...12).contains(month), hour < 24, minute < 60, second < 60,
              let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = calendar.range(of: .day, in: .month, for: first), days.contains(day),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
        else { return nil }
        let part = Int64(((group(7) ?? "") + "000").prefix(3)) ?? 0
        return (Int64(date.timeIntervalSince1970.rounded(.down)) * 1000 + part, group(8) != nil)
    }

    /// Words and signs that say a time of day was written.
    private static let clock = try! NSRegularExpression(
        pattern: "\\d:\\d|\\d\\s*[ap]\\.?m\\b|noon|midnight|night|morning|evening|afternoon|o'clock|hour|minute|second|now", options: [.caseInsensitive]
    )
    private static let zonePattern = "\\s*(Z|UTC|GMT|[+-]\\d{2}(?::?\\d{2})?)?"
    private static let spaced = try! NSRegularExpression(
        pattern: "^(\\d{4})[-/.](\\d{1,2})[-/.](\\d{1,2})(?:[T\\s]\\s*(\\d{1,2}):(\\d{2})(?::(\\d{2})(?:[.,](\\d{1,9}))?)?)?" + zonePattern + "$",
        options: [.caseInsensitive]
    )
    private static let packed = try! NSRegularExpression(
        pattern: "^(\\d{4})(\\d{2})(\\d{2})T(\\d{2})(\\d{2})(\\d{2})?(?:[.,](\\d{1,9}))?" + zonePattern + "$", options: [.caseInsensitive]
    )

    /// Other ways dates are written, and whether each names a time zone: those of email and the web
    /// (RFC 2822), of the date command, and the everyday ones with the month as a word or between
    /// slashes or full stops.
    private static let formats: [(String, Bool)] = [
        ("EEE, d MMM yyyy HH:mm:ss Z", true), ("EEE, d MMM yyyy HH:mm:ss zzz", true), ("EEE, d MMM yyyy HH:mm Z", true),
        ("d MMM yyyy HH:mm:ss Z", true), ("d MMM yyyy HH:mm:ss zzz", true),
        ("EEE MMM d HH:mm:ss zzz yyyy", true), ("EEE MMM d HH:mm:ss Z yyyy", true), ("EEE MMM d HH:mm:ss yyyy", false),
        ("EEE, d MMM yyyy HH:mm:ss", false), ("EEE, d MMM yyyy HH:mm", false), ("EEE, d MMM yyyy", false),
        ("EEE d MMM yyyy", false), ("EEE, MMM d, yyyy", false),
        ("d MMM yyyy HH:mm:ss", false), ("d MMM yyyy HH:mm", false), ("d MMM yyyy h:mm a", false), ("d MMM yyyy", false),
        ("MMM d, yyyy HH:mm:ss", false), ("MMM d, yyyy HH:mm", false), ("MMM d, yyyy h:mm:ss a", false),
        ("MMM d, yyyy h:mm a", false), ("MMM d, yyyy", false),
        ("MMM d yyyy HH:mm:ss", false), ("MMM d yyyy HH:mm", false), ("MMM d yyyy h:mm a", false), ("MMM d yyyy", false),
        ("yyyy-MM-dd h:mm:ss a", false), ("yyyy-MM-dd h:mm a", false),
        ("M/d/yyyy HH:mm:ss", false), ("M/d/yyyy HH:mm", false), ("M/d/yyyy h:mm:ss a", false), ("M/d/yyyy h:mm a", false),
        ("M/d/yyyy", false), ("d/M/yyyy HH:mm:ss", false), ("d/M/yyyy HH:mm", false), ("d/M/yyyy", false),
        ("d.M.yyyy HH:mm:ss", false), ("d.M.yyyy HH:mm", false), ("d.M.yyyy", false),
    ]
}
