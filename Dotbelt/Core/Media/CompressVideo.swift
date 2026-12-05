import AVFoundation
import UniformTypeIdentifiers

/// Makes videos smaller by saving them again with fewer bits for each second, and at a smaller size
/// if asked.
struct CompressVideo: EachFileTool {
    let info = ToolInfo(
        id: "compress-video", name: "Compress Video", summary: "Make videos smaller while keeping them sharp.",
        group: .media, symbol: "rectangle.compress.vertical",
        words: ["shrink", "reduce", "smaller", "bitrate", "mp4", "h264", "hevc", "h265"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Compress"
    let aboutSize = true
    /// The video chip takes a few films at once, not dozens.
    let lanes = 3
    let doing = "Compressing"
    let options = [
        Option(key: "quality", label: "Quality", kind: .pick([("high", "High"), ("balanced", "Balanced"), ("small", "Small")]), start: "balanced"),
        Option(
            key: "codec", label: "Format", kind: .pick([("h264", "H.264"), ("hevc", "HEVC")]), start: "h264",
            hint: "HEVC files are smaller, but some older devices cannot play them."
        ),
        Option(
            key: "size", label: "Largest size",
            kind: .pick([("0", "Original"), ("1080", "1080p"), ("720", "720p"), ("480", "480p")]), start: "0"
        ),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        let level = Recode.Level(rawValue: job.settings["quality"]) ?? .balanced
        let size = Fitting.fit(movie.stored, short: job.settings.whole("size"))
        let hevc = job.settings["codec"] == "hevc" || Recode.Form.needsHEVC(size)

        var work = Recode(asset: movie.asset, length: movie.length)
        // HEVC can keep a wide range of light. H.264 is given the plain range every device shows.
        work.deep = hevc && movie.isBright
        work.plain = !hevc && movie.isBright
        work.picture = .track(
            movie.picture, turn: movie.turn,
            form: Recode.Form.picture(hevc: hevc, size, rate: movie.rate, level: level, deep: work.deep)
        )
        if let sound = movie.sound {
            let bits: Int
            switch level {
            case .high: bits = 192_000
            case .balanced: bits = 128_000
            case .small: bits = 96_000
            }
            work.audio = .mix([sound.track], form: Recode.Form.aac(
                rate: sound.rate, channels: sound.channels, bits: sound.channels > 1 ? bits : bits / 2
            ))
        }
        work.details = movie.details

        let place = job.place(like: input, "mp4")
        try work.save(to: place, as: .mp4, job)

        // When saving again made it no smaller, keep the original's bytes instead.
        if place.bytes >= input.bytes {
            try? FileManager.default.removeItem(at: place)
            let same = input.pathExtension.lowercased() == "mp4" ? place : job.place(like: input)
            try FileManager.default.copyItem(at: input, to: same)
            return Output(source: input, file: same, note: "Already small")
        }
        return Output(source: input, file: place)
    }
}
