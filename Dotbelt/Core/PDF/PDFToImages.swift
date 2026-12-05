import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Saves every page of a PDF as a picture on white paper, in a folder named after the PDF.
struct PDFToImages: EachFileTool {
    let info = ToolInfo(
        id: "pdf-to-images", name: "PDF to Images", summary: "Save every page of a PDF as a PNG or JPEG.",
        group: .pdf, symbol: "photo.on.rectangle", words: ["png", "jpeg", "jpg", "picture", "convert", "export", "render", "pages"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Convert"
    let doing = "Converting"
    let options = [
        Option(key: "format", label: "Save as", kind: .pick([("png", "PNG"), ("jpeg", "JPEG")]), start: "png"),
        Option(
            key: "dots", label: "Sharpness", kind: .pick([("72", "72"), ("150", "150"), ("300", "300")]), start: "150",
            hint: "Dots per inch. 150 suits screens and 300 suits printing."
        ),
    ]

    /// The most dots one picture may have: about a gigabyte of memory while it is drawn.
    static let most = 250_000_000

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let count = document.pageCount
        guard count > 0 else { throw Problem("\(input.lastPathComponent) has no pages.") }
        let dots = min(max(job.settings.number("dots"), 18), 1200)
        let type: UTType = job.settings["format"] == "jpeg" ? .jpeg : .png

        let name = input.deletingPathExtension().lastPathComponent
        let folder = job.newFolder(name)
        do {
            for index in 0..<count {
                try job.check()
                try autoreleasepool {
                    guard let page = document.page(at: index), let image = PDFToImages.picture(of: page, dots: dots) else {
                        throw Problem("Page \(index + 1) of \(input.lastPathComponent) is too large to draw at \(Int(dots)) dots per inch. Choose a lower sharpness.")
                    }
                    try Picture.save(
                        image, to: folder.appendingPathComponent(PDFPages.name(name, index + 1, of: count, ImageKinds.ending(type))),
                        as: type, properties: [kCGImagePropertyDPIWidth: dots, kCGImagePropertyDPIHeight: dots]
                    )
                }
                job.progress(Double(index + 1) / Double(count))
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return Output(source: input, file: folder, note: PDFPages.count(count, "picture", "pictures"))
    }

    /// A page drawn on white as it is shown, turned pages included, at so many dots per inch. Nil when
    /// the picture would be too large to hold.
    static func picture(of page: PDFPage, dots: Double) -> CGImage? {
        // A page is measured in points, 72 to the inch.
        let box = page.bounds(for: .cropBox), scale = dots / 72
        let sideways = page.rotation % 180 != 0
        let width = Int(((sideways ? box.height : box.width) * scale).rounded())
        let height = Int(((sideways ? box.width : box.height) * scale).rounded())
        guard width > 0, height > 0, width <= most / height,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }
}
