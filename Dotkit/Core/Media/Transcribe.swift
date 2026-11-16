import AVFoundation
import UniformTypeIdentifiers

/// Writes out the speech in sound and video files, as plain text or as subtitles. The speech is worked
/// out on this Mac: nothing is sent anywhere.
struct Transcribe: EachFileTool {
    let info = ToolInfo(
        id: "transcribe", name: "Transcribe", summary: "Write out the speech in sound and video files.",
        group: .media, symbol: "captions.bubble.fill",
        words: ["speech", "text", "subtitles", "captions", "srt", "transcript", "dictation", "voice", "words", "interview", "meeting"]
    )
    let accepts: [UTType] = [.audio, .movie]
    let verb = "Transcribe"
    /// Four recordings at once are written out three times as fast as one after another. More than
    /// four gain next to nothing.
    let lanes = 4
    let doing = "Transcribing"

    /// The languages offered: this Mac's own first, then a handful of common ones. Each is a code
    /// such as "en-GB" and its name in the Mac's language.
    static func languages(mac: Locale = .current) -> [(String, String)] {
        var codes = ["en-US", "en-GB", "es-ES", "fr-FR", "de-DE", "it-IT", "pt-BR", "ja-JP", "zh-CN", "ko-KR"]
        if let language = mac.language.languageCode?.identifier {
            let own = mac.region.map { "\(language)-\($0.identifier)" } ?? language
            codes.removeAll { $0 == own }
            codes.insert(own, at: 0)
        }
        return codes.map { ($0, name(of: $0, mac: mac)) }
    }

    /// What a language is called, as in "English (United Kingdom)".
    static func name(of code: String, mac: Locale = .current) -> String {
        mac.localizedString(forIdentifier: code) ?? code
    }

    private static let offered = languages()

    let options = [
        Option(
            key: "as", label: "Save as", kind: .pick([("text", "Text"), ("subtitles", "Subtitles")]), start: "text",
            hint: "Subtitles are an .srt file, which says when each line is spoken."
        ),
        Option(
            key: "language", label: "Language", kind: .pick(Transcribe.offered), start: Transcribe.offered[0].0,
            hint: "The speech is worked out on this Mac. Nothing is sent anywhere."
        ),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let sound = try Soundtrack.open(
            input, unreadable: "This is not a sound or video file that this Mac can open.", silent: "This file has no sound."
        )
        let language = job.settings["language"].isEmpty ? Transcribe.offered[0].0 : job.settings["language"]
        let words = try Hearing.words(in: sound, language: language, job)
        guard !words.isEmpty else { throw Problem("No speech in \(Transcribe.name(of: language)) could be made out in this file.") }

        let subtitles = job.settings["as"] == "subtitles"
        let lines = subtitles ? Script.lines(words) : []
        let text = subtitles ? Script.srt(lines) : Script.text(words) + "\n"
        let place = job.place(like: input, subtitles ? "srt" : "txt")
        do {
            try text.write(to: place, atomically: true, encoding: .utf8)
        } catch {
            throw Problem("The text could not be saved.")
        }
        let note = subtitles ? "\(lines.count) \(lines.count == 1 ? "line" : "lines")" : "\(words.count) \(words.count == 1 ? "word" : "words")"
        return Output(source: input, file: place, note: note, text: text)
    }
}

/// A word that was heard, and when.
struct Spoken: Equatable {
    var text: String
    /// When it starts and ends, in seconds from the start of the file.
    var start: Double, end: Double
    /// False when it follows the word before with no space, as in languages written without them.
    var spaced = true
}

/// Turns timed words into text to read and into subtitles.
enum Script {
    /// A subtitle: what is on screen from `start` to `end`, in one row or two.
    struct Line: Equatable {
        var start: Double, end: Double
        var text: String
    }

    /// The widest a row of a subtitle may be, in letters. Two rows make a line.
    static let row = 42
    /// The longest a line stays up, in seconds.
    static let longest = 7.0
    /// A silence this long ends a line.
    static let pause = 0.8

    /// The words run together as they were spoken.
    private static func join(_ words: ArraySlice<Spoken>) -> String {
        var text = ""
        for word in words { text += (word.spaced && !text.isEmpty ? " " : "") + word.text }
        return text
    }

    /// How wide a piece of text is on screen, in letters. The letters of Chinese, Japanese and Korean
    /// are twice as wide as these.
    static func width(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { sum, letter in
            let wide = (0x2E80...0xA4CF).contains(letter.value) || (0xAC00...0xD7AF).contains(letter.value)
                || (0xF900...0xFAFF).contains(letter.value) || (0xFF00...0xFF60).contains(letter.value) || letter.value >= 0x20000
            return sum + (wide ? 2 : 1)
        }
    }

    private static func ends(_ word: Spoken, with marks: String) -> Bool {
        word.text.last.map { marks.contains($0) } ?? false
    }

    /// Plain text. A silence of `pause` seconds or more starts a new paragraph.
    static func text(_ words: [Spoken], pause: Double = 2) -> String {
        var paragraphs: [String] = [], first = 0
        for index in words.indices.dropFirst() where words[index].start - words[index - 1].end >= pause {
            paragraphs.append(join(words[first..<index]))
            first = index
        }
        if first < words.count { paragraphs.append(join(words[first...])) }
        return paragraphs.joined(separator: "\n\n")
    }

    /// Subtitles. A line ends where a sentence does or the speaker stops for breath. A sentence too
    /// long for two rows, or for the time a line may stay up, is broken after its last comma if that
    /// leaves a fair piece, and otherwise where it runs out of room.
    static func lines(_ words: [Spoken]) -> [Line] {
        var groups: [ArraySlice<Spoken>] = []
        var first = 0
        for index in words.indices.dropFirst() {
            let said = words[first..<index], last = words[index - 1], next = words[index]
            let long = last.end - words[first].start
            // A sentence of a word or two stays with what follows, so that it does not flash by.
            let sentence = ends(last, with: ".?!。？！…") && (width(join(said)) >= 20 || long >= 1.5)
            if next.start - last.end >= pause || sentence {
                groups.append(said)
                first = index
            } else if !arrange(join(words[first...index])).fits || next.end - words[first].start > longest {
                let comma = said.indices.last { ends(words[$0], with: ",;:，、；：") && width(join(words[first...$0])) >= 30 }
                let end = (comma ?? index - 1) + 1
                groups.append(words[first..<end])
                first = end
            }
        }
        if first < words.count { groups.append(words[first...]) }

        // Each line goes up as its first word starts and stays a moment after its last, for at least a
        // second, but comes down before the next goes up.
        return groups.enumerated().map { index, group in
            let start = group[group.startIndex].start, spoken = group[group.endIndex - 1].end
            var end = max(spoken + 0.2, start + 1)
            if index + 1 < groups.count {
                let next = groups[index + 1]
                end = max(min(end, next[next.startIndex].start - 0.08), start + 0.1)
            }
            return Line(start: start, end: end, text: rows(join(group)))
        }
    }

    /// A line's text in one row, or in two of much the same width when it is too wide for one. It is
    /// split after a comma or the like where that is nearly as even.
    static func rows(_ text: String) -> String {
        arrange(text).text
    }

    /// Text laid out in a row or two, and whether it fits: no row wider than a row may be.
    private static func arrange(_ text: String) -> (text: String, fits: Bool) {
        let whole = width(text)
        guard whole > row else { return (text, true) }
        let letters = Array(text)
        var best: (at: Int, cost: Int, fits: Bool)?
        var before = 0
        for (index, letter) in letters.enumerated() {
            if letter == " ", index > 0, index < letters.count - 1 {
                let after = whole - before - 1
                let fits = before <= row && after <= row
                var cost = abs(after - before)
                if ",;:.?!".contains(letters[index - 1]) { cost -= 8 }
                if best == nil || (fits && !best!.fits) || (fits == best!.fits && cost < best!.cost) { best = (index, cost, fits) }
            }
            before += width(String(letter))
        }
        // Text with no spaces in it is split in the middle.
        guard let best else {
            let half = letters.count / 2
            return (String(letters[..<half]) + "\n" + String(letters[half...]), whole <= row * 2)
        }
        return (String(letters[..<best.at]) + "\n" + String(letters[(best.at + 1)...]), best.fits)
    }

    /// A time as subtitle files write it: 00:01:02,500.
    static func stamp(_ seconds: Double) -> String {
        let thousandths = Int((max(seconds, 0) * 1000).rounded()), whole = thousandths / 1000
        return String(format: "%02d:%02d:%02d,%03d", whole / 3600, whole / 60 % 60, whole % 60, thousandths % 1000)
    }

    /// Subtitles as the text of an .srt file.
    static func srt(_ lines: [Line]) -> String {
        lines.enumerated().map { index, line in
            "\(index + 1)\n\(stamp(line.start)) --> \(stamp(line.end))\n\(line.text)\n"
        }.joined(separator: "\n")
    }
}
