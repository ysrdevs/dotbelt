import Foundation

/// Tidies or shrinks XML, and says exactly where it is wrong. Everything is kept as it was written:
/// comments, CDATA, instructions, the declaration, the DOCTYPE, namespaces, the order of attributes and
/// entities such as &amp;. Only the spaces and line breaks between tags are changed, and only inside
/// elements that hold nothing but other elements. Where text is mixed with tags, or stands alone in its
/// tag, it is left exactly as it is, since its spaces may matter.
struct XMLFormatter: TextTool {
    let info = ToolInfo(
        id: "xml-formatter", name: "XML Formatter", summary: "Tidy, shrink and check XML, with the place of any mistake.",
        group: .developer, symbol: "chevron.left.forwardslash.chevron.right",
        words: ["pretty", "minify", "validate", "beautify", "indent", "svg", "html", "rss", "well-formed"]
    )
    let slots = [TextSlot(key: "text", label: "XML", prompt: "Paste XML here")]
    let options = [
        Option(key: "do", label: "Do", kind: .pick([("tidy", "Tidy"), ("shrink", "Shrink")]), start: "tidy"),
        Option(
            key: "indent", label: "Indent", kind: .pick([("2", "2"), ("4", "4"), ("tab", "Tab")]), start: "2",
            when: { $0["do"] != "shrink" }
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard text.contains(where: { !$0.isWhitespace }) else { return TextResult() }
        do {
            let document = try Document(text)
            let indent = settings["indent"] == "tab" ? "\t" : String(repeating: " ", count: max(settings.whole("indent"), 1))
            let written = document.written(indent: settings["do"] == "shrink" ? nil : indent)
            let lines = written.utf8.reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
            return TextResult(text: written, status: "VALID · \(lines) \(lines == 1 ? "LINE" : "LINES")")
        } catch let mistake as JSONMistake {
            return TextResult(
                text: "\(mistake.what) at line \(mistake.line), column \(mistake.column).",
                status: "MISTAKE AT LINE \(mistake.line)", failed: true
            )
        } catch {
            return TextResult(text: "This is not XML.", status: "NOT XML", failed: true)
        }
    }

    /// XML read into its pieces, each remembered by where it stands in the text, so that it can be
    /// written out again exactly.
    struct Document {
        fileprivate enum Kind { case declaration, instruction, comment, doctype, cdata, open, close, empty, text }

        fileprivate struct Piece {
            let kind: Kind
            let range: Range<Int>
            /// The name of a tag.
            var name = 0..<0
            /// Each attribute of a tag: its name, and its value with the quotes it was written in.
            var attributes: [(name: Range<Int>, value: Range<Int>)] = []
            /// For an opening tag, where its closing tag is among the pieces.
            var partner = -1
            /// For an opening tag, whether what is inside must be kept exactly as written.
            var asWritten = false
        }

        /// An element that is open while reading: what has been found inside it so far.
        private struct Open {
            let piece: Int
            var tags = false, words = false
            let keep: Bool
        }

        private let bytes: [UInt8]
        private var pieces: [Piece] = []

        init(_ text: String) throws {
            var clean: [UInt8] = []
            clean.reserveCapacity(text.utf8.count)
            var last: UInt8 = 0
            for byte in text.utf8 {
                // Windows and old Mac line breaks become plain ones, as an XML reader would make them.
                if byte == 13 { clean.append(10) } else if !(byte == 10 && last == 13) { clean.append(byte) }
                last = byte
            }
            if clean.starts(with: [0xEF, 0xBB, 0xBF]) { clean.removeFirst(3) }
            bytes = clean
            try read()
        }

        private func mistake(_ what: String, at place: Int) -> JSONMistake {
            var line = 1, column = 1
            for byte in bytes[..<min(place, bytes.count)] {
                if byte == 10 {
                    line += 1
                    column = 1
                } else if byte & 0xC0 != 0x80 {
                    column += 1
                }
            }
            return JSONMistake(what: what, line: line, column: column)
        }

        private func has(_ word: String, at place: Int) -> Bool {
            let wanted = Array(word.utf8)
            return place + wanted.count <= bytes.count && bytes[place..<(place + wanted.count)].elementsEqual(wanted)
        }

        private func find(_ word: String, from start: Int) -> Int? {
            let wanted = Array(word.utf8)
            var index = start
            while index + wanted.count <= bytes.count {
                if bytes[index] == wanted[0], bytes[index..<(index + wanted.count)].elementsEqual(wanted) { return index }
                index += 1
            }
            return nil
        }

        private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 }
        private static func startsName(_ byte: UInt8) -> Bool { (byte | 32) >= 97 && (byte | 32) <= 122 || byte == 95 || byte == 58 || byte >= 128 }
        private static func inName(_ byte: UInt8) -> Bool { startsName(byte) || (byte >= 48 && byte <= 57) || byte == 45 || byte == 46 }

        private func name(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

        /// Where the name that starts at `place` ends.
        private func nameEnd(_ place: Int) -> Int {
            var end = place
            guard end < bytes.count, Document.startsName(bytes[end]) else { return place }
            while end < bytes.count, Document.inName(bytes[end]) { end += 1 }
            return end
        }

        private mutating func read() throws {
            var index = 0
            var open: [Open] = []
            var rooted = false, hasDoctype = false
            let count = bytes.count
            func skipSpace() {
                while index < count, Document.isSpace(bytes[index]) { index += 1 }
            }

            while index < count {
                let start = index
                guard bytes[index] == 60 else {
                    while index < count, bytes[index] != 60 { index += 1 }
                    let blank = bytes[start..<index].allSatisfy(Document.isSpace)
                    if open.isEmpty {
                        if !blank, let first = (start..<index).first(where: { !Document.isSpace(bytes[$0]) }) {
                            throw mistake(rooted ? "Nothing but comments may follow the end of the outermost element" : "Text cannot stand outside the outermost element", at: first)
                        }
                    } else {
                        try checkText(start..<index, declared: hasDoctype)
                        if !blank { open[open.count - 1].words = true }
                    }
                    pieces.append(Piece(kind: .text, range: start..<index))
                    continue
                }

                if has("<?", at: index) {
                    let nameEnds = nameEnd(index + 2)
                    guard nameEnds > index + 2 else { throw mistake("A name is expected straight after <?", at: index + 2) }
                    guard let end = find("?>", from: nameEnds) else { throw mistake("This <? is never closed with ?>", at: index) }
                    let isDeclaration = name((index + 2)..<nameEnds).lowercased() == "xml"
                    if isDeclaration, pieces.contains(where: { $0.kind != .text }) || !open.isEmpty {
                        throw mistake("<?xml ... ?> can only be at the very start", at: index)
                    }
                    index = end + 2
                    pieces.append(Piece(kind: isDeclaration ? .declaration : .instruction, range: start..<index))
                    if !open.isEmpty { open[open.count - 1].tags = true }
                } else if has("<!--", at: index) {
                    guard let end = find("-->", from: index + 4) else { throw mistake("This comment is never closed with -->", at: index) }
                    if let twice = find("--", from: index + 4), twice < end {
                        throw mistake("Two hyphens in a row cannot be inside a comment", at: twice)
                    }
                    index = end + 3
                    pieces.append(Piece(kind: .comment, range: start..<index))
                    if !open.isEmpty { open[open.count - 1].tags = true }
                } else if has("<![CDATA[", at: index) {
                    guard !open.isEmpty else { throw mistake("CDATA cannot stand outside the outermost element", at: index) }
                    guard let end = find("]]>", from: index + 9) else { throw mistake("This CDATA is never closed with ]]>", at: index) }
                    index = end + 3
                    pieces.append(Piece(kind: .cdata, range: start..<index))
                    open[open.count - 1].words = true
                } else if has("<!DOCTYPE", at: index) {
                    guard !rooted, !hasDoctype, open.isEmpty else {
                        throw mistake("<!DOCTYPE can only come once, before the outermost element", at: index)
                    }
                    // It ends at the first > that is not in quotes or inside its square brackets.
                    var inside = false, end: Int?
                    index += 9
                    while index < count {
                        let byte = bytes[index]
                        if byte == 34 || byte == 39 {
                            guard let close = bytes[(index + 1)...].firstIndex(of: byte) else { break }
                            index = close
                        } else if has("<!--", at: index) {
                            guard let close = find("-->", from: index + 4) else { break }
                            index = close + 2
                        } else if byte == 91 {
                            inside = true
                        } else if byte == 93 {
                            inside = false
                        } else if byte == 62, !inside {
                            end = index
                            break
                        }
                        index += 1
                    }
                    guard let end else { throw mistake("This <!DOCTYPE is never closed with >", at: start) }
                    index = end + 1
                    hasDoctype = true
                    pieces.append(Piece(kind: .doctype, range: start..<index))
                } else if has("<!", at: index) {
                    throw mistake("After <! only a comment, CDATA or DOCTYPE can come", at: index)
                } else if has("</", at: index) {
                    let nameEnds = nameEnd(index + 2)
                    guard nameEnds > index + 2 else { throw mistake("A tag's name is expected straight after </", at: index + 2) }
                    index = nameEnds
                    skipSpace()
                    guard index < count, bytes[index] == 62 else { throw mistake("A > is expected to close this tag", at: index) }
                    index += 1
                    let closing = name((start + 2)..<nameEnds)
                    guard let last = open.popLast() else { throw mistake("</\(closing)> closes a tag that was never opened", at: start) }
                    let opened = pieces[last.piece]
                    guard name(opened.name) == closing else {
                        let line = mistake("", at: opened.range.lowerBound).line
                        throw mistake("</\(closing)> does not match <\(name(opened.name))>, which was opened on line \(line)", at: start)
                    }
                    pieces[last.piece].partner = pieces.count
                    // With no tags inside, what is there is text, even if it is only spaces. Text is kept as written.
                    pieces[last.piece].asWritten = last.words || !last.tags || last.keep
                    pieces.append(Piece(kind: .close, range: start..<index, name: (start + 2)..<nameEnds))
                    if open.isEmpty { rooted = true }
                } else {
                    let nameEnds = nameEnd(index + 1)
                    guard nameEnds > index + 1 else {
                        throw mistake("A < here does not start a tag. To write a real <, use &lt;", at: index)
                    }
                    if open.isEmpty, rooted { throw mistake("There can only be one outermost element, and a second starts here", at: index) }
                    var piece = Piece(kind: .open, range: start..<start, name: (index + 1)..<nameEnds)
                    var kind = Kind.open, keep = open.last?.keep ?? false
                    index = nameEnds
                    while true {
                        let before = index
                        skipSpace()
                        guard index < count else { throw mistake("This tag is never closed with >", at: start) }
                        if bytes[index] == 62 {
                            index += 1
                            break
                        }
                        if bytes[index] == 47 {
                            guard index + 1 < count, bytes[index + 1] == 62 else { throw mistake("A > is expected straight after /", at: index + 1) }
                            index += 2
                            kind = .empty
                            break
                        }
                        let attributeEnds = nameEnd(index)
                        guard attributeEnds > index else { throw mistake("An attribute's name, or > to close the tag, is expected here", at: index) }
                        guard index > before else { throw mistake("A space is needed before this attribute", at: index) }
                        let attribute = index..<attributeEnds
                        index = attributeEnds
                        skipSpace()
                        guard index < count, bytes[index] == 61 else {
                            throw mistake("An = and a value in quotes are expected after the attribute \(name(attribute))", at: index)
                        }
                        index += 1
                        skipSpace()
                        guard index < count, bytes[index] == 34 || bytes[index] == 39 else {
                            throw mistake("The value of \(name(attribute)) must be in quotes", at: index)
                        }
                        let quote = bytes[index], valueStart = index
                        index += 1
                        while index < count, bytes[index] != quote {
                            if bytes[index] == 60 { throw mistake("A < cannot be inside an attribute's value. Write &lt; instead", at: index) }
                            index += 1
                        }
                        guard index < count else { throw mistake("The value of \(name(attribute)) is never closed with a quote", at: valueStart) }
                        index += 1
                        try checkText((valueStart + 1)..<(index - 1), declared: hasDoctype, value: true)
                        let label = bytes[attribute]
                        if piece.attributes.contains(where: { bytes[$0.name].elementsEqual(label) }) {
                            throw mistake("The attribute \(name(attribute)) is given twice in the same tag", at: attribute.lowerBound)
                        }
                        piece.attributes.append((attribute, valueStart..<index))
                        if name(attribute) == "xml:space" { keep = name((valueStart + 1)..<(index - 1)) == "preserve" }
                    }
                    piece = Piece(kind: kind, range: start..<index, name: piece.name, attributes: piece.attributes)
                    if !open.isEmpty { open[open.count - 1].tags = true }
                    if kind == .open { open.append(Open(piece: pieces.count, keep: keep)) } else if open.isEmpty { rooted = true }
                    pieces.append(piece)
                }
            }
            if let last = open.last {
                let opened = pieces[last.piece]
                throw mistake("<\(name(opened.name))> is never closed", at: opened.range.lowerBound)
            }
            guard rooted else { throw mistake("There is no element here. XML needs one outermost element", at: count) }
        }

        /// Checks text, or the value of an attribute: each & must start a proper entity, and there must
        /// be nothing in it that XML does not let through.
        private func checkText(_ range: Range<Int>, declared: Bool, value: Bool = false) throws {
            var index = range.lowerBound
            while index < range.upperBound {
                let byte = bytes[index]
                if byte < 32, byte != 9, byte != 10 { throw mistake("This character cannot be in XML", at: index) }
                if byte == 93, !value, has("]]>", at: index), index + 3 <= range.upperBound {
                    throw mistake("]]> cannot stand in text. Write ]]&gt; instead", at: index)
                }
                guard byte == 38 else {
                    index += 1
                    continue
                }
                var end = index + 1
                if end < range.upperBound, bytes[end] == 35 {
                    end += 1
                    let hex = end < range.upperBound && bytes[end] == 120
                    if hex { end += 1 }
                    let digits = end
                    while end < range.upperBound, (bytes[end] >= 48 && bytes[end] <= 57) || (hex && (bytes[end] | 32) >= 97 && (bytes[end] | 32) <= 102) { end += 1 }
                    guard end > digits, end < range.upperBound, bytes[end] == 59 else {
                        throw mistake("A & here does not start a code such as &#38; or &amp;. To write a real &, use &amp;", at: index)
                    }
                } else {
                    end = nameEnd(end)
                    guard end > index + 1, end < range.upperBound, bytes[end] == 59 else {
                        throw mistake("A & here does not start an entity such as &amp;. To write a real &, use &amp;", at: index)
                    }
                    let entity = name((index + 1)..<end)
                    // Without a DOCTYPE to define more, XML knows five names.
                    if !declared, !["lt", "gt", "amp", "apos", "quot"].contains(entity) {
                        throw mistake("&\(entity); is not an entity XML knows by itself. It knows &lt; &gt; &amp; &apos; and &quot;", at: index)
                    }
                }
                index = end + 1
            }
        }

        /// The XML written out again. With an indent it is tidied, one tag to a line; with none it is
        /// shrunk on to as few lines as it can be. Nothing here calls itself, however deep the XML goes.
        func written(indent: String?) -> String {
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count + bytes.count / 4)
            let step = Array((indent ?? "").utf8)
            var depth = 0, index = 0
            func line() {
                guard indent != nil else { return }
                if !out.isEmpty { out.append(10) }
                for _ in 0..<depth { out.append(contentsOf: step) }
            }
            func tag(_ piece: Piece) {
                out.append(60)
                out.append(contentsOf: bytes[piece.name])
                for attribute in piece.attributes {
                    out.append(32)
                    out.append(contentsOf: bytes[attribute.name])
                    out.append(61)
                    out.append(contentsOf: bytes[attribute.value])
                }
                if piece.kind == .empty { out.append(47) }
                out.append(62)
            }
            func closing(_ piece: Piece) {
                out.append(contentsOf: [60, 47])
                out.append(contentsOf: bytes[piece.name])
                out.append(62)
            }
            while index < pieces.count {
                let piece = pieces[index]
                switch piece.kind {
                case .text:
                    // Only the spaces between tags can be met here; text that says something is inside
                    // an element kept as written, and is passed over with it.
                    break
                case .open:
                    line()
                    tag(piece)
                    if piece.asWritten, piece.partner > index {
                        let partner = pieces[piece.partner]
                        out.append(contentsOf: bytes[piece.range.upperBound..<partner.range.lowerBound])
                        closing(partner)
                        index = piece.partner
                    } else {
                        depth += 1
                    }
                case .close:
                    depth = max(depth - 1, 0)
                    line()
                    closing(piece)
                case .empty:
                    line()
                    tag(piece)
                case .declaration, .instruction, .comment, .doctype, .cdata:
                    line()
                    out.append(contentsOf: bytes[piece.range])
                }
                index += 1
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
}
