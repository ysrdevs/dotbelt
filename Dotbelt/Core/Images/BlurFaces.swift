import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Hides the faces in pictures: blurred, broken into large squares, or covered by a black block. The
/// rest of the picture is not touched, and the kind of file and its details stay as they were.
struct BlurFaces: EachFileTool {
    let info = ToolInfo(
        id: "blur-faces", name: "Blur Faces", summary: "Hide the faces in pictures.",
        group: .images, symbol: "face.dashed.fill",
        words: ["privacy", "anonymous", "pixelate", "censor", "hide", "people", "redact", "mosaic", "identity"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Blur"
    let doing = "Blurring"
    /// Faces are found by Vision, which the whole Mac shares, so a few pictures at once is plenty.
    let lanes = 4
    let options = [
        Option(key: "style", label: "Style", kind: .pick([("blur", "Blur"), ("pixels", "Pixels"), ("block", "Block")]), start: "blur"),
        Option(
            key: "amount", label: "Amount", kind: .slider(10...100, step: 10, unit: "%"), start: "50",
            hint: "Higher leaves less of the face to make out.", when: { $0["style"] != "block" }
        ),
    ]

    /// Finds the faces in a picture: a rectangle round each, in pixels measured from the top left.
    /// Kept here so that it can be replaced.
    var finder: (CGImage) throws -> [CGRect] = BlurFaces.faces(in:)

    func make(_ input: URL, _ job: Job) throws -> Output {
        let opened = try Rework.open(input)
        let image = opened.image
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        // Each face, and the area round it that is hidden, both kept inside the picture. A face that
        // is wholly off the picture is not one to hide.
        let found = try finder(image).map { (face: $0.intersection(whole), area: BlurFaces.widened($0).integral.intersection(whole)) }
            .filter { !$0.face.isEmpty && $0.area.width >= 1 && $0.area.height >= 1 }
        guard !found.isEmpty else {
            let place = job.place(like: input)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "No faces found")
        }
        job.progress(0.5)

        let clear = Rework.hasAlpha(image)
        let canvas = try Rework.canvas(width: image.width, height: image.height, like: image, alpha: clear)
        canvas.interpolationQuality = .none
        canvas.draw(image, in: whole)
        // What goes over a face replaces what was there, even where the picture can be seen through.
        canvas.setBlendMode(.copy)
        let style = job.settings["style"], amount = job.settings.number("amount")
        let patches = BlurFaces.patches(amount > 0 ? amount : 50)

        for (face, area) in found {
            // A canvas counts up from the bottom.
            let spot = CGRect(x: area.minX, y: whole.height - area.maxY, width: area.width, height: area.height)
            if style == "block" {
                canvas.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
                canvas.fill(spot)
                continue
            }
            // The area is drawn so small that only a few patches of colour are left of it, then put
            // back at its own size: patch by patch for squares, or run smoothly into each other for a
            // blur. Nothing finer than the patches is in the result, so the face cannot be brought
            // back out of it.
            let patch = max(min(area.width, area.height) / patches, 1)
            let across = max(Int((area.width / patch).rounded()), 1), down = max(Int((area.height / patch).rounded()), 1)
            guard let cut = image.cropping(to: area) else { throw Problem("The faces in this picture could not be hidden.") }
            let few = try Rework.canvas(width: across, height: down, like: image, alpha: clear)
            few.interpolationQuality = .high
            few.draw(cut, in: CGRect(x: 0, y: 0, width: across, height: down))

            canvas.saveGState()
            canvas.interpolationQuality = .none
            if style == "pixels" {
                guard let squares = few.makeImage() else { throw Problem("The faces in this picture could not be hidden.") }
                canvas.clip(to: spot)
                canvas.draw(squares, in: spot)
            } else {
                let large = try Rework.canvas(width: Int(area.width), height: Int(area.height), like: image, alpha: clear)
                guard BlurFaces.spread(few, over: large), let soft = large.makeImage() else {
                    throw Problem("The faces in this picture could not be hidden.")
                }
                canvas.clip(to: spot, mask: try BlurFaces.fade(over: face, in: area))
                canvas.draw(soft, in: spot)
            }
            canvas.restoreGState()
        }
        guard let hidden = canvas.makeImage() else { throw Problem("This picture is too large to work on.") }

        let type = opened.kindToKeep
        let place = job.place(like: input, ImageKinds.ending(type, like: input))
        try Rework.save(hidden, from: opened, to: place, as: type)
        return Output(source: input, file: place, note: found.count == 1 ? "1 face" : "\(found.count) faces")
    }

    /// The faces Vision finds in a picture.
    static func faces(in image: CGImage) throws -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) } catch {
            throw Problem("This picture could not be searched for faces.")
        }
        let wide = CGFloat(image.width), tall = CGFloat(image.height)
        // Vision measures from the bottom left, in shares of the picture.
        return (request.results ?? []).map { face in
            let box = face.boundingBox
            return CGRect(x: box.minX * wide, y: (1 - box.maxY) * tall, width: box.width * wide, height: box.height * tall)
        }
    }

    /// A face's rectangle with a fifth as much again on every side, to take in the hair, ears and chin.
    static func widened(_ face: CGRect) -> CGRect {
        face.insetBy(dx: -face.width * 0.2, dy: -face.height * 0.2)
    }

    /// How many patches of colour are left across the area hidden round a face: twelve at the lowest
    /// amount, three at the highest.
    static func patches(_ amount: Double) -> CGFloat {
        CGFloat(12 - 9 * (min(max(amount, 10), 100) - 10) / 90)
    }

    /// Fills a large canvas from a very small one, each patch of the small one running smoothly into
    /// its neighbours. Both canvases must hold colour the same way. False when they cannot be read.
    private static func spread(_ few: CGContext, over large: CGContext) -> Bool {
        guard let from = few.data, let to = large.data, few.bitsPerComponent == large.bitsPerComponent,
              few.bitsPerPixel == large.bitsPerPixel, few.bitsPerComponent == 8 || few.bitsPerComponent == 16
        else { return false }
        let deep = few.bitsPerComponent == 16, parts = few.bitsPerPixel / few.bitsPerComponent
        let across = few.width, down = few.height, wide = large.width, tall = large.height

        /// For each step along the large side: the four patches nearest it, and how much of each it
        /// takes. The shares are those of a smooth curve through the patches, never less than nothing,
        /// so no colour can come out stronger than it went in.
        func shares(_ count: Int, of patches: Int) -> [(first: Int, weights: [Double])] {
            (0..<count).map { step in
                let place = (Double(step) + 0.5) * Double(patches) / Double(count) - 0.5
                let whole = place.rounded(.down), t = place - whole
                return (Int(whole) - 1, [
                    (1 - t) * (1 - t) * (1 - t) / 6, (3 * t * t * t - 6 * t * t + 4) / 6,
                    (-3 * t * t * t + 3 * t * t + 3 * t + 1) / 6, t * t * t / 6,
                ])
            }
        }

        // Side to side first: every row of patches stretched to the full width.
        let sideways = shares(wide, of: across)
        var rows = [Double](repeating: 0, count: down * wide * parts)
        for y in 0..<down {
            let line = from + y * few.bytesPerRow
            for x in 0..<wide {
                for (index, weight) in sideways[x].weights.enumerated() {
                    let column = min(max(sideways[x].first + index, 0), across - 1)
                    for part in 0..<parts {
                        let value = deep
                            ? Double(line.load(fromByteOffset: (column * parts + part) * 2, as: UInt16.self))
                            : Double(line.load(fromByteOffset: column * parts + part, as: UInt8.self))
                        rows[(y * wide + x) * parts + part] += value * weight
                    }
                }
            }
        }
        // Then top to bottom, straight into the large canvas.
        let most = deep ? 65535.0 : 255.0
        var mixed = [Double](repeating: 0, count: wide * parts)
        for (y, share) in shares(tall, of: down).enumerated() {
            for index in mixed.indices { mixed[index] = 0 }
            for (index, weight) in share.weights.enumerated() {
                let start = min(max(share.first + index, 0), down - 1) * wide * parts
                for step in 0..<(wide * parts) { mixed[step] += rows[start + step] * weight }
            }
            let line = to + y * large.bytesPerRow
            for step in 0..<(wide * parts) {
                let value = min(max(mixed[step].rounded(), 0), most)
                if deep {
                    line.storeBytes(of: UInt16(value), toByteOffset: step * 2, as: UInt16.self)
                } else {
                    line.storeBytes(of: UInt8(value), toByteOffset: step, as: UInt8.self)
                }
            }
        }
        return true
    }

    /// The shape a blur is laid on through, as a grey picture the size of `area`: white over the face
    /// itself, fading to black at the sides of the area, so that the blur has no hard edge. A side
    /// where the face runs off the picture gets no fade.
    private static func fade(over face: CGRect, in area: CGRect) throws -> CGImage {
        let wide = Int(area.width), tall = Int(area.height)
        /// How much shows at each step along one side of the area. `near` and `far` are how far in
        /// from each end the face begins.
        func ramp(_ count: Int, near: CGFloat, far: CGFloat) -> [CGFloat] {
            (0..<count).map { step in
                let along = CGFloat(step) + 0.5
                let share = min(near > 0 ? along / near : 1, far > 0 ? (CGFloat(count) - along) / far : 1, 1)
                return share * share * (3 - 2 * share)
            }
        }
        let across = ramp(wide, near: face.minX - area.minX, far: area.maxX - face.maxX)
        let down = ramp(tall, near: face.minY - area.minY, far: area.maxY - face.maxY)
        var grey = [UInt8](repeating: 0, count: wide * tall)
        for y in 0..<tall { for x in 0..<wide { grey[y * wide + x] = UInt8(across[x] * down[y] * 255 + 0.5) } }
        guard let provider = CGDataProvider(data: Data(grey) as CFData), let shape = CGImage(
            width: wide, height: tall, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: wide, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent
        ) else { throw Problem("The faces in this picture could not be hidden.") }
        return shape
    }
}
