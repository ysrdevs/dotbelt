import Foundation

/// Puts the lines of a text in order, and can drop repeated and empty ones. Numbers inside lines count
/// as numbers, so "item 2" comes before "item 10", and lines that are nothing but a number go first, by
/// their value.
struct SortLines: TextTool {
    let info = ToolInfo(
        id: "sort-lines", name: "Sort Lines", summary: "Put lines in order and remove the repeats.",
        group: .text, symbol: "arrow.up.arrow.down", words: ["alphabetical", "order", "duplicates", "unique", "dedupe", "reverse", "list"]
    )
    let slots = [TextSlot(key: "text", label: "Lines", prompt: "Type or paste lines here")]
    let options = [
        Option(
            key: "order", label: "Order",
            kind: .pick([("az", "A to Z"), ("za", "Z to A"), ("short", "Shortest first"), ("reverse", "Reverse the order")]), start: "az"
        ),
        Option(key: "unique", label: "Remove duplicates", kind: .toggle, start: "no"),
        Option(
            key: "nocase", label: "Ignore capitals", kind: .toggle, start: "no",
            hint: "Lines that differ only in capitals count as the same."
        ),
        Option(key: "noempty", label: "Remove empty lines", kind: .toggle, start: "no"),
    ]

    /// The language whose alphabet decides the order.
    var locale = Locale.current

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard !text.isEmpty else { return TextResult() }
        var lines = Prose.lines(text).map(String.init)
        let before = lines.count
        let nocase = settings.flag("nocase")

        if settings.flag("noempty") {
            lines.removeAll { $0.allSatisfy(\.isWhitespace) }
        }
        if settings.flag("unique") {
            var seen = Set<String>()
            lines = lines.filter { seen.insert(nocase ? $0.lowercased() : $0).inserted }
        }

        switch settings["order"] {
        case "reverse": lines.reverse()
        case "short":
            let lengths = lines.map(\.count)
            lines = lines.indices.sorted { lengths[$0] != lengths[$1] ? lengths[$0] < lengths[$1] : $0 < $1 }.map { lines[$0] }
        default:
            // Letters go in the order of the alphabet whatever their capitals and accents, and digits
            // by the number they spell. Lines that are otherwise the same keep the order they came in.
            let keys = lines.map { $0 as NSString }, values = lines.map(SortLines.number)
            let how: NSString.CompareOptions = nocase ? [.numeric, .caseInsensitive] : [.numeric]
            let down = settings["order"] == "za"
            let order = lines.indices.sorted { one, two in
                switch (values[one], values[two]) {
                case let (first?, second?) where first != second: return (first < second) != down
                case (.some, nil): return !down
                case (nil, .some): return down
                default: break
                }
                let range = NSRange(location: 0, length: keys[one].length)
                let result = keys[one].compare(lines[two], options: how, range: range, locale: locale)
                if result == .orderedSame { return one < two }
                return (result == .orderedAscending) != down
            }
            lines = order.map { lines[$0] }
        }

        let removed = before - lines.count
        var status = Prose.count(lines.count, "line").uppercased()
        if removed > 0 { status += " · \(Prose.grouped(removed)) REMOVED" }
        return TextResult(text: lines.joined(separator: "\n"), status: status)
    }

    /// The value of a line that is nothing but a number, such as "-12" or "3.50".
    static func number(_ line: String) -> Double? {
        let digits = Array(line.trimmingCharacters(in: .whitespaces).utf8)
        guard !digits.isEmpty, digits.count < 40, digits.contains(where: { $0 >= 48 && $0 <= 57 }) else { return nil }
        for (index, byte) in digits.enumerated() {
            let sign = byte == 43 || byte == 45
            guard (byte >= 48 && byte <= 57) || byte == 46 || (sign && index == 0) else { return nil }
        }
        return Double(String(decoding: digits, as: UTF8.self))
    }
}
