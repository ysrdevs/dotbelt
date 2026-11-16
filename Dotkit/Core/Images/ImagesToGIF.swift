import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Turns pictures into one GIF that shows them in turn, round and round, in the order they are listed.
/// The first picture sets the shape. The others are fitted inside it on white, or cropped to cover it.
struct ImagesToGIF: FileTool {
    let info = ToolInfo(
        id: "images-to-gif", name: "Images to GIF", summary: "Turn pictures into one GIF that loops for ever.",
        group: .images, symbol: "play.square.stack", words: ["animated", "animation", "slideshow", "loop", "frames", "flipbook", "photos", "combine"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Make GIF"
    let doing = "Making GIF"
    let together = true
    let least = 2
    let options = [
        Option(key: "seconds", label: "Show each for", kind: .slider(0.1...5, step: 0.1, unit: "s"), start: "0.5"),
        Option(
            key: "width", label: "Width",
            kind: .pick([("320", "320 px"), ("480", "480 px"), ("640", "640 px"), ("0", "Original")]), start: "480"
        ),
        Option(
            key: "fit", label: "Other shapes", kind: .pick([("fit", "Fit"), ("fill", "Fill")]), start: "fit",
            hint: "Fit shows the whole of a picture shaped unlike the first, on white. Fill crops it to cover."
        ),
    ]

    /// The longest side a GIF made at the pictures' own size may have. A phone's photographs are far
    /// larger than any GIF is wanted, and every dot of every frame has to be held to make one.
    static let longest = 4096

    /// When picture `index` starts, in the hundredths of a second that GIFs count in, rounded from
    /// the start so that the whole stays the right length.
    static func start(of index: Int, seconds: Double) -> Int {
        Int((Double(index) * seconds * 100).rounded())
    }

    /// The size of the GIF: the shape of the first picture, `width` wide if it is at least that wide
    /// (0 leaves it as it is), and never enlarged.
    static func size(first: (width: Int, height: Int), width: Int) -> (width: Int, height: Int) {
        var wide = Double(width > 0 ? min(width, first.width) : first.width)
        wide = min(wide, Double(longest), Double(longest) * Double(first.width) / Double(first.height))
        return (max(Int(wide.rounded()), 1), max(Int((Double(first.height) * wide / Double(first.width)).rounded()), 1))
    }

    func run(_ job: Job) throws -> [Output] {
        guard job.inputs.count >= 2 else { throw Problem("Choose at least two pictures to make a GIF of.") }
        guard let first = Picture.size(job.inputs[0]), first.width > 0, first.height > 0 else {
            throw Problem("\(job.inputs[0].lastPathComponent) is not a picture that can be opened.")
        }
        let seconds = min(max(job.settings.number("seconds"), 0.1), 5)
        let size = ImagesToGIF.size(first: first, width: job.settings.whole("width"))
        let frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let fill = job.settings["fit"] == "fill"

        let place = job.place("Animation", "gif")
        let file = try GIFWriter(at: place, width: size.width, height: size.height, look: .best)
        do {
            for (index, input) in job.inputs.enumerated() {
                try job.check()
                try autoreleasepool {
                    guard let own = Picture.size(input), own.width > 0, own.height > 0 else {
                        throw Problem("\(input.lastPathComponent) is not a picture that can be opened.")
                    }
                    // As large as fits inside the frame, or as small as still covers it.
                    let across = frame.width / CGFloat(own.width), down = frame.height / CGFloat(own.height)
                    let scale = fill ? max(across, down) : min(across, down)
                    let shown = CGSize(width: CGFloat(own.width) * scale, height: CGFloat(own.height) * scale)
                    let picture = try Picture.load(input, longest: Int(max(shown.width, shown.height).rounded(.up)))
                    try file.add(at: ImagesToGIF.start(of: index, seconds: seconds)) { canvas in
                        canvas.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                        canvas.fill(frame)
                        canvas.interpolationQuality = .high
                        canvas.draw(picture, in: CGRect(
                            x: ((frame.width - shown.width) / 2).rounded(), y: ((frame.height - shown.height) / 2).rounded(),
                            width: shown.width.rounded(), height: shown.height.rounded()
                        ))
                    }
                }
                job.progress(Double(index + 1) / Double(job.inputs.count + 1))
            }
            try file.finish(at: ImagesToGIF.start(of: job.inputs.count, seconds: seconds))
        } catch {
            file.abandon()
            throw error
        }
        job.progress(1)
        return [Output(file: place, note: "\(job.inputs.count) pictures, \(size.width) × \(size.height)")]
    }
}
