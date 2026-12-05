import AVFoundation
import UniformTypeIdentifiers

/// Keeps the part of a sound file between two times and drops the rest, cut on the very sample. The
/// new file is the kind the old one was where this Mac can write that kind: WAV, AIFF, FLAC and M4A.
/// Anything else, such as MP3, becomes an M4A.
struct TrimAudio: EachFileTool {
    let info = ToolInfo(
        id: "trim-audio", name: "Trim Audio", summary: "Keep only the part of a sound file you want.",
        group: .media, symbol: "waveform.path",
        words: ["cut", "shorten", "clip", "snip", "start", "end", "fade", "ringtone", "song", "music", "sound", "mp3", "wav"]
    )
    let accepts: [UTType] = [.audio]
    let verb = "Trim"
    let doing = "Trimming"
    let options = [
        Option(
            key: "from", label: "From", kind: .text(prompt: "The start"), start: "",
            hint: "Times such as 0:05, 1:02.5 or 75. Leave one empty for the start or the end."
        ),
        Option(key: "to", label: "To", kind: .text(prompt: "The end"), start: ""),
        Option(
            key: "fade", label: "Fade in and out", kind: .toggle, start: "no",
            hint: "Half a second of fade at each cut, so the sound does not start or stop with a jolt."
        ),
    ]

    /// How long a fade lasts, in seconds, unless the sound that is kept is too short for it.
    static let fade = 0.5

    func make(_ input: URL, _ job: Job) throws -> Output {
        let wrong = "This is not a sound file that this Mac can open."
        let sound = try Soundtrack.open(input, unreadable: wrong, silent: wrong)
        let length = sound.range.duration.seconds
        guard let cut = try Clock.stretch(from: job.settings["from"], to: job.settings["to"], of: length, what: "sound") else {
            let place = job.place(like: input)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Nothing to trim")
        }
        let start = sound.range.start + Clock.time(cut.start)
        let end = cut.end >= length ? sound.range.end : sound.range.start + Clock.time(cut.end)
        var work = SoundCut(sound: sound, range: CMTimeRange(start: start, end: end))
        if job.settings.flag("fade") {
            // Only where the sound was cut: its own start and end are left as they were made.
            let each = min(TrimAudio.fade, work.range.duration.seconds / 4)
            work.fadeIn = cut.start > 0 ? each : 0
            work.fadeOut = cut.end < length ? each : 0
        }

        let ending = input.pathExtension.lowercased()
        let place: URL
        switch ending {
        case "wav", "wave":
            place = job.place(like: input)
            try work.save(to: place, as: kAudioFileWAVEType, job)
        case "aif", "aiff", "aifc":
            place = job.place(like: input, ending == "aifc" ? "aiff" : nil)
            try work.save(to: place, as: kAudioFileAIFFType, job)
        case "flac" where ConvertAudio.writesFLAC:
            place = job.place(like: input)
            try work.save(to: place, as: kAudioFileFLACType, job)
        case "mp3" where MP3File.available:
            place = job.place(like: input)
            try work.saveMP3(to: place, job)
        default:
            place = job.place(like: input, "m4a")
            try work.saveM4A(to: place, job)
        }
        return Output(source: input, file: place, note: "\(Clock.text(work.range.duration.seconds)) long")
    }
}


/// Reads a stretch of a sound and writes it out, a piece at a time, with a fade at either end if
/// asked. It holds exactly as many samples as the stretch is long.
struct SoundCut {
    let sound: Soundtrack
    /// The stretch to keep, in the file's own time.
    let range: CMTimeRange
    /// How long the sound takes to come up at the start and to die away at the end, in seconds.
    var fadeIn = 0.0, fadeOut = 0.0

    private static let unread = "The sound could not be read."
    private static let unsaved = "The sound file could not be saved."
    private static let cannot = "This Mac cannot save that kind of sound."

    /// The plain samples the stretch is read as: the channels side by side, each sample a whole number
    /// of 16 or 32 bits, or a fraction of 32.
    private struct Plain {
        let rate: Double
        let channels: Int
        let bits: Int
        let fraction: Bool

        var bytes: Int { bits / 8 * channels }

        var asked: [String: Any] {
            [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: bits,
                AVLinearPCMIsFloatKey: fraction, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ]
        }

        var layout: AudioStreamBasicDescription {
            AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: (fraction ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(bytes), mFramesPerPacket: 1, mBytesPerFrame: UInt32(bytes), mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: UInt32(bits), mReserved: 0
            )
        }
    }

    /// How many samples of `plain` the stretch holds, for each channel.
    private func count(_ plain: Plain) -> Int {
        max(Int((range.duration.seconds * plain.rate).rounded()), 1)
    }

    /// Reads the stretch a piece at a time and hands each piece on, faded: where its samples are, how
    /// many there are for each channel, and how many came before. Some kinds of sound come padded
    /// when read, so no more is handed on than the stretch is long.
    private func pour(_ plain: Plain, _ job: Job, into take: (UnsafeMutableRawPointer, Int, Int) throws -> Void) throws {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: sound.asset)
        } catch {
            throw Movie.problem(error, or: SoundCut.unread)
        }
        // The reader hands over copies of the samples, which are safe to change.
        let from = AVAssetReaderAudioMixOutput(audioTracks: [sound.track], audioSettings: plain.asked)
        guard reader.canAdd(from) else { throw Problem(SoundCut.unread) }
        reader.add(from)
        reader.timeRange = range
        guard reader.startReading() else { throw Movie.problem(reader.error, or: SoundCut.unread) }
        defer { reader.cancelReading() }

        let whole = count(plain)
        var done = 0, shown = 0.0
        while done < whole {
            try job.check()
            let more: Bool = try autoreleasepool {
                guard let piece = from.copyNextSampleBuffer() else { return false }
                let some = min(CMSampleBufferGetNumSamples(piece), whole - done)
                guard some > 0 else { return true }
                try piece.withAudioBufferList { list, _ in
                    guard let samples = list[0].mData, Int(list[0].mDataByteSize) >= some * plain.bytes else { throw Problem(SoundCut.unread) }
                    fade(samples, some, after: done, of: whole, plain)
                    try take(samples, some, done)
                }
                done += some
                return true
            }
            guard more else { break }
            let reached = Double(done) / Double(whole) * 0.97
            if reached - shown >= 0.005 {
                shown = reached
                job.progress(reached)
            }
        }
        if reader.status == .failed {
            throw Movie.problem(reader.error, or: "The sound could not be read all the way through.")
        }
    }

    /// Turns a piece of the stretch down where it falls in a fade: evenly up from nothing at the
    /// start, evenly down to nothing at the end.
    private func fade(_ samples: UnsafeMutableRawPointer, _ some: Int, after done: Int, of whole: Int, _ plain: Plain) {
        let rise = Int(fadeIn * plain.rate), fall = Int(fadeOut * plain.rate)
        guard done < rise || done + some > whole - fall else { return }
        for index in 0..<some {
            let at = done + index
            var level = 1.0
            if at < rise { level = Double(at) / Double(rise) }
            if at >= whole - fall { level *= Double(whole - 1 - at) / Double(fall) }
            guard level < 1 else { continue }
            for channel in 0..<plain.channels {
                let place = (index * plain.channels + channel) * plain.bits / 8
                if plain.fraction {
                    samples.storeBytes(of: samples.load(fromByteOffset: place, as: Float.self) * Float(level), toByteOffset: place, as: Float.self)
                } else if plain.bits == 32 {
                    let quieter = Int32((Double(samples.load(fromByteOffset: place, as: Int32.self)) * level).rounded())
                    samples.storeBytes(of: quieter, toByteOffset: place, as: Int32.self)
                } else {
                    let quieter = Int16((Double(samples.load(fromByteOffset: place, as: Int16.self)) * level).rounded())
                    samples.storeBytes(of: quieter, toByteOffset: place, as: Int16.self)
                }
            }
        }
    }

    /// Saves it as an MP3, with LAME. Given no bitrate, it keeps about as many bits for each second as
    /// the sound had. The title, artist, cover and so on are kept.
    func saveMP3(to place: URL, kbps: Int? = nil, _ job: Job) throws {
        let plain = Plain(rate: sound.rate, channels: min(sound.channels, 2), bits: 16, fraction: false)
        var each = kbps ?? 192
        if kbps == nil, let had = (try? Wait.on { try await sound.track.load(.estimatedDataRate) }).map({ Double($0) }), had > 0 {
            each = MP3File.rates.min { abs(Double($0 * 1000) - had) < abs(Double($1 * 1000) - had) } ?? 192
        }
        let asset = sound.asset
        let details = (try? Wait.on { await SongDetails.read(asset) }) ?? SongDetails()
        let file = try MP3File(at: place, rate: plain.rate, channels: plain.channels, kbps: each, opening: details.tag)
        do {
            try pour(plain, job) { samples, some, _ in try file.add(samples, frames: some) }
            try file.finish()
        } catch {
            file.abandon()
            throw Movie.problem(error, or: SoundCut.unsaved)
        }
    }

    /// Saves it as an M4A. Sound that was stored without loss stays so (Apple Lossless). Anything else
    /// is saved as AAC, with about as many bits for each second as it had. The title, artist and so
    /// on are kept.
    func saveM4A(to place: URL, _ job: Job) throws {
        let form: [String: Any], plain: Plain
        if sound.depth > 0 {
            let deep = sound.depth > 16
            plain = Plain(rate: sound.rate, channels: min(sound.channels, 2), bits: deep ? 32 : 16, fraction: false)
            form = [
                AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: plain.rate, AVNumberOfChannelsKey: plain.channels,
                AVEncoderBitDepthHintKey: deep ? 24 : 16,
            ]
        } else {
            let had = (try? Wait.on { try await sound.track.load(.estimatedDataRate) }).map { Double($0) } ?? 0
            // The nearest of the usual rates to the one it had. A file's own figure runs a little over
            // the rate it was made at, so the next rate up would add bits that hold nothing.
            let each = had > 0 ? [96, 128, 192, 256].min { abs(Double($0 * 1000) - had) < abs(Double($1 * 1000) - had) }! : 192
            form = Recode.Form.aac(rate: sound.rate, channels: sound.channels, bits: each * 1000)
            plain = Plain(
                rate: form[AVSampleRateKey] as? Double ?? Double(form[AVSampleRateKey] as? Int ?? 44100),
                channels: form[AVNumberOfChannelsKey] as? Int ?? 2, bits: 32, fraction: true
            )
        }
        var layout = plain.layout
        var described: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &layout, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &described
        )
        guard let described else { throw Problem(SoundCut.cannot) }
        let details = SongDetails.forM4A(sound.asset)
        let ticks = CMTimeScale(plain.rate.rounded())

        // The writer keeps working files of its own until it is let go, so it is let go before this
        // returns, leaving only the finished file, or nothing.
        try autoreleasepool {
            let writer: AVAssetWriter
            do {
                writer = try AVAssetWriter(outputURL: place, fileType: .m4a)
            } catch {
                throw Movie.problem(error, or: SoundCut.unsaved)
            }
            guard writer.canApply(outputSettings: form, forMediaType: .audio) else { throw Problem(SoundCut.cannot) }
            let to = AVAssetWriterInput(mediaType: .audio, outputSettings: form)
            to.expectsMediaDataInRealTime = false
            guard writer.canAdd(to) else { throw Problem(SoundCut.cannot) }
            writer.add(to)
            writer.metadata = details
            do {
                guard writer.startWriting() else { throw Movie.problem(writer.error, or: SoundCut.unsaved) }
                writer.startSession(atSourceTime: .zero)
                try pour(plain, job) { samples, some, done in
                    while !to.isReadyForMoreMediaData {
                        try job.check()
                        guard writer.status == .writing else { throw Movie.problem(writer.error, or: SoundCut.unsaved) }
                        usleep(2000)
                    }
                    // Each piece is handed to the writer as a copy, timed by how many samples came before.
                    let size = some * plain.bytes
                    var block: CMBlockBuffer?, piece: CMSampleBuffer?
                    guard CMBlockBufferCreateWithMemoryBlock(
                        allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: size, blockAllocator: kCFAllocatorDefault,
                        customBlockSource: nil, offsetToData: 0, dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
                    ) == noErr, let block, CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) == noErr,
                        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: described, sampleCount: some,
                            presentationTimeStamp: CMTime(value: CMTimeValue(done), timescale: ticks), packetDescriptions: nil, sampleBufferOut: &piece
                        ) == noErr, let piece
                    else { throw Problem(SoundCut.unsaved) }
                    guard to.append(piece) else { throw Movie.problem(writer.error, or: SoundCut.unsaved) }
                }
                to.markAsFinished()
                writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count(plain)), timescale: ticks))
                let finished = DispatchSemaphore(value: 0)
                writer.finishWriting { finished.signal() }
                finished.wait()
                guard writer.status == .completed else { throw Movie.problem(writer.error, or: SoundCut.unsaved) }
            } catch {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: place)
                throw Movie.problem(error, or: SoundCut.unsaved)
            }
        }
    }

    /// Saves it as a WAV, an AIFF or a FLAC, through the system's sound file writer, as Convert Audio
    /// does. Sound stored without loss in more than 16 bits keeps 24.
    func save(to place: URL, as kind: AudioFileTypeID, _ job: Job) throws {
        let deep = sound.depth > 16
        let plain = Plain(rate: sound.rate, channels: min(sound.channels, 2), bits: deep ? 32 : 16, fraction: false)
        var given = plain.layout
        // What goes into the file.
        var stored = AudioStreamBasicDescription()
        stored.mSampleRate = plain.rate
        stored.mChannelsPerFrame = UInt32(plain.channels)
        if kind == kAudioFileFLACType {
            stored.mFormatID = kAudioFormatFLAC
            stored.mFormatFlags = deep ? kAppleLosslessFormatFlag_24BitSourceData : kAppleLosslessFormatFlag_16BitSourceData
        } else {
            stored.mFormatID = kAudioFormatLinearPCM
            stored.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
                | (kind == kAudioFileAIFFType ? kAudioFormatFlagIsBigEndian : 0)
            stored.mBitsPerChannel = deep ? 24 : 16
            stored.mBytesPerFrame = stored.mBitsPerChannel / 8 * stored.mChannelsPerFrame
            stored.mBytesPerPacket = stored.mBytesPerFrame
            stored.mFramesPerPacket = 1
        }

        var made: ExtAudioFileRef?
        guard ExtAudioFileCreateWithURL(place as CFURL, kind, &stored, nil, AudioFileFlags.eraseFile.rawValue, &made) == noErr,
              let file = made
        else {
            try? FileManager.default.removeItem(at: place)
            throw Problem(SoundCut.cannot)
        }
        do {
            // The new file is closed on the way out, whatever happens.
            defer { ExtAudioFileDispose(file) }
            guard ExtAudioFileSetProperty(
                file, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &given
            ) == noErr else { throw Problem(SoundCut.cannot) }
            try pour(plain, job) { samples, some, _ in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: UInt32(plain.channels), mDataByteSize: UInt32(some * plain.bytes), mData: samples)
                )
                guard ExtAudioFileWrite(file, UInt32(some), &list) == noErr else { throw Problem(SoundCut.unsaved) }
            }
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw Movie.problem(error, or: SoundCut.unsaved)
        }
    }
}
