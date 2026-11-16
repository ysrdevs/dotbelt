import CoreMedia
import Foundation

/// Times as people type them and as they are shown: "75", "1:02.5", "1m2s".
enum Clock {
    /// Reads a time as seconds. It takes plain seconds ("75", "62.5"), a clock ("1:02.5", "1:02:03") and
    /// spelled-out parts ("1m2s", "1h 5 min", "90 sec"), with a comma or a point for the fraction.
    /// Nil when it is not a time.
    static func read(_ typed: String) -> Double? {
        let text = typed.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        guard !text.isEmpty else { return nil }

        if text.contains(":") {
            // A clock: minutes and seconds, or hours, minutes and seconds. Only the last may have a fraction.
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 || parts.count == 3 else { return nil }
            var total = 0.0
            for (index, part) in parts.enumerated() {
                let last = index == parts.count - 1
                guard let value = number(part), last || value == value.rounded() else { return nil }
                total = total * 60 + value
            }
            return total
        }

        if let plain = number(text) { return plain }

        // Numbers each followed by what they count, largest first: hours, then minutes, then seconds.
        // A number left at the end counts the next thing down, as in "1m30".
        var rest = Substring(text), total = 0.0, size = 3, found = false
        while true {
            rest = rest.drop { $0 == " " }
            if rest.isEmpty { break }
            let digits = rest.prefix { $0.isNumber || $0 == "." }
            guard let value = number(String(digits)) else { return nil }
            rest = rest.dropFirst(digits.count).drop { $0 == " " }
            let word = rest.prefix { $0.isLetter }
            rest = rest.dropFirst(word.count)
            let rank: Int
            switch word {
            case "h", "hr", "hrs", "hour", "hours": rank = 2
            case "m", "min", "mins", "minute", "minutes": rank = 1
            case "s", "sec", "secs", "second", "seconds": rank = 0
            case "" where found && rest.isEmpty: rank = size - 1
            default: return nil
            }
            guard rank < size, rank >= 0 else { return nil }
            total += value * [1, 60, 3600][rank]
            size = rank
            found = true
        }
        return found ? total : nil
    }

    /// A number with nothing else about it, and not below zero.
    private static func number(_ text: String) -> Double? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let value = Double(text), value.isFinite else {
            return nil
        }
        return value
    }

    /// A length of time as a clock: "0:07.5", "1:02", "1:02:03".
    static func text(_ seconds: Double) -> String {
        let hundredths = Int((max(seconds, 0) * 100).rounded())
        let whole = hundredths / 100, part = hundredths % 100
        var text = whole >= 3600
            ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
        if part > 0 { text += part % 10 == 0 ? ".\(part / 10)" : String(format: ".%02d", part) }
        return text
    }

    /// Seconds as a time for cutting video and sound at, in steps fine enough to land on any frame.
    /// Rounded to the nearest step: 0.7 seconds must not fall just short of the frame that starts there.
    static func time(_ seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((seconds * 90000).rounded()), timescale: 90000)
    }

    /// The stretch to keep of something `length` seconds long, from what was typed for its start and
    /// its end. Either may be left empty, for the very start or the very end. An end past the end is
    /// the end. Nil when that keeps all of it. `what` is the word for the thing: "video" or "sound".
    static func stretch(from: String, to: String, of length: Double, what: String) throws -> (start: Double, end: Double)? {
        func moment(_ typed: String) throws -> Double? {
            if typed.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            guard let time = read(typed) else {
                throw Problem("\"\(typed.trimmingCharacters(in: .whitespaces))\" is not a time. Write it like 1:30 or 90.")
            }
            return time
        }
        let first = try moment(from), last = try moment(to)
        guard first != nil || last != nil else { throw Problem("Type where to start, where to end, or both.") }
        let start = first ?? 0, end = min(last ?? length, length)
        if let last, last <= start {
            throw Problem(first == nil ? "The end cannot be at the very start." : "The end has to come after the start.")
        }
        guard start < length - 0.001 else {
            throw Problem("This \(what) is only \(text(length)) long, so it cannot start at \(text(start)).")
        }
        if start <= 0, end >= length { return nil }
        return (start, end)
    }
}
