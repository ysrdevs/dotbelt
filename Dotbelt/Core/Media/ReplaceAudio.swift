import AVFoundation
import UniformTypeIdentifiers

/// Gives a video new sound. One video and one sound file, in either order, make the same video with
/// the sound file heard in place of its own sound, or over it. The picture is moved across untouched.
struct ReplaceAudio: FileTool {
    let info = ToolInfo(
        id: "replace-audio", name: "Replace Audio", summary: "Give a video the sound of a sound file.",
        group: .media, symbol: "speaker.wave.2.fill",
        words: ["soundtrack", "music", "song", "dub", "voiceover", "narration", "background", "swap", "add sound", "mix", "overlay", "loop"]
    )
    let accepts: [UTType] = [.movie, .audio]
    let verb = "Combine"
    let doing = "Combining"
    let together = true
    let inOrder = false
    let least = 2
    let options = [
        Option(
            key: "keep", label: "The video's own sound", kind: .pick([("replace", "Replace"), ("mix", "Mix")]), start: "replace",
            hint: "Mix keeps it and lays the new sound over it."
        ),
        Option(
            key: "level", label: "New sound", kind: .slider(0...200, step: 5, unit: "%"), start: "100",
            hint: "How loud the new sound is. 100 is as loud as it was made."
        ),
        Option(
            key: "fit", label: "A shorter sound", kind: .pick([("cut", "Cut"), ("loop", "Loop")]), start: "cut",
            hint: "Cut leaves silence once it ends. Loop starts it again. A longer sound stops with the video."
        ),
    ]

    private static let wanted = "Drop one video and one sound file."
    private static let unread = "The sound could not be read."
    private static let unsaved = "The new video could not be saved."

    /// Tells the video from the sound file, whichever came first. A file with a picture in it is a
    /// video, whatever its name says.
    static func pair(_ inputs: [URL]) throws -> (video: URL, sound: URL) {
        guard inputs.count == 2 else {
            throw Problem(inputs.count < 2 ? wanted : "\(wanted) These are \(inputs.count) files.")
        }
        let moving = try inputs.map { input -> Bool in
            let asset = AVURLAsset(url: input)
            let found = try? Wait.on { (try await asset.loadTracks(withMediaType: .video).count, try await asset.loadTracks(withMediaType: .audio).count) }
            guard let found, found.0 + found.1 > 0 else {
                throw Problem("\(input.lastPathComponent) is not a video or a sound file that this Mac can open.")
            }
            return found.0 > 0
        }
        if moving[0], moving[1] { throw Problem("\(wanted) These are both videos.") }
        if !moving[0], !moving[1] { throw Problem("\(wanted) These are both sound files.") }
        return moving[0] ? (inputs[0], inputs[1]) : (inputs[1], inputs[0])
    }

    func run(_ job: Job) throws -> [Output] {
        let (film, song) = try ReplaceAudio.pair(job.inputs)
        let movie = try Movie.open(film)
        let wrong = "\(song.lastPathComponent) is not a sound file that this Mac can open."
        let sound = try Soundtrack.open(song, unreadable: wrong, silent: wrong)
        let mixing = job.settings["keep"] == "mix", looping = job.settings["fit"] == "loop"
        let level = min(max(job.settings.number("level"), 0), 200) / 100

        // The picture goes on a timeline from nought, and the new sound beside it: once, or again and
        // again until the picture ends. Whatever runs past the end of the picture is left off.
        let whole = try Stretch(movie)
        guard whole.length.seconds / sound.range.duration.seconds <= 20000 else {
            throw Problem("This sound is too short to go round for a video this long.")
        }
        guard let fresh = whole.whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Problem(ReplaceAudio.unread)
        }
        var end = CMTime.zero, rounds = 0
        do {
            repeat {
                let piece = CMTimeRange(start: sound.range.start, duration: min(sound.range.duration, whole.length - end))
                try fresh.insertTimeRange(piece, of: sound.track, at: end)
                end = end + piece.duration
                rounds += 1
            } while looping && end < whole.length
        } catch {
            throw Movie.problem(error, or: ReplaceAudio.unread)
        }
        let own = mixing ? whole.voice : nil

        // How loud the new sound is. The video's own, when it is kept, stays as it was.
        let levels = AVMutableAudioMix()
        let one = AVMutableAudioMixInputParameters(track: fresh)
        one.setVolume(Float(level), at: .zero)
        levels.inputParameters = [one]
        let kept = own == nil ? nil : movie.sound
        let channels = max(sound.channels, kept?.channels ?? 1)
        let form = Recode.Form.aac(rate: max(sound.rate, kept?.rate ?? 0), channels: channels, bits: channels > 1 ? 256_000 : 128_000)

        // The same kind of file as the video where that kind can hold its picture as it is, otherwise
        // a MOV, which holds any picture.
        let like = film.pathExtension.lowercased()
        var (ending, type): (String, AVFileType) = like == "mp4" ? ("mp4", .mp4) : like == "m4v" ? ("m4v", .m4v) : ("mov", .mov)
        var place = job.place(like: film, ending)
        if type != .mov, !Recode.holds(type, movie.format, .video, at: place) {
            job.release(place)
            (ending, type) = ("mov", .mov)
            place = job.place(like: film, ending)
        }
        guard Recode.holds(type, movie.format, .video, at: place) else {
            job.release(place)
            throw Problem("This video's picture cannot be moved into a new file as it is.")
        }

        // The writer and reader keep working files of their own until they are let go, so they are
        // let go before this returns, leaving only the finished file, or nothing.
        try autoreleasepool {
            do {
                try save(whole, movie, sounds: [fresh] + [own].compactMap { $0 }, levels, form, to: place, as: type, job)
            } catch {
                try? FileManager.default.removeItem(at: place)
                throw error
            }
        }
        job.progress(1)

        var note = mixing && own != nil ? "New sound laid over the old" : "New sound"
        if rounds > 1 { note += ", played \(rounds) times" }
        if sound.range.duration > whole.length { note += ", cut to the video's length" }
        return [Output(file: place, note: note)]
    }

    /// Writes the picture as it is stored and the sounds mixed into one, weaving the two together as
    /// the file wants them.
    private func save(
        _ whole: Stretch, _ movie: Movie, sounds: [AVCompositionTrack], _ levels: AVAudioMix, _ form: [String: Any],
        to place: URL, as type: AVFileType, _ job: Job
    ) throws {
        let reader: AVAssetReader, writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: whole.whole)
            writer = try AVAssetWriter(outputURL: place, fileType: type)
        } catch {
            throw Movie.problem(error, or: "The video could not be read.")
        }
        writer.metadata = movie.details
        writer.shouldOptimizeForNetworkUse = true

        let frames = AVAssetReaderTrackOutput(track: whole.picture, outputSettings: nil)
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: movie.format)
        picture.transform = movie.turn
        // The sounds are read as plain samples, already mixed and at their levels, and saved as AAC.
        let mixed = AVAssetReaderAudioMixOutput(audioTracks: sounds, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: form[AVSampleRateKey] ?? 44100,
            AVNumberOfChannelsKey: form[AVNumberOfChannelsKey] ?? 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        mixed.audioMix = levels
        guard writer.canApply(outputSettings: form, forMediaType: .audio) else { throw Problem(ReplaceAudio.unsaved) }
        let voice = AVAssetWriterInput(mediaType: .audio, outputSettings: form)

        var lines: [(from: AVAssetReaderOutput, to: AVAssetWriterInput, done: Bool)] = [(frames, picture, false), (mixed, voice, false)]
        for line in lines {
            line.from.alwaysCopiesSampleData = false
            line.to.expectsMediaDataInRealTime = false
            guard reader.canAdd(line.from), writer.canAdd(line.to) else { throw Problem(ReplaceAudio.unsaved) }
            reader.add(line.from)
            writer.add(line.to)
        }

        do {
            guard reader.startReading() else { throw Movie.problem(reader.error, or: "The video could not be read.") }
            guard writer.startWriting() else { throw Movie.problem(writer.error, or: ReplaceAudio.unsaved) }
            writer.startSession(atSourceTime: .zero)

            // Each turn of this loop gives the writer whichever of the two it is ready for.
            let length = max(whole.length.seconds, 0.001)
            var shown = 0.0
            while lines.contains(where: { !$0.done }) {
                try job.check()
                var moved = false
                for index in lines.indices where !lines[index].done && lines[index].to.isReadyForMoreMediaData {
                    moved = true
                    let reached: Double? = try autoreleasepool {
                        guard let piece = lines[index].from.copyNextSampleBuffer() else {
                            if reader.status == .failed {
                                throw Movie.problem(reader.error, or: "The files could not be read all the way through.")
                            }
                            lines[index].to.markAsFinished()
                            lines[index].done = true
                            return nil
                        }
                        guard lines[index].to.append(piece) else { throw Movie.problem(writer.error, or: ReplaceAudio.unsaved) }
                        return CMSampleBufferGetPresentationTimeStamp(piece).seconds / length
                    }
                    if index == 0, let reached, min(reached, 1) * 0.97 - shown >= 0.005 {
                        shown = min(reached, 1) * 0.97
                        job.progress(shown)
                    }
                }
                if !moved {
                    guard writer.status == .writing else { throw Movie.problem(writer.error, or: ReplaceAudio.unsaved) }
                    usleep(2000)
                }
            }

            // The result is as long as the picture, whatever the sound ran to.
            writer.endSession(atSourceTime: whole.length)
            let finished = DispatchSemaphore(value: 0)
            writer.finishWriting { finished.signal() }
            finished.wait()
            guard writer.status == .completed else { throw Movie.problem(writer.error, or: ReplaceAudio.unsaved) }
        } catch {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }
}
