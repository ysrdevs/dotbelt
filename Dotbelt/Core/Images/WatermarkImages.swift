import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Lays a few words over pictures: in a corner, across the middle, or repeated all over. The letters
/// are white with a thin dark edge, so they show on light and dark pictures alike. The kind of file
/// and its details stay as they were.
struct WatermarkImages: EachFileTool {
    let info = ToolInfo(
        id: "watermark-images", name: "Watermark", summary: "Lay your name or a few words over pictures.",
        group: .images, symbol: "c.circle.fill",
        words: ["copyright", "text", "stamp", "sign", "signature", "caption", "label", "overlay", "protect", "credit"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Watermark"
    let doing = "Watermarking"
    let options = [
        Option(key: "text", label: "Words", kind: .text(prompt: "Your name"), start: ""),
        Option(key: "where", label: "Where", kind: .pick([("corner", "Corner"), ("middle", "Middle"), ("tiled", "Tiled")]), start: "corner"),
        Option(
            key: "size", label: "Size", kind: .slider(5...100, step: 5, unit: "%"), start: "30",
            hint: "How wide the words are, against the width of the picture."
        ),
        Option(
            key: "strength", label: "Strength", kind: .slider(10...100, step: 5, unit: "%"), start: "50",
            hint: "100% is solid. Lower lets the picture show through."
        ),
    ]

    func lanes(for job: Job) -> Int {
        ImageKinds.lanes(writing: job.inputs.map(\.kind))
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let words = job.settings["text"].split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { throw Problem("Type the words for the watermark first.") }
        let asked = job.settings.number("size"), solid = job.settings.number("strength")
        let share = CGFloat(asked > 0 ? min(max(asked, 1), 100) : 30) / 100
        let strength = CGFloat(solid > 0 ? min(solid, 100) : 50) / 100

        let opened = try Rework.open(input)
        let image = opened.image
        let wide = CGFloat(image.width), tall = CGFloat(image.height)
        let canvas = try Rework.canvas(width: image.width, height: image.height, like: image, alpha: Rework.hasAlpha(image))
        canvas.interpolationQuality = .none
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: tall))

        // The words are measured at one size, then set at the size that makes them as wide as asked,
        // or as large as fits when that would be too wide or too tall for the picture. Letters are
        // spaced a little differently at each size, so it takes a few goes to land on the width.
        let gap = max((min(wide, tall) * 0.03).rounded(), 2)
        let room = CGSize(width: max(min(share * wide, wide - gap * 2), 1), height: max(tall - gap * 2, 1))
        var size: CGFloat = 100
        var mark = WatermarkImages.mark(words, size: size, on: canvas)
        for _ in 0..<4 {
            guard mark.ink.width > 0, mark.ink.height > 0 else { throw Problem("Those words leave no mark. Type some letters.") }
            size *= min(room.width / mark.ink.width, room.height / mark.ink.height)
            mark = WatermarkImages.mark(words, size: size, on: canvas)
        }
        let ink = mark.ink

        /// Draws the words once, with the bottom left of their ink, edge and all, at `corner`.
        func draw(at corner: CGPoint) {
            for line in [mark.edge, mark.face] {
                canvas.textPosition = CGPoint(x: corner.x - ink.minX, y: corner.y - ink.minY)
                CTLineDraw(line, canvas)
            }
        }

        // Drawn as one layer, so that the edge does not show through the letters when both are faint.
        canvas.saveGState()
        canvas.setAlpha(strength)
        canvas.beginTransparencyLayer(auxiliaryInfo: nil)
        canvas.setLineJoin(.round)
        switch job.settings["where"] {
        case "middle":
            draw(at: CGPoint(x: (wide - ink.width) / 2, y: (tall - ink.height) / 2))
        case "tiled":
            // Rows of the words on a slant, each row set half a step along from the last, far enough
            // out from the middle to cover the corners.
            let slant = CGFloat.pi / 6
            canvas.translateBy(x: wide / 2, y: tall / 2)
            canvas.rotate(by: slant)
            let reach = (wide * wide + tall * tall).squareRoot() / 2
            let along = ink.width * 1.5, up = max(ink.height * 3, ink.width * 0.5)
            let rows = Int((reach / up).rounded(.up)), columns = Int((reach / along).rounded(.up)) + 1
            for row in -rows...rows {
                try job.check()
                let shift = row % 2 == 0 ? 0 : along / 2
                for column in -columns...columns {
                    // Where this one lands in the picture, measured from its middle. Those that miss it are left out.
                    let x = CGFloat(column) * along + shift, y = CGFloat(row) * up
                    let spread = (ink.width + ink.height) / 2
                    guard abs(x * cos(slant) - y * sin(slant)) < wide / 2 + spread, abs(x * sin(slant) + y * cos(slant)) < tall / 2 + spread else { continue }
                    draw(at: CGPoint(x: x - ink.width / 2, y: y - ink.height / 2))
                }
            }
        default:
            // The bottom right corner. A canvas counts up from the bottom.
            draw(at: CGPoint(x: wide - gap - ink.width, y: gap))
        }
        canvas.endTransparencyLayer()
        canvas.restoreGState()
        guard let marked = canvas.makeImage() else { throw Problem("This picture is too large to work on.") }

        let type = opened.kindToKeep
        let place = job.place(like: input, ImageKinds.ending(type, like: input))
        try Rework.save(marked, from: opened, to: place, as: type)
        return Output(source: input, file: place)
    }

    /// The words set in heavy letters of the given size, twice over: `edge` is their dark outline and
    /// `face` the white letters that go on top of it. `ink` is the room the letters and the outline
    /// round them take up, measured from where the line starts; it is empty when they leave no mark.
    private static func mark(_ words: String, size: CGFloat, on canvas: CGContext) -> (edge: CTLine, face: CTLine, ink: CGRect) {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        // The outline is as thick as a share of the letters' size, half of it showing outside them,
        // and never so thin that it vanishes.
        let thick = min(max(7, 200 / max(size, 1)), 20)
        func line(_ look: [CFString: Any]) -> CTLine {
            var attributes = look
            attributes[kCTFontAttributeName] = font
            return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, words as CFString, attributes as CFDictionary))
        }
        let edge = line([kCTStrokeWidthAttributeName: thick, kCTStrokeColorAttributeName: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.7)])
        let face = line([kCTForegroundColorAttributeName: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)])
        canvas.textPosition = .zero
        let letters = CTLineGetImageBounds(face, canvas)
        guard !letters.isNull, letters.width > 0, letters.height > 0 else { return (edge, face, .zero) }
        return (edge, face, letters.insetBy(dx: -size * thick / 200, dy: -size * thick / 200))
    }
}
