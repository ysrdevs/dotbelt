// Checks for the strong PDF lock: its password rules, its reader and its arithmetic, then Add Password
// and Remove Password with it. A lock is proven three ways: by PDFKit, by the lock's own reader
// decrypting what was written, and by qpdf, a PDF tool by other hands, when that is on this Mac.

import AppKit
import CoreText
import Foundation
import PDFKit

func checkLock() {
    section("PDF lock")
    if !qpdfIsHere { print("     qpdf is not on this Mac, so the checks that use it are skipped") }
    checkPasswordRules()
    checkReading()
    checkRefusals()
    checkKnownAnswer()
    checkLocking()
    checkAddPassword()
    checkSources()
    checkOddPasswords()
    checkTidiness()
    checkManyAtOnce()
}

// MARK: - What the checks below share

/// Random numbers that are the same every time, to get the same lock twice.
private struct Steady: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 11 | state << 53
    }
}

private final class Held<Value>: @unchecked Sendable {
    var value: Value?
    private let lock = NSLock()
    private var count = 0

    /// Counts one more, and gives the count.
    @discardableResult
    func tick() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var ticks: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private var runs = 0

/// Runs a tool the way the app does, away from the main thread, into a folder of its own. The job is
/// stopped once `stopAfter` reports of progress have come in. `made` is empty when it was stopped.
private func go(
    _ tool: FileTool, _ inputs: [URL], _ changes: [String: String] = [:], stopAfter: Int? = nil
) -> (made: [Output], folder: URL, stopped: Bool) {
    runs += 1
    let folder = scratch.appendingPathComponent("out/lock-\(runs)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let reports = Held<Int>(), held = Held<[Output]>(), done = DispatchSemaphore(value: 0)
    let job = Job(
        inputs: inputs, settings: Settings(for: tool.options, changes), folder: folder,
        report: { _, _ in reports.tick() }, stopped: { stopAfter.map { reports.ticks >= $0 } ?? false }
    )
    Thread.detachNewThread {
        do { held.value = try tool.run(job) } catch is Stopped {} catch { held.value = [Output(note: error.localizedDescription, failed: true)] }
        done.signal()
    }
    done.wait()
    return (held.value ?? [], folder, held.value == nil)
}

/// Everything in a folder, hidden files too.
private func everything(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
}

private func latin(_ text: String) -> Data {
    text.data(using: .isoLatin1) ?? Data()
}

private func file(_ name: String, _ data: Data) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    try? data.write(to: url)
    return url
}

/// A PDF put together by hand from its parts, in the order given, with the table at its end worked out.
/// `end` is how its lines end, and `more` goes into its last dictionary.
private func assemble(
    _ parts: [(number: Int, body: Data)], header: String = "%PDF-1.4\n", end: String = "\n", more: String = ""
) -> Data {
    var made = latin(header)
    var offsets: [Int: Int] = [:]
    for part in parts {
        offsets[part.number] = made.count
        made += latin("\(part.number) 0 obj" + end) + part.body + latin(end + "endobj" + end)
    }
    let size = (offsets.keys.max() ?? 0) + 1, table = made.count
    let tail = end.count == 2 ? end : " " + end
    var lines = "xref" + end + "0 \(size)" + end
    for number in 0..<size {
        lines += (offsets[number].map { String(format: "%010ld 00000 n", $0) } ?? "0000000000 65535 f") + tail
    }
    lines += "trailer" + end + "<< /Size \(size) /Root 1 0 R\(more) >>" + end + "startxref" + end + "\(table)" + end + "%%EOF" + end
    return made + latin(lines)
}

/// The parts of the smallest PDF with words on its one page.
private func page(saying words: String) -> [(number: Int, body: Data)] {
    let content = "BT /F1 24 Tf 72 700 Td (\(words)) Tj ET"
    return [
        (1, latin("<< /Type /Catalog /Pages 2 0 R >>")),
        (2, latin("<< /Type /Pages /Kids [ 3 0 R ] /Count 1 >>")),
        (3, latin("<< /Type /Page /Parent 2 0 R /MediaBox [ 0 0 612 792 ] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>")),
        (4, latin("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")),
        (5, latin("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")),
    ]
}

private func opened(_ url: URL?, _ password: String? = nil) -> PDFDocument? {
    guard let url, let document = PDFDocument(url: url) else { return nil }
    if let password, !document.unlock(withPassword: password) { return nil }
    return document
}

/// The words on each page of a PDF, as PDFKit reads them.
private func words(_ url: URL?, _ password: String? = nil) -> [String] {
    guard let document = opened(url, password) else { return [] }
    return (0..<document.pageCount).map { document.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
}

/// What a PDF carries besides its words, as PDFKit reads it: its outline as "label>page", its title,
/// the turn of each page, where the links on its first page lead, and the form fields there.
private func extras(_ url: URL?, _ password: String? = nil) -> String {
    guard let document = opened(url, password) else { return "cannot be opened" }
    var outline: [String] = []
    if let root = document.outlineRoot {
        outline = (0..<root.numberOfChildren).compactMap { root.child(at: $0) }.map { entry in
            "\(entry.label ?? "")>\(entry.destination?.page.map { document.index(for: $0) + 1 } ?? 0)"
        }
    }
    let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? ""
    let turns = (0..<document.pageCount).map { document.page(at: $0)?.rotation ?? -1 }
    let notes = document.page(at: 0)?.annotations ?? []
    let links = notes.compactMap { $0.url?.absoluteString }
    let fields = notes.filter { $0.fieldName != nil }.map { "\($0.fieldName ?? "")=\($0.widgetStringValue ?? "")" }.sorted()
    return "\(outline) \(title) \(turns) \(links) \(fields)"
}

/// A PDF of three pages with a title, an outline of two entries, a link, a turned page, and a form
/// with a box to type in and a box to tick.
private func rich(_ name: String) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    var paper = CGRect(x: 0, y: 0, width: 612, height: 792)
    guard let context = CGContext(url as CFURL, mediaBox: &paper, [kCGPDFContextTitle: "Lock (check) \u{E9}"] as CFDictionary) else { return url }
    for page in 1...3 {
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: "Page \(page)", attributes: [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black])
        let frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(x: 56, y: 700, width: 500, height: 60), transform: nil), nil
        )
        CTFrameDraw(frame, context)
        context.endPDFPage()
    }
    CGPDFContextSetOutline(context, [kCGPDFOutlineChildren: [
        [kCGPDFOutlineTitle: "Start", kCGPDFOutlineDestination: 1] as [CFString: Any],
        [kCGPDFOutlineTitle: "Ende \\ gr\u{F6}\u{DF}er", kCGPDFOutlineDestination: 3] as [CFString: Any],
    ]] as CFDictionary)
    context.closePDF()
    guard let document = PDFDocument(url: url), let first = document.page(at: 0) else { return url }
    document.page(at: 1)?.rotation = 90
    let link = PDFAnnotation(bounds: CGRect(x: 80, y: 600, width: 60, height: 60), forType: .link, withProperties: nil)
    link.url = URL(string: "https://example.com/a(b)c")
    first.addAnnotation(link)
    let box = PDFAnnotation(bounds: CGRect(x: 80, y: 500, width: 200, height: 24), forType: .widget, withProperties: nil)
    box.widgetFieldType = .text
    box.fieldName = "name"
    box.widgetStringValue = "Ada (Lovelace)"
    first.addAnnotation(box)
    let tick = PDFAnnotation(bounds: CGRect(x: 80, y: 450, width: 20, height: 20), forType: .widget, withProperties: nil)
    tick.widgetFieldType = .button
    tick.widgetControlType = .checkBoxControl
    tick.fieldName = "agree"
    tick.buttonWidgetState = .onState
    first.addAnnotation(tick)
    document.write(to: url)
    return url
}

/// A PDF as PDFKit saves it with no lock, the way Add Password has it saved, which is what the lock
/// is given to read.
private func savedPlain(_ url: URL, _ name: String) -> URL {
    let place = Fixture.folder.appendingPathComponent(name)
    PDFDocument(url: url)?.write(to: place, withOptions: [:])
    return place
}

/// Locks a plain PDF with the lock itself, not the tool. Gives the new file, or the trouble it met.
private func lock(
    _ plain: URL, _ name: String, user: String = "user word", owner: String = "owner word", printing: Bool = true,
    copying: Bool = true, seed: UInt64 = 1
) -> (file: URL?, trouble: String) {
    let folder = scratch.appendingPathComponent("out/engine", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let place = folder.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: place)
    var source = Steady(state: seed)
    do {
        try PDFLock.lock(
            plain, to: place, user: PDFLock.prepared(user), owner: PDFLock.prepared(owner), printing: printing, copying: copying, using: &source
        )
        return (place, "")
    } catch {
        return (nil, FileManager.default.fileExists(atPath: place.path) ? "left a file behind" : "\(error)")
    }
}

/// Every string in a thing, however deep.
private func strings(in value: PDFLock.Value) -> [[UInt8]] {
    switch value {
    case .string(let bytes): return [bytes]
    case .list(let items): return items.flatMap(strings)
    case .table(let pairs): return pairs.flatMap { strings(in: $0.value) }
    default: return []
    }
}

private func without(_ key: String, _ value: PDFLock.Value) -> PDFLock.Value {
    .table(value.pairs.filter { $0.key != key })
}

/// Reads a locked PDF with the lock's own reader and `password`, and compares every part with the
/// plain PDF it was made from. Gives "same" or the first thing that is not.
private func readBack(_ locked: URL?, as plain: URL, password: String) -> String {
    do {
        guard let locked else { return "no file" }
        let before = try PDFLock.File(plain), after = try PDFLock.File(locked)
        guard after.isLocked, after.open(with: try PDFLock.prepared(password)) != nil else { return "does not open" }
        guard after.numbers.count == before.numbers.count + 1 else { return "\(after.numbers.count) parts from \(before.numbers.count)" }
        for number in before.numbers {
            let was = try before.part(number), now = try after.part(number)
            var old = was.value, new = now.value
            if was.stream != nil { (old, new) = (without("Length", old), without("Length", new)) }
            if before.trailer["Root"] == .pointer(number, was.generation), old["Extensions"] == nil { new = without("Extensions", new) }
            guard old == new else { return "part \(number) reads \(new), not \(old)" }
            guard try before.data(of: was) == after.data(of: now) else { return "the stream of part \(number) differs" }
        }
        for key in ["Root", "Info", "ID"] where before.trailer[key] != nil && before.trailer[key] != after.trailer[key] { return "\(key) changed" }
        return "same"
    } catch {
        return "\(error)"
    }
}

/// Whether two PDFs are the same, byte for byte, in every part and stream. PDFKit gives each file it
/// saves a new ID, which is kept in the file's last lines and is not compared.
private func sameParts(_ one: URL?, _ other: URL?) -> Bool {
    guard let one, let other, let first = try? PDFLock.File(one), let second = try? PDFLock.File(other), first.numbers == second.numbers else { return false }
    for number in first.numbers {
        guard let a = try? first.part(number), let b = try? second.part(number), a.value == b.value,
              (try? first.data(of: a)) == (try? second.data(of: b))
        else { return false }
    }
    return without("ID", first.trailer) == without("ID", second.trailer)
}

private let qpdfPath = "/opt/homebrew/bin/qpdf"
private let qpdfIsHere = FileManager.default.isExecutableFile(atPath: qpdfPath)

/// Runs qpdf, to read only, and gives what it said. Nil when it is not on this Mac.
private func qpdf(_ arguments: [String]) -> (code: Int32, said: String)? {
    guard qpdfIsHere else { return nil }
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: qpdfPath)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return nil }
    let said = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: said, as: UTF8.self))
}

/// A check that needs qpdf: made when it is here, and said to be skipped when it is not.
private func second(_ what: String, _ test: () -> Bool) {
    if qpdfIsHere { check(test(), "qpdf: " + what) } else { print("skip ", "qpdf: " + what) }
}

/// Whether qpdf opens a PDF with `password` and finds nothing wrong with it.
private func qpdfPasses(_ url: URL?, _ password: String) -> Bool {
    guard let url, let result = qpdf(["--password=" + password, "--check", url.path]) else { return false }
    return result.code == 0 && result.said.contains("No syntax or stream encoding errors found")
}

/// What qpdf says about a PDF's lock.
private func qpdfLock(_ url: URL?, _ password: String) -> String {
    guard let url else { return "" }
    return qpdf(["--password=" + password, "--show-encryption", url.path])?.said ?? ""
}

private var copies = 0

/// The PDF as qpdf decrypts it, written among the check's own files.
private func qpdfOpened(_ url: URL?, _ password: String) -> URL? {
    copies += 1
    let place = scratch.appendingPathComponent("out/qpdf-\(copies).pdf")
    guard let url, let result = qpdf(["--password=" + password, "--decrypt", url.path, place.path]), result.code == 0 else { return nil }
    return place
}

// MARK: - Passwords

private func checkPasswordRules() {
    func prepared(_ text: String) -> String {
        do { return String(decoding: try PDFLock.prepared(text), as: UTF8.self) } catch { return "refused: " + error.localizedDescription }
    }
    func refused(_ text: String) -> Bool { prepared(text).hasPrefix("refused") }
    check(prepared("user") == "user" && prepared("USER") == "USER" && prepared("I\u{AD}X") == "IX" && prepared("\u{AA}") == "a" && prepared("\u{2168}") == "IX", "the password rules' own five examples come out as they print them (RFC 4013)")
    check(refused("\u{7}") && refused("\u{627}1"), "and their two examples of what is forbidden are refused")
    check(Array(prepared("pa\u{308}ss").utf8) == [0x70, 0xC3, 0xA4, 0x73, 0x73] && Array(prepared("p\u{E4}ss").utf8) == [0x70, 0xC3, 0xA4, 0x73, 0x73], "a letter typed apart from its accent is joined to it, so both ways of typing give the same bytes")
    check(prepared("a\u{A0}b\u{3000}c\u{2003}d") == "a b c d" && prepared("a\u{200B}b\u{FE0F}\u{200D}c") == "abc", "odd spaces become plain ones, and unseen characters go")
    check(prepared("smile \u{1F600}  two") == "smile \u{1F600}  two" && prepared("\u{5BC6}\u{7801} \u{DF}") == "\u{5BC6}\u{7801} \u{DF}", "emoji, other alphabets and plain spaces are kept as they are")
    check((try? PDFLock.prepared(String(repeating: "abcdefghij", count: 20)))?.count == 127 && (try? PDFLock.prepared(String(repeating: "\u{E9}", count: 100)))?.count == 127, "a long password is cut to 127 bytes")
    check(refused("a\tb") && refused("a\u{E000}") && refused("\u{202E}abc") && refused("a\u{E0041}") && refused("a\u{FFFE}"), "tabs, private characters, marks that turn the writing round and tags are refused")
    check(prepared("a\tb") == "refused: That password has a character in it that a PDF password cannot hold, such as a tab. Use letters, digits, signs and spaces.", "in plain words: \(prepared("a\tb"))")
    check(refused("\u{AD}") && prepared("\u{AD}").contains("nothing in it"), "a password of nothing but unseen characters is refused: \(prepared("\u{AD}"))")
    let hebrew = "\u{5E9}\u{5DC}\u{5D5}\u{5DD}"
    check(prepared(hebrew) == hebrew && prepared(hebrew + " 12 " + hebrew) == hebrew + " 12 " + hebrew && refused(hebrew + "a") && refused(hebrew + "1") && refused("a" + hebrew), "Hebrew is kept, but not mixed with other letters, nor ending in a digit: \(prepared(hebrew + "a"))")

    func mac(_ text: String) -> [UInt32] { String(decoding: PDFLock.macSpelling(text), as: UTF8.self).unicodeScalars.map(\.value) }
    check(mac("plain words 12") == "plain words 12".unicodeScalars.map(\.value), "the Mac's spelling of a plain password is the password")
    check(mac("p\u{E4}ss") == [0x70, 0x61, 0x308, 0x73, 0x73] && mac("\u{1F600}!") == [0x1F600, 0x1F600, 0x21] && mac("a\u{A0}b\u{AD}c") == [0x61, 0x20, 0x62, 0x63], "it parts letters from accents, takes an emoji twice, and tidies spaces")

    // Whether that is what PDFKit makes of a password is seen by locking a PDF with those bytes for
    // its owner, and something else for its user, and asking PDFKit to open it with the password.
    let plain = file("lock-spelling.pdf", assemble(page(saying: "Spelling")))
    let typed = ["p\u{E4}ssword", "smile \u{1F600} two", "\u{43F}\u{430}\u{440}\u{43E}\u{43B}\u{44C} \u{439}", "\u{D55C}\u{AD6D}\u{C5B4}", "\u{2764}\u{FE0F}", "\u{1F1E9}\u{1F1EA} \u{1F44D}\u{1F3FD}", "e\u{301}", "a\u{A0}b \u{FB01} \u{BD}", "\u{DF} \u{20AC} \u{5BC6}\u{7801}"]
    var fitted = 0, standard = 0
    for (index, password) in typed.enumerated() {
        var source = Steady(state: UInt64(index + 1))
        let place = scratch.appendingPathComponent("out/spelling-\(index).pdf")
        try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PDFLock.lock(plain, to: place, user: Array("someone else".utf8), owner: PDFLock.macSpelling(password), using: &source)
        if opened(place, password)?.permissionsStatus == .owner { fitted += 1 }
        // And the other way: locked by the standard's spelling alone, does PDFKit open it?
        if let user = try? PDFLock.prepared(password) {
            try? PDFLock.lock(plain, to: place, user: user, owner: Array("someone else".utf8), using: &source)
            if opened(place, password) != nil { standard += 1 }
        }
    }
    check(fitted == typed.count, "PDFKit opens a PDF locked with the Mac's spelling of \(typed.count) passwords with accents, emoji and other alphabets: \(fitted)")
    print("     (locked with the standard's spelling alone, PDFKit on this Mac opens \(standard) of those \(typed.count))")
}

// MARK: - Reading

/// A PDF written by hand in every awkward way the format allows, with one page that says "Odd page".
private func oddParts() -> [(number: Int, body: Data)] {
    let content = "BT /F1 24 Tf 72 700 Td (Odd page) Tj ET"
    return [
        (1, latin("<</Type/Catalog/Pages 2 0 R % a comment, with (brackets and << angles\r/Lang(en\\055GB)/A#20Name/Value#2Fd>>")),
        (2, latin("<< /Type /Pages\t/Kids\u{0C}[ 3 0 R ]\u{00}/Count 1 >>")),
        (3, latin("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 +612 792.] /Contents 4 0 R\n/Resources << /Font << /F1 5 0 R >> >> >>")),
        (4, latin("<< /Length 9 0 R >>\r\nstream\r\n\(content)\r\nendstream")),
        (5, latin("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")),
        (6, latin("<< /Title (Odd \\(title\\) with \\\\ and (nested (brackets))\\n\\101\\7\\053 and a line\\\r\n carried on\\q) /Hex <48 65 6C6c\n6F2> /Raw (two\r\nlines) /Empty () >>")),
        (7, latin("[ 1 0 R 2 3 4 0 R -.5 +12 0017 [ null true false [ << /Deep [ (x) ] >> ] ] ]")),
        (8, latin("<< /Kind /Loose >>\nstream\nno length here\nendstream")),
        (10, latin("<< /Len#67th 3 >>\nstream\nlonger than three\nendstream")),
        (9, latin("\(content.utf8.count)")),
    ]
}

private func checkReading() {
    typealias Value = PDFLock.Value
    func pair(_ key: String, _ value: Value) -> PDFLock.Pair { PDFLock.Pair(key: key, value: value) }
    func text(_ words: String) -> Value { .string(Array(words.utf8)) }
    func part(_ file: PDFLock.File?, _ number: Int) -> PDFLock.Part? { try? file?.part(number) }
    func stream(_ file: PDFLock.File?, _ number: Int) -> String {
        guard let file, let part = try? file.part(number), let data = try? file.data(of: part) else { return "unread" }
        return String(decoding: data, as: UTF8.self)
    }

    let odd = file("lock-odd.pdf", assemble(oddParts(), header: "%PDF-1.4\r\n%\u{E2}\u{E3}\u{CF}\u{D3}\r\n", end: "\r\n", more: " /Info 6 0 R"))
    let read = try? PDFLock.File(odd)
    check(read != nil && read?.version.major == 1 && read?.version.minor == 4 && read?.tables == 1 && read?.numbers == [1, 2, 3, 4, 5, 6, 7, 8, 10, 9] && read?.isLocked == false, "The lock's reader finds the ten parts of a PDF written by hand, in the order they lie")
    check(part(read, 1)?.value == .table([pair("Type", .name("Catalog")), pair("Pages", .pointer(2, 0)), pair("Lang", text("en-GB")), pair("A Name", .name("Value/d"))]), "a comment is passed over, and names written with # are read: \(part(read, 1).map { "\($0.value.pairs.map(\.key))" } ?? "unread")")
    check(part(read, 2)?.value == .table([pair("Type", .name("Pages")), pair("Kids", .list([.pointer(3, 0)])), pair("Count", .number("1"))]), "tabs, form feeds and noughts count as spaces")
    check(part(read, 3)?.value["MediaBox"] == .list([.number("0"), .number("0"), .number("+612"), .number("792.")]) && part(read, 3)?.value["Resources"]?["Font"]?["F1"] == .pointer(5, 0), "numbers are kept as they were written, and dictionaries inside dictionaries are followed")
    let title = "Odd (title) with \\ and (nested (brackets))\nA\u{7}+ and a line carried onq"
    check(part(read, 6)?.value["Title"] == text(title), "a string's escapes are read: brackets, backslash, newline, codes in eights, a carried line")
    check(part(read, 6)?.value["Hex"] == text("Hello ") && part(read, 6)?.value["Raw"] == text("two\nlines") && part(read, 6)?.value["Empty"] == .string([]), "a hex string with spaces and a missing last digit, a line end inside a string, and an empty string")
    let deep = Value.list([.null, .flag(true), .flag(false), .list([.table([pair("Deep", .list([text("x")]))])])])
    check(part(read, 7)?.value == .list([.pointer(1, 0), .number("2"), .number("3"), .pointer(4, 0), .number("-.5"), .number("+12"), .number("0017"), deep]), "pointers are told from numbers, and lists inside lists are followed")
    check(stream(read, 4) == "BT /F1 24 Tf 72 700 Td (Odd page) Tj ET", "a stream whose length is kept in another part is read whole: \(stream(read, 4))")
    check(stream(read, 8) == "no length here" && part(read, 8)?.value == .table([pair("Kind", .name("Loose"))]), "a stream that does not say its length ends where its part does: \(stream(read, 8))")
    check(stream(read, 10) == "longer than three" && part(read, 10)?.value["Length"] == .number("3"), "so does a stream that says a length that is wrong: \(stream(read, 10))")

    // The same file added to afterwards, as programs do when they save changes: a second table that
    // names the first, with part 6 replaced and part 8 dropped.
    var longer = (try? Data(contentsOf: odd)) ?? Data()
    let oldTable = (longer.range(of: latin("\r\nxref\r\n"), options: .backwards)?.lowerBound ?? 0) + 2
    let spot = longer.count
    longer += latin("6 0 obj\n<< /Title (Odd, changed) >>\nendobj\n")
    let newTable = longer.count
    longer += latin("xref\n0 1\n0000000000 65535 f \n6 1\n" + String(format: "%010ld 00000 n \n", spot) + "8 1\n0000000000 00001 f \n")
    longer += latin("trailer\n<< /Size 11 /Root 1 0 R /Info 6 0 R /Prev \(oldTable) >>\nstartxref\n\(newTable)\n%%EOF\n")
    let added = file("lock-odd-changed.pdf", longer)
    let changed = try? PDFLock.File(added)
    check(changed?.tables == 2 && part(changed, 6)?.value == .table([pair("Title", text("Odd, changed"))]) && changed?.numbers == [1, 2, 3, 4, 5, 7, 10, 9, 6] && part(changed, 8) == nil, "a PDF that was added to is read through both its tables, the newer one winning")
    check(stream(changed, 4) == "BT /F1 24 Tf 72 700 Td (Odd page) Tj ET" && words(added) == ["Odd page"], "and PDFKit reads the same page from it: \(words(added))")

    // Locked, the awkward file must come out as a PDF that every reader takes.
    let made = lock(added, "odd.pdf")
    check(made.file != nil && opened(made.file)?.isLocked == true && words(made.file, "user word") == ["Odd page"] && opened(made.file, "owner word")?.permissionsStatus == .owner, "locked, it opens in PDFKit with either password and shows its page \(made.trouble)")
    check(opened(made.file, "user word")?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Odd, changed", "and its title reads as it did")
    check(readBack(made.file, as: added, password: "user word") == "same", "the lock's own reader decrypts every part back to what it was: \(readBack(made.file, as: added, password: "user word"))")
    second("finds nothing wrong with it, with either password") { qpdfPasses(made.file, "user word") && qpdfPasses(made.file, "owner word") }

    // The new file has one table. Part 8 was dropped and is not in it: the unused numbers, 0 and 8,
    // name each other in a ring, as the format asks.
    let written = made.file.flatMap { try? Data(contentsOf: $0) }.flatMap { String(data: $0, encoding: .isoLatin1) } ?? ""
    let rows = written.range(of: "xref\n0 12\n", options: .backwards).map { written[$0.upperBound...].components(separatedBy: "\n").prefix(12) }.map(Array.init) ?? []
    check(rows.count == 12 && rows.allSatisfy { $0.count == 19 } && rows[0] == "0000000008 65535 f " && rows[8] == "0000000000 65535 f " && rows.filter { $0.hasSuffix(" 00000 n ") }.count == 10, "its one new table has a line of 20 bytes for each of 12 numbers, the two unused ones naming each other: \(rows.first ?? "") / \(rows.count > 8 ? rows[8] : "")")
}

// MARK: - What is refused

private func checkRefusals() {
    func trouble(_ name: String, _ data: Data) -> String {
        let made = lock(file(name, data), "refused-" + name)
        return made.file == nil ? made.trouble : "locked"
    }
    let good = assemble(page(saying: "Good"))
    check(trouble("lock-good.pdf", good) == "locked", "(a small PDF made by hand locks)")

    // A PDF of the newer build: its parts packed inside a stream, and its table in a stream too.
    let packed = file("lock-packed.pdf", packedFile())
    check(words(packed) == ["Packed page"], "(PDFKit reads the made-up PDF whose parts are packed in a stream: \(words(packed)))")
    check(trouble("lock-packed.pdf", packedFile()).contains("packed in a stream"), "The lock refuses a PDF with a packed table, with nothing written: \(trouble("lock-packed.pdf", packedFile()))")
    check(trouble("lock-both.pdf", assemble(page(saying: "Both"), more: " /XRefStm 0")).contains("packed in a stream"), "and one that has both kinds of table")

    let locked = lock(file("lock-good.pdf", good), "once.pdf").file
    check(locked.map { lock($0, "twice.pdf").trouble } == "the file is locked already", "a PDF that is locked already is refused")
    let rc4 = Fixture.pdf("lock-old-kind.pdf", pages: 1, password: "secret")
    check(lock(rc4, "old-kind.pdf").trouble == "the file is locked already" && (try? PDFLock.File(rc4))?.open(with: Array("secret".utf8)) == nil, "so is one with the old kind of lock, which the lock's reader does not open")

    check(trouble("lock-empty.pdf", Data()) == "the file is empty" && trouble("lock-words.pdf", latin("hello, this is no PDF at all")).contains("does not begin as a PDF"), "an empty file and a file that is no PDF are refused")
    check(trouble("lock-cut.pdf", good.prefix(good.count / 2)).contains("does not say where its table is"), "a PDF cut off half way is refused: \(trouble("lock-cut.pdf", good.prefix(good.count / 2)))")
    let text = String(data: good, encoding: .isoLatin1) ?? ""
    /// The good file with its table or last lines changed, which moves nothing.
    func altered(_ old: String, _ new: String) -> Data { latin(text.replacingOccurrences(of: old, with: new)) }
    /// The good file put together again with one of its parts changed.
    func remade(_ old: String, _ new: String) -> Data {
        assemble(page(saying: "Good").map { ($0.number, latin((String(data: $0.body, encoding: .isoLatin1) ?? "").replacingOccurrences(of: old, with: new))) })
    }
    check(trouble("lock-moved.pdf", altered("0000000009 00000 n", "0000000012 00000 n")).contains("part 1 is not where the file says it is"), "a table that points to the wrong place is refused: \(trouble("lock-moved.pdf", altered("0000000009 00000 n", "0000000012 00000 n")))")
    check(trouble("lock-far.pdf", altered("0000000009 00000 n", "0009999999 00000 n")).contains("past the end"), "and one that points past the end of the file")
    let table = text.range(of: "xref\n").map { text.distance(from: text.startIndex, to: $0.lowerBound) } ?? 0
    check(trouble("lock-loop.pdf", altered("/Root 1 0 R", "/Root 1 0 R /Prev \(table)")).contains("leads nowhere"), "a table that names itself as the one before it is refused, not followed for ever")
    check(trouble("lock-astray.pdf", altered("startxref\n\(table)", "startxref\n\(table - 5)")).contains("not where the file says"), "and a table that is not where the file says: \(trouble("lock-astray.pdf", altered("startxref\n\(table)", "startxref\n\(table - 5)")))")
    check(trouble("lock-open.pdf", remade("endstream", "endstrea")).contains("its end cannot be told"), "a stream with no end is refused: \(trouble("lock-open.pdf", remade("endstream", "endstrea")))")
    check(trouble("lock-string.pdf", remade("/Type /Font", "/Type /Font /T (never closed")).contains("a string with no end") && trouble("lock-hex.pdf", remade("/Type /Catalog", "/Type /Catalog /T <4x>")).contains("hex string"), "a string with no end, and a hex string with something else in it, are refused")
    check(trouble("lock-key.pdf", remade("/Type /Catalog", "/Type /Catalog 12 /T")).contains("no name") && trouble("lock-word.pdf", remade("/Count 1", "/Count maybe")).contains("not PDF"), "a dictionary with a value where a name should be, and a word that is not PDF, are refused")
    let nest = String(repeating: "[", count: 300) + String(repeating: "]", count: 300)
    check(trouble("lock-deep.pdf", remade("/Count 1", "/Count 1 /Nest \(nest)")).contains("too deep"), "lists 300 deep are refused, not followed until the program falls over")
    check(trouble("lock-nested.pdf", remade("/Count 1", "/Count 1 /Nest \(String(repeating: "[", count: 100) + String(repeating: "]", count: 100))")) == "locked", "(lists 100 deep are followed)")
    check(trouble("lock-rootless.pdf", altered("/Root 1 0 R", "/Rood 1 0 R")) == "the file names no catalog", "a PDF that names no catalog is refused")
}

/// A PDF of the build that came with PDF 1.5: three of its parts packed inside a stream, and the
/// table that says where the parts are kept in a stream as well. One page, saying "Packed page".
private func packedFile() -> Data {
    let inside = [
        (2, "<< /Type /Catalog /Pages 3 0 R >>"), (3, "<< /Type /Pages /Kids [ 4 0 R ] /Count 1 >>"),
        (4, "<< /Type /Page /Parent 3 0 R /MediaBox [ 0 0 612 792 ] /Contents 5 0 R /Resources << /Font << /F1 6 0 R >> >> >>"),
    ]
    var index = "", bodies = ""
    for part in inside {
        index += "\(part.0) \(bodies.utf8.count) "
        bodies += part.1 + "\n"
    }
    let content = "BT /F1 24 Tf 72 700 Td (Packed page) Tj ET"
    let parts = [
        (1, "<< /Type /ObjStm /N 3 /First \(index.utf8.count) /Length \((index + bodies).utf8.count) >>\nstream\n\(index + bodies)\nendstream"),
        (5, "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"),
        (6, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"),
    ]
    var made = latin("%PDF-1.5\n"), offsets: [Int: Int] = [:]
    for part in parts {
        offsets[part.0] = made.count
        made += latin("\(part.0) 0 obj\n\(part.1)\nendobj\n")
    }
    // Each line of the table is four bytes: the kind of entry, two bytes of where, and one more.
    let table = made.count
    func line(_ kind: UInt8, _ place: Int, _ last: UInt8) -> [UInt8] { [kind, UInt8(place >> 8), UInt8(place & 255), last] }
    let lines = line(0, 0, 255) + line(1, offsets[1] ?? 0, 0) + line(2, 1, 0) + line(2, 1, 1) + line(2, 1, 2)
        + line(1, offsets[5] ?? 0, 0) + line(1, offsets[6] ?? 0, 0) + line(1, table, 0)
    made += latin("7 0 obj\n<< /Type /XRef /Size 8 /W [ 1 2 1 ] /Root 2 0 R /Length \(lines.count) >>\nstream\n") + Data(lines)
    made += latin("\nendstream\nendobj\nstartxref\n\(table)\n%%EOF\n")
    return made
}

// MARK: - A lock made by other hands

/// A one-page PDF locked by qpdf 12.3 with AES-256: the user's password is "known user", the owner's
/// "known owner", and printing is not allowed. Kept here so that the lock's arithmetic is checked
/// against someone else's, on any Mac.
private let knownLocked = """
JVBERi0xLjcKJb/3ov4KMSAwIG9iago8PCAvRXh0ZW5zaW9ucyA8PCAvQURCRSA8PCAvQmFzZVZlcnNpb24gLzEuNyAvRXh0ZW5zaW9uTGV2ZWwgOCA+PiA+
PiAvUGFnZXMgMyAwIFIgL1R5cGUgL0NhdGFsb2cgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL0F1dGhvciA8OTVmNzYyMDYxYTc3ZmU3MzRiNjgyODhkNTI0MGY0
NWFlYjgwZDdmMmFiZDVhNmIxMDkwY2EzOWE4NjBiN2Q3NmRkOTRkZDViMmY5ZmM5ZjcwNTA2ODVmMTllOTY2M2Y2PiAvVGl0bGUgPDM2YTdkMDYwY2E1MzJi
ODk4MjBjZTY2YzliZjE2MWFkMWJiYjRiY2JlMzkwMTcyNDJhMjE5MGUyNDI4ODMxY2Y+ID4+CmVuZG9iagozIDAgb2JqCjw8IC9Db3VudCAxIC9LaWRzIFsg
NCAwIFIgXSAvVHlwZSAvUGFnZXMgPj4KZW5kb2JqCjQgMCBvYmoKPDwgL0NvbnRlbnRzIDUgMCBSIC9NZWRpYUJveCBbIDAgMCA2MTIgNzkyIF0gL1BhcmVu
dCAzIDAgUiAvUmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSA2IDAgUiA+PiA+PiAvVHlwZSAvUGFnZSA+PgplbmRvYmoKNSAwIG9iago8PCAvTGVuZ3RoIDgw
ID4+CnN0cmVhbQpVwbfYbHB1pPrFq5UB+dd3sgANQUAulhHMjg9JnavO4FtvCNNeoWjTE6K1fKOybEniJH1tT/bzor28jDFL/m8yzGu8FRupZFeHjSyxiWpO
gWVuZHN0cmVhbQplbmRvYmoKNiAwIG9iago8PCAvQmFzZUZvbnQgL0hlbHZldGljYSAvU3VidHlwZSAvVHlwZTEgL1R5cGUgL0ZvbnQgPj4KZW5kb2JqCjcg
MCBvYmoKPDwgL0NGIDw8IC9TdGRDRiA8PCAvQXV0aEV2ZW50IC9Eb2NPcGVuIC9DRk0gL0FFU1YzIC9MZW5ndGggMzIgPj4gPj4gL0ZpbHRlciAvU3RhbmRh
cmQgL0xlbmd0aCAyNTYgL08gPDllN2I5N2VlMDZhMjJhNzE2ZGVjOTMxYWVhMWExMjc5YmE1NzllNjAyMWRjNjI4OWE0ZDY4NjI3ZTU4OGUyNzc3NTFhMzVm
MTM1YWExYjc2MTBiZmI1NGNhMThkN2Y5Yz4gL09FIDwzMmI1OGQ2ZGRhNDQzZTIxMGI5N2Y5YWM5MWY0M2I0YmFmZDJjY2JjMjczYmM5MTQ3ZDY2OWNiNzZj
NGE0NDEwPiAvUCAtMjA1NiAvUGVybXMgPGZjMzMyZjExM2ZkN2Q2MDEyN2NmMzg5MGVhMmMyZjNhPiAvUiA2IC9TdG1GIC9TdGRDRiAvU3RyRiAvU3RkQ0Yg
L1UgPDRjMzIyNTU3MTg3NjBhODNlZjdhNTUzZmQ2NmQzMGQ2YzExZDM4YjdlZTAzMTZhN2IxMmQ4NmY5ZmJjODU4ZTcwMmI0ZjVjNzNiZWJlNjgxNTRlOGJi
MTAxZTI4NTA1Yj4gL1VFIDw3YTZlZDE0M2FiNjg2MmVkZTAxY2IyNzY4YTY1MzlkZTljNjM3MzI2YjYzMTJkNTE0ZDk3MTQ5ZjE1MjNkNjc4PiAvViA1ID4+
CmVuZG9iagp4cmVmCjAgOAowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMTUgMDAwMDAgbiAKMDAwMDAwMDEzMCAwMDAwMCBuIAowMDAwMDAwMzMyIDAw
MDAwIG4gCjAwMDAwMDAzOTEgMDAwMDAgbiAKMDAwMDAwMDUxOSAwMDAwMCBuIAowMDAwMDAwNjQ4IDAwMDAwIG4gCjAwMDAwMDA3MTggMDAwMDAgbiAKdHJh
aWxlciA8PCAvSW5mbyAyIDAgUiAvUm9vdCAxIDAgUiAvU2l6ZSA4IC9JRCBbPDMxNDE1OTI2NTM1ODk3OTMyMzg0NjI2NDMzODMyNzk1PjwzMTQxNTkyNjUz
NTg5NzkzMjM4NDYyNjQzMzgzMjc5NT5dIC9FbmNyeXB0IDcgMCBSID4+CnN0YXJ0eHJlZgoxMjY4CiUlRU9GCg==
"""

private func checkKnownAnswer() {
    let known = file("lock-known.pdf", Data(base64Encoded: knownLocked, options: .ignoreUnknownCharacters) ?? Data())
    func tried(_ password: String) -> String {
        guard let read = try? PDFLock.File(known), read.isLocked else { return "unread" }
        guard let owner = read.open(with: Array(password.utf8)) else { return "no" }
        let title = (try? read.part(2))?.value["Title"].map { strings(in: $0).first.map { String(decoding: $0, as: UTF8.self) } ?? "" } ?? ""
        let page = (try? read.part(5)).flatMap { try? read.data(of: $0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        return "\(owner ? "owner" : "user"): \(title): \(page)"
    }
    let expected = "Known answer: BT /F1 24 Tf 72 700 Td (Known answer page) Tj ET"
    check(tried("known user") == "user: " + expected, "The lock's reader opens a PDF locked by qpdf with its user's password, and reads its title and page: \(tried("known user"))")
    check(tried("known owner") == "owner: " + expected, "and with its owner's, knowing which of the two it was")
    check(tried("known") == "no" && tried("") == "no" && tried("known user ") == "no", "a wrong password, none, and one with a space too many open nothing")
    check(opened(known, "known user")?.allowsPrinting == false && words(known, "known user") == ["Known answer page"], "(PDFKit agrees about that file: \(words(known, "known user")))")

    typealias Seal = PDFLock.Seal
    check(Seal.rights(printing: true, copying: true) == -4 && Seal.rights(printing: false, copying: true) == -2056 && Seal.rights(printing: true, copying: false) == -20 && Seal.rights(printing: false, copying: false) == -2072, "the switches for printing and copying are the numbers the standard gives: -4, -2056, -20, -2072")
    var chance = Steady(state: 5)
    func random(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: 0...255, using: &chance) } }
    let key = random(32), user = Array("u\u{E4}".utf8), owner = Array("owner".utf8)
    let seal = Seal(key: key, user: user, owner: owner, allowed: -2056, random: random)
    let again = try? Seal(seal.table)
    check(seal.user.count == 48 && seal.owner.count == 48 && seal.userKey.count == 32 && seal.ownerKey.count == 32 && seal.limits.count == 16, "a new lock holds two hashes of 48 bytes, the key wrapped twice in 32, and its limits in 16")
    check(again?.key(for: user)?.key == key && again?.key(for: user)?.owner == false && again?.key(for: owner)?.key == key && again?.key(for: owner)?.owner == true && again?.key(for: Array("ua".utf8)) == nil, "read back from its dictionary, either password gives the file's key again, and a wrong one gives nothing")
    let forged = PDFLock.Value.table(seal.table.pairs.map { $0.key == "P" ? PDFLock.Pair(key: "P", value: .number("-4")) : $0 })
    check((try? Seal(forged))?.key(for: user) == nil, "a lock whose limits were changed by hand no longer opens")
}

// MARK: - Locking

private func checkLocking() {
    let source = rich("lock-rich.pdf"), plain = savedPlain(source, "lock-rich-plain.pdf")
    check(extras(source).contains("Start>1") && extras(source).contains("https://example.com/a(b)c") && extras(source).contains("name=Ada (Lovelace)") && extras(source).contains("[0, 90, 0]"), "(the made-up PDF has an outline, a title, a turned page, a link and a form: \(extras(source)))")

    let made = lock(plain, "rich.pdf", user: "user word", owner: "owner word", printing: false, copying: true)
    let same = lock(plain, "rich-same.pdf", user: "user word", owner: "owner word", printing: false, copying: true)
    let other = lock(plain, "rich-other.pdf", user: "user word", owner: "owner word", printing: false, copying: true, seed: 2)
    let bytes = made.file.flatMap { try? Data(contentsOf: $0) } ?? Data(), before = (try? Data(contentsOf: plain)) ?? Data()
    check(!bytes.isEmpty && bytes == same.file.flatMap { try? Data(contentsOf: $0) }, "The lock, given the same chance twice, writes the same file twice: \(bytes.count) bytes from \(before.count) \(made.trouble)")
    check(other.file.flatMap { try? Data(contentsOf: $0) }.map { $0 != bytes && $0.count == bytes.count } == true, "and given another chance, a different file of the same size")

    // PDFKit
    let user = opened(made.file, "user word"), owner = opened(made.file, "owner word")
    check(opened(made.file)?.isLocked == true && user != nil && owner != nil && opened(made.file, "user wor") == nil && opened(made.file, "") == nil, "PDFKit finds it locked, and opens it with either password but no other")
    check(user?.permissionsStatus == .user && user?.allowsPrinting == false && user?.allowsCopying == true && owner?.permissionsStatus == .owner && owner?.allowsPrinting == true, "opened as the user it may not be printed; opened as the owner it may")
    check(words(made.file, "user word") == words(source) && words(source).count == 3 && words(source)[2].contains("Page 3"), "every page's words read back the same: \(words(made.file, "user word"))")
    check(extras(made.file, "user word") == extras(source), "its outline, title, turned page, link and form fields are all there: \(extras(made.file, "user word"))")

    // The lock's own reader
    check(readBack(made.file, as: plain, password: "user word") == "same" && readBack(made.file, as: plain, password: "owner word") == "same", "the lock's own reader decrypts every part back to what it was, with either password: \(readBack(made.file, as: plain, password: "user word"))")
    check(readBack(made.file, as: plain, password: "User word") == "does not open", "and opens nothing with a wrong one")

    // What is in the file
    let raw = made.file.flatMap { try? PDFLock.File($0) }, was = try? PDFLock.File(plain)
    let loose = (was?.numbers ?? []).filter { number in (try? was?.part(number)).map { $0.stream != nil && $0.value["Length"] == nil } ?? false }
    print("     (PDFKit on this Mac wrote \(loose.count) of that PDF's streams without saying how long it is, which the reader has to work out)")
    var sealed = 0, streams = 0, wrong = 0, starts: Set<[UInt8]> = []
    for number in was?.numbers ?? [] {
        guard let old = try? was?.part(number), let new = try? raw?.part(number) else { wrong += 1; continue }
        for (before, after) in zip(strings(in: old.value), strings(in: new.value)) {
            sealed += 1
            if after == before || after.count != 16 + (before.count / 16 + 1) * 16 { wrong += 1 }
            starts.insert(Array(after.prefix(16)))
        }
        if let before = old.stream, let after = new.stream, let data = try? raw?.data(of: new) {
            streams += 1
            if after.count != 16 + (before.count / 16 + 1) * 16 || new.value["Length"]?.whole != after.count { wrong += 1 }
            starts.insert(Array(data.prefix(16)))
        }
    }
    check(sealed >= 8 && streams >= 8 && wrong == 0, "every string (\(sealed)) and every stream (\(streams)) in it is encrypted, each as long as AES makes it")
    check(starts.count == sealed + streams, "and each starts from 16 bytes of chance of its own: \(starts.count) different starts")
    let marks = ["example.com", "(Start)", "Lovelace", "Quartz PDFContext"].map { Data($0.utf8) }
    check(marks.allSatisfy { before.range(of: $0) != nil } && marks.allSatisfy { bytes.range(of: $0) == nil }, "the link, an outline entry, a form field and the maker's name can be found in the plain file and not in the locked one")

    var facts = PDFLock.Value.null
    if case .pointer(let number, _)? = raw?.trailer["Encrypt"], let part = try? raw?.part(number) { facts = part.value }
    func length(_ key: String) -> Int { strings(in: facts[key] ?? .null).first?.count ?? 0 }
    check(facts["Filter"] == .name("Standard") && facts["V"]?.whole == 5 && facts["R"]?.whole == 6 && facts["Length"]?.whole == 256 && facts["CF"]?["StdCF"]?["CFM"] == .name("AESV3") && facts["StmF"] == .name("StdCF") && facts["StrF"] == .name("StdCF"), "its lock says what it is: the standard kind, V 5, R 6, AESV3, 256 bits")
    check(length("O") == 48 && length("U") == 48 && length("OE") == 32 && length("UE") == 32 && length("Perms") == 16 && facts["P"]?.whole == -2056 && facts["EncryptMetadata"] == .flag(true), "with both hashes, both wrapped keys, the limits twice over (P is \(facts["P"]?.whole ?? 0)), and the metadata encrypted too")
    check(raw?.trailer["ID"] != nil && raw?.trailer["ID"] == was?.trailer["ID"] && raw?.trailer["Size"]?.whole == (was?.trailer["Size"]?.whole ?? 0) + 1, "the file's own ID is left as it was, not encrypted")
    let catalog = raw.flatMap { file -> PDFLock.Value? in
        guard case .pointer(let number, _)? = file.trailer["Root"] else { return nil }
        return try? file.part(number).value
    }
    check(bytes.prefix(8) == Data("%PDF-1.7".utf8) && catalog?["Extensions"]?["ADBE"]?["ExtensionLevel"]?.whole == 8, "it is marked as PDF 1.7 with Adobe's eighth extension, where this lock belongs")

    second("opens it with either password and finds nothing wrong") { qpdfPasses(made.file, "user word") && qpdfPasses(made.file, "owner word") }
    second("does not open it with a wrong password") { !qpdfPasses(made.file, "user wor") }
    let said = qpdfLock(made.file, "user word")
    second("reads the lock as R = 6, AESv3, P = -2056, no printing, copying allowed") {
        said.contains("R = 6") && said.contains("P = -2056") && said.contains("file encryption method: AESv3") && said.contains("stream encryption method: AESv3") && said.contains("string encryption method: AESv3") && said.contains("print high resolution: not allowed") && said.contains("extract for any purpose: allowed")
    }
    let free = qpdfOpened(made.file, "user word")
    second("decrypts it to a PDF with the same words and the same outline, link and form") { opened(free)?.isEncrypted == false && words(free) == words(source) && extras(free) == extras(source) }

    // A PDF that is already of the newest kind keeps its version, and gets no note about extensions.
    let newest = file("lock-newest.pdf", assemble(page(saying: "Newest"), header: "%PDF-2.0\n"))
    let kept = lock(newest, "newest.pdf").file
    let head = kept.flatMap { try? Data(contentsOf: $0) }?.prefix(8)
    check(head == Data("%PDF-2.0".utf8) && words(kept, "user word") == ["Newest"] && readBack(kept, as: newest, password: "owner word") == "same", "a PDF 2.0 file stays PDF 2.0 when locked")
    second("finds nothing wrong with the PDF 2.0 file") { qpdfPasses(kept, "user word") }

    // A signature is the one string the standard leaves as it is.
    var parts = page(saying: "Signed")
    parts.append((6, latin("<< /Type /Sig /Filter /Adobe.PPKLite /ByteRange [ 0 10 20 30 ] /Contents <deadbeef00> /Reason (because) >>")))
    let signed = file("lock-signed.pdf", assemble(parts))
    let held = lock(signed, "signed.pdf").file.flatMap { try? PDFLock.File($0) }
    let signature = try? held?.part(6).value
    check(signature?["Contents"] == .string([0xDE, 0xAD, 0xBE, 0xEF, 0]) && strings(in: signature?["Reason"] ?? .null).first?.count == 32, "a signature's own bytes are left alone, as the standard says, while the strings beside them are encrypted")
    check(readBack(lock(signed, "signed.pdf").file, as: signed, password: "user word") == "same", "and they read back as they were")
    second("finds nothing wrong with the signed file") { qpdfPasses(lock(signed, "signed.pdf").file, "user word") }
}

// MARK: - Add Password

private func checkAddPassword() {
    let source = rich("lock-tool.pdf")
    let before = try? Data(contentsOf: source)

    // The plain copy PDFKit makes is kept aside by the check, to compare with afterwards.
    let aside = Fixture.folder.appendingPathComponent("lock-tool-aside.pdf"), seen = Held<[String]>()
    var tool = ProtectPDF(chance: { Steady(state: 9) })
    tool.meddle = { locked in
        let folder = locked.deletingLastPathComponent()
        seen.value = everything(in: folder)
        for name in everything(in: folder) where name.hasPrefix(".") { try? FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: aside) }
    }
    let made = go(tool, [source], ["password": "open sesame"])
    let file = made.made.first?.file
    check(made.made.first?.note == "Locked" && made.made.first?.failed == false && file?.lastPathComponent == "lock-tool.pdf" && everything(in: made.folder) == ["lock-tool.pdf"], "Add Password leaves one file, with the name of the one it was given: \(everything(in: made.folder))")
    check(seen.value == [".lock-tool not yet locked.pdf", "lock-tool.pdf"], "while it works, the plain copy is a hidden file in the same folder: \(seen.value ?? [])")
    check(opened(file)?.isLocked == true && opened(file, "open sesame") != nil && opened(file, "open sesam") == nil && words(file) != words(source), "the PDF is locked: PDFKit opens it with the password and not without")
    check(words(file, "open sesame") == words(source) && extras(file, "open sesame") == extras(source), "its words, outline, title, turned page, link and form fields are as they were: \(extras(file, "open sesame"))")
    check(opened(file, "open sesame")?.allowsPrinting == true && opened(file, "open sesame")?.allowsCopying == true, "printing and copying are allowed, as the switches start")
    check(readBack(file, as: aside, password: "open sesame") == "same", "the lock's own reader decrypts every part back to the plain copy: \(readBack(file, as: aside, password: "open sesame"))")
    second("opens it with the password, finds nothing wrong, and reads the lock as AES-256") {
        let said = qpdfLock(file, "open sesame")
        return qpdfPasses(file, "open sesame") && !qpdfPasses(file, "wrong") && said.contains("R = 6") && said.contains("file encryption method: AESv3") && said.contains("P = -4")
    }
    second("decrypts it to the same words, outline, link and form") {
        let free = qpdfOpened(file, "open sesame")
        return words(free) == words(source) && extras(free) == extras(source)
    }
    let again = go(tool, [source], ["password": "open sesame"]).made.first?.file
    check(sameParts(file, again), "given the same chance, the tool makes the same file twice, but for the ID that PDFKit gives each file it saves")
    let fresh = go(ProtectPDF(), [source], ["password": "open sesame"]).made.first?.file
    check(!sameParts(fresh, again) && fresh?.bytes == again?.bytes && words(fresh, "open sesame") == words(source), "left to itself, a different one each time")

    // Limits
    func rights(_ changes: [String: String]) -> String {
        var settings = ["password": "open"]
        settings.merge(changes) { $1 }
        let file = go(ProtectPDF(owner: { "the-owner" }), [source], settings).made.first?.file
        guard let user = opened(file, "open"), let owner = opened(file, "the-owner") else { return "not made" }
        let said = qpdfLock(file, "open")
        let other = qpdfIsHere ? " qpdf print \(said.contains("print low resolution: allowed")) copy \(said.contains("extract for any purpose: allowed")) user \(!said.contains("Supplied password is owner password"))" : ""
        return "print \(user.allowsPrinting) copy \(user.allowsCopying) change \(user.allowsDocumentChanges) user \(user.permissionsStatus == .user) owner \(owner.permissionsStatus == .owner && owner.allowsPrinting && owner.allowsCopying)" + other
    }
    func expected(_ printing: Bool, _ copying: Bool) -> String {
        "print \(printing) copy \(copying) change true user true owner true" + (qpdfIsHere ? " qpdf print \(printing) copy \(copying) user true" : "")
    }
    check(rights(["print": "no"]) == expected(false, true), "with printing off, the password opens it but printing is not allowed: \(rights(["print": "no"]))")
    check(rights(["copy": "no"]) == expected(true, false), "with copying off, copying is not allowed: \(rights(["copy": "no"]))")
    check(rights(["print": "no", "copy": "no"]) == expected(false, false), "both can be off at once, and the owner's hidden password lifts both")

    let hint = ProtectPDF().options.first?.hint ?? ""
    check(hint == "Keep it somewhere safe: nothing opens the PDF without it." && !hint.contains("older"), "the line under the password box no longer warns of a weak lock: \(hint)")
    check((try? Data(contentsOf: source)) == before, "Add Password leaves the original alone")
}

// MARK: - Kinds of PDF

private func checkSources() {
    /// How PDFKit saves a PDF with no lock: its version, how many tables, how many parts.
    func saved(_ url: URL, _ password: String? = nil) -> String {
        let place = Fixture.folder.appendingPathComponent("lock-saved.pdf")
        try? FileManager.default.removeItem(at: place)
        guard let document = opened(url, password), document.write(to: place, withOptions: [:]), let read = try? PDFLock.File(place) else { return "not read" }
        return "PDF \(read.version.major).\(read.version.minor), \(read.tables) table, \(read.numbers.count) parts\(read.isLocked ? ", locked" : "")"
    }
    func locks(_ url: URL, _ what: String, pages: Int) {
        let made = go(ProtectPDF(), [url], ["password": "open sesame"]).made.first
        let build = saved(url)
        check(build.contains(", 1 table,") && !build.contains("locked"), "PDFKit saves \(what) with one plain table: \(build)")
        check(made?.failed == false && words(made?.file, "open sesame") == words(url) && words(url).count == pages && !words(url).contains(""), "Add Password locks \(what), and all \(pages) pages read back the same \(made?.failed == true ? made?.note ?? "" : "")")
        second("finds nothing wrong with \(what) once locked") { qpdfPasses(made?.file, "open sesame") }
    }
    locks(Fixture.pdf("lock-one.pdf", pages: 1), "a PDF of one page", pages: 1)
    locks(Fixture.pdf("lock-many.pdf", pages: 300), "a PDF of 300 pages", pages: 300)
    locks(Fixture.pdf("lock-pictures.pdf", pages: 4, picture: true), "a PDF with a photograph on every page", pages: 4)
    locks(rich("lock-form.pdf"), "a PDF with an outline, a link and a form", pages: 3)
    locks(file("lock-packed-source.pdf", packedFile()), "a PDF 1.5 file with its parts packed in streams", pages: 1)
    locks(file("lock-newest-source.pdf", assemble(page(saying: "Newest"), header: "%PDF-2.0\n")), "a PDF 2.0 file", pages: 1)

    // One that had been locked the old way, and unlocked by Remove Password.
    let old = Fixture.pdf("lock-was-locked.pdf", pages: 3, password: "secret")
    let freed = go(UnlockPDF(), [old], ["password": "secret"]).made.first?.file
    check(opened(freed)?.isEncrypted == false, "(Remove Password unlocks a PDF with the old kind of lock)")
    if let freed { locks(freed, "a PDF that had been locked the old way", pages: 3) }

    let shut = go(ProtectPDF(), [old], ["password": "another"])
    check(shut.made.first?.failed == true && shut.made.first?.note == "lock-was-locked.pdf needs a password. Unlock it first." && everything(in: shut.folder).isEmpty, "a PDF that is locked is refused: \(shut.made.first?.note ?? "")")

    // One that opens freely but whose owner allows printing and nothing else.
    let bound = Fixture.pdf("lock-limited.pdf", pages: 2)
    let printing = PDFAccessPermissions.allowsLowQualityPrinting.rawValue | PDFAccessPermissions.allowsHighQualityPrinting.rawValue
    PDFDocument(url: bound)?.write(to: bound, withOptions: [.ownerPasswordOption: "the-owner", .accessPermissionsOption: printing])
    let kept = try? Data(contentsOf: bound)
    let refused = go(ProtectPDF(), [bound], ["password": "another"])
    check(opened(bound)?.isEncrypted == true && opened(bound)?.isLocked == false && saved(bound).contains("locked"), "(PDFKit saves a PDF with limits from its owner with those limits still on: \(saved(bound)))")
    check(refused.made.first?.failed == true && refused.made.first?.note == "lock-limited.pdf has limits set by its owner. Use Remove Password on it first, then add yours." && everything(in: refused.folder).isEmpty && (try? Data(contentsOf: bound)) == kept, "so a PDF with limits from its owner is refused, not stripped of them: \(refused.made.first?.note ?? "")")

    let broken = go(ProtectPDF(), [Fixture.text("lock-not.pdf", "hello")], ["password": "open"])
    check(broken.made.first?.failed == true && broken.made.first?.note.contains("is not a PDF") == true && everything(in: broken.folder).isEmpty, "a file that is no PDF is refused: \(broken.made.first?.note ?? "")")
}

// MARK: - Passwords with more than plain letters

private func checkOddPasswords() {
    let source = Fixture.pdf("lock-accents.pdf", pages: 2)
    let passwords = ["p\u{E4}ssword", "smile \u{1F600} two words", "  two  spaces ", "\u{DF} \u{20AC} \u{5BC6}\u{7801}", "\u{43F}\u{430}\u{440}\u{43E}\u{43B}\u{44C} \u{439}", "\u{D55C}\u{AD6D}\u{C5B4}", "\u{1F1E9}\u{1F1EA} \u{1F44D}\u{1F3FD}", "Stra\u{DF}e \u{E0} la \u{F1}"]
    var locked = 0, kit = 0, own = 0, other = 0, wrong = 0
    for password in passwords {
        let made = go(ProtectPDF(), [source], ["password": password]).made.first
        guard let file = made?.file, opened(file)?.isLocked == true else { continue }
        locked += 1
        if words(file, password) == words(source) { kit += 1 }
        if let read = try? PDFLock.File(file), let prepared = try? PDFLock.prepared(password), read.open(with: prepared) != nil { own += 1 }
        if qpdfPasses(file, password) { other += 1 }
        if opened(file, password + "x") != nil || opened(file, String(password.dropLast())) != nil { wrong += 1 }
    }
    check(locked == passwords.count && kit == locked, "Add Password takes passwords with accents, emoji, spaces and other alphabets, and PDFKit opens every one as typed: \(kit) of \(passwords.count)")
    check(own == passwords.count && wrong == 0, "the lock's own reader opens each with the password as the standard spells it, and none opens with a password one character out")
    second("opens every one with the password as typed") { other == passwords.count }

    // A password longer than a PDF takes is cut to its first 127 bytes, by every reader alike.
    let long = String(repeating: "\u{E9}t\u{E9} 12 ", count: 20)
    let lengthy = go(ProtectPDF(), [source], ["password": long]).made.first?.file
    check(long.utf8.count == 180 && words(lengthy, long) == words(source) && opened(lengthy, String(long.prefix(60))) == nil, "a password of 180 bytes works")
    second("opens that one with the whole password, and with its first 127 bytes, which is all a PDF keeps") { qpdfPasses(lengthy, long) && qpdfPasses(lengthy, String(long.prefix(105))) }

    // Typed with the accent apart from its letter, it is the same password.
    let apart = go(ProtectPDF(), [source], ["password": "pa\u{308}ssword"]).made.first?.file
    check(words(apart, "p\u{E4}ssword") == words(source), "a password typed with its accent apart opens with it typed the usual way")
    second("opens that one with the usual spelling too") { qpdfPasses(apart, "p\u{E4}ssword") }

    // With a limit, the owner's password cannot be a second spelling of the user's.
    let limited = go(ProtectPDF(), [source], ["password": "p\u{E4}ssword", "copy": "no"])
    check(limited.made.first?.failed == true && limited.made.first?.note == "With printing or copying switched off, a PDF password cannot hold \"\u{E4}\", which the Mac's own reader reads in its own way. Allow both, or use plain letters, digits and signs." && everything(in: limited.folder).isEmpty, "with copying off, a password with an accent is refused, and why is said: \(limited.made.first?.note ?? "")")
    let plainer = go(ProtectPDF(), [source], ["password": "\u{DF} \u{20AC} \u{5BC6}\u{7801}", "print": "no"]).made.first?.file
    check(opened(plainer, "\u{DF} \u{20AC} \u{5BC6}\u{7801}")?.allowsPrinting == false && opened(plainer, "\u{DF} \u{20AC} \u{5BC6}\u{7801}")?.permissionsStatus == .user, "one that every reader spells alike works with printing off, and the limit holds")
    second("opens that one too, as its user") { qpdfPasses(plainer, "\u{DF} \u{20AC} \u{5BC6}\u{7801}") && !qpdfLock(plainer, "\u{DF} \u{20AC} \u{5BC6}\u{7801}").contains("owner password") }

    // Characters that readers do not agree on are refused before anything is written.
    func refusal(_ password: String) -> String {
        let made = go(ProtectPDF(), [source], ["password": password])
        return made.made.first?.failed == true && everything(in: made.folder).isEmpty ? made.made.first?.note ?? "" : "locked"
    }
    check(refusal("I \u{2764}\u{FE0F} PDF") == "A PDF password cannot hold \"\u{2764}\u{FE0F}\", which PDF readers do not all read alike. Use plain letters, digits and signs.", "an emoji that is two characters in one is refused: \(refusal("I \u{2764}\u{FE0F} PDF"))")
    check(refusal("half \u{BD}").contains("cannot hold \"\u{BD}\"") && refusal("a\u{A0}b").contains("cannot hold that kind of space") && refusal("of\u{FB01}ce").contains("cannot hold \"\u{FB01}\""), "so are a half sign, a joined fi and a space that is not the plain one: \(refusal("a\u{A0}b"))")
    check(refusal("a\tb").contains("such as a tab") && refusal("") == "Type a password first." && refusal("\u{AD}").contains("nothing in it"), "and a tab, no password, and a password of nothing that shows")

    // Remove Password opens what Add Password locked.
    let round = rich("lock-round.pdf")
    for password in ["plain words", "p\u{E4}ssword", "smile \u{1F600} two words"] {
        let file = go(ProtectPDF(), [round], ["password": password]).made.first?.file
        let freed = file.map { go(UnlockPDF(), [$0], ["password": password]).made.first }
        check(freed??.note == "Unlocked" && opened(freed??.file)?.isEncrypted == false && words(freed??.file) == words(round) && extras(freed??.file) == extras(round), "Remove Password opens a PDF locked with \"\(password)\" and gives back its words, outline, link and form")
    }
    let joined = go(ProtectPDF(), [source], ["password": "p\u{E4}ssword"]).made.first?.file
    let pasted = joined.map { go(UnlockPDF(), [$0], ["password": "pa\u{308}ssword"]).made.first }
    check(pasted??.note == "Unlocked" && words(pasted??.file) == words(source), "and takes the password with its accent typed apart")
    let nope = joined.map { go(UnlockPDF(), [$0], ["password": "password"]) }
    check(nope?.made.first?.failed == true && nope?.made.first?.note == "That is not the password for lock-accents.pdf." && nope.map { everything(in: $0.folder).isEmpty } == true, "a wrong password is refused: \(nope?.made.first?.note ?? "")")
    let bound = go(ProtectPDF(owner: { "the-owner" }), [source], ["password": "open", "print": "no", "copy": "no"]).made.first?.file
    let lifted = bound.map { go(UnlockPDF(), [$0], ["password": "open"]).made.first?.file }
    check(opened(lifted ?? nil)?.isEncrypted == false && opened(lifted ?? nil)?.allowsPrinting == true && words(lifted ?? nil) == words(source), "unlocking a PDF locked with limits lifts them")
}

// MARK: - Nothing left behind

private func checkTidiness() {
    let source = Fixture.pdf("lock-tidy.pdf", pages: 3)
    let before = try? Data(contentsOf: source)

    // A lock that turns out wrong must not be kept. The check spoils the file before the tool proves it.
    func spoiled(_ how: @escaping (URL) -> Void) -> String {
        var tool = ProtectPDF()
        tool.meddle = how
        let made = go(tool, [source], ["password": "open"])
        return "\(made.made.first?.failed == true ? made.made.first?.note ?? "" : "kept") \(everything(in: made.folder))"
    }
    let refusal = "lock-tidy.pdf could not be locked with that password. []"
    check(spoiled { try? Data("not a PDF any more".utf8).write(to: $0) } == refusal, "A locked file that cannot be opened is removed, and the tool says so: \(spoiled { try? Data("not a PDF any more".utf8).write(to: $0) })")
    check(spoiled { try? FileManager.default.removeItem(at: $0); try? FileManager.default.copyItem(at: source, to: $0) } == refusal, "so is one that turns out not to be locked")
    check(spoiled { place in
        var chance = Steady(state: 3)
        try? FileManager.default.removeItem(at: place)
        try? PDFLock.lock(Fixture.pdf("lock-tidy-other.pdf", pages: 3), to: place, user: Array("other".utf8), owner: Array("other".utf8), using: &chance)
    } == refusal, "one that the password does not open")
    check(spoiled { place in
        var chance = Steady(state: 3)
        try? FileManager.default.removeItem(at: place)
        try? PDFLock.lock(Fixture.pdf("lock-tidy-short.pdf", pages: 2), to: place, user: Array("open".utf8), owner: Array("open".utf8), using: &chance)
    } == refusal, "and one with a page missing")
    check(spoiled { place in
        var chance = Steady(state: 3)
        try? FileManager.default.removeItem(at: place)
        try? PDFLock.lock(savedPlain(source, "lock-tidy-plain.pdf"), to: place, user: Array("open".utf8), owner: Array("another".utf8), printing: false, using: &chance)
    } == refusal, "and one whose limits are not the ones asked for")

    // The bar moves all the way, never backwards. PDFKit says nothing while it saves a PDF as it is,
    // so the first half of the bar is the plain copy being saved, and passes in one step.
    var reports: [Double] = []
    let folder = scratch.appendingPathComponent("out/lock-bar", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let tool = ProtectPDF()
    let job = Job(inputs: [source], settings: Settings(for: tool.options, ["password": "open"]), folder: folder, report: { fraction, _ in reports.append(fraction) })
    _ = try? tool.make(source, job)
    check(reports.count > 6 && reports == reports.sorted() && reports.contains { $0 > 0.5 && $0 < 1 } && reports.last == 1, "The bar moves through the locking to the end, never backwards: \(reports.map { String(format: "%.2f", $0) }.joined(separator: " "))")

    // Stopped at any point, nothing is left: not the locked file, not the plain copy. A job reports
    // once as it starts a file, and then the tool reports as above, so every one of these stops comes
    // while the tool is at work.
    var left: [String] = [], stopped = 0
    for count in 1...reports.count + 1 {
        let made = go(ProtectPDF(), [source], ["password": "open"], stopAfter: count)
        if made.stopped { stopped += 1 }
        left += everything(in: made.folder)
    }
    check(stopped == reports.count + 1 && left.isEmpty, "stopped after each report of progress in turn, \(stopped) times, it leaves nothing behind, hidden or not: \(left)")
    check((try? Data(contentsOf: source)) == before, "and the original is as it was")
}

// MARK: - Several at once

private func checkManyAtOnce() {
    let sources = (1...12).map { Fixture.pdf("lock-dozen-\($0).pdf", pages: $0, picture: $0 % 4 == 0) { page in "Dozen page \(page + 1)" } }
    let tool = ProtectPDF(owner: { "the-owner" }, chance: { Steady(state: 11) })
    let settings = ["password": "open sesame", "copy": "no"]
    let started = Date()
    let together = go(tool, sources, settings)
    let took = Date().timeIntervalSince(started)
    var alike = 0, sizes: [String] = []
    for (index, source) in sources.enumerated() {
        let alone = go(tool, [source], settings).made.first?.file
        let made = together.made.count == 12 ? together.made[index] : nil
        guard let file = made?.file, made?.source == source else { continue }
        let same = sameParts(file, alone) && words(file, "open sesame") == words(source) && words(source).count == index + 1 && opened(file, "open sesame")?.allowsCopying == false
        if same { alike += 1 }
        sizes.append(Bytes.text(file.bytes))
    }
    check(together.made.count == 12 && together.made.allSatisfy { !$0.failed && $0.note == "Locked" } && everything(in: together.folder).count == 12, "Add Password locks a dozen PDFs at once, and leaves a dozen files")
    check(alike == 12, "each is, part for part and byte for byte, the file made when it is locked alone, and reads back its own pages: \(alike) of 12")
    print("     a dozen at once took \(String(format: "%.2f", took)) s: \(sizes.joined(separator: ", "))")
    second("finds nothing wrong with any of the dozen") { together.made.allSatisfy { qpdfPasses($0.file, "open sesame") } }
}
