import AVFoundation
import UniformTypeIdentifiers

/// Saves sound files as another kind of sound file.
struct ConvertAudio: EachFileTool {
    let info = ToolInfo(
        id: "convert-audio", name: "Convert Audio", summary: "Save sound files as MP3, M4A, WAV, AIFF or FLAC.",
        group: .media, symbol: "waveform", words: ["sound", "music", "song", "mp3", "aac", "m4a", "wav", "aiff", "flac", "format"]
    )
    let accepts: [UTType] = [.audio]
    let verb = "Convert"
    let doing = "Converting"

    /// Whether this Mac has what it takes to write FLAC. Asked of the system, not assumed.
    static let writesFLAC: Bool = {
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(kAudioFormatProperty_EncodeFormatIDs, 0, nil, &size) == noErr, size > 0 else { return false }
        var kinds = [AudioFormatID](repeating: 0, count: Int(size) / MemoryLayout<AudioFormatID>.size)
        guard AudioFormatGetProperty(kAudioFormatProperty_EncodeFormatIDs, 0, nil, &size, &kinds) == noErr else { return false }
        return kinds.contains(kAudioFormatFLAC)
    }()

    var options: [Option] {
        var kinds = [("m4a", "M4A"), ("wav", "WAV"), ("aiff", "AIFF")]
        // MP3 is written by LAME, which comes inside the app. A copy built without it leaves MP3 out.
        if MP3File.available { kinds.insert(("mp3", "MP3"), at: 0) }
        if ConvertAudio.writesFLAC { kinds.append(("flac", "FLAC")) }
        return [
            Option(
                key: "format", label: "Save as", kind: .pick(kinds), start: "m4a",
                hint: MP3File.available ? nil : "MP3 can be read, but this copy cannot write it."
            ),
            Option(
                key: "bitrate", label: "Bitrate",
                kind: .pick([("96", "96 kbps"), ("128", "128 kbps"), ("192", "192 kbps"), ("256", "256 kbps"), ("320", "320 kbps")]), start: "192",
                when: { $0["format"] == "m4a" || $0["format"] == "mp3" }
            ),
        ]
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let wrong = "This is not a sound file that this Mac can open."
        let sound = try Soundtrack.open(input, unreadable: wrong, silent: wrong)
        let ending = ["wav", "aiff", "flac", "mp3"].contains(job.settings["format"]) ? job.settings["format"] : "m4a"
        let place = job.place(like: input, ending)
        let bits = [96, 128, 192, 256, 320].contains(job.settings.whole("bitrate")) ? job.settings.whole("bitrate") : 192
        switch ending {
        case "mp3":
            guard MP3File.available else { throw Problem("This copy of \(Look.name) cannot save MP3.") }
            try SoundCut(sound: sound, range: sound.range).saveMP3(to: place, kbps: bits, job)
        case "wav":
            try write(sound, to: place, as: kAudioFileWAVEType, job)
        case "aiff":
            try write(sound, to: place, as: kAudioFileAIFFType, job)
        case "flac":
            guard ConvertAudio.writesFLAC else { throw Problem("This Mac cannot save FLAC.") }
            try write(sound, to: place, as: kAudioFileFLACType, job)
        default:
            var work = Recode(asset: sound.asset, length: sound.range.end)
            work.audio = .mix([sound.track], form: Recode.Form.aac(rate: sound.rate, channels: sound.channels, bits: bits * 1000))
            work.details = (try? Wait.on { try await sound.asset.load(.metadata) }) ?? []
            try work.save(to: place, as: .m4a, job)
        }
        return Output(source: input, file: place)
    }

    /// M4A is written by the movie writer. That writer does not know FLAC, and writes AIFF in a newer
    /// form that older players refuse, so the other kinds are read here a piece at a time and handed
    /// to the system's sound file writer. Sound stored without loss in more than 16 bits keeps 24.
    private func write(_ sound: Soundtrack, to place: URL, as kind: AudioFileTypeID, _ job: Job) throws {
        let deep = sound.depth > 16, channels = UInt32(min(sound.channels, 2))
        // What the reader hands over: whole numbers of 16 or 32 bits, the channels side by side.
        let width: UInt32 = deep ? 4 : 2
        var given = AudioStreamBasicDescription(
            mSampleRate: sound.rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: width * channels,
            mFramesPerPacket: 1, mBytesPerFrame: width * channels, mChannelsPerFrame: channels, mBitsPerChannel: width * 8, mReserved: 0
        )
        // What goes into the file.
        var stored = AudioStreamBasicDescription()
        stored.mSampleRate = sound.rate
        stored.mChannelsPerFrame = channels
        if kind == kAudioFileFLACType {
            stored.mFormatID = kAudioFormatFLAC
            stored.mFormatFlags = deep ? kAppleLosslessFormatFlag_24BitSourceData : kAppleLosslessFormatFlag_16BitSourceData
        } else {
            stored.mFormatID = kAudioFormatLinearPCM
            stored.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
                | (kind == kAudioFileAIFFType ? kAudioFormatFlagIsBigEndian : 0)
            stored.mBitsPerChannel = deep ? 24 : 16
            stored.mBytesPerFrame = stored.mBitsPerChannel / 8 * channels
            stored.mBytesPerPacket = stored.mBytesPerFrame
            stored.mFramesPerPacket = 1
        }

        var made: ExtAudioFileRef?
        guard ExtAudioFileCreateWithURL(place as CFURL, kind, &stored, nil, AudioFileFlags.eraseFile.rawValue, &made) == noErr,
              let file = made
        else {
            try? FileManager.default.removeItem(at: place)
            throw Problem("This Mac cannot save that kind of sound.")
        }
        do {
            // The new file is closed on the way out, whatever happens.
            defer { ExtAudioFileDispose(file) }
            guard ExtAudioFileSetProperty(
                file, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &given
            ) == noErr else { throw Problem("This Mac cannot save that kind of sound.") }

            let reader = try AVAssetReader(asset: sound.asset)
            let from = AVAssetReaderAudioMixOutput(audioTracks: [sound.track], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sound.rate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: width * 8, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            from.alwaysCopiesSampleData = false
            guard reader.canAdd(from) else { throw Problem("The sound could not be read.") }
            reader.add(from)
            guard reader.startReading() else { throw Movie.problem(reader.error, or: "The sound could not be read.") }
            defer { reader.cancelReading() }

            // Some kinds of sound come padded at the end when read. No more is written than the file
            // is long.
            let whole = max(Int((sound.range.duration.seconds * sound.rate).rounded()), 1)
            var left = whole, shown = 0.0
            while left > 0 {
                try job.check()
                let more: Bool = try autoreleasepool {
                    guard let piece = from.copyNextSampleBuffer() else { return false }
                    let count = min(CMSampleBufferGetNumSamples(piece), left)
                    guard count > 0 else { return true }
                    let wrote = try piece.withAudioBufferList { list, _ -> OSStatus in
                        list[0].mDataByteSize = UInt32(count) * width * channels
                        return ExtAudioFileWrite(file, UInt32(count), list.unsafePointer)
                    }
                    guard wrote == noErr else { throw Problem("The sound file could not be saved.") }
                    left -= count
                    return true
                }
                guard more else { break }
                let reached = Double(whole - left) / Double(whole) * 0.97
                if reached - shown >= 0.005 {
                    shown = reached
                    job.progress(reached)
                }
            }
            if reader.status == .failed {
                throw Movie.problem(reader.error, or: "The sound could not be read all the way through.")
            }
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw Movie.problem(error, or: "The sound file could not be saved.")
        }
    }
}
