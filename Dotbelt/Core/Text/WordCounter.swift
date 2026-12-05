import Foundation

/// Counts the words, characters, sentences and lines in a text, says how long it takes to read or to
/// say aloud, and lists the words used most.
struct WordCounter: TextTool {
    let info = ToolInfo(
        id: "word-counter", name: "Word Counter", summary: "Count words, characters, sentences and reading time.",
        group: .text, symbol: "textformat.123", words: ["count", "characters", "letters", "length", "frequency", "speaking"]
    )
    let slots = [TextSlot(key: "text", label: "Text", prompt: "Type or paste text here")]
    let options = [
        Option(
            key: "common", label: "Skip common words", kind: .toggle, start: "yes",
            hint: "Leaves words such as \"the\" and \"and\" out of the most used words."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard !text.isEmpty else { return TextResult() }
        let tally = WordCounter.tally(text)

        var rows: [(String, String)] = [
            ("Words", Prose.grouped(tally.words)),
            ("Characters", Prose.grouped(tally.characters)),
            ("Characters without spaces", Prose.grouped(tally.inked)),
            ("Sentences", Prose.grouped(tally.sentences)),
            ("Paragraphs", Prose.grouped(tally.paragraphs)),
            ("Lines", Prose.grouped(tally.lines)),
            ("Reading time", WordCounter.time(words: tally.words, aMinute: 230)),
            ("Speaking time", WordCounter.time(words: tally.words, aMinute: 150)),
        ]
        let skip = settings.flag("common")
        let most = tally.uses.filter { !skip || !WordCounter.common.contains($0.key) }
            .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.value.first < $1.value.first }
            .prefix(10)
        let top = rows.count
        for (word, use) in most {
            rows.append((word.count > 28 ? String(word.prefix(27)) + "…" : word, Prose.grouped(use.count)))
        }

        let left = rows.map(\.0.count).max() ?? 0, right = rows.map(\.1.count).max() ?? 0
        func line(_ row: (String, String)) -> String {
            row.0 + String(repeating: " ", count: left - row.0.count + 2 + right - row.1.count) + row.1
        }
        var written = rows[..<top].map(line).joined(separator: "\n")
        var marks: [Mark] = []
        if rows.count > top {
            let heading = "Most used words"
            written += "\n\n"
            marks.append(Mark(range: NSRange(location: written.utf16.count, length: heading.utf16.count), kind: .quiet))
            written += heading + "\n" + rows[top...].map(line).joined(separator: "\n")
        }
        return TextResult(text: written, status: Prose.count(tally.words, "word").uppercased(), marks: marks)
    }

    struct Tally {
        var words = 0
        var characters = 0
        /// Characters that are not spaces or line breaks.
        var inked = 0
        var sentences = 0
        /// Lines with something on them.
        var paragraphs = 0
        var lines = 0
        /// Each word in small letters: how often it is used, and where it first came.
        var uses: [String: (count: Int, first: Int)] = [:]
    }

    /// Goes through the text once. A word is a run of letters and digits; an apostrophe, hyphen, full
    /// stop or underscore inside one does not end it ("don't", "well-known", "e.g"), nor does a comma
    /// or colon between digits ("1,000", "10:30"). A sentence ends at . ! or ? before a space, and at
    /// the end of a line.
    static func tally(_ text: String) -> Tally {
        var tally = Tally()
        let scalars = text.unicodeScalars
        var index = scalars.startIndex

        var wordStart = index, wordEnd = index, inWord = false
        /// How long the word in hand is, so that only short ones are looked up as titles.
        var wordLength = 0
        /// 0 for none, 1 for a mark that joins any word, 2 for one that only joins digits.
        var joiner = 0
        var lastWasDigit = false, lastWord = ""
        var sentenceHasWord = false, afterStop = false
        var lineHasInk = false, breaks = 0, endsWithBreak = false, afterReturn = false
        var spaces = 0, pairs = 0

        func closeWord() {
            guard inWord else { return }
            inWord = false
            joiner = 0
            tally.words += 1
            sentenceHasWord = true
            lastWord = String(scalars[wordStart..<wordEnd]).lowercased()
            if let use = tally.uses[lastWord] {
                tally.uses[lastWord] = (use.count + 1, use.first)
            } else {
                tally.uses[lastWord] = (1, tally.uses.count)
            }
        }
        func closeSentence() {
            if sentenceHasWord { tally.sentences += 1 }
            sentenceHasWord = false
            afterStop = false
        }

        while index != scalars.endIndex {
            let scalar = scalars[index], next = scalars.index(after: index)
            defer { index = next }
            let value = scalar.value
            let plain = value < 128
            let digit = plain ? (value >= 48 && value <= 57) : scalar.properties.numericType != nil
            let letter = plain
                ? (value >= 65 && value <= 90) || (value >= 97 && value <= 122)
                : scalar.properties.isAlphabetic
            // Accents written as separate marks belong to the letter before them.
            let mark = !plain && inWord && joiner == 0 && scalar.properties.generalCategory == .nonspacingMark

            if letter || digit || mark {
                if joiner == 2, !digit { closeWord() }
                if !plain, scalar.properties.isIdeographic {
                    // Chinese and Japanese are written without spaces: each character counts as a word.
                    closeWord()
                    wordStart = index
                }
                if !inWord {
                    inWord = true
                    wordStart = index
                    wordLength = 0
                }
                wordEnd = next
                wordLength += 1
                joiner = 0
                lastWasDigit = digit
                lineHasInk = true
                afterStop = false
                endsWithBreak = false
                afterReturn = false
                if !plain, scalar.properties.isIdeographic { closeWord() }
                continue
            }

            let space = plain ? (value == 32 || (value >= 9 && value <= 13)) : scalar.properties.isWhitespace
            if space {
                closeWord()
                spaces += 1
                let isBreak = value == 10 || value == 13 || value == 11 || value == 12 || value == 0x85
                    || value == 0x2028 || value == 0x2029
                if isBreak {
                    if value == 10, afterReturn {
                        // The second half of a Windows line break.
                        pairs += 1
                        afterReturn = false
                        continue
                    }
                    afterReturn = value == 13
                    breaks += 1
                    endsWithBreak = true
                    if lineHasInk { tally.paragraphs += 1 }
                    lineHasInk = false
                    closeSentence()
                } else {
                    afterReturn = false
                    endsWithBreak = false
                    if afterStop { closeSentence() }
                }
                continue
            }

            afterReturn = false
            endsWithBreak = false
            lineHasInk = true
            switch scalar {
            case "'", "\u{2019}", "-", ".", "_":
                let title = scalar == "." && wordLength <= 4 && WordCounter.titles.contains(String(scalars[wordStart..<wordEnd]).lowercased())
                if inWord, joiner == 0, !title {
                    joiner = 1
                    wordLength += 1
                    if scalar == "." { afterStop = true }
                    continue
                }
            case ",", ":":
                if inWord, joiner == 0, lastWasDigit {
                    joiner = 2
                    continue
                }
            default: break
            }
            closeWord()
            switch scalar {
            case ".", "!", "?", "\u{2026}":
                // "Dr." and the like do not end a sentence.
                afterStop = !(scalar == "." && WordCounter.titles.contains(lastWord))
                lastWord = ""
            case "\u{3002}", "\u{FF01}", "\u{FF1F}":
                closeSentence()
            case "\"", "'", ")", "]", "\u{201D}", "\u{2019}", "\u{00BB}":
                break
            default:
                afterStop = false
                lastWord = ""
            }
        }
        closeWord()
        closeSentence()
        if lineHasInk { tally.paragraphs += 1 }
        tally.lines = breaks + (endsWithBreak ? 0 : 1)
        tally.characters = text.count
        // A Windows line break is two spaces to the loop above and one character to the eye.
        tally.inked = tally.characters - (spaces - pairs)
        return tally
    }

    /// How long `words` take at `aMinute` words a minute: "45 sec", "3 min 20 sec", "1 hr 12 min".
    static func time(words: Int, aMinute: Int) -> String {
        let seconds = Int((Double(words) * 60 / Double(aMinute)).rounded())
        if seconds < 60 { return "\(seconds) sec" }
        if seconds < 3600 { return "\(seconds / 60) min" + (seconds % 60 == 0 ? "" : " \(seconds % 60) sec") }
        return "\(seconds / 3600) hr" + (seconds % 3600 < 60 ? "" : " \(seconds % 3600 / 60) min")
    }

    private static let titles: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "e.g", "i.e"]

    /// English words too common to say anything about a text.
    static let common: Set<String> = [
        "a", "about", "after", "all", "also", "am", "an", "and", "any", "are", "as", "at", "be", "because", "been",
        "but", "by", "can", "could", "did", "do", "does", "for", "from", "had", "has", "have", "he", "her", "here",
        "him", "his", "how", "i", "if", "in", "into", "is", "it", "its", "it's", "just", "me", "more", "most", "my",
        "no", "not", "of", "on", "one", "only", "or", "other", "our", "out", "over", "she", "so", "some", "such",
        "than", "that", "the", "their", "them", "then", "there", "these", "they", "this", "those", "to", "too", "up",
        "us", "very", "was", "we", "were", "what", "when", "where", "which", "who", "why", "will", "with", "would",
        "you", "your", "i'm", "don't", "it\u{2019}s", "i\u{2019}m", "don\u{2019}t",
    ]
}
