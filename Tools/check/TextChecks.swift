import CoreText
import Foundation
import PDFKit

/// How many seconds `work` takes.
private func seconds(_ work: () -> Void) -> Double {
    let start = Date()
    work()
    return Date().timeIntervalSince(start)
}

/// A PDF made here: a page given as `typed:` has real text, a page given as `scanned:` is only a
/// picture of its words, as a scanner would make.
private func scannedPDF(_ name: String, pages: [(typed: String?, scanned: String?)], corner: Bool = false) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    for page in pages {
        context.beginPDFPage(nil)
        // A black square in the top left corner, to tell which way up the page is.
        if corner { context.fill(CGRect(x: 0, y: 692, width: 100, height: 100)) }
        if let words = page.typed {
            let text = NSAttributedString(string: words, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 30, nil)])
            context.textPosition = CGPoint(x: 56, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        if let words = page.scanned {
            context.draw(Fixture.drawing(width: 1600, height: 1200, words: words), in: CGRect(x: 56, y: 250, width: 500, height: 375))
        }
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

/// Whether a picture is dark at a point, counted from its top left corner.
private func isDark(_ image: CGImage, _ x: Int, _ y: Int) -> Bool {
    var pixel = [UInt8](repeating: 0, count: 4)
    guard let context = CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return false }
    // Drawn so that the point asked for lands on the one pixel there is.
    context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    return Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2]) < 200
}

func checkText() {
    section("Text")
    checkShelf(TextShelf.tools, .text)

    // Extract Text
    do {
        let tool = ExtractText()
        let photo = Fixture.photo("words.jpg", words: "Dotbelt reads 2026")
        let before = try? Data(contentsOf: photo)
        let made = run(tool, [photo])
        let saved = made.first?.file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        print("     the photo reads: \(made.first?.text ?? made.first?.note ?? "")")
        check(made.count == 1 && made[0].text == "Dotbelt reads 2026" && made[0].note == "3 words", "Extract Text reads the words in a photo and counts them")
        check(made.first?.file?.lastPathComponent == "words.txt" && saved == "Dotbelt reads 2026\n", "it saves them as a .txt file named after the photo")
        check((try? Data(contentsOf: photo)) == before && before != nil, "the photo is still there and unchanged")

        let accents = run(tool, [Fixture.photo("accents.png", width: 1200, height: 900, kind: .png, words: "Café Zürich")])
        print("     a PNG with accents reads: \(accents.first?.text ?? accents.first?.note ?? "")")
        check(accents.first?.text == "Café Zürich" && accents.first?.note == "2 words", "accents are read, from a PNG too")

        // A page of several lines, as a screenshot of a note would be.
        let note = Fixture.folder.appendingPathComponent("note.png")
        let lines = ["Shopping for Sunday", "Six eggs and some flour", "Two lemons", "Call Maria at 4 pm"]
        if let context = CGContext(
            data: nil, width: 1400, height: 900, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1400, height: 900))
            for (index, line) in lines.enumerated() {
                let text = NSAttributedString(string: line, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 64, nil)])
                context.textPosition = CGPoint(x: 90, y: 740 - index * 170)
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
            }
            if let image = context.makeImage() { try? Picture.save(image, to: note, as: .png) }
        }
        let read = run(tool, [note])
        print("     the note reads: \((read.first?.text ?? read.first?.note ?? "").replacingOccurrences(of: "\n", with: " / "))")
        check(read.first?.text == lines.joined(separator: "\n") && read.first?.note == "15 words", "several lines are read in order, top to bottom")

        let typed = Fixture.pdf("typed.pdf", pages: 3)
        let pages = run(tool, [typed])
        check(pages.first?.text == "Page 1\n\nPage 2\n\nPage 3" && pages.first?.note == "6 words", "a PDF with text of its own gives that text, page by page")

        let mixed = scannedPDF("mixed.pdf", pages: [("Typed first page", nil), (nil, "Scanned 42"), ("Typed last page", nil)])
        let held = try? Data(contentsOf: mixed)
        let both = run(tool, [mixed])
        print("     the mixed PDF reads: \((both.first?.text ?? both.first?.note ?? "").replacingOccurrences(of: "\n", with: " / "))")
        check(both.first?.text == "Typed first page\n\nScanned 42\n\nTyped last page" && both.first?.note == "8 words", "a scanned page among typed ones is read as a picture, in its place")
        check((try? Data(contentsOf: mixed)) == held && held != nil, "the PDF is unchanged")

        // A page that is shown turned a quarter to the right: what was its top left corner, marked
        // here with a black square, is then at the top right.
        let turned = Fixture.folder.appendingPathComponent("turned.pdf")
        if let document = PDFDocument(url: scannedPDF("upright.pdf", pages: [(nil, "Sideways 7")], corner: true)) {
            document.page(at: 0)?.rotation = 90
            document.write(to: turned)
        }
        let side = run(tool, [turned])
        let again = PDFDocument(url: turned)
        let drawn = again?.page(at: 0).flatMap { ExtractText.picture(of: $0) }
        print("     a turned Letter page is drawn at \(drawn?.width ?? 0) by \(drawn?.height ?? 0)")
        check(drawn?.width == 2200 && drawn?.height == 1700, "a page is drawn at 200 dots per inch")
        check(drawn.map { isDark($0, 2100, 100) && !isDark($0, 100, 100) && !isDark($0, 100, 1600) && !isDark($0, 2100, 1600) } == true, "and turned the way it is shown, on white")
        check(side.first?.text == "Sideways 7", "the words on a turned page are still read")

        // Stopping after the first of three scanned pages.
        let long = scannedPDF("three-scans.pdf", pages: [(nil, "First 1"), (nil, "Second 2"), (nil, "Third 3")])
        let folder = scratch.appendingPathComponent("out/extract-text-stopped", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var steps: [Double] = [], halted = false
        let job = Job(inputs: [long], settings: Settings(), folder: folder, report: { fraction, _ in steps.append(fraction) }, stopped: { steps.count >= 2 })
        do { _ = try tool.run(job) } catch is Stopped { halted = true } catch {}
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"]
        check(halted && left.isEmpty && steps.count == 2 && abs(steps[1] - 1.0 / 3) < 0.001, "it reports each page as it goes, and stopping part way leaves no file behind")
        check(run(tool, [long]).first?.text == "First 1\n\nSecond 2\n\nThird 3", "left alone, the same three scanned pages are all read")

        let blank = Fixture.pdf("blank.pdf", pages: 1) { _ in "" }
        let none = run(tool, [blank])
        check(none.first?.failed == true && none.first?.note.contains("No words") == true, "a page with nothing on it is a plain failure")
        let broken = Fixture.text("not-a-picture.png", "hello")
        let locked = Fixture.pdf("locked.pdf", pages: 1, password: "secret")
        let several = run(tool, [broken, locked, photo])
        check(several.count == 3 && several[0].failed && several[1].failed && several[1].note.contains("password") && !several[2].failed, "a broken picture and a locked PDF fail by themselves and the rest carry on")
        check(several[0].file == nil && several[2].file?.lastPathComponent == "words.txt", "a failure leaves no file behind")
    }

    // Word Counter
    do {
        let tool = WordCounter()
        let text = "The quick brown fox jumps over the lazy dog. The dog sleeps!\n\nIs it 3.14 or 1,000? Don't know."
        let counted = run(tool, ["text": text])
        print(counted.text.split(separator: "\n", omittingEmptySubsequences: false).map { "     " + $0 }.joined(separator: "\n"))
        let rows = counted.text.components(separatedBy: "\n")
        func row(_ label: String, _ value: String, in lines: [String] = rows) -> Bool {
            lines.contains { $0.hasPrefix(label + " ") && $0.hasSuffix(" " + value) }
        }
        check(counted.status == "19 WORDS" && row("Words", "19"), "Word Counter counts 19 words, taking 3.14, 1,000 and Don't as one each")
        check(row("Characters", "94") && row("Characters without spaces", "75"), "it counts 94 characters, 75 without spaces and line breaks")
        check(row("Sentences", "4") && row("Paragraphs", "2") && row("Lines", "3"), "it counts 4 sentences, 2 paragraphs and 3 lines")
        check(row("Reading time", "5 sec") && row("Speaking time", "8 sec"), "reading at 230 and speaking at 150 words a minute")
        check(Set(rows.filter { !$0.isEmpty && $0 != "Most used words" }.map(\.count)).count == 1, "the table is lined up")
        let list = Array(rows.drop { $0 != "Most used words" }.dropFirst())
        check(list.count == 10 && list[0].hasPrefix("dog ") && list[0].hasSuffix(" 2") && list[1].hasPrefix("quick ") && !list.contains { $0.hasPrefix("the ") }, "the most used words leave out \"the\" and start with dog, 2")
        let every = run(tool, ["text": text], ["common": "no"]).text.components(separatedBy: "\n")
        check(row("the", "3", in: every) && row("dog", "2", in: every), "with common words kept, \"the\" leads with 3")
        check(counted.marks.count == 1 && (counted.text as NSString).substring(with: counted.marks[0].range) == "Most used words", "the heading of the list is marked quiet")

        check(WordCounter.time(words: 230, aMinute: 230) == "1 min" && WordCounter.time(words: 345, aMinute: 230) == "1 min 30 sec" && WordCounter.time(words: 20000, aMinute: 150) == "2 hr 13 min", "times are written as minutes, seconds and hours")
        let windows = WordCounter.tally("one two\r\nthree\r\n")
        check(windows.words == 3 && windows.characters == 14 && windows.inked == 11 && windows.lines == 2 && windows.paragraphs == 2, "a Windows line break is one character and ends one line")
        let spaced = WordCounter.tally("one\n\n  \n two \n ")
        check(spaced.lines == 5 && spaced.paragraphs == 2 && spaced.characters == 15 && spaced.inked == 6, "a line of spaces is a line but not a paragraph")
        let accents = WordCounter.tally("Café \u{2615}\u{FE0F} naïve \u{1F600} élan, Cafe\u{301}")
        check(accents.words == 4 && accents.characters == 25 && accents.inked == 20 && accents.uses["naïve"]?.count == 1, "accents stay inside words and emoji are characters, not words")
        let sentences = WordCounter.tally("Dr. Smith arrived at 10:30. \"Really?\" she asked... Yes! A title\nwith no full stop")
        check(sentences.sentences == 6 && sentences.words == 15, "\"Dr.\" does not end a sentence, and a line break does")
        check(WordCounter.tally("你好世界").words == 4, "Chinese characters count as a word each")
        check(run(tool, ["text": ""]).text.isEmpty && run(tool, ["text": ""]).status.isEmpty, "nothing in gives nothing out")
        check(run(tool, ["text": "?!… — \u{1F600}"]).status == "0 WORDS", "punctuation alone is no words, and no list")
        let long = String(repeating: "lorem ipsum dolor sit amet ", count: 40_000)
        var big = TextResult()
        let took = seconds { big = run(tool, ["text": long]) }
        print("     \(Bytes.text(Int64(long.utf8.count))) counted in \(String(format: "%.2f", took)) s")
        check(big.status == "200,000 WORDS" && took < 3, "a megabyte of text is counted in good time")
        let dotted = String(repeating: "a.", count: 500_000)
        let tookDotted = seconds { big = run(tool, ["text": dotted]) }
        check(big.status == "1 WORD" && tookDotted < 3, "and so is a megabyte that is one long word")
    }

    // Case Converter
    do {
        let tool = CaseConverter()
        func change(_ text: String, _ kind: String) -> String { run(tool, ["text": text], ["case": kind]).text }
        check(change("Hello, wörld \u{1F600}", "upper") == "HELLO, WÖRLD \u{1F600}" && change("Hello, WÖRLD \u{1F600}", "lower") == "hello, wörld \u{1F600}", "Case Converter makes capitals and small letters, accents included")
        check(change("the lord of the rings: the return of the king", "title") == "The Lord of the Rings: The Return of the King", "Title Case keeps small words small, except after a colon")
        check(change("WAR AND PEACE\nwhat is it for", "title") == "War and Peace\nWhat Is It For", "it works line by line and gives the last word a capital")
        check(change("a well-known fact. don't panic", "title") == "A Well-Known Fact. Don't Panic", "hyphens and apostrophes are handled")
        check(change("hello WORLD. this is IT! i think i'm done\nnew line", "sentence") == "Hello world. This is it! I think I'm done\nNew line", "Sentence case starts each sentence and line with a capital, and \"I\"")
        check(change("version 3.5 is out. ÉTÉ arrive", "sentence") == "Version 3.5 is out. Été arrive", "a full stop inside a number does not start a sentence")
        let spellings = ["hello world", "hello_world", "helloWorld", "Hello World", "HELLO-WORLD", "  hello   world!"]
        check(spellings.map { change($0, "camel").trimmingCharacters(in: .whitespaces) }.allSatisfy { $0 == "helloWorld" }, "camelCase finds the same words however they were joined")
        check(change("user first name", "pascal") == "UserFirstName" && change("userFirstName", "snake") == "user_first_name" && change("UserFirstName", "kebab") == "user-first-name" && change("user-first-name", "constant") == "USER_FIRST_NAME", "PascalCase, snake_case, kebab-case and CONSTANT_CASE")
        check(change("parseHTTPResponse2xx", "snake") == "parse_http_response2xx" && change("HTML5Parser", "kebab") == "html5-parser", "runs of capitals and digits are split sensibly")
        check(change("first name\r\n  last name\r\n\r\ndon't stop", "snake") == "first_name\r\n  last_name\r\n\r\ndont_stop", "each line becomes one name; line breaks and indents are kept")
        check(change("crème brûlée \u{1F36E}", "camel") == "crèmeBrûlée" && change("über straße", "constant") == "ÜBER_STRASSE", "accents survive and emoji are dropped from names")
        check(change("first name\n---\n\nlast name", "pascal") == "FirstName\n---\n\nLastName", "a line with no words in it stays as it is")
        check(run(tool, ["text": "a b\nc"], ["case": "snake"]).status == "SNAKE CASE · 2 LINES", "the display names the case and the lines")
        check(run(tool, ["text": ""]).text.isEmpty, "nothing in gives nothing out")
        let long = String(repeating: "the quick brown fox jumps over\n", count: 34_000)
        var out = ""
        let took = seconds { out = change(long, "title") }
        var name = ""
        let tookName = seconds { name = change(long, "camel") }
        print("     \(Bytes.text(Int64(long.utf8.count))) to Title Case in \(String(format: "%.2f", took)) s, to camelCase in \(String(format: "%.2f", tookName)) s")
        check(out.hasPrefix("The Quick Brown Fox Jumps Over\n") && out.count == long.count && name.hasPrefix("theQuickBrownFoxJumpsOver\n") && took < 3 && tookName < 3, "a megabyte of text is changed in good time")
    }

    // Sort Lines
    do {
        let tool = SortLines(locale: Locale(identifier: "en_US"))
        func sort(_ text: String, _ changes: [String: String] = [:]) -> TextResult { run(tool, ["text": text], changes) }
        let mixed = "item 10\nbanana\nitem 2\nApple\ncherry\nitem 1"
        check(sort(mixed).text == "Apple\nbanana\ncherry\nitem 1\nitem 2\nitem 10", "Sort Lines goes A to Z whatever the capitals, with item 2 before item 10")
        check(sort(mixed, ["order": "za"]).text == "item 10\nitem 2\nitem 1\ncherry\nbanana\nApple", "Z to A is the other way round")
        check(sort("ccc\na\ndd\nbb", ["order": "short"]).text == "a\ndd\nbb\nccc", "shortest first, keeping the order of lines the same length")
        check(sort("one\ntwo\nthree", ["order": "reverse"]).text == "three\ntwo\none", "the order can be reversed")
        let twice = sort("b\na\nb\nB", ["unique": "yes"])
        check(twice.text == "a\nb\nB" && twice.status == "3 LINES · 1 REMOVED", "duplicates are removed, and capitals make a line different")
        let folded = sort("b\na\nb\nB", ["unique": "yes", "nocase": "yes"])
        check(folded.text == "a\nb" && folded.status == "2 LINES · 2 REMOVED", "ignoring capitals, B is a duplicate of b")
        let holes = sort("b\n\n   \na", ["noempty": "yes"])
        check(holes.text == "a\nb" && holes.status == "2 LINES · 2 REMOVED", "empty lines and lines of spaces can be removed")
        check(sort("b\n\na").text == "\na\nb" && sort("b\n\na").status == "3 LINES", "otherwise empty lines are kept and come first")
        check(sort("zebra\nélan\nEagle\nfig\neagle").text == "eagle\nEagle\nélan\nfig\nzebra", "accented letters sort beside their plain letters")
        check(sort("b\r\nc\r\na\r\n").text == "a\nb\nc", "Windows line breaks are understood")
        check(sort("10\n9\n-5\n2.5\nabc\n2.10\n-10\n1.2.3").text == "-10\n-5\n2.10\n2.5\n9\n10\n1.2.3\nabc", "lines that are only a number go first, by value, negatives and decimals too")
        check(sort("\u{1F34E} apple\n10\n\u{1F34C} banana\n9").text == "9\n10\n\u{1F34C} banana\n\u{1F34E} apple", "emoji lines do no harm")
        check(sort("").text.isEmpty && sort("").status.isEmpty, "nothing in gives nothing out")
        var lines: [String] = [], seed: UInt64 = 42
        for _ in 0..<60_000 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            lines.append("line \(seed >> 40) of text")
        }
        var sorted = TextResult()
        let took = seconds { sorted = sort(lines.joined(separator: "\n"), ["unique": "yes"]) }
        let back = sorted.text.components(separatedBy: "\n")
        print("     \(Bytes.text(Int64(sorted.text.utf8.count))) in \(lines.count) lines sorted in \(String(format: "%.2f", took)) s")
        let numbers = back.compactMap { Int($0.split(separator: " ")[1]) }
        check(numbers.count == Set(lines).count && numbers == numbers.sorted() && took < 5, "a megabyte of lines is sorted by number in good time")
    }

    // Odd input must never crash a tool, and what comes out must still make sense.
    do {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,:-+=%/!?'\"()&#_<>×→✓·")
        let bits = [
            "a", "B", "z", "I", "i", " ", " ", "  ", "\n", "\n", "\r\n", "\r", "\t", "é", "e\u{301}", "\u{1F600}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{1F1EB}\u{1F1F7}", "\u{0}", "\u{FEFF}", "\u{200B}",
            "\u{2028}", "中", "文", "ß", "ǆ", "İ", ".", "..", ",", ";", ":", "!", "?", "'", "\u{2019}", "\"", "-", "_", "(", ")", "0", "1", "9",
            "10", "2.5", "-3", "HTTPServer", "camelCase", "snake_case", "Dr.", "e.g.", "the", "The",
        ]
        var seed: UInt64 = 2026
        func pick(_ below: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33) % below
        }
        // The tools that wait for a button take a while each time, and have checks of their own.
        let tools = TextShelf.tools.compactMap { $0 as? TextTool }.filter { $0.button == nil }
        var runs = 0, bad: [String] = []
        for round in 0..<400 {
            var input = (0..<pick(60)).map { _ in bits[pick(bits.count)] }.joined()
            if round == 0 { input = "" }
            if round == 1 { input = String(repeating: "\r\n", count: 20_000) }
            if round == 2 { input = String(repeating: "a", count: 200_000) }
            if round == 3 { input = String(repeating: "e\u{301}", count: 50_000) }
            // The counter's one pass must agree with counting each thing the plain way.
            let tally = WordCounter.tally(input), plain = Prose.lines(input)
            if !input.isEmpty, tally.characters != input.count || tally.inked != input.filter({ !$0.isWhitespace }).count
                || tally.lines != plain.count || tally.paragraphs != plain.filter({ !$0.allSatisfy(\.isWhitespace) }).count
                || tally.words != tally.uses.values.reduce(0, { $0 + $1.count }) || tally.sentences > tally.words {
                bad.append("word-counter miscounts \(input.debugDescription.prefix(120))")
            }
            for tool in tools {
                var settings: [[String: String]] = [[:]]
                for option in tool.options {
                    var values = ["yes", "no"]
                    if case .pick(let choices) = option.kind { values = choices.map(\.0) }
                    settings = settings.flatMap { one in values.map { one.merging([option.key: $0]) { $1 } } }
                }
                for changes in settings {
                    let result = run(tool, ["text": input], changes)
                    runs += 1
                    let fits = result.status.count <= 32 && result.status.allSatisfy(allowed.contains)
                    let marksFit = result.marks.allSatisfy { $0.range.location >= 0 && NSMaxRange($0.range) <= result.text.utf16.count }
                    let empty = input.isEmpty == (result.text.isEmpty && result.status.isEmpty) || !input.isEmpty
                    var kept = true
                    if tool is CaseConverter {
                        // Changing case never changes how many lines there are.
                        kept = Prose.lines(result.text).count == Prose.lines(input).count
                    }
                    if tool is SortLines, changes["unique"] == "no", changes["noempty"] == "no" {
                        // Sorting only moves lines about.
                        kept = Prose.lines(input).map(String.init).sorted() == result.text.components(separatedBy: "\n").sorted() || input.isEmpty || Prose.lines(input).isEmpty
                    }
                    if !fits || !marksFit || !empty || !kept || result.failed { bad.append("\(tool.info.id) \(changes) on \(input.debugDescription.prefix(80)): \(result.status)") }
                }
            }
        }
        if !bad.isEmpty { print("     " + bad.prefix(5).joined(separator: "\n     ")) }
        check(bad.isEmpty, "\(runs) runs on odd text, with every setting: no crash, statuses that fit, counts that agree, lines neither lost nor made")
    }

    checkFindReplace()
    checkMarkdown()
    checkMarkdownByChance()
    checkTranslate()
    checkSummarize()
}

/// The stretches of a result that are marked.
private func marked(_ result: TextResult) -> [String] {
    result.marks.map { (result.text as NSString).substring(with: $0.range) }
}

private func checkFindReplace() {
    let tool = FindReplace()
    func swap(_ text: String, _ find: String, _ new: String = "", _ changes: [String: String] = [:]) -> TextResult {
        run(tool, ["text": text, "find": find, "replace": new], changes)
    }

    let plain = swap("The cat sat on the mat. THE END", "the", "a")
    check(plain.text == "a cat sat on a mat. a END" && plain.status == "3 REPLACED" && marked(plain) == ["a", "a", "a"] && plain.marks.allSatisfy { $0.kind == .added }, "Find & Replace swaps every find whatever its capitals, counts them, and marks what was put in")
    let exact = swap("The cat sat on the mat. THE END", "the", "a", ["case": "yes"])
    check(exact.text == "The cat sat on a mat. THE END" && exact.status == "1 REPLACED", "with capitals matched, only the same spelling is found")
    let words = swap("cat concat cats Cat's cat_1 (cat)", "cat", "dog", ["words": "yes"])
    check(words.text == "dog concat cats dog's cat_1 (dog)" && words.status == "3 REPLACED", "whole words only leaves concat, cats and cat_1 alone")
    check(swap("costs $5 or $50, or US$5", "$5", "$6", ["words": "yes"]).text == "costs $6 or $50, or US$5", "a whole word may start with a sign")
    check(swap("a.b axb a+b", "a.b", "[$1\\n]").text == "[$1\\n] axb a+b", "without the pattern switch, signs in the find and in the replacement are plain text")
    let groups = swap("2026-11-15 and 1999-01-31", "(\\d+)-(\\d+)-(\\d+)", "$3/$2/$1", ["pattern": "yes"])
    check(groups.text == "15/11/2026 and 31/01/1999" && groups.status == "2 REPLACED" && marked(groups) == ["15/11/2026", "31/01/1999"], "with a pattern, what its groups caught can be used in the replacement")
    check(swap("one, two,three", ",\\s*", "\\n", ["pattern": "yes"]).text == "one\ntwo\nthree" && swap("a\tb", "\\t", "\\t\\\\", ["pattern": "yes"]).text == "a\t\\b" && swap("5 apples", "(\\d+)", "\\$$1", ["pattern": "yes"]).text == "$5 apples", "in a pattern's replacement \\n is a line break, \\\\ a backslash and \\$ a dollar sign")
    check(swap("a\nb\nc", "^", "> ", ["pattern": "yes"]).text == "> a\n> b\n> c" && swap("x  \ny \n", " +$", "", ["pattern": "yes"]).text == "x\ny\n", "^ and $ of a pattern work at every line")
    check(swap("Tom tom TOM", "t(o)m", "<$1>", ["pattern": "yes"]).text == "<o> <o> <O>" && swap("Tom tom TOM", "t(o)m", "<$1>", ["pattern": "yes", "case": "yes"]).text == "Tom <o> TOM" && swap("atom tom", "t.m", "x", ["pattern": "yes", "words": "yes"]).text == "atom x", "capitals and whole words apply to patterns too")
    let gone = swap("a  b   c", " +", "", ["pattern": "yes"])
    check(gone.text == "abc" && gone.status == "2 REMOVED" && gone.marks.isEmpty, "an empty replacement removes what is found, and says so")
    let accents = swap("\u{1F600} café \u{1F600} CAFÉ\r\nÉté", "é", "E")
    check(accents.text == "\u{1F600} cafE \u{1F600} CAFE\r\nEtE" && marked(accents) == ["E", "E", "E", "E"] && accents.status == "4 REPLACED", "accents are found whatever their capitals, and marks land right after emoji and Windows line breaks")
    let missing = swap("hello", "xyz", "q")
    check(missing.status == "NO MATCHES" && missing.text == "hello" && !missing.failed && swap("hello", "", "q").text == "hello" && swap("", "a", "b").text.isEmpty && swap("", "a", "b").status.isEmpty, "nothing found, or nothing to find, leaves the text as it is; nothing in gives nothing out")

    let bad = swap("some text", "(abc", "x", ["pattern": "yes"])
    check(bad.failed && bad.status == "BAD PATTERN" && bad.text == "This pattern cannot be used. The ( at position 1 is never closed with ).", "a bad pattern is a plain failure that says what is wrong")
    check(swap("some text", "a)(b", "x", ["pattern": "yes", "words": "yes"]).failed && swap("", "*a", "", ["pattern": "yes"]).text.hasSuffix("The * at position 1 has nothing before it to repeat.") && swap("x", "a{3,1}", "", ["pattern": "yes"]).text.hasSuffix("In {3,1} the first number is larger than the second."), "so are a)(b with whole words on, *a before there is any text, and a{3,1}")
    check(!swap("(abc", "(abc", "x").failed && swap("(abc *a", "(abc", "x").text == "x *a", "the same signs are fine when the find is not a pattern")
    let noGroup = swap("abc", "(b)", "$2", ["pattern": "yes"])
    check(noGroup.failed && noGroup.status == "NO GROUP 2" && noGroup.text.contains("only 1 group"), "a replacement that asks for a group the pattern lacks is a plain failure")

    var runaway = TextResult()
    let took = seconds { runaway = run(FindReplace(patience: 0.5), ["text": String(repeating: "a", count: 40) + "!", "find": "(a+)+$", "replace": "x"], ["pattern": "yes"]) }
    print("     a runaway pattern was stopped after \(String(format: "%.2f", took)) s: \(runaway.status)")
    check(runaway.failed && runaway.status == "TOOK TOO LONG" && took < 3, "a pattern that would take for ever is stopped and said to take too long")
    let long = String(repeating: "the quick brown fox jumps over the lazy dog\n", count: 24_000)
    var many = TextResult(), shaped = TextResult()
    let tookMany = seconds { many = swap(long, "FOX", "cat") }
    let tookShaped = seconds { shaped = swap(long, "\\b(\\w)(\\w*) dog$", "$2$1", ["pattern": "yes"]) }
    print("     \(Bytes.text(Int64(long.utf8.count))) replaced in \(String(format: "%.2f", tookMany)) s, and by pattern in \(String(format: "%.2f", tookShaped)) s")
    check(many.status == "24,000 REPLACED" && many.text == long.replacingOccurrences(of: "fox", with: "cat") && many.marks.count == 10_000 && tookMany < 3, "a megabyte is searched and replaced in good time; only the first replacements are marked")
    check(shaped.status == "24,000 REPLACED" && shaped.text.hasPrefix("the quick brown fox jumps over the azyl\nthe quick") && tookShaped < 3, "and by a pattern with groups, line by line")
}

private func checkMarkdown() {
    let tool = Markdown()
    func html(_ text: String) -> String { run(tool, ["text": text]).text }
    /// Examples written the way the specification writes them: the Markdown, a line with a full stop,
    /// the HTML. Here → stands for a tab, ␣ for a space that would otherwise be lost and ⍽ for one that does not break.
    func differing(_ examples: String) -> (count: Int, wrong: [String]) {
        func real(_ text: String) -> String {
            text.replacingOccurrences(of: "→", with: "\t").replacingOccurrences(of: "␣", with: " ").replacingOccurrences(of: "⍽", with: "\u{A0}")
        }
        var count = 0, wrong: [String] = []
        for example in examples.components(separatedBy: "\n////\n") {
            let parts = (example + "\n").components(separatedBy: "\n.\n")
            var wanted = parts.count > 1 ? parts[1] : ""
            while wanted.hasSuffix("\n") { wanted.removeLast() }
            count += 1
            let made = html(real(parts[0]))
            if made != real(wanted) { wrong.append("\(parts[0])\n     -- should be\n\(wanted)\n     -- is\n\(made)") }
        }
        return (count, wrong)
    }

    let spec = differing(commonMarkExamples)
    if !spec.wrong.isEmpty { print("     " + spec.wrong.prefix(5).joined(separator: "\n     ")) }
    print("     \(spec.count - spec.wrong.count) of \(spec.count) examples from the CommonMark specification give exactly its HTML")
    check(spec.wrong.isEmpty && spec.count == 648, "Markdown gives the specification's own HTML for all \(spec.count) of its examples tried here")
    let hub = differing(gitHubExamples)
    if !hub.wrong.isEmpty { print("     " + hub.wrong.prefix(5).joined(separator: "\n     ")) }
    check(hub.wrong.isEmpty && hub.count == 29, "and for \(hub.count) examples of GitHub's additions: tables with alignment, task lists, strike-through and bare links")

    // Three examples of the specification come out differently, on purpose.
    check(html("https://example.com") == "<p><a href=\"https://example.com\">https://example.com</a></p>" && html("< https://foo.bar >") == "<p>&lt; <a href=\"https://foo.bar\">https://foo.bar</a> &gt;</p>", "unlike the specification, and like GitHub, a bare address becomes a link")
    check(html("&nbsp; &amp; &copy; &AElig; &Dcaron;\n&frac34; &HilbertSpace; &DifferentialD;\n&ClockwiseContourIntegral; &ngE;") == "<p>\u{A0} &amp; © Æ Ď\n¾ &amp;HilbertSpace; &amp;DifferentialD;\n&amp;ClockwiseContourIntegral; &amp;ngE;</p>", "the common entities are read; the rarest of HTML5's names stay as typed")

    let page = """
    Dotbelt *notes* & <more>
    =======================

    ## Lists

    1. First
    2. Second
       - nested **bold** and ~~gone~~
       - [x] done
    3. Third

    > A quote,
    > > and a quote inside it.

    ```swift
    let a = 1 < 2 && true
    ```

        indented <code>

    Line one\\
    line two with `code`, a [link](https://example.com/?a=1&b=2 "Title") and ![a picture](pic.png).
    See <https://dotbelt.app> or [the docs][docs].

    ---

    | Name | Size |
    |:-----|-----:|
    | a\\*b | 12 |

    [docs]: /docs/ 'Docs'
    """
    let made = run(tool, ["text": page])
    print("     " + made.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(made.text == """
    <h1>Dotbelt <em>notes</em> &amp; <more></h1>
    <h2>Lists</h2>
    <ol>
    <li>First</li>
    <li>Second
    <ul>
    <li>nested <strong>bold</strong> and <del>gone</del></li>
    <li><input checked="" disabled="" type="checkbox"> done</li>
    </ul>
    </li>
    <li>Third</li>
    </ol>
    <blockquote>
    <p>A quote,</p>
    <blockquote>
    <p>and a quote inside it.</p>
    </blockquote>
    </blockquote>
    <pre><code class="language-swift">let a = 1 &lt; 2 &amp;&amp; true
    </code></pre>
    <pre><code>indented &lt;code&gt;
    </code></pre>
    <p>Line one<br />
    line two with <code>code</code>, a <a href="https://example.com/?a=1&amp;b=2" title="Title">link</a> and <img src="pic.png" alt="a picture" />.
    See <a href="https://dotbelt.app">https://dotbelt.app</a> or <a href="/docs/" title="Docs">the docs</a>.</p>
    <hr />
    <table>
    <thead>
    <tr>
    <th align="left">Name</th>
    <th align="right">Size</th>
    </tr>
    </thead>
    <tbody>
    <tr>
    <td align="left">a*b</td>
    <td align="right">12</td>
    </tr>
    </tbody>
    </table>
    """ && made.status == "HTML · 40 LINES" && !made.failed, "a page with headings of both kinds, lists, quotes, code, links, a picture, a rule and a table comes out whole")

    check(html("5 < 6 & \"so\" > 'on'") == "<p>5 &lt; 6 &amp; &quot;so&quot; &gt; 'on'</p>" && html("`<b>` and\n\n    <i>&amp;") == "<p><code>&lt;b&gt;</code> and</p>\n<pre><code>&lt;i&gt;&amp;amp;\n</code></pre>", "text and code are escaped")
    check(html("[x](<a\"b> \"t<i>\")") == "<p><a href=\"a%22b\" title=\"t&lt;i&gt;\">x</a></p>" && html("![a \"b\" < c](p.png)") == "<p><img src=\"p.png\" alt=\"a &quot;b&quot; &lt; c\" /></p>", "and so is what goes inside a link or a picture")
    check(html("<div class=\"note\">\n<b>kept</b> *as typed*\n</div>\n\nA <span onclick=\"x()\">span</span> too.") == "<div class=\"note\">\n<b>kept</b> *as typed*\n</div>\n<p>A <span onclick=\"x()\">span</span> too.</p>", "HTML written in the Markdown is kept as it is")

    let whole = run(tool, ["text": "Intro\n\n# A *fine* day & <more\n\nText."], ["as": "page"])
    check(whole.text.hasPrefix("<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">") && whole.text.contains("<title>A fine day &amp; &lt;more</title>") && whole.text.contains("<style>\nbody {") && whole.text.hasSuffix("<body>\n<p>Intro</p>\n<h1>A <em>fine</em> day &amp; &lt;more</h1>\n<p>Text.</p>\n</body>\n</html>") && whole.status.hasPrefix("PAGE · ") && whole.status.hasSuffix(" LINES"), "as a page it is wrapped in a whole page with a stylesheet, titled by its first heading")
    check(run(tool, ["text": "no heading"], ["as": "page"]).text.contains("<title>Untitled</title>"), "a page with no heading is called Untitled")
    check(html("a\r\n\r\n- b\r\n- c\r\n") == html("a\n\n- b\n- c\n") && html("\u{FEFF}# Hi") == "<h1>Hi</h1>" && html("a\u{0}b") == "<p>a\u{FFFD}b</p>", "Windows line breaks, a byte order mark and a zero byte are handled")
    check(html("").isEmpty && run(tool, ["text": " \n\t\n"]).status.isEmpty && run(tool, ["text": "[only]: /a"]).status == "HTML · 0 LINES", "nothing in gives nothing out")

    // Text built to be slow or deep must still come out, in good time.
    let traps: [(String, String)] = [
        ("5,000 quotes inside each other", String(repeating: "> ", count: 5000) + "deep"),
        ("5,000 lists inside each other", String(repeating: "- ", count: 5000) + "deep"),
        ("20,000 emphasis marks never closed", String(repeating: "*a ", count: 20_000)),
        ("20,000 emphasis marks inside each other", String(repeating: "*a ", count: 10_000) + String(repeating: " a*", count: 10_000)),
        ("20,000 open brackets", String(repeating: "[", count: 20_000) + "a" + String(repeating: "]", count: 20_000)),
        ("10,000 links inside pictures", String(repeating: "![", count: 10_000) + "a" + String(repeating: "](b)", count: 10_000)),
        ("20,000 runs of backticks never closed", (1...200).map { String(repeating: "`", count: $0) + " " }.joined() + String(repeating: "`` ` ", count: 10_000)),
        ("20,000 comments never closed", "x " + String(repeating: "<!-- a ", count: 20_000)),
        ("20,000 tags never closed", String(repeating: "<a b=\"", count: 20_000)),
        ("a table of 20,000 rows", "|a|b|\n|-|-|\n" + String(repeating: "|1|*2*|\n", count: 20_000)),
        ("100,000 line breaks", String(repeating: "a\n\n", count: 50_000)),
    ]
    var slowest = 0.0, slow: [String] = []
    for (name, text) in traps {
        var out = ""
        let took = seconds { out = html(text) }
        slowest = max(slowest, took)
        if took > 3 || out.isEmpty { slow.append("\(name): \(String(format: "%.2f", took)) s") }
    }
    print("     \(traps.count) texts built to be slow or deep: the slowest took \(String(format: "%.2f", slowest)) s")
    check(slow.isEmpty, "quotes, lists, emphasis and brackets thousands deep, and thousands of things never closed, all come out in good time")
    check(html(String(repeating: "> ", count: 5000) + "deep").components(separatedBy: "<blockquote>").count == 101 && html(String(repeating: "*a ", count: 2000) + String(repeating: " a*", count: 2000)).components(separatedBy: "<em>").count == 2001, "quotes nest a hundred deep and no deeper; emphasis as deep as it is written")

    let piece = "## Part\n\nSome *text* with a [link](https://example.com/a?b=1&c=2), `code` and **strong words** in it,\nover two lines.\n\n- one\n- two\n  - three\n\n> quoted\n\n```\ncode <here>\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n"
    let long = String(repeating: piece, count: 1_000_000 / piece.utf8.count + 1)
    var big = TextResult()
    let took = seconds { big = run(tool, ["text": long]) }
    let parts = long.utf8.count / piece.utf8.count
    print("     \(Bytes.text(Int64(long.utf8.count))) of Markdown made into \(Bytes.text(Int64(big.text.utf8.count))) of HTML in \(String(format: "%.2f", took)) s")
    check(big.text.components(separatedBy: "<h2>Part</h2>").count == parts + 1 && big.text.components(separatedBy: "<td>2</td>").count == parts + 1 && big.text.hasSuffix("</tbody>\n</table>") && took < 5, "a megabyte of Markdown is turned into HTML in good time")
}

/// Examples from the CommonMark specification (version 0.31.2), written as it writes them: the Markdown,
/// a line with a full stop, then the HTML. Here → stands for a tab, ␣ for a space at the end of a line and
/// ⍽ for a space that does not break.
private let commonMarkExamples = ####"""
→foo→baz→→bim
.
<pre><code>foo→baz→→bim
</code></pre>
////
  →foo→baz→→bim
.
<pre><code>foo→baz→→bim
</code></pre>
////
    a→a
    ὐ→a
.
<pre><code>a→a
ὐ→a
</code></pre>
////
  - foo

→bar
.
<ul>
<li>
<p>foo</p>
<p>bar</p>
</li>
</ul>
////
- foo

→→bar
.
<ul>
<li>
<p>foo</p>
<pre><code>  bar
</code></pre>
</li>
</ul>
////
>→→foo
.
<blockquote>
<pre><code>  foo
</code></pre>
</blockquote>
////
-→→foo
.
<ul>
<li>
<pre><code>  foo
</code></pre>
</li>
</ul>
////
    foo
→bar
.
<pre><code>foo
bar
</code></pre>
////
 - foo
   - bar
→ - baz
.
<ul>
<li>foo
<ul>
<li>bar
<ul>
<li>baz</li>
</ul>
</li>
</ul>
</li>
</ul>
////
#→Foo
.
<h1>Foo</h1>
////
*→*→*→
.
<hr />
////
\!\"\#\$\%\&\'\(\)\*\+\,\-\.\/\:\;\<\=\>\?\@\[\\\]\^\_\`\{\|\}\~
.
<p>!&quot;#$%&amp;'()*+,-./:;&lt;=&gt;?@[\]^_`{|}~</p>
////
\→\A\a\ \3\φ\«
.
<p>\→\A\a\ \3\φ\«</p>
////
\*not emphasized*
\<br/> not a tag
\[not a link](/foo)
\`not code`
1\. not a list
\* not a list
\# not a heading
\[foo]: /url "not a reference"
\&ouml; not a character entity
.
<p>*not emphasized*
&lt;br/&gt; not a tag
[not a link](/foo)
`not code`
1. not a list
* not a list
# not a heading
[foo]: /url &quot;not a reference&quot;
&amp;ouml; not a character entity</p>
////
\\*emphasis*
.
<p>\<em>emphasis</em></p>
////
foo\
bar
.
<p>foo<br />
bar</p>
////
`` \[\` ``
.
<p><code>\[\`</code></p>
////
    \[\]
.
<pre><code>\[\]
</code></pre>
////
~~~
\[\]
~~~
.
<pre><code>\[\]
</code></pre>
////
<https://example.com?find=\*>
.
<p><a href="https://example.com?find=%5C*">https://example.com?find=\*</a></p>
////
<a href="/bar\/)">
.
<a href="/bar\/)">
////
[foo](/bar\* "ti\*tle")
.
<p><a href="/bar*" title="ti*tle">foo</a></p>
////
[foo]

[foo]: /bar\* "ti\*tle"
.
<p><a href="/bar*" title="ti*tle">foo</a></p>
////
``` foo\+bar
foo
```
.
<pre><code class="language-foo+bar">foo
</code></pre>
////
&#35; &#1234; &#992; &#0;
.
<p># Ӓ Ϡ �</p>
////
&#X22; &#XD06; &#xcab;
.
<p>&quot; ആ ಫ</p>
////
&nbsp &x; &#; &#x;
&#87654321;
&#abcdef0;
&ThisIsNotDefined; &hi?;
.
<p>&amp;nbsp &amp;x; &amp;#; &amp;#x;
&amp;#87654321;
&amp;#abcdef0;
&amp;ThisIsNotDefined; &amp;hi?;</p>
////
&copy
.
<p>&amp;copy</p>
////
&MadeUpEntity;
.
<p>&amp;MadeUpEntity;</p>
////
<a href="&ouml;&ouml;.html">
.
<a href="&ouml;&ouml;.html">
////
[foo](/f&ouml;&ouml; "f&ouml;&ouml;")
.
<p><a href="/f%C3%B6%C3%B6" title="föö">foo</a></p>
////
[foo]

[foo]: /f&ouml;&ouml; "f&ouml;&ouml;"
.
<p><a href="/f%C3%B6%C3%B6" title="föö">foo</a></p>
////
``` f&ouml;&ouml;
foo
```
.
<pre><code class="language-föö">foo
</code></pre>
////
`f&ouml;&ouml;`
.
<p><code>f&amp;ouml;&amp;ouml;</code></p>
////
    f&ouml;f&ouml;
.
<pre><code>f&amp;ouml;f&amp;ouml;
</code></pre>
////
&#42;foo&#42;
*foo*
.
<p>*foo*
<em>foo</em></p>
////
&#42; foo

* foo
.
<p>* foo</p>
<ul>
<li>foo</li>
</ul>
////
foo&#10;&#10;bar
.
<p>foo

bar</p>
////
&#9;foo
.
<p>→foo</p>
////
[a](url &quot;tit&quot;)
.
<p>[a](url &quot;tit&quot;)</p>
////
- `one
- two`
.
<ul>
<li>`one</li>
<li>two`</li>
</ul>
////
***
---
___
.
<hr />
<hr />
<hr />
////
+++
.
<p>+++</p>
////
===
.
<p>===</p>
////
--
**
__
.
<p>--
**
__</p>
////
 ***
  ***
   ***
.
<hr />
<hr />
<hr />
////
    ***
.
<pre><code>***
</code></pre>
////
Foo
    ***
.
<p>Foo
***</p>
////
_____________________________________
.
<hr />
////
 - - -
.
<hr />
////
 **  * ** * ** * **
.
<hr />
////
-     -      -      -
.
<hr />
////
- - - -␣␣␣␣
.
<hr />
////
_ _ _ _ a

a------

---a---
.
<p>_ _ _ _ a</p>
<p>a------</p>
<p>---a---</p>
////
 *-*
.
<p><em>-</em></p>
////
- foo
***
- bar
.
<ul>
<li>foo</li>
</ul>
<hr />
<ul>
<li>bar</li>
</ul>
////
Foo
***
bar
.
<p>Foo</p>
<hr />
<p>bar</p>
////
Foo
---
bar
.
<h2>Foo</h2>
<p>bar</p>
////
* Foo
* * *
* Bar
.
<ul>
<li>Foo</li>
</ul>
<hr />
<ul>
<li>Bar</li>
</ul>
////
- Foo
- * * *
.
<ul>
<li>Foo</li>
<li>
<hr />
</li>
</ul>
////
# foo
## foo
### foo
#### foo
##### foo
###### foo
.
<h1>foo</h1>
<h2>foo</h2>
<h3>foo</h3>
<h4>foo</h4>
<h5>foo</h5>
<h6>foo</h6>
////
####### foo
.
<p>####### foo</p>
////
#5 bolt

#hashtag
.
<p>#5 bolt</p>
<p>#hashtag</p>
////
\## foo
.
<p>## foo</p>
////
# foo *bar* \*baz\*
.
<h1>foo <em>bar</em> *baz*</h1>
////
#                  foo␣␣␣␣␣␣␣␣␣␣␣␣␣␣␣␣␣␣␣␣␣
.
<h1>foo</h1>
////
 ### foo
  ## foo
   # foo
.
<h3>foo</h3>
<h2>foo</h2>
<h1>foo</h1>
////
    # foo
.
<pre><code># foo
</code></pre>
////
foo
    # bar
.
<p>foo
# bar</p>
////
## foo ##
  ###   bar    ###
.
<h2>foo</h2>
<h3>bar</h3>
////
# foo ##################################
##### foo ##
.
<h1>foo</h1>
<h5>foo</h5>
////
### foo ###␣␣␣␣␣
.
<h3>foo</h3>
////
### foo ### b
.
<h3>foo ### b</h3>
////
# foo#
.
<h1>foo#</h1>
////
### foo \###
## foo #\##
# foo \#
.
<h3>foo ###</h3>
<h2>foo ###</h2>
<h1>foo #</h1>
////
****
## foo
****
.
<hr />
<h2>foo</h2>
<hr />
////
Foo bar
# baz
Bar foo
.
<p>Foo bar</p>
<h1>baz</h1>
<p>Bar foo</p>
////
##␣
#
### ###
.
<h2></h2>
<h1></h1>
<h3></h3>
////
Foo *bar*
=========

Foo *bar*
---------
.
<h1>Foo <em>bar</em></h1>
<h2>Foo <em>bar</em></h2>
////
Foo *bar
baz*
====
.
<h1>Foo <em>bar
baz</em></h1>
////
  Foo *bar
baz*→
====
.
<h1>Foo <em>bar
baz</em></h1>
////
Foo
-------------------------

Foo
=
.
<h2>Foo</h2>
<h1>Foo</h1>
////
   Foo
---

  Foo
-----

  Foo
  ===
.
<h2>Foo</h2>
<h2>Foo</h2>
<h1>Foo</h1>
////
    Foo
    ---

    Foo
---
.
<pre><code>Foo
---

Foo
</code></pre>
<hr />
////
Foo
   ----␣␣␣␣␣␣
.
<h2>Foo</h2>
////
Foo
    ---
.
<p>Foo
---</p>
////
Foo
= =

Foo
--- -
.
<p>Foo
= =</p>
<p>Foo</p>
<hr />
////
Foo␣␣
-----
.
<h2>Foo</h2>
////
Foo\
----
.
<h2>Foo\</h2>
////
`Foo
----
`

<a title="a lot
---
of dashes"/>
.
<h2>`Foo</h2>
<p>`</p>
<h2>&lt;a title=&quot;a lot</h2>
<p>of dashes&quot;/&gt;</p>
////
> Foo
---
.
<blockquote>
<p>Foo</p>
</blockquote>
<hr />
////
> foo
bar
===
.
<blockquote>
<p>foo
bar
===</p>
</blockquote>
////
- Foo
---
.
<ul>
<li>Foo</li>
</ul>
<hr />
////
Foo
Bar
---
.
<h2>Foo
Bar</h2>
////
---
Foo
---
Bar
---
Baz
.
<hr />
<h2>Foo</h2>
<h2>Bar</h2>
<p>Baz</p>
////

====
.
<p>====</p>
////
---
---
.
<hr />
<hr />
////
- foo
-----
.
<ul>
<li>foo</li>
</ul>
<hr />
////
    foo
---
.
<pre><code>foo
</code></pre>
<hr />
////
> foo
-----
.
<blockquote>
<p>foo</p>
</blockquote>
<hr />
////
\> foo
------
.
<h2>&gt; foo</h2>
////
Foo

bar
---
baz
.
<p>Foo</p>
<h2>bar</h2>
<p>baz</p>
////
Foo
bar

---

baz
.
<p>Foo
bar</p>
<hr />
<p>baz</p>
////
Foo
bar
* * *
baz
.
<p>Foo
bar</p>
<hr />
<p>baz</p>
////
Foo
bar
\---
baz
.
<p>Foo
bar
---
baz</p>
////
    a simple
      indented code block
.
<pre><code>a simple
  indented code block
</code></pre>
////
  - foo

    bar
.
<ul>
<li>
<p>foo</p>
<p>bar</p>
</li>
</ul>
////
1.  foo

    - bar
.
<ol>
<li>
<p>foo</p>
<ul>
<li>bar</li>
</ul>
</li>
</ol>
////
    <a/>
    *hi*

    - one
.
<pre><code>&lt;a/&gt;
*hi*

- one
</code></pre>
////
    chunk1

    chunk2
␣␣
␣
␣
    chunk3
.
<pre><code>chunk1

chunk2



chunk3
</code></pre>
////
    chunk1
␣␣␣␣␣␣
      chunk2
.
<pre><code>chunk1
␣␣
  chunk2
</code></pre>
////
Foo
    bar
.
<p>Foo
bar</p>
////
    foo
bar
.
<pre><code>foo
</code></pre>
<p>bar</p>
////
# Heading
    foo
Heading
------
    foo
----
.
<h1>Heading</h1>
<pre><code>foo
</code></pre>
<h2>Heading</h2>
<pre><code>foo
</code></pre>
<hr />
////
        foo
    bar
.
<pre><code>    foo
bar
</code></pre>
////

␣␣␣␣
    foo
␣␣␣␣

.
<pre><code>foo
</code></pre>
////
    foo␣␣
.
<pre><code>foo␣␣
</code></pre>
////
```
<
 >
```
.
<pre><code>&lt;
 &gt;
</code></pre>
////
~~~
<
 >
~~~
.
<pre><code>&lt;
 &gt;
</code></pre>
////
``
foo
``
.
<p><code>foo</code></p>
////
```
aaa
~~~
```
.
<pre><code>aaa
~~~
</code></pre>
////
~~~
aaa
```
~~~
.
<pre><code>aaa
```
</code></pre>
////
````
aaa
```
``````
.
<pre><code>aaa
```
</code></pre>
////
~~~~
aaa
~~~
~~~~
.
<pre><code>aaa
~~~
</code></pre>
////
```
.
<pre><code></code></pre>
////
`````

```
aaa
.
<pre><code>
```
aaa
</code></pre>
////
> ```
> aaa

bbb
.
<blockquote>
<pre><code>aaa
</code></pre>
</blockquote>
<p>bbb</p>
////
```

␣␣
```
.
<pre><code>
␣␣
</code></pre>
////
```
```
.
<pre><code></code></pre>
////
 ```
 aaa
aaa
```
.
<pre><code>aaa
aaa
</code></pre>
////
  ```
aaa
  aaa
aaa
  ```
.
<pre><code>aaa
aaa
aaa
</code></pre>
////
   ```
   aaa
    aaa
  aaa
   ```
.
<pre><code>aaa
 aaa
aaa
</code></pre>
////
    ```
    aaa
    ```
.
<pre><code>```
aaa
```
</code></pre>
////
```
aaa
  ```
.
<pre><code>aaa
</code></pre>
////
   ```
aaa
  ```
.
<pre><code>aaa
</code></pre>
////
```
aaa
    ```
.
<pre><code>aaa
    ```
</code></pre>
////
``` ```
aaa
.
<p><code> </code>
aaa</p>
////
~~~~~~
aaa
~~~ ~~
.
<pre><code>aaa
~~~ ~~
</code></pre>
////
foo
```
bar
```
baz
.
<p>foo</p>
<pre><code>bar
</code></pre>
<p>baz</p>
////
foo
---
~~~
bar
~~~
# baz
.
<h2>foo</h2>
<pre><code>bar
</code></pre>
<h1>baz</h1>
////
```ruby
def foo(x)
  return 3
end
```
.
<pre><code class="language-ruby">def foo(x)
  return 3
end
</code></pre>
////
~~~~    ruby startline=3 $%@#$
def foo(x)
  return 3
end
~~~~~~~
.
<pre><code class="language-ruby">def foo(x)
  return 3
end
</code></pre>
////
````;
````
.
<pre><code class="language-;"></code></pre>
////
``` aa ```
foo
.
<p><code>aa</code>
foo</p>
////
~~~ aa ``` ~~~
foo
~~~
.
<pre><code class="language-aa">foo
</code></pre>
////
```
``` aaa
```
.
<pre><code>``` aaa
</code></pre>
////
<table><tr><td>
<pre>
**Hello**,

_world_.
</pre>
</td></tr></table>
.
<table><tr><td>
<pre>
**Hello**,
<p><em>world</em>.
</pre></p>
</td></tr></table>
////
<table>
  <tr>
    <td>
           hi
    </td>
  </tr>
</table>

okay.
.
<table>
  <tr>
    <td>
           hi
    </td>
  </tr>
</table>
<p>okay.</p>
////
 <div>
  *hello*
         <foo><a>
.
 <div>
  *hello*
         <foo><a>
////
</div>
*foo*
.
</div>
*foo*
////
<DIV CLASS="foo">

*Markdown*

</DIV>
.
<DIV CLASS="foo">
<p><em>Markdown</em></p>
</DIV>
////
<div id="foo"
  class="bar">
</div>
.
<div id="foo"
  class="bar">
</div>
////
<div id="foo" class="bar
  baz">
</div>
.
<div id="foo" class="bar
  baz">
</div>
////
<div>
*foo*

*bar*
.
<div>
*foo*
<p><em>bar</em></p>
////
<div id="foo"
*hi*
.
<div id="foo"
*hi*
////
<div class
foo
.
<div class
foo
////
<div *???-&&&-<---
*foo*
.
<div *???-&&&-<---
*foo*
////
<div><a href="bar">*foo*</a></div>
.
<div><a href="bar">*foo*</a></div>
////
<table><tr><td>
foo
</td></tr></table>
.
<table><tr><td>
foo
</td></tr></table>
////
<div></div>
``` c
int x = 33;
```
.
<div></div>
``` c
int x = 33;
```
////
<a href="foo">
*bar*
</a>
.
<a href="foo">
*bar*
</a>
////
<Warning>
*bar*
</Warning>
.
<Warning>
*bar*
</Warning>
////
<i class="foo">
*bar*
</i>
.
<i class="foo">
*bar*
</i>
////
</ins>
*bar*
.
</ins>
*bar*
////
<del>
*foo*
</del>
.
<del>
*foo*
</del>
////
<del>

*foo*

</del>
.
<del>
<p><em>foo</em></p>
</del>
////
<del>*foo*</del>
.
<p><del><em>foo</em></del></p>
////
<pre language="haskell"><code>
import Text.HTML.TagSoup

main :: IO ()
main = print $ parseTags tags
</code></pre>
okay
.
<pre language="haskell"><code>
import Text.HTML.TagSoup

main :: IO ()
main = print $ parseTags tags
</code></pre>
<p>okay</p>
////
<script type="text/javascript">
// JavaScript example

document.getElementById("demo").innerHTML = "Hello JavaScript!";
</script>
okay
.
<script type="text/javascript">
// JavaScript example

document.getElementById("demo").innerHTML = "Hello JavaScript!";
</script>
<p>okay</p>
////
<style
  type="text/css">
h1 {color:red;}

p {color:blue;}
</style>
okay
.
<style
  type="text/css">
h1 {color:red;}

p {color:blue;}
</style>
<p>okay</p>
////
<style
  type="text/css">

foo
.
<style
  type="text/css">

foo
////
> <div>
> foo

bar
.
<blockquote>
<div>
foo
</blockquote>
<p>bar</p>
////
- <div>
- foo
.
<ul>
<li>
<div>
</li>
<li>foo</li>
</ul>
////
<style>p{color:red;}</style>
*foo*
.
<style>p{color:red;}</style>
<p><em>foo</em></p>
////
<!-- foo -->*bar*
*baz*
.
<!-- foo -->*bar*
<p><em>baz</em></p>
////
<script>
foo
</script>1. *bar*
.
<script>
foo
</script>1. *bar*
////
<!-- Foo

bar
   baz -->
okay
.
<!-- Foo

bar
   baz -->
<p>okay</p>
////
<?php

  echo '>';

?>
okay
.
<?php

  echo '>';

?>
<p>okay</p>
////
<!DOCTYPE html>
.
<!DOCTYPE html>
////
<![CDATA[
function matchwo(a,b)
{
  if (a < b && a < 0) then {
    return 1;

  } else {

    return 0;
  }
}
]]>
okay
.
<![CDATA[
function matchwo(a,b)
{
  if (a < b && a < 0) then {
    return 1;

  } else {

    return 0;
  }
}
]]>
<p>okay</p>
////
  <!-- foo -->

    <!-- foo -->
.
  <!-- foo -->
<pre><code>&lt;!-- foo --&gt;
</code></pre>
////
  <div>

    <div>
.
  <div>
<pre><code>&lt;div&gt;
</code></pre>
////
Foo
<div>
bar
</div>
.
<p>Foo</p>
<div>
bar
</div>
////
<div>
bar
</div>
*foo*
.
<div>
bar
</div>
*foo*
////
Foo
<a href="bar">
baz
.
<p>Foo
<a href="bar">
baz</p>
////
<div>

*Emphasized* text.

</div>
.
<div>
<p><em>Emphasized</em> text.</p>
</div>
////
<div>
*Emphasized* text.
</div>
.
<div>
*Emphasized* text.
</div>
////
<table>

<tr>

<td>
Hi
</td>

</tr>

</table>
.
<table>
<tr>
<td>
Hi
</td>
</tr>
</table>
////
<table>

  <tr>

    <td>
      Hi
    </td>

  </tr>

</table>
.
<table>
  <tr>
<pre><code>&lt;td&gt;
  Hi
&lt;/td&gt;
</code></pre>
  </tr>
</table>
////
[foo]: /url "title"

[foo]
.
<p><a href="/url" title="title">foo</a></p>
////
   [foo]:␣
      /url␣␣
           'the title'␣␣

[foo]
.
<p><a href="/url" title="the title">foo</a></p>
////
[Foo*bar\]]:my_(url) 'title (with parens)'

[Foo*bar\]]
.
<p><a href="my_(url)" title="title (with parens)">Foo*bar]</a></p>
////
[Foo bar]:
<my url>
'title'

[Foo bar]
.
<p><a href="my%20url" title="title">Foo bar</a></p>
////
[foo]: /url '
title
line1
line2
'

[foo]
.
<p><a href="/url" title="
title
line1
line2
">foo</a></p>
////
[foo]: /url 'title

with blank line'

[foo]
.
<p>[foo]: /url 'title</p>
<p>with blank line'</p>
<p>[foo]</p>
////
[foo]:
/url

[foo]
.
<p><a href="/url">foo</a></p>
////
[foo]:

[foo]
.
<p>[foo]:</p>
<p>[foo]</p>
////
[foo]: <>

[foo]
.
<p><a href="">foo</a></p>
////
[foo]: <bar>(baz)

[foo]
.
<p>[foo]: <bar>(baz)</p>
<p>[foo]</p>
////
[foo]: /url\bar\*baz "foo\"bar\baz"

[foo]
.
<p><a href="/url%5Cbar*baz" title="foo&quot;bar\baz">foo</a></p>
////
[foo]

[foo]: url
.
<p><a href="url">foo</a></p>
////
[foo]

[foo]: first
[foo]: second
.
<p><a href="first">foo</a></p>
////
[FOO]: /url

[Foo]
.
<p><a href="/url">Foo</a></p>
////
[ΑΓΩ]: /φου

[αγω]
.
<p><a href="/%CF%86%CE%BF%CF%85">αγω</a></p>
////
[foo]: /url
.
////
[
foo
]: /url
bar
.
<p>bar</p>
////
[foo]: /url "title" ok
.
<p>[foo]: /url &quot;title&quot; ok</p>
////
[foo]: /url
"title" ok
.
<p>&quot;title&quot; ok</p>
////
    [foo]: /url "title"

[foo]
.
<pre><code>[foo]: /url &quot;title&quot;
</code></pre>
<p>[foo]</p>
////
```
[foo]: /url
```

[foo]
.
<pre><code>[foo]: /url
</code></pre>
<p>[foo]</p>
////
Foo
[bar]: /baz

[bar]
.
<p>Foo
[bar]: /baz</p>
<p>[bar]</p>
////
# [Foo]
[foo]: /url
> bar
.
<h1><a href="/url">Foo</a></h1>
<blockquote>
<p>bar</p>
</blockquote>
////
[foo]: /url
bar
===
[foo]
.
<h1>bar</h1>
<p><a href="/url">foo</a></p>
////
[foo]: /url
===
[foo]
.
<p>===
<a href="/url">foo</a></p>
////
[foo]: /foo-url "foo"
[bar]: /bar-url
  "bar"
[baz]: /baz-url

[foo],
[bar],
[baz]
.
<p><a href="/foo-url" title="foo">foo</a>,
<a href="/bar-url" title="bar">bar</a>,
<a href="/baz-url">baz</a></p>
////
[foo]

> [foo]: /url
.
<p><a href="/url">foo</a></p>
<blockquote>
</blockquote>
////
aaa

bbb
.
<p>aaa</p>
<p>bbb</p>
////
aaa
bbb

ccc
ddd
.
<p>aaa
bbb</p>
<p>ccc
ddd</p>
////
aaa


bbb
.
<p>aaa</p>
<p>bbb</p>
////
  aaa
 bbb
.
<p>aaa
bbb</p>
////
aaa
             bbb
                                       ccc
.
<p>aaa
bbb
ccc</p>
////
   aaa
bbb
.
<p>aaa
bbb</p>
////
    aaa
bbb
.
<pre><code>aaa
</code></pre>
<p>bbb</p>
////
aaa␣␣␣␣␣
bbb␣␣␣␣␣
.
<p>aaa<br />
bbb</p>
////
␣␣

aaa
␣␣

# aaa

␣␣
.
<p>aaa</p>
<h1>aaa</h1>
////
> # Foo
> bar
> baz
.
<blockquote>
<h1>Foo</h1>
<p>bar
baz</p>
</blockquote>
////
># Foo
>bar
> baz
.
<blockquote>
<h1>Foo</h1>
<p>bar
baz</p>
</blockquote>
////
   > # Foo
   > bar
 > baz
.
<blockquote>
<h1>Foo</h1>
<p>bar
baz</p>
</blockquote>
////
    > # Foo
    > bar
    > baz
.
<pre><code>&gt; # Foo
&gt; bar
&gt; baz
</code></pre>
////
> # Foo
> bar
baz
.
<blockquote>
<h1>Foo</h1>
<p>bar
baz</p>
</blockquote>
////
> bar
baz
> foo
.
<blockquote>
<p>bar
baz
foo</p>
</blockquote>
////
> foo
---
.
<blockquote>
<p>foo</p>
</blockquote>
<hr />
////
> - foo
- bar
.
<blockquote>
<ul>
<li>foo</li>
</ul>
</blockquote>
<ul>
<li>bar</li>
</ul>
////
>     foo
    bar
.
<blockquote>
<pre><code>foo
</code></pre>
</blockquote>
<pre><code>bar
</code></pre>
////
> ```
foo
```
.
<blockquote>
<pre><code></code></pre>
</blockquote>
<p>foo</p>
<pre><code></code></pre>
////
> foo
    - bar
.
<blockquote>
<p>foo
- bar</p>
</blockquote>
////
>
.
<blockquote>
</blockquote>
////
>
>␣␣
>␣
.
<blockquote>
</blockquote>
////
>
> foo
>␣␣
.
<blockquote>
<p>foo</p>
</blockquote>
////
> foo

> bar
.
<blockquote>
<p>foo</p>
</blockquote>
<blockquote>
<p>bar</p>
</blockquote>
////
> foo
> bar
.
<blockquote>
<p>foo
bar</p>
</blockquote>
////
> foo
>
> bar
.
<blockquote>
<p>foo</p>
<p>bar</p>
</blockquote>
////
foo
> bar
.
<p>foo</p>
<blockquote>
<p>bar</p>
</blockquote>
////
> aaa
***
> bbb
.
<blockquote>
<p>aaa</p>
</blockquote>
<hr />
<blockquote>
<p>bbb</p>
</blockquote>
////
> bar
baz
.
<blockquote>
<p>bar
baz</p>
</blockquote>
////
> bar

baz
.
<blockquote>
<p>bar</p>
</blockquote>
<p>baz</p>
////
> bar
>
baz
.
<blockquote>
<p>bar</p>
</blockquote>
<p>baz</p>
////
> > > foo
bar
.
<blockquote>
<blockquote>
<blockquote>
<p>foo
bar</p>
</blockquote>
</blockquote>
</blockquote>
////
>>> foo
> bar
>>baz
.
<blockquote>
<blockquote>
<blockquote>
<p>foo
bar
baz</p>
</blockquote>
</blockquote>
</blockquote>
////
>     code

>    not code
.
<blockquote>
<pre><code>code
</code></pre>
</blockquote>
<blockquote>
<p>not code</p>
</blockquote>
////
A paragraph
with two lines.

    indented code

> A block quote.
.
<p>A paragraph
with two lines.</p>
<pre><code>indented code
</code></pre>
<blockquote>
<p>A block quote.</p>
</blockquote>
////
1.  A paragraph
    with two lines.

        indented code

    > A block quote.
.
<ol>
<li>
<p>A paragraph
with two lines.</p>
<pre><code>indented code
</code></pre>
<blockquote>
<p>A block quote.</p>
</blockquote>
</li>
</ol>
////
- one

 two
.
<ul>
<li>one</li>
</ul>
<p>two</p>
////
- one

  two
.
<ul>
<li>
<p>one</p>
<p>two</p>
</li>
</ul>
////
 -    one

     two
.
<ul>
<li>one</li>
</ul>
<pre><code> two
</code></pre>
////
 -    one

      two
.
<ul>
<li>
<p>one</p>
<p>two</p>
</li>
</ul>
////
   > > 1.  one
>>
>>     two
.
<blockquote>
<blockquote>
<ol>
<li>
<p>one</p>
<p>two</p>
</li>
</ol>
</blockquote>
</blockquote>
////
>>- one
>>
  >  > two
.
<blockquote>
<blockquote>
<ul>
<li>one</li>
</ul>
<p>two</p>
</blockquote>
</blockquote>
////
-one

2.two
.
<p>-one</p>
<p>2.two</p>
////
- foo


  bar
.
<ul>
<li>
<p>foo</p>
<p>bar</p>
</li>
</ul>
////
1.  foo

    ```
    bar
    ```

    baz

    > bam
.
<ol>
<li>
<p>foo</p>
<pre><code>bar
</code></pre>
<p>baz</p>
<blockquote>
<p>bam</p>
</blockquote>
</li>
</ol>
////
- Foo

      bar


      baz
.
<ul>
<li>
<p>Foo</p>
<pre><code>bar


baz
</code></pre>
</li>
</ul>
////
123456789. ok
.
<ol start="123456789">
<li>ok</li>
</ol>
////
1234567890. not ok
.
<p>1234567890. not ok</p>
////
0. ok
.
<ol start="0">
<li>ok</li>
</ol>
////
003. ok
.
<ol start="3">
<li>ok</li>
</ol>
////
-1. not ok
.
<p>-1. not ok</p>
////
- foo

      bar
.
<ul>
<li>
<p>foo</p>
<pre><code>bar
</code></pre>
</li>
</ul>
////
  10.  foo

           bar
.
<ol start="10">
<li>
<p>foo</p>
<pre><code>bar
</code></pre>
</li>
</ol>
////
    indented code

paragraph

    more code
.
<pre><code>indented code
</code></pre>
<p>paragraph</p>
<pre><code>more code
</code></pre>
////
1.     indented code

   paragraph

       more code
.
<ol>
<li>
<pre><code>indented code
</code></pre>
<p>paragraph</p>
<pre><code>more code
</code></pre>
</li>
</ol>
////
1.      indented code

   paragraph

       more code
.
<ol>
<li>
<pre><code> indented code
</code></pre>
<p>paragraph</p>
<pre><code>more code
</code></pre>
</li>
</ol>
////
   foo

bar
.
<p>foo</p>
<p>bar</p>
////
-    foo

  bar
.
<ul>
<li>foo</li>
</ul>
<p>bar</p>
////
-  foo

   bar
.
<ul>
<li>
<p>foo</p>
<p>bar</p>
</li>
</ul>
////
-
  foo
-
  ```
  bar
  ```
-
      baz
.
<ul>
<li>foo</li>
<li>
<pre><code>bar
</code></pre>
</li>
<li>
<pre><code>baz
</code></pre>
</li>
</ul>
////
-␣␣␣
  foo
.
<ul>
<li>foo</li>
</ul>
////
-

  foo
.
<ul>
<li></li>
</ul>
<p>foo</p>
////
- foo
-
- bar
.
<ul>
<li>foo</li>
<li></li>
<li>bar</li>
</ul>
////
- foo
-␣␣␣
- bar
.
<ul>
<li>foo</li>
<li></li>
<li>bar</li>
</ul>
////
1. foo
2.
3. bar
.
<ol>
<li>foo</li>
<li></li>
<li>bar</li>
</ol>
////
*
.
<ul>
<li></li>
</ul>
////
foo
*

foo
1.
.
<p>foo
*</p>
<p>foo
1.</p>
////
 1.  A paragraph
     with two lines.

         indented code

     > A block quote.
.
<ol>
<li>
<p>A paragraph
with two lines.</p>
<pre><code>indented code
</code></pre>
<blockquote>
<p>A block quote.</p>
</blockquote>
</li>
</ol>
////
   1.  A paragraph
       with two lines.

           indented code

       > A block quote.
.
<ol>
<li>
<p>A paragraph
with two lines.</p>
<pre><code>indented code
</code></pre>
<blockquote>
<p>A block quote.</p>
</blockquote>
</li>
</ol>
////
    1.  A paragraph
        with two lines.

            indented code

        > A block quote.
.
<pre><code>1.  A paragraph
    with two lines.

        indented code

    &gt; A block quote.
</code></pre>
////
  1.  A paragraph
with two lines.

          indented code

      > A block quote.
.
<ol>
<li>
<p>A paragraph
with two lines.</p>
<pre><code>indented code
</code></pre>
<blockquote>
<p>A block quote.</p>
</blockquote>
</li>
</ol>
////
  1.  A paragraph
    with two lines.
.
<ol>
<li>A paragraph
with two lines.</li>
</ol>
////
> 1. > Blockquote
continued here.
.
<blockquote>
<ol>
<li>
<blockquote>
<p>Blockquote
continued here.</p>
</blockquote>
</li>
</ol>
</blockquote>
////
> 1. > Blockquote
> continued here.
.
<blockquote>
<ol>
<li>
<blockquote>
<p>Blockquote
continued here.</p>
</blockquote>
</li>
</ol>
</blockquote>
////
- foo
  - bar
    - baz
      - boo
.
<ul>
<li>foo
<ul>
<li>bar
<ul>
<li>baz
<ul>
<li>boo</li>
</ul>
</li>
</ul>
</li>
</ul>
</li>
</ul>
////
- foo
 - bar
  - baz
   - boo
.
<ul>
<li>foo</li>
<li>bar</li>
<li>baz</li>
<li>boo</li>
</ul>
////
10) foo
    - bar
.
<ol start="10">
<li>foo
<ul>
<li>bar</li>
</ul>
</li>
</ol>
////
10) foo
   - bar
.
<ol start="10">
<li>foo</li>
</ol>
<ul>
<li>bar</li>
</ul>
////
- - foo
.
<ul>
<li>
<ul>
<li>foo</li>
</ul>
</li>
</ul>
////
1. - 2. foo
.
<ol>
<li>
<ul>
<li>
<ol start="2">
<li>foo</li>
</ol>
</li>
</ul>
</li>
</ol>
////
- # Foo
- Bar
  ---
  baz
.
<ul>
<li>
<h1>Foo</h1>
</li>
<li>
<h2>Bar</h2>
baz</li>
</ul>
////
- foo
- bar
+ baz
.
<ul>
<li>foo</li>
<li>bar</li>
</ul>
<ul>
<li>baz</li>
</ul>
////
1. foo
2. bar
3) baz
.
<ol>
<li>foo</li>
<li>bar</li>
</ol>
<ol start="3">
<li>baz</li>
</ol>
////
Foo
- bar
- baz
.
<p>Foo</p>
<ul>
<li>bar</li>
<li>baz</li>
</ul>
////
The number of windows in my house is
14.  The number of doors is 6.
.
<p>The number of windows in my house is
14.  The number of doors is 6.</p>
////
The number of windows in my house is
1.  The number of doors is 6.
.
<p>The number of windows in my house is</p>
<ol>
<li>The number of doors is 6.</li>
</ol>
////
- foo

- bar


- baz
.
<ul>
<li>
<p>foo</p>
</li>
<li>
<p>bar</p>
</li>
<li>
<p>baz</p>
</li>
</ul>
////
- foo
  - bar
    - baz


      bim
.
<ul>
<li>foo
<ul>
<li>bar
<ul>
<li>
<p>baz</p>
<p>bim</p>
</li>
</ul>
</li>
</ul>
</li>
</ul>
////
- foo
- bar

<!-- -->

- baz
- bim
.
<ul>
<li>foo</li>
<li>bar</li>
</ul>
<!-- -->
<ul>
<li>baz</li>
<li>bim</li>
</ul>
////
-   foo

    notcode

-   foo

<!-- -->

    code
.
<ul>
<li>
<p>foo</p>
<p>notcode</p>
</li>
<li>
<p>foo</p>
</li>
</ul>
<!-- -->
<pre><code>code
</code></pre>
////
- a
 - b
  - c
   - d
  - e
 - f
- g
.
<ul>
<li>a</li>
<li>b</li>
<li>c</li>
<li>d</li>
<li>e</li>
<li>f</li>
<li>g</li>
</ul>
////
1. a

  2. b

   3. c
.
<ol>
<li>
<p>a</p>
</li>
<li>
<p>b</p>
</li>
<li>
<p>c</p>
</li>
</ol>
////
- a
 - b
  - c
   - d
    - e
.
<ul>
<li>a</li>
<li>b</li>
<li>c</li>
<li>d
- e</li>
</ul>
////
1. a

  2. b

    3. c
.
<ol>
<li>
<p>a</p>
</li>
<li>
<p>b</p>
</li>
</ol>
<pre><code>3. c
</code></pre>
////
- a
- b

- c
.
<ul>
<li>
<p>a</p>
</li>
<li>
<p>b</p>
</li>
<li>
<p>c</p>
</li>
</ul>
////
* a
*

* c
.
<ul>
<li>
<p>a</p>
</li>
<li></li>
<li>
<p>c</p>
</li>
</ul>
////
- a
- b

  c
- d
.
<ul>
<li>
<p>a</p>
</li>
<li>
<p>b</p>
<p>c</p>
</li>
<li>
<p>d</p>
</li>
</ul>
////
- a
- b

  [ref]: /url
- d
.
<ul>
<li>
<p>a</p>
</li>
<li>
<p>b</p>
</li>
<li>
<p>d</p>
</li>
</ul>
////
- a
- ```
  b


  ```
- c
.
<ul>
<li>a</li>
<li>
<pre><code>b


</code></pre>
</li>
<li>c</li>
</ul>
////
- a
  - b

    c
- d
.
<ul>
<li>a
<ul>
<li>
<p>b</p>
<p>c</p>
</li>
</ul>
</li>
<li>d</li>
</ul>
////
* a
  > b
  >
* c
.
<ul>
<li>a
<blockquote>
<p>b</p>
</blockquote>
</li>
<li>c</li>
</ul>
////
- a
  > b
  ```
  c
  ```
- d
.
<ul>
<li>a
<blockquote>
<p>b</p>
</blockquote>
<pre><code>c
</code></pre>
</li>
<li>d</li>
</ul>
////
- a
.
<ul>
<li>a</li>
</ul>
////
- a
  - b
.
<ul>
<li>a
<ul>
<li>b</li>
</ul>
</li>
</ul>
////
1. ```
   foo
   ```

   bar
.
<ol>
<li>
<pre><code>foo
</code></pre>
<p>bar</p>
</li>
</ol>
////
* foo
  * bar

  baz
.
<ul>
<li>
<p>foo</p>
<ul>
<li>bar</li>
</ul>
<p>baz</p>
</li>
</ul>
////
- a
  - b
  - c

- d
  - e
  - f
.
<ul>
<li>
<p>a</p>
<ul>
<li>b</li>
<li>c</li>
</ul>
</li>
<li>
<p>d</p>
<ul>
<li>e</li>
<li>f</li>
</ul>
</li>
</ul>
////
`hi`lo`
.
<p><code>hi</code>lo`</p>
////
`foo`
.
<p><code>foo</code></p>
////
`` foo ` bar ``
.
<p><code>foo ` bar</code></p>
////
` `` `
.
<p><code>``</code></p>
////
`  ``  `
.
<p><code> `` </code></p>
////
` a`
.
<p><code> a</code></p>
////
` `
`  `
.
<p><code> </code>
<code>  </code></p>
////
``
foo
bar␣␣
baz
``
.
<p><code>foo bar   baz</code></p>
////
``
foo␣
``
.
<p><code>foo </code></p>
////
`foo   bar␣
baz`
.
<p><code>foo   bar  baz</code></p>
////
`foo\`bar`
.
<p><code>foo\</code>bar`</p>
////
``foo`bar``
.
<p><code>foo`bar</code></p>
////
` foo `` bar `
.
<p><code>foo `` bar</code></p>
////
*foo`*`
.
<p>*foo<code>*</code></p>
////
[not a `link](/foo`)
.
<p>[not a <code>link](/foo</code>)</p>
////
`<a href="`">`
.
<p><code>&lt;a href=&quot;</code>&quot;&gt;`</p>
////
<a href="`">`
.
<p><a href="`">`</p>
////
`<https://foo.bar.`baz>`
.
<p><code>&lt;https://foo.bar.</code>baz&gt;`</p>
////
<https://foo.bar.`baz>`
.
<p><a href="https://foo.bar.%60baz">https://foo.bar.`baz</a>`</p>
////
```foo``
.
<p>```foo``</p>
////
`foo
.
<p>`foo</p>
////
`foo``bar``
.
<p>`foo<code>bar</code></p>
////
*foo bar*
.
<p><em>foo bar</em></p>
////
a * foo bar*
.
<p>a * foo bar*</p>
////
a*"foo"*
.
<p>a*&quot;foo&quot;*</p>
////
*$*alpha.

*£*bravo.

*€*charlie.
.
<p>*$*alpha.</p>
<p>*£*bravo.</p>
<p>*€*charlie.</p>
////
foo*bar*
.
<p>foo<em>bar</em></p>
////
5*6*78
.
<p>5<em>6</em>78</p>
////
_foo bar_
.
<p><em>foo bar</em></p>
////
_ foo bar_
.
<p>_ foo bar_</p>
////
a_"foo"_
.
<p>a_&quot;foo&quot;_</p>
////
foo_bar_
.
<p>foo_bar_</p>
////
5_6_78
.
<p>5_6_78</p>
////
пристаням_стремятся_
.
<p>пристаням_стремятся_</p>
////
aa_"bb"_cc
.
<p>aa_&quot;bb&quot;_cc</p>
////
foo-_(bar)_
.
<p>foo-<em>(bar)</em></p>
////
_foo*
.
<p>_foo*</p>
////
*foo bar *
.
<p>*foo bar *</p>
////
*foo bar
*
.
<p>*foo bar
*</p>
////
*(*foo)
.
<p>*(*foo)</p>
////
*(*foo*)*
.
<p><em>(<em>foo</em>)</em></p>
////
*foo*bar
.
<p><em>foo</em>bar</p>
////
_foo bar _
.
<p>_foo bar _</p>
////
_(_foo)
.
<p>_(_foo)</p>
////
_(_foo_)_
.
<p><em>(<em>foo</em>)</em></p>
////
_foo_bar
.
<p>_foo_bar</p>
////
_пристаням_стремятся
.
<p>_пристаням_стремятся</p>
////
_foo_bar_baz_
.
<p><em>foo_bar_baz</em></p>
////
_(bar)_.
.
<p><em>(bar)</em>.</p>
////
**foo bar**
.
<p><strong>foo bar</strong></p>
////
** foo bar**
.
<p>** foo bar**</p>
////
a**"foo"**
.
<p>a**&quot;foo&quot;**</p>
////
foo**bar**
.
<p>foo<strong>bar</strong></p>
////
__foo bar__
.
<p><strong>foo bar</strong></p>
////
__ foo bar__
.
<p>__ foo bar__</p>
////
__
foo bar__
.
<p>__
foo bar__</p>
////
a__"foo"__
.
<p>a__&quot;foo&quot;__</p>
////
foo__bar__
.
<p>foo__bar__</p>
////
5__6__78
.
<p>5__6__78</p>
////
пристаням__стремятся__
.
<p>пристаням__стремятся__</p>
////
__foo, __bar__, baz__
.
<p><strong>foo, <strong>bar</strong>, baz</strong></p>
////
foo-__(bar)__
.
<p>foo-<strong>(bar)</strong></p>
////
**foo bar **
.
<p>**foo bar **</p>
////
**(**foo)
.
<p>**(**foo)</p>
////
*(**foo**)*
.
<p><em>(<strong>foo</strong>)</em></p>
////
**Gomphocarpus (*Gomphocarpus physocarpus*, syn.
*Asclepias physocarpa*)**
.
<p><strong>Gomphocarpus (<em>Gomphocarpus physocarpus</em>, syn.
<em>Asclepias physocarpa</em>)</strong></p>
////
**foo "*bar*" foo**
.
<p><strong>foo &quot;<em>bar</em>&quot; foo</strong></p>
////
**foo**bar
.
<p><strong>foo</strong>bar</p>
////
__foo bar __
.
<p>__foo bar __</p>
////
__(__foo)
.
<p>__(__foo)</p>
////
_(__foo__)_
.
<p><em>(<strong>foo</strong>)</em></p>
////
__foo__bar
.
<p>__foo__bar</p>
////
__пристаням__стремятся
.
<p>__пристаням__стремятся</p>
////
__foo__bar__baz__
.
<p><strong>foo__bar__baz</strong></p>
////
__(bar)__.
.
<p><strong>(bar)</strong>.</p>
////
*foo [bar](/url)*
.
<p><em>foo <a href="/url">bar</a></em></p>
////
*foo
bar*
.
<p><em>foo
bar</em></p>
////
_foo __bar__ baz_
.
<p><em>foo <strong>bar</strong> baz</em></p>
////
_foo _bar_ baz_
.
<p><em>foo <em>bar</em> baz</em></p>
////
__foo_ bar_
.
<p><em><em>foo</em> bar</em></p>
////
*foo *bar**
.
<p><em>foo <em>bar</em></em></p>
////
*foo **bar** baz*
.
<p><em>foo <strong>bar</strong> baz</em></p>
////
*foo**bar**baz*
.
<p><em>foo<strong>bar</strong>baz</em></p>
////
*foo**bar*
.
<p><em>foo**bar</em></p>
////
***foo** bar*
.
<p><em><strong>foo</strong> bar</em></p>
////
*foo **bar***
.
<p><em>foo <strong>bar</strong></em></p>
////
*foo**bar***
.
<p><em>foo<strong>bar</strong></em></p>
////
foo***bar***baz
.
<p>foo<em><strong>bar</strong></em>baz</p>
////
foo******bar*********baz
.
<p>foo<strong><strong><strong>bar</strong></strong></strong>***baz</p>
////
*foo **bar *baz* bim** bop*
.
<p><em>foo <strong>bar <em>baz</em> bim</strong> bop</em></p>
////
*foo [*bar*](/url)*
.
<p><em>foo <a href="/url"><em>bar</em></a></em></p>
////
** is not an empty emphasis
.
<p>** is not an empty emphasis</p>
////
**** is not an empty strong emphasis
.
<p>**** is not an empty strong emphasis</p>
////
**foo [bar](/url)**
.
<p><strong>foo <a href="/url">bar</a></strong></p>
////
**foo
bar**
.
<p><strong>foo
bar</strong></p>
////
__foo _bar_ baz__
.
<p><strong>foo <em>bar</em> baz</strong></p>
////
__foo __bar__ baz__
.
<p><strong>foo <strong>bar</strong> baz</strong></p>
////
____foo__ bar__
.
<p><strong><strong>foo</strong> bar</strong></p>
////
**foo **bar****
.
<p><strong>foo <strong>bar</strong></strong></p>
////
**foo *bar* baz**
.
<p><strong>foo <em>bar</em> baz</strong></p>
////
**foo*bar*baz**
.
<p><strong>foo<em>bar</em>baz</strong></p>
////
***foo* bar**
.
<p><strong><em>foo</em> bar</strong></p>
////
**foo *bar***
.
<p><strong>foo <em>bar</em></strong></p>
////
**foo *bar **baz**
bim* bop**
.
<p><strong>foo <em>bar <strong>baz</strong>
bim</em> bop</strong></p>
////
**foo [*bar*](/url)**
.
<p><strong>foo <a href="/url"><em>bar</em></a></strong></p>
////
__ is not an empty emphasis
.
<p>__ is not an empty emphasis</p>
////
____ is not an empty strong emphasis
.
<p>____ is not an empty strong emphasis</p>
////
foo ***
.
<p>foo ***</p>
////
foo *\**
.
<p>foo <em>*</em></p>
////
foo *_*
.
<p>foo <em>_</em></p>
////
foo *****
.
<p>foo *****</p>
////
foo **\***
.
<p>foo <strong>*</strong></p>
////
foo **_**
.
<p>foo <strong>_</strong></p>
////
**foo*
.
<p>*<em>foo</em></p>
////
*foo**
.
<p><em>foo</em>*</p>
////
***foo**
.
<p>*<strong>foo</strong></p>
////
****foo*
.
<p>***<em>foo</em></p>
////
**foo***
.
<p><strong>foo</strong>*</p>
////
*foo****
.
<p><em>foo</em>***</p>
////
foo ___
.
<p>foo ___</p>
////
foo _\__
.
<p>foo <em>_</em></p>
////
foo _*_
.
<p>foo <em>*</em></p>
////
foo _____
.
<p>foo _____</p>
////
foo __\___
.
<p>foo <strong>_</strong></p>
////
foo __*__
.
<p>foo <strong>*</strong></p>
////
__foo_
.
<p>_<em>foo</em></p>
////
_foo__
.
<p><em>foo</em>_</p>
////
___foo__
.
<p>_<strong>foo</strong></p>
////
____foo_
.
<p>___<em>foo</em></p>
////
__foo___
.
<p><strong>foo</strong>_</p>
////
_foo____
.
<p><em>foo</em>___</p>
////
**foo**
.
<p><strong>foo</strong></p>
////
*_foo_*
.
<p><em><em>foo</em></em></p>
////
__foo__
.
<p><strong>foo</strong></p>
////
_*foo*_
.
<p><em><em>foo</em></em></p>
////
****foo****
.
<p><strong><strong>foo</strong></strong></p>
////
____foo____
.
<p><strong><strong>foo</strong></strong></p>
////
******foo******
.
<p><strong><strong><strong>foo</strong></strong></strong></p>
////
***foo***
.
<p><em><strong>foo</strong></em></p>
////
_____foo_____
.
<p><em><strong><strong>foo</strong></strong></em></p>
////
*foo _bar* baz_
.
<p><em>foo _bar</em> baz_</p>
////
*foo __bar *baz bim__ bam*
.
<p><em>foo <strong>bar *baz bim</strong> bam</em></p>
////
**foo **bar baz**
.
<p>**foo <strong>bar baz</strong></p>
////
*foo *bar baz*
.
<p>*foo <em>bar baz</em></p>
////
*[bar*](/url)
.
<p>*<a href="/url">bar*</a></p>
////
_foo [bar_](/url)
.
<p>_foo <a href="/url">bar_</a></p>
////
*<img src="foo" title="*"/>
.
<p>*<img src="foo" title="*"/></p>
////
**<a href="**">
.
<p>**<a href="**"></p>
////
__<a href="__">
.
<p>__<a href="__"></p>
////
*a `*`*
.
<p><em>a <code>*</code></em></p>
////
_a `_`_
.
<p><em>a <code>_</code></em></p>
////
**a<https://foo.bar/?q=**>
.
<p>**a<a href="https://foo.bar/?q=**">https://foo.bar/?q=**</a></p>
////
__a<https://foo.bar/?q=__>
.
<p>__a<a href="https://foo.bar/?q=__">https://foo.bar/?q=__</a></p>
////
[link](/uri "title")
.
<p><a href="/uri" title="title">link</a></p>
////
[link](/uri)
.
<p><a href="/uri">link</a></p>
////
[](./target.md)
.
<p><a href="./target.md"></a></p>
////
[link]()
.
<p><a href="">link</a></p>
////
[link](<>)
.
<p><a href="">link</a></p>
////
[]()
.
<p><a href=""></a></p>
////
[link](/my uri)
.
<p>[link](/my uri)</p>
////
[link](</my uri>)
.
<p><a href="/my%20uri">link</a></p>
////
[link](foo
bar)
.
<p>[link](foo
bar)</p>
////
[link](<foo
bar>)
.
<p>[link](<foo
bar>)</p>
////
[a](<b)c>)
.
<p><a href="b)c">a</a></p>
////
[link](<foo\>)
.
<p>[link](&lt;foo&gt;)</p>
////
[a](<b)c
[a](<b)c>
[a](<b>c)
.
<p>[a](&lt;b)c
[a](&lt;b)c&gt;
[a](<b>c)</p>
////
[link](\(foo\))
.
<p><a href="(foo)">link</a></p>
////
[link](foo(and(bar)))
.
<p><a href="foo(and(bar))">link</a></p>
////
[link](foo(and(bar))
.
<p>[link](foo(and(bar))</p>
////
[link](foo\(and\(bar\))
.
<p><a href="foo(and(bar)">link</a></p>
////
[link](<foo(and(bar)>)
.
<p><a href="foo(and(bar)">link</a></p>
////
[link](foo\)\:)
.
<p><a href="foo):">link</a></p>
////
[link](#fragment)

[link](https://example.com#fragment)

[link](https://example.com?foo=3#frag)
.
<p><a href="#fragment">link</a></p>
<p><a href="https://example.com#fragment">link</a></p>
<p><a href="https://example.com?foo=3#frag">link</a></p>
////
[link](foo\bar)
.
<p><a href="foo%5Cbar">link</a></p>
////
[link](foo%20b&auml;)
.
<p><a href="foo%20b%C3%A4">link</a></p>
////
[link]("title")
.
<p><a href="%22title%22">link</a></p>
////
[link](/url "title")
[link](/url 'title')
[link](/url (title))
.
<p><a href="/url" title="title">link</a>
<a href="/url" title="title">link</a>
<a href="/url" title="title">link</a></p>
////
[link](/url "title \"&quot;")
.
<p><a href="/url" title="title &quot;&quot;">link</a></p>
////
[link](/url "title "and" title")
.
<p>[link](/url &quot;title &quot;and&quot; title&quot;)</p>
////
[link](/url 'title "and" title')
.
<p><a href="/url" title="title &quot;and&quot; title">link</a></p>
////
[link](   /uri
  "title"  )
.
<p><a href="/uri" title="title">link</a></p>
////
[link] (/uri)
.
<p>[link] (/uri)</p>
////
[link [foo [bar]]](/uri)
.
<p><a href="/uri">link [foo [bar]]</a></p>
////
[link] bar](/uri)
.
<p>[link] bar](/uri)</p>
////
[link [bar](/uri)
.
<p>[link <a href="/uri">bar</a></p>
////
[link \[bar](/uri)
.
<p><a href="/uri">link [bar</a></p>
////
[link *foo **bar** `#`*](/uri)
.
<p><a href="/uri">link <em>foo <strong>bar</strong> <code>#</code></em></a></p>
////
[![moon](moon.jpg)](/uri)
.
<p><a href="/uri"><img src="moon.jpg" alt="moon" /></a></p>
////
[foo [bar](/uri)](/uri)
.
<p>[foo <a href="/uri">bar</a>](/uri)</p>
////
[foo *[bar [baz](/uri)](/uri)*](/uri)
.
<p>[foo <em>[bar <a href="/uri">baz</a>](/uri)</em>](/uri)</p>
////
![[[foo](uri1)](uri2)](uri3)
.
<p><img src="uri3" alt="[foo](uri2)" /></p>
////
*[foo*](/uri)
.
<p>*<a href="/uri">foo*</a></p>
////
[foo *bar](baz*)
.
<p><a href="baz*">foo *bar</a></p>
////
*foo [bar* baz]
.
<p><em>foo [bar</em> baz]</p>
////
[foo <bar attr="](baz)">
.
<p>[foo <bar attr="](baz)"></p>
////
[foo`](/uri)`
.
<p>[foo<code>](/uri)</code></p>
////
[foo<https://example.com/?search=](uri)>
.
<p>[foo<a href="https://example.com/?search=%5D(uri)">https://example.com/?search=](uri)</a></p>
////
[foo][bar]

[bar]: /url "title"
.
<p><a href="/url" title="title">foo</a></p>
////
[link [foo [bar]]][ref]

[ref]: /uri
.
<p><a href="/uri">link [foo [bar]]</a></p>
////
[link \[bar][ref]

[ref]: /uri
.
<p><a href="/uri">link [bar</a></p>
////
[link *foo **bar** `#`*][ref]

[ref]: /uri
.
<p><a href="/uri">link <em>foo <strong>bar</strong> <code>#</code></em></a></p>
////
[![moon](moon.jpg)][ref]

[ref]: /uri
.
<p><a href="/uri"><img src="moon.jpg" alt="moon" /></a></p>
////
[foo [bar](/uri)][ref]

[ref]: /uri
.
<p>[foo <a href="/uri">bar</a>]<a href="/uri">ref</a></p>
////
[foo *bar [baz][ref]*][ref]

[ref]: /uri
.
<p>[foo <em>bar <a href="/uri">baz</a></em>]<a href="/uri">ref</a></p>
////
*[foo*][ref]

[ref]: /uri
.
<p>*<a href="/uri">foo*</a></p>
////
[foo *bar][ref]*

[ref]: /uri
.
<p><a href="/uri">foo *bar</a>*</p>
////
[foo <bar attr="][ref]">

[ref]: /uri
.
<p>[foo <bar attr="][ref]"></p>
////
[foo`][ref]`

[ref]: /uri
.
<p>[foo<code>][ref]</code></p>
////
[foo<https://example.com/?search=][ref]>

[ref]: /uri
.
<p>[foo<a href="https://example.com/?search=%5D%5Bref%5D">https://example.com/?search=][ref]</a></p>
////
[foo][BaR]

[bar]: /url "title"
.
<p><a href="/url" title="title">foo</a></p>
////
[ẞ]

[SS]: /url
.
<p><a href="/url">ẞ</a></p>
////
[Foo
  bar]: /url

[Baz][Foo bar]
.
<p><a href="/url">Baz</a></p>
////
[foo] [bar]

[bar]: /url "title"
.
<p>[foo] <a href="/url" title="title">bar</a></p>
////
[foo]
[bar]

[bar]: /url "title"
.
<p>[foo]
<a href="/url" title="title">bar</a></p>
////
[foo]: /url1

[foo]: /url2

[bar][foo]
.
<p><a href="/url1">bar</a></p>
////
[bar][foo\!]

[foo!]: /url
.
<p>[bar][foo!]</p>
////
[foo][ref[]

[ref[]: /uri
.
<p>[foo][ref[]</p>
<p>[ref[]: /uri</p>
////
[foo][ref[bar]]

[ref[bar]]: /uri
.
<p>[foo][ref[bar]]</p>
<p>[ref[bar]]: /uri</p>
////
[[[foo]]]

[[[foo]]]: /url
.
<p>[[[foo]]]</p>
<p>[[[foo]]]: /url</p>
////
[foo][ref\[]

[ref\[]: /uri
.
<p><a href="/uri">foo</a></p>
////
[bar\\]: /uri

[bar\\]
.
<p><a href="/uri">bar\</a></p>
////
[]

[]: /uri
.
<p>[]</p>
<p>[]: /uri</p>
////
[
 ]

[
 ]: /uri
.
<p>[
]</p>
<p>[
]: /uri</p>
////
[foo][]

[foo]: /url "title"
.
<p><a href="/url" title="title">foo</a></p>
////
[*foo* bar][]

[*foo* bar]: /url "title"
.
<p><a href="/url" title="title"><em>foo</em> bar</a></p>
////
[Foo][]

[foo]: /url "title"
.
<p><a href="/url" title="title">Foo</a></p>
////
[foo]␣
[]

[foo]: /url "title"
.
<p><a href="/url" title="title">foo</a>
[]</p>
////
[foo]

[foo]: /url "title"
.
<p><a href="/url" title="title">foo</a></p>
////
[*foo* bar]

[*foo* bar]: /url "title"
.
<p><a href="/url" title="title"><em>foo</em> bar</a></p>
////
[[*foo* bar]]

[*foo* bar]: /url "title"
.
<p>[<a href="/url" title="title"><em>foo</em> bar</a>]</p>
////
[[bar [foo]

[foo]: /url
.
<p>[[bar <a href="/url">foo</a></p>
////
[Foo]

[foo]: /url "title"
.
<p><a href="/url" title="title">Foo</a></p>
////
[foo] bar

[foo]: /url
.
<p><a href="/url">foo</a> bar</p>
////
\[foo]

[foo]: /url "title"
.
<p>[foo]</p>
////
[foo*]: /url

*[foo*]
.
<p>*<a href="/url">foo*</a></p>
////
[foo][bar]

[foo]: /url1
[bar]: /url2
.
<p><a href="/url2">foo</a></p>
////
[foo][]

[foo]: /url1
.
<p><a href="/url1">foo</a></p>
////
[foo]()

[foo]: /url1
.
<p><a href="">foo</a></p>
////
[foo](not a link)

[foo]: /url1
.
<p><a href="/url1">foo</a>(not a link)</p>
////
[foo][bar][baz]

[baz]: /url
.
<p>[foo]<a href="/url">bar</a></p>
////
[foo][bar][baz]

[baz]: /url1
[bar]: /url2
.
<p><a href="/url2">foo</a><a href="/url1">baz</a></p>
////
[foo][bar][baz]

[baz]: /url1
[foo]: /url2
.
<p>[foo]<a href="/url1">bar</a></p>
////
![foo](/url "title")
.
<p><img src="/url" alt="foo" title="title" /></p>
////
![foo *bar*]

[foo *bar*]: train.jpg "train & tracks"
.
<p><img src="train.jpg" alt="foo bar" title="train &amp; tracks" /></p>
////
![foo ![bar](/url)](/url2)
.
<p><img src="/url2" alt="foo bar" /></p>
////
![foo [bar](/url)](/url2)
.
<p><img src="/url2" alt="foo bar" /></p>
////
![foo *bar*][]

[foo *bar*]: train.jpg "train & tracks"
.
<p><img src="train.jpg" alt="foo bar" title="train &amp; tracks" /></p>
////
![foo *bar*][foobar]

[FOOBAR]: train.jpg "train & tracks"
.
<p><img src="train.jpg" alt="foo bar" title="train &amp; tracks" /></p>
////
![foo](train.jpg)
.
<p><img src="train.jpg" alt="foo" /></p>
////
My ![foo bar](/path/to/train.jpg  "title"   )
.
<p>My <img src="/path/to/train.jpg" alt="foo bar" title="title" /></p>
////
![foo](<url>)
.
<p><img src="url" alt="foo" /></p>
////
![](/url)
.
<p><img src="/url" alt="" /></p>
////
![foo][bar]

[bar]: /url
.
<p><img src="/url" alt="foo" /></p>
////
![foo][bar]

[BAR]: /url
.
<p><img src="/url" alt="foo" /></p>
////
![foo][]

[foo]: /url "title"
.
<p><img src="/url" alt="foo" title="title" /></p>
////
![*foo* bar][]

[*foo* bar]: /url "title"
.
<p><img src="/url" alt="foo bar" title="title" /></p>
////
![Foo][]

[foo]: /url "title"
.
<p><img src="/url" alt="Foo" title="title" /></p>
////
![foo]␣
[]

[foo]: /url "title"
.
<p><img src="/url" alt="foo" title="title" />
[]</p>
////
![foo]

[foo]: /url "title"
.
<p><img src="/url" alt="foo" title="title" /></p>
////
![*foo* bar]

[*foo* bar]: /url "title"
.
<p><img src="/url" alt="foo bar" title="title" /></p>
////
![[foo]]

[[foo]]: /url "title"
.
<p>![[foo]]</p>
<p>[[foo]]: /url &quot;title&quot;</p>
////
![Foo]

[foo]: /url "title"
.
<p><img src="/url" alt="Foo" title="title" /></p>
////
!\[foo]

[foo]: /url "title"
.
<p>![foo]</p>
////
\![foo]

[foo]: /url "title"
.
<p>!<a href="/url" title="title">foo</a></p>
////
<http://foo.bar.baz>
.
<p><a href="http://foo.bar.baz">http://foo.bar.baz</a></p>
////
<https://foo.bar.baz/test?q=hello&id=22&boolean>
.
<p><a href="https://foo.bar.baz/test?q=hello&amp;id=22&amp;boolean">https://foo.bar.baz/test?q=hello&amp;id=22&amp;boolean</a></p>
////
<irc://foo.bar:2233/baz>
.
<p><a href="irc://foo.bar:2233/baz">irc://foo.bar:2233/baz</a></p>
////
<MAILTO:FOO@BAR.BAZ>
.
<p><a href="MAILTO:FOO@BAR.BAZ">MAILTO:FOO@BAR.BAZ</a></p>
////
<a+b+c:d>
.
<p><a href="a+b+c:d">a+b+c:d</a></p>
////
<made-up-scheme://foo,bar>
.
<p><a href="made-up-scheme://foo,bar">made-up-scheme://foo,bar</a></p>
////
<https://../>
.
<p><a href="https://../">https://../</a></p>
////
<localhost:5001/foo>
.
<p><a href="localhost:5001/foo">localhost:5001/foo</a></p>
////
<https://foo.bar/baz bim>
.
<p>&lt;https://foo.bar/baz bim&gt;</p>
////
<https://example.com/\[\>
.
<p><a href="https://example.com/%5C%5B%5C">https://example.com/\[\</a></p>
////
<foo@bar.example.com>
.
<p><a href="mailto:foo@bar.example.com">foo@bar.example.com</a></p>
////
<foo+special@Bar.baz-bar0.com>
.
<p><a href="mailto:foo+special@Bar.baz-bar0.com">foo+special@Bar.baz-bar0.com</a></p>
////
<foo\+@bar.example.com>
.
<p>&lt;foo+@bar.example.com&gt;</p>
////
<>
.
<p>&lt;&gt;</p>
////
<m:abc>
.
<p>&lt;m:abc&gt;</p>
////
<foo.bar.baz>
.
<p>&lt;foo.bar.baz&gt;</p>
////
foo@bar.example.com
.
<p>foo@bar.example.com</p>
////
<a><bab><c2c>
.
<p><a><bab><c2c></p>
////
<a/><b2/>
.
<p><a/><b2/></p>
////
<a  /><b2
data="foo" >
.
<p><a  /><b2
data="foo" ></p>
////
<a foo="bar" bam = 'baz <em>"</em>'
_boolean zoop:33=zoop:33 />
.
<p><a foo="bar" bam = 'baz <em>"</em>'
_boolean zoop:33=zoop:33 /></p>
////
Foo <responsive-image src="foo.jpg" />
.
<p>Foo <responsive-image src="foo.jpg" /></p>
////
<33> <__>
.
<p>&lt;33&gt; &lt;__&gt;</p>
////
<a h*#ref="hi">
.
<p>&lt;a h*#ref=&quot;hi&quot;&gt;</p>
////
<a href="hi'> <a href=hi'>
.
<p>&lt;a href=&quot;hi'&gt; &lt;a href=hi'&gt;</p>
////
< a><
foo><bar/ >
<foo bar=baz
bim!bop />
.
<p>&lt; a&gt;&lt;
foo&gt;&lt;bar/ &gt;
&lt;foo bar=baz
bim!bop /&gt;</p>
////
<a href='bar'title=title>
.
<p>&lt;a href='bar'title=title&gt;</p>
////
</a></foo >
.
<p></a></foo ></p>
////
</a href="foo">
.
<p>&lt;/a href=&quot;foo&quot;&gt;</p>
////
foo <!-- this is a --
comment - with hyphens -->
.
<p>foo <!-- this is a --
comment - with hyphens --></p>
////
foo <!--> foo -->

foo <!---> foo -->
.
<p>foo <!--> foo --&gt;</p>
<p>foo <!---> foo --&gt;</p>
////
foo <?php echo $a; ?>
.
<p>foo <?php echo $a; ?></p>
////
foo <!ELEMENT br EMPTY>
.
<p>foo <!ELEMENT br EMPTY></p>
////
foo <![CDATA[>&<]]>
.
<p>foo <![CDATA[>&<]]></p>
////
foo <a href="&ouml;">
.
<p>foo <a href="&ouml;"></p>
////
foo <a href="\*">
.
<p>foo <a href="\*"></p>
////
<a href="\"">
.
<p>&lt;a href=&quot;&quot;&quot;&gt;</p>
////
foo␣␣
baz
.
<p>foo<br />
baz</p>
////
foo\
baz
.
<p>foo<br />
baz</p>
////
foo␣␣␣␣␣␣␣
baz
.
<p>foo<br />
baz</p>
////
foo␣␣
     bar
.
<p>foo<br />
bar</p>
////
foo\
     bar
.
<p>foo<br />
bar</p>
////
*foo␣␣
bar*
.
<p><em>foo<br />
bar</em></p>
////
*foo\
bar*
.
<p><em>foo<br />
bar</em></p>
////
`code␣␣
span`
.
<p><code>code   span</code></p>
////
`code\
span`
.
<p><code>code\ span</code></p>
////
<a href="foo␣␣
bar">
.
<p><a href="foo␣␣
bar"></p>
////
<a href="foo\
bar">
.
<p><a href="foo\
bar"></p>
////
foo\
.
<p>foo\</p>
////
foo␣␣
.
<p>foo</p>
////
### foo\
.
<h3>foo\</h3>
////
### foo␣␣
.
<h3>foo</h3>
////
foo
baz
.
<p>foo
baz</p>
////
foo␣
 baz
.
<p>foo
baz</p>
////
hello $.;'there
.
<p>hello $.;'there</p>
////
Foo χρῆν
.
<p>Foo χρῆν</p>
////
Multiple     spaces
.
<p>Multiple     spaces</p>
////
*⍽a⍽*
.
<p>*⍽a⍽*</p>
////
`⍽b⍽`
.
<p><code>⍽b⍽</code></p>
////
[link](/url⍽"title")
.
<p><a href="/url%C2%A0%22title%22">link</a></p>
////
  1.  A paragraph
      with two lines.

          indented code

      > A block quote.
.
<ol>
<li>
<p>A paragraph
with two lines.</p>
<pre><code>indented code
</code></pre>
<blockquote>
<p>A block quote.</p>
</blockquote>
</li>
</ol>
"""####

/// Examples of what GitHub adds to CommonMark, most of them from its own specification.
private let gitHubExamples = ####"""
| foo | bar |
| --- | --- |
| baz | bim |
.
<table>
<thead>
<tr>
<th>foo</th>
<th>bar</th>
</tr>
</thead>
<tbody>
<tr>
<td>baz</td>
<td>bim</td>
</tr>
</tbody>
</table>
////
| abc | defghi |
:-: | -----------:
bar | baz
.
<table>
<thead>
<tr>
<th align="center">abc</th>
<th align="right">defghi</th>
</tr>
</thead>
<tbody>
<tr>
<td align="center">bar</td>
<td align="right">baz</td>
</tr>
</tbody>
</table>
////
| f\|oo  |
| ------ |
| b `\|` az |
| b **\|** im |
.
<table>
<thead>
<tr>
<th>f|oo</th>
</tr>
</thead>
<tbody>
<tr>
<td>b <code>|</code> az</td>
</tr>
<tr>
<td>b <strong>|</strong> im</td>
</tr>
</tbody>
</table>
////
| abc | def |
| --- | --- |
| bar | baz |
> bar
.
<table>
<thead>
<tr>
<th>abc</th>
<th>def</th>
</tr>
</thead>
<tbody>
<tr>
<td>bar</td>
<td>baz</td>
</tr>
</tbody>
</table>
<blockquote>
<p>bar</p>
</blockquote>
////
| abc | def |
| --- | --- |
| bar | baz |
bar

bar
.
<table>
<thead>
<tr>
<th>abc</th>
<th>def</th>
</tr>
</thead>
<tbody>
<tr>
<td>bar</td>
<td>baz</td>
</tr>
<tr>
<td>bar</td>
<td></td>
</tr>
</tbody>
</table>
<p>bar</p>
////
| abc | def |
| --- |
| bar |
.
<p>| abc | def |
| --- |
| bar |</p>
////
| abc | def |
| --- | --- |
| bar |
| bar | baz | boo |
.
<table>
<thead>
<tr>
<th>abc</th>
<th>def</th>
</tr>
</thead>
<tbody>
<tr>
<td>bar</td>
<td></td>
</tr>
<tr>
<td>bar</td>
<td>baz</td>
</tr>
</tbody>
</table>
////
| abc | def |
| --- | --- |
.
<table>
<thead>
<tr>
<th>abc</th>
<th>def</th>
</tr>
</thead>
</table>
////
- [ ] foo
- [x] bar
.
<ul>
<li><input disabled="" type="checkbox"> foo</li>
<li><input checked="" disabled="" type="checkbox"> bar</li>
</ul>
////
- [x] foo
  - [ ] bar
  - [x] baz
- [ ] bim
.
<ul>
<li><input checked="" disabled="" type="checkbox"> foo
<ul>
<li><input disabled="" type="checkbox"> bar</li>
<li><input checked="" disabled="" type="checkbox"> baz</li>
</ul>
</li>
<li><input disabled="" type="checkbox"> bim</li>
</ul>
////
~~Hi~~ Hello, ~there~ world!
.
<p><del>Hi</del> Hello, <del>there</del> world!</p>
////
This ~~has a

new paragraph~~.
.
<p>This ~~has a</p>
<p>new paragraph~~.</p>
////
This will ~~~not~~~ strike.
.
<p>This will ~~~not~~~ strike.</p>
////
www.commonmark.org
.
<p><a href="http://www.commonmark.org">www.commonmark.org</a></p>
////
Visit www.commonmark.org/help for more information.
.
<p>Visit <a href="http://www.commonmark.org/help">www.commonmark.org/help</a> for more information.</p>
////
Visit www.commonmark.org.

Visit www.commonmark.org/a.b.
.
<p>Visit <a href="http://www.commonmark.org">www.commonmark.org</a>.</p>
<p>Visit <a href="http://www.commonmark.org/a.b">www.commonmark.org/a.b</a>.</p>
////
www.google.com/search?q=Markup+(business)

www.google.com/search?q=Markup+(business)))

(www.google.com/search?q=Markup+(business))

(www.google.com/search?q=Markup+(business)
.
<p><a href="http://www.google.com/search?q=Markup+(business)">www.google.com/search?q=Markup+(business)</a></p>
<p><a href="http://www.google.com/search?q=Markup+(business)">www.google.com/search?q=Markup+(business)</a>))</p>
<p>(<a href="http://www.google.com/search?q=Markup+(business)">www.google.com/search?q=Markup+(business)</a>)</p>
<p>(<a href="http://www.google.com/search?q=Markup+(business)">www.google.com/search?q=Markup+(business)</a></p>
////
www.google.com/search?q=(business))+ok
.
<p><a href="http://www.google.com/search?q=(business))+ok">www.google.com/search?q=(business))+ok</a></p>
////
www.google.com/search?q=commonmark&hl=en

www.google.com/search?q=commonmark&hl;
.
<p><a href="http://www.google.com/search?q=commonmark&amp;hl=en">www.google.com/search?q=commonmark&amp;hl=en</a></p>
<p><a href="http://www.google.com/search?q=commonmark">www.google.com/search?q=commonmark</a>&amp;hl;</p>
////
www.commonmark.org/he<lp
.
<p><a href="http://www.commonmark.org/he">www.commonmark.org/he</a>&lt;lp</p>
////
http://commonmark.org

(Visit https://encrypted.google.com/search?q=Markup+(business))
.
<p><a href="http://commonmark.org">http://commonmark.org</a></p>
<p>(Visit <a href="https://encrypted.google.com/search?q=Markup+(business)">https://encrypted.google.com/search?q=Markup+(business)</a>)</p>
////
https://example.com
.
<p><a href="https://example.com">https://example.com</a></p>
////
< https://foo.bar >
.
<p>&lt; <a href="https://foo.bar">https://foo.bar</a> &gt;</p>
////
[a link](https://example.com) and **https://example.org/a_b_c**, not_www.example.com or www.
.
<p><a href="https://example.com">a link</a> and <strong><a href="https://example.org/a_b_c">https://example.org/a_b_c</a></strong>, not_<a href="http://www.example.com">www.example.com</a> or www.</p>
////
[see https://example.com here](/there)
.
<p><a href="/there">see https://example.com here</a></p>
////
Text before
| a | b |
|---|:--|
| 1 | 2 |

After
.
<p>Text before</p>
<table>
<thead>
<tr>
<th>a</th>
<th align="left">b</th>
</tr>
</thead>
<tbody>
<tr>
<td>1</td>
<td align="left">2</td>
</tr>
</tbody>
</table>
<p>After</p>
////
1. [ ] one

2. [X] two
3. [y] three
4. [ ]
.
<ol>
<li>
<p><input disabled="" type="checkbox"> one</p>
</li>
<li>
<p><input checked="" disabled="" type="checkbox"> two</p>
</li>
<li>
<p>[y] three</p>
</li>
<li>
<p>[ ]</p>
</li>
</ol>
////
&copy; &eacute; &Omega; &larr; &hellip; &vert; &Dcaron; &check; &lowbar;
.
<p>© é Ω ← … | Ď ✓ _</p>
////
&HilbertSpace; stays as typed
.
<p>&amp;HilbertSpace; stays as typed</p>
"""####

/// Markdown put together by chance from the signs that mean something in it. It must never crash the
/// reader or keep it long, and must behave the same on a thread with a small stack, as the app's are.
private func checkMarkdownByChance() {
    let tool = Markdown()
    let bits = [
        "*", "*", "_", "**", "__", "***", "`", "``", "```", "~", "~~", "~~~", "[", "[", "]", "]", "(", ")", "<", ">", "!", "![", "#", "## ", "- ", "+ ", "* ",
        "1. ", "2) ", "> ", ">", "|", " | ", "---", "===", "***\n", "\n", "\n", "\n\n", "    ", "  ", " ", " ", "\t", "\\", "\\\n", "&amp;", "&#", "&#x41;",
        "&nope;", "http://a.b/c", "https://x.y?q=1&r=2", "www.x.y", "<a ", "<a href=\"x\">", "</a>", "<div>", "<!--", "-->", "<![CDATA[", "]]>", "<?", "?>",
        "<x@y.z>", "<http://u.v>", "[x]: /u \"t\"", "[x]", "[x][]", "](", "](/u)", "](<u> 't')", ":-", ":-:", "-:", "[ ] ", "[x] ", "a", "b", "word", "é",
        "\u{1F600}", "\u{0}", "\r\n", "0", "9", ".", ":", "\"", "'",
    ]
    var seed: UInt64 = 4242
    func pick(_ below: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int(seed >> 33) % below
    }
    var texts: [String] = []
    for _ in 0..<6000 { texts.append((0..<pick(60)).map { _ in bits[pick(bits.count)] }.joined()) }
    for bit in bits where !bit.isEmpty { texts.append(String(repeating: bit, count: 3000)) }
    var made: [String] = []
    let took = seconds { made = texts.map { run(tool, ["text": $0]).text } }
    print("     \(texts.count) texts of chance Markdown turned into HTML in \(String(format: "%.2f", took)) s")
    check(made.count == texts.count && took < 20, "\(texts.count) texts put together by chance from Markdown's own signs all come out, none of them slowly")
    // Whatever goes in, text that is not HTML written by the person comes out escaped: a text with no < in it gives no tag but the reader's own.
    let known = Set(["p", "em", "strong", "del", "code", "pre", "a", "img", "br", "hr", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "blockquote", "table", "thead", "tbody", "tr", "th", "td", "input"])
    var strange: [String] = []
    for (text, html) in zip(texts, made) where !text.contains("<") {
        var rest = html[...]
        while let open = rest.firstIndex(of: "<") {
            let name = rest[rest.index(after: open)...].drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }
            if !known.contains(String(name)) { strange.append(text) }
            rest = rest[rest.index(after: open)...]
        }
    }
    if !strange.isEmpty { print("     " + strange.prefix(3).map(\.debugDescription).joined(separator: "\n     ")) }
    check(strange.isEmpty, "where no HTML was written in, none comes out but the reader's own tags")

    var small: [String] = []
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        let deep = [String(repeating: "> ", count: 5000) + "deep", String(repeating: "- ", count: 5000) + "deep", String(repeating: "*a ", count: 10_000) + String(repeating: " a*", count: 10_000), String(repeating: "![", count: 10_000) + "a" + String(repeating: "](b)", count: 10_000), String(repeating: "[", count: 20_000) + "a" + String(repeating: "]", count: 20_000)]
        small = deep.map { tool.run(["text": $0], Settings(for: tool.options)).text }
        done.signal()
    }
    thread.stackSize = 512 * 1024
    thread.start()
    done.wait()
    check(small.count == 5 && small.allSatisfy { !$0.isEmpty } && small[2].components(separatedBy: "<em>").count == 10_001, "quotes, lists, emphasis, pictures and brackets thousands deep are read on a thread with a small stack, as the app's are")
}

// MARK: Translate and Summarize

/// What may be written on the display.
private let displayLetters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,:-+=%/!?'\"()&#_<>×→✓·")

/// Waits for something done on another thread. The main thread's own queue is kept turning
/// meanwhile, as the Mac's translator needs.
private func attend(_ done: DispatchSemaphore) {
    while done.wait(timeout: .now() + .milliseconds(5)) == .timedOut { RunLoop.main.run(mode: .default, before: Date()) }
}

private func checkTranslate() {
    section("Translate")
    let tool = Translate()

    // The languages.
    let french = Translate.languages(mac: Locale(identifier: "fr_FR")), home = Translate.languages(mac: Locale(identifier: "en_US"))
    let far = Translate.languages(mac: Locale(identifier: "cy_GB")), island = Translate.languages(mac: Locale(identifier: "zh_TW"))
    check(french.first?.code == "fr" && french[1].code == "en" && french.count == 26 && Set(french.map(\.code)).count == 26 && Array(home.map(\.code).prefix(4)) == ["en", "es", "fr", "de"]
        && far == Translate.known && island.first?.code == "zh-Hant", "the Mac's own language is offered first, then the most used, none twice")
    check(Translate.language("FR")?.name == "French" && Translate.language("pt-BR")?.code == "pt" && Translate.language("zh_TW")?.code == "zh-Hant" && Translate.language("zh-CN")?.code == "zh-Hans"
        && Translate.language("japanese")?.code == "ja" && Translate.language("Chinese")?.code == "zh-Hans" && Translate.language("no")?.code == "nb" && Translate.language("xx") == nil
        && Translate.language("") == nil, "a language can be given by its code, with or without a country, or by its name")
    if case .pick(let to) = tool.options[0].kind, case .pick(let from) = tool.options[1].kind {
        check(to.count == 26 && to.first?.0 == tool.options[0].start && from.count == 27 && from.first?.0 == "detect" && tool.options[1].start == "detect" && tool.button == "Translate",
              "it starts out translating into the Mac's own language, from whatever language the text is in")
    }
    let pairs = Translate.known.flatMap { from in Translate.known.map { Translate.status(from, $0) } }
    check(pairs.allSatisfy { $0.count <= 32 && $0.allSatisfy(displayLetters.contains) } && Translate.status(Translate.known[0], Translate.known[2]) == "ENGLISH → FRENCH"
        && pairs.contains("TRADITIONAL CHINESE → PORTUGUESE"), "any two languages fit on the display")
    let samples = [
        ("en", "The cat sat on the mat."), ("en", "Open the door"), ("fr", "Le chat est sur le tapis."), ("es", "El gato está en la alfombra."), ("de", "Der Hund schläft im Garten."),
        ("ja", "猫はマットの上に座った。"), ("zh-Hans", "这只猫坐在垫子上。"), ("zh-Hant", "這隻貓坐在墊子上。"), ("ru", "Привет"), ("sv", "Tack så mycket"), ("it", "Grazie mille"), ("hi", "नमस्ते"),
    ]
    let missed = samples.filter { Translate.detect($0.1, mac: ["en-US"])?.code != $0.0 }
    check(missed.isEmpty && Translate.detect("12345 !?", mac: ["en-US"]) == nil, "the language of a text is made out, even of a short one\(missed.isEmpty ? "" : ": not \(missed.map(\.1))")")

    // Taking a text apart and putting it back, with capitals standing in for a translation.
    func redo(_ text: String, _ change: (String) -> String = { $0 }) -> String {
        let plan = TranslatePlan(text)
        return plan.rebuilt(with: plan.units.map { change(plan.words(of: $0)) })
    }
    let letter = "Dear Anna,\r\n\r\n  - Bring the red folder\r\n  - 2 tickets (row 14)\r\n\t* and the keys \r\n\r\n1. First point\r\n2) Second point\r\n> A quoted line\r\n## A heading\r\n[ ] Buy milk\r\n\r\n12:30 – 14:00\r\n---\r\nSee you soon.  "
    let shouted = "DEAR ANNA,\r\n\r\n  - BRING THE RED FOLDER\r\n  - 2 TICKETS (ROW 14)\r\n\t* AND THE KEYS \r\n\r\n1. FIRST POINT\r\n2) SECOND POINT\r\n> A QUOTED LINE\r\n## A HEADING\r\n[ ] BUY MILK\r\n\r\n12:30 – 14:00\r\n---\r\nSEE YOU SOON.  "
    check(redo(letter) == letter && redo(letter) { $0.uppercased() } == shouted && !TranslatePlan(letter).subtitles && TranslatePlan(letter).units.count == 10,
          "line breaks, indents, list marks and lines with no words in them stay exactly where they were")

    let srt = "1\n00:00:01,000 --> 00:00:03,500\nWhere were you last night?\n\n2\n00:00:04,000 --> 00:00:07,250\nBecause somebody broke into the shop\nand took everything from the till.\n\n3\n00:00:08,000 --> 00:00:10,000\n- Who's there?\n- It's only me.\n\n4\n00:00:11,000 --> 00:00:12,000\n<i>The door creaks open.</i>\n\n5\n00:00:13,000 --> 00:00:14,000\n♪ ♪\n"
    let srtShouted = "1\n00:00:01,000 --> 00:00:03,500\nWHERE WERE YOU LAST NIGHT?\n\n2\n00:00:04,000 --> 00:00:07,250\nBECAUSE SOMEBODY BROKE INTO THE SHOP\nAND TOOK EVERYTHING FROM THE TILL.\n\n3\n00:00:08,000 --> 00:00:10,000\n- WHO'S THERE?\n- IT'S ONLY ME.\n\n4\n00:00:11,000 --> 00:00:12,000\n<i>THE DOOR CREAKS OPEN.</i>\n\n5\n00:00:13,000 --> 00:00:14,000\n♪ ♪\n"
    let plan = TranslatePlan(srt)
    check(plan.subtitles && plan.units.count == 5 && plan.words(of: plan.units[1]) == "Because somebody broke into the shop and took everything from the till."
        && plan.words(of: plan.units[4]) == "The door creaks open.", "in subtitles the rows of one line are read as one, a row for each speaker apart, and tags are set aside")
    check(redo(srt) == srt && redo(srt) { $0.uppercased() } == srtShouted, "and only the spoken lines change: the numbers and the times stay exactly as they were")
    let vtt = "WEBVTT - Trailer\n\nNOTE made by hand\nfor the checks\n\nSTYLE\n::cue { color: yellow }\n\nintro\n00:01.000 --> 00:04.000 line:0 position:20%\n<v Anna>Hello there, old friend.\n\n01:02:05.000 --> 01:02:09.000\nIt has been\nfar too long.\n"
    let vttShouted = "WEBVTT - Trailer\n\nNOTE made by hand\nfor the checks\n\nSTYLE\n::cue { color: yellow }\n\nintro\n00:01.000 --> 00:04.000 line:0 position:20%\n<v Anna>HELLO THERE, OLD FRIEND.\n\n01:02:05.000 --> 01:02:09.000\nIT HAS BEEN\nFAR TOO LONG.\n"
    check(TranslatePlan(vtt).subtitles && redo(vtt) == vtt && redo(vtt) { $0.uppercased() } == vttShouted, "the same goes for .vtt subtitles, with their heading, notes, styles, names and places on screen")
    check(TranslatePlan.isTimes("00:00:01,000 --> 00:00:03,500") && TranslatePlan.isTimes("  1:02.5 --> 1:04.25 align:start") && !TranslatePlan.isTimes("the arrow --> points right")
        && !TranslatePlan.isTimes("12:30 – 14:00"), "a line of times is told from a line that only looks like one")

    let folded = "The committee met on Tuesday to discuss the budget for the\ncoming year, and after a long debate it agreed to raise spending\non roads by twelve percent.\n\nMilk\nEggs\nTwo loaves of bread\nThe Old Mill, 4 River Lane, Port Ellery, where the road ends\nAnna Lindqvist\n"
    let unfolded = TranslatePlan(folded)
    check(unfolded.units.map(\.count) == [3, 1, 1, 1, 1, 1] && redo(folded) == folded && unfolded.words(of: unfolded.units[0]).hasSuffix("spending on roads by twelve percent."),
          "a sentence folded over several lines is read as one, and comes back folded the same; short lines and names stay lines of their own")
    let rows = TranslatePlan.rows("un deux trois quatre cinq six sept", like: [TranslatePlan.share("one two three four five"), TranslatePlan.share("six seven")])
    let few = TranslatePlan.rows("Oui", like: [9, 9, 9]), wide = TranslatePlan.rows("誰かが店に侵入したからです、そしてレジからすべてを取り出した。", like: [36, 34])
    check(rows == ["un deux trois quatre cinq", "six sept"] && few.count == 3 && few.joined() == "Oui" && wide.count == 2 && wide.joined() == "誰かが店に侵入したからです、そしてレジからすべてを取り出した。"
        && wide.allSatisfy { !$0.isEmpty && !"、。".contains($0.first!) }, "a translation is folded into as many rows as the lines it came from, between words where there are any")

    // Long text goes in stretches, and nothing falls between them.
    func bare(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    let long = (1...80).map { "Item \($0 + 100) is ready, and the committee agreed on Tuesday to raise spending on roads by twelve percent." }.joined(separator: " ")
    let stretches = TranslatePlan.cut(long, limit: TranslatePlan.most)
    let word = String(repeating: "a", count: 5000), kana = String(repeating: "これは長い文です。", count: 120)
    let chopped = TranslatePlan.cut(word, limit: 600), wideCut = TranslatePlan.cut(kana, limit: 600)
    check(stretches.count > 10 && stretches.allSatisfy { TranslatePlan.weight($0) <= TranslatePlan.most && $0.hasSuffix("percent.") } && bare(stretches.joined(separator: " ")) == long,
          "a long paragraph is handed over in stretches that end where sentences do, and put end to end they are the paragraph again (\(long.count) letters in \(stretches.count))")
    check(chopped.count == 9 && chopped.joined() == word && wideCut.allSatisfy { TranslatePlan.weight($0) <= 600 } && wideCut.joined().filter { !$0.isWhitespace } == kana && TranslatePlan.cut("Short.", limit: 600) == ["Short."],
          "a word with no end to it, and writing with no spaces, are cut to fit too, with nothing lost")

    // What needs no translator.
    let nothing = run(tool, ["text": ""]), blank = run(tool, ["text": " \n\t "])
    check(nothing.text.isEmpty && nothing.status.isEmpty && !nothing.failed && blank.text.isEmpty && blank.status.isEmpty && !blank.failed, "given nothing, it gives nothing back")
    // Real translating, on this Mac.
    let first = run(tool, ["text": "The cat is black.\nThe dog is white."], ["to": "fr"])
    if first.failed, ["NEEDS MACOS 26", "NOT ON THIS MAC"].contains(first.status) {
        print("     NOT CHECKED: nothing can be translated here: \(first.text)")
        return
    }
    print("     into French: \(first.text.debugDescription)")
    let same = run(tool, ["text": "Good morning, how are you today?"], ["to": "en"]), unknown = run(tool, ["text": "Good morning."], ["to": "xx"])
    let digits = run(tool, ["text": "12345\n---\n😀"], ["to": "fr"])
    check(digits.text == "12345\n---\n😀" && digits.status == "NOTHING TO TRANSLATE" && !digits.failed, "with no words to translate it says so, and gives back what it was given")
    check(same.text == "Good morning, how are you today?" && same.status == "ALREADY IN ENGLISH" && !same.failed, "text already in the language asked for is left alone, and that is said")
    check(unknown.failed && unknown.status == "NO SUCH LANGUAGE" && unknown.text.contains("\"xx\" is not a language"), "a language it does not know is refused plainly: \(unknown.text)")
    let lines = first.text.components(separatedBy: "\n").map { $0.lowercased() }
    check(!first.failed && first.status == "ENGLISH → FRENCH" && lines.count == 2 && lines[0].contains("chat") && lines[0].contains("noir") && lines[1].contains("chien") && lines[1].contains("blanc"),
          "English is made out and put into French, line for line, and the display says the two languages")
    let back = run(tool, ["text": "Le chat est noir."], ["to": "en", "from": "fr"]), found = run(tool, ["text": "Le chat est noir."], ["to": "English"])
    check(back.status == "FRENCH → ENGLISH" && back.text.lowercased().contains("cat") && back.text.lowercased().contains("black") && found.text == back.text && found.status == back.status,
          "French comes back into English, whether the language is given or made out: \(back.text)")
    let japanese = run(tool, ["text": "The weather is fine today."], ["to": "ja"])
    check(japanese.status == "ENGLISH → JAPANESE" && japanese.text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) } && !japanese.text.contains("weather"), "and into Japanese: \(japanese.text)")

    // The shape of the text is kept.
    let spanish = run(tool, ["text": letter], ["to": "es"])
    print("     the letter in Spanish: \(spanish.text.debugDescription)")
    let was = Prose.pieces(letter), now = Prose.pieces(spanish.text)
    let leads = ["", "", "  - ", "  - ", "\t* ", "", "1. ", "2) ", "> ", "## ", "[ ] ", "", "12:30 – 14:00", "---", ""]
    check(spanish.status == "ENGLISH → SPANISH" && now.count == was.count && zip(was, now).allSatisfy { $0.ending == $1.ending && $0.line.isEmpty == $1.line.isEmpty }
        && zip(now, leads).allSatisfy { $0.line.hasPrefix($1) } && now[3].line.contains("14") && now[4].line.hasSuffix(" ") && !now[4].line.hasSuffix("  ") && spanish.text.hasSuffix("  ") && !spanish.text.hasSuffix("   ")
        && now[12].line == was[12].line && now[2].line != was[2].line && now[14].line != was[14].line && !spanish.text.contains("Bring"),
          "a letter with a list in it comes back with every line break, indent and mark where it was")

    // Subtitles.
    let german = run(tool, ["text": srt], ["to": "de", "from": "en"])
    print("     the subtitles in German: \(german.text.debugDescription)")
    let old = srt.components(separatedBy: "\n"), new = german.text.components(separatedBy: "\n")
    let spoken: Set<Int> = [2, 6, 7, 11, 12, 16]
    check(german.status == "ENGLISH → GERMAN" && new.count == old.count && old.indices.allSatisfy { spoken.contains($0) ? new[$0] != old[$0] && !new[$0].isEmpty : new[$0] == old[$0] },
          "only the spoken lines of an .srt are translated: its numbers, times and empty lines are the same to the letter")
    check(new.count == old.count && new[11].hasPrefix("- ") && new[12].hasPrefix("- ") && new[16].hasPrefix("<i>") && new[16].hasSuffix("</i>") && new[6].lowercased().contains("weil")
        && !german.text.contains("shop") && !german.text.contains("Where"), "a line of two rows stays two rows, each speaker keeps a row, and the slanting tags stay round the words")
    let frenchTitles = run(tool, ["text": vtt], ["to": "fr"])
    let oldTitles = vtt.components(separatedBy: "\n"), newTitles = frenchTitles.text.components(separatedBy: "\n")
    print("     the .vtt in French: \(newTitles.enumerated().filter { [10, 13, 14].contains($0.offset) }.map(\.element))")
    check(frenchTitles.status == "ENGLISH → FRENCH" && newTitles.count == oldTitles.count && oldTitles.indices.allSatisfy { [10, 13, 14].contains($0) ? newTitles[$0] != oldTitles[$0] : newTitles[$0] == oldTitles[$0] }
        && newTitles[10].hasPrefix("<v Anna>") && !newTitles[13].isEmpty && !newTitles[14].isEmpty, "and of a .vtt: its heading, notes, styles and times are untouched, and the speaker's name tag stays")

    // Long text is not cut off. One paragraph of this length, handed over whole, comes back short.
    var whole = TextResult()
    let took = seconds { whole = run(tool, ["text": long], ["to": "fr", "from": "en"]) }
    let kept = (101...180).filter { whole.text.contains("\($0)") }.count
    print(String(format: "     %d letters of English put into French in %.1f s, %.0f letters a second: %d of 80 numbered sentences came through", long.count, took, Double(long.count) / max(took, 0.01), kept))
    check(kept == 80 && !whole.text.contains("\n") && whole.text.count > long.count * 3 / 4 && whole.text.lowercased().contains("pour cent"), "a long paragraph is translated to its end, with every sentence there")

    // Pairs that cannot be done.
    let chinese = run(tool, ["text": "这只猫坐在垫子上。"], ["to": "zh-Hant"])
    check(chinese.failed && chinese.status == "CANNOT BE TRANSLATED" && chinese.text == "This Mac cannot translate Chinese (Simplified) into Chinese (Traditional).", "two languages the Mac cannot put one into the other are refused plainly: \(chinese.text)")

    // Asked again while still at work: the older run gives up, and only the newer one answers.
    let many = (1...40).map { "Sentence \($0) says that the boats are in the harbour and the weather is fine." }.joined(separator: "\n")
    var older = TextResult(text: "unset"), olderTook = 0.0
    let done = DispatchSemaphore(value: 0), began = Date()
    Thread.detachNewThread {
        older = tool.run(["text": many], Settings(for: tool.options, ["to": "fr", "from": "en"]))
        olderTook = Date().timeIntervalSince(began)
        done.signal()
    }
    let waited = DispatchSemaphore(value: 0)
    DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { waited.signal() }
    attend(waited)
    let newer = run(tool, ["text": "Good night."], ["to": "fr", "from": "en"])
    attend(done)
    print(String(format: "     the older run gave up after %.1f s; the newer one said \"%@\"", olderTook, newer.text))
    check(older.text.isEmpty && older.status.isEmpty && !older.failed && olderTook < 8 && newer.text.lowercased().contains("nuit") && newer.status == "ENGLISH → FRENCH",
          "asked again before it has answered, the older run gives up and only the newer one answers")
}

/// A made-up annual report with definite names and numbers in it, for seeing what a summary keeps
/// and whether it makes anything up.
private let bakeryReport = """
Harbour Lane Bakery: Annual Report for 2031

The new shop

Harbour Lane Bakery opened its third shop on 3 March 2031, on Quay Street in Port Ellery. Fitting it out cost 184,000 pounds, which was 9,000 pounds under the budget the owners had agreed. Marta Okonjo is the manager of the Quay Street shop. She had managed the Market Square shop since 2024, and Tomas Reyes was promoted to manage Market Square in her place. In its first ten months the Quay Street shop served about 310 customers a day, a little more than had been hoped for.

Sales

Sales for the year came to 1,420,000 pounds, up 18 percent on 2030. Bread made up 46 percent of sales, cakes 31 percent and coffee the remaining 23 percent. The best single day was 21 December, when the three shops together took 14,300 pounds. The quietest week was the second week of February, when snow closed the Hill Road shop for two days. Sourdough loaves were again the best seller, at about 2,900 loaves a week across the three shops.

People

The bakery now employs 37 people, of whom 12 are bakers. Staff turnover fell from 22 percent to 15 percent over the year. In April the owners raised the starting wage to 13.50 pounds an hour. Two apprentices, trained together with Port Ellery College, finished their first year and both have been offered permanent jobs. Rosa Lindqvist, the head baker, completed twenty years with the bakery in August.

Costs

Flour prices rose by 11 percent over the year. In September the bakery switched its main flour supplier from Northgate Mills to Calder and Sons, which saves about 6,500 pounds a year. Electricity cost 58,000 pounds, a rise of 4,000 pounds, mostly because of the new ovens on Quay Street. Rent for the three shops together was 96,000 pounds, the same as the year before.

Equipment

Two deck ovens were bought from Hallam Engineering for 42,000 pounds and installed at Quay Street before it opened. In June the old delivery van was replaced with an electric one. The old van was sold for 3,800 pounds. The electric van covers about 70 miles a day and is charged overnight at the Hill Road shop.

Customers

The loyalty card, introduced in 2029, now has 6,200 members. In October the bakery asked 480 customers what they thought of it, and 91 percent said they would recommend it to a friend. The most common complaint was the lunchtime queue at the Market Square shop. A second till will be added there in the spring.

Food safety and waste

All three shops were inspected by the council in May and again in October, and each kept the top hygiene rating of 5. Unsold bread is given to the Ellery Food Bank at the end of each day. In 2031 that came to 4.1 tonnes. Waste sent to landfill fell by 12 percent.

Looking ahead

The owners, Priya Nair and Daniel Whitcombe, plan to open a fourth shop in 2033, but only if the Quay Street shop makes a profit in its second year. They have set aside 60,000 pounds towards it. No dividend was paid in 2031. The owners chose to keep the money in the business.
"""

/// A made-up history of the same bakery, a paragraph for each year from `first` to 2031. Most years
/// hold small things. Five hold what matters: the founding, the fire, the sale, and the second and
/// third shops.
private func bakeryHistory(from first: Int) -> String {
    let names = ["Agnes Thorne", "Bill Castellan", "Dora Finch", "Emil Novak", "Greta Hale", "Hugh Penrose", "Ines Calder", "Jack Morrow", "Lena Whit", "Milo Draper", "Nora Sedge", "Owen Tarrant"]
    let small: [(Int, String) -> String] = [
        { n, who in "\(who) joined as an apprentice at the age of \(15 + n % 4) and proved quick with the ovens." },
        { n, _ in "A hard winter closed the coast road for \(4 + n % 9) days, and bread was carried to the villages by sledge." },
        { n, _ in "The price of a large loaf rose by \(1 + n % 3) pence, and there were grumbles at the counter for a week." },
        { _, who in "The shop front was repainted in green and gold by \(who), who would take no payment but bread." },
        { n, _ in "Water got into the cellar in the autumn rains and spoiled \(6 + n % 11) sacks of flour." },
        { n, _ in "The rye loaf took the county prize at the summer show, for the \(n % 2 == 0 ? "second" : "first") time." },
        { n, _ in "A strike at Northgate Mills left the bakery short of flour for \(3 + n % 6) days." },
        { n, who in "\(who) drove the delivery round every morning that year, \(20 + n % 15) miles before breakfast." },
        { n, _ in "The town council asked for \(200 + n * 10 % 300) rolls a day for the school, and the order has been kept ever since." },
        { _, _ in "A new mixer was put in, which did in ten minutes what had taken two bakers half an hour." },
        { n, who in "\(who) married in the spring, and the wedding cake stood \(3 + n % 3) tiers high in the window for a week." },
        { n, _ in "The harbour festival brought more visitors than ever, and the bakery sold \(900 + n * 37 % 800) pasties in three days." },
        { _, _ in "The old coal store was cleared out and made into a room where the bakers could sit and eat." },
        { n, who in "\(who) kept the accounts that year, and found the bakery had made a profit of \(2 + n % 7),\(100 + n * 53 % 900) pounds." },
        { n, _ in "The cat that had kept the mice down for \(9 + n % 6) years died, and a tabby kitten was found to take its place." },
        { _, _ in "A second till was put in at the counter, and the queue on Saturday mornings no longer reached the street." },
    ]
    let great = [
        first: "Harbour Lane Bakery was founded in \(first) by Edith Marlow, who baked her first loaves in a rented cellar on Harbour Lane in Port Ellery, with one coal oven and a handcart to sell them from. She was twenty-three, and had borrowed forty pounds from an aunt to buy the oven. Within the year she was selling two hundred loaves a day, and the cellar had a queue up its steps before dawn. Everything the bakery later became began in that cellar.",
        1978: "In March 1978 a fire that began in the flour store burned the bakery to the ground. Nobody was hurt, but the ovens, the shop and ninety years of recipe books were lost in a single night. For a time it was thought the bakery would never open again. The town raised 11,000 pounds, the bakers worked for months without wages from a borrowed kitchen, and the bakery was rebuilt on the same spot and open again within a year. It was the worst year in its history, and the one the town remembers best.",
        1995: "In 1995 the Marlow family, who had owned the bakery since its founding, sold it to its head baker, Samuel Okonjo, for a price that neither side ever told. He had started there as an apprentice at sixteen. The sale ended more than a century of one family's ownership, and many feared the bakery would change. It did not: Samuel Okonjo kept every recipe and every member of staff.",
        2012: "In 2012 the bakery opened a second shop, on Hill Road, and took on nine more people to run it. It was the first time in its history that the bakery had sold bread anywhere but Harbour Lane, and the decision was argued over for two years before it was taken. The Hill Road shop paid for itself in eighteen months.",
        2031: "In 2031 the bakery opened its third shop, on Quay Street, and its sales for the year passed 1,420,000 pounds for the first time. It now employs 37 people, in three shops, and bakes more bread in a morning than Edith Marlow's cellar did in a month. The owners plan a fourth shop in 2033.",
    ]
    let years = (first...2031).map { year -> String in
        let n = year - first
        return "\(year). " + (great[year] ?? small[(n * 7) % small.count](n, names[(n * 5) % names.count]) + " " + small[(n * 11 + 3) % small.count](n + 1, names[(n * 3 + 1) % names.count]))
    }
    return "The Story of Harbour Lane Bakery\n\n" + years.joined(separator: "\n\n")
}

/// The numbers written in a text, such as "1,420,000", "13.50" and "2031".
private func numbers(in text: String) -> [String] {
    var found: [String] = [], current = ""
    for letter in text + " " {
        if letter.isNumber || (",.".contains(letter) && !current.isEmpty) {
            current.append(letter)
        } else if !current.isEmpty {
            found.append(current.trimmingCharacters(in: CharacterSet(charactersIn: ",.")))
            current = ""
        }
    }
    return found
}

/// What a summary says that its text did not: numbers that are nowhere in the text, and words with a
/// capital letter in the middle of a sentence, as names have, that are nowhere in it either. Headings
/// are the summary's own words, and only their numbers are looked at.
private func invented(in summary: String, of text: String) -> [String] {
    let known = Set(numbers(in: text)), plain = text.lowercased()
    var strange = numbers(in: summary).filter { !known.contains($0) }
    for line in summary.split(whereSeparator: \.isNewline) where ".!?".contains(line.last ?? " ") {
        var opening = true, word = ""
        for letter in line + " " {
            if letter.isLetter || letter == "'" || letter == "’" {
                word.append(letter)
                continue
            }
            if !opening, word.count > 2, word.first?.isUppercase == true, !plain.contains(word.lowercased()) { strange.append(word) }
            if !word.isEmpty { opening = false }
            if ".!?:".contains(letter) { opening = true }
            word = ""
        }
    }
    return strange
}

private func checkSummarize() {
    section("Summarize")
    let tool = Summarize()

    // What needs no model.
    check(Summarize.words(in: "one two  three\nfour") == 4 && Summarize.words(in: "これは長い文です。") == 4 && Summarize.words(in: bakeryReport) > 500, "words are counted, two characters to a word where there are no spaces")
    let statuses = [Summarize.status(parts: 1, from: 1305, to: 62), Summarize.status(parts: 5, from: 12400, to: 180), Summarize.status(parts: 12, from: 123_456, to: 1234), Summarize.status(parts: 240, from: 1_234_567, to: 12_345)]
    check(statuses == ["1,305 → 62 WORDS", "IN 5 PARTS · 12,400 → 180 WORDS", "12 PARTS · 123,456 → 1,234 WORDS", "240 PARTS · 1,234,567 → 12,345"] && statuses.allSatisfy { $0.count <= 32 && $0.allSatisfy(displayLetters.contains) },
          "the display says how much went in and came out, and in how many parts, and it fits")
    check(Summarize.tidy("* **One**  \n\n2. Two\n-  - Three \n", as: .points) == "- One\n- Two\n- Three" && Summarize.tidy("**Sales**  \nText one.\n\n  \n\n## Staff\nText two.\n\nAnd so\n", as: .detailed) == "Sales\nText one.\n\nStaff\nText two."
        && Summarize.tidy("  One sentence. \n", as: .short) == "One sentence.", "what the model writes is made plain: no stars or signs, a dash before each point, one empty line between parts, no heading left hanging")
    let ending = Summarize.finished(String(repeating: "A whole sentence. ", count: 60) + "And one that is cut", most: 200)
    check(ending.hasSuffix("A whole sentence.") && ending.count == 18 * 60 - 1 && Summarize.finished("Short and with no stop", most: 200) == "Short and with no stop", "when it has written all it may, a last sentence left unfinished is taken off")
    let empty = run(tool, ["text": " \n "]), brief = run(tool, ["text": "The shop opens at nine."])
    check(empty.text.isEmpty && empty.status.isEmpty && !empty.failed && brief.text == "The shop opens at nine." && brief.status == "ALREADY SHORT" && !brief.failed, "nothing gives nothing, and a text of a few words is given back as it is")
    if case .pick(let forms) = tool.options[0].kind {
        check(forms.map(\.0) == ["short", "points", "detailed"] && tool.options[0].start == "short" && tool.button == "Summarize", "it offers a few sentences, a list of points or a fuller account, and starts with the first")
    }

    // A long text in parts, with a stand-in for the model that only keeps count.
    let paragraphs = (1...60).map { "Day \($0). " + String(repeating: "The ship held its course and the crew kept to their work. ", count: 6) }
    let voyage = paragraphs.joined(separator: "\n\n")
    let parts = Summarize.cut(voyage, most: 1000), sizes = parts.map { MacModel.size(of: $0) }
    check(parts.count == 8 && sizes.allSatisfy { $0 <= 1000 } && (sizes.min() ?? 0) > 700 && parts.joined(separator: "\n") == paragraphs.joined(separator: "\n") && parts.allSatisfy { $0.hasPrefix("Day ") },
          "a long text is cut into parts of much the same size where its paragraphs end, with nothing left out (\(MacModel.size(of: voyage)) of the model's pieces as \(sizes))")
    let line = paragraphs.joined(separator: " "), giant = String(repeating: "a", count: 9000)
    let cutLine = Summarize.cut(line, most: 1000), cutWord = Summarize.cut(giant, most: 1000)
    check(cutLine.count > 5 && cutLine.allSatisfy { MacModel.size(of: $0) <= 1000 } && cutLine.joined().filter { !$0.isNewline } == line && cutWord.count > 2 && cutWord.joined().filter { !$0.isNewline } == giant,
          "a text with no paragraphs is cut where its sentences end, and one with no sentences anywhere")
    var asked: [(rules: String, text: String, most: Int)] = []
    func standIn(_ rules: String, _ text: String, _ most: Int) throws -> String {
        asked.append((rules, text, most))
        return "Noted: " + text.prefix(12)
    }
    let once = try? Summarize.shorten(bakeryReport, as: .short, ask: standIn)
    let direct = asked
    asked = []
    let inParts = try? Summarize.shorten(voyage, as: .points, room: 2200, ask: standIn)
    let notes = asked
    check(once?.parts == 1 && direct.count == 1 && direct[0].text == bakeryReport && direct[0].rules == Summarize.rules(for: .short) && direct[0].rules.contains("Use only what the text says")
        && direct[0].most == Summarize.most(for: .short), "a text of a few pages is handed to the model whole, with the rule to use only what it says")
    check(inParts?.parts == parts.count && notes.count == parts.count + 1 && notes.dropLast().map(\.text) == parts && notes[0].rules.hasPrefix("The user gives part 1 of \(parts.count)")
        && notes.last?.text.components(separatedBy: "\n\n").count == parts.count && notes.last?.rules.hasPrefix(Summarize.rules(for: .points)) == true && notes.last?.rules.contains("a retelling of one long piece") == true && notes.last?.rules.contains("Write \(parts.count) points, one for each paragraph in turn") == true
        && notes[0].rules.contains("say how it begins") && notes[parts.count - 1].rules.contains("say how it ends") && !notes[1].rules.contains("say how it"),
          "a longer one is retold part by part, and the retelling is then made short in its place")
    asked = []
    let deep = try? Summarize.shorten(String(repeating: voyage + "\n\n", count: 30), as: .short, room: 1500) { rules, text, most in
        asked.append((rules, text, most))
        return rules.hasPrefix("The user gives part") ? String(text.prefix(200)) : "done"
    }
    check(deep?.text == "done" && (deep?.parts ?? 0) > 100 && asked.count > (deep?.parts ?? 0) + 2 && asked.allSatisfy { MacModel.size(of: $0.text) <= 400 }, "with a great many parts the retelling is retold in turn, until it can be read at once (\(deep?.parts ?? 0) parts, asked \(asked.count) times)")
    var tries = 0
    let squeezed = try? Summarize.shorten(voyage, as: .short) { _, text, _ in
        tries += 1
        if MacModel.size(of: text) > 700 { throw MacModel.TooLong() }
        return "fits"
    }
    var refusal = ""
    do { _ = try Summarize.shorten(voyage, as: .short) { _, _, _ in throw MacModel.TooLong() } } catch { refusal = error.localizedDescription }
    check(squeezed?.text == "fits" && (squeezed?.parts ?? 0) > 10 && tries > (squeezed?.parts ?? 0) + 1 && refusal == "This text is too long for the Mac's language model, even in parts.", "should the model find a part too much after all, less is tried at a time (\(squeezed?.parts ?? 0) parts in the end), and failing that it says so plainly")
    var again: [String] = []
    let firm = try? Summarize.shorten(bakeryReport, as: .detailed) { rules, _, most in
        again.append(rules)
        return again.count == 1 ? String(repeating: "Day by day it goes on. ", count: most / 4) + "And then it is cut" : "A heading\nAll of it in two sentences. No more."
    }
    check(again.count == 2 && again[1].hasPrefix(Summarize.firmer) && firm?.text == "A heading\nAll of it in two sentences. No more.", "a fuller account that runs on until it is cut off is asked for again, more firmly")

    // The model itself.
    if let missing = MacModel.missing {
        let refused = run(tool, ["text": bakeryReport])
        check(refused.failed && refused.text == missing && refused.status == "NOT ON THIS MAC", "with no language model on this Mac it says why in a sentence")
        print("     NOT CHECKED: nothing is made short here: \(missing)")
        return
    }
    let length = Summarize.words(in: bakeryReport)
    print("     the model can hold \(MacModel.room) pieces at once; the report is \(length) words, about \(MacModel.size(of: bakeryReport)) pieces")
    let main = ["1,420,000", "18 percent", "Quay Street", "37", "2033", "184,000", "third shop", "fourth shop"]
    var shorts: [TextResult] = [], times: [Double] = []
    for _ in 0..<3 { times.append(seconds { shorts.append(run(tool, ["text": bakeryReport])) }) }
    let short = shorts[0]
    print("     short (\(times.map { String(format: "%.1f s", $0) }.joined(separator: ", "))): \(short.text)")
    let sentences = short.text.components(separatedBy: ". ").count
    check(shorts.allSatisfy { !$0.failed && Summarize.words(in: $0.text) < length / 5 && !$0.text.contains("\n") } && (2...4).contains(sentences) && short.status.hasSuffix(" WORDS") && short.status.hasPrefix("\(length) → "),
          "the report is made short: a paragraph of a few sentences, under a fifth as long (\(short.status))")
    check(shorts.allSatisfy { made in main.filter { made.text.contains($0) }.count >= 3 }, "three times running it keeps the main facts: \(main.filter { short.text.contains($0) })")
    check(shorts.allSatisfy { invented(in: $0.text, of: bakeryReport).isEmpty }, "and says no number and no name that the report did not: \(shorts.flatMap { invented(in: $0.text, of: bakeryReport) })")

    var points = TextResult(), full = TextResult()
    let pointsTook = seconds { points = run(tool, ["text": bakeryReport], ["as": "points"]) }, fullTook = seconds { full = run(tool, ["text": bakeryReport], ["as": "detailed"]) }
    print(String(format: "     points (%.1f s, %@):\n%@\n     detailed (%.1f s, %@):\n%@", pointsTook, points.status, points.text, fullTook, full.status, full.text))
    let listed = points.text.components(separatedBy: "\n")
    check(!points.failed && (3...8).contains(listed.count) && listed.allSatisfy { $0.hasPrefix("- ") && !$0.hasPrefix("- -") && $0.count > 12 } && Summarize.words(in: points.text) < length / 2
        && main.filter { points.text.contains($0) }.count >= 4 && invented(in: points.text, of: bakeryReport).isEmpty, "as points it is a list of three to eight, a dash before each, with the main facts and nothing made up")
    let blocks = full.text.components(separatedBy: "\n\n").map { $0.components(separatedBy: "\n") }
    check(!full.failed && (3...8).contains(blocks.count) && blocks.allSatisfy { $0.count == 2 && $0[0].count < 60 && !".:".contains($0[0].last ?? ".") && $0[1].count > 60 } && !full.text.contains("*") && !full.text.contains("#"),
          "as a fuller account it has three to eight plain headings, each with a paragraph under it")
    check(Summarize.words(in: full.text) > Summarize.words(in: points.text) && Summarize.words(in: full.text) < length * 4 / 5 && main.filter { full.text.contains($0) }.count >= 6
        && full.text.contains("Priya Nair") && invented(in: full.text, of: bakeryReport).isEmpty, "it is longer than the points and shorter than the report, reaches the report's last part, keeps more of the facts and makes none up: \(invented(in: full.text, of: bakeryReport))")

    // A text longer than the model can hold: 151 years of history, a paragraph a year.
    let history = bakeryHistory(from: 1881)
    var story = TextResult()
    let storyTook = seconds { story = run(tool, ["text": history], ["as": "points"]) }
    print(String(format: "     a history of %d words, about %d pieces, in %.1f s (%@):\n%@", Summarize.words(in: history), MacModel.size(of: history), storyTook, story.status, story.text))
    check(MacModel.size(of: history) > MacModel.room && !story.failed && story.status.hasPrefix("IN ") && story.status.contains(" PARTS · ") && story.status.count <= 32, "a text too long for the model at once is done in parts, and the display says so: \(story.status)")
    check(story.text.contains("1881") && story.text.contains("Edith Marlow") && story.text.contains("1978") && story.text.contains("fire") && (story.text.contains("Quay Street") || story.text.contains("1,420,000")),
          "what it says comes from the start, the middle and the end of the long text: the founding, the fire and the third shop")
    check(invented(in: story.text, of: history).isEmpty, "and none of its numbers or names is made up: \(invented(in: story.text, of: history))")

    // Asked again while still at work.
    var older = TextResult(text: "unset"), olderTook = 0.0
    let done = DispatchSemaphore(value: 0), began = Date()
    Thread.detachNewThread {
        older = tool.run(["text": bakeryReport], Settings(for: tool.options, ["as": "detailed"]))
        olderTook = Date().timeIntervalSince(began)
        done.signal()
    }
    Thread.sleep(forTimeInterval: 1.5)
    var newer = TextResult()
    let newerTook = seconds { newer = run(tool, ["text": bakeryReport], ["as": "short"]) }
    attend(done)
    print(String(format: "     the older run gave up after %.1f s; the newer one answered in %.1f s, %@ before", olderTook, newerTook, newer.text == short.text ? "word for word as" : "not in the same words as"))
    check(older.text.isEmpty && older.status.isEmpty && !older.failed && olderTook < 2.5 && !newer.failed && newer.status.hasSuffix(" WORDS") && main.filter { newer.text.contains($0) }.count >= 3,
          "asked again before it has answered, the older run gives up at once and only the newer one answers")
}
