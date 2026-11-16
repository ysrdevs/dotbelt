import CoreGraphics
import CoreText
import Foundation
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Makes scanned PDFs searchable. Each page that has no text is read by the Mac, and the words it finds
/// are laid over the scan where they stand, unseen, so that they can be selected, searched and copied.
/// The scan itself is not touched, and pages that already have text are left as they are.
struct MakeSearchable: EachFileTool {
    let info = ToolInfo(
        id: "searchable-pdf", name: "Make Searchable", summary: "Let the words in scanned PDFs be searched and copied.",
        group: .pdf, symbol: "text.magnifyingglass", words: ["ocr", "scan", "recognize", "text", "select", "copy", "find", "read"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Read"
    let doing = "Reading"
    // Reading keeps the Mac's neural engine and many cores busy for each page, so more files at once
    // would only wait on each other and hold their pages in memory.
    let lanes = 3

    /// A word found on a page, with three corners of the box round it: each from 0 to 1 across and up
    /// the page as it is seen. The box leans when the writing does.
    struct Word {
        let text: String
        let bottomLeft: CGPoint, bottomRight: CGPoint, topLeft: CGPoint
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let count = document.pageCount
        guard count > 0 else { throw Problem("\(input.lastPathComponent) has no pages.") }
        var found: [Int: [Word]] = [:], scans = 0
        for index in 0..<count {
            try job.check()
            guard let page = document.page(at: index) else { continue }
            if page.string?.contains(where: { !$0.isWhitespace }) != true {
                scans += 1
                try autoreleasepool {
                    // Sharp enough for small print, but no more than 4000 dots along the longer side.
                    let box = page.bounds(for: .cropBox)
                    let dots = min(300, 4000 * 72 / max(box.width, box.height, 1))
                    guard let picture = PDFToImages.picture(of: page, dots: Double(dots)) else { return }
                    let words = try MakeSearchable.read(picture)
                    if !words.isEmpty { found[index] = words }
                }
            }
            job.progress(0.95 * Double(index + 1) / Double(count))
        }
        let place = job.place(like: input)
        if found.isEmpty {
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: scans == 0 ? "Already searchable" : "No words found")
        }
        try PDFLayer.save(input, pages: found.keys.sorted(), to: place) { index, size, context in
            MakeSearchable.lay(found[index] ?? [], on: size, in: context)
        }
        job.progress(1)
        return Output(source: input, file: place, note: PDFPages.count(found.count, "page read", "pages read"))
    }

    /// Reads the words in a picture of a page, in reading order.
    static func read(_ picture: CGImage) throws -> [Word] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if #available(macOS 13.0, *) { request.automaticallyDetectsLanguage = true }
        do {
            try VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])
        } catch {
            throw Problem("This Mac could not read the page.")
        }
        var words: [Word] = []
        for line in request.results ?? [] {
            guard let best = line.topCandidates(1).first else { continue }
            let text = best.string
            // Each run of letters between spaces is a word with a box of its own.
            var start: String.Index?
            for index in Array(text.indices) + [text.endIndex] {
                let gap = index == text.endIndex || text[index].isWhitespace
                if !gap, start == nil { start = index }
                guard gap, let from = start else { continue }
                start = nil
                guard let box = try? best.boundingBox(for: from..<index) else { continue }
                words.append(Word(text: String(text[from..<index]), bottomLeft: box.bottomLeft, bottomRight: box.bottomRight, topLeft: box.topLeft))
            }
        }
        return words
    }

    /// Writes the words on a page of that size, each stretched to fill its box, in ink that is not
    /// shown: a reader can select and search them, and nothing looks different.
    static func lay(_ words: [Word], on size: CGSize, in context: CGContext) {
        context.setTextDrawingMode(.invisible)
        context.textMatrix = .identity
        func point(_ unit: CGPoint) -> CGPoint { CGPoint(x: unit.x * size.width, y: unit.y * size.height) }
        for word in words {
            let from = point(word.bottomLeft), along = point(word.bottomRight), up = point(word.topLeft)
            let length = hypot(along.x - from.x, along.y - from.y), height = hypot(up.x - from.x, up.y - from.y)
            guard length > 0.2, height > 0.2 else { continue }
            // The space after the word falls past its box, into the gap before the next, and tells a
            // reader where one word ends.
            let line = PDFLayer.line(word.text + " ", font: "Helvetica", size: height)
            let alone = CGFloat(CTLineGetTypographicBounds(PDFLayer.line(word.text, font: "Helvetica", size: height), nil, nil, nil))
            guard alone > 0 else { continue }
            context.saveGState()
            context.translateBy(x: from.x, y: from.y)
            context.rotate(by: atan2(along.y - from.y, along.x - from.x))
            context.scaleBy(x: length / alone, y: 1)
            // A box runs from the lowest tail to the top of the tallest letter; the line the letters sit
            // on is about a fifth of the way up.
            context.textPosition = CGPoint(x: 0, y: height * 0.22)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}
