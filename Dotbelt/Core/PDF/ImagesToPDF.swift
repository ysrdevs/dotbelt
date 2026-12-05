import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Puts pictures into one PDF, a page for each, in the order given. A JPEG goes in untouched. Other
/// photographs are saved as JPEG at high quality so the PDF does not swell, and drawings and screenshots
/// stay exact.
struct ImagesToPDF: FileTool {
    let info = ToolInfo(
        id: "images-to-pdf", name: "Images to PDF", summary: "Put pictures into one PDF, a page for each.",
        group: .pdf, symbol: "doc.richtext", words: ["photos", "pictures", "scans", "convert", "combine", "jpg", "png", "heic"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Convert"
    let doing = "Converting"
    let together = true
    let options = [
        Option(
            key: "paper", label: "Page size", kind: .pick([("fit", "Fit"), ("a4", "A4"), ("letter", "Letter")]), start: "fit",
            hint: "Fit makes each page the size of its picture. A4 and Letter centre the picture on the paper."
        ),
    ]

    /// The white left round a picture on A4 and Letter paper, in points: half an inch.
    static let margin: CGFloat = 36
    /// The longest side a PDF page may have, in points.
    static let longest: CGFloat = 14400

    func run(_ job: Job) throws -> [Output] {
        let place = job.inputs.count == 1 ? job.place(like: job.inputs[0], "pdf") : job.place("Images", "pdf")
        guard let context = CGContext(place as CFURL, mediaBox: nil, nil) else { throw Problem("The PDF could not be saved.") }
        do {
            for (index, input) in job.inputs.enumerated() {
                try job.check()
                try autoreleasepool { try add(input, to: context, paper: job.settings["paper"]) }
                job.progress(Double(index + 1) / Double(job.inputs.count))
            }
        } catch {
            context.closePDF()
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        context.closePDF()
        guard !job.inputs.isEmpty, place.bytes > 0 else {
            try? FileManager.default.removeItem(at: place)
            throw Problem("The PDF could not be saved.")
        }
        return [Output(file: place, note: PDFPages.count(job.inputs.count, "page", "pages"))]
    }

    /// Adds one picture as a page of its own.
    private func add(_ input: URL, to context: CGContext, paper: String) throws {
        let picture = try ImagesToPDF.picture(input)
        let sideways = picture.turn >= 5
        let shown = CGSize(
            width: sideways ? picture.image.height : picture.image.width, height: sideways ? picture.image.width : picture.image.height
        )
        guard shown.width > 0, shown.height > 0 else { throw Problem("\(input.lastPathComponent) is not a picture that can be opened.") }

        var page: CGRect, spot: CGRect
        if paper == "a4" || paper == "letter" {
            let sheet = paper == "a4" ? CGSize(width: 595, height: 842) : CGSize(width: 612, height: 792)
            let wide = shown.width > shown.height
            page = CGRect(x: 0, y: 0, width: wide ? sheet.height : sheet.width, height: wide ? sheet.width : sheet.height)
            let room = page.insetBy(dx: ImagesToPDF.margin, dy: ImagesToPDF.margin)
            let scale = min(room.width / shown.width, room.height / shown.height)
            let size = CGSize(width: shown.width * scale, height: shown.height * scale)
            spot = CGRect(x: page.midX - size.width / 2, y: page.midY - size.height / 2, width: size.width, height: size.height)
        } else {
            // The size the picture says it is, or a point for each dot, kept within what a PDF page may be.
            let scale = min(72 / picture.dots, ImagesToPDF.longest / max(shown.width, shown.height))
            page = CGRect(x: 0, y: 0, width: shown.width * scale, height: shown.height * scale)
            spot = page
        }

        let box = Data(bytes: &page, count: MemoryLayout<CGRect>.size)
        context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
        context.saveGState()
        context.translateBy(x: spot.minX, y: spot.minY)
        context.scaleBy(x: spot.width, y: spot.height)
        context.concatenate(ImagesToPDF.upright(picture.turn))
        context.draw(picture.image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        context.restoreGState()
        context.endPDFPage()
    }

    /// A picture ready to be drawn into a PDF: the turn it still needs (its EXIF orientation, 1 when it is
    /// upright) and the dots per inch it says it has.
    static func picture(_ url: URL) throws -> (image: CGImage, turn: Int, dots: CGFloat) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let kind = CGImageSourceGetType(source) as String?
        else { throw Problem("\(url.lastPathComponent) is not a picture that can be opened.") }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var dots = (properties[kCGImagePropertyDPIWidth] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 72
        if !(72...2400).contains(dots) { dots = 72 }

        // A picture drawn from JPEG data is put into the PDF as that data, so a JPEG loses nothing and
        // takes no more room than its file.
        func packed(_ data: CGDataProvider?) -> CGImage? {
            data.flatMap { CGImage(jpegDataProviderSource: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
        }
        if kind == UTType.jpeg.identifier, let image = packed(CGDataProvider(url: url as CFURL)) {
            return (image, properties[kCGImagePropertyOrientation] as? Int ?? 1, dots)
        }

        let upright = try Picture.load(url)
        guard let data = jpeg(upright), let image = packed(CGDataProvider(data: data)) else { return (upright, 1, dots) }
        // Kinds that keep every dot are for drawings and screenshots, where JPEG would smudge the edges.
        // They stay exact unless that takes over three times the room, which means it is a photograph.
        let exact: [UTType] = [.png, .tiff, .gif, .bmp]
        if exact.contains(where: { $0.identifier == kind }), url.bytes <= 3 * Int64(CFDataGetLength(data)) {
            return (upright, 1, dots)
        }
        return (image, 1, dots)
    }

    /// A picture as JPEG data at high quality, with anything see-through laid on white.
    private static func jpeg(_ image: CGImage) -> CFData? {
        var flat = image
        if ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) {
            guard let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return nil }
            let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(whole)
            context.draw(image, in: whole)
            guard let made = context.makeImage() else { return nil }
            flat = made
        }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, flat, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data : nil
    }

    /// The change that stands a picture stored with EXIF orientation `turn` upright, inside a square one
    /// unit on a side.
    static func upright(_ turn: Int) -> CGAffineTransform {
        switch turn {
        case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1, ty: 0)
        case 3: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1, ty: 1)
        case 4: return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1)
        case 5: return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 1, ty: 1)
        case 6: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1)
        case 7: return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1, ty: 0)
        default: return .identity
        }
    }
}
