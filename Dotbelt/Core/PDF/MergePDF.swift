import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Joins several PDFs into one, in the order they are listed.
struct MergePDF: FileTool {
    let info = ToolInfo(
        id: "merge-pdf", name: "Merge PDFs", summary: "Join several PDFs into one, in the order you choose.",
        group: .pdf, symbol: "doc.on.doc", words: ["combine", "join", "append"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Merge"
    let doing = "Merging"
    let together = true
    let least = 2

    /// A link from one page to another, by where both are in the merged PDF.
    private struct Jump {
        let page: Int
        let bounds: CGRect
        let target: Int
        let point: CGPoint
    }

    func run(_ job: Job) throws -> [Output] {
        let merged = PDFDocument()
        let contents = PDFOutline()
        var jumps: [Jump] = []
        for (index, input) in job.inputs.enumerated() {
            try job.check()
            let document = try PDFFile.open(input)
            let first = merged.pageCount
            // Each page of this PDF, by its number there, as it now is in the merged one.
            var copies: [Int: PDFPage] = [:]
            for number in 0..<document.pageCount {
                guard let page = document.page(at: number)?.copy() as? PDFPage else { continue }
                // Where its links to other pages lead is noted, to be put right once it is saved.
                for note in page.annotations where note.type == "Link" {
                    guard let old = (note.action as? PDFActionGoTo)?.destination ?? note.destination, let target = old.page else { continue }
                    let there = document.index(for: target)
                    if there != NSNotFound { jumps.append(Jump(page: merged.pageCount, bounds: note.bounds, target: first + there, point: old.point)) }
                }
                merged.insert(page, at: merged.pageCount)
                copies[number] = page
            }
            MergePDF.carry(document.outlineRoot, into: contents, from: document, copies)
            job.progress(Double(index + 1) / Double(job.inputs.count + 2))
        }
        if contents.numberOfChildren > 0 { merged.outlineRoot = contents }
        let place = job.place("Merged", "pdf")
        guard merged.pageCount > 0, merged.write(to: place) else {
            try? FileManager.default.removeItem(at: place)
            throw Problem("The merged PDF could not be saved.")
        }
        let count = merged.pageCount
        do {
            try job.check()
            try MergePDF.mend(place, jumps)
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        job.progress(1)
        return [Output(file: place, note: "\(count) pages")]
    }

    /// A page copied into another PDF keeps its links to other pages, but macOS writes where each one
    /// leads wrongly, whatever is done to the link beforehand: they all end up at the first page, or
    /// nowhere. So the saved file is put right directly. Each such link is found again by its page and
    /// its place on it, and a corrected copy of it is added to the end of the file, which is how a PDF
    /// is changed without writing it all again. If anything about the file is not as expected, it is
    /// left exactly as macOS saved it.
    private static func mend(_ place: URL, _ jumps: [Jump]) throws {
        guard !jumps.isEmpty, let bytes = try? Data(contentsOf: place, options: .mappedIfSafe), let parts = try? PDFParts(bytes),
              !parts.isLocked, !parts.tableIsStream, let pages = try? parts.pages()
        else { return }
        func number(_ value: PDFValue?) -> CGFloat? {
            if case .number(let written)? = parts.resolved(value), let double = Double(written) { return CGFloat(double) }
            return nil
        }
        var changed: [(number: Int, generation: Int, body: Data)] = []
        for (index, here) in Dictionary(grouping: jumps, by: \.page) where index < pages.count {
            var left = here
            for case .ref(let object, let generation) in parts.resolved(pages[index].facts["Annots"])?.items ?? [] {
                guard var facts = (try? parts.object(object))?.value.table, case .name("Link")? = parts.resolved(facts["Subtype"]),
                      let rect = parts.resolved(facts["Rect"])?.items, rect.count == 4,
                      let x0 = number(rect[0]), let y0 = number(rect[1]), let x1 = number(rect[2]), let y1 = number(rect[3])
                else { continue }
                // A link to a website has no page to lead to and is left alone.
                if case .table(let action)? = parts.resolved(facts["A"]), case .name(let kind)? = parts.resolved(action["S"]), kind != "GoTo" { continue }
                let box = CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
                guard let match = left.firstIndex(where: {
                    abs($0.bounds.minX - box.minX) < 1 && abs($0.bounds.minY - box.minY) < 1 && abs($0.bounds.width - box.width) < 1 && abs($0.bounds.height - box.height) < 1
                }) else { continue }
                let jump = left.remove(at: match)
                guard jump.target < pages.count else { continue }
                facts["A"] = nil
                // A link that names no spot on its page holds a number too large to mean anything there.
                func spot(_ value: CGFloat) -> PDFValue {
                    value.isFinite && abs(value) < 1_000_000 ? .number(String(Int(value.rounded()))) : .null
                }
                facts["Dest"] = .array([
                    .ref(pages[jump.target].number, pages[jump.target].generation), .name("XYZ"), spot(jump.point.x), spot(jump.point.y), .null,
                ])
                changed.append((object, generation, PDFValue.table(facts).written))
            }
        }
        guard !changed.isEmpty else { return }

        var out = Data("\n".utf8), table = "xref\n"
        for item in changed.sorted(by: { $0.number < $1.number }) {
            table += "\(item.number) 1\n" + String(format: "%010d %05d n \n", bytes.count + out.count, item.generation)
            out.append(Data("\(item.number) \(item.generation) obj\n".utf8))
            out.append(item.body)
            out.append(Data("\nendobj\n".utf8))
        }
        let start = bytes.count + out.count
        var trailer = PDFTable()
        for key in ["Root", "Info", "ID"] { trailer[key] = parts.trailer[key] }
        trailer["Prev"] = .number(String(parts.tableStart))
        trailer["Size"] = .number(String(parts.free))
        out.append(Data(table.utf8))
        out.append(Data("trailer\n".utf8))
        out.append(PDFValue.table(trailer).written)
        out.append(Data("\nstartxref\n\(start)\n%%EOF\n".utf8))

        let before = UInt64(bytes.count), count = pages.count
        guard let handle = try? FileHandle(forWritingTo: place) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: out)
        try? handle.synchronize()
        // If the Mac's own reader does not open the result with every page, the addition is taken off again.
        if PDFDocument(url: place)?.pageCount != count { try? handle.truncate(atOffset: before) }
    }

    /// Where a link or a contents entry leads, as the same spot on the copy of the page it led to.
    /// Nil when it led nowhere in `document`.
    private static func moved(_ destination: PDFDestination?, from document: PDFDocument, _ copies: [Int: PDFPage]) -> PDFDestination? {
        guard let destination, let page = destination.page else { return nil }
        let number = document.index(for: page)
        guard number != NSNotFound, let copy = copies[number] else { return nil }
        return PDFDestination(page: copy, at: destination.point)
    }

    /// Adds a PDF's table of contents (the outline a reader shows) to the merged one's, entry by
    /// entry, each leading to the copy of its page.
    private static func carry(_ outline: PDFOutline?, into parent: PDFOutline, from document: PDFDocument, _ copies: [Int: PDFPage]) {
        guard let outline else { return }
        for index in 0..<outline.numberOfChildren {
            guard let child = outline.child(at: index) else { continue }
            let entry = PDFOutline()
            entry.label = child.label
            entry.isOpen = child.isOpen
            if let jump = child.action as? PDFActionGoTo, let new = moved(jump.destination, from: document, copies) {
                entry.destination = new
            } else if let new = moved(child.destination, from: document, copies) {
                entry.destination = new
            } else if let action = child.action, !(action is PDFActionGoTo) {
                entry.action = action
            }
            parent.insertChild(entry, at: parent.numberOfChildren)
            carry(child, into: entry, from: document, copies)
        }
    }
}
