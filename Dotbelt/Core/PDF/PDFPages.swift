import Foundation
import PDFKit

/// What several PDF tools share: taking pages out into a new PDF, saving it, and naming numbered files.
enum PDFPages {
    /// A new PDF holding copies of some of a PDF's pages (counted from 1), in the order given. The title,
    /// author and the like come along.
    static func copy(_ pages: [Int], of document: PDFDocument) -> PDFDocument {
        let made = PDFDocument()
        for number in pages {
            guard let page = document.page(at: number - 1)?.copy() as? PDFPage else { continue }
            made.insert(page, at: made.pageCount)
        }
        if let attributes = document.documentAttributes { made.documentAttributes = attributes }
        return made
    }

    /// Moves the job's bar from `start` to `end` as the pages of a PDF are written, while `work` writes it.
    static func watching<Made>(
        _ document: PDFDocument, for job: Job?, from start: Double = 0, to end: Double = 1, _ work: () throws -> Made
    ) rethrows -> Made {
        guard let job else { return try work() }
        let count = Double(max(document.pageCount, 1))
        let watcher = NotificationCenter.default.addObserver(forName: .PDFDocumentDidEndPageWrite, object: document, queue: nil) { note in
            guard let index = note.userInfo?[PDFDocumentPageIndexKey] as? Int else { return }
            job.progress(start + (end - start) * Double(index + 1) / count)
        }
        defer { NotificationCenter.default.removeObserver(watcher) }
        return try work()
    }

    /// Saves a PDF to `place`, moving the job's bar along as the pages are written, and leaving nothing
    /// behind when it cannot be saved.
    static func save(
        _ document: PDFDocument, to place: URL, _ options: [PDFDocumentWriteOption: Any] = [:], for job: Job? = nil,
        from start: Double = 0
    ) throws {
        let saved = watching(document, for: job, from: start) { document.pageCount > 0 && document.write(to: place, withOptions: options) }
        if !saved {
            try? FileManager.default.removeItem(at: place)
            throw Problem("The new PDF could not be saved.")
        }
    }

    /// "Report 07.pdf": a file name with its number padded with zeros, so that a folder of them sorts in
    /// order.
    static func name(_ stem: String, _ number: Int, of count: Int, _ ext: String) -> String {
        let digits = String(number)
        return "\(stem) " + String(repeating: "0", count: max(String(count).count - digits.count, 0)) + digits + "." + ext
    }

    /// "1 page" or "5 pages".
    static func count(_ count: Int, _ one: String, _ many: String) -> String {
        count == 1 ? "1 \(one)" : "\(count) \(many)"
    }
}
