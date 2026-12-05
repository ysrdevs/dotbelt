import Foundation

/// Release notes as they are written on GitHub, made readable: the simple Markdown of headings, lists, bold,
/// code and links, read into plain pieces for the window to set in its own type. Anything else is shown as
/// the plain text it is.
enum UpdateNotes {
    enum Block: Equatable {
        case heading(Int, String)
        case paragraph(String)
        /// `marker` is nil for a bullet, "1." for a numbered entry, "✓" or "○" for a task.
        case entry(level: Int, marker: String?, text: String)
        case code(String)
        case quote(String)
        case rule
    }

    /// A run of words set one way.
    struct Span: Equatable {
        var text: String
        var bold = false
        var italic = false
        var struck = false
        var code = false
        /// Where the words lead. Only ever an https page.
        var link: URL?
    }

    // MARK: Blocks

    static func blocks(_ markdown: String) -> [Block] {
        var text = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Comments are for whoever edits the release, not for whoever reads it.
        while let open = text.range(of: "<!--") {
            let close = text.range(of: "-->", range: open.upperBound..<text.endIndex)
            text.removeSubrange(open.lowerBound..<(close?.upperBound ?? text.endIndex))
        }
        var blocks: [Block] = []
        var paragraph: [String] = []
        // True while lines can still belong to the block before them: no empty line has come between.
        var open = false
        // How far in the entries of the list being read start, outermost first: an entry further in than the
        // one before it is one level deeper, however many spaces the writer used for that.
        var indents: [Int] = []

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }

        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix(3))
                var code: [String] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                let indent = code.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
                blocks.append(.code(code.map { String($0.dropFirst(min(indent, $0.count))) }.joined(separator: "\n")))
                open = false
                indents = []
                continue
            }
            if trimmed.isEmpty {
                flush()
                open = false
                continue
            }
            if let (level, title) = heading(trimmed) {
                flush()
                blocks.append(.heading(level, title))
                open = false
                indents = []
                continue
            }
            let bare = trimmed.replacingOccurrences(of: " ", with: "")
            if bare.count >= 3, let first = bare.first, "-*_".contains(first), bare.allSatisfy({ $0 == first }) {
                flush()
                blocks.append(.rule)
                open = false
                indents = []
                continue
            }
            if let (marker, rest) = entry(trimmed) {
                flush()
                let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                while let last = indents.last, last >= indent { indents.removeLast() }
                blocks.append(.entry(level: min(indents.count, 3), marker: marker, text: rest))
                indents.append(indent)
                open = true
                continue
            }
            if trimmed.hasPrefix(">") {
                flush()
                let words = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                if open, case .quote(let before)? = blocks.last {
                    blocks[blocks.count - 1] = .quote(before + " " + words)
                } else {
                    blocks.append(.quote(words))
                }
                open = true
                indents = []
                continue
            }
            // A line of words: more of the entry above it, or of a paragraph.
            if open, paragraph.isEmpty, case .entry(let level, let marker, let before)? = blocks.last {
                blocks[blocks.count - 1] = .entry(level: level, marker: marker, text: before + " " + trimmed)
            } else {
                paragraph.append(trimmed)
                open = true
                indents = []
            }
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> (Int, String)? {
        let marks = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(marks) else { return nil }
        let rest = line.dropFirst(marks)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var title = rest.trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("#") { title.removeLast() }
        return (marks, title.trimmingCharacters(in: .whitespaces))
    }

    private static func entry(_ line: String) -> (String?, String)? {
        if let first = line.first, "-*+".contains(first), line.dropFirst().first == " " {
            let rest = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            for (box, marker) in [("[ ]", "○"), ("[x]", "✓"), ("[X]", "✓")] where rest.hasPrefix(box + " ") {
                return (marker, rest.dropFirst(4).trimmingCharacters(in: .whitespaces))
            }
            return (nil, rest)
        }
        let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
        let after = line.dropFirst(digits.count)
        if (1...3).contains(digits.count), let mark = after.first, mark == "." || mark == ")", after.dropFirst().first == " " {
            return ("\(digits).", after.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    // MARK: The words of one block

    /// The words of one block without their marks: what is bold, slanted, struck out, code, or a link.
    static func spans(_ text: String) -> [Span] {
        var out: [Span] = []
        let characters = Array(text)
        let count = characters.count
        var run = Span(text: "")
        var buffer = ""

        func add(_ span: Span) {
            guard !span.text.isEmpty else { return }
            if var last = out.last, last.bold == span.bold, last.italic == span.italic, last.struck == span.struck, last.code == span.code, last.link == span.link {
                last.text += span.text
                out[out.count - 1] = last
            } else {
                out.append(span)
            }
        }
        func flush() {
            var span = run
            span.text = buffer
            add(span)
            buffer = ""
        }
        func find(_ needle: [Character], from start: Int) -> Int? {
            guard !needle.isEmpty, start <= count - needle.count else { return nil }
            var at = start
            while at <= count - needle.count {
                if Array(characters[at..<(at + needle.count)]) == needle { return at }
                at += 1
            }
            return nil
        }
        func link(_ words: String, to address: String) {
            flush()
            var span = run
            span.text = words
            // Only a link to an https page can be followed. Any other keeps its words and leads nowhere.
            if let url = URL(string: address), url.scheme == "https", url.host?.isEmpty == false { span.link = url }
            add(span)
        }

        var index = 0
        while index < count {
            let character = characters[index]
            let next: Character? = index + 1 < count ? characters[index + 1] : nil
            let before: Character? = index > 0 ? characters[index - 1] : nil

            if character == "\\", let next, next.isPunctuation || next.isSymbol {
                buffer.append(next)
                index += 2
                continue
            }
            if character == "`" {
                let ticks = characters[index...].prefix(while: { $0 == "`" }).count
                if let close = find(Array(repeating: "`", count: ticks), from: index + ticks) {
                    flush()
                    var span = Span(text: String(characters[(index + ticks)..<close]).trimmingCharacters(in: .whitespaces))
                    span.code = true
                    add(span)
                    index = close + ticks
                    continue
                }
            }
            if character == "*" || character == "_" {
                let length = characters[index...].prefix(while: { $0 == character }).count
                let after: Character? = index + length < count ? characters[index + length] : nil
                var opens = after.map { !$0.isWhitespace } ?? false
                var closes = before.map { !$0.isWhitespace } ?? false
                // An underscore inside a word is part of the word: snake_case stays as it is.
                if character == "_" {
                    if let before, before.isLetter || before.isNumber { opens = false }
                    if let after, after.isLetter || after.isNumber { closes = false }
                }
                let wantsBold = length >= 2, wantsItalic = length == 1 || length == 3
                let marks = Array(repeating: character, count: min(length, 3))
                let closing = (!wantsBold || run.bold) && (!wantsItalic || run.italic)
                if closing, closes {
                    flush()
                    if wantsBold { run.bold = false }
                    if wantsItalic { run.italic = false }
                    index += marks.count
                    continue
                }
                if !closing, opens, find(marks, from: index + marks.count) != nil {
                    flush()
                    if wantsBold { run.bold = true }
                    if wantsItalic { run.italic = true }
                    index += marks.count
                    continue
                }
                buffer.append(contentsOf: marks)
                index += marks.count
                continue
            }
            if character == "~", next == "~", run.struck || find(["~", "~"], from: index + 2) != nil {
                flush()
                run.struck.toggle()
                index += 2
                continue
            }
            // A picture has no place here: its description stands in for it.
            let picture = character == "!" && next == "["
            if character == "[" || picture {
                let start = index + (picture ? 2 : 1)
                if let close = find(["]", "("], from: start), let end = find([")"], from: close + 2) {
                    let words = String(characters[start..<close])
                    guard !words.contains("[") else {
                        buffer.append(character)
                        index += 1
                        continue
                    }
                    let address = String(characters[(close + 2)..<end]).split(separator: " ").first.map(String.init) ?? ""
                    if picture {
                        buffer.append(words)
                    } else {
                        link(words.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: ""), to: address)
                    }
                    index = end + 1
                    continue
                }
            }
            if character == "h", before.map({ !$0.isLetter && !$0.isNumber }) ?? true, String(characters[index..<min(index + 8, count)]) == "https://" {
                var end = index
                while end < count, !characters[end].isWhitespace, characters[end] != "<", characters[end] != ">" { end += 1 }
                while end > index + 8, ".,;:!?)]'\"".contains(characters[end - 1]) { end -= 1 }
                let address = String(characters[index..<end])
                link(address, to: address)
                index = end
                continue
            }
            if character == "<", let close = find([">"], from: index + 1), close - index <= 80 {
                let tag = String(characters[(index + 1)..<close]).lowercased()
                let name = tag.drop(while: { $0 == "/" }).prefix(while: { $0.isLetter || $0.isNumber })
                if tag.hasPrefix("https://") {
                    let address = String(characters[(index + 1)..<close])
                    link(address, to: address)
                    index = close + 1
                    continue
                }
                if !name.isEmpty, name.first?.isLetter == true {
                    // A tag of a web page: a line break is kept, the rest is dropped.
                    if name == "br" { buffer.append("\n") }
                    index = close + 1
                    continue
                }
            }
            buffer.append(character)
            index += 1
        }
        flush()
        return out
    }

    /// The words alone.
    static func plain(_ text: String) -> String {
        spans(text).map(\.text).joined()
    }
}
