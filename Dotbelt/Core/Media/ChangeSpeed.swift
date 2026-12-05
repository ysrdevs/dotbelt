import AVFoundation
import UniformTypeIdentifiers

/// Makes videos play faster or slower. Voices keep their pitch.
struct ChangeSpeed: EachFileTool {
    let info = ToolInfo(
        id: "change-speed", name: "Change Speed", summary: "Make videos play faster or slower.",
        group: .media, symbol: "forward", words: ["fast", "slow", "slow motion", "timelapse", "speed up", "slow down", "2x"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Change Speed"
    /// The video chip takes a few films at once, not dozens.
    let lanes = 3
    let doing = "Changing speed"
    let options = [
        Option(
            key: "speed", label: "Speed",
            kind: .pick([
                ("0.25", "0.25×"), ("0.5", "0.5×"), ("0.75", "0.75×"), ("1.25", "1.25×"), ("1.5", "1.5×"), ("2", "2×"), ("4", "4×"),
            ]),
            start: "2"
        ),
        Option(key: "mute", label: "Remove sound", kind: .toggle, start: "no"),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        let speed = job.settings.number("speed")
        guard speed >= 0.1, speed <= 16 else { throw Problem("Choose a speed.") }

        // The picture and its sound are laid on a timeline, which is then stretched or squeezed.
        let whole = AVMutableComposition()
        guard let picture = whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Problem("The video could not be read.")
        }
        var voice: AVMutableCompositionTrack?
        do {
            try picture.insertTimeRange(movie.range, of: movie.picture, at: .zero)
            if let sound = movie.sound, !job.settings.flag("mute") {
                let part = sound.range.intersection(movie.range)
                if part.duration.seconds > 0, let track = whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try track.insertTimeRange(part, of: sound.track, at: part.start - movie.range.start)
                    voice = track
                }
            }
        } catch {
            throw Movie.problem(error, or: "The video could not be read.")
        }
        let length = CMTimeMultiplyByFloat64(movie.range.duration, multiplier: 1 / speed)
        whole.scaleTimeRange(CMTimeRange(start: .zero, duration: movie.range.duration), toDuration: length)

        // Sped up, the video keeps its frame rate and drops the frames between. Slowed down, it keeps
        // every frame and shows each for longer.
        let rate = min(movie.rate * speed, movie.rate)
        let size = Fitting.even(movie.shown)
        let hevc = movie.isHEVC || Recode.Form.needsHEVC(size)
        let scene = Recode.Stage.Scene(track: picture, range: CMTimeRange(start: .zero, duration: length), stored: movie.stored, turn: movie.turn)

        var work = Recode(asset: whole, length: length)
        work.plain = movie.isBright
        work.picture = .drawn(
            [picture], Recode.Stage.make([scene], size: size, rate: movie.rate, plain: work.plain),
            form: Recode.Form.picture(hevc: hevc, size, rate: rate, level: .high)
        )
        if let voice, let sound = movie.sound {
            work.audio = .mix([voice], form: Recode.Form.aac(
                rate: sound.rate, channels: sound.channels, bits: sound.channels > 1 ? 192_000 : 96_000
            ))
        }
        work.details = movie.details
        let place = job.place(like: input, "mp4")
        try work.save(to: place, as: .mp4, job)
        return Output(source: input, file: place)
    }
}
