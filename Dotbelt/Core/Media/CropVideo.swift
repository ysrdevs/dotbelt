import AVFoundation
import UniformTypeIdentifiers

/// Cuts the picture of a video down to a shape, such as a square, keeping as much of it as fits.
struct CropVideo: EachFileTool {
    let info = ToolInfo(
        id: "crop-video", name: "Crop Video", summary: "Cut videos to a square or another shape.",
        group: .media, symbol: "aspectratio",
        words: ["square", "portrait", "vertical", "tall", "wide", "shape", "aspect", "ratio", "reels", "shorts", "stories", "1:1", "9:16"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Crop"
    /// The video chip takes a few films at once, not dozens.
    let lanes = 3
    let doing = "Cropping"
    let options = [
        Option(
            key: "shape", label: "Shape",
            kind: .pick([("square", "Square"), ("9:16", "9:16 tall"), ("4:5", "4:5"), ("16:9", "16:9"), ("4:3", "4:3")]), start: "square"
        ),
        Option(
            key: "keep", label: "Keep", kind: .pick([("start", "Start"), ("middle", "Middle"), ("end", "End")]), start: "middle",
            hint: "Start keeps the left or the top of the picture, End the right or the bottom."
        ),
    ]

    /// The part of a picture `shown` that has the shape `wide` to `tall`: as much as fits, with whole,
    /// even sides, at the start, the middle or the end of the side that has to give.
    static func part(of shown: CGSize, wide: Double, tall: Double, keep: String) -> CGRect {
        var width = shown.width, height = shown.height
        if width * tall > height * wide { width = height * wide / tall } else { height = width * tall / wide }
        // Rounded down, so that the part is never larger than the picture.
        width = max(2, (width / 2).rounded(.down) * 2)
        height = max(2, (height / 2).rounded(.down) * 2)
        let share: CGFloat = keep == "start" ? 0 : keep == "end" ? 1 : 0.5
        return CGRect(
            x: ((shown.width - width) * share).rounded(), y: ((shown.height - height) * share).rounded(), width: width, height: height
        )
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        let shape = job.settings["shape"] == "square" ? "1:1" : job.settings["shape"]
        let sides = shape.split(separator: ":").compactMap { Double($0) }
        guard sides.count == 2, sides[0] >= 1, sides[1] >= 1 else { throw Problem("Choose a shape.") }

        let shown = movie.shown
        let part = CropVideo.part(of: shown, wide: sides[0], tall: sides[1], keep: job.settings["keep"])
        if shown.width - part.width < 2, shown.height - part.height < 2 {
            let place = job.place(like: input)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Already that shape")
        }

        // The picture is drawn the right way up and slid over, so that the part to keep fills the frame.
        let whole = try Stretch(movie)
        let move = Fitting.upright(movie.stored, movie.turn).concatenating(CGAffineTransform(translationX: -part.minX, y: -part.minY))
        let hevc = movie.isHEVC || Recode.Form.needsHEVC(part.size)
        let place = job.place(like: input, "mp4")
        var work = Recode(asset: whole.whole, length: whole.length)
        work.plain = movie.isBright
        work.picture = .drawn(
            [whole.picture], whole.stage(move: move, size: part.size, rate: movie.rate, plain: work.plain),
            form: Recode.Form.picture(hevc: hevc, part.size, rate: movie.rate, level: .high)
        )
        work.audio = whole.sound(of: movie, at: place)
        work.details = movie.details
        try work.save(to: place, as: .mp4, job)
        return Output(source: input, file: place, note: "\(Int(part.width)) × \(Int(part.height))")
    }
}
