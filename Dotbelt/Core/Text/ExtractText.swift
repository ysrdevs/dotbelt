import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Reads the words in pictures and PDFs and saves them as plain text. A PDF page with text of its own
/// gives that text; a scanned page is read as a picture.
struct ExtractText: EachFileTool {
    let info = ToolInfo(
        id: "extract-text", name: "Extract Text", summary: "Read the words in pictures, scans and PDFs.",
        group: .text, symbol: "text.viewfinder", words: ["ocr", "scan", "recognize", "read", "copy", "screenshot", "photo"]
    )
    let accepts: [UTType] = [.image, .pdf]
    let verb = "Extract"
    let link = "from"
    let doing = "Reading"

    func make(_ input: URL, _ job: Job) throws -> Output {
        // A picture larger than 9000 pixels a side is read smaller, so that it fits in memory.
        let text = input.isOne(of: [.pdf]) ? try pages(input, job) : try ExtractText.read(Picture.load(input, longest: 9000))
        let words = WordCounter.tally(text).words
        guard words > 0 else { throw Problem("No words were found in \(input.lastPathComponent).") }
        try job.check()
        let place = job.place(like: input, "txt")
        do {
            try (text + "\n").write(to: place, atomically: true, encoding: .utf8)
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw Problem("The text could not be saved.")
        }
        return Output(source: input, file: place, note: Prose.count(words, "word"), text: text)
    }

    /// The text of every page, with an empty line between pages.
    private func pages(_ input: URL, _ job: Job) throws -> String {
        let document = try PDFFile.open(input)
        var parts: [String] = []
        for number in 0..<document.pageCount {
            try job.check()
            guard let page = document.page(at: number) else { continue }
            var text = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty, let picture = ExtractText.picture(of: page) { text = try ExtractText.read(picture) }
            if !text.isEmpty { parts.append(text) }
            job.progress(Double(number + 1) / Double(document.pageCount))
        }
        return parts.joined(separator: "\n\n")
    }

    /// The words in a picture, line by line from the top.
    static func read(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            throw Problem("The words in this picture could not be read.")
        }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// A page drawn as a picture on white, the right way up, at `dots` to the inch.
    static func picture(of page: PDFPage, dots: CGFloat = 200) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let sideways = page.rotation % 180 != 0
        let size = sideways ? CGSize(width: box.height, height: box.width) : box.size
        // Very large pages are drawn smaller, so that they still fit in memory.
        let scale = min(dots / 72, 9000 / max(size.width, size.height, 1))
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }
}
