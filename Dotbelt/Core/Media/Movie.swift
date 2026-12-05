import AVFoundation

/// The sound in a file, with what the tools need to know about it.
struct Soundtrack {
    let asset: AVAsset
    let track: AVAssetTrack
    let format: CMFormatDescription
    /// How it is stored, such as AAC or plain samples.
    let kind: AudioFormatID
    /// The stretch of time it covers.
    let range: CMTimeRange
    /// Samples each second.
    let rate: Double
    let channels: Int
    /// Bits in each sample when it is stored without loss, otherwise 0.
    let depth: Int

    /// True when it can sit in an M4A or MP4 file as it is.
    var isAAC: Bool {
        [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD,
         kAudioFormatMPEG4AAC_ELD].contains(kind)
    }

    /// The first sound track in `asset`, if it has one.
    static func find(in asset: AVAsset) async throws -> Soundtrack? {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let format = try await track.load(.formatDescriptions).first,
              let layout = format.audioStreamBasicDescription
        else { return nil }
        var depth = 0
        if layout.mFormatID == kAudioFormatLinearPCM {
            depth = Int(layout.mBitsPerChannel)
        } else if layout.mFormatID == kAudioFormatAppleLossless || layout.mFormatID == kAudioFormatFLAC {
            // Lossless kinds say how deep their samples are with a number from 1 to 4.
            depth = [1: 16, 2: 20, 3: 24, 4: 32][Int(layout.mFormatFlags)] ?? 16
        }
        return Soundtrack(
            asset: asset, track: track, format: format, kind: layout.mFormatID, range: try await track.load(.timeRange),
            rate: layout.mSampleRate > 0 ? layout.mSampleRate : 44100, channels: max(Int(layout.mChannelsPerFrame), 1),
            depth: depth
        )
    }

    /// Opens the sound in a file. `unreadable` is what to say when the file cannot be opened at all, and
    /// `silent` when it opens but holds no sound.
    static func open(_ url: URL, unreadable: String, silent: String) throws -> Soundtrack {
        let asset = AVURLAsset(url: url)
        let found: Soundtrack?
        do {
            found = try Wait.on {
                if try await asset.load(.hasProtectedContent) { throw Problem(Movie.locked) }
                let sound = try await Soundtrack.find(in: asset)
                if sound == nil, try await asset.load(.tracks).isEmpty { throw Problem(unreadable) }
                return sound
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem(unreadable)
        }
        guard let found, found.range.duration.seconds > 0 else { throw Problem(silent) }
        return found
    }
}

/// A video file opened for work, with what the tools need to know about its picture.
struct Movie {
    static let unreadable = "This is not a video that this Mac can open."
    static let locked = "This file is copy-protected, so it cannot be changed."

    let asset: AVURLAsset
    let picture: AVAssetTrack
    let format: CMFormatDescription
    let sound: Soundtrack?
    /// How long the whole file plays.
    let length: CMTime
    /// The stretch of time the picture covers.
    let range: CMTimeRange
    /// The size of the picture as stored, before the file's turn is applied.
    let stored: CGSize
    /// The turn the file asks for when it is shown. Phones store a video held upright as one on its side.
    let turn: CGAffineTransform
    /// Frames each second.
    let rate: Double
    /// The title, date, place and so on kept in the file.
    let details: [AVMetadataItem]

    /// The size of the picture as it is shown.
    var shown: CGSize { Fitting.shown(stored, turn) }

    /// How the picture is stored, such as "avc1" for H.264.
    var kind: CMFormatDescription.MediaSubType { format.mediaSubType }

    var isH264: Bool { kind == .h264 }
    var isHEVC: Bool { kind == .hevc || kind.rawValue == 0x6865_7631 /* hev1 */ }

    /// True for pictures with a wider range of light than a plain screen shows (HDR).
    var isBright: Bool {
        guard let curve = format.extensions[.transferFunction]?.propertyListRepresentation as? String else { return false }
        return curve == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
            || curve == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    static func open(_ url: URL) throws -> Movie {
        let asset = AVURLAsset(url: url)
        do {
            return try Wait.on {
                if try await asset.load(.hasProtectedContent) { throw Problem(locked) }
                guard let picture = try await asset.loadTracks(withMediaType: .video).first,
                      let format = try await picture.load(.formatDescriptions).first
                else { throw Problem(unreadable) }
                let (stored, turn, rate, range) = try await picture.load(.naturalSize, .preferredTransform, .nominalFrameRate, .timeRange)
                guard stored.width >= 2, stored.height >= 2, range.duration.seconds > 0 else { throw Problem(unreadable) }
                return Movie(
                    asset: asset, picture: picture, format: format, sound: try await Soundtrack.find(in: asset),
                    length: max(try await asset.load(.duration), range.end), range: range,
                    stored: stored, turn: turn, rate: rate > 0 ? Double(rate) : 30,
                    details: (try? await asset.load(.metadata)) ?? []
                )
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem(unreadable)
        }
    }

    /// What went wrong while reading or writing, in plain words.
    static func problem(_ error: Error?, or fallback: String) -> Error {
        if let error, error is Stopped || error is Problem { return error }
        switch (error as? AVError)?.code {
        case .diskFull?: return Problem("There is not enough room on the disk.")
        case .contentIsProtected?: return Problem(locked)
        case .decoderNotFound?, .decodeFailed?, .fileFormatNotRecognized?, .failedToParse?:
            return Problem("This Mac cannot read the kind of video or sound in this file.")
        default: return Problem(fallback)
        }
    }
}

/// The sizes video pictures are saved and shown at, and where they sit in a frame.
enum Fitting {
    /// The size a stored picture is shown at once it has been turned.
    static func shown(_ stored: CGSize, _ turn: CGAffineTransform) -> CGSize {
        let box = CGRect(origin: .zero, size: stored).applying(turn)
        return CGSize(width: box.width.rounded(), height: box.height.rounded())
    }

    /// `size` with whole, even sides, as video needs.
    static func even(_ size: CGSize) -> CGSize {
        CGSize(width: max(2, (size.width / 2).rounded() * 2), height: max(2, (size.height / 2).rounded() * 2))
    }

    /// `size` made no larger than `limit` on its shorter side, never enlarged. 0 means no limit.
    static func fit(_ size: CGSize, short limit: Int) -> CGSize {
        let short = min(size.width, size.height)
        guard limit > 0, short > CGFloat(limit) else { return even(size) }
        let scale = CGFloat(limit) / short
        return even(CGSize(width: size.width * scale, height: size.height * scale))
    }

    /// How to draw a stored picture the right way up inside a frame: turned as its file asks, as large as
    /// fits, in the middle.
    static func place(_ stored: CGSize, _ turn: CGAffineTransform, in frame: CGSize) -> CGAffineTransform {
        let box = CGRect(origin: .zero, size: stored).applying(turn)
        let scale = min(frame.width / box.width, frame.height / box.height)
        return turn
            .concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(
                translationX: (frame.width - box.width * scale) / 2, y: (frame.height - box.height * scale) / 2
            ))
    }
}
