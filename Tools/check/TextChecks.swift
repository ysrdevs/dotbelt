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
        let photo = Fixture.photo("words.jpg", words: "Dotkit reads 2026")
        let before = try? Data(contentsOf: photo)
        let made = run(tool, [photo])
        let saved = made.first?.file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        print("     the photo reads: \(made.first?.text ?? made.first?.note ?? "")")
        check(made.count == 1 && made[0].text == "Dotkit reads 2026" && made[0].note == "3 words", "Extract Text reads the words in a photo and counts them")
        check(made.first?.file?.lastPathComponent == "words.txt" && saved == "Dotkit reads 2026\n", "it saves them as a .txt file named after the photo")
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
        let tools = TextShelf.tools.compactMap { $0 as? TextTool }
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
}
