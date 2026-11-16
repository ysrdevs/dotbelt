import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes pictures smaller, or larger if allowed: by a percentage, to a longest side, or to fit a
/// width and height. The kind of file and its details stay as they were.
struct ResizeImages: EachFileTool {
    let info = ToolInfo(
        id: "resize-images", name: "Resize Images", summary: "Change the width and height of pictures.",
        group: .images, symbol: "arrow.up.left.and.arrow.down.right", words: ["scale", "size", "dimensions", "pixels", "shrink", "enlarge", "thumbnail"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Resize"
    let doing = "Resizing"
    let options = [
        Option(key: "by", label: "Resize by", kind: .pick([("percent", "Percent"), ("side", "Side"), ("exact", "Exact")]), start: "percent"),
        Option(key: "percent", label: "Scale", kind: .slider(5...200, step: 5, unit: "%"), start: "50", when: { $0["by"] == "percent" }),
        Option(key: "side", label: "Longest side", kind: .text(prompt: "pixels"), start: "1920", when: { $0["by"] == "side" }),
        Option(key: "width", label: "Width", kind: .text(prompt: "pixels"), start: "1920", when: { $0["by"] == "exact" }),
        Option(key: "height", label: "Height", kind: .text(prompt: "pixels"), start: "1080", when: { $0["by"] == "exact" }),
        Option(
            key: "stretch", label: "Stretch to fill", kind: .toggle, start: "no",
            hint: "When off, the picture keeps its shape and fits inside the width and height.", when: { $0["by"] == "exact" }
        ),
        Option(key: "larger", label: "Allow enlarging", kind: .toggle, start: "no"),
    ]

    func lanes(for job: Job) -> Int {
        ImageKinds.lanes(writing: job.inputs.map(\.kind))
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        guard let old = Picture.size(input) else { throw Problem("This is not a picture that can be opened.") }
        let new = try ResizeImages.size(from: old, job.settings)

        // A picture that is to stay the size it is goes through untouched.
        if new == old {
            let place = job.place(like: input)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Left at \(old.width) × \(old.height)")
        }

        let opened = try Rework.open(input)
        let canvas = try Rework.canvas(width: new.width, height: new.height, like: opened.image, alpha: Rework.hasAlpha(opened.image))
        canvas.interpolationQuality = .high
        canvas.draw(opened.image, in: CGRect(x: 0, y: 0, width: new.width, height: new.height))
        guard let resized = canvas.makeImage() else { throw Problem("This picture is too large to work on.") }

        let type = opened.kindToKeep
        let place = job.place(like: input, ImageKinds.ending(type, like: input))
        try Rework.save(resized, from: opened, to: place, as: type)
        return Output(source: input, file: place, note: "\(new.width) × \(new.height)")
    }

    /// The size a picture of `old` size comes out at. It only grows when "larger" is on.
    static func size(from old: (width: Int, height: Int), _ settings: Settings) throws -> (width: Int, height: Int) {
        let width = Double(old.width), height = Double(old.height), grow = settings.flag("larger")
        /// Both sides scaled alike, each at least one pixel.
        func scaled(_ scale: Double) -> (width: Int, height: Int) {
            let scale = grow ? scale : min(scale, 1)
            return (max(Int((width * scale).rounded()), 1), max(Int((height * scale).rounded()), 1))
        }
        /// A whole number of pixels typed into a box, or nil if the box is empty.
        func pixels(_ key: String, _ name: String) throws -> Double? {
            let typed = settings[key].trimmingCharacters(in: .whitespaces)
            if typed.isEmpty { return nil }
            guard let count = Int(typed), count > 0 else { throw Problem("The \(name) must be a whole number of pixels, such as 1920.") }
            return Double(count)
        }

        switch settings["by"] {
        case "side":
            guard let side = try pixels("side", "longest side") else { throw Problem("Type the longest side in pixels, such as 1920.") }
            return scaled(side / max(width, height))
        case "exact":
            let wide = try pixels("width", "width"), tall = try pixels("height", "height")
            if let wide, let tall, settings.flag("stretch") {
                return (Int(grow ? wide : min(wide, width)), Int(grow ? tall : min(tall, height)))
            }
            guard let fit = [wide.map { $0 / width }, tall.map { $0 / height }].compactMap({ $0 }).min() else {
                throw Problem("Type a width, a height or both, in pixels.")
            }
            return scaled(fit)
        default:
            let percent = settings.number("percent")
            guard percent > 0 else { throw Problem("The scale must be more than 0%.") }
            return scaled(percent / 100)
        }
    }
}
