import Foundation

/// Shows a whole number in binary, octal, decimal and hexadecimal, as the signed number its bits spell
/// in 8, 16, 32 and 64 bits, and as the character it stands for. Several numbers, one on each line, make
/// a table. Numbers of any size are worked out exactly.
struct NumberBases: TextTool {
    let info = ToolInfo(
        id: "number-bases", name: "Number Bases", summary: "See a number in binary, octal, decimal and hex.",
        group: .developer, symbol: "01.square.fill",
        words: ["binary", "hexadecimal", "octal", "decimal", "radix", "convert", "bits", "two's complement", "signed", "ascii", "unicode"]
    )
    let table = true
    let slots = [TextSlot(key: "text", label: "Numbers", prompt: "Such as 255, 0xFF, 0b1111 or -42. One on each line.")]
    let options = [
        Option(
            key: "from", label: "Read as",
            kind: .pick([("auto", "Auto"), ("2", "Binary"), ("8", "Octal"), ("10", "Decimal"), ("16", "Hexadecimal")]), start: "auto",
            hint: "Auto goes by the start of the number: 0x is hexadecimal, 0b binary, 0o octal, and anything else decimal."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let lines = (input["text"] ?? "").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let typed = lines.enumerated().filter { $0.element.contains { !$0.isWhitespace } }
        guard !typed.isEmpty else { return TextResult() }
        var numbers: [Number] = []
        for (index, line) in typed {
            do {
                numbers.append(try NumberBases.read(String(line), from: settings["from"]))
            } catch {
                let several = typed.count > 1
                return TextResult(
                    text: (several ? "Line \(index + 1): " : "") + error.localizedDescription,
                    status: several ? "MISTAKE AT LINE \(index + 1)" : "NOT A NUMBER", failed: true
                )
            }
        }
        return numbers.count == 1 ? NumberBases.sheet(numbers[0]) : NumberBases.table(numbers)
    }

    /// A number as it was typed: its sign, its size, and the base it was read in.
    struct Number {
        var negative: Bool
        var size: Whole
        var base: Int

        func written(_ base: Int) -> String { (negative ? "-" : "") + size.written(base: base) }

        /// Binary in groups of four, filled out with zeros to whole groups.
        var binary: String {
            var digits = Array(size.written(base: 2))
            digits.insert(contentsOf: repeatElement("0", count: (4 - digits.count % 4) % 4), at: 0)
            var groups: [String] = []
            for start in stride(from: 0, to: digits.count, by: 4) { groups.append(String(digits[start..<(start + 4)])) }
            return (negative ? "-" : "") + groups.joined(separator: " ")
        }

        /// The number as `width` bits: the bits in hexadecimal, and the signed number they spell. Nil if
        /// it does not fit. A negative number is held the usual way, as two's complement.
        func signed(_ width: Int) -> (value: String, bits: String)? {
            guard let small = size.small else { return nil }
            let most: UInt64 = width == 64 ? .max : (1 << UInt64(width)) - 1, half: UInt64 = 1 << UInt64(width - 1)
            var pattern = small
            if negative {
                guard small <= half else { return nil }
                pattern = (0 &- small) & most
            } else if small > most {
                return nil
            }
            let value = pattern >= half ? "-" + String((0 &- pattern) & most) : String(pattern)
            let digits = String(pattern, radix: 16, uppercase: true)
            return (value, String(repeating: "0", count: width / 4 - digits.count) + digits)
        }

        /// The narrowest of 8, 16, 32 and 64 bits that holds the number.
        var narrowest: Int? { [8, 16, 32, 64].first { signed($0) != nil } }

        /// The character with this number, if there is one: the character itself when it can be seen,
        /// its number as Unicode writes it, and its name.
        var character: String? {
            guard !negative, let small = size.small, small <= 0x10FFFF, let scalar = Unicode.Scalar(UInt32(small)) else { return nil }
            let code = "U+" + String(repeating: "0", count: max(0, 4 - String(small, radix: 16).count)) + String(small, radix: 16, uppercase: true)
            if small < 32 || small == 127 { return "\(code)  \(small == 127 ? "DEL" : NumberBases.controls[Int(small)]), a control character" }
            guard let name = scalar.properties.name else { return nil }
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator, .format, .control, .nonspacingMark, .enclosingMark, .spacingMark:
                return "\(code)  \(name)"
            default:
                return "\(Character(scalar))  \(code)  \(name)"
            }
        }
    }

    private static let controls = [
        "NUL", "SOH", "STX", "ETX", "EOT", "ENQ", "ACK", "BEL", "BS", "TAB", "LF", "VT", "FF", "CR", "SO", "SI", "DLE", "DC1", "DC2",
        "DC3", "DC4", "NAK", "SYN", "ETB", "CAN", "EM", "SUB", "ESC", "FS", "GS", "RS", "US",
    ]
    private static let names = [2: "binary", 8: "octal", 10: "decimal", 16: "hexadecimal"]

    /// The number a line of text spells. `from` is "auto" or a base.
    static func read(_ line: String, from: String) throws -> Number {
        var text = Substring(line.trimmingCharacters(in: .whitespaces))
        var negative = false
        if let sign = text.first, sign == "-" || sign == "+" || sign == "\u{2212}" {
            negative = sign != "+"
            text = text.dropFirst().drop { $0 == " " }
        }
        let shown = String(text)
        func prefixed(_ text: Substring) -> (base: Int, rest: Substring)? {
            let start = text.prefix(2).lowercased()
            guard let base = ["0x": 16, "0b": 2, "0o": 8][start] else { return nil }
            return (base, text.dropFirst(2))
        }
        /// The digits of a number in a base, or the first character that is not one. Spaces and
        /// underscores between digits are let through, and commas between decimal ones.
        func digits(_ text: Substring, _ base: Int) -> (values: [UInt8], wrong: Character?) {
            var values: [UInt8] = []
            for character in text {
                if character == "_" || character == " " || (character == "," && base == 10) { continue }
                guard character.isASCII, let value = character.hexDigitValue, value < base else { return (values, character) }
                values.append(UInt8(value))
            }
            return (values, nil)
        }

        var base = Int(from) ?? 10, body = text
        if from == "auto" || names[base] == nil {
            base = 10
            if let found = prefixed(text) { (base, body) = found }
        } else if let found = prefixed(text) {
            // A prefix for the base chosen is taken off. One for another base wins only if the number
            // cannot be read in the base chosen: 0b11 is a fine hexadecimal number.
            if found.base == base { body = found.rest } else if digits(text, base).wrong != nil { (base, body) = found }
        }

        let read = digits(body, base)
        if let wrong = read.wrong {
            if wrong == "." || (wrong == "," && base != 10) {
                throw Problem("\"\(shown)\" is not a whole number. Only whole numbers can be shown in other bases.")
            }
            // Letters with no prefix are most likely hexadecimal, which is never guessed at.
            let hint = base == 10 && body == text && digits(text, 16).wrong == nil ? " If it is hexadecimal, write 0x\(shown)." : ""
            throw Problem("\"\(shown)\" cannot be read as \(names[base] ?? "a number"): \"\(wrong)\" is not \(base == 8 ? "an" : "a") \(names[base] ?? "") digit.\(hint)")
        }
        guard !read.values.isEmpty else { throw Problem(shown.isEmpty ? "There is a sign here but no number." : "\"\(shown)\" has no digits in it.") }
        guard read.values.count <= longest else {
            throw Problem("This number has \(read.values.count) digits. The longest this tool takes is \(longest).")
        }
        let size = Whole(digits: read.values, base: UInt32(base))
        return Number(negative: negative && !size.isZero, size: size, base: base)
    }

    /// The most digits a number may have.
    static let longest = 1024

    /// One number, written every way.
    private static func sheet(_ number: Number) -> TextResult {
        var rows = [
            ("Decimal", number.written(10)), ("Hexadecimal", number.written(16)), ("Octal", number.written(8)), ("Binary", number.binary),
        ]
        if let character = number.character { rows.append(("Character", character)) }
        rows.append(("", ""))
        let fits = [8, 16, 32, 64].compactMap { width in number.signed(width).map { (width, $0) } }
        let widest = fits.map { $0.1.value.count }.max() ?? 0
        for (width, signed) in fits {
            rows.append(("Signed \(width)-bit", signed.value + String(repeating: " ", count: widest - signed.value.count + 2) + signed.bits))
        }
        if fits.isEmpty { rows.append(("Too large for 64 bits.", "")) }

        var text = "", marks: [Mark] = []
        for (label, value) in rows {
            if !text.isEmpty { text += "\n" }
            guard !label.isEmpty else { continue }
            marks.append(Mark(range: NSRange(location: text.utf16.count, length: label.utf16.count), kind: .quiet))
            text += value.isEmpty ? label : label + String(repeating: " ", count: 15 - label.count) + value
        }
        let bits = max(number.size.bits, 1)
        return TextResult(
            text: text, status: "READ AS \((names[number.base] ?? "").uppercased()) · \(bits) \(bits == 1 ? "BIT" : "BITS")", marks: marks
        )
    }

    /// Several numbers, one to a row.
    private static func table(_ numbers: [Number]) -> TextResult {
        var rows = [["Decimal", "Hex", "Octal", "Binary", "Signed", "Character"]]
        for number in numbers {
            var signed = ""
            if let width = number.narrowest, let found = number.signed(width) {
                // The other face of the same bits: what a negative number is held as, or the negative
                // number that a number with its top bit set also spells.
                if number.negative { signed = "\(found.bits) in \(width) bits" } else if found.value.hasPrefix("-") { signed = "\(found.value) in \(width) bits" }
            }
            rows.append([number.written(10), number.written(16), number.written(8), number.binary, signed, number.character ?? ""])
        }
        let widths = (0..<5).map { column in rows.map { $0[column].count }.max() ?? 0 }
        let lines = rows.map { row -> String in
            var line = ""
            for (column, cell) in row.enumerated() {
                line += cell
                if column < 5 { line += String(repeating: " ", count: widths[column] - cell.count + 2) }
            }
            return line.replacingOccurrences(of: " +$", with: "", options: .regularExpression)
        }
        return TextResult(
            text: lines.joined(separator: "\n"), status: "\(numbers.count) NUMBERS",
            marks: [Mark(range: NSRange(location: 0, length: lines[0].utf16.count), kind: .quiet)]
        )
    }

    /// A whole number of any size, zero or more, kept as digits in base 2 to the 32nd, smallest first.
    struct Whole {
        private(set) var parts: [UInt32] = []

        /// From digits in a base, largest first.
        init(digits: [UInt8], base: UInt32) {
            for digit in digits {
                var carry = UInt64(digit)
                for index in parts.indices {
                    let value = UInt64(parts[index]) * UInt64(base) + carry
                    parts[index] = UInt32(truncatingIfNeeded: value)
                    carry = value >> 32
                }
                if carry > 0 { parts.append(UInt32(carry)) }
            }
        }

        var isZero: Bool { parts.isEmpty }

        /// How many bits it takes to write.
        var bits: Int { parts.last.map { (parts.count - 1) * 32 + 32 - $0.leadingZeroBitCount } ?? 0 }

        /// The number itself, when it fits in 64 bits.
        var small: UInt64? {
            guard parts.count <= 2 else { return nil }
            return UInt64(parts.count > 1 ? parts[1] : 0) << 32 | UInt64(parts.first ?? 0)
        }

        /// Divides by a small number and gives back what is left over.
        private mutating func divide(by divisor: UInt32) -> UInt32 {
            var rest: UInt64 = 0
            for index in parts.indices.reversed() {
                let value = rest << 32 | UInt64(parts[index])
                parts[index] = UInt32(value / UInt64(divisor))
                rest = value % UInt64(divisor)
            }
            while parts.last == 0 { parts.removeLast() }
            return UInt32(rest)
        }

        /// The number in base 2, 8, 10 or 16, with capital letters.
        func written(base: Int) -> String {
            guard !parts.isEmpty else { return "0" }
            // Several digits are taken off at a time: nine of decimal, ten of octal, seven of hexadecimal.
            let (chunk, width): (UInt32, Int) = base == 10 ? (1_000_000_000, 9) : base == 8 ? (1 << 30, 10) : base == 16 ? (1 << 28, 7) : (1 << 31, 31)
            var rest = self, pieces: [String] = []
            while !rest.parts.isEmpty {
                var digits = String(rest.divide(by: chunk), radix: base, uppercase: true)
                if !rest.parts.isEmpty { digits = String(repeating: "0", count: width - digits.count) + digits }
                pieces.append(digits)
            }
            return pieces.reversed().joined()
        }
    }
}
