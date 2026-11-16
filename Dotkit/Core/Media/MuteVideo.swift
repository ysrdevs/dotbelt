import AVFoundation
import UniformTypeIdentifiers

/// Takes the sound out of videos. The picture is moved across untouched, so nothing is lost and it
/// is quick.
struct MuteVideo: EachFileTool {
    let info = ToolInfo(
        id: "mute-video", name: "Mute Video", summary: "Remove the sound from videos.",
        group: .media, symbol: "speaker.slash", words: ["silent", "silence", "audio", "strip", "quiet", "no sound"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Mute"
    /// Mostly reading and writing the disk.
    let lanes = 4
    let doing = "Muting"

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        guard movie.sound != nil else {
            let place = job.place(like: input)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Had no sound")
        }

        let silent = AVMutableComposition()
        guard let picture = silent.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Problem("The video could not be read.")
        }
        do {
            try picture.insertTimeRange(movie.range, of: movie.picture, at: movie.range.start)
        } catch {
            throw Movie.problem(error, or: "The video could not be read.")
        }
        picture.preferredTransform = movie.turn

        // The same kind of file as the original where that can be written, otherwise a MOV, which
        // holds any picture.
        var ending = input.pathExtension.lowercased()
        var type: AVFileType = ending == "mp4" ? .mp4 : ending == "m4v" ? .m4v : .mov
        if type == .mov || !Rewrap.can(silent, as: type) { (ending, type) = ("mov", .mov) }
        let place = job.place(like: input, ending)
        try Rewrap.save(silent, to: place, as: type, details: movie.details, job)
        return Output(source: input, file: place)
    }
}
