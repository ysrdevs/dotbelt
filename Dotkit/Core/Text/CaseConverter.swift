import Foundation

/// Changes the capitals in a text: all capitals, none, the way titles or sentences are written, or one
/// of the ways programmers join words into a name. The programmer ones make one name from each line.
struct CaseConverter: TextTool {
    let info = ToolInfo(
        id: "case-converter", name: "Case Converter", summary: "Switch text between capitals, Title Case, camelCase and more.",
        group: .text, symbol: "textformat",
        words: ["uppercase", "lowercase", "capitals", "capitalize", "snake", "kebab", "camel", "pascal", "constant"]
    )
    let slots = [TextSlot(key: "text", label: "Text", prompt: "Type or paste text here")]
    let options = [
        Option(
            key: "case", label: "Change to",
            kind: .pick([
                ("upper", "UPPER CASE"), ("lower", "lower case"), ("title", "Title Case"), ("sentence", "Sentence case"),
                ("camel", "camelCase"), ("pascal", "PascalCase"), ("snake", "snake_case"), ("kebab", "kebab-case"),
                ("constant", "CONSTANT_CASE"),
            ]),
            start: "upper", hint: "camelCase and the ones after it make one name from each line."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard !text.isEmpty else { return TextResult() }
        let kind = settings["case"]
        let pieces = Prose.pieces(text)
        let written: String
        switch kind {
        case "lower": written = text.lowercased()
        case "title": written = pieces.map { CaseConverter.title($0.line) + $0.ending }.joined()
        case "sentence": written = pieces.map { CaseConverter.sentence($0.line) + $0.ending }.joined()
        case "camel", "pascal", "snake", "kebab", "constant":
            written = pieces.map { CaseConverter.name($0.line, as: kind) + $0.ending }.joined()
        default: written = text.uppercased()
        }
        let names = [
            "lower": "LOWER CASE", "title": "TITLE CASE", "sentence": "SENTENCE CASE", "camel": "CAMEL CASE",
            "pascal": "PASCAL CASE", "snake": "SNAKE CASE", "kebab": "KEBAB CASE", "constant": "CONSTANT CASE",
        ]
        return TextResult(text: written, status: "\(names[kind] ?? "UPPER CASE") · \(Prose.count(pieces.count, "line").uppercased())")
    }

    /// A line cut into words and what lies between them. An apostrophe inside a word belongs to it.
    static func parts(_ line: Substring) -> [(text: Substring, word: Bool)] {
        var parts: [(text: Substring, word: Bool)] = []
        var start = line.startIndex, index = line.startIndex, inWord = false
        func lettered(_ character: Character) -> Bool { character.isLetter || character.isNumber }
        while index < line.endIndex {
            let character = line[index], next = line.index(after: index)
            var word = lettered(character)
            if !word, inWord, character == "'" || character == "\u{2019}", next < line.endIndex, lettered(line[next]) {
                word = true
            }
            if word != inWord {
                if start < index { parts.append((line[start..<index], inWord)) }
                start = index
                inWord = word
            }
            index = next
        }
        if start < line.endIndex { parts.append((line[start...], inWord)) }
        return parts
    }

    private static func capital(_ word: Substring) -> String {
        word.prefix(1).uppercased() + word.dropFirst().lowercased()
    }

    /// Whether what lies between two words ends a sentence: a full stop, ! ? or colon, then a space.
    private static func ends(_ gap: Substring, colon: Bool) -> Bool {
        var stop = false
        for character in gap {
            if character == "." || character == "!" || character == "?" || character == "\u{2026}" || (colon && character == ":") {
                stop = true
            } else if character.isWhitespace {
                if stop { return true }
            } else if !"\"')]\u{201D}\u{2019}".contains(character) {
                stop = false
            }
        }
        return false
    }

    /// Every word with a capital, except the small joining words, which keep one only at the start or
    /// end of a line or after a full stop or colon.
    static func title(_ line: Substring) -> String {
        let parts = self.parts(line)
        let last = parts.lastIndex { $0.word }
        var written = "", lead = true
        for (index, part) in parts.enumerated() {
            if part.word {
                let lower = part.text.lowercased()
                written += !lead && index != last && small.contains(lower) ? lower : capital(part.text)
                lead = false
            } else {
                written += part.text
                if ends(part.text, colon: true) { lead = true }
            }
        }
        return written
    }

    /// Small letters, with a capital at the start of each line and sentence, and for "I".
    static func sentence(_ line: Substring) -> String {
        var written = "", lead = true
        for part in parts(line) {
            if part.word {
                let lower = part.text.lowercased()
                let me = lower == "i" || lower.hasPrefix("i'") || lower.hasPrefix("i\u{2019}")
                written += lead || me ? capital(part.text) : lower
                lead = false
            } else {
                written += part.text
                if ends(part.text, colon: false) { lead = true }
            }
        }
        return written
    }

    /// The words of a line, however they were joined: by spaces, hyphens, underscores or capitals.
    /// "helloWorld", "hello_world" and "Hello World" all give "hello" and "world".
    static func words(_ line: Substring) -> [String] {
        let characters = Array(line)
        var words: [String] = [], word = ""
        for (index, character) in characters.enumerated() {
            if character == "'" || character == "\u{2019}" { continue }
            guard character.isLetter || character.isNumber else {
                if !word.isEmpty { words.append(word) }
                word = ""
                continue
            }
            if let before = word.last, character.isUppercase {
                // A capital starts a word after a small letter or a digit, and so does the last capital
                // of a run when a small letter follows it: "HTTPServer" is "HTTP" and "Server".
                let smallNext = index + 1 < characters.count && characters[index + 1].isLowercase
                if before.isLowercase || before.isNumber || (before.isUppercase && smallNext) {
                    words.append(word)
                    word = ""
                }
            }
            word.append(character)
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    /// One name made from the words of a line. Spaces at the start of the line are kept, and a line
    /// with no words in it stays as it is.
    static func name(_ line: Substring, as kind: String) -> String {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let words = self.words(line)
        if words.isEmpty { return String(line) }
        let name: String
        switch kind {
        case "camel":
            name = words.enumerated().map { $0.offset == 0 ? $0.element.lowercased() : capital($0.element[...]) }.joined()
        case "pascal": name = words.map { capital($0[...]) }.joined()
        case "kebab": name = words.map { $0.lowercased() }.joined(separator: "-")
        case "constant": name = words.map { $0.uppercased() }.joined(separator: "_")
        default: name = words.map { $0.lowercased() }.joined(separator: "_")
        }
        return indent + name
    }

    private static let small: Set<String> = [
        "a", "an", "and", "as", "at", "but", "by", "for", "in", "nor", "of", "on", "or", "per", "the", "to", "up",
        "via", "vs",
    ]
}
