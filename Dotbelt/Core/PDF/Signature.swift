import CoreGraphics
import CoreText
import Foundation
import PDFKit

/// The working parts of signing a PDF: three ways to get a picture of a signature (drawn with a finger
/// or mouse, typed in a handwriting font, or lifted from a photo of ink on paper), and a way to put
/// such pictures onto pages.
///
/// Every picture made here has a see-through background, so that whatever is under the signature on
/// the page shows between its lines. A screen makes a picture with `drawn`, `typed` or `lifted`, lets
/// the person place and size it over a page, and then calls `stamp`.
///
///     let picture = Signature.typed("Ada Lovelace", style: 0, ink: 0x1A237E, scale: 2)!
///     // 180 points wide near the bottom right of the first page, keeping the picture's proportions.
///     let tall = 180 * CGFloat(picture.height) / CGFloat(picture.width)
///     let mark = Signature.Mark(page: 0, box: CGRect(x: 380, y: 60, width: 180, height: tall), picture: picture)
///     try Signature.stamp([mark], on: url, to: newPlace)
///
/// None of this touches the screen; all of it may be called from any thread.
enum Signature {
    // MARK: Drawn

    /// A signature drawn by hand, as a picture.
    ///
    /// `strokes` holds one list of points for each time the pen went down, in the order it moved.
    /// The points are measured in the pad the person drew in, whose size is `size`, from its TOP left
    /// corner with y growing downwards, the way SwiftUI and gesture recognisers give them. `ink` is
    /// the colour as 0xRRGGBB. `scale` is the dots for each point of the pad: 2 or 3 keeps the lines
    /// smooth when the signature is later made larger.
    ///
    /// The lines are smoothed through the points and drawn with a round pen whose width suits the size
    /// of the pad. The picture is cut down to the ink, with a small margin, so it is usually smaller
    /// than the pad: use its own width and height for its proportions. Nil when there are no points.
    static func drawn(_ strokes: [[CGPoint]], in size: CGSize, ink: UInt32, scale: CGFloat) -> CGImage? {
        let lines = strokes.filter { !$0.isEmpty }
        guard !lines.isEmpty, size.width > 0, size.height > 0, scale > 0 else { return nil }
        let pen = max(min(size.width, size.height) / 45, 1.5)
        let path = CGMutablePath()
        for line in lines {
            // The pad counts down from its top; a picture is drawn up from its bottom.
            let points = line.map { CGPoint(x: $0.x, y: size.height - $0.y) }
            path.move(to: points[0])
            // A curve from the middle of one step to the middle of the next, bending at the point
            // between, has no corners where the hand did not make one.
            for index in 1..<max(points.count - 1, 1) where points.count > 2 {
                let next = points[index + 1]
                path.addQuadCurve(to: CGPoint(x: (points[index].x + next.x) / 2, y: (points[index].y + next.y) / 2), control: points[index])
            }
            path.addLine(to: points[points.count - 1])
        }
        let box = path.boundingBoxOfPath.insetBy(dx: -pen * 1.5, dy: -pen * 1.5)
        return picture(box.size, scale: scale) { context in
            context.translateBy(x: -box.minX, y: -box.minY)
            context.addPath(path)
            context.setStrokeColor(color(ink))
            context.setLineWidth(pen)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        }
    }

    // MARK: Typed

    /// The handwriting fonts that ship with macOS, best for a signature first: what they are called,
    /// and the name the system knows each face by.
    private static let faces: [(name: String, face: String)] = [
        ("Snell Roundhand", "SnellRoundhand"), ("Savoye", "SavoyeLetPlain"), ("SignPainter", "SignPainter-HouseScript"),
        ("Bradley Hand", "BradleyHandITCTT-Bold"), ("Apple Chancery", "Apple-Chancery"), ("Zapfino", "Zapfino"),
        ("Brush Script", "BrushScriptMT"), ("Noteworthy", "Noteworthy-Light"),
    ].filter { face in
        // Asked for a font it does not have, the system quietly gives another; only the real ones count.
        CTFontCopyPostScriptName(CTFontCreateWithName(face.1 as CFString, 24, nil)) as String == face.1
    }

    /// The names of the handwriting styles this Mac has, to show in a picker. The position of a name
    /// in this list is the `style` to give `typed`. Only fonts that are really installed are listed.
    static var styles: [String] { faces.map(\.name) }

    /// A name set in a handwriting font, as a picture cut down to the letters with a small margin.
    ///
    /// `style` is a position in `styles`. `ink` is the colour as 0xRRGGBB. The letters are 64 points
    /// tall before `scale`, which is the dots for each point: 2 gives a picture sharp enough to be
    /// placed at any size a signature is likely to have. Nil when the name is empty or there is no
    /// such style.
    static func typed(_ name: String, style: Int, ink: UInt32, scale: CGFloat) -> CGImage? {
        let name = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, faces.indices.contains(style), scale > 0 else { return nil }
        let text = NSAttributedString(string: name, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(faces[style].face as CFString, 64, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(ink),
        ])
        let line = CTLineCreateWithAttributedString(text)
        // The shapes of the letters themselves: a handwriting font's tails reach well past its lines.
        let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).insetBy(dx: -8, dy: -8)
        guard box.width > 16, box.height > 16 else { return nil }
        return picture(box.size, scale: scale) { context in
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: -box.minX, y: -box.minY)
            CTLineDraw(line, context)
        }
    }

    // MARK: Lifted from a photo

    /// The ink of a signature lifted off a photo of it on paper.
    ///
    /// The paper becomes see-through. The ink keeps its own colour and its darkness: a firm black line
    /// stays black and solid, a faint pencil line stays faint. Uneven light is coped with: the paper's
    /// brightness is judged afresh in every part of the photo, so a shadow across the sheet, or a page
    /// that is brighter at one side, does not come out as grey. The picture is cut down to the ink
    /// with a small margin, and is no more than 2000 dots on its longer side. Nil when no ink is found.
    ///
    /// It works best when the photo shows only the paper and the signature.
    static func lifted(from photo: CGImage) -> CGImage? {
        let longest = max(photo.width, photo.height)
        guard longest > 1, min(photo.width, photo.height) > 1 else { return nil }
        let shrink = min(1, 2000 / CGFloat(longest))
        let width = max(Int(CGFloat(photo.width) * shrink), 2), height = max(Int(CGFloat(photo.height) * shrink), 2)
        var dots = [UInt8](repeating: 255, count: width * height * 4)
        let read: Bool = dots.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.interpolationQuality = .high
            context.draw(photo, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard read else { return nil }
        var light = [Float](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            light[index] = 0.299 * Float(dots[index * 4]) + 0.587 * Float(dots[index * 4 + 1]) + 0.114 * Float(dots[index * 4 + 2])
        }

        // How bright the paper is in each part of the photo: in every square of a coarse grid, the
        // brightness that nine dots in ten are darker than. Ink covers little of a square, so that is
        // the paper. The squares are then smoothed into their neighbours.
        let side = max(max(width, height) / 24, 8)
        let across = (width + side - 1) / side, down = (height + side - 1) / side
        var paper = [Float](repeating: 255, count: across * down)
        for row in 0..<down {
            for column in 0..<across {
                var counts = [Int](repeating: 0, count: 256), total = 0
                for y in (row * side)..<min((row + 1) * side, height) {
                    for x in (column * side)..<min((column + 1) * side, width) {
                        counts[Int(light[y * width + x])] += 1
                        total += 1
                    }
                }
                var above = 0, level = 255
                while level > 0, above + counts[level] <= total / 10 {
                    above += counts[level]
                    level -= 1
                }
                paper[row * across + column] = Float(max(level, 1))
            }
        }
        var smooth = paper
        for row in 0..<down {
            for column in 0..<across {
                var sum: Float = 0, count: Float = 0
                for y in max(row - 1, 0)...min(row + 1, down - 1) {
                    for x in max(column - 1, 0)...min(column + 1, across - 1) {
                        sum += paper[y * across + x]
                        count += 1
                    }
                }
                smooth[row * across + column] = sum / count
            }
        }

        // A dot as dark as 52% of its paper or darker is solid ink; one at 86% or lighter is paper;
        // between, it is the soft edge of a line.
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            let gridY = min(max((Float(y) + 0.5) / Float(side) - 0.5, 0), Float(down - 1))
            let row = min(Int(gridY), max(down - 2, 0)), partY = gridY - Float(row), below = min(row + 1, down - 1)
            for x in 0..<width {
                let gridX = min(max((Float(x) + 0.5) / Float(side) - 0.5, 0), Float(across - 1))
                let column = min(Int(gridX), max(across - 2, 0)), partX = gridX - Float(column), beside = min(column + 1, across - 1)
                let here = (smooth[row * across + column] * (1 - partX) + smooth[row * across + beside] * partX) * (1 - partY)
                    + (smooth[below * across + column] * (1 - partX) + smooth[below * across + beside] * partX) * partY
                let index = y * width + x
                let solid = min(max((0.86 - light[index] / here) / (0.86 - 0.52), 0), 1)
                if solid <= 0.02 {
                    for channel in 0..<4 { dots[index * 4 + channel] = 0 }
                    continue
                }
                // The colour the ink must have for it, laid this solidly on white paper, to look as it
                // does in the photo once the light is evened out. Stored with its solidity worked in.
                for channel in 0..<3 {
                    let even = min(Float(dots[index * 4 + channel]) * 255 / here, 255)
                    let ink = min(max((even - (1 - solid) * 255) / solid, 0), 255)
                    dots[index * 4 + channel] = UInt8(ink * solid)
                }
                dots[index * 4 + 3] = UInt8(solid * 255)
                if solid > 0.2 {
                    left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                }
            }
        }
        guard right >= left, bottom >= top else { return nil }
        let margin = max(max(width, height) / 50, 4)
        let box = CGRect(x: left - margin, y: top - margin, width: right - left + 1 + 2 * margin, height: bottom - top + 1 + 2 * margin)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = CGDataProvider(data: Data(dots) as CFData),
              let whole = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              )
        else { return nil }
        return whole.cropping(to: box)
    }

    // MARK: Onto the page

    /// A signature picture and where it goes.
    struct Mark {
        /// The page's index in the PDF, counted from 0.
        let page: Int
        /// Where the picture goes, in points (72 to the inch), measured from the BOTTOM left corner of
        /// the page as a reader shows it, with y growing upwards: for a page that is turned, the page
        /// as turned; for a page with a crop box, only the part that shows. `PDFLayer.Shape(page)`
        /// gives that size. The picture is stretched to fill the box, so give the box the picture's
        /// proportions.
        let box: CGRect
        /// The picture, usually one from `drawn`, `typed` or `lifted`. See-through parts stay see-through.
        let picture: CGImage
    }

    /// Writes a new PDF at `place` with the signatures on their pages. The source is not changed.
    ///
    /// A signature becomes part of the page itself, like its print: every PDF reader shows it and
    /// prints it, and it is not a note that can be clicked and deleted in Preview. Everything already
    /// in the PDF is left as it was, byte for byte, with the signatures added after it, so the page's
    /// words can still be selected and its links, notes and form fields still work. (A PDF limited by
    /// its owner, or opened here with a password, cannot be added to like that; its pages are written
    /// again by macOS with the signature on them, which keeps words and links too.)
    ///
    /// `password` opens a locked PDF. Throws a `Problem`, in words that can be shown, when the PDF
    /// cannot be opened, the password is wrong, there are no marks, a mark names a page that is not
    /// there or has an empty box, or the result cannot be saved. Blocks until done; call it away from
    /// the main thread.
    static func stamp(_ marks: [Mark], on source: URL, password: String = "", to place: URL) throws {
        let document = try PDFFile.open(source, password: password)
        guard !marks.isEmpty else { throw Problem("There is no signature to add.") }
        guard marks.allSatisfy({ $0.page >= 0 && $0.page < document.pageCount }) else {
            throw Problem("\(source.lastPathComponent) has \(PDFPages.count(document.pageCount, "page", "pages")), and a signature was put on a page past the end.")
        }
        guard marks.allSatisfy({ $0.box.width > 0 && $0.box.height > 0 && !$0.box.isInfinite && !$0.box.isNull }) else {
            throw Problem("A signature has no size.")
        }
        let pages = Dictionary(grouping: marks, by: \.page)
        try PDFLayer.save(source, password: password, pages: pages.keys.sorted(), to: place) { index, _, context in
            context.interpolationQuality = .high
            for mark in pages[index] ?? [] { context.draw(mark.picture, in: mark.box) }
        }
    }

    // MARK: Shared

    private static func color(_ ink: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat((ink >> 16) & 0xFF) / 255, green: CGFloat((ink >> 8) & 0xFF) / 255, blue: CGFloat(ink & 0xFF) / 255, alpha: 1)
    }

    /// A see-through picture of that size in points, drawn by `draw` with its origin at the bottom left.
    private static func picture(_ size: CGSize, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0, width <= 12_000, height <= 12_000,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        draw(context)
        return context.makeImage()
    }
}
