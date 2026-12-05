import CoreGraphics
import CoreText
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Writes words in light grey over every page of a PDF: from corner to corner, or along the top or the
/// bottom of the page as it is seen. Nothing else on the page is touched: its words can still be
/// selected and its links still work.
struct WatermarkPDF: EachFileTool {
    let info = ToolInfo(
        id: "watermark-pdf", name: "Watermark PDF", summary: "Write words such as DRAFT across every page.",
        group: .pdf, symbol: "drop.fill", words: ["stamp", "draft", "confidential", "copy", "mark", "overlay", "label"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Watermark"
    let doing = "Watermarking"
    let options = [
        Option(key: "text", label: "Words", kind: .text(prompt: "Confidential"), start: ""),
        Option(key: "where", label: "Place", kind: .pick([("across", "Across"), ("top", "Top"), ("bottom", "Bottom")]), start: "across"),
        Option(
            key: "strength", label: "Strength", kind: .slider(10...100, step: 5, unit: "%"), start: "30",
            hint: "How strongly the grey words show over the page."
        ),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let count = document.pageCount
        guard count > 0 else { throw Problem("\(input.lastPathComponent) has no pages.") }
        let words = job.settings["text"].split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { throw Problem("Type the words for the watermark first.") }
        let strength = min(max(job.settings.number("strength"), 5), 100) / 100, spot = job.settings["where"]
        let place = job.place(like: input)
        try PDFLayer.save(input, pages: Array(0..<count), to: place, for: job) { _, size, context in
            WatermarkPDF.draw(words, on: size, where: spot, strength: strength, in: context)
        }
        return Output(source: input, file: place, note: PDFPages.count(count, "page", "pages") + " marked")
    }

    /// Writes the words over a page of that size. Across, they run from the bottom left corner to the
    /// top right and fill most of that line; at the top or bottom they are centred, a line of heading
    /// size. `strength` is from 0 to 1: how much of the grey covers what is under it.
    static func draw(_ words: String, on size: CGSize, where spot: String, strength: Double, in context: CGContext) {
        let grey = CGColor(gray: 0.5, alpha: strength), shorter = min(size.width, size.height)
        // Measured at 100 points, the width says what size makes the words as long as wanted.
        let natural = CGFloat(CTLineGetTypographicBounds(PDFLayer.line(words, font: "Helvetica-Bold", size: 100), nil, nil, nil))
        guard natural > 0, shorter > 0 else { return }
        let across = spot != "top" && spot != "bottom"
        let height = across
            ? min(100 * hypot(size.width, size.height) * 0.72 / natural, shorter / 3.5)
            : min(100 * size.width * 0.8 / natural, shorter / 17)
        let line = PDFLayer.line(words, font: "Helvetica-Bold", size: height, color: grey)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), tall = height * 0.72
        context.textMatrix = .identity
        if across {
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.rotate(by: atan2(size.height, size.width))
            context.textPosition = CGPoint(x: -width / 2, y: -tall / 2)
        } else {
            let margin = shorter * 0.05
            context.textPosition = CGPoint(x: (size.width - width) / 2, y: spot == "top" ? size.height - margin - tall : margin)
        }
        CTLineDraw(line, context)
    }
}
