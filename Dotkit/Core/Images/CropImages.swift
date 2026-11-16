import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Cuts pictures to a shape, such as a square or 16:9, keeping the middle or whatever stands out
/// most, or trims plain borders of one colour off their sides. The pixels that are kept are not
/// changed, and the kind of file and its details stay as they were.
struct CropImages: EachFileTool {
    let info = ToolInfo(
        id: "crop-images", name: "Crop Images", summary: "Cut pictures to a shape, or trim plain edges.",
        group: .images, symbol: "crop",
        words: ["cut", "trim", "square", "ratio", "aspect", "border", "margin", "frame", "16:9", "4:3", "portrait", "landscape"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Crop"
    let doing = "Cropping"
    let options = [
        Option(
            key: "shape", label: "Shape",
            kind: .pick([
                ("square", "Square"), ("4:3", "4:3"), ("3:2", "3:2"), ("16:9", "16:9"), ("9:16", "9:16"), ("4:5", "4:5"),
                ("trim", "Trim edges"),
            ]),
            start: "square", hint: "Trim edges takes plain borders of one colour off the sides."
        ),
        Option(
            key: "around", label: "Keep", kind: .pick([("middle", "Middle"), ("subject", "Subject")]), start: "middle",
            hint: "Subject keeps whatever stands out most in the frame.", when: { $0["shape"] != "trim" }
        ),
    ]

    /// Finds the point of a picture that matters most, in pixels counted from its top left, or nil
    /// when nothing stands out. Kept here so that it can be replaced.
    var finder: (CGImage) -> CGPoint? = CropImages.subject(in:)

    func lanes(for job: Job) -> Int {
        // Finding the subject is Vision's work, which the whole Mac shares, so a few at once is plenty.
        if job.settings["shape"] != "trim", job.settings["around"] == "subject" { return 4 }
        return ImageKinds.lanes(writing: job.inputs.map(\.kind))
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let chosen = job.settings["shape"]
        if chosen == "trim" { return try trim(input, job) }
        let shape = try CropImages.shape(chosen)
        guard let size = Picture.size(input) else { throw Problem("This is not a picture that can be opened.") }
        if CropImages.fit(shape, in: size) == size {
            return try passOn(input, job, "Already \(shape.wide == shape.tall ? "square" : "\(shape.wide):\(shape.tall)")")
        }

        let opened = try Rework.open(input)
        let width = opened.image.width, height = opened.image.height
        let new = CropImages.fit(shape, in: (width, height))
        var frame = CGRect(x: (width - new.width) / 2, y: (height - new.height) / 2, width: new.width, height: new.height)
        var remark = ""
        if job.settings["around"] == "subject" {
            if let point = finder(opened.image) {
                // As near to centred on the subject as the picture's sides allow.
                frame.origin.x = min(max((point.x - frame.width / 2).rounded(), 0), CGFloat(width - new.width))
                frame.origin.y = min(max((point.y - frame.height / 2).rounded(), 0), CGFloat(height - new.height))
            } else {
                remark = " · nothing stood out, so the middle was kept"
            }
        }
        return try cut(opened, to: frame, input, job, remark)
    }

    /// A shape as so many wide to so many tall: "square", or two whole numbers such as "16:9".
    static func shape(_ name: String) throws -> (wide: Int, tall: Int) {
        if name == "square" { return (1, 1) }
        let parts = name.split(separator: ":").map { Int($0) ?? 0 }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0, parts[0] <= 1000, parts[1] <= 1000 else {
            throw Problem("Choose a shape, such as square or 16:9.")
        }
        return (parts[0], parts[1])
    }

    /// The largest size of a shape that fits in a picture. A picture that is the shape already, as
    /// nearly as whole pixels allow, keeps its size.
    static func fit(_ shape: (wide: Int, tall: Int), in size: (width: Int, height: Int)) -> (width: Int, height: Int) {
        // The width that goes with the whole height, and the height that goes with the whole width.
        let wide = max((2 * size.height * shape.wide + shape.tall) / (2 * shape.tall), 1)
        let tall = max((2 * size.width * shape.tall + shape.wide) / (2 * shape.wide), 1)
        if wide == size.width || tall == size.height { return size }
        return wide < size.width ? (wide, size.height) : (size.width, tall)
    }

    /// The point the eye goes to first, by Vision's map of attention, or nil when no part of the
    /// picture stands out.
    static func subject(in image: CGImage) -> CGPoint? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil,
              let found = request.results?.first, found.salientObjects?.isEmpty == false
        else { return nil }
        let map = found.pixelBuffer
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent32Float, let base = CVPixelBufferGetBaseAddress(map)
        else { return nil }
        let wide = CVPixelBufferGetWidth(map), tall = CVPixelBufferGetHeight(map), row = CVPixelBufferGetBytesPerRow(map)
        func glow(_ x: Int, _ y: Int) -> Float { (base + y * row).assumingMemoryBound(to: Float32.self)[x] }

        var peak: Float = 0
        for y in 0..<tall { for x in 0..<wide { peak = max(peak, glow(x, y)) } }

        // The middle of the part that glows at least half as brightly as the brightest point.
        var weight: Float = 0, across: Float = 0, down: Float = 0
        for y in 0..<tall {
            for x in 0..<wide {
                let over = glow(x, y) - peak / 2
                if over > 0 {
                    weight += over
                    across += over * (Float(x) + 0.5)
                    down += over * (Float(y) + 0.5)
                }
            }
        }
        guard weight > 0 else { return nil }
        let x = CGFloat(across / weight) / CGFloat(wide), y = CGFloat(down / weight) / CGFloat(tall)
        // The map of a picture with nothing in it still glows faintly round a point a little above
        // its middle: under half strength, where something worth looking at mostly measures more.
        // A faint glow anywhere else is a subject that is simply not striking.
        if peak < 0.5, abs(x - 0.5) < 0.06, abs(y - 0.42) < 0.08 { return nil }
        return CGPoint(x: x * CGFloat(image.width), y: y * CGFloat(image.height))
    }

    // MARK: Trimming

    /// How far a pixel may be from the colour of the border, of 255, and still count as border, and
    /// how far a whole line of them may be on average. Saving as JPEG leaves ripples in plain colour
    /// beside anything sharp: a few pixels well off, the line as a whole hardly at all.
    static let ripple = 32, drift = 6

    private func trim(_ input: URL, _ job: Job) throws -> Output {
        let opened = try Rework.open(input)
        guard let frame = CropImages.inside(opened.image) else {
            return try passOn(input, job, "Nothing but plain colour, so it was left as it is")
        }
        if Int(frame.width) == opened.image.width, Int(frame.height) == opened.image.height {
            return try passOn(input, job, "No plain edges to trim")
        }
        return try cut(opened, to: frame, input, job)
    }

    /// The part of a picture inside its plain borders, measured from the top left. A side has a border
    /// when its outermost line of pixels is all one colour, and the border runs inwards for as long as
    /// the lines stay that colour. Nil when nothing would be left.
    static func inside(_ image: CGImage) -> CGRect? {
        let wide = image.width, tall = image.height
        let whole = CGRect(x: 0, y: 0, width: wide, height: tall)
        guard wide > 0, tall > 0, let context = CGContext(
            data: nil, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = context.data else { return whole }
        context.interpolationQuality = .none
        context.draw(image, in: whole)
        let bytes = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow

        /// A line of `count` pixels: where it starts, and how far apart its pixels are.
        typealias Line = (start: Int, step: Int, count: Int)

        /// Whether a line is the given colour all along, or near enough. How solid a pixel is gets
        /// almost no leeway, so that the faint end of a soft shadow is not cut off.
        func matches(_ line: Line, _ colour: [Int]) -> Bool {
            var at = line.start, total = 0
            for _ in 0..<line.count {
                let off = max(abs(Int(bytes[at]) - colour[0]), abs(Int(bytes[at + 1]) - colour[1]), abs(Int(bytes[at + 2]) - colour[2]))
                if off > ripple || abs(Int(bytes[at + 3]) - colour[3]) > 1 { return false }
                total += off
                at += line.step
            }
            return total <= drift * line.count
        }
        /// The colour of a line that is all one colour, or nil when it is not.
        func colour(of line: Line) -> [Int]? {
            var sums = [0, 0, 0, 0], at = line.start
            for _ in 0..<line.count {
                for part in 0..<4 { sums[part] += Int(bytes[at + part]) }
                at += line.step
            }
            let average = sums.map { ($0 + line.count / 2) / line.count }
            return matches(line, average) ? average : nil
        }

        var top = 0, bottom = tall, left = 0, right = wide
        func across(_ y: Int) -> Line { (y * row + left * 4, 4, right - left) }
        func down(_ x: Int) -> Line { (top * row + x * 4, row, bottom - top) }

        if let border = colour(of: across(top)) {
            while top < bottom, matches(across(top), border) { top += 1 }
        }
        if top < bottom, let border = colour(of: across(bottom - 1)) {
            while top < bottom, matches(across(bottom - 1), border) { bottom -= 1 }
        }
        if top < bottom, let border = colour(of: down(left)) {
            while left < right, matches(down(left), border) { left += 1 }
        }
        if top < bottom, left < right, let border = colour(of: down(right - 1)) {
            while left < right, matches(down(right - 1), border) { right -= 1 }
        }
        guard top < bottom, left < right else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    // MARK: Saving

    /// Saves the part of a picture inside `frame`, which is measured from the top left.
    private func cut(_ opened: Rework.Opened, to frame: CGRect, _ input: URL, _ job: Job, _ remark: String = "") throws -> Output {
        guard let kept = opened.image.cropping(to: frame) else { throw Problem("This picture could not be cropped.") }
        let type = opened.kindToKeep
        let place = job.place(like: input, ImageKinds.ending(type, like: input))
        try Rework.save(kept, from: opened, to: place, as: type)
        return Output(source: input, file: place, note: "\(kept.width) × \(kept.height)" + remark)
    }

    /// Hands a picture on as it is.
    private func passOn(_ input: URL, _ job: Job, _ note: String) throws -> Output {
        let place = job.place(like: input)
        try FileManager.default.copyItem(at: input, to: place)
        return Output(source: input, file: place, note: note)
    }
}
