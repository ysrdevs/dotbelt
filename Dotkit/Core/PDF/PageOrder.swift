import CoreGraphics
import Foundation
import PDFKit

/// The working parts of a page organiser: saving a PDF with its pages in a new order, some left out,
/// some turned, some twice; and making the small picture of a page that a grid of pages shows.
///
/// A screen keeps a list of `Step`s, one for each page it shows, in the order shown. Dragging a page
/// moves its step; deleting a page removes its step; turning a page adds 90 to its step's `turn`;
/// duplicating a page adds a second step with the same `page`. `save` writes what the list says.
///
///     let document = try PDFFile.open(url)                       // throws a Problem if locked
///     var steps = (0..<document.pageCount).map { PageOrder.Step(page: $0) }
///     steps.swapAt(0, 1); steps[2].turn = 90; steps.removeLast()
///     try PageOrder.save(url, steps: steps, to: newPlace)
enum PageOrder {
    /// One page of the result.
    struct Step: Equatable {
        /// Which page of the source this is: its index, counted from 0.
        let page: Int
        /// Extra turning, clockwise, in degrees: 0, 90, 180 or 270. It is added to any turn the page
        /// already has in the source, so 0 always means "as it is now".
        var turn: Int

        init(page: Int, turn: Int = 0) {
            self.page = page
            self.turn = turn
        }
    }

    /// Writes a new PDF at `place` holding the pages `steps` name, in that order. The source is not
    /// changed. A page left out of `steps` is gone from the result, and so is everything only it used;
    /// a page named twice is there twice.
    ///
    /// The pages themselves are not written again: every part of the PDF that is kept goes into the new
    /// file exactly as it was, so words, fonts and pictures are untouched. Links, notes and form fields
    /// on the pages that are kept stay on them, and a link to another page still leads to that page
    /// wherever it has moved. The title and author are kept. Entries of the outline (the table of
    /// contents a reader shows) that point at a page which is gone are taken out, and so are links to
    /// such pages. `password` opens a locked PDF, and the result is locked the same way.
    ///
    /// (A damaged PDF, or a locked one of the newer kind, cannot be taken apart like that. macOS then
    /// writes each page again: words stay words, but links between pages and the outline may no longer
    /// lead to the right page.)
    ///
    /// Throws a `Problem`, in words that can be shown, when the PDF cannot be opened, the password is
    /// wrong, `steps` is empty, a step names a page that is not there or a turn that is not a quarter
    /// turn, the PDF's owner forbids rearranging it, `place` is the source itself, or the result
    /// cannot be saved. Blocks until done; call it away from the main thread.
    static func save(_ source: URL, password: String = "", steps: [Step], to place: URL) throws {
        let document = try PDFFile.open(source, password: password)
        let count = document.pageCount
        guard place.standardizedFileURL.path != source.standardizedFileURL.path else { throw Problem("The new PDF needs a place of its own.") }
        guard !steps.isEmpty else { throw Problem("Keep at least one page.") }
        guard steps.allSatisfy({ $0.page >= 0 && $0.page < count }) else {
            throw Problem("\(source.lastPathComponent) has \(PDFPages.count(count, "page", "pages")), and a page past the end was asked for.")
        }
        guard steps.allSatisfy({ $0.turn % 90 == 0 }) else { throw Problem("Pages can only be turned by quarter turns.") }
        guard document.allowsDocumentAssembly else { throw Problem("\(source.lastPathComponent) does not allow its pages to be rearranged.") }
        do {
            try copied(source, password: password, pageCount: count, steps: steps, to: place)
        } catch {
            try? FileManager.default.removeItem(at: place)
            try redrawn(document, named: source.lastPathComponent, steps: steps, to: place)
        }
    }

    // MARK: Taking the PDF apart

    /// The careful way: a new file holding the parts of the old one that the new pages need, each
    /// exactly as it was and under the number it had, with a new list of pages.
    private static func copied(_ source: URL, password: String, pageCount: Int, steps: [Step], to place: URL) throws {
        let bytes = try Data(contentsOf: source, options: .mappedIfSafe)
        let parts = try PDFParts(bytes)
        let spots = try parts.pages()
        guard spots.count == pageCount, Set(spots.map(\.number)).count == spots.count, case .ref(let root, _)? = parts.trailer["Root"],
              var catalog = try parts.object(root).value.table
        else { throw PDFParts.Unreadable() }
        var next = parts.free, changed: [Int: PDFValue] = [:]
        let gone = Set(spots.map(\.number)).subtracting(steps.map { spots[$0.page].number })
        func pointer(_ number: Int) -> PDFValue { .ref(number, parts.generation(of: number)) }

        /// The page a link or an outline entry leads to, when it names the page itself.
        func target(_ facts: PDFTable) -> Int? {
            var place = parts.resolved(facts["Dest"])
            if place == nil, let action = parts.resolved(facts["A"])?.table, action["S"]?.isName == "GoTo" { place = parts.resolved(action["D"]) }
            if case .ref(let page, _)? = place?.items?.first { return page }
            return nil
        }

        // The pages, in their new order, under one new list. Each says for itself what it used to be
        // handed down from the lists above it.
        let list = next
        next += 1
        var kids: [PDFValue] = [], used: Set<Int> = []
        for step in steps {
            let spot = spots[step.page]
            var facts = spot.facts
            for key in ["Resources", "MediaBox", "CropBox", "Rotate"] where facts[key] == nil { facts[key] = spot.handed[key] }
            let turn = (parts.resolved(facts["Rotate"])?.whole ?? 0) + step.turn
            facts["Rotate"] = .number(String(((turn % 360) + 360) % 360))
            facts["Parent"] = .ref(list, 0)
            if let notes = parts.resolved(facts["Annots"])?.items {
                // A link to a page that is gone has nowhere to lead.
                facts["Annots"] = .array(notes.filter { note in
                    guard let link = parts.resolved(note)?.table, link["Subtype"]?.isName == "Link", let page = target(link) else { return true }
                    return !gone.contains(page)
                })
            }
            if used.insert(spot.number).inserted {
                changed[spot.number] = .table(facts)
                kids.append(pointer(spot.number))
                continue
            }
            // A page used again is a new page with the same contents, and its own copies of the links,
            // notes and fields on it. (In a locked PDF a copy could not be read, so there they are shared.)
            let number = next
            next += 1
            if !parts.isLocked, let notes = facts["Annots"]?.items {
                facts["Annots"] = .array(notes.map { note in
                    guard case .ref = note, var copy = parts.resolved(note)?.table else { return note }
                    copy["P"] = .ref(number, 0)
                    changed[next] = .table(copy)
                    next += 1
                    return .ref(next - 1, 0)
                })
            }
            changed[number] = .table(facts)
            kids.append(.ref(number, 0))
        }
        var pages = PDFTable()
        pages["Type"] = .name("Pages")
        pages["Kids"] = .array(kids)
        pages["Count"] = .number(String(kids.count))
        changed[list] = .table(pages)
        catalog["Pages"] = .ref(list, 0)

        // The outline, without the entries that led to pages that are gone.
        if !gone.isEmpty, case .ref(let top, _)? = catalog["Outlines"], var head = try parts.object(top).value.table {
            /// Ties an entry to the entries left under it, and counts them.
            func tie(_ entry: inout PDFTable, to below: [Int]) {
                entry["First"] = below.first.map(pointer)
                entry["Last"] = below.last.map(pointer)
                let shown = below.count + below.reduce(0) { $0 + max(changed[$1]?.table?["Count"]?.whole ?? 0, 0) }
                entry["Count"] = below.isEmpty ? nil : .number(String((entry["Count"]?.whole ?? 0) < 0 ? -shown : shown))
            }
            /// The entries left under one entry, in order, each tied to its neighbours.
            func under(_ parent: Int, _ facts: PDFTable, _ depth: Int) throws -> [Int] {
                var left: [Int] = [], seen: Set<Int> = [], at = facts["First"]
                while case .ref(let number, _)? = at, seen.insert(number).inserted, depth < 64, seen.count < 100_000 {
                    guard var entry = try parts.object(number).value.table else { break }
                    at = entry["Next"]
                    let below = try under(number, entry, depth + 1)
                    if target(entry).map({ gone.contains($0) }) == true {
                        // An entry with good entries under it stays, and leads where the first of them leads.
                        guard let lead = below.first.flatMap({ changed[$0]?.table }) else { continue }
                        entry["Dest"] = lead["Dest"]
                        entry["A"] = lead["A"]
                    }
                    tie(&entry, to: below)
                    changed[number] = .table(entry)
                    left.append(number)
                }
                for (index, number) in left.enumerated() {
                    guard var entry = changed[number]?.table else { continue }
                    entry["Parent"] = pointer(parent)
                    entry["Prev"] = index > 0 ? pointer(left[index - 1]) : nil
                    entry["Next"] = index + 1 < left.count ? pointer(left[index + 1]) : nil
                    changed[number] = .table(entry)
                }
                return left
            }
            let left = try under(top, head, 0)
            tie(&head, to: left)
            changed[top] = .table(head)
            if left.isEmpty { catalog["Outlines"] = nil }
        }
        changed[root] = .table(catalog)

        // Everything the new file's start leads to is written out; what only the pages that are gone
        // used is never reached, and anything else that pointed at such a page now points at nothing.
        var waiting: [Int] = [], reached: Set<Int> = []
        func kept(_ value: PDFValue) -> PDFValue {
            switch value {
            case .ref(let number, _):
                if gone.contains(number) { return .null }
                if reached.insert(number).inserted { waiting.append(number) }
                return value
            case .array(let items):
                return .array(items.map(kept))
            case .table(let table):
                var copy = PDFTable()
                for key in table.keys { copy[key] = table[key].map(kept) }
                return .table(copy)
            default:
                return value
            }
        }
        var trailer = PDFTable()
        for key in ["Root", "Info", "ID", "Encrypt"] { trailer[key] = parts.trailer[key].map(kept) }

        guard FileManager.default.createFile(atPath: place.path, contents: nil) else { throw PDFParts.Unreadable() }
        let handle = try FileHandle(forWritingTo: place)
        var written = 0, pending = Data(), places: [(number: Int, generation: Int, offset: Int)] = []
        func put(_ data: Data) throws {
            pending.append(data)
            written += data.count
            if pending.count > 4_000_000 {
                try handle.write(contentsOf: pending)
                pending = Data()
            }
        }
        // The first line says which kind of PDF this is; the second tells programs it is not plain text.
        let first = bytes.prefix(16).split(whereSeparator: { $0 == 0x0A || $0 == 0x0D }).first.map { Data($0) } ?? Data()
        try put(first.starts(with: Data("%PDF-".utf8)) ? first : Data("%PDF-1.7".utf8))
        try put(Data([0x0A, 0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]))
        while let number = waiting.popLast() {
            let generation = parts.generation(of: number)
            var body: Data
            if let made = changed[number] {
                body = kept(made).written
            } else {
                let object = try parts.object(number)
                if let data = object.data, var facts = object.value.table {
                    facts["Length"] = .number(String(data.count))
                    body = kept(.table(facts)).written
                    body.append(Data("\nstream\n".utf8))
                    body.append(data)
                    body.append(Data("\nendstream".utf8))
                } else {
                    body = kept(object.value).written
                }
            }
            places.append((number, generation, written))
            try put(Data("\(number) \(generation) obj\n".utf8))
            try put(body)
            try put(Data("\nendobj\n".utf8))
        }
        places.sort { $0.number < $1.number }
        let start = written
        var table = "xref\n0 1\n0000000000 65535 f \n", at = 0
        for run in PDFLayer.runs(places.map(\.number)) {
            table += "\(run.first) \(run.count)\n"
            for place in places[at..<(at + run.count)] { table += String(format: "%010d %05d n \n", place.offset, place.generation) }
            at += run.count
        }
        trailer["Size"] = .number(String((places.last?.number ?? 0) + 1))
        try put(Data(table.utf8))
        try put(Data("trailer\n".utf8))
        try put(PDFValue.table(trailer).written)
        try put(Data("\nstartxref\n\(start)\n%%EOF\n".utf8))
        try handle.write(contentsOf: pending)
        try handle.close()

        // The new file must open and have the pages asked for; if not, it is done the other way.
        guard let check = PDFDocument(url: place), !check.isLocked || check.unlock(withPassword: password), check.pageCount == steps.count else {
            throw PDFParts.Unreadable()
        }
    }

    // MARK: Writing the pages again

    /// The other way, for a PDF that cannot be taken apart: macOS moves the pages and writes them again.
    private static func redrawn(_ document: PDFDocument, named name: String, steps: [Step], to place: URL) throws {
        let originals = (0..<document.pageCount).compactMap { document.page(at: $0) }
        guard originals.count == document.pageCount else { throw Problem("\(name) could not be read.") }
        let turns = originals.map(\.rotation)
        // The first time a page is used it is the page itself; after that it is a copy.
        var used: Set<Int> = [], pages: [PDFPage] = []
        for step in steps {
            if used.insert(step.page).inserted {
                pages.append(originals[step.page])
            } else if let copy = originals[step.page].copy() as? PDFPage {
                pages.append(copy)
            }
        }
        guard pages.count == steps.count else { throw Problem("\(name) could not be rearranged.") }
        if steps.map(\.page) != Array(0..<originals.count) {
            for index in (0..<originals.count).reversed() { document.removePage(at: index) }
            for (index, page) in pages.enumerated() { document.insert(page, at: index) }
        }
        for (page, step) in zip(pages, steps) { page.rotation = (((turns[step.page] + step.turn) % 360) + 360) % 360 }
        try PDFPages.save(document, to: place)
    }

    // MARK: Pictures of pages

    /// A picture of a page for a grid of pages: on white, the right way up (its own turn applied, and
    /// only the part its crop box leaves), fitted inside a square `side` points on a side. `scale` is
    /// the dots for each point: 2 on a Retina screen. The picture is `side * scale` dots along its
    /// longer side and keeps the page's proportions. Notes and filled-in form fields are drawn as
    /// Preview shows them. Nil when the page has no size.
    ///
    /// To show a page with a step's extra turn, turn the picture in the view (`rotationEffect`) rather
    /// than making a new one.
    ///
    /// Safe to call from any thread, and for several pages of one PDF at once. Keep hold of the page's
    /// `PDFDocument` until this has returned: a page does not keep its own PDF alive.
    static func thumbnail(_ page: PDFPage, side: CGFloat, scale: CGFloat) -> CGImage? {
        let seen = PDFLayer.Shape(page).size
        guard seen.width > 0, seen.height > 0, side > 0, scale > 0 else { return nil }
        let fit = side * scale / max(seen.width, seen.height)
        let width = max(Int((seen.width * fit).rounded()), 1), height = max(Int((seen.height * fit).rounded()), 1)
        guard width <= 16_000, height <= 16_000,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: fit, y: fit)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }
}
