import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

func checkPDF() {
    section("PDF")
    checkShelf(PDFShelf.tools, .pdf)

    // Merge PDFs
    do {
        let first = Fixture.pdf("merge-a.pdf", pages: 2), second = Fixture.pdf("merge-b.pdf", pages: 3) { "Second \($0 + 1)" }
        let made = run(MergePDF(), [first, second])
        let merged = made.first?.file.flatMap { PDFDocument(url: $0) }
        check(merged?.pageCount == 5, "Merge PDFs joins 2 and 3 pages into 5")
        check(merged?.page(at: 0)?.string?.contains("Page 1") == true && merged?.page(at: 2)?.string?.contains("Second 1") == true, "the pages are in the order given")
        let locked = Fixture.pdf("merge-locked.pdf", pages: 1, password: "secret")
        let refused = run(MergePDF(), [first, locked])
        check(refused.first?.failed == true && refused.first?.note.contains("password") == true, "a locked PDF is refused with a plain reason")
    }

    // What the tools say about themselves
    do {
        let tools = PDFShelf.tools.compactMap { $0 as? FileTool }
        check(tools.count == 9 && tools.allSatisfy { $0.info.summary.count <= 60 && !$0.verb.isEmpty && $0.doing != "Working" }, "every PDF tool has a short summary, a word for its button and a word for while it works")
        check(tools.allSatisfy { $0.accepts == ($0.info.id == "images-to-pdf" ? [.image] : [.pdf]) } && ImagesToPDF().together && ImagesToPDF().least == 1, "Images to PDF takes pictures, one or more, all into one result; the rest take PDFs")
        let short = tools.allSatisfy { tool in
            tool.options.allSatisfy { option in
                if case .pick(let choices) = option.kind { return choices.count <= 3 && choices.allSatisfy { !$0.1.contains(" ") && $0.1.count <= 8 } }
                return true
            }
        }
        check(short && tools.allSatisfy { $0.options.count <= 4 && Set($0.options.map(\.key)).count == $0.options.count }, "no tool has more than four options, and every choice is one short word")
        func offered(_ how: String) -> [String] {
            let settings = Settings(for: SplitPDF().options, ["how": how])
            return SplitPDF().options.filter { $0.when?(settings) ?? true }.map(\.key)
        }
        check(offered("pages") == ["how"] && offered("groups") == ["how", "count"] && offered("ranges") == ["how", "ranges"], "Split PDF shows only the options that apply")
    }

    checkPageRanges()
    checkSplitPDF()
    checkExtractPages()
    checkCompressPDF()
    checkPDFToImages()
    checkImagesToPDF()
    checkProtectPDF()
    checkUnlockPDF()
    checkRotatePDF()
}

// MARK: - What the checks below share

private final class Held<Value>: @unchecked Sendable {
    var value: Value?
}

/// Runs a tool the way the app does: away from the main thread.
private func go(_ tool: FileTool, _ inputs: [URL], _ changes: [String: String] = [:]) -> [Output] {
    let held = Held<[Output]>(), done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        held.value = Thread.isMainThread ? [] : run(tool, inputs, changes)
        done.signal()
    }
    done.wait()
    return held.value ?? []
}

private var watches = 0

/// Runs a tool with a job that is watched: every progress report is kept, and the job is stopped once
/// `stopAfter` reports have come in. `made` is nil when the tool threw; `error` says what.
private func watched(
    _ tool: FileTool, _ inputs: [URL], _ changes: [String: String] = [:], stopAfter: Int? = nil
) -> (made: [Output]?, error: Error?, reports: [Double], folder: URL) {
    watches += 1
    let folder = scratch.appendingPathComponent("out/watched-\(tool.info.id)-\(watches)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var reports: [Double] = []
    let job = Job(
        inputs: inputs, settings: Settings(for: tool.options, changes), folder: folder,
        report: { fraction, _ in reports.append(fraction) },
        stopped: { stopAfter.map { reports.count >= $0 } ?? false }
    )
    do {
        let made = try tool.run(job)
        return (made, nil, reports, folder)
    } catch {
        return (nil, error, reports, folder)
    }
}

/// The names of what is in a folder, in the order Finder would show them.
private func listing(_ folder: URL?) -> [String] {
    guard let folder else { return [] }
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

/// Remembers files as they are, and what lies beside them, to prove later that a tool left them alone.
private struct Kept {
    private let files: [(URL, Data?)]
    private let beside: [String]

    init(_ urls: [URL]) {
        files = urls.map { ($0, try? Data(contentsOf: $0)) }
        beside = listing(Fixture.folder)
    }

    var same: Bool {
        files.allSatisfy { $0.1 != nil && (try? Data(contentsOf: $0.0)) == $0.1 } && listing(Fixture.folder) == beside
    }
}

/// The words on each page of a PDF.
private func words(_ url: URL?, password: String? = nil) -> [String] {
    guard let url, let document = PDFDocument(url: url) else { return [] }
    if let password { document.unlock(withPassword: password) }
    return (0..<document.pageCount).map { document.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
}

private func turns(_ url: URL?, password: String? = nil) -> [Int] {
    guard let url, let document = PDFDocument(url: url) else { return [] }
    if let password { document.unlock(withPassword: password) }
    return (0..<document.pageCount).map { document.page(at: $0)?.rotation ?? -1 }
}

private func pageSizes(_ url: URL?) -> [String] {
    guard let url, let document = PDFDocument(url: url) else { return [] }
    return (0..<document.pageCount).map { index -> String in
        let box = document.page(at: index)?.bounds(for: .mediaBox) ?? .zero
        return "\(Int(box.width.rounded()))x\(Int(box.height.rounded()))"
    }
}

/// A picture held as plain numbers: red, green, blue and a spare for each dot, top row first.
private struct Bitmap {
    let width: Int, height: Int
    var bytes: [UInt8]

    func at(_ x: Int, _ y: Int) -> [Int] {
        let index = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        return [Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2])]
    }

    func isWhite(_ x: Int, _ y: Int) -> Bool { at(x, y).allSatisfy { $0 >= 250 } }

    /// The box round everything that is not white, counted from the top left.
    var ink: (left: Int, top: Int, right: Int, bottom: Int)? {
        var left = Int.max, top = Int.max, right = -1, bottom = -1
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                if bytes[index] < 200 || bytes[index + 1] < 200 || bytes[index + 2] < 200 {
                    left = min(left, x); top = min(top, y); right = max(right, x); bottom = max(bottom, y)
                }
            }
        }
        return right < 0 ? nil : (left, top, right, bottom)
    }

    /// How far apart two pictures of the same size are: 0 when alike, 255 when as different as can be.
    func distance(to other: Bitmap?) -> Double {
        guard let other, other.width == width, other.height == height, !bytes.isEmpty else { return 255 }
        var total = 0
        for index in 0..<bytes.count where index % 4 != 3 { total += abs(Int(bytes[index]) - Int(other.bytes[index])) }
        return Double(total) / Double(width * height * 3)
    }
}

private func canvas(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> Bitmap? {
    guard width > 0, height > 0 else { return nil }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
        guard let context = CGContext(
            data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return false }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return true
    }
    return drawn ? Bitmap(width: width, height: height, bytes: bytes) : nil
}

/// A page of a PDF as it is shown, drawn by CoreGraphics on its own (not by the tools, and not by PDFKit).
private func shown(_ url: URL?, page number: Int = 1, dots: CGFloat = 72, password: String? = nil) -> Bitmap? {
    guard let url, let document = CGPDFDocument(url as CFURL) else { return nil }
    if let password { document.unlockWithPassword(password) }
    guard let page = document.page(at: number) else { return nil }
    let box = page.getBoxRect(.cropBox), sideways = page.rotationAngle % 180 != 0
    let size = CGSize(width: sideways ? box.height : box.width, height: sideways ? box.width : box.height)
    return canvas(Int((size.width * dots / 72).rounded()), Int((size.height * dots / 72).rounded())) { context in
        context.scaleBy(x: dots / 72, y: dots / 72)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
        context.drawPDFPage(page)
    }
}

/// A picture file as it is shown, the right way up, at its own size or squeezed to another.
private func bitmap(_ url: URL?, width: Int? = nil, height: Int? = nil) -> Bitmap? {
    guard let url, let image = try? Picture.load(url) else { return nil }
    let width = width ?? image.width, height = height ?? image.height
    return canvas(width, height) { context in
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
}

/// The pictures held inside a PDF: their size in dots, how they are packed, and the bytes they take.
private func inside(_ url: URL?) -> [(width: Int, height: Int, packing: String, bytes: Int)] {
    guard let url, let document = CGPDFDocument(url as CFURL), document.numberOfPages > 0 else { return [] }
    var found: [(width: Int, height: Int, packing: String, bytes: Int)] = []
    func look(_ resources: CGPDFDictionaryRef, depth: Int) {
        var things: CGPDFDictionaryRef?
        guard depth < 6, CGPDFDictionaryGetDictionary(resources, "XObject", &things), let things else { return }
        CGPDFDictionaryApplyBlock(things, { _, object, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let facts = CGPDFStreamGetDictionary(stream) else { return true }
            var name: UnsafePointer<CChar>?
            let kind = CGPDFDictionaryGetName(facts, "Subtype", &name) ? String(cString: name!) : ""
            if kind == "Image" {
                var width: CGPDFInteger = 0, height: CGPDFInteger = 0, length: CGPDFInteger = 0
                CGPDFDictionaryGetInteger(facts, "Width", &width)
                CGPDFDictionaryGetInteger(facts, "Height", &height)
                CGPDFDictionaryGetInteger(facts, "Length", &length)
                var packing: UnsafePointer<CChar>?
                let packed = CGPDFDictionaryGetName(facts, "Filter", &packing) ? String(cString: packing!) : "?"
                found.append((width, height, packed, length))
            } else if kind == "Form" {
                var inner: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(facts, "Resources", &inner), let inner { look(inner, depth: depth + 1) }
            }
            return true
        }, nil)
    }
    for number in 1...document.numberOfPages {
        var resources: CGPDFDictionaryRef?
        if let facts = document.page(at: number)?.dictionary, CGPDFDictionaryGetDictionary(facts, "Resources", &resources), let resources {
            look(resources, depth: 0)
        }
    }
    return found
}

/// A drawing in a few flat colours with hard edges, the kind a JPEG would smudge. `clear` leaves the
/// background see-through. `dots` is the dots per inch the file says it has.
private func drawing(_ name: String, width: Int = 800, height: Int = 600, clear: Bool = false, dots: Int? = nil) -> URL {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let w = CGFloat(width), h = CGFloat(height)
    if !clear {
        context.setFillColor(CGColor(srgbRed: 0.93, green: 0.9, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    }
    context.setFillColor(CGColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: w * 0.3, y: h * 0.3, width: w * 0.4, height: h * 0.4))
    context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.7, alpha: 1))
    context.fillEllipse(in: CGRect(x: w * 0.4, y: h * 0.35, width: w * 0.2, height: h * 0.3))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    for line in 0..<12 { context.fill(CGRect(x: w * 0.1, y: h * 0.1 + CGFloat(line) * 6, width: w * 0.8, height: 2)) }
    let url = Fixture.folder.appendingPathComponent(name)
    var properties: [CFString: Any] = [:]
    if let dots { properties = [kCGImagePropertyDPIWidth: dots, kCGImagePropertyDPIHeight: dots] }
    try? Picture.save(context.makeImage()!, to: url, as: .png, properties: properties)
    return url
}

/// A PDF with a photograph covering the whole of each US Letter page, kept exactly (not as JPEG).
private func scan(_ name: String, pages: Int = 2) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    let image = Fixture.drawing(width: 2550, height: 3300)
    for _ in 0..<pages {
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

/// A PDF of one yellow page with a round photograph on it, see-through at its corners.
private func porthole(_ name: String) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    context.setFillColor(CGColor(srgbRed: 1, green: 0.85, blue: 0.1, alpha: 1))
    context.fill(box)
    context.draw(Fixture.drawing(width: 2000, height: 1500, alpha: true), in: CGRect(x: 56, y: 300, width: 500, height: 375))
    context.endPDFPage()
    context.closePDF()
    return url
}

/// A PDF of three pages with a title, an outline of two entries (to pages 1 and 3), a link on its first
/// page, and its second page turned on its side. `picture` puts a photograph on every page.
private func book(_ name: String, picture: Bool = false) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: "Check Title"] as CFDictionary)!
    let image = picture ? Fixture.drawing(width: 1200, height: 900) : nil
    for page in 0..<3 {
        context.beginPDFPage(nil)
        if let image { context.draw(image, in: CGRect(x: 56, y: 100, width: 500, height: 375)) }
        context.fill(CGRect(x: 80, y: 600, width: 60 + 40 * CGFloat(page), height: 60))
        context.endPDFPage()
    }
    CGPDFContextSetOutline(context, [kCGPDFOutlineChildren: [
        [kCGPDFOutlineTitle: "Start", kCGPDFOutlineDestination: 1] as [CFString: Any],
        [kCGPDFOutlineTitle: "End", kCGPDFOutlineDestination: 3] as [CFString: Any],
    ]] as CFDictionary)
    context.closePDF()
    if let document = PDFDocument(url: url) {
        document.page(at: 1)?.rotation = 90
        let link = PDFAnnotation(bounds: CGRect(x: 80, y: 600, width: 60, height: 60), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com/")
        document.page(at: 0)?.addAnnotation(link)
        document.write(to: url)
    }
    return url
}

/// A PDF of three pages that opens with no password, but whose owner allows printing and nothing else.
private func limited(_ name: String, picture: Bool = false) -> URL {
    let url = Fixture.pdf(name, pages: 3, picture: picture)
    let printing = PDFAccessPermissions.allowsLowQualityPrinting.rawValue | PDFAccessPermissions.allowsHighQualityPrinting.rawValue
    PDFDocument(url: url)?.write(to: url, withOptions: [.ownerPasswordOption: "the-owner", .accessPermissionsOption: printing])
    return url
}

/// Whether a PDF opens with no password and still carries its owner's limits.
private func isLimited(_ url: URL?) -> Bool {
    guard let url, let document = PDFDocument(url: url) else { return false }
    return document.isEncrypted && !document.isLocked && !document.allowsCopying && !document.allowsDocumentAssembly
}

/// What a PDF carries besides its pages: its outline as "label>page" for each entry, its title, the turn
/// of each page, and where the links on its first page lead.
private func extras(_ url: URL?, password: String? = nil) -> String {
    guard let url, let document = PDFDocument(url: url) else { return "cannot be opened" }
    if let password { document.unlock(withPassword: password) }
    let links = document.page(at: 0)?.annotations.compactMap { $0.url?.absoluteString } ?? []
    return "\(outline(url, password: password)) \(title(url, password: password)) \(turns(url, password: password)) \(links)"
}

private let bookExtras = #"["Start>1", "End>3"] Check Title [0, 90, 0] ["https://example.com/"]"#

/// The outline of a PDF as "label>page" for each entry, with pages counted from 1.
private func outline(_ url: URL?, password: String? = nil) -> [String] {
    guard let url, let document = PDFDocument(url: url) else { return [] }
    if let password { document.unlock(withPassword: password) }
    guard let root = document.outlineRoot else { return [] }
    return (0..<root.numberOfChildren).compactMap { root.child(at: $0) }.map { entry -> String in
        let page = entry.destination?.page.map { document.index(for: $0) + 1 } ?? 0
        return "\(entry.label ?? "")>\(page)"
    }
}

private func title(_ url: URL?, password: String? = nil) -> String {
    guard let url, let document = PDFDocument(url: url) else { return "" }
    if let password { document.unlock(withPassword: password) }
    return document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? ""
}

/// Random numbers that are the same every time, for checking what is made by chance.
private struct Steady: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 11 | state << 53
    }
}

// MARK: - Page ranges

private func checkPageRanges() {
    func pages(_ text: String, of count: Int = 9) -> String {
        do { return try PageRanges.pages(text, of: count).map(String.init).joined(separator: " ") } catch { return error.localizedDescription }
    }
    check(pages("1-3, 5, 8-") == "1 2 3 5 8 9", "Page ranges reads \"1-3, 5, 8-\" of 9 pages as 1 2 3 5 8 9")
    check(pages("1-3,5,8-") == "1 2 3 5 8 9" && pages("  1 - 3 ,5 , 8 -  ") == "1 2 3 5 8 9", "spaces are optional and may go anywhere")
    check(pages("8-") == "8 9" && pages("-3") == "1 2 3" && pages("9-") == "9", "\"8-\" runs to the end and \"-3\" starts at the first page")
    check(pages("7, 2, 4-5, 2") == "7 2 4 5 2", "pages come back in the order typed, repeats included")
    check(pages("5-3") == "5 4 3" && pages("3-1, 2", of: 3) == "3 2 1 2", "a range typed backwards counts backwards")
    check(pages("1–3; 5\n7 8") == "1 2 3 5 7 8" && pages("１-３、９") == "1 2 3 9", "long dashes, semicolons, new lines, bare spaces and wide digits are understood")
    check((try? PageRanges.parts("1-3, 4-8, 9-", of: 9)) == [[1, 2, 3], [4, 5, 6, 7, 8], [9]], "each range typed is kept apart from the next")
    check(pages("12") == "Page 12 is past the end; this PDF has 9 pages." && pages("7-12") == "Page 12 is past the end; this PDF has 9 pages.", "a page past the end is refused: \(pages("12"))")
    check(pages("2", of: 1) == "Page 2 is past the end; this PDF has 1 page." && pages("3-", of: 2).contains("Page 3 is past the end"), "one page is called \"1 page\", and an open range must start inside the PDF")
    check(pages("0") == "Pages count from 1, so there is no page 0." && pages("3-0").contains("no page 0"), "page 0 is refused: \(pages("0"))")
    check(pages("99999999999999999999999").hasPrefix("Page 99999999999999999999999 is past the end"), "a number too long to hold is past the end, not a crash")
    let wrong = ["abc", "1-2-3", "1--3", "-", "1.5", "2 to 4", "3-x"]
    check(wrong.allSatisfy { pages($0).contains("is not a page or a range of pages") }, "what is not a page is refused in plain words: \(pages("abc"))")
    check(pages("") == pages(" , ,") && pages("").hasPrefix("No pages were typed."), "nothing typed is refused: \(pages(""))")
}

// MARK: - Split PDF

private func checkSplitPDF() {
    let five = Fixture.pdf("split.pdf", pages: 5), twelve = Fixture.pdf("split-long.pdf", pages: 12)
    let locked = Fixture.pdf("split-locked.pdf", pages: 2, password: "secret"), broken = Fixture.text("split-not.pdf", "hello")
    let kept = Kept([five, twelve, locked, broken])

    func pieces(_ made: [Output]) -> [[String]] {
        guard let folder = made.first?.file, made.first?.failed == false else { return [] }
        return listing(folder).map { words(folder.appendingPathComponent($0)) }
    }

    let single = go(SplitPDF(), [five])
    check(single.count == 1 && single[0].file?.isFolder == true && single[0].note == "5 files", "Split PDF makes a folder for the PDF and notes \"5 files\"")
    check(listing(single.first?.file) == (1...5).map { "split \($0).pdf" }, "the files are named after the PDF and numbered: \(listing(single.first?.file).prefix(2).joined(separator: ", "))")
    check(pieces(single) == (1...5).map { ["Page \($0)"] }, "every page is a PDF of its own, in order")
    check(single.first?.file?.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "out", "the folder is made in the place the job gives")

    let long = go(SplitPDF(), [twelve])
    check(listing(long.first?.file).first == "split-long 01.pdf" && listing(long.first?.file).last == "split-long 12.pdf", "with 12 files the numbers are padded: \(listing(long.first?.file).first ?? "")")
    check(pieces(long) == (1...12).map { ["Page \($0)"] } && listing(long.first?.file) == listing(long.first?.file).sorted(), "sorted by name they are in page order")

    let pairs = go(SplitPDF(), [five], ["how": "groups", "count": "2"])
    check(pieces(pairs) == [["Page 1", "Page 2"], ["Page 3", "Page 4"], ["Page 5"]] && pairs.first?.note == "3 files", "every 2 pages gives files of 2, 2 and 1 pages")
    let whole = go(SplitPDF(), [five], ["how": "groups", "count": "50"])
    check(pieces(whole) == [(1...5).map { "Page \($0)" }] && whole.first?.note == "1 file", "groups larger than the PDF give one file, noted as \"1 file\"")

    let ranges = go(SplitPDF(), [five], ["how": "ranges", "ranges": "1-2, 4-, 3"])
    check(pieces(ranges) == [["Page 1", "Page 2"], ["Page 4", "Page 5"], ["Page 3"]], "by ranges, each range typed is a PDF of its own")

    let empty = watched(SplitPDF(), [five], ["how": "ranges"])
    check(empty.made?.first?.failed == true && empty.made?.first?.note.hasPrefix("Type the ranges") == true, "no ranges typed is refused: \(empty.made?.first?.note ?? "")")
    let past = watched(SplitPDF(), [five], ["how": "ranges", "ranges": "1-9"])
    check(past.made?.first?.note == "Page 9 is past the end; this PDF has 5 pages." && listing(past.folder).isEmpty && listing(empty.folder).isEmpty, "a range past the end is refused and no folder is left")

    let mixed = go(SplitPDF(), [locked, broken, five])
    check(mixed.count == 3 && mixed[0].failed && mixed[0].note == "split-locked.pdf needs a password. Unlock it first.", "a locked PDF is refused: \(mixed.first?.note ?? "")")
    check(mixed.count == 3 && mixed[1].failed && mixed[1].note.contains("is not a PDF") && !mixed[2].failed, "a file that is no PDF fails by itself and the rest carry on")

    let halted = watched(SplitPDF(), [twelve], stopAfter: 4)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")
    check(kept.same, "Split PDF leaves the originals alone")
}

// MARK: - Extract Pages

private func checkExtractPages() {
    let five = Fixture.pdf("extract.pdf", pages: 5), locked = Fixture.pdf("extract-locked.pdf", pages: 3, password: "secret")
    let bound = limited("extract-limited.pdf")
    let kept = Kept([five, locked, bound])

    let some = go(ExtractPages(), [five], ["pages": "3, 1-2"])
    check(words(some.first?.file) == ["Page 3", "Page 1", "Page 2"] && some.first?.note == "3 pages", "Extract Pages makes one PDF of the pages typed, in the order typed")
    check(some.first?.file?.lastPathComponent == "extract.pdf", "it keeps the PDF's name")
    let twice = go(ExtractPages(), [five], ["pages": "5, 5"])
    check(words(twice.first?.file) == ["Page 5", "Page 5"], "a page typed twice is put in twice")
    let one = go(ExtractPages(), [five], ["pages": "4"])
    check(words(one.first?.file) == ["Page 4"] && one.first?.note == "1 page", "one page is noted as \"1 page\"")

    let without = go(ExtractPages(), [five], ["pages": "2-4", "remove": "yes"])
    check(words(without.first?.file) == ["Page 1", "Page 5"] && without.first?.note == "2 pages", "\"Remove these instead\" keeps every page but those")
    let none = watched(ExtractPages(), [five], ["pages": "1-", "remove": "yes"])
    check(none.made?.first?.failed == true && none.made?.first?.note.contains("remove every page") == true && listing(none.folder).isEmpty, "removing every page is refused: \(none.made?.first?.note ?? "")")

    let empty = go(ExtractPages(), [five], ["pages": "  "])
    check(empty.first?.failed == true && empty.first?.note == "Type the pages first, such as 1-3, 7.", "no pages typed is refused: \(empty.first?.note ?? "")")
    let past = go(ExtractPages(), [five], ["pages": "2, 7"])
    check(past.first?.failed == true && past.first?.note == "Page 7 is past the end; this PDF has 5 pages.", "a page past the end is refused: \(past.first?.note ?? "")")
    let shut = go(ExtractPages(), [locked], ["pages": "1"])
    check(shut.first?.failed == true && shut.first?.note == "extract-locked.pdf needs a password. Unlock it first.", "a locked PDF is refused: \(shut.first?.note ?? "")")
    let loose = go(ExtractPages(), [bound], ["pages": "3, 1"])
    check(isLimited(bound) && words(loose.first?.file) == ["Page 3", "Page 1"], "pages can be taken from a PDF whose owner limits it (the new PDF carries the limits: \(isLimited(loose.first?.file)))")
    check(kept.same, "Extract Pages leaves the originals alone")
}

// MARK: - Compress PDF

private func checkCompressPDF() {
    let photos = Fixture.pdf("compress.pdf", pages: 3, picture: true), scanned = scan("compress-scan.pdf")
    let plain = Fixture.pdf("compress-text.pdf", pages: 3), locked = Fixture.pdf("compress-locked.pdf", pages: 1, picture: true, password: "secret")
    let photo = Fixture.photo("compress-photo.jpg", width: 2400, height: 1800), rich = book("compress-book.pdf", picture: true)
    let bound = limited("compress-limited.pdf", picture: true), round = porthole("compress-round.pdf")
    let kept = Kept([photos, scanned, plain, locked, photo, rich, bound, round])
    let before = shown(photos, page: 2)

    var sizes: [String: Int64] = [:], held: [String: [String]] = [:], scans: [String: [String]] = [:]
    var scanSizes: [String: Int64] = [:]
    for strength in ["light", "balanced", "strong"] {
        let made = go(CompressPDF(), [photos, scanned], ["strength": strength])
        guard made.count == 2, let file = made[0].file, let other = made[1].file else {
            check(false, "Compress PDF (\(strength)) makes a PDF: \(made.first?.note ?? "")")
            continue
        }
        sizes[strength] = file.bytes
        scanSizes[strength] = other.bytes
        held[strength] = inside(file).map { "\($0.width)x\($0.height) \($0.packing)" }
        scans[strength] = inside(other).map { "\($0.width)x\($0.height) \($0.packing)" }
        let apart = before?.distance(to: shown(file, page: 2)) ?? 255
        print("     \(strength): \(Bytes.text(photos.bytes)) became \(Bytes.text(file.bytes)), pictures inside \(held[strength]?.first ?? "none"), looks \(String(format: "%.1f", apart)) of 255 apart")
        print("     \(strength): a full-page scan of \(Bytes.text(scanned.bytes)) became \(Bytes.text(other.bytes)), pictures inside \(scans[strength]?.first ?? "none")")
        check(words(file) == ["Page 1", "Page 2", "Page 3"] && PDFDocument(url: other)?.pageCount == 2, "Compress PDF (\(strength)) keeps every page, and the text is still real text")
        check(apart < 12 && (before?.distance(to: shown(plain, page: 2)) ?? 0) > 30, "the page still looks the same (\(String(format: "%.1f", apart)) apart; with the picture gone it would be \(String(format: "%.0f", before?.distance(to: shown(plain, page: 2)) ?? 0)))")
        check(other.bytes < scanned.bytes / 4, "the scan comes out under a quarter of its size")
    }
    let light = sizes["light"] ?? 0, balanced = sizes["balanced"] ?? 0, strong = sizes["strong"] ?? 0
    check(light > 0 && light < photos.bytes / 4 && balanced < light * 7 / 10 && strong > 0 && strong < balanced * 8 / 10, "Light, Balanced and Strong each come out smaller than the last")
    check(held["light"] == Array(repeating: "2400x1800 DCTDecode", count: 3), "Light keeps every dot of the pictures and saves them as JPEG")
    check(held["balanced"] == Array(repeating: "1000x750 DCTDecode", count: 3), "Balanced keeps 144 dots per inch of a picture 500 points wide: \(held["balanced"]?.first ?? "")")
    // 8.5 by 11 inches at 144 dots per inch is 1224x1584, and at 100 it is 850x1100.
    check(scans["light"] == Array(repeating: "2550x3300 DCTDecode", count: 2) && scans["balanced"] == Array(repeating: "1224x1584 DCTDecode", count: 2) && scans["strong"] == Array(repeating: "850x1100 DCTDecode", count: 2), "on a full page Light keeps every dot, Balanced 144 dots per inch and Strong 100: \(scans["balanced"]?.first ?? ""), \(scans["strong"]?.first ?? "")")
    check((scanSizes["balanced"] ?? 0) < (scanSizes["light"] ?? 0) / 2 && (scanSizes["strong"] ?? 0) < (scanSizes["balanced"] ?? 0) / 2 && (scanSizes["strong"] ?? 0) > 0, "and the scan halves and halves again from Light to Balanced to Strong")

    // Pictures that are JPEG already, as in most scans and photo albums, and a PDF with more to lose.
    let album = go(ImagesToPDF(), [photo], ["paper": "letter"]).first?.file
    let squeezed = album.map { go(CompressPDF(), [$0]) }?.first?.file
    print("     a PDF holding a JPEG: \(Bytes.text(album?.bytes ?? 0)) became \(Bytes.text(squeezed?.bytes ?? 0)), picture inside \(inside(squeezed).first.map { "\($0.width)x\($0.height) \($0.packing)" } ?? "none")")
    check((squeezed?.bytes ?? Int64.max) < (album?.bytes ?? 0) / 2 && inside(squeezed).first.map { $0.width == 1440 && $0.height == 1080 && $0.packing == "DCTDecode" } == true, "a PDF whose pictures are JPEG already is squeezed too, to 144 dots per inch of the 10 inches the picture covers")
    let tight = go(CompressPDF(), [rich], ["strength": "strong"])
    check((tight.first?.file?.bytes ?? Int64.max) < rich.bytes / 2 && extras(rich) == bookExtras && extras(tight.first?.file) == bookExtras, "the outline, title, links and turned pages are kept: \(extras(tight.first?.file))")
    var last = round.bytes / 2
    for strength in ["light", "balanced", "strong"] {
        let made = go(CompressPDF(), [round], ["strength": strength]).first?.file
        let page = shown(made), apart = shown(round)?.distance(to: page) ?? 255
        print("     \(strength): a see-through picture, \(Bytes.text(round.bytes)) became \(Bytes.text(made?.bytes ?? 0)), pictures inside \(inside(made).map { "\($0.width)x\($0.height) \($0.packing)" }.joined()), \(String(format: "%.1f", apart)) of 255 apart")
        check((made?.bytes ?? Int64.max) < last && inside(made).first?.packing == "DCTDecode", "Compress PDF (\(strength)) squeezes a see-through picture too, more than the strength before")
        check(apart < 3 && page?.at(60, 120) == shown(round)?.at(60, 120) && page?.at(60, 120) != page?.at(306, 300), "and its corners still show the yellow page behind: \(page?.at(60, 120) ?? [])")
        last = made?.bytes ?? 0
    }
    let still = go(CompressPDF(), [bound])
    check(isLimited(bound) && (still.first?.file?.bytes ?? Int64.max) < bound.bytes / 2 && isLimited(still.first?.file) && words(still.first?.file) == ["Page 1", "Page 2", "Page 3"], "a PDF whose owner limits it is squeezed and keeps its limits")

    let small = go(CompressPDF(), [plain])
    check(small.first?.note == "Already small" && small.first?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: plain)), "a PDF with nothing to squeeze is copied as it is and noted \"Already small\"")
    let shut = go(CompressPDF(), [locked])
    check(shut.first?.failed == true && shut.first?.note == "compress-locked.pdf needs a password. Unlock it first.", "a locked PDF is refused: \(shut.first?.note ?? "")")
    let seen = watched(CompressPDF(), [photos])
    check(seen.reports.contains { $0 > 0.2 && $0 < 0.8 }, "the bar moves while the pages are written: \(seen.reports.map { String(format: "%.2f", $0) }.joined(separator: " "))")
    let halted = watched(CompressPDF(), [photos], stopAfter: 3)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")
    check(kept.same, "Compress PDF leaves the originals alone")
}

// MARK: - PDF to Images

private func checkPDFToImages() {
    let three = Fixture.pdf("pages.pdf", pages: 3), twelve = Fixture.pdf("pages-long.pdf", pages: 12)
    let locked = Fixture.pdf("pages-locked.pdf", pages: 2, password: "secret")
    // A PDF with its second page on its side and its third cut down to a part of the sheet.
    let odd = Fixture.pdf("pages-odd.pdf", pages: 3)
    if let document = PDFDocument(url: odd) {
        document.page(at: 1)?.rotation = 90
        document.page(at: 2)?.setBounds(CGRect(x: 40, y: 500, width: 300, height: 280), for: .cropBox)
        document.write(to: odd)
    }
    // A sheet 200 inches square, which at 300 dots per inch would be 3,600 million dots.
    let vast = Fixture.folder.appendingPathComponent("pages-vast.pdf")
    var sheet = CGRect(x: 0, y: 0, width: 14400, height: 14400)
    if let context = CGContext(vast as CFURL, mediaBox: &sheet, nil) {
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 100, y: 100, width: 5000, height: 5000))
        context.endPDFPage()
        context.closePDF()
    }
    let kept = Kept([three, twelve, locked, odd, vast])

    func sizes(_ folder: URL?) -> [String] {
        listing(folder).map { name in Picture.size(folder!.appendingPathComponent(name)).map { "\($0.width)x\($0.height)" } ?? "?" }
    }
    func facts(_ url: URL) -> (kind: String, dots: Int, alpha: Bool) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return ("", 0, false) }
        let dots = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0
        return (CGImageSourceGetType(source) as String? ?? "", Int(dots.rounded()), properties[kCGImagePropertyHasAlpha] as? Bool ?? false)
    }

    let usual = go(PDFToImages(), [three])
    let folder = usual.first?.file
    check(usual.first?.note == "3 pictures" && listing(folder) == ["pages 1.png", "pages 2.png", "pages 3.png"], "PDF to Images makes a folder with a PNG for each page: \(listing(folder).joined(separator: ", "))")
    check(sizes(folder) == Array(repeating: "1275x1650", count: 3), "at 150 dots per inch a US Letter page (8.5 by 11 inches) is \(sizes(folder).first ?? "?") dots")
    if let folder, let first = listing(folder).first.map({ folder.appendingPathComponent($0) }) {
        let picture = bitmap(first), apart = picture?.distance(to: shown(three, page: 1, dots: 150)) ?? 255
        check(facts(first).kind == UTType.png.identifier && facts(first).dots == 150 && !facts(first).alpha, "the file is a PNG that says it has 150 dots per inch and nothing see-through")
        check(picture?.isWhite(3, 3) == true && picture?.isWhite(1271, 1646) == true && picture?.ink.map { $0.left > 100 && $0.top > 70 && $0.right < 360 && $0.bottom < 170 } == true, "the paper is white and the words are at the top left: \(picture?.ink.map { "\($0)" } ?? "none")")
        check(apart < 1, "it matches the page as CoreGraphics draws it (\(String(format: "%.2f", apart)) of 255 apart)")
        check(bitmap(folder.appendingPathComponent("pages 2.png"))?.distance(to: picture) ?? 0 > 0.05, "each page has its own picture")
    }

    let coarse = go(PDFToImages(), [three], ["format": "jpeg", "dots": "72"])
    check(listing(coarse.first?.file) == ["pages 1.jpg", "pages 2.jpg", "pages 3.jpg"] && sizes(coarse.first?.file) == Array(repeating: "612x792", count: 3), "as JPEG at 72 dots per inch each is 612x792")
    if let file = coarse.first?.file?.appendingPathComponent("pages 1.jpg") {
        check(facts(file).kind == UTType.jpeg.identifier && facts(file).dots == 72 && (bitmap(file)?.distance(to: shown(three, page: 1)) ?? 255) < 2, "the files are real JPEGs of the page")
    }
    let fine = go(PDFToImages(), [three], ["dots": "300"])
    check(sizes(fine.first?.file) == Array(repeating: "2550x3300", count: 3), "at 300 dots per inch each is 2550x3300")

    let turned = go(PDFToImages(), [odd])
    check(sizes(turned.first?.file) == ["1275x1650", "1650x1275", "625x583"], "a page on its side comes out on its side, and a cropped page at its cropped size: \(sizes(turned.first?.file).joined(separator: ", "))")
    if let folder = turned.first?.file {
        let side = bitmap(folder.appendingPathComponent("pages-odd 2.png")), cut = bitmap(folder.appendingPathComponent("pages-odd 3.png"))
        let apart = [side?.distance(to: shown(odd, page: 2, dots: 150)) ?? 255, cut?.distance(to: shown(odd, page: 3, dots: 150)) ?? 255]
        check(apart.allSatisfy { $0 < 1 } && side?.ink.map { $0.left > 1400 && $0.top > 100 } == true, "both match the page as it is shown, the turned words at the top right: \(side?.ink.map { "\($0)" } ?? "none")")
    }

    let long = go(PDFToImages(), [twelve], ["dots": "72"])
    check(listing(long.first?.file).first == "pages-long 01.png" && listing(long.first?.file).count == 12 && long.first?.note == "12 pictures", "with 12 pages the numbers are padded: \(listing(long.first?.file).first ?? "")")
    let shut = go(PDFToImages(), [locked, three])
    check(shut.count == 2 && shut[0].failed && shut[0].note == "pages-locked.pdf needs a password. Unlock it first." && !shut[1].failed, "a locked PDF is refused and the rest carry on: \(shut.first?.note ?? "")")
    let huge = watched(PDFToImages(), [vast], ["dots": "300"])
    check(huge.made?.first?.failed == true && huge.made?.first?.note == "Page 1 of pages-vast.pdf is too large to draw at 300 dots per inch. Choose a lower sharpness." && listing(huge.folder).isEmpty, "a page too large to draw is refused, with nothing left behind: \(huge.made?.first?.note ?? "")")
    let halted = watched(PDFToImages(), [twelve], stopAfter: 5)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")
    check(kept.same, "PDF to Images leaves the originals alone")
}

// MARK: - Images to PDF

private func checkImagesToPDF() {
    let wide = Fixture.photo("wide.jpg"), tall = Fixture.photo("tall.jpg", width: 900, height: 1500)
    let flat = drawing("flat.png"), noisy = Fixture.photo("noisy.png", kind: .png), phone = Fixture.photo("phone.heic", kind: .heic)
    let clear = drawing("clear.png", width: 400, height: 300, clear: true), round = Fixture.photo("round.png", width: 400, height: 300, kind: .png, alpha: true)
    let dense = drawing("dense.png", dots: 144), broken = Fixture.text("broken.jpg", "hello"), ribbon = Fixture.photo("ribbon.jpg", width: 28800, height: 100)
    let turned = (1...8).map { Fixture.photo("turn-\($0).jpg", width: 800, height: 600, turn: $0) }
    let kept = Kept([wide, tall, flat, noisy, phone, clear, round, dense, broken, ribbon] + turned)

    let made = go(ImagesToPDF(), [wide, tall, flat])
    let file = made.first?.file
    check(made.count == 1 && made[0].note == "3 pages" && file?.lastPathComponent == "Images.pdf", "Images to PDF makes one PDF called Images.pdf, noted \"3 pages\"")
    check(pageSizes(file) == ["1600x1200", "900x1500", "800x600"], "each page fits its picture, in the order given: \(pageSizes(file).joined(separator: ", "))")
    let packed = inside(file)
    check(packed.count == 3 && packed[0].packing == "DCTDecode" && Int64(packed[0].bytes) == wide.bytes && Int64(packed[1].bytes) == tall.bytes, "a JPEG goes in untouched: the \(wide.bytes) bytes of the file are the \(packed.first?.bytes ?? 0) bytes in the PDF")
    let exact = shown(file, page: 3)?.distance(to: bitmap(flat)) ?? 255
    check(packed.count == 3 && packed[2].packing == "FlateDecode" && exact < 0.5, "a flat drawing stays exact, dot for dot (\(String(format: "%.2f", exact)) of 255 apart)")
    print("     3 pictures of \(Bytes.text(wide.bytes + tall.bytes + flat.bytes)) made a PDF of \(Bytes.text(file?.bytes ?? 0))")
    check((file?.bytes ?? 0) < (wide.bytes + tall.bytes + flat.bytes) * 11 / 10, "the PDF is no more than a tenth larger than its pictures")

    let photos = go(ImagesToPDF(), [noisy, phone])
    let squeezed = inside(photos.first?.file)
    print("     a PNG photograph of \(Bytes.text(noisy.bytes)) and a HEIC of \(Bytes.text(phone.bytes)) made a PDF of \(Bytes.text(photos.first?.file?.bytes ?? 0))")
    check(squeezed.map(\.packing) == ["DCTDecode", "DCTDecode"] && squeezed.allSatisfy { $0.width == 1600 && $0.height == 1200 }, "photographs that are not JPEG are saved as JPEG at their full size")
    check((photos.first?.file?.bytes ?? Int64.max) < noisy.bytes / 2, "so a PNG photograph does not make a huge PDF")
    let close = [shown(photos.first?.file, page: 1)?.distance(to: bitmap(noisy)) ?? 255, shown(photos.first?.file, page: 2)?.distance(to: bitmap(phone)) ?? 255]
    check(close.allSatisfy { $0 < 4 }, "and they still look the same (\(close.map { String(format: "%.1f", $0) }.joined(separator: " and ")) of 255 apart)")

    let alone = go(ImagesToPDF(), [wide])
    check(alone.first?.file?.lastPathComponent == "wide.pdf" && alone.first?.note == "1 page", "one picture makes a PDF with the picture's name")

    // Every way a camera can say it was held.
    let stood = go(ImagesToPDF(), turned)
    var apart: [Double] = []
    for (index, photo) in turned.enumerated() { apart.append(shown(stood.first?.file, page: index + 1)?.distance(to: bitmap(photo)) ?? 255) }
    check(pageSizes(stood.first?.file) == Array(repeating: "800x600", count: 4) + Array(repeating: "600x800", count: 4), "pictures stored on their side get a page the right way round")
    check(apart.count == 8 && apart.allSatisfy { $0 < 2 }, "all 8 ways a picture can be stored come out the right way up (\(apart.map { String(format: "%.1f", $0) }.joined(separator: " ")) of 255 apart)")
    let upsideDown = shown(stood.first?.file, page: 3)?.distance(to: bitmap(turned[0])) ?? 0
    check(upsideDown > 20 && inside(stood.first?.file).allSatisfy { $0.packing == "DCTDecode" && $0.width == 800 }, "an upside-down one would be \(String(format: "%.0f", upsideDown)) apart, and the JPEG data is still untouched")

    let a4 = go(ImagesToPDF(), [wide, tall], ["paper": "a4"])
    check(pageSizes(a4.first?.file) == ["842x595", "595x842"], "on A4 the page is turned to suit each picture: \(pageSizes(a4.first?.file).joined(separator: ", "))")
    // 1600x1200 inside 842x595 less 36 all round is 697.3x523, so it starts 72.3 from the left and 36 down.
    let sheet = shown(a4.first?.file, page: 1), box = sheet?.ink
    check(box.map { abs($0.left - 72) <= 1 && abs($0.right - 769) <= 1 && abs($0.top - 36) <= 1 && abs($0.bottom - 558) <= 1 } == true && sheet?.isWhite(20, 20) == true, "the picture is centred with a margin of half an inch: \(box.map { "\($0)" } ?? "none")")
    let upright = shown(a4.first?.file, page: 2)?.ink
    check(upright.map { abs($0.left - 66) <= 1 && abs($0.right - 528) <= 1 && abs($0.top - 36) <= 1 && abs($0.bottom - 805) <= 1 } == true, "and so is an upright one: \(upright.map { "\($0)" } ?? "none")")
    let letter = go(ImagesToPDF(), [wide, tall], ["paper": "letter"])
    // 1600x1200 fills 792x612 less 36 all round exactly.
    check(pageSizes(letter.first?.file) == ["792x612", "612x792"] && shown(letter.first?.file, page: 1)?.ink.map { $0 == (36, 36, 755, 575) } == true, "US Letter works the same way: \(pageSizes(letter.first?.file).joined(separator: ", "))")

    let others = go(ImagesToPDF(), [clear, round, dense])
    let pages = (1...3).map { shown(others.first?.file, page: $0) }
    let through = [pages[0]?.distance(to: bitmap(clear)) ?? 255, pages[1]?.distance(to: bitmap(round)) ?? 255]
    check(pages[0]?.isWhite(2, 2) == true && pages[0]?.isWhite(200, 150) == false && pages[1]?.isWhite(2, 2) == true && pages[1]?.isWhite(200, 150) == false && through[0] < 0.5 && through[1] < 4, "see-through parts of a picture show white paper, and the rest is as it was (\(through.map { String(format: "%.1f", $0) }.joined(separator: " and ")) apart)")
    check(pageSizes(others.first?.file) == ["400x300", "400x300", "400x300"] && inside(others.first?.file).last?.width == 800, "a picture that says it has 144 dots per inch gets a page half as many points across")

    let stretched = go(ImagesToPDF(), [ribbon])
    check(pageSizes(stretched.first?.file) == ["14400x50"] && inside(stretched.first?.file).first?.width == 28800, "a picture longer than a PDF page may be gets the longest page allowed, with all its dots: \(pageSizes(stretched.first?.file).joined())")

    let bad = watched(ImagesToPDF(), [wide, broken])
    check(bad.made == nil && bad.error?.localizedDescription == "broken.jpg is not a picture that can be opened." && listing(bad.folder).isEmpty, "a file that is no picture stops it with a plain reason and no PDF is left: \(bad.error?.localizedDescription ?? "")")
    let halted = watched(ImagesToPDF(), turned, stopAfter: 3)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")
    check(kept.same, "Images to PDF leaves the originals alone")
}

// MARK: - Add Password

private func checkProtectPDF() {
    let plain = Fixture.pdf("protect.pdf", pages: 3), locked = Fixture.pdf("protect-locked.pdf", pages: 1, password: "secret")
    let kept = Kept([plain, locked])

    let made = go(ProtectPDF(), [plain], ["password": "open sesame"])
    let file = made.first?.file
    check(made.first?.note == "Locked" && file.flatMap { PDFDocument(url: $0) }?.isLocked == true && words(file) == ["", "", ""], "Add Password makes a PDF that is locked and shows no words")
    check(file.flatMap { PDFDocument(url: $0) }?.unlock(withPassword: "wrong") == false && file.flatMap { PDFDocument(url: $0) }?.unlock(withPassword: "") == false, "it does not open with a wrong password or none")
    let opened = file.flatMap { PDFDocument(url: $0) }
    check(opened?.unlock(withPassword: "open sesame") == true && words(file, password: "open sesame") == ["Page 1", "Page 2", "Page 3"], "it opens with the password, with every page and its words")
    check(opened?.allowsPrinting == true && opened?.allowsCopying == true && opened?.permissionsStatus == .owner, "printing and copying are allowed, as the switches start")

    func rights(_ changes: [String: String]) -> String {
        var settings = ["password": "open"]
        settings.merge(changes) { $1 }
        guard let file = go(ProtectPDF(owner: { "the-owner" }), [plain], settings).first?.file,
              let user = PDFDocument(url: file), let owner = PDFDocument(url: file),
              user.isLocked, user.unlock(withPassword: "open"), owner.unlock(withPassword: "the-owner")
        else { return "not made" }
        return "print \(user.allowsPrinting) copy \(user.allowsCopying) change \(user.allowsDocumentChanges) words \(user.page(at: 0)?.string?.contains("Page 1") == true) owner \(owner.permissionsStatus == .owner && owner.allowsPrinting && owner.allowsCopying)"
    }
    check(rights(["print": "no"]) == "print false copy true change true words true owner true", "with printing off, the password opens it but printing is not allowed: \(rights(["print": "no"]))")
    check(rights(["copy": "no"]) == "print true copy false change true words true owner true", "with copying off, copying is not allowed: \(rights(["copy": "no"]))")
    check(rights(["print": "no", "copy": "no"]) == "print false copy false change true words true owner true", "both can be off at once")

    var one = Steady(state: 1), same = Steady(state: 1), two = Steady(state: 2)
    let hidden = ProtectPDF.hidden(using: &one)
    check(hidden.count == 32 && hidden.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } && hidden == ProtectPDF.hidden(using: &same) && hidden != ProtectPDF.hidden(using: &two) && ProtectPDF.hidden() != ProtectPDF.hidden(), "the owner's hidden password is 32 plain characters, made by chance: \(hidden)")

    let empty = watched(ProtectPDF(), [plain])
    check(empty.made?.first?.failed == true && empty.made?.first?.note == "Type a password first." && listing(empty.folder).isEmpty, "no password is refused: \(empty.made?.first?.note ?? "")")
    let odd = watched(ProtectPDF(), [plain], ["password": "pässword"])
    check(odd.made?.first?.failed == true && odd.made?.first?.note.contains("cannot hold \"ä\"") == true && listing(odd.folder).isEmpty, "a password PDF cannot hold is refused, not saved unlocked: \(odd.made?.first?.note ?? "")")
    let long = String(repeating: "abcdefghij", count: 5)
    let lengthy = go(ProtectPDF(), [plain], ["password": long]).first?.file.flatMap { PDFDocument(url: $0) }
    check(lengthy?.isLocked == true && lengthy?.unlock(withPassword: long) == true, "a password of 50 characters works")
    let again = go(ProtectPDF(), [locked], ["password": "another"])
    check(again.first?.failed == true && again.first?.note == "protect-locked.pdf needs a password. Unlock it first.", "a PDF that is already locked is refused: \(again.first?.note ?? "")")
    check(kept.same, "Add Password leaves the originals alone")
}

// MARK: - Remove Password

private func checkUnlockPDF() {
    let locked = Fixture.pdf("unlock.pdf", pages: 3, password: "secret"), plain = Fixture.pdf("unlock-plain.pdf", pages: 2)
    let broken = Fixture.text("unlock-not.pdf", "hello"), rich = book("unlock-book.pdf"), bound = limited("unlock-limited.pdf")
    let kept = Kept([locked, plain, broken, rich, bound])

    let made = go(UnlockPDF(), [locked], ["password": "secret"])
    let open = made.first?.file.flatMap { PDFDocument(url: $0) }
    check(made.first?.note == "Unlocked" && open?.isLocked == false && open?.isEncrypted == false, "Remove Password makes a PDF that opens with no password")
    check(words(made.first?.file) == ["Page 1", "Page 2", "Page 3"] && words(made.first?.file) == words(locked, password: "secret"), "it has the same pages and words as the locked one")
    check((shown(made.first?.file, page: 2)?.distance(to: shown(locked, page: 2, password: "secret")) ?? 255) < 0.01, "and its pages look the same")

    let wrong = watched(UnlockPDF(), [locked], ["password": "nope"])
    check(wrong.made?.first?.failed == true && wrong.made?.first?.note == "That is not the password for unlock.pdf." && listing(wrong.folder).isEmpty, "a wrong password is refused: \(wrong.made?.first?.note ?? "")")
    let none = go(UnlockPDF(), [locked])
    check(none.first?.failed == true && none.first?.note == "Type the password for unlock.pdf to unlock it.", "no password is refused: \(none.first?.note ?? "")")

    let mixed = go(UnlockPDF(), [plain, broken, locked], ["password": "secret"])
    check(mixed.count == 3 && mixed[0].note == "Was not locked" && mixed[0].file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: plain)), "a PDF that was not locked is copied as it is and noted \"Was not locked\"")
    check(mixed.count == 3 && mixed[1].failed && mixed[1].note.contains("is not a PDF") && !mixed[2].failed, "a file that is no PDF fails by itself and the rest carry on")

    let asIs = go(UnlockPDF(), [bound], ["password": "secret"])
    check(asIs.first?.note == "Was not locked" && isLimited(asIs.first?.file) && asIs.first?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: bound)), "a PDF that opens freely but has limits from its owner is copied as it is, limits and all")

    // A PDF with more to lose: an outline, a title, a turned page, and limits set by Add Password.
    check(extras(rich) == bookExtras, "(the made-up book has an outline, a title, a turned page and a link: \(extras(rich)))")
    let limited = go(ProtectPDF(), [rich], ["password": "open", "print": "no", "copy": "no"]).first?.file
    check(limited.flatMap { PDFDocument(url: $0) }?.isLocked == true && extras(limited, password: "open") == bookExtras, "Add Password keeps the outline, title, turned page and link")
    let freed = limited.map { go(UnlockPDF(), [$0], ["password": "open"]) }?.first?.file
    let free = freed.flatMap { PDFDocument(url: $0) }
    check(free?.isEncrypted == false && free?.allowsPrinting == true && free?.allowsCopying == true, "unlocking a PDF that had limits on printing and copying lifts them too")
    check(extras(freed) == bookExtras, "the outline, the title, a turned page and a link all come through: \(extras(freed))")
    check((shown(freed, page: 2)?.distance(to: shown(rich, page: 2)) ?? 255) < 0.01, "and the turned page looks as it did")
    check(kept.same, "Remove Password leaves the originals alone")
}

// MARK: - Rotate PDF

private func checkRotatePDF() {
    let four = Fixture.pdf("rotate.pdf", pages: 4), locked = Fixture.pdf("rotate-locked.pdf", pages: 2, password: "secret")
    let rich = book("rotate-book.pdf"), fixed = limited("rotate-limited.pdf")
    let kept = Kept([four, locked, rich, fixed])
    let names = (1...4).map { "Page \($0)" }

    let all = go(RotatePDF(), [four])
    check(turns(all.first?.file) == [90, 90, 90, 90] && words(all.first?.file) == names && all.first?.note == "4 pages turned", "Rotate PDF turns every page a quarter turn to the right")
    let side = shown(all.first?.file, page: 1)
    check(side?.width == 792 && side?.height == 612 && side?.ink.map { $0.left > 700 && $0.top > 40 && $0.bottom < 180 } == true, "the page is now wide, with its words down the right-hand side: \(side?.ink.map { "\($0)" } ?? "none")")

    let some = go(RotatePDF(), [four], ["turn": "270", "pages": "2-3"])
    check(turns(some.first?.file) == [0, 270, 270, 0] && words(some.first?.file) == names && some.first?.note == "2 pages turned", "to the left on pages 2-3 only: \(turns(some.first?.file))")
    let left = shown(some.first?.file, page: 2)
    check(left?.width == 792 && left?.ink.map { $0.right < 90 && $0.bottom > 440 } == true, "turned left, the words run up the left-hand side: \(left?.ink.map { "\($0)" } ?? "none")")
    check([1, 4].allSatisfy { (shown(some.first?.file, page: $0)?.distance(to: shown(four, page: $0)) ?? 255) == 0 }, "the other pages are untouched, dot for dot")

    let half = go(RotatePDF(), [four], ["turn": "180", "pages": "4, 4"])
    check(turns(half.first?.file) == [0, 0, 0, 180] && half.first?.note == "1 page turned", "180° on page 4, which is turned once though typed twice")
    let more = all.first?.file.map { go(RotatePDF(), [$0], ["pages": "1"]) }?.first?.file
    let round = some.first?.file.map { go(RotatePDF(), [$0], ["pages": "2"]) }?.first?.file
    check(turns(more) == [180, 90, 90, 90] && turns(round) == [0, 0, 270, 0], "a turn is added to the turn a page already has: \(turns(more)), \(turns(round))")
    check((shown(round, page: 2)?.distance(to: shown(four, page: 2)) ?? 255) == 0, "turned left and then right, a page is back as it was")

    let bound = go(RotatePDF(), [rich], ["pages": "1"])
    check(extras(bound.first?.file) == bookExtras.replacingOccurrences(of: "[0, 90, 0]", with: "[90, 90, 0]"), "the outline, title and links are kept: \(extras(bound.first?.file))")

    let past = watched(RotatePDF(), [four], ["pages": "9"])
    check(past.made?.first?.failed == true && past.made?.first?.note == "Page 9 is past the end; this PDF has 4 pages." && listing(past.folder).isEmpty, "a page past the end is refused: \(past.made?.first?.note ?? "")")
    let shut = go(RotatePDF(), [locked])
    check(shut.first?.failed == true && shut.first?.note == "rotate-locked.pdf needs a password. Unlock it first.", "a locked PDF is refused: \(shut.first?.note ?? "")")
    let refused = watched(RotatePDF(), [fixed])
    check(refused.made?.first?.failed == true && refused.made?.first?.note == "rotate-limited.pdf does not allow its pages to be turned." && listing(refused.folder).isEmpty, "a PDF whose owner forbids rearranging it is refused, not saved unturned: \(refused.made?.first?.note ?? "")")
    check(kept.same, "Rotate PDF leaves the originals alone")
}
