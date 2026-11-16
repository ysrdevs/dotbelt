import Foundation

/// Tries a regular expression on some text: shows what it finds, what its groups caught, and what the
/// text becomes when the finds are replaced. A search that runs away is stopped.
struct RegexTester: TextTool {
    let info = ToolInfo(
        id: "regex-tester", name: "Regex Tester", summary: "Try a pattern on text and see what it finds.",
        group: .developer, symbol: "asterisk", words: ["regular expression", "regexp", "pattern", "match", "replace", "find", "grep"]
    )
    let slots = [
        TextSlot(key: "pattern", label: "Pattern", prompt: "Such as (\\d+)-(\\d+)", tall: false),
        TextSlot(key: "replace", label: "Replace with", prompt: "Optional, such as $2-$1", tall: false),
        TextSlot(key: "text", label: "Text", prompt: "Type or paste the text to search"),
    ]
    let options = [
        Option(key: "nocase", label: "Ignore capitals", kind: .toggle, start: "no"),
        Option(key: "lines", label: "^ and $ at line breaks", kind: .toggle, start: "no"),
        Option(key: "dotall", label: "Dot matches line breaks", kind: .toggle, start: "no"),
    ]

    /// How many seconds a search may take before it is given up.
    var patience = 2.0

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let pattern = input["pattern"] ?? "", text = input["text"] ?? "", template = input["replace"] ?? ""
        guard !pattern.isEmpty else { return TextResult() }
        var how: NSRegularExpression.Options = []
        if settings.flag("nocase") { how.insert(.caseInsensitive) }
        if settings.flag("lines") { how.insert(.anchorsMatchLines) }
        if settings.flag("dotall") { how.insert(.dotMatchesLineSeparators) }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: how) else {
            return TextResult(text: RegexTester.mistake(in: pattern), status: "BAD PATTERN", failed: true)
        }
        guard !text.isEmpty else { return TextResult(status: "PATTERN OK") }

        let whole = text as NSString, groups = regex.numberOfCaptureGroups, replacing = !template.isEmpty
        let replaced = NSMutableString(), list = NSMutableString()
        var marks: [Mark] = [], count = 0, at = 0, late = false, broke = false
        let start = Date()
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: whole.length)) { match, flags, stop in
            if flags.contains(.internalError) {
                broke = true
                stop.pointee = true
                return
            }
            // With reportProgress this is also called now and then during a long search, with no match.
            if Date().timeIntervalSince(start) > patience {
                late = true
                stop.pointee = true
                return
            }
            guard let match else { return }
            count += 1
            if replacing {
                let new = regex.replacementString(for: match, in: text, offset: 0, template: template)
                replaced.append(whole.substring(with: NSRange(location: at, length: match.range.location - at)))
                if marks.count < RegexTester.most, !new.isEmpty {
                    marks.append(Mark(range: NSRange(location: replaced.length, length: new.utf16.count), kind: .added))
                }
                replaced.append(new)
                at = NSMaxRange(match.range)
                return
            }
            if marks.count < RegexTester.most, match.range.length > 0 { marks.append(Mark(range: match.range, kind: .found)) }
            if groups > 0, count <= RegexTester.listed {
                list.append("\nMatch \(count): \(RegexTester.shown(whole.substring(with: match.range)))")
                for group in 1...groups {
                    let range = match.range(at: group)
                    let caught = range.location == NSNotFound ? "(nothing)" : RegexTester.shown(whole.substring(with: range))
                    list.append("\n  Group \(group): \(caught)")
                }
            }
        }
        if late {
            return TextResult(
                text: "This pattern takes too long on this text, so the search was stopped. "
                    + "A repeat inside a repeat, such as (a+)+, is the usual cause.",
                status: "TOOK TOO LONG", failed: true
            )
        }
        if broke {
            return TextResult(
                text: "This pattern is too much for this text: the search ran out of room. Try it on a shorter text, or make the pattern simpler.",
                status: "TOO COMPLICATED", failed: true
            )
        }

        let found = count == 0 ? "NO MATCHES" : "\(count) \(count == 1 ? "MATCH" : "MATCHES")"
        if replacing {
            replaced.append(whole.substring(from: at))
            return TextResult(text: replaced as String, status: count == 0 ? found : "\(count) REPLACED", marks: marks)
        }
        var written = text
        if groups > 0, count > 0 {
            if count > RegexTester.listed { list.append("\nand \(count - RegexTester.listed) more") }
            // The list comes after an empty line: one line break here, and the one the list starts with.
            marks.append(Mark(range: NSRange(location: whole.length + 2, length: list.length - 1), kind: .quiet))
            written += "\n" + (list as String)
        }
        return TextResult(text: written, status: found, marks: marks)
    }

    /// The most finds that are coloured, and the most that are listed with their groups.
    private static let most = 10_000, listed = 200

    /// What was caught, on one line and not too long.
    private static func shown(_ text: String) -> String {
        var short = text.count > 160 ? String(text.prefix(160)) + "…" : text
        short = short.replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n")
        return short.replacingOccurrences(of: "\r", with: "\\n")
    }

    /// What is wrong with a pattern that could not be used, in words.
    static func mistake(in pattern: String) -> String {
        let characters = Array(pattern), count = characters.count
        var open: [Int] = [], index = 0
        /// Whether there is something just before this point that a repeat could apply to.
        var some = false
        func then(_ words: String) -> String { "This pattern cannot be used. " + words }
        while index < count {
            let character = characters[index]
            switch character {
            case "\\":
                guard index + 1 < count else { return then("It ends with a backslash that has nothing after it.") }
                index += 1
                some = true
            case "[":
                var end = index + 1, depth = 1
                if end < count, characters[end] == "^" { end += 1 }
                if end < count, characters[end] == "]" { end += 1 }
                while end < count, depth > 0 {
                    if characters[end] == "\\" { end += 1 } else if characters[end] == "[" { depth += 1 } else if characters[end] == "]" { depth -= 1 }
                    end += 1
                }
                guard depth == 0 else { return then("The [ at position \(index + 1) is never closed with ].") }
                index = end - 1
                some = true
            case "(":
                open.append(index)
                some = false
                // What follows (? says what kind of group it is; it is not a repeat.
                if index + 1 < count, characters[index + 1] == "?" { index += 1 }
            case ")":
                guard !open.isEmpty else { return then("The ) at position \(index + 1) has no ( before it.") }
                open.removeLast()
                some = true
            case "*", "+", "?":
                guard some else { return then("The \(character) at position \(index + 1) has nothing before it to repeat.") }
                // A ? or + straight after a repeat only changes how greedy it is.
                if index + 1 < count, characters[index + 1] == "?" || characters[index + 1] == "+" { index += 1 }
                some = false
            case "{":
                var end = index + 1
                while end < count, characters[end] != "}" { end += 1 }
                let inside = String(characters[(index + 1)..<end]).split(separator: ",", omittingEmptySubsequences: false)
                let numbers = inside.map { Int($0) }
                let counts = end < count && (1...2).contains(inside.count) && numbers[0] != nil
                    && (inside.count == 1 || numbers[1] != nil || inside[1].isEmpty)
                guard counts else {
                    return then("The { at position \(index + 1) does not start a count such as {3} or {2,5}. To find a real {, write \\{.")
                }
                guard some else { return then("The count at position \(index + 1) has nothing before it to repeat.") }
                if inside.count == 2, let most = numbers[1], let least = numbers[0], least > most {
                    return then("In {\(least),\(most)} the first number is larger than the second.")
                }
                index = end
                if index + 1 < count, characters[index + 1] == "?" || characters[index + 1] == "+" { index += 1 }
                some = false
            case "|":
                some = false
            default:
                some = true
            }
            index += 1
        }
        if let last = open.last { return then("The ( at position \(last + 1) is never closed with ).") }
        return then("Check its brackets, backslashes and counts.")
    }
}
