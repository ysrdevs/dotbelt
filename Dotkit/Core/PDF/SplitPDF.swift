import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Cuts a PDF into several: one for every page, one for every few pages, or one for each range typed.
/// They go into a folder named after the PDF.
struct SplitPDF: EachFileTool {
    let info = ToolInfo(
        id: "split-pdf", name: "Split PDF", summary: "Cut a PDF into single pages, groups or ranges.",
        group: .pdf, symbol: "scissors", words: ["separate", "divide", "cut", "burst", "break", "pages"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Split"
    let doing = "Splitting"
    let options = [
        Option(key: "how", label: "Split into", kind: .pick([("pages", "Pages"), ("groups", "Groups"), ("ranges", "Ranges")]), start: "pages"),
        Option(key: "count", label: "Every", kind: .slider(2...50, step: 1, unit: " pages"), start: "2", when: { $0["how"] == "groups" }),
        Option(
            key: "ranges", label: "Ranges", kind: .text(prompt: "1-3, 4-8, 9-"), start: "",
            hint: "Each range becomes a PDF of its own. 9- means page 9 to the end.", when: { $0["how"] == "ranges" }
        ),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let total = document.pageCount
        guard total > 0 else { throw Problem("\(input.lastPathComponent) has no pages.") }

        let parts: [[Int]]
        switch job.settings["how"] {
        case "groups":
            let size = max(job.settings.whole("count"), 1)
            parts = stride(from: 1, through: total, by: size).map { Array($0...min($0 + size - 1, total)) }
        case "ranges":
            let typed = job.settings["ranges"]
            guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Problem("Type the ranges to split into, such as 1-3, 4-8, 9-")
            }
            parts = try PageRanges.parts(typed, of: total)
        default:
            parts = (1...total).map { [$0] }
        }

        let name = input.deletingPathExtension().lastPathComponent
        let folder = job.newFolder(name)
        do {
            for (index, pages) in parts.enumerated() {
                try job.check()
                let file = folder.appendingPathComponent(PDFPages.name(name, index + 1, of: parts.count, "pdf"))
                if document.isEncrypted {
                    try PDFPages.save(PDFPages.copy(pages, of: document), to: file)
                } else {
                    // Kept as it is in the original, so links between the pages of a part still work.
                    try PageOrder.save(input, steps: pages.map { PageOrder.Step(page: $0 - 1) }, to: file)
                }
                job.progress(Double(index + 1) / Double(parts.count))
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return Output(source: input, file: folder, note: PDFPages.count(parts.count, "file", "files"))
    }
}
