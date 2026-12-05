import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Makes a new PDF from the pages typed, in the order typed, or from every page except those.
struct ExtractPages: EachFileTool {
    let info = ToolInfo(
        id: "extract-pages", name: "Extract Pages", summary: "Keep just the pages you name, or drop them.",
        group: .pdf, symbol: "arrow.up.doc", words: ["pick", "select", "remove", "delete", "reorder", "take out"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Extract"
    let link = "from"
    let doing = "Extracting"
    let options = [
        Option(
            key: "pages", label: "Pages", kind: .text(prompt: "1-3, 7"), start: "",
            hint: "They are used in the order typed. 8- means page 8 to the end."
        ),
        Option(key: "remove", label: "Remove these instead", kind: .toggle, start: "no"),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let typed = job.settings["pages"]
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Problem("Type the pages first, such as 1-3, 7.")
        }
        var pages = try PageRanges.pages(typed, of: document.pageCount)
        if job.settings.flag("remove") {
            let gone = Set(pages)
            pages = (1...document.pageCount).filter { !gone.contains($0) }
            if pages.isEmpty { throw Problem("That would remove every page of \(input.lastPathComponent). Leave at least one.") }
        }
        let place = job.place(like: input)
        if document.isEncrypted {
            try PDFPages.save(PDFPages.copy(pages, of: document), to: place, for: job)
        } else {
            // Taken apart and put together again, so that links between the pages kept still lead to
            // the right page and the contents list is kept. Copying pages one by one loses both.
            try PageOrder.save(input, steps: pages.map { PageOrder.Step(page: $0 - 1) }, to: place)
        }
        return Output(source: input, file: place, note: PDFPages.count(pages.count, "page", "pages"))
    }
}
