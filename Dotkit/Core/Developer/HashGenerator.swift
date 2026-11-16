import CryptoKit
import Foundation

/// Shows the MD5, SHA-1, SHA-256, SHA-384 and SHA-512 checksums of what is typed, taken as UTF-8.
struct HashGenerator: TextTool {
    let info = ToolInfo(
        id: "hash-generator", name: "Hash Generator", summary: "Work out the MD5 and SHA checksums of text.",
        group: .developer, symbol: "barcode", words: ["md5", "sha", "sha1", "sha256", "sha512", "checksum", "digest"]
    )
    let slots = [TextSlot(key: "text", label: "Text", prompt: "Type or paste text here")]
    let options = [
        Option(key: "upper", label: "Capitals", kind: .toggle, start: "no"),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard !text.isEmpty else { return TextResult() }
        let data = Data(text.utf8)
        var written = "", marks: [Mark] = []
        for (name, digest) in HashGenerator.digests(of: data) {
            if !written.isEmpty { written += "\n" }
            marks.append(Mark(range: NSRange(location: written.utf16.count, length: name.utf16.count), kind: .quiet))
            written += name + String(repeating: " ", count: 9 - name.count) + (settings.flag("upper") ? digest.uppercased() : digest)
        }
        return TextResult(text: written, status: "5 HASHES · \(data.count) \(data.count == 1 ? "BYTE" : "BYTES")", marks: marks)
    }

    /// Each checksum of `data` in small hex letters, with its name.
    static func digests(of data: Data) -> [(name: String, digest: String)] {
        func hex<Digest: Sequence>(_ digest: Digest) -> String where Digest.Element == UInt8 {
            let letters = Array("0123456789abcdef".utf8)
            var out: [UInt8] = []
            for byte in digest { out += [letters[Int(byte >> 4)], letters[Int(byte & 15)]] }
            return String(decoding: out, as: UTF8.self)
        }
        return [
            ("MD5", hex(Insecure.MD5.hash(data: data))),
            ("SHA-1", hex(Insecure.SHA1.hash(data: data))),
            ("SHA-256", hex(SHA256.hash(data: data))),
            ("SHA-384", hex(SHA384.hash(data: data))),
            ("SHA-512", hex(SHA512.hash(data: data))),
        ]
    }
}
