import Foundation

/// Tidies or shrinks JSON, and says exactly where it is wrong. Numbers and the order of keys are kept as
/// they were written.
struct JSONFormatter: TextTool {
    let info = ToolInfo(
        id: "json-formatter", name: "JSON Formatter", summary: "Tidy, shrink and check JSON, with the line of any mistake.",
        group: .developer, symbol: "curlybraces", words: ["pretty", "minify", "validate", "beautify", "lint"]
    )
    let slots = [TextSlot(key: "text", label: "JSON", prompt: "Paste JSON here")]
    let options = [
        Option(key: "shape", label: "Shape", kind: .pick([("tidy", "Tidy"), ("small", "Shrink")]), start: "tidy"),
        Option(
            key: "indent", label: "Indent", kind: .pick([("2", "2"), ("4", "4"), ("tab", "Tab")]), start: "2",
            when: { $0["shape"] == "tidy" }
        ),
        Option(key: "sort", label: "Sort keys", kind: .toggle, start: "no"),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return TextResult() }
        var reader = JSONReader(text)
        do {
            var value = try reader.document()
            if settings.flag("sort") { value = value.sorted() }
            let indent = settings["indent"] == "tab" ? "\t" : String(repeating: " ", count: max(settings.whole("indent"), 1))
            let written = settings["shape"] == "small" ? value.small() : value.tidy(indent: indent, depth: 0)
            let lines = written.reduce(1) { $0 + ($1 == "\n" ? 1 : 0) }
            return TextResult(text: written, status: "VALID · \(lines) \(lines == 1 ? "LINE" : "LINES")")
        } catch let mistake as JSONMistake {
            return TextResult(
                text: mistake.sentence,
                status: "MISTAKE AT LINE \(mistake.line)", failed: true
            )
        } catch {
            return TextResult(text: "This is not JSON.", status: "NOT JSON", failed: true)
        }
    }
}

struct JSONMistake: Error {
    let what: String
    let line: Int
    let column: Int

    /// The mistake in a sentence, its place first, since what is wrong can be a sentence or two itself.
    var sentence: String { "Line \(line), column \(column): \(what)." }
}

/// JSON as written: numbers and strings keep their exact spelling.
indirect enum JSONValue {
    case object([(key: String, value: JSONValue)])
    case array([JSONValue])
    /// A number, string, true, false or null, exactly as it was written.
    case plain(String)

    func sorted() -> JSONValue {
        switch self {
        case .object(let pairs):
            return .object(pairs.map { ($0.key, $0.value.sorted()) }.sorted { $0.key < $1.key })
        case .array(let items): return .array(items.map { $0.sorted() })
        case .plain: return self
        }
    }

    func small() -> String {
        switch self {
        case .object(let pairs): return "{" + pairs.map { "\($0.key):\($0.value.small())" }.joined(separator: ",") + "}"
        case .array(let items): return "[" + items.map { $0.small() }.joined(separator: ",") + "]"
        case .plain(let text): return text
        }
    }

    func tidy(indent: String, depth: Int) -> String {
        let inner = String(repeating: indent, count: depth + 1), outer = String(repeating: indent, count: depth)
        switch self {
        case .object(let pairs):
            if pairs.isEmpty { return "{}" }
            let lines = pairs.map { "\(inner)\($0.key): \($0.value.tidy(indent: indent, depth: depth + 1))" }
            return "{\n" + lines.joined(separator: ",\n") + "\n\(outer)}"
        case .array(let items):
            if items.isEmpty { return "[]" }
            let lines = items.map { inner + $0.tidy(indent: indent, depth: depth + 1) }
            return "[\n" + lines.joined(separator: ",\n") + "\n\(outer)]"
        case .plain(let text): return text
        }
    }
}

/// Reads JSON strictly, keeping track of where it is so a mistake can be pointed at.
struct JSONReader {
    private let bytes: [UInt8]
    private var at = 0

    init(_ text: String) { bytes = Array(text.utf8) }

    mutating func document() throws -> JSONValue {
        let value = try self.value(depth: 0)
        skipSpace()
        if at < bytes.count { throw mistake("Nothing should follow the end of the JSON") }
        return value
    }

    private func mistake(_ what: String) -> JSONMistake {
        var line = 1, column = 1
        for byte in bytes[..<min(at, bytes.count)] {
            if byte == 0x0A { line += 1; column = 1 } else if byte & 0xC0 != 0x80 { column += 1 }
        }
        return JSONMistake(what: what, line: line, column: column)
    }

    private mutating func skipSpace() {
        while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
    }

    private mutating func value(depth: Int) throws -> JSONValue {
        if depth > 512 { throw mistake("This is nested too deeply") }
        skipSpace()
        guard at < bytes.count else { throw mistake("The JSON ends too soon") }
        switch bytes[at] {
        case UInt8(ascii: "{"):
            at += 1
            var pairs: [(key: String, value: JSONValue)] = []
            skipSpace()
            if at < bytes.count, bytes[at] == UInt8(ascii: "}") { at += 1; return .object(pairs) }
            while true {
                skipSpace()
                guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") else { throw mistake("A key in quotes is expected here") }
                let key = try string()
                skipSpace()
                guard at < bytes.count, bytes[at] == UInt8(ascii: ":") else { throw mistake("A colon is expected after the key") }
                at += 1
                pairs.append((key, try value(depth: depth + 1)))
                skipSpace()
                guard at < bytes.count else { throw mistake("The JSON ends before this object is closed") }
                if bytes[at] == UInt8(ascii: ",") { at += 1; continue }
                if bytes[at] == UInt8(ascii: "}") { at += 1; return .object(pairs) }
                throw mistake("A comma or } is expected here")
            }
        case UInt8(ascii: "["):
            at += 1
            var items: [JSONValue] = []
            skipSpace()
            if at < bytes.count, bytes[at] == UInt8(ascii: "]") { at += 1; return .array(items) }
            while true {
                items.append(try value(depth: depth + 1))
                skipSpace()
                guard at < bytes.count else { throw mistake("The JSON ends before this list is closed") }
                if bytes[at] == UInt8(ascii: ",") { at += 1; continue }
                if bytes[at] == UInt8(ascii: "]") { at += 1; return .array(items) }
                throw mistake("A comma or ] is expected here")
            }
        case UInt8(ascii: "\""):
            return .plain(try string())
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
            return .plain(try number())
        default:
            for word in ["true", "false", "null"] where bytes[at...].starts(with: Array(word.utf8)) {
                at += word.utf8.count
                return .plain(word)
            }
            throw mistake("A value is expected here")
        }
    }

    /// A string with its quotes, exactly as written.
    private mutating func string() throws -> String {
        let start = at
        at += 1
        while at < bytes.count {
            let byte = bytes[at]
            if byte == UInt8(ascii: "\"") {
                at += 1
                return String(decoding: bytes[start..<at], as: UTF8.self)
            }
            if byte < 0x20 { throw mistake("A line break or control character cannot be inside a string") }
            if byte == UInt8(ascii: "\\") {
                at += 1
                guard at < bytes.count else { break }
                let escape = bytes[at]
                if escape == UInt8(ascii: "u") {
                    let digits = bytes[(at + 1)...].prefix(4)
                    guard digits.count == 4, digits.allSatisfy({ Character(UnicodeScalar($0)).isHexDigit }) else {
                        throw mistake("\\u must be followed by four hex digits")
                    }
                    at += 4
                } else if !Array("\"\\/bfnrt".utf8).contains(escape) {
                    throw mistake("This is not a known escape")
                }
            }
            at += 1
        }
        at = start
        throw mistake("This string is never closed")
    }

    private mutating func number() throws -> String {
        let start = at
        func digit(_ index: Int) -> Bool { index < bytes.count && (0x30...0x39).contains(bytes[index]) }
        if bytes[at] == UInt8(ascii: "-") { at += 1 }
        guard digit(at) else { throw mistake("A digit is expected here") }
        if bytes[at] == UInt8(ascii: "0") {
            at += 1
            if digit(at) { throw mistake("A number cannot start with a zero") }
        } else {
            while digit(at) { at += 1 }
        }
        if at < bytes.count, bytes[at] == UInt8(ascii: ".") {
            at += 1
            guard digit(at) else { throw mistake("A digit is expected after the decimal point") }
            while digit(at) { at += 1 }
        }
        if at < bytes.count, bytes[at] == UInt8(ascii: "e") || bytes[at] == UInt8(ascii: "E") {
            at += 1
            if at < bytes.count, bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-") { at += 1 }
            guard digit(at) else { throw mistake("A digit is expected in the exponent") }
            while digit(at) { at += 1 }
        }
        return String(decoding: bytes[start..<at], as: UTF8.self)
    }
}
