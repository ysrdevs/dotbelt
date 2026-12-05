import Foundation

/// Turns YAML into JSON, and JSON into YAML, with a YAML reader of its own. Keys keep their order and
/// numbers stay as they were written. Values are read by the core rules of YAML 1.2: only true and
/// false are true and false, so yes, no, on and off stay words. Several documents become a list.
struct YAMLJSON: TextTool {
    let info = ToolInfo(
        id: "yaml-json", name: "YAML to JSON", summary: "Turn YAML into JSON, or JSON into YAML.",
        group: .developer, symbol: "list.bullet.indent",
        words: ["yml", "convert", "config", "kubernetes", "docker", "compose", "front matter", "ansible"]
    )
    let slots = [TextSlot(key: "text", label: "YAML or JSON", prompt: "Paste YAML or JSON here")]
    let options = [
        Option(
            key: "turn", label: "Convert", kind: .pick([("json", "To JSON"), ("yaml", "To YAML")]), start: "json",
            hint: "Read by the rules of YAML 1.2: only true and false are true and false, so yes, no, on and off stay words."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard text.contains(where: { !$0.isWhitespace }) else { return TextResult() }
        func lines(_ text: String) -> String {
            let count = text.utf8.reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
            return "\(count) \(count == 1 ? "LINE" : "LINES")"
        }
        do {
            if settings["turn"] == "yaml" {
                var reader = JSONReader(text)
                let written = try YAMLJSON.yaml(try reader.document())
                return TextResult(text: written, status: "YAML · \(lines(written))")
            }
            var reader = Reader(text)
            let documents = try reader.stream()
            let value = documents.count == 1 ? documents[0] : documents.isEmpty ? JSONValue.plain("null") : .array(documents)
            let written = value.tidy(indent: "  ", depth: 0)
            return TextResult(text: written, status: (documents.count > 1 ? "\(documents.count) DOCUMENTS" : "JSON") + " · \(lines(written))")
        } catch let mistake as JSONMistake {
            // YAML pasted the wrong way round is said plainly, not as JSON with a mistake at its first letter.
            if let first = text.first(where: { !$0.isWhitespace }), first != "{", first != "[", YAMLJSON.holdsYAML(text) {
                return TextResult(text: "This looks like YAML already. Choose To JSON to turn it into JSON.", status: "NOT JSON", failed: true)
            }
            return TextResult(
                text: mistake.sentence,
                status: "MISTAKE AT LINE \(mistake.line)", failed: true
            )
        } catch let mistake as Mistake {
            return TextResult(text: "Line \(mistake.line): \(mistake.what).", status: "MISTAKE AT LINE \(mistake.line)", failed: true)
        } catch {
            return TextResult(text: error.localizedDescription, status: "CANNOT BE YAML", failed: true)
        }
    }

    /// Whether this reads as YAML with a map or a list in it, which is what YAML is nearly always for.
    private static func holdsYAML(_ text: String) -> Bool {
        var reader = Reader(text)
        guard let documents = try? reader.stream(), let first = documents.first else { return false }
        if case .plain = first { return documents.count > 1 }
        return true
    }

    /// Something wrong in YAML, and the line it is on.
    struct Mistake: Error {
        let what: String
        let line: Int
    }
}

// MARK: Reading YAML

extension YAMLJSON {
    /// Reads YAML: maps and lists set out by their indent or written in brackets, text plain or in
    /// quotes, blocks of text after | and >, comments, several documents, and anchors with the aliases
    /// and << that use them.
    struct Reader {
        private let s: [UInt8]
        private var pos = 0
        // What each anchor stands for, and how large it is. Anchors that are still being read are
        // in `unfinished`, so that one used inside itself is caught.
        private var anchors: [String: JSONValue] = [:], sizes: [String: Int] = [:], unfinished: Set<String> = []
        /// How many values have been made, counting each use of an alias as all it stands for.
        private var made = 0

        /// How deep maps and lists may nest, and how much may be made in all. Aliases can make a
        /// small text stand for an endless one.
        private static let deepest = 100, most = 1_000_000

        init(_ text: String) {
            var clean: [UInt8] = []
            clean.reserveCapacity(text.utf8.count)
            var last: UInt8 = 0
            for byte in text.utf8 {
                if byte == 13 { clean.append(10) } else if !(byte == 10 && last == 13) { clean.append(byte) }
                last = byte
            }
            if clean.starts(with: [0xEF, 0xBB, 0xBF]) { clean.removeFirst(3) }
            s = clean
        }

        private func mistake(_ what: String, at place: Int? = nil) -> Mistake {
            var line = 1
            for byte in s[..<min(place ?? pos, s.count)] where byte == 10 { line += 1 }
            return Mistake(what: what, line: line)
        }

        private static func isGap(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }
        private func ends(_ place: Int) -> Bool { place >= s.count || s[place] == 32 || s[place] == 9 || s[place] == 10 }

        private func column(_ place: Int) -> Int {
            var start = place
            while start > 0, s[start - 1] != 10 { start -= 1 }
            return place - start
        }

        /// Whether a document mark, --- or ..., stands here at the start of a line.
        private func isMark(_ place: Int) -> Bool {
            guard place + 3 <= s.count, place == 0 || s[place - 1] == 10, ends(place + 3) else { return false }
            return (s[place] == 45 && s[place + 1] == 45 && s[place + 2] == 45) || (s[place] == 46 && s[place + 1] == 46 && s[place + 2] == 46)
        }

        private func isDash(_ place: Int) -> Bool { place < s.count && s[place] == 45 && ends(place + 1) }
        private func isQuestion(_ place: Int) -> Bool { place < s.count && s[place] == 63 && ends(place + 1) }

        /// Whether text written without quotes may start with what stands here.
        private func startsPlain(_ place: Int) -> Bool {
            guard place < s.count else { return false }
            let byte = s[place]
            if byte == 45 || byte == 63 || byte == 58 { return !ends(place + 1) }
            return !Reader.signs[Int(byte)]
        }

        /// The signs that mean something to YAML at the start of a value, and those that do inside brackets.
        private static let signs: [Bool] = {
            var table = [Bool](repeating: false, count: 256)
            for byte in ",[]{}#&*!|>'\"%@`".utf8 { table[Int(byte)] = true }
            return table
        }()
        private static func isBracket(_ byte: UInt8) -> Bool { byte == 44 || byte == 91 || byte == 93 || byte == 123 || byte == 125 }

        /// Steps over spaces, comments and empty lines to the next thing written, and gives the column
        /// it stands in. Nil at the end of the text.
        private mutating func nextContent() throws -> Int? {
            var crossed = false, tab = false
            while pos < s.count {
                let byte = s[pos]
                if byte == 32 {
                    pos += 1
                } else if byte == 9 {
                    tab = true
                    pos += 1
                } else if byte == 10 {
                    crossed = true
                    tab = false
                    pos += 1
                } else if byte == 35 {
                    while pos < s.count, s[pos] != 10 { pos += 1 }
                } else {
                    if crossed, tab { throw mistake("A tab cannot be used to indent a line. Use spaces") }
                    return column(pos)
                }
            }
            return nil
        }

        // MARK: Documents

        /// Every document in the text.
        mutating func stream() throws -> [JSONValue] {
            var documents: [JSONValue] = []
            var begun = false
            while let col = try nextContent() {
                if col == 0, s[pos] == 37, !begun {
                    // A directive such as %YAML 1.2 says nothing that changes the values.
                    while pos < s.count, s[pos] != 10 { pos += 1 }
                } else if isMark(pos), s[pos] == 46 {
                    pos += 3
                    if begun { documents.append(.plain("null")) }
                    begun = false
                } else if isMark(pos) {
                    if begun { documents.append(.plain("null")) }
                    pos += 3
                    begun = true
                    forget()
                    while pos < s.count, Reader.isGap(s[pos]) { pos += 1 }
                    if pos < s.count, s[pos] != 10, s[pos] != 35 {
                        // The document starts on the line of its mark: "--- text" or "--- |".
                        documents.append(try value(under: -1, after: .mark, depth: 0))
                        begun = false
                        try endDocument()
                    }
                } else {
                    if !begun { forget() }
                    documents.append(try node(col, under: -1, depth: 0))
                    begun = false
                    try endDocument()
                }
            }
            if begun { documents.append(.plain("null")) }
            return documents
        }

        /// Anchors belong to the document they are in.
        private mutating func forget() {
            anchors = [:]
            sizes = [:]
            unfinished = []
        }

        /// After a document, only a mark or the end of the text may come.
        private mutating func endDocument() throws {
            guard try nextContent() != nil, !isMark(pos) else { return }
            throw mistake("This line does not belong to what is above it. Check how far it is indented")
        }

        // MARK: Values

        private enum After { case key, dash, mark }

        private struct Props {
            var anchor: String?
            var tag: String?
        }

        /// Reads an anchor such as &base and a tag such as !!str, in either order, if they stand here.
        private mutating func properties() throws -> Props {
            var props = Props()
            while pos < s.count, s[pos] == 38 || s[pos] == 33 {
                let start = pos
                pos += 1
                if s[start] == 33, pos < s.count, s[pos] == 60 {
                    while pos < s.count, s[pos] != 62, s[pos] != 10 { pos += 1 }
                    if pos < s.count, s[pos] == 62 { pos += 1 }
                } else {
                    while pos < s.count, !ends(pos), !Reader.isBracket(s[pos]) { pos += 1 }
                }
                let word = String(decoding: s[start..<pos], as: UTF8.self)
                if s[start] == 38 {
                    guard word.count > 1 else { throw mistake("A name is expected straight after &", at: start) }
                    props.anchor = String(word.dropFirst())
                } else {
                    props.tag = word
                }
                while pos < s.count, Reader.isGap(s[pos]) { pos += 1 }
            }
            return props
        }

        /// Notes what an anchor stands for, once all of it has been read.
        private mutating func note(_ anchor: String?, _ value: JSONValue, since before: Int) {
            guard let anchor else { return }
            unfinished.remove(anchor)
            anchors[anchor] = value
            sizes[anchor] = made - before + 1
        }

        /// Reads the value that follows a key's colon, a list's dash or a document's mark: on the rest
        /// of the line or, when nothing is there, on the lines below. `indent` is the column of the
        /// key or the dash; what is below must be indented further to belong to it.
        private mutating func value(under indent: Int, after: After, depth: Int) throws -> JSONValue {
            guard depth < Reader.deepest else { throw mistake("This is nested too deeply") }
            while pos < s.count, Reader.isGap(s[pos]) { pos += 1 }
            let before = made
            let props = try properties()
            if let anchor = props.anchor { unfinished.insert(anchor) }
            var result: JSONValue
            if pos >= s.count || s[pos] == 10 || s[pos] == 35 {
                // Nothing more on this line: the value is below, or there is none.
                if let col = try nextContent(), !isMark(pos), col > indent {
                    result = try node(col, under: indent, depth: depth, tag: props.tag)
                } else if pos < s.count, !isMark(pos), after == .key, column(pos) == indent, isDash(pos) {
                    // A list may sit at the same indent as the key it belongs to.
                    result = try sequence(indent, depth: depth + 1)
                } else {
                    result = scalar("", plain: true, tag: props.tag)
                }
            } else if after != .key, isDash(pos) {
                result = try sequence(column(pos), depth: depth + 1)
            } else if after != .key, isQuestion(pos) || isKey(pos) {
                result = try mapping(column(pos), depth: depth + 1)
            } else {
                result = try inline(under: indent, after: after, tag: props.tag, depth: depth)
            }
            note(props.anchor, result, since: before)
            return result
        }

        /// Reads what starts at the first thing written on a line: a list, a map, or a single value.
        private mutating func node(_ col: Int, under indent: Int, depth: Int, tag: String? = nil) throws -> JSONValue {
            guard depth < Reader.deepest else { throw mistake("This is nested too deeply") }
            if isDash(pos) { return try sequence(col, depth: depth + 1) }
            if isQuestion(pos) || isKey(pos) { return try mapping(col, depth: depth + 1) }
            let before = made
            let props = try properties()
            if let anchor = props.anchor { unfinished.insert(anchor) }
            var result: JSONValue
            if pos >= s.count || s[pos] == 10 || s[pos] == 35 {
                // An anchor or a tag on a line of its own belongs to what is below it.
                guard props.anchor != nil || props.tag != nil else { return scalar("", plain: true, tag: tag) }
                if let next = try nextContent(), !isMark(pos), next > indent {
                    result = try node(next, under: indent, depth: depth + 1, tag: props.tag ?? tag)
                } else {
                    result = scalar("", plain: true, tag: props.tag ?? tag)
                }
            } else {
                result = try inline(under: indent, after: .dash, tag: props.tag ?? tag, depth: depth)
            }
            note(props.anchor, result, since: before)
            return result
        }

        /// Reads a value that is not a map or a list set out by indent: text, a block of text, an
        /// alias, or a map or list in brackets.
        private mutating func inline(under indent: Int, after: After, tag: String?, depth: Int) throws -> JSONValue {
            let byte = s[pos]
            switch byte {
            case 124, 62:
                return scalar(try block(under: indent), plain: false, tag: tag)
            case 91, 123:
                let result = byte == 91 ? try flowSequence(depth: depth + 1) : try flowMapping(depth: depth + 1)
                try endLine(after: byte == 91 ? "list" : "map")
                return result
            case 42:
                let result = try alias()
                try endLine(after: "alias")
                return result
            case 34, 39:
                let result = scalar(try quoted(), plain: false, tag: tag)
                try endLine(after: "text in quotes")
                return result
            default:
                if isDash(pos) { throw mistake("A list cannot start on the same line as its key. Start it on the next line") }
                guard startsPlain(pos) else {
                    let sign = String(decoding: [byte], as: UTF8.self)
                    throw mistake("A value cannot start with \(sign). If it is text, put it in quotes")
                }
                return scalar(try plain(under: indent), plain: true, tag: tag)
            }
        }

        /// After a value that has a clear end, only a comment may follow on its line.
        private mutating func endLine(after what: String) throws {
            let end = pos
            while pos < s.count, Reader.isGap(s[pos]) { pos += 1 }
            guard pos < s.count, s[pos] != 10, !(s[pos] == 35 && pos > end) else { return }
            throw mistake(s[pos] == 58 ? "A second colon here would make this \(what) a key, which cannot be on the same line as another" : "Something follows this \(what) on the same line")
        }

        /// A value of one piece, as JSON writes it. Text without quotes is read by the core rules of
        /// YAML 1.2; a tag such as !!str or !!int can say otherwise.
        private mutating func scalar(_ text: String, plain: Bool, tag: String?) -> JSONValue {
            made += 1
            if tag == "!!str" || tag == "!" || tag == "!!binary" { return .plain(CSVJSON.quoted(text)) }
            if plain || tag == "!!int" || tag == "!!float" || tag == "!!bool" || tag == "!!null" { return .plain(Reader.resolved(text)) }
            return .plain(CSVJSON.quoted(text))
        }

        /// What text written without quotes is: null, true or false, a number, or just text. The
        /// answer is how JSON writes it.
        static func resolved(_ text: String) -> String {
            switch text {
            case "", "~", "null", "Null", "NULL": return "null"
            case "true", "True", "TRUE": return "true"
            case "false", "False", "FALSE": return "false"
            default: break
            }
            guard let first = text.utf8.first, (first >= 48 && first <= 57) || first == 43 || first == 45 || first == 46 else {
                return CSVJSON.quoted(text)
            }
            // Octal after 0o and hexadecimal after 0x are whole numbers too. JSON has only decimal.
            for (prefix, base) in [("0o", 8), ("0x", 16)] where text.hasPrefix(prefix) && text.count > 2 && text.count <= NumberBases.longest {
                let digits = text.dropFirst(2).compactMap { $0.isASCII ? $0.hexDigitValue : nil }.filter { $0 < base }
                if digits.count == text.count - 2 { return NumberBases.Whole(digits: digits.map(UInt8.init), base: UInt32(base)).written(base: 10) }
            }
            // A whole number keeps its digits; one with a point or an exponent keeps everything but a
            // leading + or zeros, which JSON does not allow.
            let digits = text.utf8.dropFirst(first == 43 || first == 45 ? 1 : 0)
            if !digits.isEmpty, digits.allSatisfy({ $0 >= 48 && $0 <= 57 }) { return PlistJSON.whole(text) ?? CSVJSON.quoted(text) }
            return PlistJSON.decimal(text) ?? CSVJSON.quoted(text)
        }

        /// The text of a value that is to be a key, which JSON wants as text.
        private func keyText(_ value: JSONValue, at place: Int) throws -> String {
            guard case .plain(let written) = value else { throw mistake("A key that is a list or a map cannot be written in JSON", at: place) }
            return written.hasPrefix("\"") ? CSVJSON.unquoted(written) : written
        }

        private mutating func alias() throws -> JSONValue {
            let start = pos
            pos += 1
            while pos < s.count, !ends(pos), !Reader.isBracket(s[pos]) { pos += 1 }
            let name = String(decoding: s[(start + 1)..<pos], as: UTF8.self)
            guard !name.isEmpty else { throw mistake("A name is expected straight after *", at: start) }
            if unfinished.contains(name) { throw mistake("The anchor &\(name) is used inside itself, which JSON cannot hold", at: start) }
            guard let value = anchors[name] else { throw mistake("There is no anchor &\(name) above for *\(name) to stand for", at: start) }
            made += sizes[name] ?? 1
            guard made <= Reader.most else { throw mistake("The aliases here repeat one another more than can be written out", at: start) }
            return value
        }

        // MARK: Maps and lists set out by indent

        /// The pairs of a map as they are gathered. A key written twice is a mistake, but a key
        /// brought in by << gives way to one written in the map itself.
        private struct Pairs {
            var list: [(key: String, value: JSONValue)] = []
            private var places: [String: Int] = [:]
            private var own: Set<String> = []

            /// Adds a key written in the map itself. False if it was written there before.
            mutating func add(_ text: String, _ value: JSONValue) -> Bool {
                guard own.insert(text).inserted else { return false }
                if let place = places[text] {
                    list[place].value = value
                } else {
                    places[text] = list.count
                    list.append((CSVJSON.quoted(text), value))
                }
                return true
            }

            /// Adds what << brings in: the keys of another map, or of each map in a list, that this
            /// map does not have yet. False if what was given is not that.
            mutating func merge(_ value: JSONValue) -> Bool {
                switch value {
                case .object(let pairs):
                    for pair in pairs {
                        let text = CSVJSON.unquoted(pair.key)
                        guard places[text] == nil else { continue }
                        places[text] = list.count
                        list.append(pair)
                    }
                    return true
                case .array(let maps):
                    for map in maps {
                        guard case .object = map, merge(map) else { return false }
                    }
                    return true
                case .plain:
                    return false
                }
            }
        }

        /// Whether a key, with its colon, starts here on this line.
        private func isKey(_ place: Int) -> Bool {
            var index = place
            // An anchor or a tag may stand before the key.
            while index < s.count, s[index] == 38 || s[index] == 33 {
                while index < s.count, !ends(index) { index += 1 }
                while index < s.count, Reader.isGap(s[index]) { index += 1 }
            }
            guard index < s.count, s[index] != 10 else { return false }
            switch s[index] {
            case 34:
                index += 1
                while index < s.count, s[index] != 34, s[index] != 10 { index += s[index] == 92 ? 2 : 1 }
                guard index < s.count, s[index] == 34 else { return false }
                index += 1
            case 39:
                index += 1
                while index < s.count, s[index] != 10 {
                    if s[index] == 39 {
                        guard index + 1 < s.count, s[index + 1] == 39 else { break }
                        index += 1
                    }
                    index += 1
                }
                guard index < s.count, s[index] == 39 else { return false }
                index += 1
            case 42:
                while index < s.count, !ends(index) { index += 1 }
            case 91, 123:
                // A list or a map in brackets, all on this line, which may turn out to be a key.
                var open = 0
                while index < s.count, s[index] != 10 {
                    let byte = s[index]
                    if byte == 34 || byte == 39 {
                        index += 1
                        while index < s.count, s[index] != byte, s[index] != 10 { index += 1 }
                    } else if byte == 91 || byte == 123 {
                        open += 1
                    } else if byte == 93 || byte == 125 {
                        open -= 1
                        if open == 0 {
                            index += 1
                            break
                        }
                    }
                    index += 1
                }
                guard open == 0 else { return false }
            default:
                if s[index] == 58, ends(index + 1) { return true }
                guard startsPlain(index) else { return false }
                let start = index
                while index < s.count, s[index] != 10 {
                    if s[index] == 58, ends(index + 1) { return true }
                    if s[index] == 35, index > start, Reader.isGap(s[index - 1]) { return false }
                    index += 1
                }
                return false
            }
            while index < s.count, Reader.isGap(s[index]) { index += 1 }
            return index < s.count && s[index] == 58 && ends(index + 1)
        }

        /// Reads a key and the colon after it.
        private mutating func key() throws -> (text: String, plain: Bool) {
            let props = try properties()
            guard pos < s.count else { throw mistake("A key is expected here") }
            var text = "", isPlain = false
            switch s[pos] {
            case 34, 39:
                text = try quoted()
            case 42:
                let place = pos
                text = try keyText(try alias(), at: place)
            case 91, 123:
                throw mistake("A key that is a list or a map cannot be written in JSON")
            default:
                let start = pos
                while pos < s.count, s[pos] != 10, !(s[pos] == 58 && ends(pos + 1)) { pos += 1 }
                var end = pos
                while end > start, Reader.isGap(s[end - 1]) { end -= 1 }
                text = String(decoding: s[start..<end], as: UTF8.self)
                isPlain = true
            }
            while pos < s.count, Reader.isGap(s[pos]) { pos += 1 }
            guard pos < s.count, s[pos] == 58 else { throw mistake("A colon is expected after this key") }
            pos += 1
            if let anchor = props.anchor {
                made += 1
                anchors[anchor] = .plain(isPlain ? Reader.resolved(text) : CSVJSON.quoted(text))
                sizes[anchor] = 1
            }
            return (text, isPlain)
        }

        private mutating func mapping(_ indent: Int, depth: Int) throws -> JSONValue {
            guard depth < Reader.deepest else { throw mistake("This is nested too deeply") }
            var pairs = Pairs()
            while true {
                let place = pos
                if isQuestion(pos) {
                    // A key written out after a question mark, with its value after a colon on a line below.
                    pos += 1
                    let text = try keyText(try value(under: indent, after: .dash, depth: depth), at: place)
                    var found = JSONValue.plain("null")
                    if let col = try nextContent(), col == indent, s[pos] == 58, ends(pos + 1) {
                        pos += 1
                        found = try value(under: indent, after: .key, depth: depth)
                    }
                    guard pairs.add(text, found) else { throw mistake("The key \"\(text)\" is written twice in the same map", at: place) }
                } else {
                    let key = try key()
                    let found = try value(under: indent, after: .key, depth: depth)
                    if key.plain, key.text == "<<" {
                        guard pairs.merge(found) else { throw mistake("After << a map is expected, or a list of maps, to take keys from", at: place) }
                    } else if !pairs.add(key.text, found) {
                        throw mistake("The key \"\(key.text)\" is written twice in the same map", at: place)
                    }
                }
                guard let col = try nextContent(), !isMark(pos), col >= indent else { break }
                if col > indent { throw mistake("This line is indented further than the lines before it, and nothing above takes it") }
                guard isQuestion(pos) || isKey(pos) else {
                    throw mistake(isDash(pos) ? "A list item cannot follow a key at the same indent. Indent it, or give it a key of its own" : "A key and a colon are expected on this line")
                }
            }
            made += 1
            return .object(pairs.list)
        }

        private mutating func sequence(_ indent: Int, depth: Int) throws -> JSONValue {
            guard depth < Reader.deepest else { throw mistake("This is nested too deeply") }
            var items: [JSONValue] = []
            while true {
                pos += 1
                items.append(try value(under: indent, after: .dash, depth: depth))
                guard let col = try nextContent(), !isMark(pos), col >= indent else { break }
                if col > indent { throw mistake("This line is indented further than the list item above it, and does not carry it on") }
                guard isDash(pos) else { break }
            }
            made += 1
            return .array(items)
        }

        // MARK: Text

        /// Text written without quotes. It may run over lines that are indented further than `indent`:
        /// a line break there counts as a space, and an empty line as a line break.
        private mutating func plain(under indent: Int) throws -> String {
            var text: [UInt8] = []
            var start = pos
            while true {
                var end = start
                while end < s.count, s[end] != 10 {
                    if s[end] == 35, end > start, Reader.isGap(s[end - 1]) { break }
                    if s[end] == 58, ends(end + 1) {
                        throw mistake(
                            text.isEmpty ? "A second colon on this line would start another key. If the colon is part of the value, put the value in quotes"
                                : "This line has a key of its own, but is indented as if it carried on the value above",
                            at: end
                        )
                    }
                    end += 1
                }
                var last = end
                while last > start, Reader.isGap(s[last - 1]) { last -= 1 }
                text.append(contentsOf: s[start..<last])
                while end < s.count, s[end] != 10 { end += 1 }
                pos = end

                // Does a line below carry it on?
                var breaks = 0, look = end, more: Int?
                while look < s.count {
                    var first = look + 1
                    while first < s.count, s[first] == 32 { first += 1 }
                    var rest = first
                    while rest < s.count, Reader.isGap(s[rest]) { rest += 1 }
                    if rest >= s.count { break }
                    if s[rest] == 10 {
                        breaks += 1
                        look = rest
                        continue
                    }
                    if first - (look + 1) > indent, s[first] != 35, s[first] != 9, !isMark(first) { more = first }
                    break
                }
                guard let more else { break }
                text.append(contentsOf: breaks == 0 ? [32] : [UInt8](repeating: 10, count: breaks))
                start = more
            }
            return String(decoding: text, as: UTF8.self)
        }

        /// Text in double or single quotes. It may run over lines, which join with a space.
        private mutating func quoted() throws -> String {
            let opened = pos, quote = s[pos]
            var out: [UInt8] = []
            pos += 1
            while pos < s.count {
                let byte = s[pos]
                if byte == quote {
                    if quote == 39, pos + 1 < s.count, s[pos + 1] == 39 {
                        out.append(39)
                        pos += 2
                        continue
                    }
                    pos += 1
                    return String(decoding: out, as: UTF8.self)
                }
                if byte == 10 {
                    while let last = out.last, Reader.isGap(last) { out.removeLast() }
                    var breaks = 0
                    while pos < s.count, s[pos] == 10 || Reader.isGap(s[pos]) {
                        if s[pos] == 10 { breaks += 1 }
                        pos += 1
                    }
                    out.append(contentsOf: breaks == 1 ? [32] : [UInt8](repeating: 10, count: breaks - 1))
                    continue
                }
                pos += 1
                guard byte == 92, quote == 34 else {
                    out.append(byte)
                    continue
                }
                guard pos < s.count else { break }
                let escape = s[pos]
                pos += 1
                switch escape {
                case 48: out.append(0)
                case 97: out.append(7)
                case 98: out.append(8)
                case 116, 9: out.append(9)
                case 110: out.append(10)
                case 118: out.append(11)
                case 102: out.append(12)
                case 114: out.append(13)
                case 101: out.append(27)
                case 32, 34, 47, 92: out.append(escape)
                case 78: out.append(contentsOf: Array("\u{85}".utf8))
                case 95: out.append(contentsOf: Array("\u{A0}".utf8))
                case 76: out.append(contentsOf: Array("\u{2028}".utf8))
                case 80: out.append(contentsOf: Array("\u{2029}".utf8))
                case 10:
                    // A backslash at the end of a line joins it to the next with nothing between.
                    while pos < s.count, Reader.isGap(s[pos]) { pos += 1 }
                case 120, 117, 85:
                    var code = try hex(escape == 120 ? 2 : escape == 117 ? 4 : 8)
                    // Two halves of a pair, as JSON would write a character beyond the first 65,536.
                    if (0xD800...0xDBFF).contains(code), pos + 1 < s.count, s[pos] == 92, s[pos + 1] == 117 {
                        let back = pos
                        pos += 2
                        let low = try hex(4)
                        if (0xDC00...0xDFFF).contains(low) { code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00) } else { pos = back }
                    }
                    out.append(contentsOf: Array(String(Character(Unicode.Scalar(code) ?? "\u{FFFD}")).utf8))
                default:
                    throw mistake("\\\(String(decoding: [escape], as: UTF8.self)) is not a code that YAML knows. To write a real backslash in double quotes, use \\\\", at: pos - 2)
                }
            }
            throw mistake("This quote is never closed", at: opened)
        }

        /// The number that `count` hexadecimal digits spell.
        private mutating func hex(_ count: Int) throws -> UInt32 {
            var value: UInt32 = 0
            for _ in 0..<count {
                guard pos < s.count, let digit = Character(Unicode.Scalar(s[pos])).hexDigitValue else {
                    throw mistake("\(count) hexadecimal digits are expected here")
                }
                value = value &* 16 &+ UInt32(digit)
                pos += 1
            }
            return value
        }

        /// A block of text after | or >. After | its line breaks are kept; after > they become spaces,
        /// except around empty lines and lines indented further. A - after the sign drops the line
        /// break at the end, and a + keeps every one.
        private mutating func block(under indent: Int) throws -> String {
            let folded = s[pos] == 62
            pos += 1
            var chomp: UInt8 = 0, given = 0
            while pos < s.count, !ends(pos) {
                let byte = s[pos]
                if byte == 43 || byte == 45, chomp == 0 {
                    chomp = byte
                } else if byte >= 49, byte <= 57, given == 0 {
                    given = Int(byte - 48)
                } else {
                    throw mistake("After | or > only +, - and a number from 1 to 9 may come")
                }
                pos += 1
            }
            while pos < s.count, Reader.isGap(s[pos]) { pos += 1 }
            if pos < s.count, s[pos] == 35 {
                while pos < s.count, s[pos] != 10 { pos += 1 }
            }
            guard pos >= s.count || s[pos] == 10 else { throw mistake("The text after | or > must start on the next line") }
            if pos < s.count { pos += 1 }

            // The indent of the text is the one given, or that of its first line with something on it.
            var content = given > 0 ? max(indent, 0) + given : -1
            var text: [UInt8] = []
            var empty = 0, some = false, lastFlush = true
            while pos < s.count {
                var first = pos
                while first < s.count, s[first] == 32 { first += 1 }
                var end = first
                while end < s.count, s[end] != 10 { end += 1 }
                if first == end || (content >= 0 && first - pos < content && s[first..<end].allSatisfy(Reader.isGap)) {
                    empty += 1
                    pos = min(end + 1, s.count)
                    continue
                }
                if content < 0 {
                    guard first - pos > indent else { break }
                    content = first - pos
                }
                guard first - pos >= content, !(content == 0 && isMark(pos)) else { break }
                let start = pos + content, flush = !Reader.isGap(s[start])
                if !some {
                    text.append(contentsOf: [UInt8](repeating: 10, count: empty))
                } else if folded, lastFlush, flush {
                    text.append(contentsOf: empty == 0 ? [32] : [UInt8](repeating: 10, count: empty))
                } else {
                    text.append(contentsOf: [UInt8](repeating: 10, count: empty + 1))
                }
                text.append(contentsOf: s[start..<end])
                empty = 0
                some = true
                lastFlush = flush
                pos = min(end + 1, s.count)
            }
            if chomp != 45, some { text.append(10) }
            if chomp == 43 { text.append(contentsOf: [UInt8](repeating: 10, count: empty)) }
            return String(decoding: text, as: UTF8.self)
        }

        // MARK: Maps and lists in brackets

        /// Steps over spaces, line breaks and comments inside brackets.
        private mutating func skipFlow() {
            while pos < s.count {
                let byte = s[pos]
                if byte == 32 || byte == 9 || byte == 10 {
                    pos += 1
                } else if byte == 35, pos == 0 || ends(pos - 1) {
                    while pos < s.count, s[pos] != 10 { pos += 1 }
                } else {
                    break
                }
            }
        }

        /// Whether a colon here ends a key inside brackets.
        private func isFlowColon(_ place: Int) -> Bool {
            place < s.count && s[place] == 58 && (ends(place + 1) || Reader.isBracket(s[place + 1]))
        }

        /// One value inside brackets, with its text if it is of one piece, for when it turns out to be a key.
        private mutating func flowNode(depth: Int) throws -> (value: JSONValue, text: String?, plain: Bool, quoted: Bool) {
            guard depth < Reader.deepest else { throw mistake("This is nested too deeply") }
            let before = made
            let props = try properties()
            skipFlow()
            if let anchor = props.anchor { unfinished.insert(anchor) }
            guard pos < s.count else { throw mistake("The text ends inside brackets that are never closed") }
            var found: (value: JSONValue, text: String?, plain: Bool, quoted: Bool)
            switch s[pos] {
            case 91: found = (try flowSequence(depth: depth + 1), nil, false, false)
            case 123: found = (try flowMapping(depth: depth + 1), nil, false, false)
            case 34, 39:
                let text = try quoted()
                found = (scalar(text, plain: false, tag: props.tag), text, false, true)
            case 42:
                let place = pos, value = try alias()
                found = (value, try? keyText(value, at: place), false, false)
            case 44, 93, 125:
                // Nothing written, as in [a, , b] or {a: }.
                found = (scalar("", plain: true, tag: props.tag), "", true, false)
            default:
                guard startsPlain(pos) || isFlowColon(pos) else {
                    throw mistake("A value cannot start with \(String(decoding: [s[pos]], as: UTF8.self)) here. If it is text, put it in quotes")
                }
                var text: [UInt8] = [], fold: [UInt8] = []
                while pos < s.count {
                    let byte = s[pos]
                    if Reader.isBracket(byte) || isFlowColon(pos) { break }
                    if byte == 35, pos > 0, ends(pos - 1) { break }
                    if byte == 10 {
                        while let last = text.last, Reader.isGap(last) { text.removeLast() }
                        var breaks = 0
                        while pos < s.count, s[pos] == 10 || Reader.isGap(s[pos]) {
                            if s[pos] == 10 { breaks += 1 }
                            pos += 1
                        }
                        fold = breaks == 1 ? [32] : [UInt8](repeating: 10, count: breaks - 1)
                        continue
                    }
                    if !fold.isEmpty, !Reader.isGap(byte) {
                        text.append(contentsOf: fold)
                        fold = []
                    }
                    text.append(byte)
                    pos += 1
                }
                while let last = text.last, Reader.isGap(last) { text.removeLast() }
                let words = String(decoding: text, as: UTF8.self)
                found = (scalar(words, plain: true, tag: props.tag), words, true, false)
            }
            note(props.anchor, found.value, since: before)
            return found
        }

        private mutating func flowSequence(depth: Int) throws -> JSONValue {
            let opened = pos
            var items: [JSONValue] = []
            pos += 1
            while true {
                skipFlow()
                guard pos < s.count else { throw mistake("This [ is never closed with ]", at: opened) }
                if s[pos] == 93 {
                    pos += 1
                    break
                }
                if s[pos] == 44 { throw mistake("A value is expected before this comma") }
                let place = pos
                if isQuestion(pos) { pos += 1 }
                let item = try flowNode(depth: depth)
                skipFlow()
                if pos < s.count, s[pos] == 58, isFlowColon(pos) || item.quoted {
                    // "key: value" inside a list is a map of that one pair.
                    guard let text = item.text else { throw mistake("A key that is a list or a map cannot be written in JSON", at: place) }
                    pos += 1
                    skipFlow()
                    let value = try flowNode(depth: depth).value
                    made += 1
                    items.append(.object([(CSVJSON.quoted(text), value)]))
                } else {
                    items.append(item.value)
                }
                skipFlow()
                guard pos < s.count else { throw mistake("This [ is never closed with ]", at: opened) }
                if s[pos] == 44 {
                    pos += 1
                } else if s[pos] != 93 {
                    throw mistake("A comma or ] is expected here")
                }
            }
            made += 1
            return .array(items)
        }

        private mutating func flowMapping(depth: Int) throws -> JSONValue {
            let opened = pos
            var pairs = Pairs()
            pos += 1
            while true {
                skipFlow()
                guard pos < s.count else { throw mistake("This { is never closed with }", at: opened) }
                if s[pos] == 125 {
                    pos += 1
                    break
                }
                if s[pos] == 44 { throw mistake("A key is expected before this comma") }
                let place = pos
                if isQuestion(pos) { pos += 1 }
                let key = try flowNode(depth: depth)
                guard let text = key.text else { throw mistake("A key that is a list or a map cannot be written in JSON", at: place) }
                skipFlow()
                var value = JSONValue.plain("null")
                if pos < s.count, s[pos] == 58 {
                    pos += 1
                    skipFlow()
                    value = try flowNode(depth: depth).value
                }
                if key.plain, text == "<<" {
                    guard pairs.merge(value) else { throw mistake("After << a map is expected, or a list of maps, to take keys from", at: place) }
                } else if !pairs.add(text, value) {
                    throw mistake("The key \"\(text)\" is written twice in the same map", at: place)
                }
                skipFlow()
                guard pos < s.count else { throw mistake("This { is never closed with }", at: opened) }
                if s[pos] == 44 {
                    pos += 1
                } else if s[pos] != 125 {
                    throw mistake("A comma or } is expected here")
                }
            }
            made += 1
            return .object(pairs.list)
        }
    }
}

// MARK: Writing YAML

extension YAMLJSON {
    /// JSON written as YAML, set out by indent. Text is put in quotes only where it would otherwise be
    /// read as something else, and text of several lines is written as a block after |.
    static func yaml(_ value: JSONValue) throws -> String {
        var lines: [String] = []
        switch value {
        case .plain(let written): try entry("", written: written, indent: 0, into: &lines)
        case .object(let pairs) where pairs.isEmpty: lines.append("{}")
        case .array(let items) where items.isEmpty: lines.append("[]")
        default: try collection(value, indent: 0, lead: nil, into: &lines)
        }
        // A block that keeps its empty lines to the very end needs the last of them to be there.
        return lines.joined(separator: "\n") + (lines.last == "" ? "\n" : "")
    }

    /// Writes a map or a list that has something in it. `lead` stands in for the indent of its first
    /// line, when it starts on the line of the dash that holds it.
    private static func collection(_ value: JSONValue, indent: Int, lead: String?, into lines: inout [String]) throws {
        let pad = String(repeating: " ", count: indent)
        var first = lead
        func start() -> String {
            defer { first = nil }
            return first ?? pad
        }
        switch value {
        case .object(let pairs):
            var seen = Set<String>()
            for pair in pairs {
                let key = CSVJSON.unquoted(pair.key)
                guard seen.insert(key).inserted else { throw Problem("The key \"\(key)\" is written twice in the same object, which YAML does not allow.") }
                let head = start() + (isPlain(key) ? key : doubleQuoted(key)) + ":"
                switch pair.value {
                case .plain(let written): try entry(head, written: written, indent: indent, into: &lines)
                case .object(let inner) where inner.isEmpty: lines.append(head + " {}")
                case .array(let inner) where inner.isEmpty: lines.append(head + " []")
                default:
                    lines.append(head)
                    try collection(pair.value, indent: indent + 2, lead: nil, into: &lines)
                }
            }
        case .array(let items):
            for item in items {
                let head = start() + "-"
                switch item {
                case .plain(let written): try entry(head, written: written, indent: indent, into: &lines)
                case .object(let inner) where inner.isEmpty: lines.append(head + " {}")
                case .array(let inner) where inner.isEmpty: lines.append(head + " []")
                default: try collection(item, indent: indent + 2, lead: head + " ", into: &lines)
                }
            }
        case .plain:
            break
        }
    }

    /// Writes a value of one piece after `head`, which is its key and colon, its dash, or nothing.
    private static func entry(_ head: String, written: String, indent: Int, into lines: inout [String]) throws {
        let gap = head.isEmpty ? "" : " "
        guard written.hasPrefix("\"") else { return lines.append(head + gap + written) }
        let text = CSVJSON.unquoted(written)
        guard let block = asBlock(text, top: head.isEmpty) else { return lines.append(head + gap + (isPlain(text) ? text : doubleQuoted(text))) }
        lines.append(head + gap + block.sign)
        let pad = String(repeating: " ", count: indent + 2)
        for line in block.lines { lines.append(line.isEmpty ? "" : pad + line) }
    }

    /// Text of several lines as a block after |, if it can be written so: the sign that starts it,
    /// and its lines. The sign ends in - when the text has no line break at its end, and in + when
    /// it has more than one. Text that a block would not hand back unchanged is left for quotes.
    private static func asBlock(_ text: String, top: Bool) -> (sign: String, lines: [String])? {
        guard text.utf8.contains(10), text.contains(where: { $0 != "\n" }) else { return nil }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let fine = lines.allSatisfy { line in
            !line.hasSuffix(" ") && !line.hasSuffix("\t") && !line.unicodeScalars.contains {
                ($0.value < 32 && $0 != "\t") || $0.value == 127 || $0 == "\u{85}" || $0 == "\u{2028}" || $0 == "\u{2029}" || $0 == "\u{FEFF}"
            }
        }
        guard fine, let first = lines.first(where: { !$0.isEmpty }) else { return nil }
        var sign = "|"
        // A first line that starts with a space would be taken for the indent, unless the indent is given.
        if first.hasPrefix(" ") {
            if top { return nil }
            sign += "2"
        }
        var trailing = 0
        while lines.last == "" {
            lines.removeLast()
            trailing += 1
        }
        if trailing == 0 { sign += "-" } else if trailing > 1 { sign += "+" }
        return (sign, lines + [String](repeating: "", count: max(trailing - 1, 0)))
    }

    /// Whether text can be written without quotes and still be read as the same text.
    static func isPlain(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard let first = bytes.first, let last = bytes.last, first != 32, last != 32 else { return false }
        if Array(",[]{}#&*!|>'\"%@`".utf8).contains(first) { return false }
        if first == 45 || first == 63 || first == 58, bytes.count == 1 || bytes[1] == 32 { return false }
        if text.hasPrefix("---") || text.hasPrefix("...") { return false }
        for (index, byte) in bytes.enumerated() {
            if byte < 32 || byte == 127 { return false }
            if byte == 58, index + 1 == bytes.count || bytes[index + 1] == 32 { return false }
            if byte == 35, index > 0, bytes[index - 1] == 32 { return false }
        }
        if bytes.contains(where: { $0 >= 128 }), text.unicodeScalars.contains(where: { $0 == "\u{85}" || $0 == "\u{2028}" || $0 == "\u{2029}" || $0 == "\u{FEFF}" }) { return false }
        // It must not read as null, true, false or a number: by the rules here, or by the older rules
        // that many other readers still go by.
        if !Reader.resolved(text).hasPrefix("\"") { return false }
        if older.contains(text.lowercased()) { return false }
        if (first >= 48 && first <= 57) || first == 43 || first == 45 || first == 46 {
            let whole = NSRange(location: 0, length: text.utf16.count)
            if numberLike.firstMatch(in: text, range: whole) != nil { return false }
        }
        return true
    }

    /// Words that YAML 1.1 reads as true, false or a number, and the sign that merges maps.
    private static let older: Set<String> = ["y", "n", "yes", "no", "on", "off", ".inf", "-.inf", "+.inf", ".nan", "<<", "="]

    /// What YAML 1.1 reads as a number or a date: numbers with underscores, in binary or in sixties,
    /// and dates such as 2026-11-15.
    private static let numberLike = try! NSRegularExpression(
        pattern: "^[-+]?(0b[01_]+|0x[0-9a-fA-F_]+|[0-9][0-9_]*(:[0-5]?[0-9])+(\\.[0-9_]*)?|[0-9][0-9_,]*(\\.[0-9_]*)?([eE][-+]?[0-9]+)?|\\.[0-9_]+([eE][-+]?[0-9]+)?)$"
            + "|^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}([Tt \\t][0-9:.+\\-Zz \\t]*)?$"
    )

    /// Text in double quotes, with codes for what cannot be written as it is.
    static func doubleQuoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case "\0": out += "\\0"
            case "\u{85}": out += "\\N"
            case "\u{2028}": out += "\\L"
            case "\u{2029}": out += "\\P"
            case "\u{FEFF}": out += "\\uFEFF"
            default:
                if scalar.value < 32 || scalar.value == 127 {
                    out += "\\x" + (scalar.value < 16 ? "0" : "") + String(scalar.value, radix: 16, uppercase: true)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}
