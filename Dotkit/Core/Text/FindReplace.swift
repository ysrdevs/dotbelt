import Foundation

/// Finds every place a word or phrase is written in a text and puts something else there. What to find
/// can also be a pattern, with $1 and so on in the replacement for what its groups caught. A search that
/// runs away is stopped.
struct FindReplace: TextTool {
    let info = ToolInfo(
        id: "find-replace", name: "Find & Replace", summary: "Swap a word or phrase everywhere in a text.",
        group: .text, symbol: "text.magnifyingglass",
        words: ["search", "substitute", "swap", "change", "remove", "delete", "regex", "pattern", "sed"]
    )
    let slots = [
        TextSlot(key: "text", label: "Text", prompt: "Type or paste text here"),
        TextSlot(key: "find", label: "Find", prompt: "What to look for", tall: false),
        TextSlot(key: "replace", label: "Replace with", prompt: "Leave empty to remove what is found", tall: false),
    ]
    let options = [
        Option(key: "case", label: "Match capitals", kind: .toggle, start: "no"),
        Option(key: "words", label: "Whole words only", kind: .toggle, start: "no"),
        Option(
            key: "pattern", label: "Find is a pattern", kind: .toggle, start: "no",
            hint: "A regular expression. In the replacement, $1 is its first group and \\n a line break."
        ),
    ]

    /// How many seconds a search may take before it is given up.
    var patience = 2.0

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? "", find = input["find"] ?? "", new = input["replace"] ?? ""
        guard !find.isEmpty else { return TextResult(text: text, status: text.isEmpty ? "" : "TYPE WHAT TO FIND") }

        let pattern = settings.flag("pattern")
        var how: NSRegularExpression.Options = pattern ? [.anchorsMatchLines] : []
        if !settings.flag("case") { how.insert(.caseInsensitive) }
        var source = pattern ? find : NSRegularExpression.escapedPattern(for: find)
        // The pattern is tried by itself first: wrapped in a group, a stray bracket could pass.
        guard (try? NSRegularExpression(pattern: source, options: how)) != nil else {
            return TextResult(text: FindReplace.mistake(in: find), status: "BAD PATTERN", failed: true)
        }
        if settings.flag("words") {
            // Not \b, which would never be found beside a sign: "$5" is a whole word in "costs $5 now".
            source = "(?<![\\p{L}\\p{N}_])(?:" + source + ")(?![\\p{L}\\p{N}_])"
        }
        guard let regex = try? NSRegularExpression(pattern: source, options: how) else {
            return TextResult(text: FindReplace.mistake(in: find), status: "BAD PATTERN", failed: true)
        }
        var template = NSRegularExpression.escapedTemplate(for: new)
        if pattern {
            template = FindReplace.template(new)
            if let group = FindReplace.groups(in: template).first(where: { $0 > regex.numberOfCaptureGroups }) {
                let has = regex.numberOfCaptureGroups
                return TextResult(
                    text: "The replacement uses $\(group), but the pattern has "
                        + (has == 0 ? "no groups" : has == 1 ? "only 1 group" : "only \(has) groups") + ". A group is a part of the pattern in brackets.",
                    status: "NO GROUP \(group)", failed: true
                )
            }
        }
        guard !text.isEmpty else { return TextResult() }

        let whole = text as NSString
        let replaced = NSMutableString()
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
            let put = regex.replacementString(for: match, in: text, offset: 0, template: template)
            replaced.append(whole.substring(with: NSRange(location: at, length: match.range.location - at)))
            if marks.count < FindReplace.most, !put.isEmpty {
                marks.append(Mark(range: NSRange(location: replaced.length, length: put.utf16.count), kind: .added))
            }
            replaced.append(put)
            at = NSMaxRange(match.range)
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
        guard count > 0 else { return TextResult(text: text, status: "NO MATCHES") }
        replaced.append(whole.substring(from: at))
        return TextResult(
            text: replaced as String, status: "\(Prose.grouped(count)) \(template.isEmpty ? "REMOVED" : "REPLACED")", marks: marks
        )
    }

    /// The most replacements that are coloured.
    private static let most = 10_000

    /// The replacement as the search wants it: \n, \r and \t become the characters they stand for, and
    /// everything else, $1 and \$ included, is left for the search to read.
    static func template(_ typed: String) -> String {
        var out = "", escaped = false
        for character in typed {
            if escaped {
                switch character {
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                default:
                    out.append("\\")
                    out.append(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                out.append(character)
            }
        }
        if escaped { out += "\\\\" }
        return out
    }

    /// The groups a replacement asks for: the digit after each $ that is not escaped.
    static func groups(in template: String) -> [Int] {
        var found: [Int] = [], escaped = false, dollar = false
        for character in template {
            if dollar, let digit = character.wholeNumberValue, character.isASCII { found.append(digit) }
            dollar = !escaped && character == "$"
            escaped = !escaped && character == "\\"
        }
        return found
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
