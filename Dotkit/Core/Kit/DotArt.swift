import Accelerate
import AppKit

/// Everything dotted in the app is a picture made here: a grid of round lights, each with its own
/// brightness, and a soft glow under the lit ones. Pictures are made once and kept.
struct DotSpec: Hashable {
    var columns: Int
    var rows: Int
    /// The distance from one dot to the next, in points.
    var pitch: Double
    /// The brightness of each dot from 0 to 255, row by row from the top left.
    var cells: [UInt8]
    var color: UInt32
    /// How strong the glow is, from 0 to 1.
    var glow = 0.62
    /// Whether unlit dots are drawn faintly.
    var rest = false
}

enum DotArt {
    /// How many dots of empty space the picture carries on every side, so the glow is not cut off.
    static let margin = 3
    /// How bright an unlit dot is.
    static let restLevel = 0.085

    /// Pictures already made. Only so many are kept: a clock that counts makes a new line of dots every
    /// second, and with no limit they would pile up for as long as the app is open.
    private static let kept: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    /// The picture for `spec` at `scale` pixels to a point. It is `margin` dots bigger than the grid on
    /// every side.
    static func image(_ spec: DotSpec, scale: Int) -> CGImage {
        var hasher = Hasher()
        hasher.combine(spec)
        hasher.combine(scale)
        let key = "\(hasher.finalize())-\(spec.columns)x\(spec.rows)-\(spec.cells.count)" as NSString
        if let image = kept.object(forKey: key) { return image }
        let image = draw(spec, scale: scale)
        kept.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    private static func draw(_ spec: DotSpec, scale: Int) -> CGImage {
        let step = CGFloat(spec.pitch) * CGFloat(scale)
        let width = Int((CGFloat(spec.columns + margin * 2) * step).rounded())
        let height = Int((CGFloat(spec.rows + margin * 2) * step).rounded())
        let red = CGFloat((spec.color >> 16) & 0xFF) / 255
        let green = CGFloat((spec.color >> 8) & 0xFF) / 255
        let blue = CGFloat(spec.color & 0xFF) / 255

        func canvas() -> CGContext {
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
        }
        /// The square a dot sits in. Row 0 is at the top.
        func cell(_ column: Int, _ row: Int) -> CGRect {
            CGRect(
                x: CGFloat(column + margin) * step, y: CGFloat(height) - CGFloat(row + margin + 1) * step,
                width: step, height: step
            )
        }
        func level(_ column: Int, _ row: Int) -> CGFloat {
            let index = row * spec.columns + column
            return index < spec.cells.count ? CGFloat(spec.cells[index]) / 255 : 0
        }

        let picture = canvas()
        if spec.glow > 0 {
            // The glow: every lit dot as a filled square, blurred.
            let soft = canvas()
            for row in 0..<spec.rows {
                for column in 0..<spec.columns {
                    let value = level(column, row)
                    guard value > 0 else { continue }
                    soft.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: value * CGFloat(spec.glow)))
                    soft.fill(cell(column, row))
                }
            }
            soften(soft, by: Double(step) * 0.75)
            if let glow = soft.makeImage() {
                picture.draw(glow, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }

        let inset = step * 0.12
        for row in 0..<spec.rows {
            for column in 0..<spec.columns {
                let value = level(column, row)
                if value > 0 {
                    picture.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: value))
                } else if spec.rest {
                    picture.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: restLevel))
                } else {
                    continue
                }
                if step <= 2 {
                    // Too small for a round dot to be more than a smudge: a crisp square with a gap.
                    let box = cell(column, row)
                    picture.fill(CGRect(x: box.minX, y: box.minY + 1, width: max(step - 1, 1), height: max(step - 1, 1)))
                } else {
                    picture.fillEllipse(in: cell(column, row).insetBy(dx: inset, dy: inset))
                }
            }
        }
        return picture.makeImage()!
    }

    /// Blurs what is drawn on a canvas, in place. Three passes of a plain average come out as near to
    /// a true soft blur as the eye can tell, and are done on the processor in next to no memory. The
    /// graphics chip's blur cost hundreds of megabytes just to start up.
    private static func soften(_ canvas: CGContext, by spread: Double) {
        guard let data = canvas.data else { return }
        var side = UInt32((spread * spread * 4 + 1).squareRoot().rounded())
        if side % 2 == 0 { side += 1 }
        let bytes = canvas.bytesPerRow * canvas.height
        guard side >= 3, let spare = malloc(bytes) else { return }
        defer { free(spare) }
        var here = vImage_Buffer(data: data, height: vImagePixelCount(canvas.height), width: vImagePixelCount(canvas.width), rowBytes: canvas.bytesPerRow)
        var there = vImage_Buffer(data: spare, height: here.height, width: here.width, rowBytes: here.rowBytes)
        let clear: [UInt8] = [0, 0, 0, 0], edges = vImage_Flags(kvImageBackgroundColorFill)
        vImageBoxConvolve_ARGB8888(&here, &there, nil, 0, 0, side, side, clear, edges)
        vImageBoxConvolve_ARGB8888(&there, &here, nil, 0, 0, side, side, clear, edges)
        vImageBoxConvolve_ARGB8888(&here, &there, nil, 0, 0, side, side, clear, edges)
        memcpy(data, spare, bytes)
    }

    /// One white dot on a clear square, for tiling a field of unlit dots.
    static func tile(pitch: Double, scale: Int) -> CGImage {
        let key = "tile-\(pitch)-\(scale)" as NSString
        if let image = kept.object(forKey: key) { return image }
        let side = Int((pitch * Double(scale)).rounded())
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let inset = CGFloat(side) * 0.12
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fillEllipse(in: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: inset, dy: inset))
        let image = context.makeImage()!
        kept.setObject(image, forKey: key)
        return image
    }

    /// The dots of a line of text in the dot font: seven rows.
    static func text(_ string: String) -> (columns: Int, cells: [UInt8]) {
        let columns = DotFont.columns(string)
        var cells = [UInt8](repeating: 0, count: columns * DotFont.height)
        for (index, character) in string.enumerated() {
            let rows = DotFont.rows(character)
            for (row, bits) in rows.enumerated() {
                for column in 0..<DotFont.width where bits & (1 << (DotFont.width - 1 - column)) != 0 {
                    cells[row * columns + index * (DotFont.width + 1) + column] = 255
                }
            }
        }
        return (columns, cells)
    }

    private static var symbols: [String: [UInt8]] = [:]
    private static let symbolLock = NSLock()

    /// An SF Symbol as a square of dots, `size` to a side. Each dot is as bright as the share of it the
    /// symbol covers.
    static func symbol(_ name: String, size: Int) -> [UInt8] {
        // The tools' own icons were worked out ahead of time.
        if size == DotIcons.size, let cells = DotIcons.cells[name] { return cells }
        let key = "\(name)-\(size)"
        symbolLock.lock()
        defer { symbolLock.unlock() }
        if let cells = symbols[key] { return cells }
        let cells = sample(name, size: size)
        symbols[key] = cells
        return cells
    }

    /// Draws the symbol large and measures how much of each dot it covers.
    static func sample(_ name: String, size: Int) -> [UInt8] {
        let fine = 8, side = size * fine
        var cells = [UInt8](repeating: 0, count: size * size)
        let configuration = NSImage.SymbolConfiguration(pointSize: CGFloat(side) * 0.7, weight: .bold)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration),
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return cells }

        // As large as fits, leaving one dot of room all round.
        let room = CGFloat(side - fine * 2)
        let fit = min(room / symbol.size.width, room / symbol.size.height)
        let width = symbol.size.width * fit, height = symbol.size.height * fit
        let frame = CGRect(x: (CGFloat(side) - width) / 2, y: (CGFloat(side) - height) / 2, width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        symbol.draw(in: frame)
        NSGraphicsContext.restoreGraphicsState()

        guard let data = context.data else { return cells }
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        for row in 0..<size {
            for column in 0..<size {
                var total = 0
                for y in 0..<fine {
                    // The bitmap's first row is the top of the picture.
                    let line = (row * fine + y) * side * 4
                    for x in 0..<fine { total += Int(pixels[line + (column * fine + x) * 4 + 3]) }
                }
                let covered = Double(total) / Double(fine * fine * 255)
                // Faint edges are dropped and the rest lifted, so shapes read as lights, not as a blur.
                let lifted = covered < 0.22 ? 0 : min(pow(covered, 0.7) * 1.08, 1)
                cells[row * size + column] = UInt8((lifted * 255).rounded())
            }
        }
        return cells
    }
}
