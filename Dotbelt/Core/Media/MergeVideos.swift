import AVFoundation
import UniformTypeIdentifiers

/// Joins several videos into one, in the order they are listed. The first sets the size of the
/// picture, and the others are fitted inside it, with black at the sides where their shape differs.
struct MergeVideos: FileTool {
    let info = ToolInfo(
        id: "merge-videos", name: "Merge Videos", summary: "Join several videos into one, in the order you choose.",
        group: .media, symbol: "plus.rectangle.on.rectangle", words: ["combine", "join", "append", "concatenate", "stitch", "clips"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Merge"
    let doing = "Merging"
    let together = true
    let least = 2

    func run(_ job: Job) throws -> [Output] {
        guard job.inputs.count >= 2 else { throw Problem("Choose at least two videos to join.") }

        // Every clip goes on one timeline, each starting where the one before ends.
        let whole = AVMutableComposition()
        guard let picture = whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Problem("The videos could not be read.")
        }
        var voice: AVMutableCompositionTrack?
        var scenes: [Recode.Stage.Scene] = []
        var end = CMTime.zero
        var size = CGSize.zero, rate = 0.0, samples = 44100.0, channels = 1, bright = false
        for input in job.inputs {
            try job.check()
            let movie: Movie
            do {
                movie = try Movie.open(input)
            } catch let problem as Problem {
                throw Problem("\(input.lastPathComponent): \(problem.message)")
            }
            if scenes.isEmpty { size = Fitting.even(movie.shown) }
            rate = max(rate, movie.rate)
            bright = bright || movie.isBright
            do {
                try picture.insertTimeRange(movie.range, of: movie.picture, at: end)
                if let sound = movie.sound {
                    let part = sound.range.intersection(movie.range)
                    if voice == nil { voice = whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }
                    if part.duration.seconds > 0, let voice {
                        try voice.insertTimeRange(part, of: sound.track, at: end + (part.start - movie.range.start))
                        samples = max(samples, sound.rate)
                        channels = max(channels, sound.channels)
                    }
                }
            } catch {
                throw Movie.problem(error, or: "\(input.lastPathComponent) could not be read.")
            }
            scenes.append(Recode.Stage.Scene(
                track: picture, range: CMTimeRange(start: end, duration: movie.range.duration), stored: movie.stored, turn: movie.turn
            ))
            end = end + movie.range.duration
        }

        rate = min(rate, 60)
        var work = Recode(asset: whole, length: end)
        work.plain = bright
        work.picture = .drawn(
            [picture], Recode.Stage.make(scenes, size: size, rate: rate, plain: bright),
            form: Recode.Form.picture(hevc: Recode.Form.needsHEVC(size), size, rate: rate, level: .high)
        )
        if let voice, !voice.segments.isEmpty {
            work.audio = .mix([voice], form: Recode.Form.aac(rate: samples, channels: channels, bits: channels > 1 ? 192_000 : 96_000))
        }
        let place = job.place("Merged", "mp4")
        try work.save(to: place, as: .mp4, job)
        job.progress(1)
        return [Output(file: place, note: "\(job.inputs.count) videos")]
    }
}
