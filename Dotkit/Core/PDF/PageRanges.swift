import Foundation

/// Reads the pages a person types, such as "1-3, 5, 8-", into page numbers counted from 1, in the order
/// typed. "8-" runs to the last page, "-3" starts at the first, and "5-3" counts backwards.
enum PageRanges {
    private static let example = "Type them like this: 1-3, 5, 8-"
    private static let dashes: Set<Character> = ["-", "–", "—", "‐", "‑", "−", "－"]
    private static let commas: Set<Character> = [",", ";", "，", "、", "；", "،", "\n"]

    private enum Piece {
        /// The digits of a number, as typed.
        case number(String)
        case dash
    }

    /// Every page typed, in the order typed. A page typed twice is given twice.
    static func pages(_ text: String, of count: Int) throws -> [Int] {
        try parts(text, of: count).flatMap { $0 }
    }

    /// The pages of each part typed: "1-3, 5" gives 1, 2, 3 and then 5 on its own.
    static func parts(_ text: String, of count: Int) throws -> [[Int]] {
        var parts: [[Int]] = []
        for typed in text.split(whereSeparator: { commas.contains($0) }) {
            let typed = typed.trimmingCharacters(in: .whitespaces)
            if typed.isEmpty { continue }
            let wrong = Problem("\"\(typed)\" is not a page or a range of pages. \(example)")
            guard let pieces = pieces(typed) else { throw wrong }
            var at = 0
            while at < pieces.count {
                let next = at + 1 < pieces.count ? pieces[at + 1] : nil
                let after = at + 2 < pieces.count ? pieces[at + 2] : nil
                switch (pieces[at], next, after) {
                case (.number(let first), .dash?, .number(let last)?):
                    parts.append(run(try page(first, of: count), try page(last, of: count)))
                    at += 3
                case (.number(let first), .dash?, nil):
                    parts.append(run(try page(first, of: count), count))
                    at += 2
                case (.number(let only), .number?, _), (.number(let only), nil, _):
                    parts.append([try page(only, of: count)])
                    at += 1
                case (.dash, .number(let last)?, _) where at == 0:
                    parts.append(run(1, try page(last, of: count)))
                    at += 2
                default:
                    throw wrong
                }
            }
        }
        if parts.isEmpty { throw Problem("No pages were typed. \(example)") }
        return parts
    }

    /// Splits what was typed between two commas into numbers and dashes. Nil when anything else is there.
    private static func pieces(_ typed: String) -> [Piece]? {
        var pieces: [Piece] = [], digits = ""
        for character in typed {
            // Digits of any script count, so numbers typed on a Japanese or Arabic keyboard work too.
            if character.unicodeScalars.count == 1, character.unicodeScalars.first?.properties.generalCategory == .decimalNumber,
               let digit = character.wholeNumberValue {
                digits += String(digit)
                continue
            }
            if !digits.isEmpty {
                pieces.append(.number(digits))
                digits = ""
            }
            if dashes.contains(character) {
                pieces.append(.dash)
            } else if !character.isWhitespace {
                return nil
            }
        }
        if !digits.isEmpty { pieces.append(.number(digits)) }
        return pieces
    }

    private static func page(_ digits: String, of count: Int) throws -> Int {
        // More digits than a number can hold is certainly past the end.
        guard let number = Int(digits), number <= count else {
            let shown = Int(digits).map(String.init) ?? digits
            throw Problem("Page \(shown) is past the end; this PDF has \(count == 1 ? "1 page" : "\(count) pages").")
        }
        if number < 1 { throw Problem("Pages count from 1, so there is no page 0.") }
        return number
    }

    private static func run(_ first: Int, _ last: Int) -> [Int] {
        first <= last ? Array(first...last) : (last...first).reversed()
    }
}
