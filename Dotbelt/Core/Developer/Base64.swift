import Foundation

/// Turns text into Base64 and back. Decoding forgives spaces, line breaks and missing padding, takes
/// either alphabet, and shows bytes that are not text as a hex dump.
struct Base64: TextTool {
    let info = ToolInfo(
        id: "base64", name: "Base64", summary: "Turn text into Base64 and back again.",
        group: .developer, symbol: "a.square.fill", words: ["encode", "decode", "b64", "binary", "hex"]
    )
    let slots = [TextSlot(key: "text", label: "Text", prompt: "Type or paste text or Base64 here")]
    let options = [
        Option(key: "direction", label: "Direction", kind: .pick([("encode", "Encode"), ("decode", "Decode")]), start: "encode"),
        Option(
            key: "url", label: "URL-safe", kind: .toggle, start: "no",
            hint: "Uses - and _ in place of + and /, with no = at the end.", when: { $0["direction"] != "decode" }
        ),
        Option(key: "wrap", label: "Wrap lines at 76", kind: .toggle, start: "no", when: { $0["direction"] != "decode" }),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        if settings["direction"] == "decode" { return decode(text) }
        guard !text.isEmpty else { return TextResult() }
        let data = Data(text.utf8)
        var encoded = data.base64EncodedString(options: settings.flag("wrap") ? [.lineLength76Characters, .endLineWithLineFeed] : [])
        if settings.flag("url") {
            let safe = encoded.utf8.compactMap { byte -> UInt8? in
                switch byte {
                case UInt8(ascii: "+"): return UInt8(ascii: "-")
                case UInt8(ascii: "/"): return UInt8(ascii: "_")
                case UInt8(ascii: "="): return nil
                default: return byte
                }
            }
            encoded = String(decoding: safe, as: UTF8.self)
        }
        return TextResult(text: encoded, status: "ENCODED · \(Base64.count(data.count))")
    }

    private func decode(_ text: String) -> TextResult {
        guard text.contains(where: { !$0.isWhitespace }) else { return TextResult() }
        let data: Data
        do {
            data = try Base64.bytes(from: text)
        } catch {
            return TextResult(text: error.localizedDescription, status: "NOT BASE64", failed: true)
        }
        if let string = Base64.readable(data) {
            return TextResult(text: string, status: "DECODED · \(Base64.count(data.count))")
        }
        let shown = min(data.count, 16 * 1024)
        var note = "These \(data.count) bytes are not text, so they are shown as hex."
        if shown < data.count { note += " Only the first \(Bytes.text(Int64(shown))) are shown." }
        return TextResult(
            text: note + "\n\n" + Base64.dump(data.prefix(shown)), status: "NOT TEXT · \(Base64.count(data.count))",
            marks: [Mark(range: NSRange(location: 0, length: note.utf16.count), kind: .quiet)]
        )
    }

    private static func count(_ bytes: Int) -> String {
        "\(bytes) \(bytes == 1 ? "BYTE" : "BYTES")"
    }

    /// The bytes that Base64 text stands for. Spaces and line breaks are skipped, - and _ are taken as
    /// + and /, and padding may be missing.
    static func bytes(from text: String) throws -> Data {
        var clean: [UInt8] = []
        clean.reserveCapacity(text.utf8.count + 3)
        var position = 0, padded = false
        for scalar in text.unicodeScalars {
            position += 1
            switch scalar {
            case " ", "\t", "\n", "\r", "\u{0B}", "\u{0C}", "\u{A0}", "\u{FEFF}": continue
            case "=":
                padded = true
                continue
            case "-": clean.append(UInt8(ascii: "+"))
            case "_": clean.append(UInt8(ascii: "/"))
            case "A"..."Z", "a"..."z", "0"..."9", "+", "/": clean.append(UInt8(scalar.value))
            default:
                throw Problem("This is not Base64. The character \"\(scalar)\" at position \(position) does not belong in it.")
            }
            if padded { throw Problem("This is not Base64. An = sign can only come at the end.") }
        }
        switch clean.count % 4 {
        case 1: throw Problem("This is not Base64. It is one character too long or too short.")
        case 2: clean += [61, 61]
        case 3: clean.append(61)
        default: break
        }
        guard let data = Data(base64Encoded: Data(clean)) else { throw Problem("This is not Base64.") }
        return data
    }

    /// The bytes as text, when they are text: UTF-8 with no control characters but tabs and line breaks.
    static func readable(_ data: Data) -> String? {
        for byte in data where byte == 0x7F || (byte < 0x20 && byte != 9 && byte != 10 && byte != 13 && byte != 12) { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Bytes the way hexdump shows them: where they are, sixteen to a line, and what they spell.
    static func dump(_ data: Data) -> String {
        let hex = Array("0123456789abcdef".utf8), bytes = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count / 16 * 80 + 80)
        var start = 0
        while start < bytes.count {
            for shift in stride(from: 28, through: 0, by: -4) { out.append(hex[(start >> shift) & 15]) }
            out += [32, 32]
            for index in start..<(start + 16) {
                if index < bytes.count {
                    out += [hex[Int(bytes[index] >> 4)], hex[Int(bytes[index] & 15)], 32]
                } else {
                    out += [32, 32, 32]
                }
                if index == start + 7 { out.append(32) }
            }
            out += [32, UInt8(ascii: "|")]
            for byte in bytes[start..<min(start + 16, bytes.count)] {
                out.append(byte >= 0x20 && byte < 0x7F ? byte : UInt8(ascii: "."))
            }
            out += [UInt8(ascii: "|"), 10]
            start += 16
        }
        if out.last == 10 { out.removeLast() }
        return String(decoding: out, as: UTF8.self)
    }
}
