import Foundation

/// Small things the text tools share.
enum Prose {
    /// The lines of a text. Unix, Windows and old Mac line breaks all count, and a line break at the
    /// very end does not start another line.
    static func lines(_ text: String) -> [Substring] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// The lines of a text, each with the line break that ended it, so that the text can be put back
    /// together exactly as it was.
    static func pieces(_ text: String) -> [(line: Substring, ending: Substring)] {
        var pieces: [(line: Substring, ending: Substring)] = []
        var start = text.startIndex, index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            if text[index].isNewline {
                pieces.append((text[start..<index], text[index..<next]))
                start = next
            }
            index = next
        }
        if start < text.endIndex { pieces.append((text[start...], "")) }
        return pieces
    }

    /// A number with commas between the thousands: "12,345".
    static func grouped(_ number: Int) -> String {
        var digits = Array(String(abs(number))), at = digits.count - 3
        while at > 0 {
            digits.insert(",", at: at)
            at -= 3
        }
        return (number < 0 ? "-" : "") + String(digits)
    }

    /// "1 word", "2 words".
    static func count(_ number: Int, _ noun: String) -> String {
        "\(grouped(number)) \(noun)\(number == 1 ? "" : "s")"
    }
}
