import Foundation

/// Makes text safe to put in a link by writing awkward characters as percent codes, and turns percent
/// codes back into text. A whole link keeps the characters that give it its shape; one piece of a link,
/// such as a search term, has those encoded too.
struct URLEncoder: TextTool {
    let info = ToolInfo(
        id: "url-encoder", name: "URL Encode", summary: "Make text safe to put in a link, and read it back.",
        group: .developer, symbol: "percent", words: ["percent", "escape", "decode", "uri", "query", "link"]
    )
    let slots = [TextSlot(key: "text", label: "Text", prompt: "Type or paste a link or text here")]
    let options = [
        Option(key: "direction", label: "Direction", kind: .pick([("encode", "Encode"), ("decode", "Decode")]), start: "encode"),
        Option(
            key: "what", label: "What it is", kind: .pick([("piece", "Piece"), ("link", "Link")]), start: "piece",
            hint: "A piece is one part of a link, such as a search term, where & = ? and / are encoded too."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard !text.isEmpty else { return TextResult() }
        let whole = settings["what"] == "link"
        if settings["direction"] == "decode" {
            do {
                let decoded = try URLEncoder.decode(text, whole: whole)
                return TextResult(text: decoded, status: "DECODED · \(URLEncoder.count(decoded))")
            } catch {
                let words = error.localizedDescription
                return TextResult(text: words, status: words.hasPrefix("The % sign") ? "BAD % SIGN" : "NOT TEXT", failed: true)
            }
        }
        let encoded = URLEncoder.encode(text, whole: whole)
        return TextResult(text: encoded, status: "ENCODED · \(URLEncoder.count(encoded))")
    }

    private static func count(_ text: String) -> String {
        "\(text.count) \(text.count == 1 ? "CHARACTER" : "CHARACTERS")"
    }

    private static func isHex(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 70) || (byte >= 97 && byte <= 102)
    }

    /// Letters, digits and - . _ ~ are safe anywhere in a link.
    private static func isPlain(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
            || byte == 45 || byte == 46 || byte == 95 || byte == 126
    }

    /// The characters that give a link its shape.
    private static let shaping = Set(":/?#[]@!$&'()*+,;=".utf8)

    /// Percent codes for everything that is not safe. In a whole link the shaping characters, percent
    /// codes that are already there, and line breaks between links are left alone.
    static func encode(_ text: String, whole: Bool) -> String {
        let bytes = Array(text.utf8), hex = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + bytes.count / 4)
        for (index, byte) in bytes.enumerated() {
            var keep = isPlain(byte)
            if whole, !keep {
                let coded = byte == 37 && index + 2 < bytes.count && isHex(bytes[index + 1]) && isHex(bytes[index + 2])
                keep = shaping.contains(byte) || coded || byte == 10 || byte == 13
            }
            if keep { out.append(byte) } else { out += [37, hex[Int(byte >> 4)], hex[Int(byte & 15)]] }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Text with its percent codes turned back into characters. In a whole link the codes for shaping
    /// characters stay, so the link still means the same.
    static func decode(_ text: String, whole: Bool) throws -> String {
        let bytes = Array(text.utf8)
        func value(_ byte: UInt8) -> UInt8 { byte <= 57 ? byte - 48 : (byte | 32) - 87 }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            guard byte == 37 else {
                out.append(byte)
                index += 1
                continue
            }
            guard index + 2 < bytes.count, isHex(bytes[index + 1]), isHex(bytes[index + 2]) else {
                let position = String(decoding: bytes[..<index], as: UTF8.self).count + 1
                throw Problem("The % sign at position \(position) is not followed by two hex digits (0 to 9, A to F), so this cannot be decoded. A real % sign is written %25.")
            }
            let decoded = value(bytes[index + 1]) << 4 | value(bytes[index + 2])
            if whole, shaping.contains(decoded) || decoded == 37 {
                out += bytes[index...(index + 2)]
            } else {
                out.append(decoded)
            }
            index += 3
        }
        guard let decoded = String(bytes: out, encoding: .utf8) else {
            throw Problem("These percent codes do not spell readable text. They may stand for something that is not UTF-8.")
        }
        return decoded
    }
}
