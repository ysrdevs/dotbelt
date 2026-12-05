import Foundation
import PDFKit
import Quartz
import UniformTypeIdentifiers

/// Makes PDFs smaller by saving the pictures inside them again as JPEG at a lower quality. Past Light,
/// a picture also keeps no more detail than a screen shows at the size it has on the page. Text and line
/// drawings are left exactly as they are.
struct CompressPDF: EachFileTool {
    let info = ToolInfo(
        id: "compress-pdf", name: "Compress PDF", summary: "Make PDFs with pictures in them much smaller.",
        group: .pdf, symbol: "arrow.down.doc.fill", words: ["shrink", "reduce", "smaller", "optimize", "size", "scan"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Compress"
    let aboutSize = true
    let doing = "Compressing"
    let options = [
        Option(
            key: "strength", label: "Strength", kind: .pick([("light", "Light"), ("balanced", "Balanced"), ("strong", "Strong")]),
            start: "balanced", hint: "Only the pictures inside are changed. Text stays sharp and can still be selected."
        ),
    ]

    /// How hard the pictures are squeezed.
    struct Strength {
        /// JPEG quality, from 0 to 1.
        let quality: Double
        /// True to keep no more of a picture than 144 dots for each inch it covers on the page.
        let screen: Bool
        /// The most dots a picture may have for each inch of the page's longer side, if there is a limit.
        let dots: Double?

        init(_ name: String) {
            switch name {
            case "light": (quality, screen, dots) = (0.8, false, nil)
            case "strong": (quality, screen, dots) = (0.35, true, 100)
            default: (quality, screen, dots) = (0.6, true, nil)
            }
        }
    }

    private static let filterKey = PDFDocumentWriteOption(rawValue: "QuartzFilter")

    func make(_ input: URL, _ job: Job) throws -> Output {
        var document = try PDFFile.open(input)
        let count = document.pageCount
        let strength = Strength(job.settings["strength"])

        // PDFKit's own options for pictures do nothing to a PDF opened from a file unless a Quartz filter
        // is given too, and in one go its screen option saves the pictures a second time at a quality of
        // its own. So the pictures are first brought down in size with nothing else changed, and then
        // saved as JPEG at the quality wanted. A filter that does both at once leaves see-through
        // pictures unsqueezed.
        var from = 0.0
        if strength.screen {
            var size: [String: Any] = [:]
            if let dots = strength.dots {
                let longest = (0..<count).compactMap { document.page(at: $0)?.bounds(for: .mediaBox) }.map { max($0.width, $0.height) }.max() ?? 792
                size["ImageScaleSettings"] = ["ImageSizeMax": max(Int(longest / 72 * dots), 1), "ImageScaleInterpolate": true]
            }
            let how: [PDFDocumentWriteOption: Any] = [CompressPDF.filterKey: try CompressPDF.filter(size), .optimizeImagesForScreenOption: true]
            let data = PDFPages.watching(document, for: job, to: 0.5) { document.dataRepresentation(options: how) }
            try job.check()
            // Should that not work, the pictures keep their size and only their quality is lowered.
            if let data, let smaller = PDFDocument(data: data), smaller.pageCount == count { document = smaller }
            from = 0.5
        }

        // A filter's quality runs from -1 to 1 where JPEG's runs from 0 to 1.
        let quality: [String: Any] = ["ImageCompression": "ImageJPEGCompress", "Compression Quality": strength.quality * 2 - 1]
        let place = job.place(like: input)
        try PDFPages.save(document, to: place, [CompressPDF.filterKey: try CompressPDF.filter(quality)], for: job, from: from)
        guard PDFDocument(url: place)?.pageCount == count else {
            try? FileManager.default.removeItem(at: place)
            throw Problem("\(input.lastPathComponent) could not be compressed.")
        }
        if place.bytes >= input.bytes {
            try? FileManager.default.removeItem(at: place)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Already small")
        }
        return Output(source: input, file: place)
    }

    /// A Quartz filter that changes the pictures in a PDF as `pictures` says, and nothing else.
    private static func filter(_ pictures: [String: Any]) throws -> QuartzFilter {
        guard let filter = QuartzFilter(properties: [
            "Domains": ["Applications": true], "FilterType": 1, "Name": "Compress",
            "FilterData": ["ColorSettings": ["ImageSettings": pictures]],
        ]) else { throw Problem("This Mac cannot compress PDFs.") }
        return filter
    }
}
