import Foundation

/// Lists every character of a text, one to a line: its code point, the character, its name, its bytes
/// in UTF-8, its units in UTF-16 and what kind of thing it is. Characters that cannot be seen, and
/// letters of another alphabet that pass for Latin ones, are said so in plain words and marked. A
/// character made of several code points is one line, with its parts under it.
struct UnicodeInspector: TextTool {
    let info = ToolInfo(
        id: "unicode-inspector", name: "Unicode Inspector", summary: "See every character, and find the ones that hide.",
        group: .developer, symbol: "eye.fill",
        words: [
            "invisible", "hidden", "zero width", "code point", "utf-8", "utf-16", "bytes", "characters", "homoglyph", "look-alike",
            "non-breaking", "nbsp", "bom", "byte order mark", "bidi", "emoji", "combining", "control",
        ]
    )
    let table = true
    let slots = [TextSlot(key: "text", label: "Text", prompt: "Type or paste text to see what is really in it.")]

    /// How many lines of characters are listed. A longer text is counted to its end, but only this
    /// much of it is written out.
    static let most = 1000
    /// How many of the called-out characters past the end of the list are still shown.
    static let later = 100

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard !text.isEmpty else { return TextResult() }
        let context = Context(text)
        var rows: [Row] = [], far: [Row] = []
        var characters = 0, codes = 0, hidden = 0, listed = 0, farCount = 0
        var offset = 0

        for character in text {
            characters += 1
            let scalars = character.unicodeScalars
            // Plain ASCII is most of most texts, and needs no looking up.
            if let only = scalars.first, only.value < 0x80, scalars.count == 1, rows.count >= Self.most {
                codes += 1
                offset += 1
                if UnicodeInspector.hidden(only) != nil {
                    hidden += 1
                    farCount += 1
                    if far.count < Self.later { far += UnicodeInspector.rows(for: [Part(only, context, at: offset - 1)], at: characters) }
                }
                continue
            }
            let parts = UnicodeInspector.parts(of: character, at: offset, in: context)
            codes += parts.count
            offset += parts.count
            let odd = parts.filter { $0.flag != nil }.count
            hidden += odd
            if rows.count < Self.most {
                rows += UnicodeInspector.rows(for: parts)
                listed = characters
            } else if odd > 0 {
                farCount += 1
                if far.count < Self.later { far += UnicodeInspector.rows(for: parts, at: characters) }
            }
        }

        // The columns are as wide as what is in them.
        let all = rows + far
        let widths = (
            name: max(all.map(\.name.count).max() ?? 0, 4), utf8: max(all.map(\.utf8.count).max() ?? 0, 5),
            utf16: max(all.map(\.utf16.count).max() ?? 0, 6)
        )
        func pad(_ text: String, _ width: Int) -> String { text + String(repeating: " ", count: max(width - text.count, 0)) }
        func line(_ row: Row) -> String {
            // A remark has no columns.
            if row.name.isEmpty, row.kind.isEmpty { return row.code }
            // A tab after the character itself, so that a wide one does not push the rest of its line along.
            return pad(row.code, 11) + row.glyph + "\t" + pad(row.name, widths.name) + "  " + pad(row.utf8, widths.utf8) + "  "
                + pad(row.utf16, widths.utf16) + "  " + row.kind
        }
        var lines: [String] = [], marks: [Mark] = [], length = 0
        func add(_ text: String, _ kind: Mark.Kind? = nil) {
            if let kind, !text.isEmpty { marks.append(Mark(range: NSRange(location: length, length: text.utf16.count), kind: kind)) }
            lines.append(text)
            length += text.utf16.count + 1
        }
        add("Code point  \t" + pad("Name", widths.name) + "  " + pad("UTF-8", widths.utf8) + "  " + pad("UTF-16", widths.utf16) + "  Kind", .quiet)
        for row in rows { add(line(row), row.mark) }
        if listed < characters {
            let more = characters - listed
            add("")
            add("And \(UnicodeInspector.grouped(more)) more \(more == 1 ? "character" : "characters"), not listed.", .quiet)
            if farCount > 0 {
                add("\(UnicodeInspector.grouped(farCount)) of them \(farCount == 1 ? "is" : "are") called out. \(farCount > Self.later ? "The first of them" : (farCount == 1 ? "It is this one" : "They are these")):", .quiet)
                for row in far { add(line(row), row.mark) }
            }
        }
        return TextResult(
            text: lines.joined(separator: "\n"), status: UnicodeInspector.status(characters: characters, codes: codes, hidden: hidden),
            marks: marks
        )
    }

    // MARK: What is said about a character

    /// Why a code point is called out: it cannot be seen, or it passes for a Latin letter.
    enum Flag { case hidden, alike }

    /// One code point of a character, and what there is to say about it.
    struct Part {
        let scalar: Unicode.Scalar
        /// What kind of thing it is. For one that is called out, what is odd about it.
        let kind: String
        let flag: Flag?

        init(_ scalar: Unicode.Scalar, kind: String, flag: Flag? = nil) {
            self.scalar = scalar
            self.kind = kind
            self.flag = flag
        }

        /// A code point that is a character by itself.
        fileprivate init(_ scalar: Unicode.Scalar, _ context: Context, at offset: Int) {
            if let odd = UnicodeInspector.hidden(scalar) {
                self.init(scalar, kind: odd, flag: .hidden)
            } else if UnicodeInspector.isMark(scalar) {
                self.init(scalar, kind: "Mark with no letter", flag: .hidden)
            } else if let latin = UnicodeInspector.alikes[scalar.value], context.passes(scalar, at: offset) {
                self.init(scalar, kind: "Looks like Latin \(latin)", flag: .alike)
            } else {
                self.init(scalar, kind: UnicodeInspector.kind(scalar))
            }
        }
    }

    /// The code points of one character, each with its kind. `offset` is how many code points come
    /// before it in the text.
    fileprivate static func parts(of character: Character, at offset: Int, in context: Context) -> [Part] {
        let scalars = Array(character.unicodeScalars)
        if scalars.count == 1 { return [Part(scalars[0], context, at: offset)] }
        // A flag of a part of a country: a black flag, letters that cannot be seen, and an end.
        let tagged = scalars[0].value == 0x1F3F4 && scalars.last?.value == 0xE007F
        return scalars.enumerated().map { index, scalar in
            let value = scalar.value, before = index > 0 ? scalars[index - 1] : nil
            // Some of what cannot be seen is doing its proper work inside a character, and is not called out.
            if value == 0x200D, index + 1 < scalars.count, draws(scalars[index + 1]), !isMark(scalars[index + 1]) {
                return Part(scalar, kind: "Joiner")
            }
            if value == 0xFE0F || value == 0xFE0E, before?.properties.isEmoji == true {
                return Part(scalar, kind: value == 0xFE0F ? "Picture form" : "Text form")
            }
            if scalar.properties.isVariationSelector, let before, before.properties.isIdeographic || (0x1820...0x18AA).contains(before.value) {
                return Part(scalar, kind: "Variant form")
            }
            if tagged, (0xE0020...0xE007F).contains(value) { return Part(scalar, kind: "Flag code") }
            if let odd = hidden(scalar) { return Part(scalar, kind: odd, flag: .hidden) }
            if isMark(scalar), isMark(scalars[0]) || !draws(scalars[0]) { return Part(scalar, kind: "Mark with no letter", flag: .hidden) }
            if let latin = alikes[value], context.passes(scalar, at: offset + index) { return Part(scalar, kind: "Looks like Latin \(latin)", flag: .alike) }
            if scalar.properties.isEmoji, index + 1 < scalars.count, scalars[index + 1].value == 0xFE0F, value > 0x7F { return Part(scalar, kind: "Emoji") }
            return Part(scalar, kind: kind(scalar))
        }
    }

    /// What kind of thing a code point is, in a word or two.
    static func kind(_ scalar: Unicode.Scalar) -> String {
        let properties = scalar.properties
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return "Letter"
        case .nonspacingMark, .spacingMark, .enclosingMark: return "Mark"
        case .decimalNumber: return "Digit"
        case .letterNumber, .otherNumber: return "Number"
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return "Punctuation"
        case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            if properties.isEmojiModifier { return "Skin tone" }
            if (0x1F1E6...0x1F1FF).contains(scalar.value) { return "Flag letter" }
            return properties.isEmojiPresentation ? "Emoji" : "Symbol"
        case .spaceSeparator: return "Space"
        case .lineSeparator, .paragraphSeparator: return "Line break"
        case .control: return scalar.value == 0x09 ? "Tab" : (scalar.value == 0x0A || scalar.value == 0x0D ? "Line break" : "Control")
        case .format: return "Format"
        case .surrogate: return "Surrogate"
        case .privateUse: return "Private use"
        case .unassigned: return properties.isNoncharacterCodePoint ? "Not a character" : "Not assigned"
        @unknown default: return "Other"
        }
    }

    /// What to say of a code point that cannot be seen, or that is blank but is not the usual space.
    /// Nil for everything else. Tabs, line breaks and the usual space are ordinary.
    static func hidden(_ scalar: Unicode.Scalar) -> String? {
        let value = scalar.value
        switch value {
        case 0x09, 0x0A, 0x0D, 0x20: return nil
        case 0x21...0x7E: return nil
        case 0x00AD: return "Invisible hyphen"
        case 0x200B: return "Invisible space"
        case 0x200C: return "Invisible, keeps letters apart"
        case 0x200D: return "Invisible joiner"
        case 0x2060: return "Invisible, stops a line break"
        case 0xFEFF: return "Invisible byte order mark"
        case 0x200E, 0x200F, 0x061C: return "Invisible direction mark"
        case 0x202A...0x202E, 0x2066...0x2069: return "Invisible, changes direction"
        case 0x2028, 0x2029: return "Invisible line break"
        case 0x2800: return "Blank, not a space"
        case 0x115F, 0x1160, 0x3164, 0xFFA0: return "Blank letter"
        case 0xE0020: return "Invisible, stands for a space"
        case 0xE0021...0xE007E: return "Invisible, stands for \(Character(Unicode.Scalar(value - 0xE0000) ?? " "))"
        default: break
        }
        let properties = scalar.properties
        switch properties.generalCategory {
        case .control: return "Control character"
        case .spaceSeparator: return "Not the usual space"
        case .format where shownFormats.contains(value): return nil
        case .format: return "Invisible"
        default: return properties.isDefaultIgnorableCodePoint ? "Invisible" : nil
        }
    }

    /// The few formatting characters that are drawn: signs that sit before a number in Arabic and
    /// other scripts.
    private static let shownFormats: Set<UInt32> = [0x0600, 0x0601, 0x0602, 0x0603, 0x0604, 0x0605, 0x06DD, 0x070F, 0x0890, 0x0891, 0x08E2, 0x110BD, 0x110CD]

    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return !scalar.properties.isDefaultIgnorableCodePoint
        default: return false
        }
    }

    /// Whether a code point puts ink on the page by itself.
    static func draws(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .spaceSeparator, .lineSeparator, .paragraphSeparator, .surrogate, .unassigned: return false
        case .format: return shownFormats.contains(scalar.value)
        default: return hidden(scalar) == nil
        }
    }

    /// The name Unicode gives a code point. Control characters have none there, so the names they
    /// have always gone by are given.
    static func name(_ scalar: Unicode.Scalar) -> String {
        if let name = scalar.properties.name { return name }
        let value = Int(scalar.value)
        switch scalar.properties.generalCategory {
        case .control:
            if value < controls.count { return controls[value] }
            return value == 0x7F ? "DELETE" : (value == 0x85 ? "NEXT LINE" : "CONTROL")
        case .privateUse: return "PRIVATE USE"
        default: return scalar.properties.isNoncharacterCodePoint ? "NOT A CHARACTER" : "NOT ASSIGNED"
        }
    }

    private static let controls = [
        "NULL", "START OF HEADING", "START OF TEXT", "END OF TEXT", "END OF TRANSMISSION", "ENQUIRY", "ACKNOWLEDGE", "BELL", "BACKSPACE", "TAB",
        "LINE FEED", "LINE TABULATION", "FORM FEED", "CARRIAGE RETURN", "SHIFT OUT", "SHIFT IN", "DATA LINK ESCAPE", "DEVICE CONTROL ONE",
        "DEVICE CONTROL TWO", "DEVICE CONTROL THREE", "DEVICE CONTROL FOUR", "NEGATIVE ACKNOWLEDGE", "SYNCHRONOUS IDLE",
        "END OF TRANSMISSION BLOCK", "CANCEL", "END OF MEDIUM", "SUBSTITUTE", "ESCAPE", "FILE SEPARATOR", "GROUP SEPARATOR", "RECORD SEPARATOR",
        "UNIT SEPARATOR",
    ]

    // MARK: Look-alikes

    /// Letters of other alphabets that are drawn the same as a Latin letter, or near enough to pass
    /// for it, and the Latin letter each passes for.
    static let alikes: [UInt32: Character] = {
        var table: [UInt32: Character] = [:]
        func add(_ theirs: String, _ latin: String) {
            for (scalar, letter) in zip(theirs.unicodeScalars, latin) { table[scalar.value] = letter }
        }
        // Cyrillic, small and capital.
        add("\u{430}\u{441}\u{435}\u{43E}\u{440}\u{445}\u{443}\u{455}\u{456}\u{458}\u{4BB}\u{501}\u{51B}\u{51D}\u{4CF}", "aceopxysijhdqwl")
        add("\u{410}\u{412}\u{415}\u{41A}\u{41C}\u{41D}\u{41E}\u{420}\u{421}\u{422}\u{425}\u{405}\u{406}\u{408}\u{51A}\u{51C}\u{4C0}", "ABEKMHOPCTXSIJQWI")
        // Greek.
        add("\u{3BF}\u{3BD}\u{3F2}\u{3F3}", "ovcj")
        add("\u{391}\u{392}\u{395}\u{396}\u{397}\u{399}\u{39A}\u{39C}\u{39D}\u{39F}\u{3A1}\u{3A4}\u{3A5}\u{3A7}", "ABEZHIKMNOPTYX")
        // Armenian.
        add("\u{585}\u{57D}\u{578}\u{570}", "ounh")
        return table
    }()

    /// The alphabets the look-alikes come from, by where they sit in Unicode.
    private static func alphabet(_ value: UInt32) -> Int? {
        switch value {
        case 0x0400...0x052F: return 0
        case 0x0370...0x03FF, 0x1F00...0x1FFF: return 1
        case 0x0530...0x058F: return 2
        default: return nil
        }
    }

    /// Whether something that is neither a letter nor a mark still leaves a word in one piece:
    /// joiners, soft hyphens and selectors do, and so they cannot be used to split a disguise.
    private static func holdsWord(_ scalar: Unicode.Scalar) -> Bool {
        [0x00AD, 0x034F, 0x200C, 0x200D, 0x2060].contains(scalar.value) || scalar.properties.isVariationSelector
    }

    private static func isLatin(_ value: UInt32) -> Bool {
        switch value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x24F, 0x1E00...0x1EFF: return true
        default: return false
        }
    }

    /// What a look-alike is judged by: whether the text is written in Latin letters, which other
    /// alphabets are really being written in it, and which look-alikes sit in a word among Latin
    /// letters. A Cyrillic "а" in Russian is only a letter; in "pаypal" it is a disguise.
    fileprivate struct Context {
        private var latin = false
        /// The alphabets that have letters here which no one would take for Latin.
        private var real: Set<Int> = []
        /// Where the look-alikes inside words with Latin letters are, counted in code points.
        private var mixed: Set<Int> = []

        init(_ text: String) {
            var latin = false, real: Set<Int> = [], mixed: Set<Int> = []
            var word: [Int] = [], wordLatin = false, index = 0
            func end() {
                if wordLatin, !word.isEmpty { mixed.formUnion(word) }
                word.removeAll(keepingCapacity: true)
                wordLatin = false
            }
            for scalar in text.unicodeScalars {
                let value = scalar.value
                defer { index += 1 }
                if value < 0x80 {
                    let letter = value | 0x20
                    if letter >= 0x61, letter <= 0x7A {
                        latin = true
                        wordLatin = true
                    } else if wordLatin || !word.isEmpty {
                        end()
                    }
                } else if UnicodeInspector.alikes[value] != nil {
                    word.append(index)
                } else if UnicodeInspector.isLatin(value) {
                    latin = true
                    wordLatin = true
                } else if let alphabet = UnicodeInspector.alphabet(value), scalar.properties.isAlphabetic {
                    real.insert(alphabet)
                } else if !scalar.properties.isAlphabetic, !UnicodeInspector.isMark(scalar), !UnicodeInspector.holdsWord(scalar) {
                    end()
                }
            }
            end()
            self.latin = latin
            self.real = real
            self.mixed = mixed
        }

        /// Whether the look-alike at this place passes for a Latin letter here.
        func passes(_ scalar: Unicode.Scalar, at offset: Int) -> Bool {
            if mixed.contains(offset) { return true }
            guard latin, let alphabet = UnicodeInspector.alphabet(scalar.value) else { return false }
            return !real.contains(alphabet)
        }
    }

    // MARK: The lines

    /// One line of the list.
    fileprivate struct Row {
        var code: String
        var glyph: String
        var name: String
        var utf8: String
        var utf16: String
        var kind: String
        var mark: Mark.Kind?
    }

    /// The lines for one character: one for the character, and under it one for each of its code
    /// points if it has several. `place` is which character of the text it is, said when it is given.
    fileprivate static func rows(for parts: [Part], at place: Int? = nil) -> [Row] {
        let spot = place.map { ", character \(grouped($0))" } ?? ""
        func row(_ part: Part, inside: Bool) -> Row {
            let text = String(part.scalar)
            return Row(
                code: (inside ? "  " : "") + code(part.scalar), glyph: glyph([part]), name: UnicodeInspector.name(part.scalar),
                utf8: text.utf8.map { hex(UInt32($0), 2) }.joined(separator: " "),
                utf16: text.utf16.map { hex(UInt32($0), 4) }.joined(separator: " "),
                kind: part.kind + (inside ? "" : spot), mark: part.flag != nil ? .found : (inside ? .quiet : nil)
            )
        }
        guard parts.count > 1, let first = parts.first else { return parts.map { row($0, inside: false) } }

        let scalars = parts.map(\.scalar), text = String(String.UnicodeScalarView(scalars))
        let unseen = parts.filter { $0.flag == .hidden }.count
        var title = UnicodeInspector.name(first.scalar) + " + \(parts.count - 1) more"
        var sort = first.flag == nil ? first.kind : UnicodeInspector.kind(first.scalar)
        let whole = text.precomposedStringWithCanonicalMapping.unicodeScalars
        if scalars.map(\.value) == [0x0D, 0x0A] {
            title = "CARRIAGE RETURN + LINE FEED"
        } else if scalars.count == 2, scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) {
            // Two letters of a country make its flag.
            title = "Flag: " + String(scalars.compactMap { Unicode.Scalar($0.value - 0x1F1E6 + 0x41).map(Character.init) })
            sort = "Flag"
        } else if first.scalar.value == 0x1F3F4, parts.contains(where: { $0.kind == "Flag code" }) {
            title = "Flag: " + String(scalars.dropFirst().dropLast().compactMap { Unicode.Scalar($0.value - 0xE0000).map(Character.init) })
            sort = "Flag"
        } else if whole.count == 1, let one = whole.first, unseen == 0 {
            // The same character can also be written as one code point. That one's name says what it is.
            title = UnicodeInspector.name(one)
        } else if parts.contains(where: { $0.kind == "Emoji" || $0.kind == "Skin tone" }) || (scalars.last?.value == 0x20E3 && first.scalar.properties.isEmoji) {
            sort = "Emoji"
        }
        if let alike = parts.first(where: { $0.flag == .alike }) { sort = alike.kind }
        if unseen == parts.count {
            sort = first.kind
        } else if unseen > 0 {
            sort += " with \(unseen) hidden"
        }
        let top = Row(
            code: "\(parts.count) parts", glyph: glyph(parts), name: title, utf8: "\(text.utf8.count) bytes", utf16: "\(text.utf16.count) units",
            kind: sort + spot, mark: parts.contains { $0.flag != nil } ? .found : nil
        )
        // A character can be given any number of marks. Only so many are listed.
        let shown = parts.prefix(32).map { row($0, inside: true) }
        guard parts.count > shown.count else { return [top] + shown }
        let rest = Row(code: "  and \(parts.count - shown.count) more", glyph: " ", name: "", utf8: "", utf16: "", kind: "", mark: .quiet)
        return [top] + shown + [rest]
    }

    /// What is drawn for a character in its own column. What cannot be seen and should not be there
    /// is left out, a mark with no letter sits on a dotted ring, and where there is nothing to draw
    /// there is a space. Nothing that could turn the line round or break it is ever written here.
    /// A skin tone alone sits on the ring too: it would otherwise join the space before it, be drawn
    /// out of its column and push the name along.
    private static func glyph(_ parts: [Part]) -> String {
        let kept = parts.filter { $0.flag != .hidden || isMark($0.scalar) }.map(\.scalar)
        guard let first = kept.first, draws(first) else { return " " }
        return (isMark(first) || first.properties.isEmojiModifier ? "\u{25CC}" : "") + String(String.UnicodeScalarView(kept))
    }

    private static func code(_ scalar: Unicode.Scalar) -> String { "U+" + hex(scalar.value, 4) }

    private static func hex(_ value: UInt32, _ width: Int) -> String {
        let digits = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(width - digits.count, 0)) + digits
    }

    /// A number with commas between the thousands.
    static func grouped(_ number: Int) -> String {
        var digits = String(number), parts: [String] = []
        while digits.count > 3 {
            parts.insert(String(digits.suffix(3)), at: 0)
            digits.removeLast(3)
        }
        return ([digits] + parts).joined(separator: ",")
    }

    // MARK: The display

    /// The few words for the display: how many characters, how many code points, and how many of
    /// those hide, by not being seen or by passing for another. Large numbers are cut short, and
    /// then the code points left out, until it fits.
    static func status(characters: Int, codes: Int, hidden: Int) -> String {
        func short(_ number: Int) -> String {
            if number < 10_000 { return String(number) }
            if number < 1_000_000 { return "\(number / 1000)K" }
            let tenths = number / 100_000
            return tenths < 100 && tenths % 10 != 0 ? "\(tenths / 10).\(tenths % 10)M" : "\(tenths / 10)M"
        }
        func words(_ write: (Int) -> String, codes shown: Bool) -> String {
            var parts = ["\(write(characters)) \(characters == 1 ? "CHAR" : "CHARS")", "\(write(hidden)) HIDDEN"]
            if shown { parts.insert("\(write(codes)) \(codes == 1 ? "CODE" : "CODES")", at: 1) }
            return parts.joined(separator: " · ")
        }
        let tries = [words({ String($0) }, codes: true), words(short, codes: true), words(short, codes: false)]
        return tries.first { $0.count <= 32 } ?? String(tries[2].prefix(32))
    }
}
