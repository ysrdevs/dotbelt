import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Crops the pages of a PDF: to what is printed on them, with a little room left, or by the same amount
/// off every side. With "Same for every page" on, as much comes off each side of every page as the
/// fullest page allows, so that pages of one size stay one size (an empty page is cropped along with
/// the rest; on its own it has nothing to be cropped to and is left as it is).
///
/// Cropping only sets how much of a page is shown. Nothing is taken out of the file: the words, links
/// and form fields stay, and so does whatever is now out of sight. The new file is the old one, byte
/// for byte, with the new page sizes written after it.
struct CropPDF: EachFileTool {
    let info = ToolInfo(
        id: "crop-pdf", name: "Crop PDF", summary: "Trim the empty margins off the pages of a PDF.",
        group: .pdf, symbol: "rectangle.center.inset.filled",
        words: ["trim", "margins", "border", "whitespace", "cut", "edges", "frame", "size", "ebook", "kindle"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Crop"
    let doing = "Cropping"
    let options = [
        Option(
            key: "how", label: "How", kind: .pick([("trim", "Trim edges"), ("cut", "Set amount")]), start: "trim",
            hint: "What is cropped off is only out of sight. It stays in the file."
        ),
        Option(key: "room", label: "Room to leave", kind: .slider(0...36, step: 2, unit: " pt"), start: "10", when: { $0["how"] != "cut" }),
        Option(key: "amount", label: "Off every side", kind: .slider(1...50, step: 1, unit: " mm"), start: "10", when: { $0["how"] == "cut" }),
        Option(key: "same", label: "Same for every page", kind: .toggle, start: "yes", when: { $0["how"] != "cut" }),
    ]

    /// How much to take off each side of a page as it is seen, in points.
    struct Sides: Equatable {
        var left = 0.0, bottom = 0.0, right = 0.0, top = 0.0

        var least: Double { min(left, bottom, right, top) }
        var most: Double { max(left, bottom, right, top) }

        /// The smaller of the two on every side.
        func fitting(_ other: Sides) -> Sides {
            Sides(left: min(left, other.left), bottom: min(bottom, other.bottom), right: min(right, other.right), top: min(top, other.top))
        }
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let count = document.pageCount
        guard count > 0 else { throw Problem("\(input.lastPathComponent) has no pages.") }
        let shapes = (0..<count).map { index in document.page(at: index).map { PDFLayer.Shape($0) } }

        // What comes off each page, by its index. A page not listed stays as it is.
        var cuts: [Int: Sides] = [:]
        if job.settings["how"] == "cut" {
            let amount = min(max(job.settings.number("amount"), 0), 500), points = amount * 72 / 25.4
            guard points > 0 else { throw Problem("Choose how much to cut off first.") }
            for (index, shape) in shapes.enumerated() {
                guard let shape else { continue }
                guard min(shape.size.width, shape.size.height) - 2 * points >= 8 else {
                    throw Problem("\(Int(amount.rounded())) mm off every side would leave nothing of page \(index + 1). Choose less.")
                }
                cuts[index] = Sides(left: points, bottom: points, right: points, top: points)
            }
        } else {
            let room = min(max(job.settings.number("room"), 0), 200)
            var margins: [Int: Sides] = [:]
            for index in 0..<count {
                try job.check()
                try autoreleasepool {
                    guard let page = document.page(at: index), let shape = shapes[index] else { return }
                    guard let ink = try CropPDF.ink(on: page, seen: shape.size) else { return }
                    margins[index] = Sides(
                        left: max(ink.minX - room, 0), bottom: max(ink.minY - room, 0),
                        right: max(shape.size.width - ink.maxX - room, 0), top: max(shape.size.height - ink.maxY - room, 0)
                    )
                }
                job.progress(0.9 * Double(index + 1) / Double(count))
            }
            if job.settings.flag("same"), let first = margins.values.first {
                let shared = margins.values.reduce(first) { $0.fitting($1) }
                for index in 0..<count where shapes[index] != nil { cuts[index] = shared }
            } else {
                cuts = margins
            }
        }

        // The new box of each page that changes, on the page's own sheet.
        var boxes: [Int: CGRect] = [:]
        for (index, sides) in cuts where sides.most >= 0.5 {
            guard let shape = shapes[index] else { continue }
            let seen = CGRect(
                x: sides.left, y: sides.bottom, width: shape.size.width - sides.left - sides.right,
                height: shape.size.height - sides.bottom - sides.top
            )
            guard seen.width >= 1, seen.height >= 1 else { continue }
            boxes[index] = seen.applying(shape.onto)
        }
        let place = job.place(like: input)
        guard !boxes.isEmpty else {
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "No margins to trim")
        }
        try CropPDF.save(input, boxes: boxes, of: document, to: place, for: job)
        job.progress(1)
        return Output(source: input, file: place, note: PDFPages.count(boxes.count, "page cropped", "pages cropped"))
    }

    // MARK: Finding what is printed

    /// The box round everything printed on a page, in points measured from the bottom left of the
    /// page as it is seen. Nil when the page is empty. The paper is taken to be the colour most of the
    /// page's edge has; a page printed right up to its edges comes back whole.
    static func ink(on page: PDFPage, seen: CGSize) throws -> CGRect? {
        // A hundred dots to the inch finds an edge to within a point; very large pages get fewer.
        let dots = min(100, 2000 * 72 / max(seen.width, seen.height, 1))
        guard let picture = PDFToImages.picture(of: page, dots: Double(dots)) else { throw Problem("A page of this PDF is too large to measure.") }
        let width = picture.width, height = picture.height
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn, width > 2, height > 2 else { throw Problem("A page of this PDF is too large to measure.") }

        // The paper: the colour that most of the outermost ring of dots has.
        var tally: [Int: Int] = [:], ring = 0
        func count(_ x: Int, _ y: Int) {
            let at = (y * width + x) * 4
            tally[(Int(bytes[at]) >> 3) << 10 | (Int(bytes[at + 1]) >> 3) << 5 | Int(bytes[at + 2]) >> 3, default: 0] += 1
            ring += 1
        }
        for x in 0..<width { count(x, 0); count(x, height - 1) }
        for y in 1..<(height - 1) { count(0, y); count(width - 1, y) }
        guard let paper = tally.max(by: { $0.value < $1.value }), paper.value * 2 > ring else {
            return CGRect(origin: .zero, size: seen)
        }
        let red = (paper.key >> 10) << 3 | 4, green = (paper.key >> 5 & 31) << 3 | 4, blue = (paper.key & 31) << 3 | 4
        func printed(_ x: Int, _ y: Int) -> Bool {
            let at = (y * width + x) * 4
            return abs(Int(bytes[at]) - red) > 14 || abs(Int(bytes[at + 1]) - green) > 14 || abs(Int(bytes[at + 2]) - blue) > 14
        }
        func row(_ y: Int) -> Bool { (0..<width).contains { printed($0, y) } }
        guard let top = (0..<height).first(where: row), let bottom = (0..<height).last(where: row) else { return nil }
        func column(_ x: Int) -> Bool { (top...bottom).contains { printed(x, $0) } }
        guard let left = (0..<width).first(where: column), let right = (0..<width).last(where: column) else { return nil }
        // A dot of the picture is this many points; its rows count down from the top.
        let across = seen.width / CGFloat(width), down = seen.height / CGFloat(height)
        return CGRect(
            x: CGFloat(left) * across, y: seen.height - CGFloat(bottom + 1) * down,
            width: CGFloat(right - left + 1) * across, height: CGFloat(bottom - top + 1) * down
        )
    }

    // MARK: Saving

    /// Saves a copy of `source` at `place` in which each page listed shows only its box (measured on
    /// the page's own sheet). The file is added to where it can be; a PDF that cannot be added to has
    /// its pages written again by macOS.
    static func save(_ source: URL, boxes: [Int: CGRect], of document: PDFDocument, to place: URL, for job: Job? = nil) throws {
        do {
            try appended(source, boxes: boxes, pageCount: document.pageCount, to: place)
        } catch {
            try? FileManager.default.removeItem(at: place)
            for (index, box) in boxes {
                guard let page = document.page(at: index) else { continue }
                page.setBounds(box, for: .cropBox)
                // A PDF whose owner forbids changes keeps its pages as they were.
                guard same(page.bounds(for: .cropBox), box) else {
                    throw Problem("\(source.lastPathComponent) does not allow its pages to be changed.")
                }
            }
            try PDFPages.save(document, to: place, for: job)
        }
    }

    private static func same(_ one: CGRect, _ other: CGRect) -> Bool {
        abs(one.minX - other.minX) < 0.05 && abs(one.minY - other.minY) < 0.05 && abs(one.maxX - other.maxX) < 0.05 && abs(one.maxY - other.maxY) < 0.05
    }

    /// The careful way: the file as it is, with the entries of the changed pages written after it.
    static func appended(_ source: URL, boxes: [Int: CGRect], pageCount: Int, to place: URL) throws {
        let bytes = try Data(contentsOf: source, options: .mappedIfSafe)
        let parts = try PDFParts(bytes)
        let spots = try parts.pages()
        guard !parts.isLocked, spots.count == pageCount, boxes.keys.allSatisfy({ $0 >= 0 && $0 < spots.count }),
              Set(boxes.keys.map { spots[$0].number }).count == boxes.count
        else { throw PDFParts.Unreadable() }

        var made: [(number: Int, generation: Int, body: Data)] = []
        for (index, box) in boxes {
            let spot = spots[index]
            var page = spot.facts
            page["CropBox"] = .array([box.minX, box.minY, box.maxX, box.maxY].map { .number(digits($0)) })
            made.append((spot.number, spot.generation, PDFValue.table(page).written))
        }
        made.sort { $0.number < $1.number }

        // After the old file come the new entries, a table saying where they are, and where the table is.
        var out = Data("\n".utf8), places: [(number: Int, generation: Int, offset: Int)] = []
        for item in made {
            places.append((item.number, item.generation, bytes.count + out.count))
            out.append(Data("\(item.number) \(item.generation) obj\n".utf8))
            out.append(item.body)
            out.append(Data("\nendobj\n".utf8))
        }
        var trailer = PDFTable()
        for key in ["Root", "Info", "ID"] { trailer[key] = parts.trailer[key] }
        trailer["Prev"] = .number(String(parts.tableStart))
        let start = bytes.count + out.count, next = parts.free
        if parts.tableIsStream {
            // A file whose table is a stream gets its new table as a stream too, which lists itself.
            places.append((next, 0, start))
            var rows = Data()
            for place in places {
                rows.append(1)
                for shift in stride(from: 32, through: 0, by: -8) { rows.append(UInt8((place.offset >> shift) & 0xFF)) }
                rows.append(UInt8((place.generation >> 8) & 0xFF))
                rows.append(UInt8(place.generation & 0xFF))
            }
            trailer["Type"] = .name("XRef")
            trailer["Size"] = .number(String(next + 1))
            trailer["W"] = .array([.number("1"), .number("5"), .number("2")])
            trailer["Index"] = .array(PDFLayer.runs(places.map(\.number)).flatMap { [.number(String($0.first)), .number(String($0.count))] })
            trailer["Length"] = .number(String(rows.count))
            out.append(Data("\(next) 0 obj\n".utf8))
            out.append(PDFValue.table(trailer).written)
            out.append(Data("\nstream\n".utf8))
            out.append(rows)
            out.append(Data("\nendstream\nendobj\n".utf8))
        } else {
            var table = "xref\n", at = 0
            for run in PDFLayer.runs(places.map(\.number)) {
                table += "\(run.first) \(run.count)\n"
                for place in places[at..<(at + run.count)] { table += String(format: "%010d %05d n \n", place.offset, place.generation) }
                at += run.count
            }
            trailer["Size"] = .number(String(next))
            out.append(Data(table.utf8))
            out.append(Data("trailer\n".utf8))
            out.append(PDFValue.table(trailer).written)
            out.append(Data("\n".utf8))
        }
        out.append(Data("startxref\n\(start)\n%%EOF\n".utf8))

        try bytes.write(to: place)
        let handle = try FileHandle(forWritingTo: place)
        try handle.seekToEnd()
        try handle.write(contentsOf: out)
        try handle.close()

        // The new file must open, have every page it had, and show the boxes asked for; if not, it is
        // done the other way.
        guard let check = PDFDocument(url: place), check.pageCount == pageCount, !check.isLocked,
              boxes.allSatisfy({ index, box in check.page(at: index).map { same($0.bounds(for: .cropBox), box) } == true })
        else { throw PDFParts.Unreadable() }
    }

    /// A measure the way a PDF writes it: plain digits, no more than two after the point.
    private static func digits(_ value: CGFloat) -> String {
        var text = String(format: "%.2f", Double(value))
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}
