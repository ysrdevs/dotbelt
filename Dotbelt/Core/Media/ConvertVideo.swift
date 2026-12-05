import AVFoundation
import UniformTypeIdentifiers

/// Saves videos as another kind of file. When only the kind of file changes, the picture and sound
/// are moved across untouched, which is quick and loses nothing.
struct ConvertVideo: EachFileTool {
    let info = ToolInfo(
        id: "convert-video", name: "Convert Video", summary: "Save videos as MP4, MOV or M4V.",
        group: .media, symbol: "film", words: ["mp4", "mov", "m4v", "quicktime", "h264", "hevc", "h265", "format", "change"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Convert"
    let aboutSize = true
    /// The video chip takes a few films at once, not dozens.
    let lanes = 3
    let doing = "Converting"
    let options = [
        Option(key: "container", label: "Save as", kind: .pick([("mp4", "MP4"), ("mov", "MOV"), ("m4v", "M4V")]), start: "mp4"),
        Option(
            key: "codec", label: "Picture", kind: .pick([("keep", "Keep"), ("h264", "H.264"), ("hevc", "HEVC")]), start: "keep",
            hint: "Keep is quickest and loses nothing. H.264 plays everywhere. HEVC makes smaller files."
        ),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        let ending = ["mov", "m4v"].contains(job.settings["container"]) ? job.settings["container"] : "mp4"
        let type: AVFileType = ending == "mov" ? .mov : ending == "m4v" ? .m4v : .mp4
        let codec = job.settings["codec"]
        let place = job.place(like: input, ending)

        // Sound stored as plain samples is fine in a MOV, but few players expect it in an MP4.
        let plainSound = type != .mov && movie.sound?.kind == kAudioFormatLinearPCM
        let keep = codec == "keep" || (codec == "h264" && movie.isH264) || (codec == "hevc" && movie.isHEVC)
        if keep, !plainSound, Rewrap.can(movie.asset, as: type) {
            do {
                try Rewrap.save(movie.asset, to: place, as: type, job)
                return Output(source: input, file: place)
            } catch is Stopped {
                throw Stopped()
            } catch {
                // Moving the whole file across failed. Below, the picture and sound are moved one by
                // one instead, which loses nothing either.
            }
        }

        var work = Recode(asset: movie.asset, length: movie.length)
        work.details = movie.details
        var notes: [String] = []
        if keep, Recode.holds(type, movie.format, .video, at: place) {
            work.picture = .copy(movie.picture, movie.format, turn: movie.turn)
        } else {
            let size = Fitting.even(movie.stored)
            // Asked to keep a picture this kind of file cannot hold, save it as H.264, which it always can.
            let hevc = codec == "hevc" || Recode.Form.needsHEVC(size)
            work.deep = hevc && movie.isBright
            work.plain = !hevc && movie.isBright
            work.picture = .track(
                movie.picture, turn: movie.turn,
                form: Recode.Form.picture(hevc: hevc, size, rate: movie.rate, level: .high, deep: work.deep)
            )
            if keep { notes.append("Picture saved as \(hevc ? "HEVC" : "H.264")") }
        }
        if let sound = movie.sound {
            if sound.isAAC, Recode.holds(type, sound.format, .audio, at: place) {
                work.audio = .copy(sound.track, sound.format)
            } else {
                work.audio = .mix([sound.track], form: Recode.Form.aac(
                    rate: sound.rate, channels: sound.channels, bits: sound.channels > 1 ? 256_000 : 128_000
                ))
                notes.append("Sound saved as AAC")
            }
        }
        try work.save(to: place, as: type, job)
        return Output(source: input, file: place, note: notes.joined(separator: ", "))
    }
}
