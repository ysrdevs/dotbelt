import Foundation

/// Makes UUIDs: random ones (version 4) or ones that sort by the time they were made (version 7).
struct UUIDGenerator: TextTool {
    let info = ToolInfo(
        id: "uuid-generator", name: "UUID Generator", summary: "Make random or time-ordered UUIDs, one or many.",
        group: .developer, symbol: "number", words: ["guid", "id", "unique", "v4", "v7"]
    )
    let slots: [TextSlot] = []
    let button: String? = "Generate"
    let options = [
        Option(key: "version", label: "Version", kind: .pick([("4", "v4 random"), ("7", "v7 by time")]), start: "4"),
        Option(key: "count", label: "How many", kind: .slider(1...100, step: 1, unit: ""), start: "5"),
        Option(key: "upper", label: "Capitals", kind: .toggle, start: "no"),
        Option(key: "hyphens", label: "Hyphens", kind: .toggle, start: "yes"),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let count = min(max(settings.whole("count"), 1), 1000)
        let lines = (0..<count).map { _ -> String in
            var text = settings["version"] == "7" ? UUIDGenerator.byTime() : UUID().uuidString.lowercased()
            if settings.flag("upper") { text = text.uppercased() }
            if !settings.flag("hyphens") { text = text.replacingOccurrences(of: "-", with: "") }
            return text
        }
        return TextResult(text: lines.joined(separator: "\n"), status: "\(count) \(count == 1 ? "UUID" : "UUIDS")")
    }

    /// A version 7 UUID: 48 bits of the time in milliseconds, then random bits.
    static func byTime(at date: Date = Date()) -> String {
        var bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        let stamp = UInt64(max(date.timeIntervalSince1970, 0) * 1000)
        for index in 0..<6 { bytes[index] = UInt8((stamp >> (8 * UInt64(5 - index))) & 0xFF) }
        bytes[6] = (bytes[6] & 0x0F) | 0x70
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let cuts = [8, 12, 16, 20]
        var parts: [String] = [], from = hex.startIndex
        for cut in cuts {
            let to = hex.index(hex.startIndex, offsetBy: cut)
            parts.append(String(hex[from..<to]))
            from = to
        }
        parts.append(String(hex[from...]))
        return parts.joined(separator: "-")
    }
}
