import Foundation

/// Turns a table written as CSV into JSON, and a JSON list back into CSV. CSV is read properly: quoted
/// fields, doubled quotes, line breaks inside quotes, and commas, semicolons or tabs between fields.
struct CSVJSON: TextTool {
    let info = ToolInfo(
        id: "csv-json", name: "CSV to JSON", summary: "Turn a CSV table into JSON, or JSON into CSV.",
        group: .developer, symbol: "tablecells", words: ["spreadsheet", "table", "convert", "comma", "tsv", "excel", "numbers"]
    )
    let slots = [TextSlot(key: "text", label: "CSV or JSON", prompt: "Paste CSV or JSON here")]
    let options = [
        Option(key: "direction", label: "Convert", kind: .pick([("json", "To JSON"), ("csv", "To CSV")]), start: "json"),
        Option(key: "headings", label: "First row is headings", kind: .toggle, start: "yes"),
        Option(
            key: "guess", label: "Guess numbers and true/false", kind: .toggle, start: "yes",
            hint: "Otherwise every value is written as text.", when: { $0["direction"] != "csv" }
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard let first = text.first(where: { !$0.isWhitespace }) else { return TextResult() }
        // JSON begins with a bracket. What is pasted the wrong way round is said plainly, rather
        // than read as a table of one odd row or as JSON with a mistake at its first letter.
        let bracket = first == "[" || first == "{"
        do {
            if settings["direction"] == "csv" { return try toCSV(text, headings: settings.flag("headings")) }
            var reader = JSONReader(text)
            if bracket, (try? reader.document()) != nil {
                return TextResult(text: "This looks like JSON already. Choose To CSV to turn it into CSV.", status: "THIS IS JSON", failed: true)
            }
            return try toJSON(text, headings: settings.flag("headings"), guess: settings.flag("guess"))
        } catch let mistake as JSONMistake {
            if !bracket {
                return TextResult(text: "This does not look like JSON. Choose To JSON to turn CSV into JSON.", status: "NOT JSON", failed: true)
            }
            return TextResult(
                text: mistake.sentence,
                status: "MISTAKE AT LINE \(mistake.line)", failed: true
            )
        } catch {
            return TextResult(
                text: error.localizedDescription, status: settings["direction"] == "csv" ? "NOT A LIST" : "QUOTE NOT CLOSED", failed: true
            )
        }
    }

    private static func status(rows: Int, columns: Int) -> String {
        "\(rows) \(rows == 1 ? "ROW" : "ROWS") · \(columns) \(columns == 1 ? "COLUMN" : "COLUMNS")"
    }

    // MARK: CSV to JSON

    private func toJSON(_ text: String, headings: Bool, guess: Bool) throws -> TextResult {
        var rows = try CSVJSON.table(text)
        if rows.isEmpty { return TextResult() }
        func value(_ field: String) -> String {
            guess ? CSVJSON.guessed(field) ?? CSVJSON.quoted(field) : CSVJSON.quoted(field)
        }
        guard headings else {
            let lines = rows.map { "  [" + $0.map(value).joined(separator: ", ") + "]" }
            return TextResult(
                text: "[\n" + lines.joined(separator: ",\n") + "\n]",
                status: CSVJSON.status(rows: rows.count, columns: rows.map(\.count).max() ?? 0)
            )
        }
        var names = rows.removeFirst()
        let widest = max(names.count, rows.map(\.count).max() ?? 0)
        // A column with no heading, or the same heading as another, still needs a name of its own.
        var taken = Set<String>()
        for index in 0..<widest {
            var name = index < names.count ? names[index] : ""
            if name.isEmpty { name = "column \(index + 1)" }
            var unique = name, count = 2
            while !taken.insert(unique).inserted {
                unique = "\(name) \(count)"
                count += 1
            }
            if index < names.count { names[index] = unique } else { names.append(unique) }
        }
        let keys = names.map(CSVJSON.quoted)
        let objects = rows.map { row -> String in
            let pairs = keys.indices.map { "    \(keys[$0]): \(value($0 < row.count ? row[$0] : ""))" }
            return "  {\n" + pairs.joined(separator: ",\n") + "\n  }"
        }
        return TextResult(
            text: objects.isEmpty ? "[]" : "[\n" + objects.joined(separator: ",\n") + "\n]",
            status: CSVJSON.status(rows: rows.count, columns: keys.count)
        )
    }

    /// The rows and fields of CSV text. Lines with nothing on them are skipped.
    static func table(_ text: String) throws -> [[String]] {
        var bytes = Array(text.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        let separator = self.separator(bytes), quote = UInt8(ascii: "\"")
        var rows: [[String]] = [], row: [String] = [], field: [UInt8] = []
        var inQuotes = false, wasQuoted = false, line = 1, opened = 1, index = 0

        func endField() {
            row.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
        }
        func endRow() {
            endField()
            if row.count > 1 || !row[0].isEmpty || wasQuoted { rows.append(row) }
            row.removeAll(keepingCapacity: true)
            wasQuoted = false
        }
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if inQuotes {
                if byte == quote {
                    if index < bytes.count, bytes[index] == quote {
                        field.append(quote)
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    if byte == 10 { line += 1 }
                    field.append(byte)
                }
            } else if byte == quote, field.allSatisfy({ $0 == 32 }) {
                // Spaces before an opening quote are not part of the field.
                field.removeAll(keepingCapacity: true)
                inQuotes = true
                wasQuoted = true
                opened = line
            } else if byte == separator {
                endField()
            } else if byte == 10 || byte == 13 {
                if byte == 13, index < bytes.count, bytes[index] == 10 { index += 1 }
                endRow()
                line += 1
            } else {
                field.append(byte)
            }
        }
        if inQuotes { throw Problem("A quote that opens on line \(opened) is never closed.") }
        if !field.isEmpty || !row.isEmpty || wasQuoted { endRow() }
        return rows
    }

    /// What stands between the fields: the one of comma, semicolon and tab found most steadily outside
    /// quotes in the first lines. When several do as well, a tab wins over a semicolon and a semicolon
    /// over a comma, since those are the rarer inside a field.
    static func separator(_ bytes: [UInt8]) -> UInt8 {
        let choices: [UInt8] = [9, UInt8(ascii: ";"), UInt8(ascii: ",")], quote = UInt8(ascii: "\"")
        var counts = [[Int]](repeating: [0], count: choices.count)
        var inQuotes = false, atStart = true, lines = 0, empty = true, index = 0
        let end = min(bytes.count, 256 * 1024)
        while index < end {
            let byte = bytes[index]
            index += 1
            if inQuotes {
                if byte == quote {
                    if index < end, bytes[index] == quote { index += 1 } else { inQuotes = false }
                }
                continue
            }
            if byte == 10 || byte == 13 {
                if !empty {
                    lines += 1
                    if lines == 30 { break }
                    for choice in choices.indices { counts[choice].append(0) }
                }
                empty = true
                atStart = true
                continue
            }
            empty = false
            if byte == 32 { continue }
            // As when reading, a quote only opens a quoted field at the start of one.
            if byte == quote, atStart {
                inQuotes = true
            } else if let choice = choices.firstIndex(of: byte) {
                counts[choice][counts[choice].count - 1] += 1
                atStart = true
                continue
            }
            atStart = false
        }
        if empty, counts[0].count > 1 {
            for choice in choices.indices { counts[choice].removeLast() }
        }
        var best = choices.count - 1, score = (0, 0)
        for choice in choices.indices {
            let mine = (counts[choice].min() ?? 0, counts[choice].reduce(0, +))
            if mine > score {
                best = choice
                score = mine
            }
        }
        return choices[best]
    }

    /// A field as a JSON number, true, false or null, when it reads as one. Numbers with a leading zero
    /// or more than fifteen digits stay text: they are usually codes, and long ones would lose digits.
    static func guessed(_ field: String) -> String? {
        let trimmed = field.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "null" }
        let lower = trimmed.lowercased()
        if lower == "true" || lower == "false" { return lower }
        var digits = Array(trimmed.utf8)[...]
        if digits.first == UInt8(ascii: "-") { digits.removeFirst() }
        let parts = digits.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0 >= 48 && $0 <= 57 } }),
              parts[0].count <= 15, parts[0].count == 1 || parts[0].first != 48
        else { return nil }
        return trimmed
    }

    /// Text as a JSON string, in quotes.
    static func quoted(_ text: String) -> String {
        let hex = Array("0123456789abcdef".utf8)
        var out: [UInt8] = [34]
        out.reserveCapacity(text.utf8.count + 2)
        for byte in text.utf8 {
            switch byte {
            case 34: out += [92, 34]
            case 92: out += [92, 92]
            case 10: out += [92, UInt8(ascii: "n")]
            case 13: out += [92, UInt8(ascii: "r")]
            case 9: out += [92, UInt8(ascii: "t")]
            case 0..<32: out += [92, UInt8(ascii: "u"), 48, 48, hex[Int(byte >> 4)], hex[Int(byte & 15)]]
            default: out.append(byte)
            }
        }
        out.append(34)
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: JSON to CSV

    private func toCSV(_ text: String, headings: Bool) throws -> TextResult {
        var reader = JSONReader(text)
        let wrong = Problem("JSON to CSV needs a list of objects, such as [{\"name\": \"Ada\", \"age\": 36}].")
        var items: [JSONValue]
        switch try reader.document() {
        case .array(let list): items = list
        case .object(let pairs): items = [.object(pairs)]
        case .plain: throw wrong
        }
        if items.isEmpty { return TextResult(text: "", status: CSVJSON.status(rows: 0, columns: 0)) }

        var rows: [[String]] = []
        var columns = 0
        if case .array = items[0] {
            // A list of lists is a table already.
            for item in items {
                guard case .array(let cells) = item else { throw wrong }
                rows.append(cells.map(CSVJSON.cell))
            }
            columns = rows.map(\.count).max() ?? 0
        } else {
            // Every key, in the order first seen.
            var place: [String: Int] = [:], names: [String] = []
            var filled: [[(Int, String)]] = []
            for item in items {
                guard case .object(let pairs) = item else { throw wrong }
                filled.append(pairs.map { pair in
                    let name = CSVJSON.unquoted(pair.key)
                    if place[name] == nil {
                        place[name] = names.count
                        names.append(name)
                    }
                    return (place[name]!, CSVJSON.cell(pair.value))
                })
            }
            columns = names.count
            if headings { rows.append(names) }
            for cells in filled {
                var row = [String](repeating: "", count: names.count)
                for (column, value) in cells { row[column] = value }
                rows.append(row)
            }
        }
        let lines = rows.map { $0.map(CSVJSON.field).joined(separator: ",") }
        return TextResult(text: lines.joined(separator: "\n"), status: CSVJSON.status(rows: items.count, columns: columns))
    }

    /// What goes in a cell for a JSON value: text without its quotes, nothing for null, and anything
    /// nested as the JSON it is.
    private static func cell(_ value: JSONValue) -> String {
        guard case .plain(let text) = value else { return value.small() }
        if text == "null" { return "" }
        return text.hasPrefix("\"") ? unquoted(text) : text
    }

    /// A field as CSV writes it, in quotes only when it has a comma, quote or line break in it, or a
    /// space at either end.
    static func field(_ text: String) -> String {
        let needs = text.utf8.contains { $0 == 44 || $0 == 34 || $0 == 10 || $0 == 13 } || text.hasPrefix(" ") || text.hasSuffix(" ")
        return needs ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
    }

    /// The text a JSON string stands for, given the string with its quotes as written.
    static func unquoted(_ written: String) -> String {
        let units = Array(written.utf16)
        guard units.count >= 2, units.first == 34, units.last == 34 else { return written }
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var index = 1
        let end = units.count - 1
        while index < end {
            let unit = units[index]
            index += 1
            guard unit == 92, index < end else {
                out.append(unit)
                continue
            }
            let escape = units[index]
            index += 1
            switch escape {
            case UInt16(UInt8(ascii: "n")): out.append(10)
            case UInt16(UInt8(ascii: "r")): out.append(13)
            case UInt16(UInt8(ascii: "t")): out.append(9)
            case UInt16(UInt8(ascii: "b")): out.append(8)
            case UInt16(UInt8(ascii: "f")): out.append(12)
            case UInt16(UInt8(ascii: "u")):
                if index + 4 <= end, let code = UInt16(String(utf16CodeUnits: Array(units[index..<(index + 4)]), count: 4), radix: 16) {
                    out.append(code)
                    index += 4
                }
            default: out.append(escape)
            }
        }
        // Halves of a pair written as two \u codes join up here; a half on its own becomes U+FFFD.
        return String(decoding: out, as: UTF16.self)
    }
}
