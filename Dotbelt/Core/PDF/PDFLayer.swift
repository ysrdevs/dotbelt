import CoreGraphics
import CoreText
import Foundation
import PDFKit

/// Draws on top of pages of a PDF and saves the result as a new PDF: page numbers, a watermark, a
/// signature, or words nobody sees over a scan.
///
/// The new drawing becomes part of the page. Everything that was in the file is left exactly as it was:
/// the new file is the old one, byte for byte, with the additions written after it, the way a PDF is
/// meant to be added to. So words can still be selected, links and form fields still work, and no
/// picture is saved again. A PDF that cannot be added to that way (one that is locked or limited by its
/// owner, or damaged) has its pages written again by macOS instead, which keeps words, links and
/// pictures but not the file's own bytes.
enum PDFLayer {
    /// Draws what goes on one page. `page` is the page's index, from 0. `size` is the size of the page
    /// as it is seen, in points: turned the way it is shown, and only the part its crop box leaves. The
    /// context is laid out the same way, with its origin at the bottom left of what is seen.
    typealias Drawing = (_ page: Int, _ size: CGSize, _ context: CGContext) -> Void

    /// How a page is seen: its size, and the change that takes a point of what is seen (measured from
    /// its bottom left) to where it is on the page's own sheet.
    struct Shape {
        let size: CGSize
        let onto: CGAffineTransform

        init(_ page: PDFPage) {
            let box = page.bounds(for: .cropBox)
            switch ((page.rotation % 360) + 360) % 360 {
            case 90:
                size = CGSize(width: box.height, height: box.width)
                onto = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.maxX, ty: box.minY)
            case 180:
                size = box.size
                onto = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.maxX, ty: box.maxY)
            case 270:
                size = CGSize(width: box.height, height: box.width)
                onto = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: box.minX, ty: box.maxY)
            default:
                size = box.size
                onto = CGAffineTransform(translationX: box.minX, y: box.minY)
            }
        }
    }

    /// Saves a copy of `source` at `place` with `draw` run on each of `pages` (indexes from 0; any past
    /// the end are left out). `password` opens a locked PDF. Throws a `Problem` in plain words when the
    /// PDF cannot be opened or the new one cannot be saved, and `Stopped` when the job is stopped.
    static func save(
        _ source: URL, password: String = "", pages: [Int], to place: URL, for job: Job? = nil, draw: @escaping Drawing
    ) throws {
        let document = try PDFFile.open(source, password: password)
        guard place.standardizedFileURL.path != source.standardizedFileURL.path else { throw Problem("The new PDF needs a place of its own.") }
        let wanted = Set(pages).filter { $0 >= 0 && $0 < document.pageCount }.sorted()
        let shapes = wanted.compactMap { index in document.page(at: index).map { (index, Shape($0)) } }
        do {
            try appended(source, pageCount: document.pageCount, shapes: shapes, to: place, for: job, draw: draw)
        } catch is Stopped {
            try? FileManager.default.removeItem(at: place)
            throw Stopped()
        } catch {
            try? FileManager.default.removeItem(at: place)
            try redrawn(source, password: password, shapes: shapes, to: place, for: job, draw: draw)
        }
    }

    /// A line of words ready to draw or measure, in a font that ships with macOS (another is found for
    /// letters the font does not have).
    static func line(_ words: String, font name: String, size: CGFloat, color: CGColor = CGColor(gray: 0, alpha: 1)) -> CTLine {
        let text = NSAttributedString(string: words, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(name as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            // Joined letters such as fi would be read back from the PDF as one odd character.
            NSAttributedString.Key(kCTLigatureAttributeName as String): 0,
        ])
        return CTLineCreateWithAttributedString(text)
    }

    // MARK: Adding to the file

    /// The careful way: the file as it is, with the new drawing and the changed page entries after it.
    static func appended(
        _ source: URL, pageCount: Int, shapes: [(index: Int, shape: Shape)], to place: URL, for job: Job? = nil, draw: Drawing
    ) throws {
        let bytes = try Data(contentsOf: source, options: .mappedIfSafe)
        let parts = try PDFParts(bytes)
        let spots = try parts.pages()
        guard !parts.isLocked, spots.count == pageCount, Set(shapes.map { spots[$0.index].number }).count == shapes.count else {
            throw PDFParts.Unreadable()
        }

        // The new drawing is made as a PDF of its own, a page for each page drawn on, and taken apart.
        let drawn = NSMutableData()
        guard let consumer = CGDataConsumer(data: drawn), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw PDFParts.Unreadable()
        }
        for (count, entry) in shapes.enumerated() {
            if let job, (try? job.check()) == nil {
                context.closePDF()
                throw Stopped()
            }
            var box = CGRect(origin: .zero, size: entry.shape.size)
            context.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            context.saveGState()
            draw(entry.index, entry.shape.size, context)
            context.restoreGState()
            context.endPDFPage()
            job?.progress(0.9 * Double(count + 1) / Double(shapes.count))
        }
        context.closePDF()
        let layer = try PDFParts(drawn as Data)
        let sheets = try layer.pages()
        guard sheets.count == shapes.count else { throw PDFParts.Unreadable() }

        var next = parts.free
        var made: [(number: Int, generation: Int, body: Data)] = []
        func add(_ body: Data) -> Int {
            made.append((next, 0, body))
            next += 1
            return next - 1
        }

        // What the drawing points at (fonts, pictures) comes along under new numbers, once each.
        var moved: [Int: Int] = [:], waiting: [Int] = []
        func carried(_ value: PDFValue) -> PDFValue {
            switch value {
            case .ref(let number, _):
                if moved[number] == nil {
                    moved[number] = next
                    next += 1
                    waiting.append(number)
                }
                return .ref(moved[number] ?? 0, 0)
            case .array(let items):
                return .array(items.map(carried))
            case .table(let table):
                var copy = PDFTable()
                for key in table.keys { copy[key] = table[key].map(carried) }
                return .table(copy)
            default:
                return value
            }
        }

        let open = add(stream(PDFTable(), Data("q".utf8)))
        var forms: [Data: Int] = [:], tails: [String: Int] = [:]
        var groups: [String: (number: Int, resources: PDFTable, pictures: PDFTable, names: [Int: String])] = [:]
        for (sheet, entry) in zip(sheets, shapes) {
            // The drawing for this page, as a picture a page can show. The same drawing is kept once.
            guard case .ref(let number, _)? = sheet.facts["Contents"], let content = try? layer.object(number),
                  let facts = content.value.table, let data = content.data
            else { throw PDFParts.Unreadable() }
            var form = PDFTable()
            form["Type"] = .name("XObject")
            form["Subtype"] = .name("Form")
            form["BBox"] = .array([0, 0, entry.shape.size.width, entry.shape.size.height].map { .number(digits($0)) })
            form["Resources"] = carried(layer.resolved(sheet.resources) ?? .table(PDFTable()))
            for key in ["Filter", "DecodeParms"] { form[key] = facts[key].map(carried) }
            let body = stream(form, data)
            let picture = forms[body] ?? add(body)
            forms[body] = picture

            // The page's resources, with the drawing added under a name nothing else there has.
            let spot = spots[entry.index]
            var group = groups[spot.shared] ?? {
                let resources = parts.resolved(spot.resources)?.table ?? PDFTable()
                next += 1
                return (number: next - 1, resources: resources, pictures: parts.resolved(resources["XObject"])?.table ?? PDFTable(), names: [:])
            }()
            var name = group.names[picture] ?? ""
            if name.isEmpty {
                var count = group.names.count + 1
                while group.pictures["Dotbelt\(count)"] != nil { count += 1 }
                name = "Dotbelt\(count)"
                group.names[picture] = name
                group.pictures[name] = .ref(picture, 0)
            }
            groups[spot.shared] = group

            // The page draws what it always drew, kept to itself, and then the new drawing where it is seen.
            let onto = entry.shape.onto
            let words = "Q q " + [onto.a, onto.b, onto.c, onto.d, onto.tx, onto.ty].map(digits).joined(separator: " ") + " cm /\(name) Do Q"
            let tail = tails[words] ?? add(stream(PDFTable(), Data(words.utf8)))
            tails[words] = tail
            var contents: [PDFValue] = [.ref(open, 0)]
            switch spot.facts["Contents"] {
            case .ref(let number, let generation)?: contents += parts.resolved(.ref(number, generation))?.items ?? [.ref(number, generation)]
            case .array(let items)?: contents += items
            default: break
            }
            var page = spot.facts
            page["Contents"] = .array(contents + [.ref(tail, 0)])
            page["Resources"] = .ref(group.number, 0)
            made.append((spot.number, spot.generation, PDFValue.table(page).written))
        }
        for group in groups.values {
            var resources = group.resources
            resources["XObject"] = .table(group.pictures)
            made.append((group.number, 0, PDFValue.table(resources).written))
        }
        while let number = waiting.popLast() {
            let object = try layer.object(number)
            if let data = object.data, let facts = object.value.table {
                guard let copy = carried(.table(facts)).table else { continue }
                made.append((moved[number] ?? 0, 0, stream(copy, data)))
            } else {
                made.append((moved[number] ?? 0, 0, carried(object.value).written))
            }
        }

        // After the old file come the new objects, a table saying where they are, and where the table is.
        var out = Data("\n".utf8), places: [(number: Int, generation: Int, offset: Int)] = []
        func write(_ number: Int, _ generation: Int, _ body: Data) {
            places.append((number, generation, bytes.count + out.count))
            out.append(Data("\(number) \(generation) obj\n".utf8))
            out.append(body)
            out.append(Data("\nendobj\n".utf8))
        }
        made.sort { $0.number < $1.number }
        for item in made { write(item.number, item.generation, item.body) }
        var trailer = PDFTable()
        for key in ["Root", "Info", "ID"] { trailer[key] = parts.trailer[key] }
        trailer["Prev"] = .number(String(parts.tableStart))
        let start = bytes.count + out.count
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
            trailer["Index"] = .array(runs(places.map(\.number)).flatMap { [.number(String($0.first)), .number(String($0.count))] })
            out.append(Data("\(next) 0 obj\n".utf8))
            out.append(stream(trailer, rows))
            out.append(Data("\nendobj\n".utf8))
        } else {
            var table = "xref\n", at = 0
            for run in runs(places.map(\.number)) {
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

        // The new file must open and have every page it had; if not, it is done the other way.
        guard let check = CGPDFDocument(place as CFURL), check.numberOfPages == pageCount,
              shapes.allSatisfy({ check.page(at: $0.index + 1) != nil })
        else { throw PDFParts.Unreadable() }
        job?.progress(1)
    }

    /// A stream object: its dictionary, with its length, and its bytes.
    private static func stream(_ facts: PDFTable, _ data: Data) -> Data {
        var facts = facts
        facts["Length"] = .number(String(data.count))
        var out = PDFValue.table(facts).written
        out.append(Data("\nstream\n".utf8))
        out.append(data)
        out.append(Data("\nendstream".utf8))
        return out
    }

    /// Numbers in rising order, as runs of numbers that follow one another.
    static func runs(_ numbers: [Int]) -> [(first: Int, count: Int)] {
        var runs: [(first: Int, count: Int)] = []
        for number in numbers {
            if let last = runs.last, last.first + last.count == number {
                runs[runs.count - 1].count += 1
            } else {
                runs.append((number, 1))
            }
        }
        return runs
    }

    /// A measure the way a PDF writes it: plain digits, no more than four after the point.
    private static func digits(_ value: CGFloat) -> String {
        var text = String(format: "%.4f", Double(value))
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    // MARK: Writing the pages again

    /// A page that draws something more on top of itself when it is saved.
    private final class Page: PDFPage {
        var more: ((CGContext) -> Void)?

        override func draw(with box: PDFDisplayBox, to context: CGContext) {
            super.draw(with: box, to: context)
            more?(context)
        }
    }

    private final class Pages: NSObject, PDFDocumentDelegate {
        func classForPage() -> AnyClass { Page.self }
    }

    /// The other way, for PDFs that cannot be added to: macOS writes every page again with the new
    /// drawing on it. Words stay words and links stay links.
    static func redrawn(
        _ source: URL, password: String = "", shapes: [(index: Int, shape: Shape)], to place: URL, for job: Job? = nil,
        draw: @escaping Drawing
    ) throws {
        let pages = Pages()
        guard let document = PDFDocument(url: source) else { throw Problem("\(source.lastPathComponent) is not a PDF that can be opened.") }
        // Set before any page is asked for, so that every page is one that can draw more.
        document.delegate = pages
        if document.isLocked, !document.unlock(withPassword: password) {
            throw Problem("\(source.lastPathComponent) needs a password. Unlock it first.")
        }
        for entry in shapes {
            guard let page = document.page(at: entry.index) as? Page else { throw Problem("\(source.lastPathComponent) could not be changed.") }
            // Written this way, a sheet that does not start at 0, 0 is moved so that it does.
            let sheet = page.bounds(for: .mediaBox)
            page.more = { context in
                context.saveGState()
                context.translateBy(x: -sheet.minX, y: -sheet.minY)
                context.concatenate(entry.shape.onto)
                draw(entry.index, entry.shape.size, context)
                context.restoreGState()
            }
        }
        try PDFPages.save(document, to: place, for: job)
    }
}
