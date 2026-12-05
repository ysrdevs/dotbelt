import Foundation

/// Turns an XML property list into JSON, and JSON into a property list. Keys keep their order both ways
/// and numbers stay as they were written. JSON has no dates and no raw data, so going to JSON a date
/// becomes its ISO 8601 text and data its Base64 text, and the display says so: they come back as text.
struct PlistJSON: TextTool {
    let info = ToolInfo(
        id: "plist-json", name: "Plist to JSON", summary: "Turn a property list into JSON, or JSON into one.",
        group: .developer, symbol: "list.bullet.rectangle",
        words: ["property list", "xml", "info.plist", "preferences", "defaults", "convert", "apple", "entitlements"]
    )
    let slots = [TextSlot(key: "text", label: "Plist or JSON", prompt: "Paste an XML property list or JSON here")]
    let options = [
        Option(
            key: "turn", label: "Turn", kind: .pick([("json", "To JSON"), ("plist", "To Plist")]), start: "json",
            hint: "Going to JSON, dates and data become text. They stay text on the way back."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard let first = text.first(where: { !$0.isWhitespace }) else { return TextResult() }
        let toPlist = settings["turn"] == "plist"
        do {
            if toPlist {
                if first == "<" {
                    return TextResult(
                        text: "This looks like a property list already. Choose To JSON to turn it into JSON.", status: "NOT JSON", failed: true
                    )
                }
                var reader = JSONReader(text)
                let written = try PlistJSON.plist(try reader.document())
                return TextResult(text: written, status: "PLIST · \(PlistJSON.lines(written))")
            }
            if first == "{" || first == "[" {
                return TextResult(text: "This looks like JSON. Choose To Plist to turn it into a property list.", status: "THIS IS JSON", failed: true)
            }
            if text.hasPrefix("bplist") {
                throw Problem("This is a binary property list, which cannot be pasted as text. Only the XML kind can be read here.")
            }
            let read = try PlistJSON.read(text)
            let written = read.value.tidy(indent: "  ", depth: 0)
            var status = "JSON · \(PlistJSON.lines(written))"
            // Dates and data cannot come back as what they were, so that is what the display says.
            let dates = "\(read.dates) \(read.dates == 1 ? "DATE" : "DATES")", data = "\(read.data) DATA"
            if read.dates > 0, read.data > 0 {
                status = "\(dates) · \(data) NOW TEXT"
            } else if read.dates > 0 {
                status = "\(dates) NOW TEXT"
            } else if read.data > 0 {
                status = "\(data) \(read.data == 1 ? "VALUE" : "VALUES") NOW TEXT"
            }
            return TextResult(text: written, status: status)
        } catch let mistake as JSONMistake {
            return TextResult(
                text: "\(mistake.what) at line \(mistake.line), column \(mistake.column).",
                status: "MISTAKE AT LINE \(mistake.line)", failed: true
            )
        } catch let mistake as Mistake {
            return TextResult(text: "\(mistake.what), at line \(mistake.line).", status: "MISTAKE AT LINE \(mistake.line)", failed: true)
        } catch {
            return TextResult(text: error.localizedDescription, status: toPlist ? "CANNOT BE A PLIST" : "NOT A PLIST", failed: true)
        }
    }

    private static func lines(_ text: String) -> String {
        let count = text.utf8.reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
        return "\(count) \(count == 1 ? "LINE" : "LINES")"
    }

    /// Something wrong in a property list, and the line it is on.
    struct Mistake: Error {
        let what: String
        let line: Int
    }

    // MARK: Plist to JSON

    /// Reads an XML property list. Says how many dates and pieces of data were turned into text.
    static func read(_ text: String) throws -> (value: JSONValue, dates: Int, data: Int) {
        let parser = XMLParser(data: Data(text.utf8))
        let reader = Reader()
        parser.delegate = reader
        // Nothing is ever fetched: the address of Apple's DTD at the top of a property list is not followed.
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let finished = parser.parse()
        if let mistake = reader.mistake { throw mistake }
        if !finished {
            let error = (reader.broken ?? parser.parserError) as NSError?
            let line = error?.userInfo["NSXMLParserErrorLineNumber"] as? Int ?? parser.lineNumber
            throw Mistake(what: words(for: error, open: reader.open), line: max(line, 1))
        }
        guard let value = reader.result else { throw Problem("There is no value in this property list.") }
        return (value, reader.dates, reader.data)
    }

    /// What the system's XML reader found wrong, in plainer words than its own. `open` is how many
    /// tags were still open when it stopped.
    private static func words(for error: NSError?, open: Int) -> String {
        let message = (error?.userInfo["NSXMLParserErrorMessage"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let code = error?.code ?? 0
        if code == 23 || code == 26 || message.contains("EntityRef") {
            return "A & here does not start a code such as &amp; or &lt;. To write a real &, use &amp;"
        }
        if message.hasPrefix("StartTag") { return "A < here does not start a tag. To write a real <, use &lt;" }
        switch code {
        case 4: return "This is not XML. A property list starts with <?xml or <plist"
        case 5, 77, 0: return open > 0 ? "The property list ends before every tag is closed" : "Something follows the end of the property list"
        case 9: return "There is a character here that XML cannot hold"
        case 73: return "A tag here is not closed with >"
        case 76:
            // "Opening and ending tag mismatch: string line 1 and dict"
            let parts = (message.components(separatedBy: "mismatch: ").last ?? "").split(separator: " ")
            if parts.count == 5 { return "<\(parts[0])>, opened on line \(parts[2]), is closed by </\(parts[4])>" }
            return "A tag is closed that is not the last one opened"
        default: return "The XML is not written properly here"
        }
    }

    /// Follows the tags of a property list as the system's XML reader meets them, and builds the value.
    private final class Reader: NSObject, XMLParserDelegate {
        private struct Holder {
            let dict: Bool
            var pairs: [(key: String, value: JSONValue)] = []
            var items: [JSONValue] = []
            var key: String?
        }

        var result: JSONValue?
        var mistake: Mistake?
        /// What the XML reader itself said was wrong, if anything.
        var broken: Error?
        /// How many tags are open.
        var open = 0
        var dates = 0, data = 0
        private var holders: [Holder] = []
        /// The tag whose text is being gathered, such as string or integer, and the text so far.
        private var leaf: String?
        private var text = ""
        private var inPlist = false

        private func fail(_ what: String, _ parser: XMLParser) {
            if mistake == nil { mistake = Mistake(what: what, line: max(parser.lineNumber, 1)) }
            parser.abortParsing()
        }

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            open += 1
            if let leaf { return fail("<\(leaf)> holds text only, but <\(name)> is inside it", parser) }
            switch name {
            case "plist":
                if inPlist || !holders.isEmpty || result != nil { return fail("<plist> can only be the outermost tag", parser) }
                inPlist = true
            case "dict", "array":
                if holders.count >= 500 { return fail("This is nested too deeply", parser) }
                holders.append(Holder(dict: name == "dict"))
            case "key", "string", "integer", "real", "date", "data", "true", "false":
                leaf = name
                text = ""
            default:
                fail("<\(name)> is not something a property list has", parser)
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if leaf != nil {
                text += string
            } else if string.contains(where: { !$0.isWhitespace }) {
                fail("There is loose text here, outside any value", parser)
            }
        }

        func parser(_ parser: XMLParser, foundCDATA block: Data) {
            if leaf != nil { text += String(decoding: block, as: UTF8.self) } else { fail("There is loose text here, outside any value", parser) }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { leaf = nil }
            open -= 1
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "plist":
                return
            case "dict", "array":
                guard let holder = holders.popLast() else { return }
                if let key = holder.key { return fail("The key \"\(key)\" has no value after it", parser) }
                add(holder.dict ? .object(holder.pairs) : .array(holder.items), parser)
            case "key":
                guard let last = holders.indices.last, holders[last].dict else { return fail("A <key> can only be inside a <dict>", parser) }
                if let key = holders[last].key { return fail("The key \"\(key)\" has no value after it", parser) }
                holders[last].key = text
            case "string":
                add(.plain(CSVJSON.quoted(text)), parser)
            case "true", "false":
                add(.plain(name), parser)
            case "integer":
                guard let number = PlistJSON.whole(trimmed) else { return fail("<integer> holds \"\(trimmed)\", which is not a whole number", parser) }
                add(.plain(number), parser)
            case "real":
                if ["inf", "+inf", "-inf", "infinity", "+infinity", "-infinity", "nan"].contains(trimmed.lowercased()) {
                    // JSON has no way to write these as numbers.
                    add(.plain(CSVJSON.quoted(trimmed)), parser)
                } else if let number = PlistJSON.decimal(trimmed) {
                    add(.plain(number.contains(where: { ".eE".contains($0) }) ? number : number + ".0"), parser)
                } else {
                    fail("<real> holds \"\(trimmed)\", which is not a number", parser)
                }
            case "date":
                dates += 1
                add(.plain(CSVJSON.quoted(trimmed)), parser)
            case "data":
                let packed = String(text.filter { !$0.isWhitespace })
                guard Data(base64Encoded: packed) != nil else { return fail("<data> holds something that is not Base64", parser) }
                data += 1
                add(.plain(CSVJSON.quoted(packed)), parser)
            default:
                return
            }
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            // Kept for the caller to put into words, unless a mistake of the property list's own came first.
            if broken == nil { broken = parseError }
        }

        private func add(_ value: JSONValue, _ parser: XMLParser) {
            guard let last = holders.indices.last else {
                if result != nil { return fail("A property list holds one value at the top, and this is a second", parser) }
                result = value
                return
            }
            if holders[last].dict {
                guard let key = holders[last].key else { return fail("A value in a <dict> needs a <key> before it", parser) }
                holders[last].pairs.append((CSVJSON.quoted(key), value))
                holders[last].key = nil
            } else {
                holders[last].items.append(value)
            }
        }
    }

    /// A whole number as JSON writes it, from one written loosely: with a + in front, with zeros in
    /// front, or in hexadecimal after 0x.
    static func whole(_ text: String) -> String? {
        var digits = Substring(text), sign = ""
        if digits.hasPrefix("-") || digits.hasPrefix("+") {
            sign = digits.hasPrefix("-") ? "-" : ""
            digits.removeFirst()
        }
        if digits.lowercased().hasPrefix("0x") {
            let values = digits.dropFirst(2).compactMap { $0.isASCII ? $0.hexDigitValue.map(UInt8.init) : nil }
            guard !values.isEmpty, values.count == digits.count - 2, values.count <= NumberBases.longest else { return nil }
            return sign + NumberBases.Whole(digits: values, base: 16).written(base: 10)
        }
        guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        let short = digits.drop { $0 == "0" }
        return sign + (short.isEmpty ? "0" : String(short))
    }

    /// A number as JSON writes it, from one written loosely: +5, 007, .5, 5. and 1.e3 are all let
    /// through. Everything else about it is kept as written. Nil if it is not a number.
    static func decimal(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        func digits(from start: Int) -> Int {
            var end = start
            while end < bytes.count, bytes[end] >= 48, bytes[end] <= 57 { end += 1 }
            return end
        }
        var index = 0, sign = ""
        if index < bytes.count, bytes[index] == 45 || bytes[index] == 43 {
            sign = bytes[index] == 45 ? "-" : ""
            index += 1
        }
        let wholeEnd = digits(from: index)
        var whole = String(decoding: bytes[index..<wholeEnd].drop { $0 == 48 }, as: UTF8.self)
        if whole.isEmpty { whole = "0" }
        var some = wholeEnd > index, fraction = ""
        index = wholeEnd
        if index < bytes.count, bytes[index] == 46 {
            let end = digits(from: index + 1)
            some = some || end > index + 1
            fraction = "." + (end > index + 1 ? String(decoding: bytes[(index + 1)..<end], as: UTF8.self) : "0")
            index = end
        }
        guard some else { return nil }
        var exponent = ""
        if index < bytes.count, bytes[index] | 32 == 101 {
            var end = index + 1
            if end < bytes.count, bytes[end] == 43 || bytes[end] == 45 { end += 1 }
            let last = digits(from: end)
            guard last > end else { return nil }
            exponent = String(decoding: bytes[index..<last], as: UTF8.self)
            index = last
        }
        guard index == bytes.count else { return nil }
        return sign + whole + fraction + exponent
    }

    // MARK: JSON to plist

    /// JSON written as an XML property list, the way Apple's own tools lay one out.
    static func plist(_ value: JSONValue) throws -> String {
        var lines = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
            "<plist version=\"1.0\">",
        ]
        try write(value, depth: 0, named: "The value", into: &lines)
        lines.append("</plist>")
        return lines.joined(separator: "\n")
    }

    private static func write(_ value: JSONValue, depth: Int, named: String, into lines: inout [String]) throws {
        let indent = String(repeating: "\t", count: depth)
        switch value {
        case .object(let pairs):
            guard !pairs.isEmpty else { return lines.append(indent + "<dict/>") }
            lines.append(indent + "<dict>")
            var seen = Set<String>()
            for pair in pairs {
                let key = CSVJSON.unquoted(pair.key)
                guard seen.insert(key).inserted else {
                    throw Problem("The key \"\(key)\" is used twice in the same object, which a property list cannot hold.")
                }
                lines.append(indent + "\t<key>" + (try escaped(key, named: "The key \"\(key)\"")) + "</key>")
                try write(pair.value, depth: depth + 1, named: "The value of \"\(key)\"", into: &lines)
            }
            lines.append(indent + "</dict>")
        case .array(let items):
            guard !items.isEmpty else { return lines.append(indent + "<array/>") }
            lines.append(indent + "<array>")
            for (index, item) in items.enumerated() {
                try write(item, depth: depth + 1, named: "Item \(index + 1) of \(named.prefix(1).lowercased() + named.dropFirst())", into: &lines)
            }
            lines.append(indent + "</array>")
        case .plain(let text):
            if text == "true" || text == "false" {
                lines.append(indent + "<\(text)/>")
            } else if text == "null" {
                throw Problem("\(named) is null, which a property list cannot hold. Take it out, or put a value in its place.")
            } else if text.hasPrefix("\"") {
                lines.append(indent + "<string>" + (try escaped(CSVJSON.unquoted(text), named: named)) + "</string>")
            } else if Int64(text) != nil || UInt64(text) != nil {
                lines.append(indent + "<integer>\(text)</integer>")
            } else {
                // A number with a decimal point or an exponent, or a whole one too large for 64 bits.
                lines.append(indent + "<real>\(text)</real>")
            }
        }
    }

    /// Text made safe to sit inside XML. Characters that XML cannot carry at all are refused.
    private static func escaped(_ text: String, named: String) throws -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            // Written as a code, or XML would hand it back as a plain line break.
            case "\r": out += "&#13;"
            case "\t", "\n": out.unicodeScalars.append(scalar)
            default:
                guard scalar.value >= 32, scalar.value != 0xFFFE, scalar.value != 0xFFFF else {
                    throw Problem("\(named) has a character in it that a property list cannot hold: number \(scalar.value).")
                }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
