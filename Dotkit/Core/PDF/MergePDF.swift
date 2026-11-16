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

    func run(_ job: Job) throws -> [Output] {
        let merged = PDFDocument()
        for (index, input) in job.inputs.enumerated() {
            try job.check()
            let document = try PDFFile.open(input)
            for number in 0..<document.pageCount {
                guard let page = document.page(at: number)?.copy() as? PDFPage else { continue }
                merged.insert(page, at: merged.pageCount)
            }
            job.progress(Double(index + 1) / Double(job.inputs.count + 1))
        }
        let place = job.place("Merged", "pdf")
        guard merged.pageCount > 0, merged.write(to: place) else { throw Problem("The merged PDF could not be saved.") }
        job.progress(1)
        return [Output(file: place, note: "\(merged.pageCount) pages")]
    }
}
