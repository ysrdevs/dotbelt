import AVFoundation

/// A stretch of a video laid on a timeline of its own, starting at nought, with the sound that goes
/// with it. From there it can be saved again or moved across as it is.
struct Stretch {
    let whole: AVMutableComposition
    let picture: AVMutableCompositionTrack
    let voice: AVMutableCompositionTrack?
    /// How long it plays.
    let length: CMTime

    /// `range` is the part to take, in the video's own time; nil takes all of it. Sound that runs on
    /// before or after the picture is left off.
    init(_ movie: Movie, _ range: CMTimeRange? = nil) throws {
        let part = (range ?? movie.range).intersection(movie.range)
        guard part.duration.seconds > 0 else { throw Problem("There is no picture in that part of the video.") }
        whole = AVMutableComposition()
        guard let picture = whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Problem("The video could not be read.")
        }
        var voice: AVMutableCompositionTrack?
        do {
            try picture.insertTimeRange(part, of: movie.picture, at: .zero)
            if let sound = movie.sound {
                let heard = sound.range.intersection(part)
                if heard.duration.seconds > 0,
                   let track = whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try track.insertTimeRange(heard, of: sound.track, at: heard.start - part.start)
                    voice = track
                }
            }
        } catch {
            throw Movie.problem(error, or: "The video could not be read.")
        }
        self.picture = picture
        self.voice = voice
        length = part.duration
    }

    /// How to draw the picture into a frame of `size`: `move` says where each point of the stored
    /// picture goes. `plain` brings a wide range of light down to what a plain screen shows.
    func stage(move: CGAffineTransform, size: CGSize, rate: Double, plain: Bool) -> AVVideoComposition {
        let stage = AVMutableVideoComposition()
        stage.renderSize = size
        stage.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((min(max(rate, 1), 120) * 1000).rounded()))
        if plain {
            stage.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            stage.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            stage.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: picture)
        layer.setTransform(move, at: .zero)
        let step = AVMutableVideoCompositionInstruction()
        step.timeRange = CMTimeRange(start: .zero, duration: length)
        step.layerInstructions = [layer]
        stage.instructions = [step]
        return stage
    }

    /// The sound to go with a picture that is saved again as an MP4: kept as it is when it is AAC,
    /// otherwise saved as AAC.
    func sound(of movie: Movie, at place: URL) -> Recode.Audio? {
        guard let voice, let sound = movie.sound else { return nil }
        if sound.isAAC, Recode.holds(.mp4, sound.format, .audio, at: place) { return .copy(voice, sound.format) }
        return .mix([voice], form: Recode.Form.aac(rate: sound.rate, channels: sound.channels, bits: sound.channels > 1 ? 256_000 : 128_000))
    }
}

extension Fitting {
    /// A stored picture's turn, moved so that the top left corner of what is shown sits at nought.
    static func upright(_ stored: CGSize, _ turn: CGAffineTransform) -> CGAffineTransform {
        let box = CGRect(origin: .zero, size: stored).applying(turn)
        return turn.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
    }
}
