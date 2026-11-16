import Foundation
import NaturalLanguage
import Translation

/// Puts text into another language with the translator that comes with macOS. It is done on this
/// Mac alone: nothing is sent anywhere, and a language the Mac has not got is refused, not fetched.
/// Line breaks, indents and list marks stay where they were, and in subtitles only the spoken lines
/// are touched.
struct Translate: TextTool {
    let info = ToolInfo(
        id: "translate", name: "Translate", summary: "Put text into another language, on this Mac.",
        group: .text, symbol: "globe",
        words: ["translation", "translator", "language", "french", "spanish", "german", "japanese", "chinese", "subtitles", "srt", "vtt", "foreign"]
    )
    let slots = [TextSlot(key: "text", label: "Text", prompt: "Type or paste text, or subtitles")]
    let button: String? = "Translate"

    /// A language that can be translated: its code, as in "fr", and what it is called.
    struct Language: Equatable {
        let code: String
        let name: String
    }

    /// Every language the Mac's translator knows: the most used first, then the rest by name.
    static let known: [Language] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"), ("pt", "Portuguese"),
        ("zh-Hans", "Chinese (Simplified)"), ("ja", "Japanese"), ("ko", "Korean"),
        ("ar", "Arabic"), ("zh-Hant", "Chinese (Traditional)"), ("da", "Danish"), ("nl", "Dutch"), ("fi", "Finnish"), ("he", "Hebrew"),
        ("hi", "Hindi"), ("id", "Indonesian"), ("ms", "Malay"), ("nb", "Norwegian"), ("pl", "Polish"), ("ru", "Russian"), ("sv", "Swedish"),
        ("th", "Thai"), ("tr", "Turkish"), ("uk", "Ukrainian"), ("vi", "Vietnamese"),
    ].map { Language(code: $0.0, name: $0.1) }

    /// The languages offered: this Mac's own first, then the rest in their usual order.
    static func languages(mac: Locale = .current) -> [Language] {
        var all = known
        if let own = language(mac.language.maximalIdentifier), let at = all.firstIndex(of: own) {
            all.insert(all.remove(at: at), at: 0)
        }
        return all
    }

    /// The language meant by a code such as "fr", "pt-BR" or "zh-TW", or by its name.
    static func language(_ value: String) -> Language? {
        let wanted = value.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: "-")
        if let exact = known.first(where: { $0.code.lowercased() == wanted || $0.name.lowercased() == wanted }) { return exact }
        if wanted.count >= 4, !wanted.contains("-"), let named = known.first(where: { $0.name.lowercased().hasPrefix(wanted) }) { return named }
        let parts = wanted.split(separator: "-").map(String.init)
        guard let first = parts.first else { return nil }
        if first == "zh" {
            let old = !Set(parts).isDisjoint(with: ["hant", "tw", "hk", "mo"])
            return known.first { $0.code == (old ? "zh-Hant" : "zh-Hans") }
        }
        let renamed = ["no": "nb", "nn": "nb", "iw": "he", "in": "id"]
        return known.first { $0.code == renamed[first] ?? first }
    }

    /// The language a text is written in, of those that can be translated. English and the Mac's own
    /// languages are taken as a little likelier than the rest, which settles the short texts that
    /// could be one of several.
    static func detect(_ text: String, mac: [String] = Locale.preferredLanguages) -> Language? {
        let own = Set(mac.compactMap { language($0)?.code } + ["en"])
        let total = Double(known.count + own.count * 2)
        var hints: [NLLanguage: Double] = [:]
        for one in known { hints[NLLanguage(rawValue: one.code)] = (own.contains(one.code) ? 3 : 1) / total }
        let reader = NLLanguageRecognizer()
        reader.languageConstraints = Array(hints.keys)
        reader.languageHints = hints
        reader.processString(String(text.prefix(4000)))
        guard let found = reader.dominantLanguage else { return nil }
        return known.first { $0.code == found.rawValue }
    }

    private static let offered = languages()
    private static let turns = Turns()

    let options = [
        Option(key: "to", label: "To", kind: .pick(Translate.offered.map { ($0.code, $0.name) }), start: Translate.offered[0].code),
        Option(
            key: "from", label: "From", kind: .pick([("detect", "Detect")] + Translate.offered.map { ($0.code, $0.name) }), start: "detect",
            hint: "Translated on this Mac. Nothing is sent anywhere."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard text.contains(where: { !$0.isWhitespace }) else { return TextResult() }
        // A newer run of this tool ends an older one that is still at work.
        let passed = Translate.turns.take()
        do {
            return try Translate.translate(text, to: settings["to"], from: settings["from"], stopped: passed)
        } catch let refusal as Refusal {
            return TextResult(text: refusal.message, status: refusal.status, failed: true)
        } catch is Stopped {
            // Whoever asked has asked again since, and is not waiting for this.
            return TextResult()
        } catch {
            return TextResult(text: error.localizedDescription, status: "NOT TRANSLATED", failed: true)
        }
    }

    /// Why a text was not translated: a few words for the display, and a sentence.
    struct Refusal: Error {
        let status: String
        let message: String
    }

    /// The two languages for the display, as in "ENGLISH → FRENCH".
    static func status(_ source: Language, _ target: Language) -> String {
        let full = "\(short(source)) → \(short(target))".uppercased()
        return full.count <= 32 ? full : "\(source.code) → \(target.code)".uppercased()
    }

    /// A language's name with no brackets in it, so that two of them fit on the display.
    private static func short(_ language: Language) -> String {
        switch language.code {
        case "zh-Hans": return "Simplified Chinese"
        case "zh-Hant": return "Traditional Chinese"
        default: return language.name
        }
    }

    /// `text` in the language `to`, from the language `from` or, with "detect", from whichever it is in.
    static func translate(_ text: String, to: String, from: String = "detect", stopped: @escaping () -> Bool = { false }) throws -> TextResult {
        // The Mac has had a translator since macOS 15, but before 26 only a window could use it.
        guard #available(macOS 26, *) else {
            throw Refusal(status: "NEEDS MACOS 26", message: "Translating on the Mac itself needs macOS 26 or later.")
        }
        func unknown(_ value: String) -> Refusal {
            Refusal(status: "NO SUCH LANGUAGE", message: "\"\(value)\" is not a language this tool knows. Give a code such as en, es, fr, de or ja.")
        }
        guard let target = language(to.isEmpty ? offered[0].code : to) else { throw unknown(to) }
        let plan = TranslatePlan(text)
        guard !plan.units.isEmpty else { return TextResult(text: text, status: "NOTHING TO TRANSLATE") }

        let source: Language
        if from.isEmpty || from.lowercased() == "detect" {
            guard let found = detect(plan.sample) else {
                throw Refusal(status: "WHICH LANGUAGE?", message: "The language of this text could not be made out. Choose it under From.")
            }
            source = found
        } else {
            guard let given = language(from) else { throw unknown(from) }
            source = given
        }
        if source == target { return TextResult(text: text, status: "ALREADY IN \(short(target))".uppercased()) }

        // Each unit goes to the translator in stretches short enough to come back whole.
        let stretches = plan.stretches()
        let made = try put(stretches.flatMap { $0 }, from: source, to: target, stopped: stopped)
        let glue = ["zh-Hans", "zh-Hant", "ja"].contains(target.code) ? "" : " "
        var whole: [String] = [], next = 0
        for group in stretches {
            whole.append(made[next..<(next + group.count)].joined(separator: glue))
            next += group.count
        }
        return TextResult(text: plan.rebuilt(with: whole), status: status(source, target))
    }

    /// Hands the texts to the Mac's translator one after another, so that a stop is seen between them.
    @available(macOS 26, *)
    private static func put(_ texts: [String], from source: Language, to target: Language, stopped: @escaping () -> Bool) throws -> [String] {
        let from = Locale.Language(identifier: source.code), to = Locale.Language(identifier: target.code)
        let absent = Refusal(
            status: "NOT ON THIS MAC",
            message: "\(source.name) to \(target.name) is not on this Mac yet. Add both languages in System Settings, under General, Language & Region, Translation Languages, and try again."
        )
        let never = Refusal(status: "CANNOT BE TRANSLATED", message: "This Mac cannot translate \(source.name) into \(target.name).")
        do {
            // Only what is already on the Mac is used. A translator made this way cannot fetch a
            // language, and one that is not here is refused before anything is tried.
            let translator = try Slow.wait(stopped: stopped) { () async throws -> TranslationSession in
                if #available(macOS 26.4, *) {
                    // The Mac may have a careful translator, a quick one, or both. Whichever it has will do.
                    var supported = false
                    for kind in [LanguageAvailability().preferredStrategy, .highFidelity, .lowLatency] {
                        switch await LanguageAvailability(preferredStrategy: kind).status(from: from, to: to) {
                        case .installed: return TranslationSession(installedSource: from, target: to, preferredStrategy: kind)
                        case .supported: supported = true
                        default: break
                        }
                    }
                    throw supported ? absent : never
                }
                switch await LanguageAvailability().status(from: from, to: to) {
                case .installed: return TranslationSession(installedSource: from, target: to)
                case .supported: throw absent
                default: throw never
                }
            }
            var made: [String] = []
            for text in texts {
                if stopped() { throw Stopped() }
                made.append(try Slow.wait(stopped: stopped) { try await translator.translate(text).targetText })
            }
            return made
        } catch let refusal as Refusal {
            throw refusal
        } catch is Stopped {
            throw Stopped()
        } catch TranslationError.notInstalled {
            throw absent
        } catch TranslationError.unsupportedLanguagePairing, TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage {
            throw never
        } catch {
            throw Refusal(status: "NOT TRANSLATED", message: "This text could not be translated.")
        }
    }
}

/// A text taken apart for translating, and put back together afterwards with everything that is not
/// words exactly where it was: line breaks, indents and list marks, and in subtitles the numbers and
/// the times.
struct TranslatePlan {
    /// One line of the text. Only its words are ever translated.
    struct Line {
        /// What comes before the words and stays: an indent, a list mark, an opening tag.
        var lead = ""
        var words = ""
        /// What comes after and stays: spaces, a closing tag, and the line break.
        var tail = ""
    }

    private(set) var lines: [Line] = []
    /// The lines whose words are translated as one: a line by itself, or lines that run on from each
    /// other, such as the rows of one subtitle. Each is a list of places in `lines`.
    private(set) var units: [[Int]] = []
    /// Whether the text is subtitles (.srt or .vtt): then only what follows a line of times is spoken.
    let subtitles: Bool

    /// The most that is handed to the translator at once, in letters. Much more than this and the
    /// end of the translation is lost. A wide character counts as three.
    static let most = 600

    init(_ text: String) {
        let raw = Prose.pieces(text)
        subtitles = raw.contains { TranslatePlan.isTimes($0.line) }
        var spoken = !subtitles
        /// The line before, when this one may run on from it.
        var before: Int?
        for (line, ending) in raw {
            let kept = Line(lead: String(line), tail: String(ending))
            let empty = line.allSatisfy(\.isWhitespace)
            if empty || (subtitles && TranslatePlan.isTimes(line)) {
                if subtitles { spoken = !empty }
                before = nil
                lines.append(kept)
                continue
            }
            guard spoken else {
                lines.append(kept)
                continue
            }
            let parted = TranslatePlan.split(line, tags: subtitles)
            var entry = parted.line
            guard entry.words.contains(where: \.isLetter) else {
                before = nil
                lines.append(kept)
                continue
            }
            entry.tail += ending
            if let before, !parted.marked, subtitles || TranslatePlan.runsOn(lines[before].words, entry.words) {
                units[units.count - 1].append(lines.count)
            } else {
                units.append([lines.count])
            }
            before = lines.count
            lines.append(entry)
        }
    }

    /// Whether a line gives the times of a subtitle, as in "00:01:02,500 --> 00:01:04,000".
    static func isTimes(_ line: Substring) -> Bool {
        line.contains("-->") && line.range(
            of: #"^\s*(\d{1,3}:)?\d{1,2}:\d{2}[.,]\d{1,3}\s+-->\s+(\d{1,3}:)?\d{1,2}:\d{2}[.,]\d{1,3}(\s.*)?$"#, options: .regularExpression
        ) != nil
    }

    /// A line as what stays in front of its words, the words, and what stays behind them. `marked`
    /// says it began with a list mark or a speaker's dash, which makes it a line of its own.
    static func split(_ line: Substring, tags: Bool) -> (line: Line, marked: Bool) {
        var rest = line, entry = Line(), marked = false
        func take(_ pattern: String) -> Bool {
            guard let found = rest.range(of: pattern, options: [.regularExpression, .anchored]), !found.isEmpty else { return false }
            entry.lead += rest[found]
            rest = rest[found.upperBound...]
            return true
        }
        _ = take(#"\s+"#)
        // Bullets, numbers, quote marks, heading signs and tick boxes, each with a space after it.
        while take(#"([-*+•·–—]|\d{1,3}[.)]|>+|#{1,6}|\[[ xX]\])[ \t]+"#) { marked = true }
        // In subtitles, the tags that slant the words or place them on screen.
        while tags, take(#"(<[^<>]{1,60}>|\{\\[^{}]{1,30}\})[ \t]*"#) {}

        func drop(_ pattern: String) -> Bool {
            guard let found = rest.range(of: pattern, options: .regularExpression), !found.isEmpty else { return false }
            entry.tail = String(rest[found]) + entry.tail
            rest = rest[..<found.lowerBound]
            return true
        }
        _ = drop(#"\s+$"#)
        while tags, drop(#"\s*</[^<>]{1,30}>$"#) {}
        entry.words = String(rest)
        return (entry, marked)
    }

    /// Whether a line of plain text carries on from the one before: that one is long enough to have
    /// been folded and stops in the middle of a sentence, and this one starts in small letters.
    static func runsOn(_ before: String, _ line: String) -> Bool {
        let bare = before.reversed().drop(while: { "\"'”’)»]".contains($0) })
        guard before.count >= 40, let last = bare.first, let first = line.first else { return false }
        return !".!?:;…。！？".contains(last) && first.isLowercase
    }

    /// The words of a unit, its lines put end to end.
    func words(of unit: [Int]) -> String {
        unit.map { lines[$0].words }.joined(separator: " ")
    }

    /// Some of the words alone, for working out what language they are in.
    var sample: String {
        units.prefix(200).map(words(of:)).joined(separator: "\n")
    }

    /// The words of each unit in stretches short enough to be translated whole, cut where sentences end.
    func stretches(limit: Int = TranslatePlan.most) -> [[String]] {
        units.map { TranslatePlan.cut(words(of: $0), limit: limit) }
    }

    /// How much room words take, in letters. A wide character counts as three: the translator reads
    /// by pieces of words, and one Chinese character is about as much to it as three Latin letters.
    static func weight(_ text: some StringProtocol) -> Int {
        text.unicodeScalars.reduce(0) { $0 + (MacModel.isWide($1) ? 3 : 1) }
    }

    /// Cuts words into stretches of no more than `limit`, at the ends of sentences where it can. A
    /// sentence longer than that is cut between words, and a word longer than that anywhere. Nothing
    /// is left out: the stretches put end to end are the words again.
    static func cut(_ text: String, limit: Int) -> [String] {
        guard weight(text) > limit else { return [text] }
        let finder = NLTokenizer(unit: .sentence)
        finder.string = text
        // Each sentence runs up to where the next begins, so that no letter falls between two.
        var starts = finder.tokens(for: text.startIndex..<text.endIndex).map(\.lowerBound).filter { $0 > text.startIndex }
        starts.insert(text.startIndex, at: 0)
        starts.append(text.endIndex)
        var parts: [String] = []
        for (from, to) in zip(starts, starts.dropFirst()) {
            let sentence = text[from..<to].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { continue }
            if weight(sentence) <= limit {
                parts.append(sentence)
                continue
            }
            for word in sentence.split(separator: " ") {
                var word = word
                while weight(word) > limit {
                    let fits = MacModel.isWide(word.unicodeScalars.first!) ? limit / 3 : limit
                    parts.append(String(word.prefix(fits)))
                    word = word.dropFirst(fits)
                }
                if !word.isEmpty { parts.append(String(word)) }
            }
        }
        // As many as fit go together, so that the translator sees whole thoughts.
        var stretches: [String] = [], current = ""
        for part in parts {
            if !current.isEmpty, weight(current) + weight(part) + 1 > limit {
                stretches.append(current)
                current = ""
            }
            current += (current.isEmpty ? "" : " ") + part
        }
        if !current.isEmpty { stretches.append(current) }
        return stretches.isEmpty ? [text] : stretches
    }

    /// How much of a unit a line holds: its letters, and a space after each word.
    static func share(_ words: String) -> Int {
        words.split(separator: " ").reduce(0) { $0 + weight($1) + 1 }
    }

    /// Folds translated words into as many rows as the lines they came from, each row with about the
    /// share of the words its line had. Rows break between words, or anywhere in a language written
    /// without spaces.
    static func rows(_ text: String, like shares: [Int]) -> [String] {
        guard shares.count > 1 else { return [text] }
        let words = text.split(separator: " ").map(String.init)
        let total = max(shares.reduce(0, +), 1)
        var rows: [String] = [], quota = 0

        if words.count >= shares.count {
            let whole = share(text)
            var next = 0, used = 0
            for (index, share) in shares.enumerated() {
                quota += share
                let goal = whole * quota / total, last = index == shares.count - 1
                var row: [String] = []
                // Every row gets a word, enough are left for the rows to come, and the last takes the rest.
                while next < words.count - (shares.count - 1 - index) {
                    let size = weight(words[next]) + 1
                    guard row.isEmpty || last || used + (size + 1) / 2 <= goal else { break }
                    row.append(words[next])
                    used += size
                    next += 1
                }
                rows.append(row.joined(separator: " "))
            }
            return rows
        }

        // Too few words to go round: fold between letters, never leaving a closing mark to start a row.
        let letters = Array(text), whole = weight(text)
        var next = 0, used = 0
        for (index, share) in shares.enumerated() {
            quota += share
            let goal = whole * quota / total, last = index == shares.count - 1
            var row = ""
            while next < letters.count {
                let size = weight(String(letters[next]))
                guard last || used + (size + 1) / 2 <= goal || "、。，．！？）」』】,.!?)".contains(letters[next]) else { break }
                row.append(letters[next])
                used += size
                next += 1
            }
            rows.append(row.trimmingCharacters(in: .whitespaces))
        }
        return rows
    }

    /// The whole text again, with the words of each unit replaced by its translation.
    func rebuilt(with translated: [String]) -> String {
        var lines = self.lines
        for (unit, text) in zip(units, translated) {
            // The translator answers a line with a line, but may end it with a break of its own.
            let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            let rows = TranslatePlan.rows(flat, like: unit.map { TranslatePlan.share(lines[$0].words) })
            for (line, row) in zip(unit, rows) { lines[line].words = row }
        }
        return lines.map { $0.lead + $0.words + $0.tail }.joined()
    }
}
