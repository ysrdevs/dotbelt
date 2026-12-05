import AVFoundation
import UniformTypeIdentifiers

/// Keeps the part of a video between two times and drops the rest. Exact saves the picture again, so
/// the cut falls on the very frame. Fast moves the picture across untouched, so it has to start at a
/// key frame: a frame stored whole, which the frames after it build on.
struct TrimVideo: EachFileTool {
    let info = ToolInfo(
        id: "trim-video", name: "Trim Video", summary: "Keep only the part of a video you want.",
        group: .media, symbol: "timeline.selection", words: ["cut", "shorten", "clip", "start", "end", "length", "snip", "part"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Trim"
    let doing = "Trimming"
    let options = [
        Option(
            key: "from", label: "From", kind: .text(prompt: "The start"), start: "",
            hint: "Times such as 0:05, 1:02.5 or 75. Leave one empty for the start or the end."
        ),
        Option(key: "to", label: "To", kind: .text(prompt: "The end"), start: ""),
        Option(
            key: "cut", label: "Cut", kind: .pick([("exact", "Exact"), ("fast", "Fast")]), start: "exact",
            hint: "Fast is instant and loses nothing, but may start a moment early, at the nearest key frame."
        ),
    ]

    /// Saving the picture again is work for the video chip, which takes a few films at once. Moving
    /// it across is mostly reading and writing the disk.
    func lanes(for job: Job) -> Int {
        job.settings["cut"] == "fast" ? 4 : 3
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        guard let cut = try Clock.stretch(from: job.settings["from"], to: job.settings["to"], of: movie.length.seconds, what: "video") else {
            let place = job.place(like: input)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Nothing to trim")
        }
        let start = Clock.time(cut.start)
        let end = cut.end >= movie.length.seconds ? movie.length : Clock.time(cut.end)
        return job.settings["cut"] == "fast"
            ? try move(movie, from: start, to: end, input, job)
            : try save(movie, CMTimeRange(start: start, end: end), input, job)
    }

    /// Exact: the picture is saved again in the form it had, and the sound with it, from the very
    /// frame and the very sample.
    private func save(_ movie: Movie, _ range: CMTimeRange, _ input: URL, _ job: Job) throws -> Output {
        let part = try Stretch(movie, range)
        let size = Fitting.even(movie.stored)
        let hevc = movie.isHEVC || Recode.Form.needsHEVC(size)
        var work = Recode(asset: part.whole, length: part.length)
        // HEVC can keep a wide range of light. H.264 is given the plain range every device shows.
        work.deep = hevc && movie.isBright
        work.plain = !hevc && movie.isBright
        work.picture = .track(
            part.picture, turn: movie.turn,
            form: Recode.Form.picture(hevc: hevc, size, rate: movie.rate, level: .high, deep: work.deep)
        )
        if let voice = part.voice, let sound = movie.sound {
            work.audio = .mix([voice], form: Recode.Form.aac(
                rate: sound.rate, channels: sound.channels, bits: sound.channels > 1 ? 256_000 : 128_000
            ))
        }
        work.details = movie.details
        let place = job.place(like: input, "mp4")
        try work.save(to: place, as: .mp4, job)
        return Output(source: input, file: place, note: "\(Clock.text(part.length.seconds)) long")
    }

    /// Fast: the picture and sound are moved across as they are, starting at the last key frame at or
    /// before the time asked for, so nothing asked for is lost.
    private func move(_ movie: Movie, from start: CMTime, to end: CMTime, _ input: URL, _ job: Job) throws -> Output {
        guard let key = TrimVideo.keyFrame(before: start, in: movie) else {
            throw Problem("This video can only be cut by saving it again. Choose Exact.")
        }
        let part = try Stretch(movie, CMTimeRange(start: key, end: end))
        part.picture.preferredTransform = movie.turn

        // The same kind of file as the original where that can be written, otherwise a MOV, which
        // holds any picture.
        var ending = input.pathExtension.lowercased()
        var type: AVFileType = ending == "mp4" ? .mp4 : ending == "m4v" ? .m4v : .mov
        if type == .mov || !Rewrap.can(part.whole, as: type) { (ending, type) = ("mov", .mov) }
        let place = job.place(like: input, ending)
        try Rewrap.save(part.whole, to: place, as: type, details: movie.details, job)

        var note = "\(Clock.text(part.length.seconds)) long"
        let early = start.seconds - max(key.seconds, movie.range.start.seconds)
        if early > 0.005 { note += ", starts \(Clock.text(early)) early" }
        return Output(source: input, file: place, note: note)
    }

    /// When the last key frame at or before `time` is shown. Nil when the file cannot say where its
    /// key frames are.
    static func keyFrame(before time: CMTime, in movie: Movie) -> CMTime? {
        let first = movie.range.start
        guard time > first else { return first }
        // The frames in a file keep times of their own, which need not be the times they are shown at:
        // a file that has been cut before can start part way into them. Each stretch of the video says
        // how the two line up.
        guard let found = try? Wait.on({ () -> AVAssetTrackSegment? in
                  guard try await movie.picture.load(.canProvideSampleCursors) else { return nil }
                  return try await movie.picture.loadSegment(forTrackTime: time)
              }),
              !found.isEmpty, found.timeMapping.target.containsTime(time)
        else { return nil }
        let shown = found.timeMapping.target, kept = found.timeMapping.source
        let wanted = CMTimeMapTimeFromRangeToRange(time, fromRange: shown, toRange: kept)
        guard let frame = movie.picture.makeSampleCursor(presentationTimeStamp: wanted) else { return nil }
        // Frames are not always stored in the order they are shown, so a key frame found by stepping
        // back through the file can still be one that is shown later. Keep going until it is not.
        while !(frame.currentSampleSyncInfo.sampleIsFullSync.boolValue && frame.presentationTimeStamp <= wanted) {
            guard frame.stepInDecodeOrder(byCount: -1) == -1 else { return max(shown.start, first) }
        }
        // A key frame from before this stretch began is never shown, so the stretch's own start is
        // the best there is.
        guard frame.presentationTimeStamp >= kept.start else { return max(shown.start, first) }
        return max(CMTimeMapTimeFromRangeToRange(frame.presentationTimeStamp, fromRange: kept, toRange: shown), first)
    }
}
