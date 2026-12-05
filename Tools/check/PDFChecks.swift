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
        // The tools of the first round; those added since say what they are in their own checks below.
        let tools = PDFShelf.tools.compactMap { $0 as? FileTool }.filter { !newTools.contains($0.info.id) && !cropAndRedact.contains($0.info.id) }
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
    checkNewTools()
    checkLayer()
    checkNumberPages()
    checkWatermarkPDF()
    checkMakeSearchable()
    checkDocumentsToPDF()
    checkPageOrder()
    checkSignature()
    checkLinksKept()
    checkOffice()
    checkWebPages()
    checkCropPDF()
    checkRedactPDF()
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
    let odd = go(ProtectPDF(), [plain], ["password": "pässword"]).first?.file
    check(odd.flatMap { PDFDocument(url: $0) }?.isLocked == true && words(odd, password: "pässword") == ["Page 1", "Page 2", "Page 3"], "a password with an accent in it works")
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

// MARK: - The tools and engines added in the second round

import Vision
import WebKit

private let newTools: Set<String> = ["number-pages", "watermark-pdf", "searchable-pdf", "documents-to-pdf"]

private func checkNewTools() {
    let tools = PDFShelf.tools.compactMap { $0 as? FileTool }.filter { newTools.contains($0.info.id) }
    check(tools.count == 4 && tools.allSatisfy { $0.info.summary.count <= 60 && !$0.verb.isEmpty && $0.doing != "Working" && !$0.together }, "the four new PDF tools each have a short summary, a word for the button and a word for while they work")
    check(tools.allSatisfy { Set($0.options.map(\.key)).count == $0.options.count && $0.accepts == ($0.info.id == "documents-to-pdf" ? DocumentsToPDF().accepts : [.pdf]) }, "three take PDFs, Documents to PDF takes documents, and no option key is used twice")
    func keys(_ tool: FileTool) -> [String] { tool.options.map(\.key) }
    check(keys(NumberPages()) == ["where", "side", "style", "start", "skip"] && keys(WatermarkPDF()) == ["text", "where", "strength"] && keys(MakeSearchable()).isEmpty && keys(DocumentsToPDF()) == ["paper", "margin"], "their options are the ones asked for")
    let short = tools.allSatisfy { tool in
        tool.options.allSatisfy { option in
            if case .pick(let choices) = option.kind { return choices.count <= 3 && choices.allSatisfy { $0.1.count <= 8 && !$0.0.contains(" ") } }
            return true
        }
    }
    check(short, "every choice fits a button, and its value can be typed on a command line without quotes")
    let kinds = ["a.docx", "a.doc", "a.rtf", "a.odt", "a.txt", "a.md", "a.html", "a.htm"].map { URL(fileURLWithPath: "/tmp/" + $0) }
    check(kinds.allSatisfy { $0.isOne(of: DocumentsToPDF().accepts) } && !URL(fileURLWithPath: "/tmp/a.pdf").isOne(of: DocumentsToPDF().accepts) && !URL(fileURLWithPath: "/tmp/a.jpg").isOne(of: DocumentsToPDF().accepts), "Documents to PDF takes .docx .doc .rtf .odt .txt .md .html, and not PDFs or pictures")
    check(MakeSearchable().lanes == 3 && NumberPages().lanes == 0, "Make Searchable works on three files at a time, the others on one for each core")
}

// MARK: - What the new checks share

/// A PDF written out by hand, object by object, the old way (a plain table of objects at the end). It
/// has what a PDF made by drawing cannot be given: three pages that share one set of resources handed
/// down from above; on page 1 a link to page 3, a link to page 2, a web link and a form field holding
/// "Typed"; page 2 turned a quarter turn, with a note; page 3 on a sheet that does not start at 0, 0
/// and cropped to part of it; an outline of two entries (pages 1 and 3); and a title.
private func handmade(_ name: String) -> URL {
    func stream(_ text: String) -> String { "<< /Length \(text.utf8.count) >>\nstream\n\(text)\nendstream" }
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R /Outlines 15 0 R /AcroForm << /Fields [13 0 R] /DA (/Helv 12 Tf 0 g) /DR << /Font << /Helv 3 0 R >> >> >> >>",
        "<< /Type /Pages /Kids [4 0 R 5 0 R 6 0 R] /Count 3 /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
        "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Annots [10 0 R 11 0 R 12 0 R 13 0 R] >>",
        "<< /Type /Page /Parent 2 0 R /Contents 8 0 R /Rotate 90 /Annots [14 0 R] >>",
        "<< /Type /Page /Parent 2 0 R /Contents 9 0 R /MediaBox [50 -100 662 692] /CropBox [100 0 500 600] >>",
        stream("BT /F1 30 Tf 100 700 Td (First page words) Tj ET"),
        stream("BT /F1 30 Tf 100 700 Td (Second page words) Tj ET"),
        stream("BT /F1 30 Tf 130 500 Td (Third page words) Tj ET"),
        "<< /Type /Annot /Subtype /Link /Rect [100 690 350 730] /Border [0 0 0] /Dest [6 0 R /Fit] >>",
        "<< /Type /Annot /Subtype /Link /Rect [100 600 300 640] /Border [0 0 0] /A << /S /GoTo /D [5 0 R /XYZ 0 792 0] >> >>",
        "<< /Type /Annot /Subtype /Link /Rect [100 500 300 540] /Border [0 0 0] /A << /S /URI /URI (https://example.com/) >> >>",
        "<< /Type /Annot /Subtype /Widget /FT /Tx /T (name) /V (Typed) /Rect [100 400 300 424] /F 4 /P 4 0 R /DA (/Helv 12 Tf 0 g) >>",
        "<< /Type /Annot /Subtype /Text /Rect [400 600 420 620] /Contents (A note) /F 4 >>",
        "<< /Type /Outlines /First 16 0 R /Last 17 0 R /Count 2 >>",
        "<< /Title (Start) /Parent 15 0 R /Next 17 0 R /Dest [4 0 R /Fit] >>",
        "<< /Title (End) /Parent 15 0 R /Prev 16 0 R /Dest [6 0 R /Fit] >>",
        "<< /Title (Hand Made) >>",
    ]
    var out = Data("%PDF-1.4\n".utf8), offsets: [Int] = []
    for (index, body) in objects.enumerated() {
        offsets.append(out.count)
        out.append(Data("\(index + 1) 0 obj\n\(body)\nendobj\n".utf8))
    }
    var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for offset in offsets { table += String(format: "%010d 00000 n \n", offset) }
    table += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info \(objects.count) 0 R >>\nstartxref\n\(out.count)\n%%EOF\n"
    out.append(Data(table.utf8))
    let url = Fixture.folder.appendingPathComponent(name)
    try? out.write(to: url)
    return url
}

/// Data squeezed the zlib way, heading and checksum included, as the streams in a PDF are.
private func squeezed(_ data: Data) -> Data {
    var out = Data([0x78, 0x9C])
    out.append(((try? (data as NSData).compressed(using: .zlib)) ?? NSData()) as Data)
    var low: UInt32 = 1, high: UInt32 = 0
    for byte in data {
        low = (low + UInt32(byte)) % 65521
        high = (high + low) % 65521
    }
    out.append(contentsOf: [UInt8(high >> 8), UInt8(high & 0xFF), UInt8(low >> 8), UInt8(low & 0xFF)])
    return out
}

/// A PDF written by hand the newer way, as most PDFs are today: its page entries packed together in
/// one squeezed stream, and its table of objects a squeezed stream too, each row stored as its
/// difference from the row above. Two pages; the second is turned three quarters of a turn.
private func modern(_ name: String) -> URL {
    var out = Data("%PDF-1.5\n".utf8), offsets: [Int: Int] = [:]
    func object(_ number: Int, _ facts: String, _ data: Data) {
        offsets[number] = out.count
        out.append(Data("\(number) 0 obj\n<< \(facts) /Length \(data.count) >>\nstream\n".utf8))
        out.append(data)
        out.append(Data("\nendstream\nendobj\n".utf8))
    }
    object(6, "/Filter /FlateDecode", squeezed(Data("BT /F1 30 Tf 100 600 Td (Modern first page) Tj ET".utf8)))
    object(7, "/Filter /FlateDecode", squeezed(Data("BT /F1 30 Tf 100 600 Td (Modern second page) Tj ET".utf8)))
    let packed = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [4 0 R 5 0 R] /Count 2 /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
        "<< /Type /Page /Parent 2 0 R /Contents 6 0 R >>",
        "<< /Type /Page /Parent 2 0 R /Contents [7 0 R] /Rotate 270 >>",
    ]
    var heading = "", body = ""
    for (index, text) in packed.enumerated() {
        heading += "\(index + 1) \(body.utf8.count) "
        body += text + "\n"
    }
    object(8, "/Type /ObjStm /N \(packed.count) /First \(heading.utf8.count) /Filter /FlateDecode", squeezed(Data((heading + body).utf8)))
    let start = out.count
    var rows: [[UInt8]] = [[0, 0, 0, 255]]
    for index in 0..<packed.count { rows.append([2, 0, 8, UInt8(index)]) }
    for number in 6...8 { rows.append([1, UInt8((offsets[number] ?? 0) >> 8), UInt8((offsets[number] ?? 0) & 0xFF), 0]) }
    rows.append([1, UInt8(start >> 8), UInt8(start & 0xFF), 0])
    var table = Data(), last: [UInt8] = [0, 0, 0, 0]
    for row in rows {
        table.append(2)
        for index in 0..<4 { table.append(row[index] &- last[index]) }
        last = row
    }
    object(9, "/Type /XRef /Size 10 /Root 1 0 R /W [1 2 1] /Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 4 >>", squeezed(table))
    out.append(Data("startxref\n\(start)\n%%EOF\n".utf8))
    let url = Fixture.folder.appendingPathComponent(name)
    try? out.write(to: url)
    return url
}

/// What a PDF holds besides its words: where the links on each page lead, what its form fields hold,
/// its notes, its outline and its title.
private func ties(_ url: URL?, password: String? = nil) -> String {
    guard let url, let document = PDFDocument(url: url) else { return "cannot be opened" }
    if let password { document.unlock(withPassword: password) }
    var found: [String] = []
    for index in 0..<document.pageCount {
        for note in document.page(at: index)?.annotations ?? [] {
            let page = (note.destination ?? (note.action as? PDFActionGoTo)?.destination)?.page.map { document.index(for: $0) + 1 }
            if let page { found.append("p\(index + 1) link to page \(page)") }
            else if let web = note.url { found.append("p\(index + 1) link to \(web.absoluteString)") }
            else if note.type == "Widget" { found.append("p\(index + 1) field \(note.fieldName ?? "?")=\(note.widgetStringValue ?? "")") }
            else { found.append("p\(index + 1) \(note.type ?? "?") \(note.contents ?? "")") }
        }
    }
    return "\(found) \(outline(url, password: password)) \(title(url, password: password))"
}

private let handmadeTies = #"["p1 link to page 3", "p1 link to page 2", "p1 link to https://example.com/", "p1 field name=Typed", "p2 Text A note"] ["Start>1", "End>3"] Hand Made"#

/// The box round every dot that differs between two pictures of a page, counted from the top left, and
/// the darkest and lightest of the dots that changed (as they are in the second picture).
private func changed(_ before: Bitmap?, _ after: Bitmap?) -> (left: Int, top: Int, right: Int, bottom: Int, darkest: Int, lightest: Int)? {
    guard let before, let after, before.width == after.width, before.height == after.height else { return nil }
    var left = Int.max, top = Int.max, right = -1, bottom = -1, darkest = 255, lightest = 0
    for y in 0..<after.height {
        for x in 0..<after.width {
            let index = (y * after.width + x) * 4
            let apart = abs(Int(after.bytes[index]) - Int(before.bytes[index])) + abs(Int(after.bytes[index + 1]) - Int(before.bytes[index + 1])) + abs(Int(after.bytes[index + 2]) - Int(before.bytes[index + 2]))
            guard apart > 24 else { continue }
            left = min(left, x); top = min(top, y); right = max(right, x); bottom = max(bottom, y)
            let level = (Int(after.bytes[index]) + Int(after.bytes[index + 1]) + Int(after.bytes[index + 2])) / 3
            darkest = min(darkest, level); lightest = max(lightest, level)
        }
    }
    return right < 0 ? nil : (left, top, right, bottom, darkest, lightest)
}

/// A picture of one flat colour.
private func flat(_ width: Int, _ height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage? {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )
    context?.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
    context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context?.makeImage()
}

/// Runs work with what the system frameworks print about themselves turned away, so that the list of
/// checks stays readable.
private func quietly<Made>(_ work: () -> Made) -> Made {
    fflush(stderr)
    let saved = dup(2), nowhere = open("/dev/null", O_WRONLY)
    dup2(nowhere, 2)
    let made = work()
    fflush(stderr)
    dup2(saved, 2)
    close(nowhere)
    close(saved)
    return made
}

/// Where the web links on a page of a PDF lead.
private func webLinks(_ url: URL?, page: Int = 0) -> Set<String> {
    guard let url, let document = PDFDocument(url: url) else { return [] }
    return withExtendedLifetime(document) { Set(document.page(at: page)?.annotations.compactMap { $0.url?.absoluteString } ?? []) }
}

private func starts(_ file: URL?, with original: URL) -> Bool {
    guard let file, let made = try? Data(contentsOf: file), let old = try? Data(contentsOf: original), made.count > old.count else { return false }
    return made.prefix(old.count) == old
}

/// Runs each file through a tool alone and then all of them at once, and says whether every result of
/// the crowd has the same words and looks the same as the one made alone.
private func crowd(_ tool: FileTool, _ files: [URL], _ changes: [String: String] = [:]) -> Bool {
    let together = go(tool, files, changes)
    guard together.count == files.count else { return false }
    for (file, output) in zip(files, together) {
        let alone = go(tool, [file], changes).first
        guard !output.failed, alone?.failed == false, output.note == alone?.note, words(output.file) == words(alone?.file), !words(output.file).isEmpty,
              (shown(output.file)?.distance(to: shown(alone?.file)) ?? 255) == 0
        else { return false }
    }
    return true
}

// MARK: - Adding to a PDF

private func checkLayer() {
    let hand = handmade("layer-hand.pdf"), newer = modern("layer-modern.pdf"), bound = limited("layer-limited.pdf")
    let kept = Kept([hand, newer, bound])
    check(words(hand) == ["First page words", "Second page words", "Third page words"] && ties(hand) == handmadeTies && turns(hand) == [0, 90, 0], "(the hand-written PDF opens, with its links, form field, note, outline and title: \(ties(hand)))")
    check(words(newer) == ["Modern first page", "Modern second page"] && turns(newer) == [0, 270], "(the hand-written PDF of the newer kind opens too)")

    // The parts of a PDF, read straight from its bytes.
    let parts = (try? Data(contentsOf: hand)).flatMap { try? PDFParts($0) }, pages = (try? parts?.pages()) ?? []
    check(pages.map(\.number) == [4, 5, 6] && Set(pages.map(\.shared)) == ["inside 2"] && parts?.free == 19 && parts?.tableIsStream == false, "the reader finds the three pages of the old kind of PDF, and that they share resources handed down to them")
    let packed = (try? Data(contentsOf: newer)).flatMap { try? PDFParts($0) }
    check(((try? packed?.pages()) ?? []).map(\.number) == [4, 5] && packed?.tableIsStream == true && packed?.resolved(.ref(3, 0))?.table?["BaseFont"]?.isName == "Helvetica", "and the pages of the newer kind, whose entries are packed and squeezed")
    check((try? PDFParts(Data("not a pdf at all".utf8))) == nil && (try? PDFParts(Data())) == nil, "what is no PDF is refused, not misread")

    for (name, source) in [("old", hand), ("newer", newer)] {
        let made = go(NumberPages(), [source]).first?.file
        check(starts(made, with: source), "a PDF of the \(name) kind is added to, not written again: the new file starts with every byte of the old one (\(source.bytes) of \(made?.bytes ?? 0) bytes)")
        let again = made.map { go(WatermarkPDF(), [$0], ["text": "Twice"]) }?.first?.file
        check(made.map { starts(again, with: $0) } == true && words(again).allSatisfy { $0.contains("Twice") } && words(again).first?.contains(name == "old" ? "First page words" : "Modern first page") == true && words(again).first?.hasSuffix("1") == true, "and what was added to once can be added to again")
    }

    // A PDF its owner limits cannot be added to that way, so its pages are written again.
    let other = go(NumberPages(), [bound]).first?.file
    check(isLimited(bound) && isLimited(other) && words(other) == ["Page 1\n1", "Page 2\n2", "Page 3\n3"], "a PDF limited by its owner gets its numbers the other way, and keeps its limits: \(words(other))")
    let direct = scratch.appendingPathComponent("out/layer-redrawn.pdf")
    let shapes = PDFDocument(url: hand).map { document in (0..<3).compactMap { index in document.page(at: index).map { (index: index, shape: PDFLayer.Shape($0)) } } } ?? []
    try? PDFLayer.redrawn(hand, shapes: shapes, to: direct) { _, size, context in
        context.fill(CGRect(x: size.width / 2 - 20, y: 10, width: 40, height: 20))
    }
    var spots: [String] = []
    for page in 1...3 {
        let box = changed(shown(hand, page: page), shown(direct, page: page)), sheet = shown(direct, page: page)
        spots.append(box.map { "\($0.left),\($0.top)-\($0.right),\($0.bottom) of \(sheet?.width ?? 0)x\(sheet?.height ?? 0)" } ?? "none")
    }
    // A box 40 by 20, 10 above the bottom, in the middle: of 612x792, 792x612 and 400x600.
    check(spots == ["286,762-325,781 of 612x792", "376,582-415,601 of 792x612", "180,570-219,589 of 400x600"], "written the other way, a drawing still lands where it is seen on a turned page and a cropped one: \(spots)")
    check(ties(direct) == handmadeTies && words(direct) == words(hand), "and the links, form field, note and outline come through: \(ties(direct))")
    check(kept.same, "adding to a PDF leaves the original alone")
}

// MARK: - Page Numbers

private func checkNumberPages() {
    let five = Fixture.pdf("number.pdf", pages: 5), hand = handmade("number-hand.pdf"), single = Fixture.pdf("number-one.pdf", pages: 1)
    let locked = Fixture.pdf("number-locked.pdf", pages: 2, password: "secret"), broken = Fixture.text("number-not.pdf", "hello")
    let long = Fixture.pdf("number-long.pdf", pages: 40)
    let dozen = (1...12).map { Fixture.pdf("number-crowd-\($0).pdf", pages: 1 + $0 % 4) { page in "Crowd \(page + 1)" } }
    let kept = Kept([five, hand, single, locked, broken, long] + dozen)
    func spot(_ file: URL?, of original: URL, page: Int = 1) -> String {
        guard let box = changed(shown(original, page: page), shown(file, page: page)), let sheet = shown(file, page: page) else { return "nothing" }
        let across = Double(box.left + box.right) / 2 / Double(sheet.width), down = Double(box.top + box.bottom) / 2 / Double(sheet.height)
        let side = across < 0.2 ? "left" : (across > 0.8 ? "right" : (abs(across - 0.5) < 0.02 ? "middle" : "elsewhere"))
        return (down > 0.93 ? "bottom " : (down < 0.07 ? "top " : "elsewhere ")) + side
    }

    let usual = go(NumberPages(), [five])
    check(usual.first?.note == "5 pages numbered" && usual.first?.file?.lastPathComponent == "number.pdf" && words(usual.first?.file) == (1...5).map { "Page \($0)\n\($0)" }, "Page Numbers writes 1 to 5 on the pages, and the words that were there are still words: \(words(usual.first?.file).first?.replacingOccurrences(of: "\n", with: " | ") ?? "")")
    let box = changed(shown(five, page: 2), shown(usual.first?.file, page: 2))
    check(spot(usual.first?.file, of: five, page: 2) == "bottom middle" && box.map { $0.bottom - $0.top < 14 && $0.right - $0.left < 14 && $0.darkest < 150 } == true, "the number is small, dark, and at the bottom in the middle: \(box.map { "\($0.left),\($0.top)-\($0.right),\($0.bottom)" } ?? "none")")
    check(starts(usual.first?.file, with: five), "the page itself is not rewritten: the new file starts with every byte of the old one")

    var places: [String] = []
    for place in ["bottom", "top"] {
        for side in ["left", "middle", "right"] { places.append(spot(go(NumberPages(), [five], ["where": place, "side": side]).first?.file, of: five)) }
    }
    check(places == ["bottom left", "bottom middle", "bottom right", "top left", "top middle", "top right"], "Bottom and Top, Left, Middle and Right put it where they say: \(places)")
    let of = go(NumberPages(), [five], ["style": "of"]), page = go(NumberPages(), [five], ["style": "page", "start": "10"])
    check(words(of.first?.file) == (1...5).map { "Page \($0)\n\($0) of 5" } && words(page.first?.file) == (1...5).map { "Page \($0)\nPage \($0 + 9)" }, "\"1 of 9\" counts to the last page, and \"Page 1\" can start at 10: \(words(page.first?.file).last?.replacingOccurrences(of: "\n", with: " | ") ?? "")")
    let from = go(NumberPages(), [five], ["style": "of", "start": "3"])
    check(words(from.first?.file).last == "Page 5\n7 of 7", "started at 3, the last of five pages is \"7 of 7\"")
    let skipped = go(NumberPages(), [five], ["skip": "yes"])
    check(skipped.first?.note == "4 pages numbered" && words(skipped.first?.file) == ["Page 1"] + (2...5).map { "Page \($0)\n\($0)" } && (shown(skipped.first?.file)?.distance(to: shown(five)) ?? 255) == 0, "\"Not on the first page\" leaves the first page exactly as it was and calls the second page 2")
    let lone = go(NumberPages(), [single], ["skip": "yes"])
    check(lone.first?.note == "Only one page, so nothing to number" && lone.first?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: single)), "a PDF of one page whose first page is skipped is copied as it is")

    // Turned and cropped pages, links, a form field and an outline.
    let odd = go(NumberPages(), [hand], ["side": "right"]).first?.file
    let seen = (1...3).map { spot(odd, of: hand, page: $0) }, sizes = (1...3).map { number in shown(odd, page: number).map { "\($0.width)x\($0.height)" } ?? "" }
    check(seen == ["bottom right", "bottom right", "bottom right"] && sizes == ["612x792", "792x612", "400x600"], "a turned page and a cropped page get the number at the bottom right of what is seen: \(seen) on \(sizes)")
    check(ties(odd) == handmadeTies && words(odd) == ["First page words\n1", "Second page words\n2", "Third page words\n3"] && turns(odd) == [0, 90, 0], "links still lead where they led, and the form field, note, outline and title are kept: \(ties(odd))")
    // (A page does not keep its PDF alive, so the PDF is held here while its page is asked things.)
    let numbered = PDFDocument(url: odd ?? hand), click = numbered?.page(at: 0)
    let under = click?.annotation(at: CGPoint(x: 200, y: 710)), word = click?.selectionForWord(at: CGPoint(x: 200, y: 710))?.string
    check(under?.destination.flatMap { $0.page }.map { numbered?.index(for: $0) } == 2 && word == "page", "a click on the first page's link still goes to page 3, and the word under it can still be selected: \(word ?? "none")")

    let wrong = watched(NumberPages(), [five], ["start": "two"])
    check(wrong.made?.first?.failed == true && wrong.made?.first?.note == "The first number must be a whole number, such as 1." && listing(wrong.folder).isEmpty, "a first number that is no number is refused: \(wrong.made?.first?.note ?? "")")
    let mixed = go(NumberPages(), [locked, broken, five])
    check(mixed.count == 3 && mixed[0].note == "number-locked.pdf needs a password. Unlock it first." && mixed[1].failed && mixed[1].note.contains("is not a PDF") && !mixed[2].failed, "a locked PDF and a file that is no PDF fail by themselves and the rest carry on")
    let halted = watched(NumberPages(), [long], stopAfter: 6)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")
    check(crowd(NumberPages(), dozen, ["style": "of"]), "a dozen PDFs numbered at once each come out as they do alone")
    check(kept.same, "Page Numbers leaves the originals alone")
}

// MARK: - Watermark PDF

private func checkWatermarkPDF() {
    let three = Fixture.pdf("mark.pdf", pages: 3), hand = handmade("mark-hand.pdf"), twelve = Fixture.pdf("mark-long.pdf", pages: 12)
    let locked = Fixture.pdf("mark-locked.pdf", pages: 2, password: "secret")
    let dozen = (1...12).map { Fixture.pdf("mark-crowd-\($0).pdf", pages: 1 + $0 % 3) { page in "Crowd \(page + 1)" } }
    let kept = Kept([three, hand, twelve, locked] + dozen)
    func reach(_ file: URL?, of original: URL, page: Int = 1) -> (across: Double, down: Double, top: Double, bottom: Double, darkest: Int, lightest: Int) {
        guard let box = changed(shown(original, page: page), shown(file, page: page)), let sheet = shown(file, page: page) else { return (0, 0, 0, 0, 0, 0) }
        let width = Double(sheet.width), height = Double(sheet.height)
        return (Double(box.right - box.left) / width, Double(box.bottom - box.top) / height, Double(box.top) / height, Double(box.bottom) / height, box.darkest, box.lightest)
    }

    let across = go(WatermarkPDF(), [three], ["text": "Confidential"])
    let spread = reach(across.first?.file, of: three, page: 2)
    check(across.first?.note == "3 pages marked" && words(across.first?.file) == (1...3).map { "Page \($0)\nConfidential" }, "Watermark PDF writes the words on every page, and the page's own words are still words")
    check(spread.across > 0.6 && spread.down > 0.6 && abs((spread.top + spread.bottom) / 2 - 0.5) < 0.03, "Across, they run from corner to corner: \(Int(spread.across * 100))% of the width and \(Int(spread.down * 100))% of the height")
    // Its rising line: light grey along the diagonal, white paper off it.
    let sheet = shown(across.first?.file, page: 2)
    let onLine = (1...8).filter { step in sheet.map { page in (-40...40).contains { !page.isWhite(page.width * step / 9 + $0, page.height - page.height * step / 9) } } == true }.count
    check(onLine >= 6 && sheet?.isWhite(40, 130) == true && sheet?.isWhite(570, 760) == true, "the words lie along the line from the bottom left corner to the top right (\(onLine) of 8 places on it are inked) and the other two corners are clear")
    check(spread.darkest > 200 && spread.lightest < 250, "at 30% the grey is light: the darkest of it is \(spread.darkest) of 255")
    let strong = reach(go(WatermarkPDF(), [three], ["text": "Confidential", "strength": "100"]).first?.file, of: three, page: 2)
    let faint = reach(go(WatermarkPDF(), [three], ["text": "Confidential", "strength": "10"]).first?.file, of: three, page: 2)
    check(strong.darkest < 160 && strong.darkest > 110 && faint.darkest > 235, "Strength makes it stronger or fainter: 100% is mid grey (\(strong.darkest)) and 10% barely there (\(faint.darkest))")
    let top = reach(go(WatermarkPDF(), [three], ["text": "Draft copy", "where": "top"]).first?.file, of: three, page: 3)
    let bottom = reach(go(WatermarkPDF(), [three], ["text": "Draft copy", "where": "bottom"]).first?.file, of: three, page: 3)
    check(top.bottom < 0.12 && top.across > 0.2 && bottom.top > 0.88 && bottom.across > 0.2, "Top and Bottom put a line of words along that edge")

    let odd = go(WatermarkPDF(), [hand], ["text": "Confidential"]).first?.file
    let turned = reach(odd, of: hand, page: 2), cropped = reach(odd, of: hand, page: 3)
    check(turned.across > 0.6 && turned.down > 0.6 && cropped.across > 0.6 && cropped.down > 0.6 && shown(odd, page: 2)?.isWhite(700, 560) == true && shown(odd, page: 2)?.isWhite(90, 50) == true, "on a turned page and a cropped page the words still run from the bottom left to the top right of what is seen")
    let high = reach(go(WatermarkPDF(), [hand], ["text": "Confidential", "where": "top"]).first?.file, of: hand, page: 2)
    check(high.bottom < 0.14 && high.across > 0.2, "and Top is the top of the turned page as it is seen")
    check(ties(odd) == handmadeTies && starts(odd, with: hand) && turns(odd) == [0, 90, 0], "links, the form field, the note and the outline are kept, and the file is added to, not rewritten: \(ties(odd))")

    let many = go(WatermarkPDF(), [twelve], ["text": "Confidential"]).first?.file
    print("     12 pages of \(Bytes.text(twelve.bytes)) with a watermark: \(Bytes.text(many?.bytes ?? 0))")
    check((many?.bytes ?? Int64.max) - twelve.bytes < 30_000 && words(many).count == 12, "the same watermark on twelve pages is kept once, not twelve times (\((many?.bytes ?? 0) - twelve.bytes) bytes added)")
    let lines = go(WatermarkPDF(), [three], ["text": "  Two\nlines  "])
    check(words(lines.first?.file).first == "Page 1\nTwo lines", "words typed on two lines go on one")
    let empty = watched(WatermarkPDF(), [three], ["text": "   "])
    check(empty.made?.first?.failed == true && empty.made?.first?.note == "Type the words for the watermark first." && listing(empty.folder).isEmpty, "no words is refused: \(empty.made?.first?.note ?? "")")
    let shut = go(WatermarkPDF(), [locked], ["text": "x"])
    check(shut.first?.failed == true && shut.first?.note == "mark-locked.pdf needs a password. Unlock it first.", "a locked PDF is refused: \(shut.first?.note ?? "")")
    check(crowd(WatermarkPDF(), dozen, ["text": "Sample", "where": "top"]), "a dozen PDFs watermarked at once each come out as they do alone")
    check(kept.same, "Watermark PDF leaves the originals alone")
}

// MARK: - Make Searchable

/// A PDF as a scanner makes it: each page a JPEG picture of typed words on white paper, 200 dots to the
/// inch on US Letter, and no text at all. Each inner list is a line of words. Pages named in `typed`
/// are real text instead. `sideways` stores the sheets on their side with a quarter turn, so that they
/// are seen upright. Gives back where each word stands on its page as it is seen, in points from the
/// bottom left.
private func scanned(
    _ name: String, pages: [[[String]]], typed: Set<Int> = [], sideways: Bool = false
) -> (url: URL, places: [[(word: String, box: CGRect)]]) {
    let url = Fixture.folder.appendingPathComponent(name)
    var sheet = sideways ? CGRect(x: 0, y: 0, width: 792, height: 612) : CGRect(x: 0, y: 0, width: 612, height: 792)
    guard let context = CGContext(url as CFURL, mediaBox: &sheet, nil) else { return (url, []) }
    var places: [[(word: String, box: CGRect)]] = []
    func set(_ lines: [[String]], on drawing: CGContext) -> [(word: String, box: CGRect)] {
        var found: [(word: String, box: CGRect)] = []
        for (row, line) in lines.enumerated() {
            var x: CGFloat = 72
            let y = 700 - CGFloat(row) * 40
            for word in line {
                let text = NSAttributedString(string: word, attributes: [.font: NSFont(name: "Times New Roman", size: 20) ?? .systemFont(ofSize: 20), .foregroundColor: NSColor.black])
                let made = CTLineCreateWithAttributedString(text), width = CGFloat(CTLineGetTypographicBounds(made, nil, nil, nil))
                drawing.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(made, drawing)
                found.append((word, CGRect(x: x, y: y - 4, width: width, height: 18)))
                x += width + 9
            }
        }
        return found
    }
    for (index, lines) in pages.enumerated() {
        context.beginPDFPage(nil)
        if typed.contains(index) {
            places.append(set(lines, on: context))
        } else if let paper = CGContext(
            data: nil, width: 1700, height: 2200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) {
            paper.setFillColor(CGColor(srgbRed: 0.97, green: 0.97, blue: 0.96, alpha: 1))
            paper.fill(CGRect(x: 0, y: 0, width: 1700, height: 2200))
            // The grain of paper, which makes a scan the size scans are.
            var seed: UInt64 = 0x2545F4914F6CDD1D &+ UInt64(index)
            for _ in 0..<120_000 {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                paper.setFillColor(CGColor(gray: 0.86 + CGFloat(seed % 12) / 100, alpha: 1))
                paper.fill(CGRect(x: CGFloat((seed >> 8) % 1700), y: CGFloat((seed >> 24) % 2200), width: 2, height: 2))
            }
            paper.scaleBy(x: 1700.0 / 612, y: 2200.0 / 792)
            places.append(set(lines, on: paper))
            let file = Fixture.folder.appendingPathComponent("\(name)-\(index).jpg")
            if let image = paper.makeImage() { try? Picture.save(image, to: file, as: .jpeg, quality: 0.85) }
            if let picture = try? ImagesToPDF.picture(file) {
                // Stored on its side, the picture is laid so that the quarter turn stands it up again.
                if sideways { context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 792, ty: 0)) }
                context.draw(picture.image, in: CGRect(x: 0, y: 0, width: 612, height: 792))
            }
            try? FileManager.default.removeItem(at: file)
        }
        context.endPDFPage()
    }
    context.closePDF()
    if sideways, let document = PDFDocument(url: url) {
        for index in 0..<document.pageCount { document.page(at: index)?.rotation = 90 }
        document.write(to: url)
    }
    return (url, places)
}

private func checkMakeSearchable() {
    let first = [["Seven", "quick", "foxes", "jumped"], ["over", "nineteen", "sleepy", "dogs"], ["Invoice", "number", "48213", "follows"]]
    let second = [["Second", "sheet", "begins", "here"], ["Payment", "was", "sent", "early"]]
    let scan = scanned("read.pdf", pages: [first, second]), mixed = scanned("read-mixed.pdf", pages: [first, second], typed: [0])
    let side = scanned("read-side.pdf", pages: [first], sideways: true), text = Fixture.pdf("read-text.pdf", pages: 2)
    let locked = Fixture.pdf("read-locked.pdf", pages: 1, password: "secret"), broken = Fixture.text("read-not.pdf", "hello")
    // A sheet with a picture and no writing on it.
    let bare = Fixture.folder.appendingPathComponent("read-bare.pdf")
    var sheet = CGRect(x: 0, y: 0, width: 612, height: 792)
    if let context = CGContext(bare as CFURL, mediaBox: &sheet, nil), let blue = flat(400, 300, red: 0.2, green: 0.5, blue: 0.8) {
        context.beginPDFPage(nil)
        context.draw(blue, in: CGRect(x: 100, y: 300, width: 400, height: 300))
        context.endPDFPage()
        context.closePDF()
    }
    let dozen = (1...12).map { number in scanned("read-crowd-\(number).pdf", pages: [[["Sheet", "number", "\(number + 40)"], ["belongs", "to", "nobody"]]]).url }
    let kept = Kept([scan.url, mixed.url, side.url, text, locked, broken, bare] + dozen)
    check(words(scan.url) == ["", ""] && inside(scan.url).map(\.packing) == ["DCTDecode", "DCTDecode"], "(the made-up scan has two pages, each a JPEG picture, and no text)")

    let started = Date()
    let made = go(MakeSearchable(), [scan.url])
    let file = made.first?.file, document = file.flatMap { PDFDocument(url: $0) }
    print("     2 scanned pages read in \(String(format: "%.1f", Date().timeIntervalSince(started))) seconds; \(Bytes.text(scan.url.bytes)) became \(Bytes.text(file?.bytes ?? 0))")
    check(made.first?.note == "2 pages read" && file?.lastPathComponent == "read.pdf", "Make Searchable reads both pages and notes \"2 pages read\"")
    let whole = document?.string ?? ""
    check((first + second).allSatisfy { line in whole.contains(line.joined(separator: " ")) }, "the words are now in the PDF's text, line by line: \(whole.replacingOccurrences(of: "\n", with: " | "))")
    check(document?.findString("nineteen sleepy", withOptions: .caseInsensitive).count == 1 && document?.findString("48213", withOptions: []).first?.pages.first.map { document?.index(for: $0) } == 0, "they can be searched for: \"nineteen sleepy\" and the number 48213 are found on page 1")
    var right = 0, total = 0, wrong: [String] = []
    for (index, page) in scan.places.enumerated() {
        for place in page {
            total += 1
            let got = document?.page(at: index)?.selectionForWord(at: CGPoint(x: place.box.midX, y: place.box.midY))?.string ?? ""
            if got == place.word { right += 1 } else { wrong.append("\(place.word)>\(got)") }
        }
    }
    check(right == total && total == 20, "a word picked by where it stands on the page comes back right, for \(right) of \(total) words \(wrong)")
    let far = document?.page(at: 0)?.selection(for: CGRect(x: 300, y: 100, width: 200, height: 100))?.string ?? ""
    check(far.isEmpty, "and where the page is empty there is nothing to select")
    let apart = (1...2).map { shown(file, page: $0, dots: 100)?.distance(to: shown(scan.url, page: $0, dots: 100)) ?? 255 }
    check(apart == [0, 0], "the pages look exactly as they did, dot for dot (\(apart) apart): the words are not seen")
    check(pageSizes(file) == ["612x792", "612x792"] && turns(file) == [0, 0], "the page count and the page sizes are the same")
    let before = inside(scan.url), after = inside(file).filter { $0.packing == "DCTDecode" }
    check(after.map(\.bytes) == before.map(\.bytes) && after.map(\.width) == [1700, 1700] && starts(file, with: scan.url), "the scan's pictures are not saved again: the same JPEG data of \(before.first?.bytes ?? 0) bytes, in a file that starts with every byte of the old one")
    check((file?.bytes ?? Int64.max) < scan.url.bytes + 40_000 && (file?.bytes ?? Int64.max) < scan.url.bytes * 11 / 10, "and the file is only \((file?.bytes ?? 0) - scan.url.bytes) bytes larger")

    let part = go(MakeSearchable(), [mixed.url]).first
    let partly = part?.file.flatMap { PDFDocument(url: $0) }
    check(part?.note == "1 page read" && partly?.page(at: 0)?.string == PDFDocument(url: mixed.url)?.page(at: 0)?.string && partly?.page(at: 1)?.string?.contains("Payment was sent early") == true, "in a PDF with one typed page and one scanned, only the scan is read")
    check((shown(part?.file, page: 1)?.distance(to: shown(mixed.url, page: 1)) ?? 255) == 0 && starts(part?.file, with: mixed.url), "and the page that already had text is exactly as it was")

    let turned = go(MakeSearchable(), [side.url]).first?.file, stoodUp = turned.flatMap { PDFDocument(url: $0) }, upright = stoodUp?.page(at: 0)
    var stood = 0
    if let upright {
        let onto = PDFLayer.Shape(upright).onto
        for place in side.places.first ?? [] {
            if upright.selectionForWord(at: CGPoint(x: place.box.midX, y: place.box.midY).applying(onto))?.string == place.word { stood += 1 }
        }
    }
    check(turns(turned) == [90] && upright?.string?.contains("Seven quick foxes jumped") == true && stood == 12, "a scan stored on its side is read the way it is seen, and its words lie where they are seen (\(stood) of 12)")

    let already = go(MakeSearchable(), [text]).first
    check(already?.note == "Already searchable" && already?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: text)), "a PDF with text on every page goes through as it is, noted \"Already searchable\"")
    let nothing = go(MakeSearchable(), [bare]).first
    check(nothing?.note == "No words found" && nothing?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: bare)), "a scan with no writing on it goes through as it is, noted \"No words found\"")
    let refused = go(MakeSearchable(), [locked, broken, text])
    check(refused.count == 3 && refused[0].failed && refused[0].note == "read-locked.pdf needs a password. Unlock it first." && refused[1].failed && refused[1].note.contains("is not a PDF") && !refused[2].failed, "a locked PDF fails plainly and the rest carry on: \(refused.first?.note ?? "")")
    let halted = watched(MakeSearchable(), [scan.url], stopAfter: 1)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")

    let together = go(MakeSearchable(), dozen)
    var same = together.count == 12
    for (number, output) in together.enumerated() where same {
        let alone = go(MakeSearchable(), [dozen[number]]).first
        same = !output.failed && words(output.file) == words(alone?.file) && words(output.file).first?.contains("Sheet number \(number + 41)") == true
    }
    check(same, "a dozen scans read at once each come out as they do alone, with their own words")
    check(kept.same, "Make Searchable leaves the originals alone")
}

// MARK: - Documents to PDF

/// Runs a tool away from the main thread while the main thread carries on with its own work, as it
/// does in the app.
private func live(_ tool: FileTool, _ inputs: [URL], _ changes: [String: String] = [:]) -> [Output] {
    let held = Held<[Output]>()
    Thread.detachNewThread { held.value = Thread.isMainThread ? [] : run(tool, inputs, changes) }
    let limit = Date().addingTimeInterval(90)
    while held.value == nil, Date() < limit { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
    return held.value ?? []
}

/// The fonts a PDF page sets each stretch of its words in, as "words=font".
private func fonts(_ url: URL?, page: Int = 0) -> [String] {
    guard let url, let document = PDFDocument(url: url), let text = quietly({ withExtendedLifetime(document) { document.page(at: page)?.attributedString } }) else { return [] }
    var found: [String] = []
    text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
        let words = (text.string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        if let font = value as? NSFont, !words.isEmpty { found.append("\(words)=\(font.fontName) \(Int(font.pointSize.rounded()))") }
    }
    return found
}

/// Whether a page shows ink of about that colour anywhere.
private func shows(_ page: Bitmap?, red: Int, green: Int, blue: Int) -> Bool {
    guard let page else { return false }
    for index in stride(from: 0, to: page.bytes.count, by: 4) {
        if abs(Int(page.bytes[index]) - red) < 40, abs(Int(page.bytes[index + 1]) - green) < 40, abs(Int(page.bytes[index + 2]) - blue) < 40 { return true }
    }
    return false
}

private func checkDocumentsToPDF() {
    let folder = Fixture.folder.appendingPathComponent("documents", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func face(_ name: String, _ size: CGFloat) -> NSFont { NSFont(name: name, size: size) ?? .systemFont(ofSize: size) }
    let body = face("TimesNewRomanPSMT", 12)
    func sample(paragraphs: Int = 0) -> NSMutableAttributedString {
        let text = NSMutableAttributedString()
        func add(_ words: String, _ look: [NSAttributedString.Key: Any]) { text.append(NSAttributedString(string: words, attributes: look)) }
        add("A Heading In Georgia\n", [.font: face("Georgia-Bold", 24)])
        add("Plain words, ", [.font: body])
        add("bold words", [.font: face("TimesNewRomanPS-BoldMT", 12)])
        add(", ", [.font: body])
        add("italic words", [.font: face("TimesNewRomanPS-ItalicMT", 12)])
        add(" and ", [.font: body])
        add("red words", [.font: body, .foregroundColor: NSColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 1)])
        add(".\n", [.font: body])
        for number in 0..<paragraphs { add("Paragraph \(number + 1) of a long document, with enough words in it to fill a line and run on to the next one, and then to fill that line too and run on to a third, whatever the margins are.\n", [.font: body]) }
        add("The last words.\n", [.font: body])
        return text
    }
    func write(_ text: NSAttributedString, _ name: String, _ type: NSAttributedString.DocumentType) -> URL {
        let url = folder.appendingPathComponent(name)
        try? text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type]).write(to: url)
        return url
    }
    let rtf = write(sample(), "letter.rtf", .rtf), docx = write(sample(), "letter.docx", .officeOpenXML)
    let odt = write(sample(), "letter.odt", .openDocument), doc = write(sample(), "letter.doc", .docFormat)
    let long = write(sample(paragraphs: 120), "long.docx", .officeOpenXML), longer = write(sample(paragraphs: 400), "longer.rtf", .rtf)
    // A document with a list, a table, a link and a picture, kept as RTFD (a folder with the picture in it).
    let green = folder.appendingPathComponent("green.png")
    if let picture = flat(240, 120, red: 0.1, green: 0.6, blue: 0.2) { try? Picture.save(picture, to: green, as: .png) }
    let rich = sample()
    let list = NSTextList(markerFormat: NSTextList.MarkerFormat("{decimal}."), options: 0), item = NSMutableParagraphStyle()
    item.textLists = [list]
    for words in ["First item", "Second item"] { rich.append(NSAttributedString(string: words + "\n", attributes: [.font: body, .paragraphStyle: item])) }
    let table = NSTextTable()
    table.numberOfColumns = 2
    for (index, words) in ["Cell A", "Cell B", "Cell C", "Cell D"].enumerated() {
        let block = NSTextTableBlock(table: table, startingRow: index / 2, rowSpan: 1, startingColumn: index % 2, columnSpan: 1)
        block.setBorderColor(.black)
        block.setWidth(1, type: .absoluteValueType, for: .border)
        block.setWidth(4, type: .absoluteValueType, for: .padding)
        let style = NSMutableParagraphStyle()
        style.textBlocks = [block]
        rich.append(NSAttributedString(string: words + "\n", attributes: [.font: body, .paragraphStyle: style]))
    }
    rich.append(NSAttributedString(string: "Linked words", attributes: [.font: body, .link: URL(string: "https://example.com/")!]))
    rich.append(NSAttributedString(string: "\n", attributes: [.font: body]))
    if let data = try? Data(contentsOf: green) {
        let wrapper = FileWrapper(regularFileWithContents: data)
        wrapper.preferredFilename = "green.png"
        rich.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
    }
    rich.append(NSAttributedString(string: "\nAfter the picture.\n", attributes: [.font: body]))
    let rtfd = folder.appendingPathComponent("rich.rtfd")
    try? rich.fileWrapper(from: NSRange(location: 0, length: rich.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]).write(to: rtfd, options: .atomic, originalContentsURL: nil)
    let plain = Fixture.text("documents/notes.txt", "Plain text, line one.\n\nName      Count\nApples        3\n\nGr\u{FC}\u{DF}e, caf\u{E9}, \u{3053}\u{3093}\u{306B}\u{3061}\u{306F}.\n")
    let markdown = Fixture.text("documents/readme.md", "# Title here\n\nA paragraph with **bold words** and *italic words* and a [link](https://example.com/).\n\n- First item\n- Second item\n\n1. Step one\n2. Step two\n\n| Name | Count |\n|------|------:|\n| Apples | 3 |\n\n![Green](green.png)\n\n![Far away](http://dotbelt.invalid/far.png)\n\nThe last words.\n")
    // A web page whose far-away parts are on a site on this Mac, which keeps a list of what it is asked for.
    let site = LocalSite()
    let far = "http://127.0.0.1:\(site?.port ?? 9)"
    site?.serve("/style.css", .init(type: "text/css", body: Data("h1 { color: #00aa88; }".utf8)))
    site?.serve("/remote.png", .init(type: "image/png", body: flatPNG(50, 50, red: 0.9, green: 0, blue: 0.9)))
    site?.serve("/code.js", .init(type: "text/javascript", body: Data("document.title = 'Changed';".utf8)))
    let source = "<html><head><title>A Page</title><link rel=\"stylesheet\" href=\"\(far)/style.css\"><style>.red { color: #cc0000; } .side { float: right; width: 150px; background: #ffe680; }</style></head><body><h1>Heading One</h1><div class=\"side\">Set to the right</div><p>Plain words, <b>bold words</b>, <i>italic words</i> and <span class=\"red\">red words</span>. Caf\u{E9}.</p><ul><li>First item</li><li>Second item</li></ul><table border=\"1\"><tr><td>Cell A</td><td>Cell B</td></tr></table><p><img src=\"green.png\" width=\"240\" height=\"120\"></p><p><img src=\"\(far)/remote.png\" width=\"50\" height=\"50\"></p><p><a href=\"https://example.com/\">Linked words</a> and <a href=\"notes.txt\">a file beside it</a></p><script src=\"\(far)/code.js\"></script><p id=\"made\">Scripts: none ran.</p><script>document.getElementById('made').textContent = 'Scripts: one ran.';</script><p>The last words.</p></body></html>"
    let page = Fixture.text("documents/page.html", source)
    site?.serve("/page.html", .init(body: Data(source.replacingOccurrences(of: "green.png", with: "\(far)/remote.png").utf8)))
    let empty = Fixture.text("documents/empty.txt", ""), fake = Fixture.text("documents/fake.docx", "this is not a Word document")
    let kept = Kept([rtf, docx, odt, doc, long, longer, plain, markdown, page, empty, fake, green])
    let beside = listing(folder)

    // Word, RTF and OpenDocument: the words, the fonts, bold and italic, sizes and colours.
    let said = "A Heading In Georgia\nPlain words, bold words, italic words and red words.\nThe last words."
    for (name, file) in [("RTF", rtf), ("Word (.docx)", docx), ("OpenDocument", odt), ("Word (.doc)", doc)] {
        let made = live(DocumentsToPDF(), [file]).first
        let faces = fonts(made?.file), sheet = shown(made?.file), close = shown(made?.file, dots: 216)
        check(made?.note == "1 page" && made?.file?.lastPathComponent == "letter.pdf" && words(made?.file) == [said] && pageSizes(made?.file) == ["595x842"], "Documents to PDF saves a \(name) document as a PDF of one A4 page with all its words")
        check(faces == ["A Heading In Georgia=Georgia-Bold 24", "Plain words,=TimesNewRomanPSMT 12", "bold words=TimesNewRomanPS-BoldMT 12", ",=TimesNewRomanPSMT 12", "italic words=TimesNewRomanPS-ItalicMT 12", "and red words.\nThe last words.=TimesNewRomanPSMT 12"], "its fonts and sizes are kept, bold is still bold and italic still italic: \(faces.prefix(3))")
        check(shows(close, red: 204, green: 0, blue: 0) && sheet?.ink.map { abs($0.left - 72) <= 3 && $0.top >= 72 && $0.top < 84 && $0.right < 523 } == true, "red words are still red, and the words start an inch from the left and the top: \(sheet?.ink.map { "\($0.left),\($0.top)" } ?? "none")")
    }

    // Paper and margins.
    var papers: [String] = [], edges: [Int] = []
    for paper in ["a4", "letter"] { papers += pageSizes(go(DocumentsToPDF(), [rtf], ["paper": paper]).first?.file) }
    for margin in ["narrow", "normal", "wide"] {
        let made = go(DocumentsToPDF(), [longer], ["paper": "letter", "margin": margin]).first?.file, box = shown(made)?.ink
        edges += [box?.left ?? 0, box?.top ?? 0, 612 - (box?.right ?? 0), 792 - (box?.bottom ?? 0), words(made).count]
    }
    check(papers == ["595x842", "612x792"], "A4 and Letter give pages of those sizes: \(papers)")
    func clear(_ from: Int, _ margin: Int) -> Bool {
        ((margin - 2)..<(margin + 18)).contains(edges[from]) && (margin..<(margin + 18)).contains(edges[from + 1]) && (margin..<(margin + 60)).contains(edges[from + 2]) && (margin..<(margin + 20)).contains(edges[from + 3])
    }
    check(clear(0, 36) && clear(5, 72) && clear(10, 108), "Narrow, Normal and Wide leave half an inch, an inch and an inch and a half clear on every side: \(edges)")
    check(edges[4] < edges[9] && edges[9] < edges[14], "and the wider the margins, the more pages the same words take: \(edges[4]), \(edges[9]), \(edges[14])")

    // Long documents.
    let many = live(DocumentsToPDF(), [long, longer], ["paper": "letter"])
    let counts = many.map { $0.file.flatMap { PDFDocument(url: $0) }?.pageCount ?? 0 }
    check(counts.count == 2 && counts[0] > 3 && counts[1] > counts[0] * 2 && many[1].note == "\(counts[1]) pages", "a long document runs over many pages, and a longer one over more: \(counts)")
    let all = many.last?.file.flatMap { PDFDocument(url: $0) }?.string ?? ""
    check((1...400).allSatisfy { all.contains("Paragraph \($0) of a long document") } && all.hasPrefix("A Heading In Georgia") && all.contains("The last words."), "every one of its 400 paragraphs is there, first to last")
    let inner = many.last?.file.flatMap { shown($0, page: 3)?.ink }
    check(inner.map { $0.left >= 72 && $0.left < 76 && $0.top >= 72 && $0.top < 86 && $0.bottom <= 720 && $0.bottom > 690 } == true, "a page in the middle is full from the top margin to the bottom one: \(inner.map { "\($0.top) to \($0.bottom)" } ?? "none")")

    // A list, a table, a link and a picture.
    let full = go(DocumentsToPDF(), [rtfd]).first
    let fullPage = shown(full?.file, dots: 216), text = words(full?.file).first ?? ""
    func pictures(_ file: URL?) -> [String] { Set(inside(file).map { "\($0.width)x\($0.height)" }).sorted() }
    check(full?.file?.lastPathComponent == "rich.pdf" && text.contains("1. First item\n2. Second item") && text.contains("Cell A Cell B\nCell C Cell D"), "a numbered list keeps its numbers and a table keeps its rows side by side: \(text.replacingOccurrences(of: "\n", with: " | ").suffix(110))")
    check(pictures(full?.file) == ["240x120"] && shows(fullPage, red: 26, green: 153, blue: 51), "a picture in the document is still there, at its size and in its colour")
    check(webLinks(full?.file) == ["https://example.com/"] && PDFDocument(url: full?.file ?? rtf).map { $0.page(at: 0)?.annotations.count } == 1 && shows(fullPage, red: 13, green: 77, blue: 191), "a link is blue and still leads where it led")
    let within = go(DocumentsToPDF(), [rtfd.appendingPathComponent("TXT.rtf")]).first
    check(within?.file?.lastPathComponent == "rich.pdf" && pictures(within?.file) == ["240x120"], "handed the words file from inside an RTFD document, it converts the whole document, picture and all")

    // Plain text and Markdown.
    let typed = go(DocumentsToPDF(), [plain]).first
    check(words(typed?.file) == ["Plain text, line one.\nName Count\nApples 3\nGr\u{FC}\u{DF}e, caf\u{E9}, \u{3053}\u{3093}\u{306B}\u{3061}\u{306F}."] && fonts(typed?.file).first?.contains("Menlo") == true, "plain text is set in a typewriter face so its columns line up, accents and Japanese included: \(words(typed?.file)) \(fonts(typed?.file).first ?? "")")
    let marked = go(DocumentsToPDF(), [markdown]).first, look = fonts(marked?.file)
    let read = words(marked?.file).first ?? ""
    check(read.hasPrefix("Title here\nA paragraph with bold words and italic words and a link.\n\u{2022} First item\n\u{2022} Second item\n1. Step one\n2. Step two\nName Count\nApples 3") && read.hasSuffix("The last words."), "Markdown becomes a heading, a paragraph, lists and a table: \(read.replacingOccurrences(of: "\n", with: " | ").prefix(120))")
    check(look.first == "Title here=HelveticaNeue-Bold 24" && look.contains("bold words=HelveticaNeue-Bold 11") && look.contains("italic words=HelveticaNeue-Italic 11"), "its heading is large and bold, and **bold** and *italic* are: \(look.prefix(4))")
    check(pictures(marked?.file) == ["240x120"] && !read.contains("Far away") && webLinks(marked?.file) == ["https://example.com/"], "a picture beside the Markdown file is shown, one on the internet is left out, and the link works")

    // A web page, from the main thread and from another, with nothing fetched.
    let asking = try? WebPDF.save(page: URL(string: far + "/page.html") ?? page, into: scratch.appendingPathComponent("out/documents-asked", isDirectory: true))
    let heard = site?.asked ?? []
    check(asking != nil && Set(heard) == ["/page.html", "/style.css", "/remote.png", "/code.js"], "(the same page loaded from the site, with nothing stopping it, does ask for its far-away parts, and that is heard: \(heard.sorted()))")
    let web = run(DocumentsToPDF(), [page]).first, webText = words(web?.file).first ?? ""
    check(Thread.isMainThread && web?.failed == false && web?.note == "1 page" && webText == "Heading One\nPlain words, bold words, italic words and red words. Caf\u{E9}.\nFirst item\nSecond item\nSet to the right\nCell A Cell B\nLinked words and a file beside it\nScripts: none ran.\nThe last words.", "a web page is converted when the tool is run on the main thread, accents and all, and its own scripts do not run: \(webText.replacingOccurrences(of: "\n", with: " | ").prefix(90))")
    let webFaces = fonts(web?.file), webPage = shown(web?.file, dots: 216), flat = shown(web?.file)
    check(webFaces.contains { $0.hasPrefix("bold words=") && $0.contains("Bold") } && webFaces.contains { $0.hasPrefix("italic words=") && $0.contains("Italic") } && shows(webPage, red: 204, green: 0, blue: 0), "its bold, italic and red words are bold, italic and red")
    let side = patch(flat, red: 255, green: 230, blue: 128), heading = flat?.ink
    check(side.map { $0.right > 500 && $0.right <= 523 && $0.left > 380 } == true && heading.map { $0.left >= 72 && $0.left < 84 && $0.top >= 72 } == true && !shows(webPage, red: 0, green: 170, blue: 136), "it is laid out as its styles say, inside the margins, with a box set to the right; the stylesheet on the internet is not used: \(side.map { "\($0.left) to \($0.right)" } ?? "none")")
    check(pictures(web?.file) == ["240x120"] && shows(webPage, red: 26, green: 153, blue: 51) && !shows(webPage, red: 230, green: 0, blue: 230), "the picture beside it is in the PDF, and the one on the internet is left out: \(pictures(web?.file))")
    check(webLinks(web?.file) == ["https://example.com/"], "its link to the internet works, and its link to a file on this Mac is left off, since it would only say where the file was: \(webLinks(web?.file).sorted())")
    let away = live(DocumentsToPDF(), [page, rtf, page])
    check(away.count == 3 && away.allSatisfy { !$0.failed } && words(away.first?.file) == words(web?.file) && words(away.last?.file) == words(web?.file) && words(away[1].file) == [said], "and when it is run away from the main thread, as the app does, two web pages and a document side by side")
    let both = run(DocumentsToPDF(), [page, rtf, page])
    check(both.count == 3 && both.allSatisfy { !$0.failed } && words(both.last?.file) == words(web?.file), "several files with web pages among them also work from the main thread, where they go in turn")
    check(site != nil && site?.asked == heard, "in all of that nothing was asked of the site: \((site?.asked.count ?? 0) - heard.count) requests")
    site?.stop()

    let none = watched(DocumentsToPDF(), [empty, fake, rtf])
    check(none.made?.count == 3 && none.made?[0].note == "empty.txt is empty." && none.made?[1].failed == true && none.made?[1].note.hasPrefix("fake.docx could not be read.") == true && none.made?[2].failed == false && listing(none.folder) == ["letter.pdf"], "an empty file and a file that is not what its name says fail by themselves, in plain words: \(none.made?[1].note ?? "")")
    let halted = watched(DocumentsToPDF(), [longer], stopAfter: 3)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")
    let dozen = (1...12).map { write(sample(paragraphs: $0 * 9), "crowd-\($0).rtf", .rtf) }
    let together = go(DocumentsToPDF(), dozen)
    var same = together.count == 12
    for (number, output) in together.enumerated() where same {
        let alone = go(DocumentsToPDF(), [dozen[number]]).first
        same = !output.failed && output.note == alone?.note && words(output.file) == words(alone?.file) && words(output.file).joined().contains("Paragraph \((number + 1) * 9) of")
    }
    check(same, "a dozen documents converted at once each come out as they do alone")
    check(kept.same && listing(folder).filter { !$0.hasPrefix("crowd-") } == beside, "Documents to PDF leaves the originals alone")
}

// MARK: - Page order

/// A picture as plain numbers, see-through parts included: red, green, blue and how solid, for each
/// dot, top row first. The colours are the ink's own, not dimmed by how solid it is.
private struct Clear {
    let width: Int, height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage?) {
        guard let image, image.width > 0, image.height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        (width, height, self.bytes) = (image.width, image.height, bytes)
    }

    func at(_ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int, solid: Int) {
        let index = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        let solid = Int(bytes[index + 3])
        guard solid > 0 else { return (0, 0, 0, 0) }
        return (Int(bytes[index]) * 255 / solid, Int(bytes[index + 1]) * 255 / solid, Int(bytes[index + 2]) * 255 / solid, solid)
    }

    /// How many dots in a hundred have any ink at all.
    var inked: Int {
        var count = 0
        for index in stride(from: 3, to: bytes.count, by: 4) where bytes[index] > 40 { count += 1 }
        return count * 100 / (width * height)
    }
}

/// A picture laid on white, as a page shows it.
private func onWhite(_ image: CGImage?) -> Bitmap? {
    guard let image else { return nil }
    return canvas(image.width, image.height) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
}

private func checkPageOrder() {
    let five = Fixture.pdf("order.pdf", pages: 5), hand = handmade("order-hand.pdf"), bound = limited("order-limited.pdf")
    let locked = Fixture.pdf("order-locked.pdf", pages: 3, password: "secret"), newer = modern("order-modern.pdf")
    let kept = Kept([five, hand, bound, locked, newer])
    let folder = scratch.appendingPathComponent("out/order", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func save(_ source: URL, _ steps: [PageOrder.Step], _ name: String, password: String = "") -> (file: URL, error: String?) {
        let place = folder.appendingPathComponent(name)
        do {
            try PageOrder.save(source, password: password, steps: steps, to: place)
            return (place, nil)
        } catch {
            return (place, error.localizedDescription)
        }
    }
    func steps(_ pages: [Int]) -> [PageOrder.Step] { pages.map { PageOrder.Step(page: $0) } }

    let moved = save(five, steps([2, 0, 4, 1, 3]), "moved.pdf")
    check(moved.error == nil && words(moved.file) == ["Page 3", "Page 1", "Page 5", "Page 2", "Page 4"], "Page order saves the pages in the order asked: \(words(moved.file))")
    let fewer = save(five, steps([4, 0, 0]), "fewer.pdf")
    check(words(fewer.file) == ["Page 5", "Page 1", "Page 1"], "pages left out are gone, and a page asked for twice is there twice: \(words(fewer.file))")
    let spun = save(five, [.init(page: 0, turn: 90), .init(page: 1, turn: 270), .init(page: 2, turn: 180), .init(page: 3), .init(page: 4, turn: 450)], "spun.pdf")
    check(turns(spun.file) == [90, 270, 180, 0, 90] && words(spun.file) == (1...5).map { "Page \($0)" }, "each page is turned as its step says: \(turns(spun.file))")
    let same = go(RotatePDF(), [five], ["pages": "1"]).first?.file
    check((shown(spun.file)?.distance(to: shown(same)) ?? 255) == 0 && shown(spun.file)?.width == 792, "a page turned a quarter turn looks just as Rotate PDF leaves it, on its side")
    let more = save(hand, [.init(page: 1, turn: 90), .init(page: 0, turn: 270), .init(page: 1, turn: 270)], "more.pdf")
    check(turns(more.file) == [180, 270, 0], "a turn is added to the turn a page already has, for a second copy of it too: \(turns(more.file))")

    // Links, a form field, a note and the outline.
    let back = save(hand, steps([2, 1, 0]), "back.pdf")
    check(words(back.file) == ["Third page words", "Second page words", "First page words"] && (1...3).map { number in shown(back.file, page: number).map { "\($0.width)x\($0.height)" } ?? "" } == ["400x600", "792x612", "612x792"], "turned and cropped pages keep their shape when they are moved")
    check(ties(back.file) == #"["p2 Text A note", "p3 link to page 1", "p3 link to page 2", "p3 link to https://example.com/", "p3 field name=Typed"] ["Start>3", "End>1"] Hand Made"#, "links follow their pages to the new places, and the form field, note, outline and title are kept: \(ties(back.file))")
    let short = save(hand, steps([0, 1]), "short.pdf")
    check(ties(short.file) == #"["p1 link to page 2", "p1 link to https://example.com/", "p1 field name=Typed", "p2 Text A note"] ["Start>1"] Hand Made"#, "with page 3 gone, the outline entry and the link that led to it are gone and the rest stay: \(ties(short.file))")
    let before = (try? Data(contentsOf: hand))?.range(of: Data("Third page words".utf8)) != nil, still = (try? Data(contentsOf: short.file))?.range(of: Data("Third page words".utf8)) != nil
    check(before && !still && (try? Data(contentsOf: short.file))?.range(of: Data("(Second page words) Tj".utf8)) != nil, "what was on the page that is gone is not in the new file at all, and the pages that are kept are in it as they were written")
    let swapped = save(newer, [.init(page: 1, turn: 90), .init(page: 0)], "swapped.pdf")
    check(swapped.error == nil && words(swapped.file) == ["Modern second page", "Modern first page"] && turns(swapped.file) == [0, 0] && swapped.file.bytes < 2_000, "a PDF of the newer kind, with its entries packed and squeezed, is rearranged the same way and stays small (\(swapped.file.bytes) bytes)")
    let twin = save(hand, steps([0, 0]), "twin.pdf")
    check(words(twin.file) == ["First page words", "First page words"] && ties(twin.file).contains("p2 link to https://example.com/") && ties(twin.file).contains("p2 field name=Typed"), "the second copy of a page has the page's link and form field too: \(ties(twin.file))")

    let opened = save(locked, steps([2, 0]), "opened.pdf", password: "secret")
    let again = PDFDocument(url: opened.file)
    check(opened.error == nil && again?.isLocked == true && again?.unlock(withPassword: "secret") == true && words(opened.file, password: "secret") == ["Page 3", "Page 1"], "a locked PDF is rearranged with its password, and the result is locked with the same one")

    func refused(_ source: URL, _ steps: [PageOrder.Step], password: String = "") -> String {
        let made = save(source, steps, "refused.pdf", password: password)
        return FileManager.default.fileExists(atPath: made.file.path) ? "left a file" : (made.error ?? "saved")
    }
    check(refused(five, []) == "Keep at least one page." && refused(five, steps([0, 5])) == "order.pdf has 5 pages, and a page past the end was asked for." && refused(five, [.init(page: 0, turn: 45)]) == "Pages can only be turned by quarter turns.", "no pages, a page past the end and a turn that is not a quarter turn are refused: \(refused(five, steps([0, 5])))")
    check(refused(locked, steps([0])) == "order-locked.pdf needs a password. Unlock it first." && refused(locked, steps([0]), password: "nope") == "That is not the password for order-locked.pdf." && refused(bound, steps([1, 0])) == "order-limited.pdf does not allow its pages to be rearranged.", "a locked PDF, a wrong password and a PDF whose owner forbids rearranging are refused: \(refused(bound, steps([1, 0])))")
    let onto = (try? PageOrder.save(five, steps: steps([1, 0]), to: five)) == nil
    check(onto && words(five) == (1...5).map { "Page \($0)" }, "it will not save over the PDF it was given")

    // The small pictures of pages.
    let document = PDFDocument(url: hand)
    let small = (0..<3).map { index in document?.page(at: index).flatMap { PageOrder.thumbnail($0, side: 100, scale: 2) } }
    check(small.map { "\($0?.width ?? 0)x\($0?.height ?? 0)" } == ["155x200", "200x155", "133x200"], "a page's small picture is 200 dots on its longer side at 2 dots to the point, in the page's own shape, turned and cropped as it is seen: \(small.map { "\($0?.width ?? 0)x\($0?.height ?? 0)" })")
    var near: [Double] = []
    for (index, image) in small.enumerated() {
        let longer = CGFloat(max(shown(hand, page: index + 1)?.width ?? 1, shown(hand, page: index + 1)?.height ?? 1))
        near.append(onWhite(image)?.distance(to: shown(hand, page: index + 1, dots: 72 * 200 / longer)) ?? 255)
    }
    let sideways = onWhite(small[1])
    // (The turned page's note is drawn too, as Preview shows it, a little to the left of the words.)
    check(near.allSatisfy { $0 < 3 } && sideways?.isWhite(2, 2) == true && sideways?.ink.map { $0.left > 140 } == true, "it shows the page on white, the right way up: the turned page's words run down its right side (\(near.map { String(format: "%.1f", $0) }) of 255 from the page itself)")
    check(document?.page(at: 0).flatMap { PageOrder.thumbnail($0, side: 0, scale: 2) } == nil, "a picture of no size is not made")
    // Many at once, away from the main thread, from the pages of one PDF.
    let held = Held<Int>(), done = DispatchSemaphore(value: 0), lock = NSLock()
    Thread.detachNewThread {
        var alike = 0
        DispatchQueue.concurrentPerform(iterations: 36) { turn in
            guard let page = document?.page(at: turn % 3), let image = PageOrder.thumbnail(page, side: 100, scale: 2) else { return }
            let matches = onWhite(image)?.distance(to: onWhite(small[turn % 3])) == 0
            lock.lock()
            if matches, !Thread.isMainThread { alike += 1 }
            lock.unlock()
        }
        held.value = alike
        done.signal()
    }
    done.wait()
    check(held.value == 36, "36 small pictures made at once on other threads from one PDF all come out right: \(held.value ?? 0)")
    check(kept.same, "Page order leaves the originals alone")
}

// MARK: - Signature

private func checkSignature() {
    // Drawn: a zigzag and a dot, on a pad 400 by 160.
    let zigzag = [CGPoint(x: 40, y: 120), CGPoint(x: 120, y: 40), CGPoint(x: 200, y: 120), CGPoint(x: 280, y: 40), CGPoint(x: 360, y: 120)]
    let drawn = Clear(Signature.drawn([zigzag, [CGPoint(x: 380, y: 30)]], in: CGSize(width: 400, height: 160), ink: 0x1A237E, scale: 2))
    // The ink runs from 40 to 380 across and 30 to 120 down; the pen is 3.56 wide and the margin 5.33.
    check(drawn.map { abs($0.width - 702) <= 2 && abs($0.height - 202) <= 2 } == true, "a drawn signature is cut down to its ink with a small margin: \(drawn?.width ?? 0)x\(drawn?.height ?? 0) dots from a pad of 800x320")
    let start = drawn?.at(11, (drawn?.height ?? 0) - 11), dot = drawn?.at(691, 11), corner = drawn?.at(1, 1)
    check(start.map { $0.solid > 240 && abs($0.red - 26) < 6 && abs($0.green - 35) < 6 && abs($0.blue - 126) < 6 } == true && (dot?.solid ?? 0) > 200 && corner?.solid == 0, "the line is in the ink colour asked for, a single touch leaves a dot, and the background is see-through: \(start.map { "\($0)" } ?? "")")
    // The pen turned at 120, 40; a smoothed line rounds that corner and peaks lower, at 129, 67.
    let peak = drawn?.at(Int((128.9 - 34.67) * 2), Int((66.7 - 24.67) * 2)), tip = drawn?.at(Int((120 - 34.67) * 2), Int((40 - 24.67) * 2))
    check((peak?.solid ?? 0) > 240 && tip?.solid == 0, "the line is smoothed through the points: a sharp turn of the pen comes out as a curve")
    check(Signature.drawn([], in: CGSize(width: 400, height: 160), ink: 0, scale: 2) == nil && Signature.drawn([[]], in: CGSize(width: 400, height: 160), ink: 0, scale: 2) == nil, "no strokes make no picture")

    // Typed.
    let styles = Signature.styles
    let typed = styles.indices.map { Clear(Signature.typed("Ada Lovelace", style: $0, ink: 0x000000, scale: 2)) }
    print("     handwriting styles on this Mac: \(styles.joined(separator: ", "))")
    check(styles.count >= 3 && Set(styles).count == styles.count && typed.allSatisfy { $0 != nil }, "a typed signature can be set in \(styles.count) handwriting fonts that are on this Mac")
    check(typed.allSatisfy { picture in picture.map { $0.at(1, 1).solid == 0 && $0.inked > 3 && $0.inked < 60 && $0.width > $0.height } == true } && Set(typed.map { "\($0?.width ?? 0)x\($0?.height ?? 0)" }).count == styles.count, "each is a wide see-through picture of dark writing, and no two styles give the same one: \(typed.prefix(3).map { "\($0?.width ?? 0)x\($0?.height ?? 0)" })")
    let longer = Clear(Signature.typed("Augusta Ada King, Countess of Lovelace", style: 0, ink: 0xB00020, scale: 2))
    var reds = 0
    if let longer { for x in stride(from: 0, to: longer.width, by: 3) { for y in stride(from: 0, to: longer.height, by: 3) where longer.at(x, y).solid > 250 && longer.at(x, y).red > 160 && longer.at(x, y).blue < 50 { reds += 1 } } }
    check((longer?.width ?? 0) > (typed.first??.width ?? Int.max) * 2 && reds > 50, "a longer name makes a wider picture, in the ink colour asked for")
    check(Signature.typed("  ", style: 0, ink: 0, scale: 2) == nil && Signature.typed("Ada", style: styles.count, ink: 0, scale: 2) == nil && Signature.typed("Ada", style: -1, ink: 0, scale: 2) == nil, "an empty name or a style that is not there makes no picture")

    // Lifted from a photo: paper lit brightly at the left and dimly at the right, with a firm blue
    // line across both and a faint pencil line at the bright end.
    let width = 1200, height = 800
    var photo = [UInt8](repeating: 255, count: width * height * 4)
    let lines = canvas(width, height) { context in
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(9)
        context.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.addLines(between: [CGPoint(x: 200, y: 300), CGPoint(x: 400, y: 500), CGPoint(x: 600, y: 300), CGPoint(x: 800, y: 500), CGPoint(x: 1000, y: 300)])
        context.strokePath()
        context.setStrokeColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.addLines(between: [CGPoint(x: 250, y: 520), CGPoint(x: 350, y: 520)])
        context.strokePath()
    }
    for y in 0..<height {
        for x in 0..<width {
            let light = 240 - 130 * Double(x) / Double(width)
            let mark = lines?.at(x, y)[0] ?? 255
            // Black in the drawing is firm ink, grey is pencil: the paper shows three quarters through.
            let ink: [Double] = mark < 60 ? [0.08, 0.12, 0.38] : (mark < 200 ? [0.75, 0.75, 0.75] : [1, 0.99, 0.96])
            for channel in 0..<3 { photo[(y * width + x) * 4 + channel] = UInt8(light * ink[channel]) }
        }
    }
    let taken = CGDataProvider(data: Data(photo) as CFData).flatMap {
        CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    let lifted = Clear(taken.flatMap { Signature.lifted(from: $0) })
    // The ink runs from 195 to 1005 across and 295 to 525 up; the margin is 24.
    check(lifted.map { abs($0.width - 858) <= 8 && abs($0.height - 278) <= 8 } == true, "ink lifted from a photo is cut down to the ink: \(lifted?.width ?? 0)x\(lifted?.height ?? 0) from a photo of 1200x800")
    // Places in the lifted picture, from where they were in the photo (which is drawn from the bottom up).
    func there(_ x: Int, _ y: Int) -> (red: Int, green: Int, blue: Int, solid: Int) {
        lifted?.at(x - (195 - 24), (height - y) - (height - 525 - 24)) ?? (0, 0, 0, 0)
    }
    let bright = there(300, 400), dim = there(900, 400), paperLeft = there(300, 320), paperRight = there(960, 480)
    check(paperLeft.solid == 0 && paperRight.solid == 0 && there(600, 500).solid == 0, "the paper is see-through at the bright end and at the dim end, where it was darker than pencil is at the bright end")
    check(bright.solid > 250 && dim.solid > 250 && bright.red < 40 && dim.red < 40 && bright.blue > 70 && dim.blue > 70 && abs(bright.blue - dim.blue) < 20, "firm ink is solid and keeps its dark blue under both lights: \(bright) and \(dim)")
    let pencil = there(300, 520)
    check(pencil.solid > 40 && pencil.solid < 160, "a faint pencil line stays faint: \(pencil.solid) of 255 solid")
    let blank = flat(600, 400, red: 0.9, green: 0.9, blue: 0.88)
    check(blank != nil && blank.flatMap { Signature.lifted(from: $0) } == nil, "a photo of bare paper gives no picture")

    // Onto pages.
    let hand = handmade("sign-hand.pdf"), bound = limited("sign-limited.pdf"), locked = Fixture.pdf("sign-locked.pdf", pages: 2, password: "secret")
    let kept = Kept([hand, bound, locked])
    let folder = scratch.appendingPathComponent("out/sign", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func stamp(_ marks: [Signature.Mark], on source: URL, _ name: String, password: String = "") -> (file: URL, error: String?) {
        let place = folder.appendingPathComponent(name)
        do {
            try Signature.stamp(marks, on: source, password: password, to: place)
            return (place, nil)
        } catch {
            return (place, error.localizedDescription)
        }
    }
    func box(_ before: URL, _ after: URL, page: Int, password: String? = nil) -> String {
        changed(shown(before, page: page, password: password), shown(after, page: page, password: password)).map { "\($0.left),\($0.top)-\($0.right),\($0.bottom)" } ?? "nothing"
    }
    guard let block = flat(90, 30, red: 0.1, green: 0.2, blue: 0.8), let name = Signature.typed("Ada Lovelace", style: 0, ink: 0x101060, scale: 2) else {
        check(false, "the pictures to sign with could be made")
        return
    }
    // A solid block shows exactly where a picture lands. Boxes are in points from the bottom left of the
    // page as seen; the pictures of pages below count dots from the top left.
    let marks = [
        Signature.Mark(page: 0, box: CGRect(x: 300, y: 200, width: 180, height: 60), picture: block),
        Signature.Mark(page: 1, box: CGRect(x: 500, y: 100, width: 120, height: 40), picture: block),
        Signature.Mark(page: 2, box: CGRect(x: 50, y: 500, width: 100, height: 30), picture: block),
        Signature.Mark(page: 2, box: CGRect(x: 200, y: 100, width: 150, height: 150 * CGFloat(name.height) / CGFloat(name.width)), picture: name),
    ]
    let signed = stamp(Array(marks.prefix(3)), on: hand, "signed.pdf")
    let landed = (1...3).map { box(hand, signed.file, page: $0) }
    check(signed.error == nil && landed == ["300,532-479,591", "500,472-619,511", "50,70-149,99"], "a picture stamped on a page fills the box asked for and nothing outside it changes, on a plain page, a turned page and a cropped one: \(landed)")
    let inner = shown(signed.file, page: 2)
    check([inner?.at(501, 473), inner?.at(560, 490), inner?.at(618, 510)].allSatisfy { $0 == [26, 51, 204] }, "every dot inside the box is the picture's ink: \(inner?.at(560, 490) ?? [])")
    check(words(signed.file) == words(hand) && ties(signed.file) == handmadeTies && starts(signed.file, with: hand), "the page's words still read back, its links, form field, note and outline are as they were, and the file is added to, not rewritten")
    let notes = PDFDocument(url: signed.file).map { document in (0..<3).map { document.page(at: $0)?.annotations.count ?? -1 } }
    check(notes == [4, 1, 0], "the signature is part of the page, not a note laid on it: the pages have the notes they had and no more \(notes ?? [])")
    let resaved = folder.appendingPathComponent("resaved.pdf")
    PDFDocument(url: signed.file)?.write(to: resaved)
    check((1...3).allSatisfy { (shown(resaved, page: $0)?.distance(to: shown(signed.file, page: $0)) ?? 255) == 0 } && box(hand, resaved, page: 1) == "300,532-479,591", "opened and saved again by another program's means, it is still there")
    let reader = PDFDocument(url: signed.file), viewed = reader?.page(at: 0).flatMap { PDFToImages.picture(of: $0, dots: 72) }
    check(onWhite(viewed)?.at(390, 560) == [26, 51, 204], "PDFKit, which Preview draws with, shows it too")

    let written = stamp([marks[3]], on: hand, "written.pdf")
    let under = shown(written.file, page: 3), reach = changed(shown(hand, page: 3), under)
    let tall = Int(150 * CGFloat(name.height) / CGFloat(name.width))
    check(reach.map { $0.left >= 200 && $0.right <= 350 && $0.bottom <= 500 && $0.top >= 500 - tall - 1 && $0.right - $0.left > 100 } == true, "a see-through signature lands inside its box: \(reach.map { "\($0.left),\($0.top)-\($0.right),\($0.bottom)" } ?? "nothing")")
    var paper = 0, ink = 0
    for x in 200..<350 { for y in (500 - tall)..<500 { if under?.isWhite(x, y) == true { paper += 1 } else { ink += 1 } } }
    check(paper > ink && ink > 150, "and the page shows through between its lines: \(ink) dots of ink, \(paper) of paper")

    let limitedOne = stamp([marks[0]], on: bound, "limited.pdf")
    check(limitedOne.error == nil && isLimited(limitedOne.file) && box(bound, limitedOne.file, page: 1) == "300,532-479,591" && words(limitedOne.file) == ["Page 1", "Page 2", "Page 3"], "a PDF limited by its owner is signed the other way, keeps its limits and its words, and the picture is where it was asked for")
    let secret = stamp([marks[0]], on: locked, "secret.pdf", password: "secret")
    let reopened = PDFDocument(url: secret.file)
    check(secret.error == nil && reopened?.isLocked == true && reopened?.unlock(withPassword: "secret") == true && box(locked, secret.file, page: 1, password: "secret") == "300,532-479,591" && words(secret.file, password: "secret") == ["Page 1", "Page 2"], "a locked PDF is signed with its password and stays locked with it")

    func refused(_ marks: [Signature.Mark], on source: URL, password: String = "") -> String {
        let made = stamp(marks, on: source, "refused.pdf", password: password)
        return FileManager.default.fileExists(atPath: made.file.path) ? "left a file" : (made.error ?? "saved")
    }
    let past = Signature.Mark(page: 3, box: marks[0].box, picture: block), flatBox = Signature.Mark(page: 0, box: CGRect(x: 10, y: 10, width: 0, height: 20), picture: block)
    check(refused([], on: hand) == "There is no signature to add." && refused([past], on: hand) == "sign-hand.pdf has 3 pages, and a signature was put on a page past the end." && refused([flatBox], on: hand) == "A signature has no size.", "no signature, a page past the end and a box of no size are refused: \(refused([past], on: hand))")
    check(refused([marks[0]], on: locked) == "sign-locked.pdf needs a password. Unlock it first." && refused([marks[0]], on: locked, password: "nope") == "That is not the password for sign-locked.pdf.", "a locked PDF with no password or a wrong one is refused")
    check(kept.same, "signing leaves the originals alone")
}

// MARK: Links and contents kept by Merge, Extract and Split

/// Where the links between pages of a PDF lead, as "from>to" by page number, and where its contents
/// entries lead, as "label>page".
private func leads(_ url: URL?) -> (links: [String], contents: [String], web: Int) {
    guard let url, let document = PDFDocument(url: url) else { return ([], [], 0) }
    var links: [String] = [], contents: [String] = [], web = 0
    for index in 0..<document.pageCount {
        for note in document.page(at: index)?.annotations ?? [] where note.type == "Link" {
            if let page = (note.action as? PDFActionGoTo)?.destination.page ?? note.destination?.page {
                links.append("\(index + 1)>\(document.index(for: page) + 1)")
            } else if note.url != nil || note.action is PDFActionURL {
                web += 1
            }
        }
    }
    func walk(_ item: PDFOutline?) {
        guard let item else { return }
        for index in 0..<item.numberOfChildren {
            let child = item.child(at: index)
            if let page = child?.destination?.page { contents.append("\(child?.label ?? "?")>\(document.index(for: page) + 1)") }
            walk(child)
        }
    }
    walk(document.outlineRoot)
    return (links.sorted(), contents, web)
}

/// Copying pages one at a time, as these three tools once did, sent every link between pages to the
/// first page and lost the contents list.
private func checkLinksKept() {
    section("Links and contents kept")
    let hand = handmade("links-hand.pdf"), plain = Fixture.pdf("links-plain.pdf", pages: 2)
    let before = leads(hand)
    check(before.links == ["1>2", "1>3"] && before.contents == ["Start>1", "End>3"] && before.web == 1, "the PDF to try has links to pages 2 and 3, a web link and two contents entries")

    let merged = run(MergePDF(), [hand, plain, hand]).first?.file, after = leads(merged)
    print("     merged: links \(after.links), contents \(after.contents), web links \(after.web)")
    check(after.links == ["1>2", "1>3", "6>7", "6>8"], "merged, each link still leads to its own page, in the first copy and in the second")
    check(after.contents == ["Start>1", "End>3", "Start>6", "End>8"] && after.web == 2, "and the contents lists of both are kept, and the web links")
    let pages = merged.flatMap { PDFDocument(url: $0) }
    check(pages?.pageCount == 8 && pages?.page(at: 0)?.string == PDFDocument(url: hand)?.page(at: 0)?.string, "with every page and its words")
    check(leads(run(MergePDF(), [plain, plain]).first?.file).links.isEmpty, "PDFs with no links merge as before")

    let kept = leads(run(ExtractPages(), [hand], ["pages": "1,3"]).first?.file)
    check(kept.links == ["1>2"] && kept.contents == ["Start>1", "End>2"] && kept.web == 1, "Extract Pages 1 and 3: the link to page 3 leads to it in its new place, and the link to the page left out is gone")

    let parts = run(SplitPDF(), [hand], ["how": "ranges", "ranges": "1-2, 3"]).first?.file
    let files = ((try? FileManager.default.contentsOfDirectory(at: parts ?? scratch, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
    check(files.count == 2 && leads(files.first).links == ["1>2"] && leads(files.last).links.isEmpty && leads(files.last).contents == ["End>1"], "Split into 1-2 and 3: the link inside the first part still works")
    check(PDFDocument(url: hand)?.pageCount == 3 && leads(hand).links == before.links, "the original is unchanged")
}

// MARK: - Office files and web pages

/// A tiny web site on this Mac, at 127.0.0.1, for the checks to load pages from. It keeps a list of
/// what it was asked for, which is how the checks know what a page fetched and what it did not.
private final class LocalSite {
    struct Answer {
        var type = "text/html; charset=utf-8"
        var body = Data()
        var status = 200
        /// More lines for the top of the answer, each ending "\r\n".
        var extra = ""
        /// Never answers: the caller is left waiting until the site is stopped.
        var silent = false
    }

    private let listener: Int32
    private(set) var port = 0
    private let lock = NSLock()
    private var heard: [String] = []
    private var held: [Int32] = []
    private var answers: [String: Answer] = [:]

    var asked: [String] {
        lock.lock()
        defer { lock.unlock() }
        return heard
    }

    func serve(_ path: String, _ answer: Answer) {
        lock.lock()
        answers[path] = answer
        lock.unlock()
    }

    init?() {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) } }
        guard bound == 0, named == 0, listen(listener, 32) == 0 else { close(listener); return nil }
        port = Int(UInt16(bigEndian: address.sin_port))
        let listener = self.listener
        Thread.detachNewThread { [weak self] in
            while true {
                let caller = accept(listener, nil, nil)
                guard caller >= 0 else { return }
                var quiet: Int32 = 1
                setsockopt(caller, SOL_SOCKET, SO_NOSIGPIPE, &quiet, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { self?.answer(caller) }
            }
        }
    }

    private func answer(_ caller: Int32) {
        var asked = Data(), piece = [UInt8](repeating: 0, count: 4096)
        while asked.range(of: Data("\r\n\r\n".utf8)) == nil {
            let count = read(caller, &piece, piece.count)
            guard count > 0 else { break }
            asked.append(piece, count: count)
        }
        let first = String(decoding: asked, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
        let parts = first.split(separator: " ")
        let path = parts.count > 1 ? String(parts[1]) : ""
        lock.lock()
        heard.append(path)
        let answer = answers[path] ?? Answer(body: Data("Nothing here.".utf8), status: 404)
        if answer.silent { held.append(caller) }
        lock.unlock()
        if answer.silent { return }
        let words = [200: "OK", 302: "Found", 404: "Not Found", 500: "Server Error"][answer.status] ?? "OK"
        var out = Data("HTTP/1.1 \(answer.status) \(words)\r\nContent-Type: \(answer.type)\r\nContent-Length: \(answer.body.count)\r\nConnection: close\r\n\(answer.extra)\r\n".utf8)
        out.append(answer.body)
        out.withUnsafeBytes { _ = write(caller, $0.baseAddress, out.count) }
        close(caller)
    }

    /// Stops the site: nobody is listening at its address any more, and those kept waiting are let go.
    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
        lock.lock()
        for caller in held { close(caller) }
        held = []
        lock.unlock()
    }
}

/// A PNG picture of one flat colour, as bytes.
private func flatPNG(_ width: Int, _ height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
    flat(width, height, red: red, green: green, blue: blue).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } ?? Data()
}

/// The box round every dot of about that colour on a page, counted from the top left.
private func patch(_ page: Bitmap?, red: Int, green: Int, blue: Int, within: Int = 40) -> (left: Int, top: Int, right: Int, bottom: Int)? {
    guard let page else { return nil }
    var left = Int.max, top = Int.max, right = -1, bottom = -1
    for y in 0..<page.height {
        for x in 0..<page.width {
            let index = (y * page.width + x) * 4
            guard abs(Int(page.bytes[index]) - red) < within, abs(Int(page.bytes[index + 1]) - green) < within, abs(Int(page.bytes[index + 2]) - blue) < within else { continue }
            left = min(left, x); top = min(top, y); right = max(right, x); bottom = max(bottom, y)
        }
    }
    return right < 0 ? nil : (left, top, right, bottom)
}

/// Whether a box is that wide and that tall, give or take the dot at each edge that is half its colour.
private func sized(_ box: (left: Int, top: Int, right: Int, bottom: Int)?, _ width: Int, _ height: Int) -> Bool {
    guard let box else { return false }
    return abs(box.right - box.left + 1 - width) <= 1 && abs(box.bottom - box.top + 1 - height) <= 1
}

/// Runs work away from the main thread while the main thread carries on with its own, as in the app.
private func away<Made>(_ work: @escaping () -> Made) -> Made? {
    let held = Held<Made>()
    Thread.detachNewThread { held.value = work() }
    let limit = Date().addingTimeInterval(180)
    while held.value == nil, Date() < limit { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
    return held.value
}

/// Everything in a folder, hidden files too.
private func everything(_ folder: URL?) -> [String] {
    guard let folder else { return [] }
    return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
}

/// What the tools have left in the Mac's folder for temporary files.
private func leftovers() -> [String] {
    everything(FileManager.default.temporaryDirectory).filter { $0.hasPrefix("Dotbelt-") }
}

/// The words under each web link on a page of a PDF, as "words>address".
private func linked(_ url: URL?, page number: Int = 0) -> [String] {
    guard let url, let document = PDFDocument(url: url), let page = document.page(at: number) else { return [] }
    return withExtendedLifetime(document) {
        page.annotations.compactMap { note -> String? in
            guard let address = note.url?.absoluteString else { return nil }
            let words = page.selection(for: note.bounds.insetBy(dx: 1, dy: 3))?.string ?? ""
            return "\(words.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines))>\(address)"
        }
    }
}

private let officeTop = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"#
private let officeTies = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

/// Writes the parts of an Office file into a folder and zips them into one file, as Office does.
private func office(_ name: String, _ parts: [(String, Data)]) -> URL {
    let home = Fixture.folder.appendingPathComponent("office", isDirectory: true)
    let url = home.appendingPathComponent(name), folder = home.appendingPathComponent(name + ".parts", isDirectory: true)
    try? FileManager.default.removeItem(at: folder)
    for (part, data) in parts {
        let place = folder.appendingPathComponent(part)
        try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: place)
    }
    try? FileManager.default.removeItem(at: url)
    let zip = Process()
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    zip.currentDirectoryURL = folder
    zip.arguments = ["-X", "-q", "-r", url.path, "."]
    zip.standardOutput = FileHandle.nullDevice
    zip.standardError = FileHandle.nullDevice
    try? zip.run()
    zip.waitUntilExit()
    try? FileManager.default.removeItem(at: folder)
    return url
}

/// The part of an Office file that says where each numbered tie leads.
private func officeRels(_ items: [(id: String, kind: String, target: String, outside: Bool)]) -> Data {
    var text = officeTop + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
    for item in items {
        text += "<Relationship Id=\"\(item.id)\" Type=\"\(officeTies)/\(item.kind)\" Target=\"\(item.target)\"\(item.outside ? " TargetMode=\"External\"" : "")/>"
    }
    return Data((text + "</Relationships>").utf8)
}

/// The part of an Office file that says what kind each other part is.
private func officeTypes(_ kinds: [(String, String)]) -> Data {
    var text = officeTop + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/>"
    for (part, kind) in kinds { text += "<Override PartName=\"\(part)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(kind)+xml\"/>" }
    return Data((text + "</Types>").utf8)
}

/// A Word file written by hand. Page 1: a heading; a paragraph with a link over two runs of words, a
/// link written as a field whose instruction is split in two and carries a tip, and a link written
/// as a field with another field inside it; a green picture; a second picture that is itself a link;
/// a table of two rows. Then a page break, `paragraphs` more paragraphs, and the last words.
private func wordFile(_ name: String, paragraphs: Int = 0) -> URL {
    func run(_ words: String, _ look: String = "") -> String { "<w:r>\(look.isEmpty ? "" : "<w:rPr>\(look)</w:rPr>")<w:t xml:space=\"preserve\">\(words)</w:t></w:r>" }
    func mark(_ kind: String) -> String { "<w:r><w:fldChar w:fldCharType=\"\(kind)\"/></w:r>" }
    func says(_ words: String) -> String { "<w:r><w:instrText xml:space=\"preserve\">\(words)</w:instrText></w:r>" }
    func picture(_ id: Int, link: String = "") -> String {
        "<w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"2743200\" cy=\"1371600\"/><wp:docPr id=\"\(id)\" name=\"Picture \(id)\">\(link)</wp:docPr><a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(id)\" name=\"image\(id).png\"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"rId\(id)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"2743200\" cy=\"1371600\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
    }
    func cell(_ words: String) -> String { "<w:tc><w:p>\(run(words))</w:p></w:tc>" }
    let blue = "<w:color w:val=\"0000FF\"/><w:u w:val=\"single\"/>", edge = "w:val=\"single\" w:sz=\"4\" w:color=\"000000\""
    var body = "<w:p>\(run("Quarterly Notes", "<w:b/><w:sz w:val=\"48\"/>"))</w:p>"
    body += "<w:p>\(run("Sales rose. See "))<w:hyperlink r:id=\"rId6\">\(run("the full", blue))\(run(" report", blue + "<w:b/>"))</w:hyperlink>\(run(", "))"
    body += mark("begin") + says(" HYPERLINK \"https://exa") + says("mple.org/field?a=1&amp;b=2\" \\o \"A tip\" ") + mark("separate") + run("the field link", blue) + mark("end") + run(" or ")
    body += mark("begin") + says(" HYPERLINK \"https://example.org/outer\" ") + mark("separate") + run("page ", blue) + mark("begin") + says(" PAGE ") + mark("separate") + run("7", blue) + mark("end") + run(" of it", blue) + mark("end")
    body += "\(run(". Caf\u{E9} &amp; cr\u{E8}me."))</w:p>"
    body += "<w:p>\(picture(1))</w:p><w:p>\(picture(2, link: "<a:hlinkClick r:id=\"rId7\"/>"))</w:p>"
    body += "<w:tbl><w:tblPr><w:tblBorders><w:top \(edge)/><w:left \(edge)/><w:bottom \(edge)/><w:right \(edge)/><w:insideH \(edge)/><w:insideV \(edge)/></w:tblBorders></w:tblPr><w:tr>\(cell("Region"))\(cell("Sales"))</w:tr><w:tr>\(cell("North"))\(cell("1200"))</w:tr></w:tbl>"
    body += "<w:p><w:r><w:br w:type=\"page\"/></w:r>\(run("After the page break."))</w:p>"
    for number in 0..<paragraphs { body += "<w:p>\(run("Paragraph \(number + 1) of a long document, with enough words in it to fill a line and run on to the next one."))</w:p>" }
    body += "<w:p>\(run("The end."))</w:p>"
    let document = officeTop + "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"\(officeTies)\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><w:body>\(body)<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/></w:sectPr></w:body></w:document>"
    return office(name, [
        ("[Content_Types].xml", officeTypes([("/word/document.xml", "wordprocessingml.document.main")])),
        ("_rels/.rels", officeRels([("rId1", "officeDocument", "word/document.xml", false)])),
        ("word/document.xml", Data(document.utf8)),
        ("word/_rels/document.xml.rels", officeRels([("rId1", "image", "media/image1.png", false), ("rId2", "image", "media/image2.png", false), ("rId6", "hyperlink", "https://example.com/report", true), ("rId7", "hyperlink", "https://example.com/picture", true)])),
        ("word/media/image1.png", flatPNG(240, 120, red: 0.1, green: 0.6, blue: 0.2)),
        ("word/media/image2.png", flatPNG(240, 120, red: 0.8, green: 0.1, blue: 0.7)),
    ])
}

/// A PowerPoint file written by hand: `count` slides on a cream background, each with a title and a
/// line of words. The first has a green picture and a link too. `wide` makes the slides 16 by 9
/// instead of 4 by 3.
private func slidesFile(_ name: String, slides count: Int = 3, wide: Bool = false) -> URL {
    let spaces = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"\(officeTies)\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\""
    let width = wide ? 12192000 : 9144000
    let tree = "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>"
    func box(_ id: Int, _ top: Int, _ height: Int, _ inner: String) -> String {
        "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Box \(id)\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"685800\" y=\"\(top)\"/><a:ext cx=\"\(width - 1371600)\" cy=\"\(height)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr><p:txBody><a:bodyPr wrap=\"square\"/><a:lstStyle/><a:p>\(inner)</a:p></p:txBody></p:sp>"
    }
    func said(_ text: String, _ size: Int, bold: Bool = false, link: String? = nil) -> String {
        "<a:r><a:rPr lang=\"en-US\" sz=\"\(size)\"\(bold ? " b=\"1\"" : "")>\(link.map { "<a:hlinkClick r:id=\"\($0)\"/>" } ?? "")</a:rPr><a:t>\(text)</a:t></a:r>"
    }
    var parts: [(String, Data)] = []
    var kinds = [("/ppt/presentation.xml", "presentationml.presentation.main"), ("/ppt/slideMasters/slideMaster1.xml", "presentationml.slideMaster"), ("/ppt/slideLayouts/slideLayout1.xml", "presentationml.slideLayout"), ("/ppt/theme/theme1.xml", "theme")]
    var listed = "", tied = [("rId1", "slideMaster", "slideMasters/slideMaster1.xml", false), ("rId2", "theme", "theme/theme1.xml", false)]
    for number in 1...max(count, 1) {
        kinds.append(("/ppt/slides/slide\(number).xml", "presentationml.slide"))
        listed += "<p:sldId id=\"\(255 + number)\" r:id=\"rId\(number + 2)\"/>"
        tied.append(("rId\(number + 2)", "slide", "slides/slide\(number).xml", false))
        var shapes = box(2, 457200, 1143000, said("Slide \(number) title", 4000, bold: true))
        shapes += box(3, 1828800, 914400, said("Words on slide \(number). ", 2400) + (number == 1 ? said("A slide link", 2400, link: "rId3") : ""))
        var ties = [("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml", false)]
        if number == 1 {
            shapes += "<p:pic><p:nvPicPr><p:cNvPr id=\"4\" name=\"Picture\"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed=\"rId2\"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr><a:xfrm><a:off x=\"685800\" y=\"3200400\"/><a:ext cx=\"2743200\" cy=\"1371600\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr></p:pic>"
            ties += [("rId2", "image", "../media/image1.png", false), ("rId3", "hyperlink", "https://example.com/slides", true)]
        }
        parts.append(("ppt/slides/slide\(number).xml", Data((officeTop + "<p:sld \(spaces)><p:cSld><p:spTree>\(tree)\(shapes)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>").utf8)))
        parts.append(("ppt/slides/_rels/slide\(number).xml.rels", officeRels(ties)))
    }
    let fill = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>", line = "<a:ln w=\"9525\">\(fill)</a:ln>", effect = "<a:effectStyle><a:effectLst/></a:effectStyle>"
    let colours = [("dk1", "000000"), ("lt1", "FFFFFF"), ("dk2", "44546A"), ("lt2", "E7E6E6"), ("accent1", "4472C4"), ("accent2", "ED7D31"), ("accent3", "A5A5A5"), ("accent4", "FFC000"), ("accent5", "5B9BD5"), ("accent6", "70AD47"), ("hlink", "0563C1"), ("folHlink", "954F72")].map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }.joined()
    let faces = "<a:latin typeface=\"Helvetica\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/>"
    let theme = officeTop + "<a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"Office\"><a:themeElements><a:clrScheme name=\"Office\">\(colours)</a:clrScheme><a:fontScheme name=\"Office\"><a:majorFont>\(faces)</a:majorFont><a:minorFont>\(faces)</a:minorFont></a:fontScheme><a:fmtScheme name=\"Office\"><a:fillStyleLst>\(fill)\(fill)\(fill)</a:fillStyleLst><a:lnStyleLst>\(line)\(line)\(line)</a:lnStyleLst><a:effectStyleLst>\(effect)\(effect)\(effect)</a:effectStyleLst><a:bgFillStyleLst>\(fill)\(fill)\(fill)</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>"
    let master = officeTop + "<p:sldMaster \(spaces)><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"FFF4D6\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree>\(tree)</p:spTree></p:cSld><p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/><p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst></p:sldMaster>"
    let layout = officeTop + "<p:sldLayout \(spaces) type=\"blank\"><p:cSld name=\"Blank\"><p:spTree>\(tree)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"
    let show = officeTop + "<p:presentation \(spaces)><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst>\(listed)</p:sldIdLst><p:sldSz cx=\"\(width)\" cy=\"6858000\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>"
    parts += [
        ("[Content_Types].xml", officeTypes(kinds)),
        ("_rels/.rels", officeRels([("rId1", "officeDocument", "ppt/presentation.xml", false)])),
        ("ppt/presentation.xml", Data(show.utf8)),
        ("ppt/_rels/presentation.xml.rels", officeRels(tied)),
        ("ppt/theme/theme1.xml", Data(theme.utf8)),
        ("ppt/slideMasters/slideMaster1.xml", Data(master.utf8)),
        ("ppt/slideMasters/_rels/slideMaster1.xml.rels", officeRels([("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml", false), ("rId2", "theme", "../theme/theme1.xml", false)])),
        ("ppt/slideLayouts/slideLayout1.xml", Data(layout.utf8)),
        ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", officeRels([("rId1", "slideMaster", "../slideMasters/slideMaster1.xml", false)])),
        ("ppt/media/image1.png", flatPNG(240, 120, red: 0.1, green: 0.6, blue: 0.2)),
    ]
    return office(name, parts)
}

/// The letters Excel names a column by: A, B … Z, AA, AB.
private func columnName(_ column: Int) -> String {
    var number = column + 1, text = ""
    while number > 0 {
        text = String(UnicodeScalar(UInt8(65 + (number - 1) % 26))) + text
        number = (number - 1) / 26
    }
    return text
}

/// An Excel file written by hand. Each sheet has `rows` rows and `columns` columns: the first row
/// names the columns ("Sales A", "Sales B"), the first cell of each row below says which row it is ("Row-2"),
/// and every other cell holds a number that says its row and column. Zero rows leaves the sheets empty.
private func sheetsFile(_ name: String, sheets names: [String] = ["Sales"], rows: Int = 4, columns: Int = 2) -> URL {
    var parts: [(String, Data)] = [], kinds = [("/xl/workbook.xml", "spreadsheetml.sheet.main")]
    var listed = "", tied: [(String, String, String, Bool)] = []
    for (index, plain) in names.enumerated() {
        let name = plain.replacingOccurrences(of: "&", with: "&amp;")
        var data = ""
        for row in 0..<rows {
            data += "<row r=\"\(row + 1)\">"
            for column in 0..<columns {
                let place = "\(columnName(column))\(row + 1)"
                if row == 0 { data += "<c r=\"\(place)\" t=\"inlineStr\"><is><t>\(name) \(columnName(column))</t></is></c>" }
                else if column == 0 { data += "<c r=\"\(place)\" t=\"inlineStr\"><is><t>Row-\(row + 1)</t></is></c>" }
                else { data += "<c r=\"\(place)\"><v>\((row + 1) * 1000 + column)</v></c>" }
            }
            data += "</row>"
        }
        parts.append(("xl/worksheets/sheet\(index + 1).xml", Data((officeTop + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>\(data)</sheetData></worksheet>").utf8)))
        kinds.append(("/xl/worksheets/sheet\(index + 1).xml", "spreadsheetml.worksheet"))
        listed += "<sheet name=\"\(name)\" sheetId=\"\(index + 1)\" r:id=\"rId\(index + 1)\"/>"
        tied.append(("rId\(index + 1)", "worksheet", "worksheets/sheet\(index + 1).xml", false))
    }
    parts += [
        ("[Content_Types].xml", officeTypes(kinds)),
        ("_rels/.rels", officeRels([("rId1", "officeDocument", "xl/workbook.xml", false)])),
        ("xl/workbook.xml", Data((officeTop + "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"\(officeTies)\"><sheets>\(listed)</sheets></workbook>").utf8)),
        ("xl/_rels/workbook.xml.rels", officeRels(tied)),
    ]
    return office(name, parts)
}

/// How long work took, in thousandths of a second.
private func timed<Made>(_ work: () -> Made) -> (made: Made, took: Int) {
    let began = Date()
    let made = work()
    return (made, Int((Date().timeIntervalSince(began) * 1000).rounded()))
}

// MARK: Word, PowerPoint and Excel

private func checkOffice() {
    section("Word, PowerPoint and Excel to PDF")
    let tool = DocumentsToPDF()
    let names = ["a.docx", "a.doc", "a.pptx", "a.ppt", "a.xlsx", "a.xls"].map { URL(fileURLWithPath: "/tmp/" + $0) }
    check(names.allSatisfy { $0.isOne(of: tool.accepts) } && names.map { Office.kind(of: $0) } == [.word, .word, .slides, .slides, .sheets, .sheets] && Office.kind(of: URL(fileURLWithPath: "/tmp/a.rtf")) == nil && Office.kind(of: URL(fileURLWithPath: "/tmp/A.PPTX")) == .slides, "Documents to PDF takes .docx .doc .pptx .ppt .xlsx .xls, and knows which is which")
    check(tool.info.summary == "Save Word, PowerPoint, Excel and text files as PDF." && ["powerpoint", "excel", "pptx", "xlsx"].allSatisfy { tool.info.words.contains($0) }, "its summary and search words say so")
    let before = leftovers()

    // What a Word file says about its links and its page breaks, read from the file itself.
    let notes = wordFile("notes.docx"), kept = Kept([notes])
    let said = WordNotes(notes)
    check(said?.links == [.init(address: "https://example.com/report", words: "the full report"), .init(address: "https://example.org/field?a=1&b=2", words: "the field link"), .init(address: "https://example.org/outer", words: "page 7 of it")], "the links of a Word file are read from it, with the words each is on: \(said?.links.map { "\($0.words)>\($0.address)" } ?? [])")
    check(said?.pictures.map { "\($0.number)>\($0.address)" } == ["1>https://example.com/picture"] && said?.drawings == 2 && said?.breaks == ["before"], "and its link on a picture, how many pictures it has, and its page break")
    func field(_ text: String) -> String { WordNotes.address(field: text) ?? "none" }
    check(field(" HYPERLINK \"https://example.com/a b\" \\o \"A tip\" \\t \"_blank\" ") == "https://example.com/a b" && field("HYPERLINK https://example.com/bare") == "https://example.com/bare" && field(" hyperlink \"https://example.com/doc\" \\l \"part2\"") == "https://example.com/doc#part2" && field(" HYPERLINK \\l \"inside\" ") == "#inside" && field(" PAGE ") == "none" && field("") == "none", "a link written as a field gives its address, without its tip, and with the place it names: \(field(" HYPERLINK \"https://example.com/doc\" \\l \"part2\""))")
    check(WordNotes(Fixture.text("office/plain.docx", "not a zip")) == nil && WordNotes(Fixture.pdf("office/not-word.pdf", pages: 1)) == nil, "a file that is not a Word file of the newer kind has nothing read from it")

    // Word.
    let word = timed { live(tool, [notes]).first }
    let made = word.made, text = words(made?.file)
    print("     notes.docx took \(word.took) ms (the first, which starts the web view)")
    check(made?.failed == false && made?.note == "2 pages" && made?.file?.lastPathComponent == "notes.pdf" && pageSizes(made?.file) == ["595x842", "595x842"], "a Word file becomes a PDF on A4, and its page break starts a new page: \(made?.note ?? "")")
    check(text.first?.hasPrefix("Quarterly Notes\nSales rose. See the full report, the field link or page 7 of it. Caf\u{E9} & cr\u{E8}me.") == true && text.last == "After the page break.\nThe end.", "its words are all there, in order, on the right pages: \(text.first?.replacingOccurrences(of: "\n", with: " | ").prefix(100) ?? "")")
    check(text.first?.contains("Region Sales\nNorth 1200") == true, "the cells of its table are there, side by side")
    let sheet = shown(made?.file), green = patch(sheet, red: 26, green: 153, blue: 51), pink = patch(sheet, red: 204, green: 26, blue: 179)
    print("     the green picture is at \(green.map { "\($0.left),\($0.top) to \($0.right),\($0.bottom)" } ?? "nowhere"), the pink one at \(pink.map { "\($0.left),\($0.top) to \($0.right),\($0.bottom)" } ?? "nowhere")")
    func size(_ box: (left: Int, top: Int, right: Int, bottom: Int)?) -> String { box.map { "\($0.right - $0.left + 1)x\($0.bottom - $0.top + 1)" } ?? "none" }
    check(Set(inside(made?.file).map { "\($0.width)x\($0.height)" }) == ["240x120"] && inside(made?.file).count == 2 && sized(green, 216, 108) && sized(pink, 216, 108) && green?.left == 72, "both its pictures are in the PDF, each three inches by an inch and a half at the left margin: \(size(green)) and \(size(pink))")
    let links = linked(made?.file)
    check(links.contains("the full report>https://example.com/report") && links.contains("the field link>https://example.org/field?a=1&b=2"), "its links are links, on their own words, and lead where they led, the one written as a field without the tip that Quick Look leaves on its address: \(links)")
    check(links.filter { $0.hasSuffix(">https://example.org/outer") }.map { $0.components(separatedBy: ">")[0] }.joined(separator: " ") == "page 7 of it", "a link Quick Look drops, a field with another inside it, is put back on its words")
    let onPink = PDFDocument(url: made?.file ?? notes).flatMap { document in withExtendedLifetime(document) { document.page(at: 0)?.annotations.first { $0.url?.absoluteString == "https://example.com/picture" }?.bounds } }
    check(onPink.map { box in pink.map { abs(Int(box.minX) - $0.left) <= 2 && abs(Int(box.width) - 216) <= 4 && abs(Int(842 - box.maxY) - $0.top) <= 6 } ?? false } == true && webLinks(made?.file).count == 4 && webLinks(made?.file, page: 1).isEmpty, "and the picture that was a link, which Quick Look also drops, is one again: \(onPink.map { "\(Int($0.minX)),\(Int(842 - $0.maxY)) \(Int($0.width))x\(Int($0.height))" } ?? "none")")
    check(title(made?.file) == "notes" && everything(made?.file?.deletingLastPathComponent()) == ["notes.pdf"] && leftovers() == before, "the PDF is called after the file, and nothing is left behind in the output folder or among the temporary files but the PDF")

    // Paper and margins, and a long document.
    let long = wordFile("long.docx", paragraphs: 150)
    let lettered = live(tool, [long], ["paper": "letter", "margin": "wide"]).first, narrow = live(tool, [long], ["margin": "narrow"]).first
    let box = shown(lettered?.file, page: 3)?.ink, all = words(lettered?.file).joined(separator: "\n")
    check(Set(pageSizes(lettered?.file)) == ["612x792"] && box.map { $0.left >= 108 && $0.left < 112 && $0.top >= 108 && $0.right <= 504 && $0.bottom <= 684 } == true, "the paper and margins asked for are used for a Word file: Letter, with an inch and a half clear on every side: \(box.map { "\($0.left),\($0.top) to \($0.right),\($0.bottom)" } ?? "none")")
    check((1...150).allSatisfy { all.contains("Paragraph \($0) of a long document") } && all.hasSuffix("The end.") && words(lettered?.file).count > words(narrow?.file).count && words(narrow?.file).count > 2, "a long Word file runs over many pages with every paragraph there, and over more with wider margins: \(words(narrow?.file).count) and \(words(lettered?.file).count)")

    // A Word file of the older kind, and page breaks in both kinds as macOS itself writes them.
    let broken = NSMutableAttributedString(string: "Before the break.\n\u{0C}After the break.\n", attributes: [.font: NSFont(name: "Georgia", size: 14) ?? .systemFont(ofSize: 14)])
    var pages: [String] = []
    for (name, type) in [("break.docx", NSAttributedString.DocumentType.officeOpenXML), ("break.doc", .docFormat)] {
        let file = Fixture.folder.appendingPathComponent("office/" + name)
        try? broken.data(from: NSRange(location: 0, length: broken.length), documentAttributes: [.documentType: type]).write(to: file)
        pages.append(words(live(tool, [file]).first?.file).joined(separator: " / "))
    }
    check(pages == ["Before the break. / After the break.", "Before the break. / After the break."], "a page break written by macOS itself starts a new page, in the newer kind of Word file and in the older: \(pages)")

    // PowerPoint.
    let deck = slidesFile("deck.pptx"), wideDeck = slidesFile("wide.pptx", slides: 2, wide: true)
    let show = timed { live(tool, [deck], ["paper": "letter", "margin": "wide"]).first }
    let slides = show.made
    print("     deck.pptx took \(show.took) ms")
    check(slides?.note == "3 pages" && pageSizes(slides?.file) == ["720x540", "720x540", "720x540"] && words(slides?.file) == ["Slide 1 title\nWords on slide 1. A slide link", "Slide 2 title\nWords on slide 2.", "Slide 3 title\nWords on slide 3."], "three slides give three pages, each the shape of a slide whatever paper is asked for, with the slide's words: \(pageSizes(slides?.file))")
    let first = shown(slides?.file), second = shown(slides?.file, page: 2), spot = patch(first, red: 26, green: 153, blue: 51)
    check(spot.map { abs($0.left - 54) <= 1 && abs($0.top - 252) <= 1 && abs($0.right - 269) <= 1 && abs($0.bottom - 359) <= 1 } == true && patch(second, red: 26, green: 153, blue: 51) == nil, "the picture on the first slide is where it was put, at its size, and on no other slide: \(spot.map { "\($0.left),\($0.top) to \($0.right),\($0.bottom)" } ?? "none")")
    check([first?.at(2, 2), first?.at(717, 537), second?.at(360, 500)].allSatisfy { $0.map { abs($0[0] - 255) < 6 && abs($0[1] - 244) < 6 && abs($0[2] - 214) < 8 } == true }, "the slides' background colour covers each page to its corners: \(first?.at(2, 2) ?? [])")
    check(linked(slides?.file) == ["A slide link>https://example.com/slides"] && fonts(slides?.file).first.map { $0.contains("Bold") && $0.hasSuffix(" 40") } == true, "the link on the slide is a link, and its title is 40 points and bold as it was made: \(fonts(slides?.file).first ?? "")")
    let wider = live(tool, [wideDeck]).first
    check(pageSizes(wider?.file) == ["960x540", "960x540"], "slides of 16 by 9 give pages of 16 by 9: \(pageSizes(wider?.file))")

    // Excel.
    let small = sheetsFile("sales.xlsx"), tall = sheetsFile("long.xlsx", rows: 200, columns: 4), two = sheetsFile("two.xlsx", sheets: ["First", "Second & last"], rows: 6, columns: 3)
    let book = timed { live(tool, [small]).first }
    let cells = book.made
    print("     sales.xlsx took \(book.took) ms")
    check(cells?.note == "1 page" && pageSizes(cells?.file) == ["595x842"] && words(cells?.file) == ["Sales A Sales B\nRow-2 2001\nRow-3 3001\nRow-4 4001"], "a small sheet is one upright page with its cells in rows: \(words(cells?.file).first?.replacingOccurrences(of: "\n", with: " | ") ?? "")")
    let grid = shown(cells?.file, dots: 144), ink = shown(cells?.file)?.ink
    check(shows(grid, red: 210, green: 210, blue: 223) && fonts(cells?.file).first?.hasSuffix(" 12") == true && ink.map { $0.left >= 72 && $0.left < 78 && $0.top >= 72 && $0.top < 82 } == true, "at its own size, 12 point, from the top left margin, with the grid between its cells: \(fonts(cells?.file).first?.components(separatedBy: "=").last ?? "") at \(ink.map { "\($0.left),\($0.top)" } ?? "")")
    // The words of a page are not always read back row by row, so each row is looked for by its cells:
    // all four must be on the same page.
    let rows = live(tool, [tall]).first, each = words(rows?.file).map { Set($0.split(whereSeparator: \.isWhitespace).map(String.init)) }
    let whole = (2...200).allSatisfy { row in each.filter { $0.contains("Row-\(row)") }.count == 1 && each.contains { $0.isSuperset(of: ["Row-\(row)", "\(row)001", "\(row)002", "\(row)003"]) } }
    check(each.count >= 4 && whole && each.allSatisfy { !$0.isEmpty } && Set(pageSizes(rows?.file)) == ["595x842"], "a long sheet runs over several pages, with every row there and none cut in two: \(each.count) pages")
    let pair = live(tool, [two]).first
    check(pair?.note == "2 pages" && words(pair?.file).map { $0.prefix(7) } == ["First A", "Second "] && outline(pair?.file) == ["First>1", "Second & last>2"] && title(pair?.file) == "two", "each sheet of a workbook starts a page of its own, and the PDF's contents list names the sheets: \(outline(pair?.file))")
    // Eight columns are a little too wide for an upright page, twelve too wide to shrink that far,
    // and thirty too wide for one page even on its side.
    func heads(_ file: URL?, _ page: Int) -> [String] {
        let text = words(file).dropFirst(page).first ?? "", parts = text.components(separatedBy: "Sales ").dropFirst()
        return parts.map { String($0.prefix { $0.isLetter }) }.sorted { ($0.count, $0) < ($1.count, $1) }
    }
    func named(_ range: ClosedRange<Int>) -> [String] { range.map { columnName($0) } }
    let eight = live(tool, [sheetsFile("eight.xlsx", rows: 5, columns: 8)]).first, eightInk = shown(eight?.file)?.ink
    let face = fonts(eight?.file).first.flatMap { Int($0.components(separatedBy: " ").last ?? "") } ?? 0
    check(pageSizes(eight?.file) == ["595x842"] && heads(eight?.file, 0) == named(0...7) && (9...11).contains(face) && eightInk.map { $0.right <= 523 && $0.right > 500 } == true, "a sheet a little too wide is shrunk to fit an upright page: \(face) point, reaching \(eightInk?.right ?? 0) of 523")
    let twelve = live(tool, [sheetsFile("twelve.xlsx", rows: 5, columns: 12)]).first, twelveInk = shown(twelve?.file)?.ink
    check(pageSizes(twelve?.file) == ["842x595"] && heads(twelve?.file, 0) == named(0...11) && twelveInk.map { $0.right <= 770 && $0.left >= 72 } == true, "a wider one is laid on a page turned on its side: \(pageSizes(twelve?.file)) reaching \(twelveInk?.right ?? 0)")
    let thirty = live(tool, [sheetsFile("thirty.xlsx", rows: 9, columns: 30)]).first, parts = words(thirty?.file)
    check(pageSizes(thirty?.file) == ["842x595", "842x595"] && heads(thirty?.file, 0) == named(0...14) && heads(thirty?.file, 1) == named(15...29) && (2...9).allSatisfy { row in (1...14).allSatisfy { parts.first?.contains("\(row * 1000 + $0)") == true } && (15...29).allSatisfy { parts.last?.contains("\(row * 1000 + $0)") == true } } && parts.first?.contains("Row-9") == true, "a sheet too wide even for that is cut into two pages across, half its columns on each and every row on both: \(heads(thirty?.file, 0).joined()) and \(heads(thirty?.file, 1).joined())")
    let lettered2 = live(tool, [sheetsFile("fourteen.xlsx", rows: 5, columns: 14)], ["paper": "letter", "margin": "narrow"]).first
    check(pageSizes(lettered2?.file) == ["792x612"] && shown(lettered2?.file)?.ink.map { $0.left >= 36 && $0.left < 42 && $0.top >= 36 && $0.top < 46 && $0.right <= 756 } == true, "the paper and margins asked for are used for a sheet: Letter on its side, half an inch clear: \(pageSizes(lettered2?.file))")
    let bare = live(tool, [sheetsFile("empty.xlsx", rows: 0)]).first
    check(bare?.failed == true && bare?.note == "empty.xlsx has nothing on its sheets.", "a workbook with nothing in it is refused in plain words: \(bare?.note ?? "")")

    // Failures, stopping, and many at once.
    let fakes = [Fixture.text("office/fake.pptx", "this is not a PowerPoint file"), Fixture.text("office/fake.xlsx", "nor is this an Excel file"), Fixture.text("office/fake.doc", "nor this a Word file")]
    let refused = watched(tool, fakes + [small])
    check(refused.made?.count == 4 && refused.made?.prefix(3).allSatisfy { $0.failed && $0.note.hasSuffix("could not be read. It may be damaged, or not the kind of document its name says.") } == true && refused.made?.last?.failed == false && everything(refused.folder) == ["sales.pdf"], "files that are not what their names say fail by themselves, in plain words, and the rest are done: \(refused.made?.first?.note ?? "")")
    check(refused.reports.last == 1 && refused.reports == refused.reports.sorted() && refused.reports.count > 6, "the bar moves forward as it goes, on the main thread too: \(refused.reports.count) reports")
    let halted = watched(tool, [tall, deck], stopAfter: 4)
    check(halted.error is Stopped && everything(halted.folder).isEmpty && leftovers() == before, "stopped part way, it leaves nothing behind, in the output folder or among the temporary files")
    let dozen = (1...4).flatMap { [wordFile("crowd-\($0).docx", paragraphs: $0 * 20), slidesFile("crowd-\($0).pptx", slides: $0 + 1), sheetsFile("crowd-\($0).xlsx", rows: $0 * 30, columns: $0 * 5)] }
    let crowd = timed { live(tool, dozen) }
    var same = crowd.made.count == 12, slowest = 0
    for (number, output) in crowd.made.enumerated() where same {
        let alone = timed { live(tool, [dozen[number]]).first }
        slowest = max(slowest, alone.took)
        same = !output.failed && output.note == alone.made?.note && words(output.file) == words(alone.made?.file) && !words(output.file).joined().isEmpty
            && (shown(output.file)?.distance(to: shown(alone.made?.file)) ?? 255) == 0
    }
    print("     a dozen Office files at once took \(crowd.took) ms; alone, the slowest of them took \(slowest) ms")
    check(same, "a dozen Word, PowerPoint and Excel files converted at once each come out as they do alone")
    check(kept.same && leftovers() == before, "the originals are left alone, and no temporary file is left over")
}

// MARK: Web pages

private func checkWebPages() {
    section("Web pages to PDF")
    func address(_ typed: String) -> String { WebPDF.address(typed)?.absoluteString ?? "none" }
    check(address("example.com") == "https://example.com" && address("  https://example.com/a?b=c \n") == "https://example.com/a?b=c" && address("http://example.com/x") == "http://example.com/x" && address("example.com:8443/x") == "https://example.com:8443/x" && address("EXAMPLE.com/Page") == "https://EXAMPLE.com/Page", "an address typed without its start is given a safe one, and a whole address is kept as it is: \(address("example.com"))")
    check(address("localhost:8080/page") == "http://localhost:8080/page" && address("127.0.0.1:8080") == "http://127.0.0.1:8080" && address("/tmp/a page.html") == "file:///tmp/a%20page.html" && address("file:///tmp/page.html") == "file:///tmp/page.html", "a site on this Mac is asked plainly, and a path is taken for a page saved on this Mac")
    check(["", "   ", "two words", "nonsense", "mailto:someone@example.com", "ftp://example.com/file", "javascript:alert(1)", "https://", "example.com:port"].allSatisfy { address($0) == "none" }, "what is not a web address is not taken for one")
    let anywhere = URL(string: "https://www.example.com/a/b")!
    check(WebPDF.name(title: "The Local Page: a test / of names", of: anywhere) == "The Local Page- a test - of names" && WebPDF.name(title: " \n ", of: anywhere) == "example.com" && WebPDF.name(title: "", of: URL(fileURLWithPath: "/tmp/my page.html")) == "my page" && WebPDF.name(title: "Two\nlines   here", of: anywhere) == "Two lines here" && WebPDF.name(title: String(repeating: "long ", count: 60), of: anywhere).count <= 80, "a PDF is named after its page's title, made fit for a file name, or after the site when the page has none")

    guard let site = LocalSite(), let gone = LocalSite() else { return check(false, "a site on this Mac could be started for the checks") }
    let base = "http://127.0.0.1:\(site.port)", nowhere = "http://127.0.0.1:\(gone.port)/"
    gone.stop()
    site.serve("/pic.png", .init(type: "image/png", body: flatPNG(240, 120, red: 0.1, green: 0.6, blue: 0.2)))
    site.serve("/late.png", .init(type: "image/png", body: flatPNG(100, 50, red: 0.8, green: 0.1, blue: 0.7)))
    site.serve("/style.css", .init(type: "text/css", body: Data("body { margin: 0; font: 15px Helvetica; } h1 { color: #0000cc; }".utf8)))
    var paragraphs = ""
    for number in 1...120 { paragraphs += "<p>Paragraph \(number) of the page on this Mac, with words enough to fill a line of it.</p>" }
    site.serve("/page.html", .init(body: Data("<!doctype html><html><head><meta charset=\"utf-8\"><title>The Local Page: a test / of names</title><link rel=\"stylesheet\" href=\"/style.css\"></head><body><h1>Local heading</h1><p>Words with a <a href=\"https://example.com/far\">far link</a> and a <a href=\"/other.html\">near link</a>.</p><img src=\"/pic.png\" width=\"240\" height=\"120\">\(paragraphs)<img loading=\"lazy\" src=\"/late.png\" width=\"100\" height=\"50\"><p id=\"made\">Scripts: none ran.</p><script>document.getElementById('made').textContent = 'Scripts: one ran.';</script></body></html>".utf8)))
    site.serve("/moved", .init(status: 302, extra: "Location: /page.html\r\n"))
    site.serve("/slow", .init(silent: true))
    site.serve("/hold.png", .init(silent: true))
    site.serve("/stuck.html", .init(body: Data("<html><head><title>Stuck</title></head><body><p>Words that came.</p><img src=\"/hold.png\"></body></html>".utf8)))
    site.serve("/file.zip", .init(type: "application/zip", body: Data([0x50, 0x4B, 5, 6] + [UInt8](repeating: 0, count: 18))))
    site.serve("/paper.pdf", .init(type: "application/pdf", body: (try? Data(contentsOf: Fixture.pdf("web-served.pdf", pages: 1))) ?? Data()))
    site.serve("/broken", .init(body: Data("It broke.".utf8), status: 500))
    site.serve("/untitled.html", .init(body: Data("<html><body><p>No title here.</p></body></html>".utf8)))
    let folder = scratch.appendingPathComponent("out/web-pages", isDirectory: true), before = leftovers()
    func page(_ path: String) -> URL { URL(string: base + path) ?? anywhere }
    func save(_ address: URL, paper: String = "a4", margin: String = "normal", limit: TimeInterval = 30) -> (saved: WebPDF.Saved?, said: String) {
        do { return (try WebPDF.save(page: address, into: folder, paper: paper, margin: margin, limit: limit), "") } catch { return (nil, error.localizedDescription) }
    }

    // A page from the site, loaded and printed on the main thread.
    let first = timed { save(page("/page.html")) }
    let saved = first.made.saved, text = words(saved?.file)
    print("     the first page took \(first.took) ms; the site was asked for \(site.asked)")
    check(saved?.file.lastPathComponent == "The Local Page- a test - of names.pdf" && saved?.title == "The Local Page: a test / of names" && title(saved?.file) == saved?.title && everything(folder) == ["The Local Page- a test - of names.pdf"], "a page from a site is saved as a PDF named after its title, which the PDF also carries inside: \(saved?.file.lastPathComponent ?? first.made.said)")
    check((saved?.pages ?? 0) > 3 && saved?.pages == text.count && Set(pageSizes(saved?.file)) == ["595x842"] && text.first?.hasPrefix("Local heading\nWords with a far link and a near link.") == true && (1...120).allSatisfy { text.joined(separator: "\n").contains("Paragraph \($0) of the page") }, "it has real pages, A4, as many as its words need, and every paragraph: \(saved?.pages ?? 0) pages")
    check(text.last?.hasSuffix("Scripts: one ran.") == true && Set(site.asked) == ["/page.html", "/style.css", "/pic.png", "/late.png"], "the page's own script ran and its stylesheet and pictures were fetched, as in a browser, the picture it was putting off included")
    let top = shown(saved?.file), spot = patch(top, red: 26, green: 153, blue: 51), end = patch(shown(saved?.file, page: text.count), red: 204, green: 26, blue: 179)
    func size(_ box: (left: Int, top: Int, right: Int, bottom: Int)?) -> String { box.map { "\($0.right - $0.left + 1)x\($0.bottom - $0.top + 1)" } ?? "none" }
    check(sized(spot, 192, 96) && spot?.left == 72 && sized(end, 80, 40) && shows(shown(saved?.file, dots: 216), red: 0, green: 0, blue: 204) && fonts(saved?.file).contains { $0.hasSuffix("Helvetica 12") }, "its pictures are in the PDF and its styles are used, at four fifths of their size on screen, as a browser prints: pictures \(size(spot)) and \(size(end))")
    check(linked(saved?.file) == ["far link>https://example.com/far", "near link>\(base)/other.html"], "its links are links in the PDF, on their own words, the one to a page beside it made whole: \(linked(saved?.file))")
    let again = timed { save(page("/page.html"), paper: "letter", margin: "wide") }
    let inked = shown(again.made.saved?.file, page: 2)?.ink
    print("     the same page again took \(again.took) ms")
    check(again.made.saved?.file.lastPathComponent == "The Local Page- a test - of names 2.pdf" && Set(pageSizes(again.made.saved?.file)) == ["612x792"] && inked.map { $0.left >= 108 && $0.top >= 108 && $0.right <= 504 && $0.bottom <= 684 } == true && (again.made.saved?.pages ?? 0) > (saved?.pages ?? 0), "saved again on Letter with wide margins, it gets a name of its own, that paper, those margins and more pages: \(inked.map { "\($0.left),\($0.top) to \($0.right),\($0.bottom)" } ?? "none")")
    let moved = save(page("/moved")).saved, untitled = save(page("/untitled.html")).saved
    check(moved?.title == saved?.title && moved?.pages == saved?.pages && untitled?.file.lastPathComponent == "127.0.0.1.pdf" && words(untitled?.file) == ["No title here."], "an address that sends the caller on to another is followed, and a page with no title is named after its site")

    // Pages that do not load.
    let listed = everything(folder)
    let missing = save(page("/nothing-here")), broken = save(page("/broken")), download = save(page("/file.zip")), paper = save(page("/paper.pdf")), silent = timed { save(page("/slow"), limit: 2) }, dead = save(URL(string: nowhere) ?? anywhere)
    check(missing.said == "There is no page at that address." && broken.said == "The site would not give the page (it answered 500)." && download.said == "That address is a file to download, not a page." && paper.said == "That address is a PDF already.", "a page that is not there, a site that fails, a download and a PDF are each refused in plain words: \(missing.said)")
    check(silent.made.said == "127.0.0.1 took too long to answer." && (1900...3500).contains(silent.took) && dead.said == "127.0.0.1 did not answer.", "a site that never answers is given up on at the time limit, here two seconds, and one that is not there fails at once: \(silent.took) ms, \(dead.said)")
    let stuck = timed { save(page("/stuck.html"), limit: 2) }
    check(words(stuck.made.saved?.file) == ["Words that came."] && stuck.took < 6000, "a page that has come but is still waiting for one picture at the time limit is saved as far as it got: \(stuck.took) ms")
    check(everything(folder) == (listed + ["Stuck.pdf"]).sorted() && leftovers() == before, "none of the failures left anything behind")

    // A page that is a file on this Mac: only the files beside it, and no scripts.
    let home = Fixture.folder.appendingPathComponent("web", isDirectory: true)
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try? flatPNG(240, 120, red: 0.1, green: 0.6, blue: 0.2).write(to: home.appendingPathComponent("green.png"))
    let local = Fixture.text("web/local.html", "<html><head><meta charset=\"utf-8\"><title>A file page</title><link rel=\"stylesheet\" href=\"\(base)/style.css\"><script src=\"\(base)/code.js\"></script></head><body><h1>File heading</h1><p>Words with a <a href=\"https://example.com/far\">far link</a>.</p><img src=\"green.png\" width=\"240\" height=\"120\"><img src=\"\(base)/pic.png\" width=\"50\" height=\"50\"><iframe src=\"\(base)/page.html\"></iframe><p id=\"made\">Scripts: none ran.</p><script>document.getElementById('made').textContent = 'Scripts: one ran.'; fetch('\(base)/fetched');</script></body></html>")
    let asked = site.asked.count
    let filed = save(local).saved
    check(filed?.file.lastPathComponent == "A file page.pdf" && words(filed?.file) == ["File heading\nWords with a far link.\nScripts: none ran."] && sized(patch(shown(filed?.file), red: 26, green: 153, blue: 51), 192, 96) && webLinks(filed?.file) == ["https://example.com/far"], "a page that is a file on this Mac is saved too, with the picture beside it and its link: \(words(filed?.file))")
    check(site.asked.count == asked, "and it is given nothing from any network, though it asks for a stylesheet, a script, a picture, a frame and more: \(site.asked.count - asked) requests")
    check(save(home.appendingPathComponent("not-there.html")).said == "not-there.html is not there.", "a file that is not there is refused in plain words")

    // The engine itself: its script, a very wide page, stopping, and many at once away from the main thread.
    func made(_ source: URL, script: String? = nil, to name: String) -> URL? {
        let place = folder.appendingPathComponent(name)
        let request = WebPDF.Request(source: source, reach: .folder(source.deletingLastPathComponent()), paper: CGSize(width: 595, height: 842), margin: 72, script: script)
        return (try? WebPDF.save(request, to: place)) == nil ? nil : place
    }
    let scripted = made(local, script: "document.querySelector('h1').textContent = 'Changed by the script'; return [300, 400, 10];", to: "scripted.pdf")
    check(pageSizes(scripted) == ["300x400"] && words(scripted).first?.hasPrefix("Changed by the script") == true && shown(scripted)?.ink.map { $0.left >= 10 && $0.left < 20 } == true, "a script given with the request runs in the page before it is printed, and can ask for other paper: \(pageSizes(scripted))")
    let wide = Fixture.text("web/wide.html", "<html><body><h1>Wide heading</h1><div style=\"width:3000px;height:40px;background:#cc0000\">A very wide bar</div><p>Words after.</p></body></html>")
    let cut = made(wide, to: "wide.pdf")
    check(words(cut) == ["Wide heading\nA very wide bar\nWords after."], "a short page with something very wide on it, which a browser prints as an empty sheet, comes out with its words: \(words(cut))")
    var polls = 0
    let standing = everything(folder)
    let stopped = Result { try WebPDF.save(page: page("/page.html"), into: folder, stopped: { polls += 1; return polls > 1 }) }
    let never = Result { try WebPDF.save(page: page("/slow"), into: folder, stopped: { true }) }
    check({ if case .failure(let error) = stopped { return error is Stopped }; return false }() && { if case .failure(let error) = never { return error is Stopped }; return false }() && everything(folder) == standing && leftovers() == before, "stopped while it loads, it stops, and leaves nothing behind")
    let lanes = timed {
        away { () -> [WebPDF.Saved?] in
            let lock = NSLock()
            var all = [WebPDF.Saved?](repeating: nil, count: 6)
            DispatchQueue.concurrentPerform(iterations: 6) { index in
                let one = try? WebPDF.save(page: page("/page.html"), into: folder)
                lock.lock()
                all[index] = one
                lock.unlock()
            }
            return all
        } ?? []
    }
    print("     six pages at once, away from the main thread, took \(lanes.took) ms")
    check(lanes.made.count == 6 && lanes.made.allSatisfy { $0?.pages == saved?.pages && words($0?.file) == text } && Set(lanes.made.compactMap { $0?.file.lastPathComponent }).count == 6, "six pages loaded at once away from the main thread, as the app does it, each come out whole under a name of its own")
    check(everything(folder).allSatisfy { $0.hasSuffix(".pdf") } && leftovers() == before, "nothing is in the folder but PDFs, and no temporary file is left over")
    site.stop()
}

// MARK: - Crop PDF and Redact PDF

private let cropAndRedact: Set<String> = ["crop-pdf", "redact-pdf"]

/// The part of each page of a PDF that is shown, measured on the page's own sheet.
private func crops(_ url: URL?) -> [CGRect] {
    guard let url, let document = PDFDocument(url: url) else { return [] }
    return (0..<document.pageCount).map { document.page(at: $0)?.bounds(for: .cropBox) ?? .zero }
}

private func near(_ one: CGRect?, _ other: CGRect, within slack: CGFloat = 1.5) -> Bool {
    guard let one else { return false }
    return abs(one.minX - other.minX) <= slack && abs(one.minY - other.minY) <= slack && abs(one.maxX - other.maxX) <= slack && abs(one.maxY - other.maxY) <= slack
}

private func spelled(_ boxes: [CGRect]) -> String {
    boxes.map { "\(Int($0.minX.rounded())),\(Int($0.minY.rounded())) \(Int($0.width.rounded()))x\(Int($0.height.rounded()))" }.joined(separator: " | ")
}

/// A PDF of US Letter pages, each with one dark block on it, measured from the bottom left. A page
/// given no block is left empty. `paper` colours the whole of every page first.
private func blocks(_ name: String, _ blocks: [CGRect?], paper: CGColor? = nil, sheet: CGSize = CGSize(width: 612, height: 792)) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    var box = CGRect(origin: .zero, size: sheet)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    for block in blocks {
        context.beginPDFPage(nil)
        if let paper {
            context.setFillColor(paper)
            context.fill(box)
        }
        if let block {
            context.setFillColor(CGColor(srgbRed: 0.05, green: 0.1, blue: 0.4, alpha: 1))
            context.fill(block)
        }
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

/// A PDF written by hand whose four pages each have the same dark block, 200 by 250 at 150, 300 on the
/// sheet: the first as it is, the second turned a quarter turn, the third turned three quarters on a
/// sheet that does not start at 0, 0 and is already cropped, the fourth upside down.
private func turned(_ name: String) -> URL {
    func stream(_ text: String) -> String { "<< /Length \(text.utf8.count) >>\nstream\n\(text)\nendstream" }
    let block = stream("0.05 0.1 0.4 rg 150 300 200 250 re f")
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R 6 0 R] /Count 4 /MediaBox [0 0 612 792] >>",
        "<< /Type /Page /Parent 2 0 R /Contents 7 0 R >>",
        "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Rotate 90 >>",
        "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Rotate 270 /MediaBox [50 -100 662 692] /CropBox [100 0 500 600] >>",
        "<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Rotate 180 >>",
        block,
    ]
    var out = Data("%PDF-1.4\n".utf8), offsets: [Int] = []
    for (index, body) in objects.enumerated() {
        offsets.append(out.count)
        out.append(Data("\(index + 1) 0 obj\n\(body)\nendobj\n".utf8))
    }
    var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for offset in offsets { table += String(format: "%010d 00000 n \n", offset) }
    table += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(out.count)\n%%EOF\n"
    out.append(Data(table.utf8))
    let url = Fixture.folder.appendingPathComponent(name)
    try? out.write(to: url)
    return url
}

/// How far what is printed on a page stands from each edge of what is shown, in points: left, top,
/// right and bottom of the page as it is seen.
private func margins(_ url: URL?, page: Int = 1) -> [Int] {
    guard let sheet = shown(url, page: page), let ink = sheet.ink else { return [] }
    return [ink.left, ink.top, sheet.width - 1 - ink.right, sheet.height - 1 - ink.bottom]
}

/// A page of a PDF with its crop undone, drawn whole.
private func uncropped(_ url: URL?, page index: Int) -> Bitmap? {
    guard let url, let document = PDFDocument(url: url), let page = document.page(at: index) else { return nil }
    page.setBounds(page.bounds(for: .mediaBox), for: .cropBox)
    guard let image = PDFToImages.picture(of: page, dots: 72) else { return nil }
    return canvas(image.width, image.height) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
}

private func checkCropPDF() {
    section("Crop PDF")
    let tool = CropPDF()
    let first = CGRect(x: 100, y: 200, width: 300, height: 400), second = CGRect(x: 140, y: 150, width: 320, height: 300), third = CGRect(x: 120, y: 260, width: 200, height: 420)
    let three = blocks("crop.pdf", [first, second, third]), odd = turned("crop-turned.pdf"), hand = handmade("crop-hand.pdf"), newer = modern("crop-modern.pdf")
    let empty = blocks("crop-empty.pdf", [nil]), gap = blocks("crop-gap.pdf", [first, nil, second])
    let yellow = blocks("crop-yellow.pdf", [first], paper: CGColor(srgbRed: 1, green: 0.9, blue: 0.3, alpha: 1)), full = scan("crop-full.pdf", pages: 1)
    let small = blocks("crop-small.pdf", [CGRect(x: 80, y: 80, width: 40, height: 40)], sheet: CGSize(width: 200, height: 200))
    let locked = Fixture.pdf("crop-locked.pdf", pages: 2, password: "secret"), broken = Fixture.text("crop-not.pdf", "hello"), bound = limited("crop-limited.pdf")
    let long = blocks("crop-long.pdf", (0..<40).map { CGRect(x: 100 + $0, y: 200, width: 300, height: 300) })
    let dozen = (1...12).map { number in Fixture.pdf("crop-crowd-\(number).pdf", pages: 1 + number % 3) { page in "Crowd \(number) \(page + 1)" } }
    let kept = Kept([three, odd, hand, newer, empty, gap, yellow, full, small, locked, broken, bound, long] + dozen)

    func offered(_ how: String) -> [String] {
        let settings = Settings(for: tool.options, ["how": how])
        return tool.options.filter { $0.when?(settings) ?? true }.map(\.key)
    }
    check(tool.options.map(\.key) == ["how", "room", "amount", "same"] && offered("trim") == ["how", "room", "same"] && offered("cut") == ["how", "amount"] && Settings(for: tool.options).flag("same"), "Crop PDF asks how, and then only what applies: room and \"same for every page\" (on to begin with) for Trim, an amount for Cut")
    check(tool.info.summary.count <= 60 && tool.verb == "Crop" && tool.doing == "Cropping" && tool.accepts == [.pdf] && !tool.together && tool.options.first?.hint?.contains("stays in the file") == true, "it says in a few words that what is cropped off stays in the file: \(tool.options.first?.hint ?? "")")

    // Trim, the same box for every page: the one that fits them all, with ten points of room.
    let usual = go(tool, [three]).first
    let all = first.union(second).union(third).insetBy(dx: -10, dy: -10), boxes = crops(usual?.file)
    print("     three pages printed at \(spelled([first, second, third])) are all shown as \(spelled(boxes))")
    check(usual?.note == "3 pages cropped" && usual?.file?.lastPathComponent == "crop.pdf" && boxes.count == 3 && boxes.allSatisfy { near($0, all) }, "Trim crops every page to the box that fits what is printed on all of them, with ten points of room: \(spelled([all])) wanted")
    check(Set(boxes.map { spelled([$0]) }).count == 1 && pageSizes(usual?.file) == ["612x792", "612x792", "612x792"], "every page gets the very same box, and the sheets themselves keep their size")
    check(starts(usual?.file, with: three), "nothing is taken out: the new file starts with every byte of the old one (\(three.bytes) of \(usual?.file?.bytes ?? 0) bytes)")
    let back = (0..<3).map { uncropped(usual?.file, page: $0)?.distance(to: uncropped(three, page: $0)) ?? 255 }
    check(back == [0, 0, 0], "and with the crop undone each page is whole again, dot for dot")

    // Each page by itself, and the room left.
    let each = go(tool, [three], ["same": "no"]).first, own = crops(each?.file)
    check(each?.note == "3 pages cropped" && own.count == 3 && zip(own, [first, second, third]).allSatisfy { near($0, $1.insetBy(dx: -10, dy: -10)) }, "with \"same\" off each page is cropped to what is printed on it: \(spelled(own))")
    check((1...3).allSatisfy { margins(each?.file, page: $0).allSatisfy { (9...11).contains($0) } }, "as it is shown, the print then stands ten points from every edge: \(margins(each?.file))")
    let tight = crops(go(tool, [three], ["same": "no", "room": "0"]).first?.file), loose = crops(go(tool, [three], ["same": "no", "room": "36"]).first?.file)
    check(tight.count == 3 && near(tight[0], first, within: 1) && loose.count == 3 && near(loose[0], first.insetBy(dx: -36, dy: -36)), "Room sets how much is left round the print: none at 0, half an inch at 36")

    // Turned pages, and one that is cropped already and whose sheet does not start at 0, 0.
    let block = CGRect(x: 150, y: 300, width: 200, height: 250)
    let turnedEach = go(tool, [odd], ["same": "no"]).first?.file, found = crops(turnedEach)
    check(found.count == 4 && found.allSatisfy { near($0, block.insetBy(dx: -10, dy: -10)) } && turns(turnedEach) == [0, 90, 270, 180], "a turned page, an upside down one and one already cropped are each cropped to their print: \(spelled(found))")
    check((1...4).allSatisfy { margins(turnedEach, page: $0).allSatisfy { (9...11).contains($0) } } && starts(turnedEach, with: odd), "and shown with ten points round it whichever way up: \((1...4).map { margins(turnedEach, page: $0) })")
    let sizes = { (file: URL?) in (1...4).map { number in shown(file, page: number).map { [$0.width, $0.height] } ?? [] } }
    let before = sizes(odd), after = sizes(go(tool, [odd]).first?.file)
    let lost = zip(before, after).map { was, now in was.count == 2 && now.count == 2 ? [was[0] - now[0], was[1] - now[1]] : [] }
    print("     turned pages as seen: \(before) became \(after)")
    check(Set(lost.map { "\($0)" }).count == 1 && lost.first.map { $0.count == 2 && $0[0] > 100 && $0[1] > 100 } == true, "with \"same\" on, as much comes off the sides of every page as it is seen: \(lost.first ?? []) points off each")

    // Words, links, form fields, notes and the outline.
    let tied = go(tool, [hand], ["same": "no"]).first?.file
    check(ties(tied) == handmadeTies && words(tied) == words(hand) && turns(tied) == [0, 90, 0] && starts(tied, with: hand), "words, links, the form field, the note and the outline all stay: \(ties(tied))")
    let shownField = PDFDocument(url: tied ?? hand)
    check(crops(tied).first.map { (385...400).contains($0.minY) } == true && shownField?.page(at: 0)?.annotation(at: CGPoint(x: 110, y: 410))?.fieldName == "name", "a form field counts as print: the first page is cropped down to what its field shows, not past it, and the field still works: \(spelled(Array(crops(tied).prefix(1))))")
    let packed = go(tool, [newer], ["same": "no"]).first?.file
    check(starts(packed, with: newer) && words(packed) == words(newer) && turns(packed) == [0, 270] && crops(packed).allSatisfy { $0.width < 500 && $0.height < 200 }, "a PDF of the newer kind, packed and squeezed, is added to the same way: \(spelled(crops(packed)))")

    // Cut: the same off every side.
    let cut = go(tool, [odd], ["how": "cut", "amount": "20"]).first, off = 20 * 72 / 25.4
    check(cut?.note == "4 pages cropped" && zip(crops(cut?.file), crops(odd)).allSatisfy { near($0, $1.insetBy(dx: off, dy: off), within: 0.1) } && crops(cut?.file).count == 4, "Cut takes the same off every side of every page: 20 mm is \(String(format: "%.1f", off)) points, \(spelled(crops(cut?.file)))")
    let much = watched(tool, [small], ["how": "cut", "amount": "50"])
    check(much.made?.first?.failed == true && much.made?.first?.note == "50 mm off every side would leave nothing of page 1. Choose less." && listing(much.folder).isEmpty, "cutting more than a page has is refused: \(much.made?.first?.note ?? "")")

    // Pages with nothing on them, pages printed to their edges, and coloured paper.
    let nothing = go(tool, [empty]).first
    check(nothing?.note == "No margins to trim" && nothing?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: empty)), "a PDF of one empty page goes through as it is, noted \"No margins to trim\"")
    let alone = go(tool, [gap], ["same": "no"]).first, evened = go(tool, [gap]).first
    check(alone?.note == "2 pages cropped" && crops(alone?.file).count == 3 && near(crops(alone?.file)[1], CGRect(x: 0, y: 0, width: 612, height: 792), within: 0.01), "an empty page among others is left as it is when each page is cropped by itself")
    check(evened?.note == "3 pages cropped" && Set(crops(evened?.file).map { spelled([$0]) }).count == 1, "and with \"same\" on it gets the box the others get, so the document stays even")
    let bleed = go(tool, [full]).first
    check(bleed?.note == "No margins to trim" && bleed?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: full)), "a page printed right to its edges has no margin and is left as it is")
    let paper = crops(go(tool, [yellow]).first?.file)
    check(paper.count == 1 && near(paper[0], first.insetBy(dx: -10, dy: -10)), "on coloured paper the paper is not taken for print: \(spelled(paper))")

    let limits = go(tool, [bound]).first
    print("     a PDF limited by its owner: \(limits?.note ?? "")")
    check(limits?.note == "3 pages cropped" && isLimited(limits?.file) && crops(limits?.file).count == 3 && crops(limits?.file).allSatisfy { $0.width < 600 } && words(limits?.file) == words(bound), "a PDF limited by its owner cannot be added to, so macOS writes its pages again, cropped, with its limits kept")
    let mixed = go(tool, [locked, broken, three])
    check(mixed.count == 3 && mixed[0].note == "crop-locked.pdf needs a password. Unlock it first." && mixed[1].failed && mixed[1].note.contains("is not a PDF") && !mixed[2].failed, "a locked PDF and a file that is no PDF fail by themselves and the rest carry on")
    let halted = watched(tool, [long], stopAfter: 6)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")
    check(crowd(tool, dozen, ["same": "no"]), "a dozen PDFs cropped at once each come out as they do alone")
    check(kept.same, "Crop PDF leaves the originals alone")
}

/// A PDF written out by hand, with something to hide in every place a PDF keeps words. Its letters are
/// spelled out plainly in the file, as many PDFs spell them, so that a search of the file's bytes finds
/// them. Four pages: the first names Maria Keller twice, with a phone number and an email address; the
/// second, turned on its side, and the fourth have nothing to hide; the third, cropped and squeezed,
/// names Keller. Also holding the name: the title and author, a sheet of XML that repeats the title, an
/// outline entry, a note, a form field with what it shows, a link that writes to her, and a draft of a
/// page that nothing points at any more. Not holding it: a second form field, two more links, a note
/// on the second page and a second outline entry.
private func confidential(_ name: String) -> URL {
    func plain(_ text: String, _ facts: String = "") -> Data { Data("<< \(facts) /Length \(text.utf8.count) >>\nstream\n\(text)\nendstream".utf8) }
    func tight(_ text: String) -> Data {
        let packed = squeezed(Data(text.utf8))
        return Data("<< /Filter /FlateDecode /Length \(packed.count) >>\nstream\n".utf8) + packed + Data("\nendstream".utf8)
    }
    let first = """
    BT /F1 30 Tf 100 700 Td (Invoice for Maria Keller) Tj ET
    BT /F1 12 Tf 100 650 Td (Call Maria Keller on +1 \\(415\\) 555-0132 or write to maria@example.com today) Tj ET
    BT /F1 12 Tf 100 620 Td (Total due 1,250.00 by Friday) Tj ET
    """
    let sheet = "<?xpacket begin='' id='W5M0MpCehiHzreSzNTczkc9d'?><x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description xmlns:dc='http://purl.org/dc/elements/1.1/'><dc:title>Report for Maria Keller</dc:title></rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end='w'?>"
    let objects: [Data] = [
        Data("<< /Type /Catalog /Pages 2 0 R /Outlines 15 0 R /Metadata 21 0 R /AcroForm << /Fields [13 0 R 25 0 R] /DA (/Helv 12 Tf 0 g) /DR << /Font << /Helv 3 0 R >> >> >> >>".utf8),
        Data("<< /Type /Pages /Kids [4 0 R 5 0 R 6 0 R 20 0 R] /Count 4 /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> >>".utf8),
        Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".utf8),
        Data("<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Annots [10 0 R 11 0 R 12 0 R 13 0 R 14 0 R 25 0 R] >>".utf8),
        Data("<< /Type /Page /Parent 2 0 R /Contents 8 0 R /Rotate 90 /Annots [19 0 R] >>".utf8),
        Data("<< /Type /Page /Parent 2 0 R /Contents 9 0 R /MediaBox [50 -100 662 692] /CropBox [100 0 500 600] >>".utf8),
        plain(first),
        plain("BT /F1 30 Tf 100 700 Td (Nothing private here) Tj ET"),
        tight("BT /F1 30 Tf 130 500 Td (Keller signed here) Tj ET"),
        Data("<< /Type /Annot /Subtype /Link /Rect [100 560 300 590] /Border [0 0 0] /Dest [6 0 R /Fit] >>".utf8),
        Data("<< /Type /Annot /Subtype /Link /Rect [100 500 300 540] /Border [0 0 0] /A << /S /URI /URI (mailto:maria@example.com) >> >>".utf8),
        Data("<< /Type /Annot /Subtype /Link /Rect [100 450 300 480] /Border [0 0 0] /A << /S /URI /URI (https://dotbelt.test/) >> >>".utf8),
        Data("<< /Type /Annot /Subtype /Widget /FT /Tx /T (client) /V (Maria Keller) /Rect [100 400 300 424] /F 4 /P 4 0 R /DA (/Helv 12 Tf 0 g) /AP << /N 22 0 R >> >>".utf8),
        Data("<< /Type /Annot /Subtype /Text /Rect [400 560 420 580] /Contents (Ask Keller about this) /F 4 >>".utf8),
        Data("<< /Type /Outlines /First 16 0 R /Last 17 0 R /Count 2 >>".utf8),
        Data("<< /Title (Keller account) /Parent 15 0 R /Next 17 0 R /Dest [4 0 R /Fit] >>".utf8),
        Data("<< /Title (Summary) /Parent 15 0 R /Prev 16 0 R /Dest [6 0 R /Fit] >>".utf8),
        Data("<< /Title (Report for Maria Keller) /Author (Maria Keller) /Subject (Quarterly figures) /CreationDate (D:20260102030405Z) >>".utf8),
        Data("<< /Type /Annot /Subtype /Text /Rect [400 600 420 620] /Contents (A plain note) /F 4 >>".utf8),
        Data("<< /Type /Page /Parent 2 0 R /Contents 23 0 R >>".utf8),
        plain(sheet, "/Type /Metadata /Subtype /XML"),
        plain("BT /Helv 12 Tf 2 7 Td (Maria Keller) Tj ET", "/Type /XObject /Subtype /Form /BBox [0 0 200 24] /Resources << /Font << /Helv 3 0 R >> >>"),
        plain("BT /F1 30 Tf 100 700 Td (Closing remarks only) Tj ET"),
        plain("BT /F1 12 Tf 100 100 Td (Old draft about Maria Keller) Tj ET"),
        Data("<< /Type /Annot /Subtype /Widget /FT /Tx /T (city) /V (Lisbon) /Rect [100 360 300 384] /F 4 /P 4 0 R /DA (/Helv 12 Tf 0 g) >>".utf8),
    ]
    return bound(objects, as: name, trailer: "/Root 1 0 R /Info 18 0 R")
}

/// Numbered objects made into a PDF file, the old way: the objects, then a plain table of where they are.
private func bound(_ objects: [Data], as name: String, trailer: String = "/Root 1 0 R") -> URL {
    var out = Data("%PDF-1.4\n".utf8), offsets: [Int] = []
    for (index, body) in objects.enumerated() {
        offsets.append(out.count)
        out.append(Data("\(index + 1) 0 obj\n".utf8) + body + Data("\nendobj\n".utf8))
    }
    var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for offset in offsets { table += String(format: "%010d 00000 n \n", offset) }
    table += "trailer\n<< /Size \(objects.count + 1) \(trailer) >>\nstartxref\n\(out.count)\n%%EOF\n"
    out.append(Data(table.utf8))
    let url = Fixture.folder.appendingPathComponent(name)
    try? out.write(to: url)
    return url
}

/// A PDF as an app makes one, its letters kept in a form of the font's own: three US Letter pages of
/// typed paragraphs. The third also has a large photograph on it.
private func letter(_ name: String, _ pages: [String]) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    for (index, words) in pages.enumerated() {
        context.beginPDFPage(nil)
        if index == 2 { context.draw(Fixture.drawing(width: 1500, height: 1500), in: CGRect(x: 56, y: 80, width: 500, height: 500)) }
        let text = NSAttributedString(string: words, attributes: [.font: NSFont(name: "Times New Roman", size: 15) ?? .systemFont(ofSize: 15), .foregroundColor: NSColor.black])
        CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0), CGPath(rect: CGRect(x: 56, y: 600, width: 500, height: 140), transform: nil), nil), context)
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

/// Where any of `words` can still be found in a PDF file, capitals or not: in its bytes as they stand,
/// spelled either of the two ways a PDF spells text, or in any stream of it once that is unpacked.
private func traces(of words: [String], in url: URL?) -> [String] {
    guard let url, let data = try? Data(contentsOf: url) else { return ["the file cannot be read"] }
    func lowered(_ data: Data) -> Data { Data(data.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }) }
    func spellings(_ word: String) -> [Data] { [Data(word.lowercased().utf8), word.lowercased().data(using: .utf16BigEndian) ?? Data()] }
    var found: [String] = []
    let whole = lowered(data)
    for word in words where spellings(word).contains(where: { whole.range(of: $0) != nil }) { found.append("\(word) in the file") }
    guard let parts = try? PDFParts(data) else { return found + ["the file cannot be taken apart"] }
    for number in 1..<parts.free {
        guard let part = try? parts.object(number), let facts = part.value.table, let packed = part.data, facts["Filter"] != nil,
              let plain = try? parts.unpacked(facts, packed)
        else { continue }
        let unpacked = lowered(plain)
        for word in words where spellings(word).contains(where: { unpacked.range(of: $0) != nil }) { found.append("\(word) in part \(number) unpacked") }
    }
    return found
}

/// What a page of a PDF is made from, as it is written in the file: its own entry, and the bytes of
/// each stream of drawing instructions it has, still packed.
private func makings(_ url: URL?, page index: Int) -> (entry: Data, streams: [Data])? {
    guard let url, let data = try? Data(contentsOf: url), let parts = try? PDFParts(data), let pages = try? parts.pages(), index < pages.count else { return nil }
    var contents: [PDFValue] = []
    switch pages[index].facts["Contents"] {
    case .ref(let number, let generation)?: contents = parts.resolved(.ref(number, generation))?.items ?? [.ref(number, generation)]
    case .array(let items)?: contents = items
    default: break
    }
    let streams = contents.compactMap { item -> Data? in
        guard case .ref(let number, _) = item else { return nil }
        return (try? parts.object(number))?.data
    }
    return (PDFValue.table(pages[index].facts).written, streams)
}

/// Whether a page is in the new file byte for byte as it was in the old one: its entry reads the same,
/// its drawing instructions are the same bytes, and those bytes stand in the new file unbroken.
private func untouched(_ made: URL?, _ original: URL, page index: Int) -> Bool {
    guard let now = makings(made, page: index), let was = makings(original, page: index), let made, let bytes = try? Data(contentsOf: made) else { return false }
    return now.entry == was.entry && now.streams == was.streams && !was.streams.isEmpty && was.streams.allSatisfy { bytes.range(of: $0) != nil }
}

/// Where stretches of a page's text stand, on the page's own sheet: the box of each line they run over.
private func spots(of words: [String], in url: URL, page index: Int) -> [CGRect] {
    guard let document = PDFDocument(url: url), let page = document.page(at: index), let text = page.string as NSString? else { return [] }
    var found: [CGRect] = []
    for word in words {
        var from = 0
        while true {
            let range = text.range(of: word, options: [], range: NSRange(location: from, length: text.length - from))
            guard range.location != NSNotFound else { break }
            found += (page.selection(for: range)?.selectionsByLine() ?? []).map { $0.bounds(for: page) }
            from = range.location + range.length
        }
    }
    return found
}

/// How much of a box on a page is black, from 0 to 1. The box is on the page's own sheet, and the
/// page is one that is not turned.
private func blackness(_ url: URL?, page number: Int, _ box: CGRect, crop: CGRect = CGRect(x: 0, y: 0, width: 612, height: 792)) -> Double {
    guard let sheet = shown(url, page: number, dots: 144) else { return -1 }
    // Two dots to the point, counted from the top left of what is shown; a dot's width in from each edge.
    let left = Int(((box.minX - crop.minX) * 2).rounded(.up)) + 2, right = Int(((box.maxX - crop.minX) * 2).rounded(.down)) - 2
    let top = Int(((crop.maxY - box.maxY) * 2).rounded(.up)) + 2, bottom = Int(((crop.maxY - box.minY) * 2).rounded(.down)) - 2
    guard right > left, bottom > top else { return -1 }
    var black = 0, all = 0
    for y in top..<bottom { for x in left..<right { all += 1; if sheet.at(x, y).allSatisfy({ $0 < 24 }) { black += 1 } } }
    return Double(black) / Double(all)
}

private func checkRedactPDF() {
    section("Redact PDF")
    let tool = RedactPDF()
    let secret = confidential("redact.pdf"), newer = modern("redact-modern.pdf")
    let typed = letter("redact-typed.pdf", [
        "The quarterly report was prepared for the board by Maria\nKeller and reviewed by Dr. Li Wei before it went out. Questions go to maria.keller@example.com or +1 (415) 555-0132.",
        "Nothing on this sheet needs hiding.", "Photograph taken by Keller in Lisbon.",
    ])
    let locked = Fixture.pdf("redact-locked.pdf", pages: 2, password: "secret"), broken = Fixture.text("redact-not.pdf", "hello"), owned = limited("redact-limited.pdf")
    let long = Fixture.pdf("redact-long.pdf", pages: 30)
    let dozen = (1...12).map { number in Fixture.pdf("redact-crowd-\(number).pdf", pages: 1 + number % 3) { page in "Sheet \(number) for Keller \(page + 1)" } }
    // A page whose drawing instructions spell the name out in a part the page never draws.
    let buried = bound([
        Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
        Data("<< /Type /Pages /Kids [4 0 R 5 0 R] /Count 2 /MediaBox [0 0 612 792] >>".utf8),
        Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".utf8),
        Data("<< /Type /Page /Parent 2 0 R /Contents 6 0 R /Resources << /Font << /F1 3 0 R >> >> >>".utf8),
        Data("<< /Type /Page /Parent 2 0 R /Contents 7 0 R /Resources << /Font << /F1 3 0 R >> /XObject << /Spare 8 0 R >> >> >>".utf8),
        Data("<< /Length 46 >>\nstream\nBT /F1 30 Tf 100 700 Td (Keller was here) Tj ET\nendstream".utf8),
        Data("<< /Length 41 >>\nstream\nBT /F1 30 Tf 100 700 Td (Plain page) Tj ET\nendstream".utf8),
        Data("<< /Type /XObject /Subtype /Form /BBox [0 0 100 100] /Length 47 >>\nstream\nBT /F1 30 Tf 10 10 Td (Keller kept aside) Tj ET\nendstream".utf8),
    ], as: "redact-buried.pdf")
    // A copy of the typed PDF whose last lines say its table of parts is where it is not.
    var damaged = (try? Data(contentsOf: typed)) ?? Data()
    if let word = damaged.range(of: Data("startxref\n".utf8), options: .backwards) { damaged.replaceSubrange(word.upperBound..<damaged.count, with: Data("7\n%%EOF\n".utf8)) }
    let torn = Fixture.folder.appendingPathComponent("redact-torn.pdf")
    try? damaged.write(to: torn)
    let kept = Kept([secret, newer, typed, locked, broken, owned, long, buried, torn] + dozen)

    check(tool.options.map(\.key) == ["words", "emails", "phones", "case"] && tool.options.first?.hint == "Pages with something removed become pictures." && tool.info.summary.count <= 60 && tool.verb == "Redact" && tool.doing == "Redacting" && tool.accepts == [.pdf] && !tool.together && tool.lanes == 4, "Redact PDF asks for words, email addresses, phone numbers and whether capitals matter, and says in one line that redacted pages become pictures")
    let gone = ["Keller", "Maria", "555-0132", "maria@example"]
    let was = traces(of: gone, in: secret)
    check(words(secret) == ["Invoice for Maria Keller\nCall Maria Keller on +1 (415) 555-0132 or write to maria@example.com today\nTotal due 1,250.00 by Friday", "Nothing private here", "Keller signed here", "Closing remarks only"] && was.contains("Keller in the file") && was.contains("Keller in part 9 unpacked") && ties(secret).contains("Maria Keller") && title(secret) == "Report for Maria Keller", "(the hand-written PDF names her on its first and third pages, in the file's own bytes, in a squeezed stream, and in a note, a form field, the outline and the title)")

    let all = ["words": "Maria Keller, Keller", "emails": "yes", "phones": "yes"]
    let started = Date()
    let made = go(tool, [secret], all).first, file = made?.file, document = file.flatMap { PDFDocument(url: $0) }
    print("     \(made?.note ?? "") in \(String(format: "%.2f", Date().timeIntervalSince(started))) seconds; \(Bytes.text(secret.bytes)) became \(Bytes.text(file?.bytes ?? 0))")
    check(made?.failed == false && made?.note == "5 places covered on 2 pages, 7 hidden details cleared" && file?.lastPathComponent == "redact.pdf", "Redact PDF says how many places it covered on how many pages, and what else it cleared: \(made?.note ?? "")")
    let read = (document?.string ?? "").lowercased()
    check(document?.pageCount == 4 && !read.isEmpty && !["keller", "maria", "555", "0132", "example.com", "@"].contains { read.contains($0) }, "none of it can be read in the new PDF: \(words(file).map { $0.replacingOccurrences(of: "\n", with: " / ") })")
    let left = traces(of: gone + ["Old draft", "dc:title", "mailto"], in: file)
    check(left.isEmpty && traces(of: ["Old draft", "dc:title", "mailto"], in: secret).count == 3, "nor found anywhere in the file's bytes, nor in any stream of it once unpacked \(left)")

    // Notes, form fields, links, the outline and the details.
    let attributes = document?.documentAttributes ?? [:]
    check(ties(file) == #"["p1 link to page 3", "p1 link to https://dotbelt.test/", "p1 field city=Lisbon", "p2 Text A plain note"] ["████ account>1", "Summary>3"] Report for ████"#, "the note, the form field and the link that held it are gone, the rest stay, and it is struck from the outline and the title: \(ties(file))")
    check(attributes[PDFDocumentAttribute.authorAttribute] as? String == "████" && attributes[PDFDocumentAttribute.subjectAttribute] as? String == "Quarterly figures" && attributes[PDFDocumentAttribute.creationDateAttribute] != nil, "and from the author, while the subject and the date are as they were")

    // The boxes, and what is left of the pages they are on.
    let named = spots(of: ["Maria Keller", "+1 (415) 555-0132", "maria@example.com"], in: secret, page: 0), third = spots(of: ["Keller"], in: secret, page: 2)
    let dark = named.map { blackness(file, page: 1, $0) } + third.map { blackness(file, page: 3, $0, crop: CGRect(x: 100, y: 0, width: 400, height: 600)) }
    let before = named.map { blackness(secret, page: 1, $0) }
    print("     where the words stood: \(spelled(named + third)); black there before \(before.map { Int($0 * 100) })%, after \(dark.map { Int($0 * 100) })%")
    check(named.count == 4 && third.count == 1 && dark.allSatisfy { $0 == 1 } && before.allSatisfy { $0 > 0.02 && $0 < 0.6 }, "a black box stands exactly where each word stood, on the plain page and on the cropped one")
    let stays = spots(of: ["Invoice for", "Total due 1,250.00 by Friday", "today"], in: secret, page: 0)
    check(stays.count == 3 && stays.allSatisfy { blackness(file, page: 1, $0) < 0.6 } && (shown(file, page: 1)?.distance(to: shown(secret, page: 1)) ?? 255) < 6, "and the rest of the page looks as it did")
    check(words(file).first == "Invoice for █\nCall █ on █ or write to █ today\nTotal due 1,250.00 by Friday" && words(file)[2] == "█ signed here", "the other words on those pages still read as words, in order, with a block where something was taken out: \(words(file).first?.replacingOccurrences(of: "\n", with: " / ") ?? "")")
    let page = document?.page(at: 0)
    let picked = [CGPoint(x: 115, y: 628), CGPoint(x: 240, y: 628), CGPoint(x: 120, y: 712), CGPoint(x: 500, y: 655)].map { page?.selectionForWord(at: $0)?.string ?? "" }
    check(picked == ["Total", "Friday", "Invoice", "today"] && document?.findString("Total due", withOptions: []).count == 1, "and lie where they are seen: picked by their place, \(picked)")
    let pictures = inside(file)
    check(pictures.map { "\($0.width)x\($0.height) \($0.packing)" } == ["1700x2200 FlateDecode", "1111x1667 FlateDecode"], "the two pages are pictures now, 200 dots to the inch, kept dot for dot: \(pictures.map { "\($0.width)x\($0.height) \($0.packing)" })")

    // The pages with nothing to hide.
    check(untouched(file, secret, page: 1) && untouched(file, secret, page: 3) && !untouched(file, secret, page: 0) && !untouched(file, secret, page: 2), "the pages with nothing to hide are in the new file byte for byte: the same entry and the same drawing instructions")
    check([2, 4].allSatisfy { (shown(file, page: $0)?.distance(to: shown(secret, page: $0)) ?? 255) == 0 } && words(file)[1] == "Nothing private here" && words(file)[3] == "Closing remarks only", "and look and read exactly as they did")
    check(turns(file) == [0, 90, 0, 0] && pageSizes(file) == pageSizes(secret) && crops(file) == crops(secret), "every page keeps its size, its turn and its crop")

    // Each option by itself.
    let mail = go(tool, [secret], ["emails": "yes"]).first, phone = go(tool, [secret], ["phones": "yes"]).first
    check(mail?.note == "1 place covered on 1 page, 1 hidden detail cleared" && words(mail?.file).first?.contains("Call Maria Keller on +1 (415) 555-0132 or write to █ today") == true && traces(of: ["maria@example"], in: mail?.file).isEmpty, "\"Every email address\" alone takes the address, and the link that wrote to it: \(mail?.note ?? "")")
    check(phone?.note == "1 place covered on 1 page" && words(phone?.file).first?.contains("Call Maria Keller on █ or write to maria@example.com today") == true && traces(of: ["555-0132"], in: phone?.file).isEmpty && untouched(phone?.file, secret, page: 2), "\"Every phone number\" alone takes the number, and leaves the third page alone: \(phone?.note ?? "")")
    let small = go(tool, [secret], ["words": "maria keller", "case": "yes"]).first, capital = go(tool, [secret], ["words": "Maria Keller", "case": "yes"]).first
    check(small?.note == "Nothing found" && small?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: secret)) && capital?.note.hasPrefix("2 places covered on 1 page") == true, "with \"Match capitals\" on, \"maria keller\" finds nothing and the PDF goes through as it is; \"Maria Keller\" is found")
    let lines = go(tool, [secret], ["words": "Maria Keller\nKeller", "emails": "yes", "phones": "yes"]).first
    check(lines?.note == made?.note, "words on lines of their own do as words between commas do")
    let part = go(tool, [secret], ["words": "voice"]).first
    check(part?.note == "1 place covered on 1 page" && words(part?.file).first?.hasPrefix("In █ for Maria Keller") == true, "part of a word can go, and what is left of it still reads: \(words(part?.file).first?.prefix(19) ?? "")")
    let detail = go(tool, [secret], ["words": "quarterly"]).first, cleared = detail?.file.flatMap { PDFDocument(url: $0) }?.documentAttributes?[PDFDocumentAttribute.subjectAttribute] as? String
    check(detail?.note == "Nothing on the pages, 1 hidden detail cleared" && cleared == "████ figures" && (0..<4).allSatisfy { untouched(detail?.file, secret, page: $0) }, "a word that is only in the PDF's details is struck from them, and every page stays byte for byte: \(detail?.note ?? "")")

    // PDFs of other makes.
    let apps = go(tool, [typed], all).first, appWords = words(apps?.file)
    print("     a typed PDF with a photograph: \(apps?.note ?? ""); \(Bytes.text(typed.bytes)) became \(Bytes.text(apps?.file?.bytes ?? 0)); pictures \(inside(apps?.file).map { "\($0.width)x\($0.height) \($0.packing)" })")
    let appRead = appWords.joined(separator: " ").lowercased()
    check(apps?.note == "4 places covered on 2 pages" && !["keller", "maria", "555", "example"].contains { appRead.contains($0) } && appWords.first?.contains("reviewed by Dr. Li Wei before it went out. Questions go to") == true && appWords.last == "Photograph taken by █ in Lisbon.", "in a PDF as an app makes one, a name broken over two lines goes too, and the words round it stay: \(appWords.first?.replacingOccurrences(of: "\n", with: " / ") ?? "")")
    check(untouched(apps?.file, typed, page: 1) && inside(apps?.file).map(\.packing).sorted() == ["DCTDecode", "FlateDecode"], "its middle page is untouched, the page of writing is kept dot for dot and the page with a photograph as a JPEG")
    // (Its second page is turned so that its writing runs up the page, and each word then reads as a line of its own.)
    let packed = go(tool, [newer], ["words": "second"]).first
    check(packed?.note == "1 place covered on 1 page" && words(packed?.file) == ["Modern first page", "Modern\n█\npage"] && traces(of: ["second"], in: packed?.file).isEmpty && traces(of: ["second"], in: newer) == ["second in part 7 unpacked"] && untouched(packed?.file, newer, page: 0) && turns(packed?.file) == [0, 270], "a PDF of the newer kind, packed and squeezed, loses the word from its squeezed stream, and keeps its turned page turned")
    let mended = quietly { go(tool, [torn], all).first }
    check((try? PDFParts(damaged)) == nil && mended?.note == "4 places covered on 2 pages" && !words(mended?.file).joined().lowercased().contains("keller") && words(mended?.file).count == 3, "a PDF whose table of parts is wrong is written again by macOS first, and then loses the words all the same")

    // What cannot be done is said, and nothing is left behind.
    let none = watched(tool, [secret], [:]), blank = watched(tool, [secret], ["words": " , ,"])
    check(none.made?.first?.failed == true && none.made?.first?.note == "Type the words to remove, or switch on email addresses or phone numbers." && blank.made?.first?.note == none.made?.first?.note && listing(none.folder).isEmpty, "with nothing to remove it says so: \(none.made?.first?.note ?? "")")
    let absent = go(tool, [secret], ["words": "Zanzibar"]).first
    check(absent?.failed == false && absent?.note == "Nothing found" && absent?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: secret)), "a PDF in which nothing is found goes through as it is, noted \"Nothing found\"")
    let aside = watched(tool, [buried], ["words": "Keller"])
    check(aside.made?.first?.failed == true && aside.made?.first?.note == "redact-buried.pdf still holds “keller” somewhere it cannot be taken out of, so no copy was made." && listing(aside.folder).isEmpty, "a word spelled out where no page shows it cannot be covered, so no copy is made: \(aside.made?.first?.note ?? "")")
    let mixed = go(tool, [locked, broken, owned, typed], all)
    check(mixed.count == 4 && mixed[0].note == "redact-locked.pdf needs a password. Unlock it first." && mixed[1].failed && mixed[1].note.contains("is not a PDF") && mixed[2].failed && mixed[2].note == "redact-limited.pdf is protected by its owner, so nothing can be taken out of it." && !mixed[3].failed, "a locked PDF, one protected by its owner and a file that is no PDF fail by themselves and the rest carry on: \(mixed.count > 2 ? mixed[2].note : "")")
    let halted = watched(tool, [long], ["words": "Page"], stopAfter: 4)
    check(halted.error is Stopped && listing(halted.folder).isEmpty, "stopped part way, it leaves nothing behind")
    check(crowd(tool, dozen, ["words": "Keller"]), "a dozen PDFs redacted at once each come out as they do alone")
    check(kept.same, "Redact PDF leaves the originals alone")
}
