import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Turns the pages of a PDF by a quarter or half turn: all of them, or only the ones typed.
struct RotatePDF: EachFileTool {
    let info = ToolInfo(
        id: "rotate-pdf", name: "Rotate PDF", summary: "Turn the pages of a PDF the right way round.",
        group: .pdf, symbol: "rectangle.portrait.rotate", words: ["turn", "sideways", "upside down", "landscape", "portrait", "orientation"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Rotate"
    let doing = "Rotating"
    let options = [
        Option(key: "turn", label: "Turn", kind: .pick([("90", "Right"), ("270", "Left"), ("180", "180°")]), start: "90"),
        Option(
            key: "pages", label: "Pages", kind: .text(prompt: "Every page"), start: "",
            hint: "Leave empty to turn every page, or type some, such as 1-3, 7."
        ),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let count = document.pageCount
        guard count > 0 else { throw Problem("\(input.lastPathComponent) has no pages.") }
        let turn = (job.settings.whole("turn") % 360 + 360) % 360
        guard turn != 0, turn % 90 == 0 else { throw Problem("Pages can only be turned by a quarter, a half or three quarters of a turn.") }

        let typed = job.settings["pages"].trimmingCharacters(in: .whitespacesAndNewlines)
        // A page typed twice is still turned once.
        let pages = typed.isEmpty ? Array(1...count) : Set(try PageRanges.pages(typed, of: count)).sorted()
        for number in pages {
            guard let page = document.page(at: number - 1) else { continue }
            let wanted = (page.rotation + turn) % 360
            page.rotation = wanted
            // A PDF whose owner forbids rearranging it keeps its pages as they were.
            if page.rotation != wanted { throw Problem("\(input.lastPathComponent) does not allow its pages to be turned.") }
        }
        let place = job.place(like: input)
        try PDFPages.save(document, to: place, for: job)
        return Output(source: input, file: place, note: PDFPages.count(pages.count, "page turned", "pages turned"))
    }
}
