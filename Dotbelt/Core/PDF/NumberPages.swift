import CoreGraphics
import CoreText
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Writes a page number on the pages of a PDF, at the top or the bottom of each page as it is seen (so a
/// turned or cropped page gets its number where a reader would look for it). Nothing else on the page
/// is touched: its words can still be selected and its links still work.
struct NumberPages: EachFileTool {
    let info = ToolInfo(
        id: "number-pages", name: "Page Numbers", summary: "Write a page number on every page of a PDF.",
        group: .pdf, symbol: "1.square.fill", words: ["numbering", "paginate", "pagination", "footer", "header", "count", "bates"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Number"
    let doing = "Numbering"
    let options = [
        Option(key: "where", label: "Place", kind: .pick([("bottom", "Bottom"), ("top", "Top")]), start: "bottom"),
        Option(key: "side", label: "Side", kind: .pick([("left", "Left"), ("middle", "Middle"), ("right", "Right")]), start: "middle"),
        Option(key: "style", label: "Style", kind: .pick([("1", "1"), ("of", "1 of 9"), ("page", "Page 1")]), start: "1"),
        Option(key: "start", label: "First number", kind: .text(prompt: "1"), start: "1"),
        Option(key: "skip", label: "Not on the first page", kind: .toggle, start: "no"),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let count = document.pageCount
        guard count > 0 else { throw Problem("\(input.lastPathComponent) has no pages.") }
        let typed = job.settings["start"].trimmingCharacters(in: .whitespaces)
        guard let first = typed.isEmpty ? 1 : Int(typed), first >= 0, first < 1_000_000_000 else {
            throw Problem("The first number must be a whole number, such as 1.")
        }
        // Every page is counted, the first too when it shows no number: the second page of a PDF that
        // starts at 1 is page 2 either way.
        let pages = Array((job.settings.flag("skip") ? 1 : 0)..<count)
        let place = job.place(like: input)
        if pages.isEmpty {
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Only one page, so nothing to number")
        }
        let style = job.settings["style"], top = job.settings["where"] == "top", side = job.settings["side"]
        try PDFLayer.save(input, pages: pages, to: place, for: job) { index, size, context in
            NumberPages.draw(NumberPages.label(first + index, of: first + count - 1, style: style), on: size, top: top, side: side, in: context)
        }
        return Output(source: input, file: place, note: PDFPages.count(pages.count, "page numbered", "pages numbered"))
    }

    /// The words for one page: "3", "3 of 9" or "Page 3".
    static func label(_ number: Int, of last: Int, style: String) -> String {
        switch style {
        case "of": return "\(number) of \(last)"
        case "page": return "Page \(number)"
        default: return String(number)
        }
    }

    /// Writes the number near an edge of a page of that size. On US Letter and A4 paper it is 11 points
    /// tall and a little under half an inch from the edge; on smaller pages both shrink with the page.
    static func draw(_ label: String, on size: CGSize, top: Bool, side: String, in context: CGContext) {
        let shorter = min(size.width, size.height)
        let height = min(max(shorter / 55, 5), 11), margin = min(max(shorter * 0.05, 8), 30)
        let line = PDFLayer.line(label, font: "Helvetica", size: height, color: CGColor(gray: 0.1, alpha: 1))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        var x = (size.width - width) / 2
        if side == "left" { x = margin }
        if side == "right" { x = size.width - margin - width }
        // Capital letters and digits in Helvetica stand 0.72 of the font's size tall.
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: top ? size.height - margin - height * 0.72 : margin)
        CTLineDraw(line, context)
    }
}
