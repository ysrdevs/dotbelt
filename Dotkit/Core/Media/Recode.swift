import AVFoundation
import VideoToolbox

/// Reads the picture and sound of a file and writes them into a new one, a piece at a time, so the
/// work shows how far along it is and can be stopped. Each is either copied as it is or saved again
/// in a new form.
struct Recode {
    /// Where the picture comes from and what is done to it.
    enum Picture {
        /// One track kept exactly as stored.
        case copy(AVAssetTrack, CMFormatDescription, turn: CGAffineTransform)
        /// One track saved again in a new form. The new file is given the same turn.
        case track(AVAssetTrack, turn: CGAffineTransform, form: [String: Any])
        /// Tracks drawn the right way up, as a video composition lays them out, and saved in a new form.
        case drawn([AVAssetTrack], AVVideoComposition, form: [String: Any])
    }

    /// Where the sound comes from and what is done to it.
    enum Audio {
        /// One track kept exactly as stored.
        case copy(AVAssetTrack, CMFormatDescription)
        /// Tracks mixed into one and saved in a new form.
        case mix([AVAssetTrack], form: [String: Any])
    }

    let asset: AVAsset
    /// How long the result will play, for showing progress.
    let length: CMTime
    var picture: Picture?
    var audio: Audio?
    /// Ten bits for each colour instead of eight, for pictures with a wide range of light.
    var deep = false
    /// Bring a wide range of light down to what a plain screen shows.
    var plain = false
    /// The title, date, place and so on to put in the new file.
    var details: [AVMetadataItem] = []

    private struct Line {
        let from: AVAssetReaderOutput
        let to: AVAssetWriterInput
        var done = false
    }

    private static let cannot = "This Mac cannot save that kind of file."

    /// Whether a file of this kind can hold a picture or sound stored this way, without saving it again.
    /// The writer is only asked a question: it makes no file at `place` until it is started.
    static func holds(_ type: AVFileType, _ format: CMFormatDescription, _ media: AVMediaType, at place: URL) -> Bool {
        guard let writer = try? AVAssetWriter(outputURL: place, fileType: type) else { return false }
        return writer.canAdd(AVAssetWriterInput(mediaType: media, outputSettings: nil, sourceFormatHint: format))
    }

    func save(to place: URL, as type: AVFileType, _ job: Job) throws {
        // The reader and writer keep working files of their own until they are let go, so they are let
        // go before this returns, leaving only the finished file, or nothing.
        try autoreleasepool {
            do {
                try work(to: place, as: type, job)
            } catch {
                try? FileManager.default.removeItem(at: place)
                throw error
            }
        }
    }

    private func work(to place: URL, as type: AVFileType, _ job: Job) throws {
        let reader: AVAssetReader, writer: AVAssetWriter
        do {
            reader = try AVAssetReader(asset: asset)
            writer = try AVAssetWriter(outputURL: place, fileType: type)
        } catch {
            throw Movie.problem(error, or: "The file could not be read.")
        }
        writer.metadata = details
        writer.shouldOptimizeForNetworkUse = true

        var lines: [Line] = []
        switch picture {
        case .copy(let track, let format, let turn)?:
            let to = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
            to.transform = turn
            lines.append(Line(from: AVAssetReaderTrackOutput(track: track, outputSettings: nil), to: to))
        case .track(let track, let turn, let form)?:
            guard writer.canApply(outputSettings: form, forMediaType: .video) else { throw Problem(Recode.cannot) }
            let to = AVAssetWriterInput(mediaType: .video, outputSettings: form)
            to.transform = turn
            // The reader hands the frames over at the new size, so the writer has nothing to stretch.
            var frames = self.frames
            frames[kCVPixelBufferWidthKey as String] = form[AVVideoWidthKey]
            frames[kCVPixelBufferHeightKey as String] = form[AVVideoHeightKey]
            lines.append(Line(from: AVAssetReaderTrackOutput(track: track, outputSettings: frames), to: to))
        case .drawn(let tracks, let stage, let form)?:
            guard writer.canApply(outputSettings: form, forMediaType: .video) else { throw Problem(Recode.cannot) }
            let from = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: frames)
            from.videoComposition = stage
            lines.append(Line(from: from, to: AVAssetWriterInput(mediaType: .video, outputSettings: form)))
        case nil:
            break
        }
        switch audio {
        case .copy(let track, let format)?:
            lines.append(Line(
                from: AVAssetReaderTrackOutput(track: track, outputSettings: nil),
                to: AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            ))
        case .mix(let tracks, let form)?:
            guard writer.canApply(outputSettings: form, forMediaType: .audio) else { throw Problem(Recode.cannot) }
            let from = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: Recode.samples(for: form))
            // Sound that has been sped up or slowed down keeps its pitch.
            from.audioTimePitchAlgorithm = .spectral
            lines.append(Line(from: from, to: AVAssetWriterInput(mediaType: .audio, outputSettings: form)))
        case nil:
            break
        }
        for line in lines {
            line.from.alwaysCopiesSampleData = false
            line.to.expectsMediaDataInRealTime = false
            guard reader.canAdd(line.from), writer.canAdd(line.to) else { throw Problem(Recode.cannot) }
            reader.add(line.from)
            writer.add(line.to)
        }
        guard !lines.isEmpty else { throw Problem(Recode.cannot) }

        do {
            guard reader.startReading() else { throw Movie.problem(reader.error, or: "The file could not be read.") }
            guard writer.startWriting() else { throw Movie.problem(writer.error, or: "The new file could not be made.") }
            writer.startSession(atSourceTime: .zero)

            // Picture and sound are woven together in the file, so the writer takes a little of one and
            // then wants the other. Each turn of this loop gives it whichever it is ready for.
            let whole = max(length.seconds, 0.001)
            var shown = 0.0
            while lines.contains(where: { !$0.done }) {
                try job.check()
                var moved = false
                for index in lines.indices where !lines[index].done && lines[index].to.isReadyForMoreMediaData {
                    moved = true
                    let reached: Double? = try autoreleasepool {
                        guard let piece = lines[index].from.copyNextSampleBuffer() else {
                            if reader.status == .failed {
                                throw Movie.problem(reader.error, or: "The file could not be read all the way through.")
                            }
                            lines[index].to.markAsFinished()
                            lines[index].done = true
                            return nil
                        }
                        guard lines[index].to.append(piece) else {
                            throw Movie.problem(writer.error, or: "The new file could not be saved.")
                        }
                        return CMSampleBufferGetPresentationTimeStamp(piece).seconds / whole
                    }
                    if index == 0, let reached, min(reached, 1) * 0.97 - shown >= 0.005 {
                        shown = min(reached, 1) * 0.97
                        job.progress(shown)
                    }
                }
                if !moved {
                    guard writer.status == .writing else {
                        throw Movie.problem(writer.error, or: "The new file could not be saved.")
                    }
                    usleep(2000)
                }
            }

            // Readers can hand over a little more than the file's own length, such as the padding at
            // the end of some kinds of sound. The result stops where it is meant to.
            writer.endSession(atSourceTime: length)
            let finished = DispatchSemaphore(value: 0)
            writer.finishWriting { finished.signal() }
            finished.wait()
            guard writer.status == .completed else {
                throw Movie.problem(writer.error, or: "The new file could not be saved.")
            }
        } catch {
            // Stopped or failed: leave nothing half-made behind.
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }

    /// The kind of frames to ask the reader for.
    private var frames: [String: Any] {
        var frames: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: deep
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ]
        if plain {
            frames[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }
        return frames
    }

    /// The plain samples to ask the reader for, so that they suit the form the sound is saved in.
    private static func samples(for form: [String: Any]) -> [String: Any] {
        if form[AVFormatIDKey] as? AudioFormatID == kAudioFormatLinearPCM { return form }
        return [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: form[AVSampleRateKey] ?? 44100,
            AVNumberOfChannelsKey: form[AVNumberOfChannelsKey] ?? 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
    }
}

/// Moves everything in a file into a new file of another kind, without saving the picture or the
/// sound again.
enum Rewrap {
    /// Whether a file of this kind can hold what is in `asset` as it is.
    static func can(_ asset: AVAsset, as type: AVFileType) -> Bool {
        (try? Wait.on {
            await AVAssetExportSession.compatibility(ofExportPreset: AVAssetExportPresetPassthrough, with: asset, outputFileType: type)
        }) ?? false
    }

    /// `details` are the title, date and so on to put in the new file; nil keeps those of `asset`.
    static func save(_ asset: AVAsset, to place: URL, as type: AVFileType, details: [AVMetadataItem]? = nil, _ job: Job) throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(type)
        else { throw Problem("This Mac cannot save that kind of file.") }
        session.outputURL = place
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        if let details { session.metadata = details }

        let finished = DispatchSemaphore(value: 0)
        session.exportAsynchronously { finished.signal() }
        repeat {
            job.progress(Double(session.progress) * 0.97)
            do {
                try job.check()
            } catch {
                session.cancelExport()
                finished.wait()
                try? FileManager.default.removeItem(at: place)
                throw error
            }
        } while finished.wait(timeout: .now() + 0.05) == .timedOut
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: place)
            throw Movie.problem(session.error, or: "The new file could not be saved.")
        }
    }
}

extension Recode {
    /// How hard to squeeze a video.
    enum Level: String {
        case high, balanced, small
    }

    /// The settings for saving pictures and sound in the usual forms.
    enum Form {
        /// A picture as H.264 or HEVC. The bitrate comes from the size of the picture and how many frames
        /// it shows each second: a fixed number of bits for every dot, fewer for HEVC, which needs fewer
        /// for the same look. Twice the frames needs about half as many bits again, not twice.
        static func picture(hevc: Bool, _ size: CGSize, rate: Double, level: Level, deep: Bool = false) -> [String: Any] {
            let each: Double
            switch level {
            case .high: each = 0.11
            case .balanced: each = 0.065
            case .small: each = 0.035
            }
            let frames = 30 * pow(min(max(rate, 1), 120) / 30, 0.6)
            let bits = max(150_000, size.width * size.height * frames * each * (hevc ? 0.6 : 1))
            var squeeze: [String: Any] = [AVVideoAverageBitRateKey: Int(bits), AVVideoExpectedSourceFrameRateKey: Int(rate.rounded())]
            if hevc {
                if deep { squeeze[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
            } else {
                squeeze[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            }
            return [
                AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: squeeze,
            ]
        }

        /// True when H.264 cannot hold a picture this large and HEVC has to be used.
        static func needsHEVC(_ size: CGSize) -> Bool {
            max(size.width, size.height) > 4096 || min(size.width, size.height) > 2304
        }

        /// Sound as AAC at `bits` each second. Sample rates AAC handles poorly are brought to 44,100, and
        /// more than two channels are mixed down to two.
        static func aac(rate: Double, channels: Int, bits: Int) -> [String: Any] {
            [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate >= 48000 ? 48000 : 44100,
                AVNumberOfChannelsKey: min(max(channels, 1), 2), AVEncoderBitRateKey: bits,
            ]
        }

        /// Sound as plain samples, the way a WAV holds them. Sound that was stored without loss with
        /// more than 16 bits keeps 24.
        static func wav(for sound: Soundtrack) -> [String: Any] {
            [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sound.rate, AVNumberOfChannelsKey: min(sound.channels, 2),
                AVLinearPCMBitDepthKey: sound.depth > 16 ? 24 : 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ]
        }
    }

    /// Lays clips out for drawing the right way up in a frame of one size, one after another.
    enum Stage {
        struct Scene {
            let track: AVAssetTrack
            /// When it is shown.
            let range: CMTimeRange
            let stored: CGSize
            let turn: CGAffineTransform
        }

        /// Each scene is fitted inside the frame, with black around it where its shape differs. `plain`
        /// brings a wide range of light down to what a plain screen shows.
        static func make(_ scenes: [Scene], size: CGSize, rate: Double, plain: Bool = false) -> AVVideoComposition {
            let stage = AVMutableVideoComposition()
            stage.renderSize = size
            stage.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((min(max(rate, 1), 120) * 1000).rounded()))
            if plain {
                stage.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
                stage.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
                stage.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            }
            stage.instructions = scenes.map { scene in
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: scene.track)
                layer.setTransform(Fitting.place(scene.stored, scene.turn, in: size), at: scene.range.start)
                let step = AVMutableVideoCompositionInstruction()
                step.timeRange = scene.range
                step.layerInstructions = [layer]
                return step
            }
            return stage
        }
    }
}
