import AVFoundation
import UniformTypeIdentifiers

/// Says what is inside video and sound files: the kind of file, how long it plays, and how every
/// picture and sound in it is stored. Nothing is made; the answer is text to copy.
struct MediaInfo: EachFileTool {
    let info = ToolInfo(
        id: "media-info", name: "Media Info", summary: "See what is inside a video or sound file.",
        group: .media, symbol: "info.square.fill",
        words: [
            "codec", "bitrate", "resolution", "size", "frame rate", "fps", "duration", "length", "details", "metadata", "properties",
            "inspect", "hdr", "h264", "hevc", "prores", "sample rate", "channels", "tracks",
        ]
    )
    let accepts: [UTType] = [.movie, .audio]
    let verb = "Read"
    let saves = false
    let doing = "Reading"
    let options = [
        Option(
            key: "as", label: "Show as", kind: .pick([("text", "Text"), ("json", "JSON")]), start: "text",
            hint: "Nothing is saved. Copy the answer from the list."
        ),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let facts = try MediaInfo.read(input)
        let text = job.settings["as"] == "json" ? MediaInfo.json(facts) : MediaInfo.text(facts)
        return Output(source: input, note: MediaInfo.brief(facts), text: text)
    }

    static let unreadable = "This is not a video or sound file that this Mac can open."

    // MARK: What is found

    /// Everything worth knowing about one file.
    struct Facts: Codable, Equatable {
        struct File: Codable, Equatable {
            var name: String
            /// The kind of file, such as "MPEG-4 movie (MP4)".
            var kind: String
            var seconds: Double
            var bytes: Int64
            /// Every bit in the file, shared out over its length.
            var bitsPerSecond: Int
            /// When the file says it was made.
            var made: Date?
            /// The title, artist and so on kept in the file, each under a plain name.
            var details: [String: String] = [:]
        }

        struct Picture: Codable, Equatable {
            /// In plain words, such as "H.264" or "ProRes 422 HQ".
            var codec: String
            /// Such as "High, level 4.1", where the file says.
            var profile: String?
            /// The size as stored, in dots.
            var width: Int, height: Int
            /// The size as shown, once the file's turn and its stretch are applied.
            var shownWidth: Int, shownHeight: Int
            /// "No", or which way the file asks to be turned when shown.
            var turned: String
            var framesPerSecond: Double
            var bitsPerSecond: Int
            /// Such as "Standard (Rec. 709)" or "HDR (HLG)".
            var colour: String
            var hdr: Bool
            /// Bits for each colour of each dot, where it can be told.
            var bitDepth: Int?
        }

        struct Sound: Codable, Equatable {
            var codec: String
            /// Samples each second.
            var sampleRate: Int
            var channels: Int
            var bitsPerSecond: Int
            /// Bits in each sample, for sound stored without loss.
            var bitDepth: Int?
            /// The language's code as the file gives it, such as "en" or "fra". Nil when it does not say.
            var language: String?
        }

        /// A track that is neither picture nor sound.
        struct Other: Codable, Equatable {
            /// Such as "Subtitles" or "Timecode".
            var kind: String
            /// The four letters the file names its form by, such as "tx3g".
            var form: String
            var language: String?
        }

        var file: File
        var pictures: [Picture] = []
        var sounds: [Sound] = []
        var others: [Other] = []
    }

    // MARK: Reading

    /// Opens a file and gathers what it holds. Only the file's own notes are read: nothing is decoded.
    static func read(_ url: URL) throws -> Facts {
        let asset = AVURLAsset(url: url)
        do {
            return try Wait.on {
                let tracks = try await asset.load(.tracks)
                guard !tracks.isEmpty else { throw Problem(unreadable) }
                let length = try await asset.load(.duration).seconds
                let seconds = length.isFinite ? max(length, 0) : 0
                var facts = Facts(file: Facts.File(
                    name: url.lastPathComponent, kind: "", seconds: seconds, bytes: url.bytes,
                    bitsPerSecond: seconds > 0 ? Int((Double(url.bytes) * 8 / seconds).rounded()) : 0
                ))
                if let date = try? await asset.load(.creationDate) { facts.file.made = try? await date.load(.dateValue) }
                facts.file.details = await details(try await asset.load(.metadata))

                for track in tracks {
                    guard let format = try await track.load(.formatDescriptions).first else { continue }
                    let (range, rate, tongue, tag) = try await track.load(.timeRange, .estimatedDataRate, .languageCode, .extendedLanguageTag)
                    var bits = Double(rate)
                    if bits <= 0, range.duration.seconds > 0 {
                        bits = Double(try await track.load(.totalSampleDataLength)) * 8 / range.duration.seconds
                    }
                    let language = [tag, tongue].compactMap { $0 }.first { !$0.isEmpty && $0 != "und" }
                    switch track.mediaType {
                    case .video:
                        let (natural, turn, frames) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
                        facts.pictures.append(picture(format, natural: natural, turn: turn, frames: Double(frames), bits: bits))
                    case .audio:
                        guard var sound = sound(format) else { continue }
                        if bits > 0 { sound.bitsPerSecond = Int(bits.rounded()) }
                        sound.language = language
                        facts.sounds.append(sound)
                    default:
                        facts.others.append(Facts.Other(kind: kind(of: track.mediaType), form: letters(format.mediaSubType.rawValue), language: language))
                    }
                }
                facts.file.kind = kind(of: url, moving: !facts.pictures.isEmpty)
                return facts
            }
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem(unreadable)
        }
    }

    /// The title, artist and so on, under plain names, for the notes most files carry.
    private static func details(_ items: [AVMetadataItem]) async -> [String: String] {
        let names: [(AVMetadataKey, String)] = [
            (.commonKeyTitle, "title"), (.commonKeyArtist, "artist"), (.commonKeyAlbumName, "album"), (.commonKeyAuthor, "author"),
            (.commonKeyCreator, "creator"), (.commonKeyDescription, "description"), (.commonKeyCopyrights, "copyright"),
            (.commonKeyType, "genre"), (.commonKeyMake, "make"), (.commonKeyModel, "model"), (.commonKeySoftware, "software"),
            (.commonKeyLocation, "place"),
        ]
        var found: [String: String] = [:]
        for item in items {
            guard let key = item.commonKey, let name = names.first(where: { $0.0 == key })?.1, found[name] == nil,
                  let value = try? await item.load(.stringValue)
            else { continue }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { found[name] = text }
        }
        return found
    }

    /// The order the details are listed in, and what each is called.
    private static let labels: [(String, String)] = [
        ("title", "Title"), ("artist", "Artist"), ("album", "Album"), ("author", "Author"), ("creator", "Creator"), ("genre", "Genre"),
        ("description", "About"), ("copyright", "Copyright"), ("make", "Make"), ("model", "Model"), ("software", "Made with"),
        ("place", "Place"),
    ]

    /// Four letters a file names something by, as text.
    static func letters(_ code: UInt32) -> String {
        let bytes = [UInt8(code >> 24), UInt8((code >> 16) & 255), UInt8((code >> 8) & 255), UInt8(code & 255)]
        return (String(bytes: bytes, encoding: .ascii) ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// The pieces a file adds to a picture's notes to say how it is squeezed, such as "avcC".
    private static func atoms(_ format: CMFormatDescription) -> [String: Data] {
        (format.extensions[.sampleDescriptionExtensionAtoms]?.propertyListRepresentation as? [String: Any])?
            .compactMapValues { $0 as? Data } ?? [:]
    }

    private static func picture(_ format: CMFormatDescription, natural: CGSize, turn: CGAffineTransform, frames: Double, bits: Double) -> Facts.Picture {
        let stored = format.dimensions, shown = Fitting.shown(natural, turn)
        let atoms = atoms(format), code = letters(format.mediaSubType.rawValue)
        let named = codec(code, atoms)
        let colour = colour(format, dolby: atoms["dvcC"] != nil || atoms["dvvC"] != nil || code.hasPrefix("dvh"))
        return Facts.Picture(
            codec: named.name, profile: named.profile, width: Int(stored.width), height: Int(stored.height),
            shownWidth: Int(shown.width), shownHeight: Int(shown.height), turned: turned(turn),
            framesPerSecond: (frames * 1000).rounded() / 1000, bitsPerSecond: Int(bits.rounded()), colour: colour.name, hdr: colour.hdr,
            // What the codec itself says comes first: a file's own note of it is often the room the
            // samples are unpacked into, which is more.
            bitDepth: named.depth ?? (format.extensions[.bitsPerComponent]?.propertyListRepresentation as? Int)
        )
    }

    /// A picture's codec in plain words, its profile where the file says, and how many bits each
    /// colour has where that follows from the two.
    static func codec(_ code: String, _ atoms: [String: Data] = [:]) -> (name: String, profile: String?, depth: Int?) {
        switch code {
        case "avc1", "avc3":
            // The second byte of these notes is the profile, and the fourth the level times ten.
            guard let notes = atoms["avcC"], notes.count >= 4 else { return ("H.264", nil, nil) }
            let profiles: [UInt8: String] = [
                66: "Baseline", 77: "Main", 88: "Extended", 100: "High", 110: "High 10", 122: "High 4:2:2", 244: "High 4:4:4",
            ]
            let profile = profiles[notes[notes.startIndex + 1]], level = Double(notes[notes.startIndex + 3]) / 10
            let deep = [110, 122, 244].contains(notes[notes.startIndex + 1])
            return ("H.264", [profile, "level \(number(level))"].compactMap { $0 }.joined(separator: ", "), deep ? nil : 8)
        case "hvc1", "hev1", "dvh1", "dvhe":
            // Here the profile is the low five bits of the second byte, the level times thirty is the
            // thirteenth, and the eighteenth says how many bits over eight each colour has.
            guard let notes = atoms["hvcC"], notes.count >= 18 else { return ("HEVC", nil, nil) }
            let profiles: [UInt8: String] = [1: "Main", 2: "Main 10", 3: "Main Still Picture", 4: "Range Extensions"]
            let profile = profiles[notes[notes.startIndex + 1] & 31], level = Double(notes[notes.startIndex + 12]) / 30
            return ("HEVC", [profile, "level \(number(level))"].compactMap { $0 }.joined(separator: ", "), 8 + Int(notes[notes.startIndex + 17] & 7))
        default:
            break
        }
        let plain: [String: (String, Int?)] = [
            "apch": ("ProRes 422 HQ", 10), "apcn": ("ProRes 422", 10), "apcs": ("ProRes 422 LT", 10), "apco": ("ProRes 422 Proxy", 10),
            "ap4h": ("ProRes 4444", 12), "ap4x": ("ProRes 4444 XQ", 12), "aprn": ("ProRes RAW", 12), "aprh": ("ProRes RAW HQ", 12),
            "av01": ("AV1", nil), "vp09": ("VP9", nil), "vp08": ("VP8", 8), "mp4v": ("MPEG-4 Video", 8), "jpeg": ("Motion JPEG", 8),
            "mjpa": ("Motion JPEG", 8), "mjpb": ("Motion JPEG", 8), "png": ("PNG", nil), "s263": ("H.263", 8), "h263": ("H.263", 8),
            "mp2v": ("MPEG-2 Video", 8), "mp1v": ("MPEG-1 Video", 8), "icod": ("Apple Intermediate Codec", 8), "rle": ("Animation", nil),
            "dvc": ("DV", 8), "dvcp": ("DV", 8), "dv5n": ("DVCPRO50", 8), "dv5p": ("DVCPRO50", 8), "2vuy": ("Uncompressed", 8),
            "v210": ("Uncompressed", 10),
        ]
        if let known = plain[code] { return (known.0, nil, known.1) }
        return (code.isEmpty ? "Not known" : "\"\(code)\"", nil, nil)
    }

    /// Which way a file asks for its picture to be turned when it is shown.
    static func turned(_ turn: CGAffineTransform) -> String {
        // Video counts down the picture, so a turn to the right is a positive angle. A mirrored
        // picture is read as turned first and then mirrored from side to side.
        let flipped = turn.a * turn.d - turn.b * turn.c < 0
        let quarter = Int((atan2(turn.b, flipped ? -turn.a : turn.a) / (.pi / 2)).rounded())
        let way = ["No", "90° right", "180°", "90° left"][(quarter % 4 + 4) % 4]
        if !flipped { return way }
        return way == "No" ? "Mirrored" : way + ", mirrored"
    }

    /// How a picture's light and colour are stored: with a wide range of light (HDR) and of which
    /// kind, or plain.
    private static func colour(_ format: CMFormatDescription, dolby: Bool) -> (name: String, hdr: Bool) {
        let curve = format.extensions[.transferFunction]?.propertyListRepresentation as? String
        let range = format.extensions[.colorPrimaries]?.propertyListRepresentation as? String
        if curve == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) { return (dolby ? "HDR (Dolby Vision, HLG)" : "HDR (HLG)", true) }
        if curve == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) { return (dolby ? "HDR (Dolby Vision)" : "HDR (HDR10)", true) }
        let names: [(CFString, String)] = [
            (kCVImageBufferColorPrimaries_ITU_R_709_2, "Standard (Rec. 709)"), (kCVImageBufferColorPrimaries_ITU_R_2020, "Wide colour (Rec. 2020)"),
            (kCVImageBufferColorPrimaries_P3_D65, "Wide colour (Display P3)"), (kCVImageBufferColorPrimaries_DCI_P3, "Wide colour (Display P3)"),
            (kCVImageBufferColorPrimaries_SMPTE_C, "Standard (Rec. 601)"), (kCVImageBufferColorPrimaries_EBU_3213, "Standard (Rec. 601)"),
        ]
        return (names.first { ($0.0 as String) == range }?.1 ?? "Standard", false)
    }

    private static func sound(_ format: CMFormatDescription) -> Facts.Sound? {
        guard let layout = format.audioStreamBasicDescription else { return nil }
        let names: [AudioFormatID: String] = [
            kAudioFormatMPEG4AAC: "AAC", kAudioFormatMPEG4AAC_HE: "HE-AAC", kAudioFormatMPEG4AAC_HE_V2: "HE-AAC v2",
            kAudioFormatMPEG4AAC_LD: "AAC-LD", kAudioFormatMPEG4AAC_ELD: "AAC-ELD", kAudioFormatMPEGLayer3: "MP3",
            kAudioFormatMPEGLayer2: "MPEG Layer 2", kAudioFormatMPEGLayer1: "MPEG Layer 1", kAudioFormatAppleLossless: "Apple Lossless",
            kAudioFormatFLAC: "FLAC", kAudioFormatOpus: "Opus", kAudioFormatAC3: "Dolby Digital (AC-3)",
            kAudioFormatEnhancedAC3: "Dolby Digital Plus (E-AC-3)", kAudioFormatULaw: "µ-law", kAudioFormatALaw: "A-law",
            kAudioFormatAppleIMA4: "IMA 4:1", kAudioFormatAMR: "AMR", kAudioFormatAMR_WB: "AMR Wideband",
            kAudioFormatLinearPCM: "Uncompressed (PCM)",
        ]
        // Plain samples take the same room every second, whether or not the file says how much.
        var depth: Int?, bits = 0
        if layout.mFormatID == kAudioFormatLinearPCM {
            depth = Int(layout.mBitsPerChannel)
            bits = Int(layout.mSampleRate) * Int(layout.mBytesPerFrame) * 8
        } else if layout.mFormatID == kAudioFormatAppleLossless || layout.mFormatID == kAudioFormatFLAC {
            depth = [1: 16, 2: 20, 3: 24, 4: 32][Int(layout.mFormatFlags)]
        }
        return Facts.Sound(
            codec: names[layout.mFormatID] ?? "\"\(letters(layout.mFormatID))\"", sampleRate: Int(layout.mSampleRate.rounded()),
            channels: Int(layout.mChannelsPerFrame), bitsPerSecond: bits, bitDepth: depth, language: nil
        )
    }

    /// What a track that is neither picture nor sound holds.
    private static func kind(of media: AVMediaType) -> String {
        switch media {
        case .subtitle: return "Subtitles"
        case .closedCaption: return "Closed captions"
        case .text: return "Text"
        case .timecode: return "Timecode"
        case .metadata: return "Timed details"
        case .muxed: return "Picture and sound together"
        case .depthData: return "Depth"
        default: return "Other (\"\(media.rawValue)\")"
        }
    }

    /// The kind of file, going by how it begins rather than by its name. `moving` says whether it
    /// holds a picture, which tells an MP4 with only sound from one with video.
    static func kind(of url: URL, moving: Bool) -> String {
        var start = [UInt8](repeating: 0, count: 12)
        if let file = try? FileHandle(forReadingFrom: url) {
            let data = (try? file.read(upToCount: 12)) ?? Data()
            try? file.close()
            for (index, byte) in data.prefix(12).enumerated() { start[index] = byte }
        }
        func word(_ from: Int) -> String { String(bytes: start[from..<(from + 4)], encoding: .isoLatin1) ?? "" }
        switch (word(0), word(4), word(8)) {
        case (_, "ftyp", "qt  "), (_, "moov", _), (_, "mdat", _), (_, "wide", _), (_, "free", _): return "QuickTime movie (MOV)"
        case (_, "ftyp", "M4A "), (_, "ftyp", "M4B "): return "MPEG-4 sound (M4A)"
        case (_, "ftyp", let brand) where brand.hasPrefix("3g"): return moving ? "3GPP movie" : "3GPP sound"
        case (_, "ftyp", "M4V "): return "MPEG-4 movie (M4V)"
        case (_, "ftyp", _): return moving ? "MPEG-4 movie (MP4)" : "MPEG-4 sound"
        case ("RIFF", _, "WAVE"): return "WAV sound"
        case ("RIFF", _, "AVI "): return "AVI movie"
        case ("FORM", _, "AIFF"), ("FORM", _, "AIFC"): return "AIFF sound"
        case ("fLaC", _, _): return "FLAC sound"
        case ("caff", _, _): return "Core Audio sound (CAF)"
        case ("OggS", _, _): return "Ogg sound"
        default: break
        }
        if start[0] == 0x49, start[1] == 0x44, start[2] == 0x33 { return "MP3 sound" }
        if start[0] == 0xFF, start[1] & 0xF6 == 0xF0 { return "AAC sound" }
        if start[0] == 0xFF, start[1] & 0xE0 == 0xE0 { return "MP3 sound" }
        if let named = url.kind?.localizedDescription, !named.isEmpty { return named }
        return url.pathExtension.isEmpty ? "Not known" : url.pathExtension.uppercased() + " file"
    }

    // MARK: Writing it out

    /// A number with no more decimals than it needs: 30, 29.97, 23.976.
    static func number(_ value: Double, places: Int = 3) -> String {
        var text = String(format: "%.\(places)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    /// Bits a second the way they are usually said: "128 kbps", "3.7 Mbps".
    static func rate(_ bits: Int) -> String {
        bits >= 1_000_000 ? number(Double(bits) / 1_000_000, places: 1) + " Mbps" : "\(Int((Double(bits) / 1000).rounded())) kbps"
    }

    static func channels(_ count: Int) -> String {
        count == 1 ? "Mono" : count == 2 ? "Stereo" : "\(count) channels"
    }

    /// What a language's code means, in the Mac's own language.
    static func language(_ code: String?, mac: Locale = .current) -> String {
        guard let code else { return "Not stated" }
        return mac.localizedString(forIdentifier: code) ?? mac.localizedString(forLanguageCode: code) ?? code
    }

    /// A few words for the list: how the file's picture or sound is stored, and how long it plays.
    static func brief(_ facts: Facts) -> String {
        var parts: [String] = []
        if let picture = facts.pictures.first {
            parts += [picture.codec, "\(picture.shownWidth) × \(picture.shownHeight)"]
        } else if let sound = facts.sounds.first {
            parts += [sound.codec, number(Double(sound.sampleRate) / 1000, places: 2) + " kHz"]
        }
        return (parts + [Clock.text(facts.file.seconds.rounded())]).joined(separator: " · ")
    }

    /// The facts lined up as text: a part for the file, then one for each picture, each sound, and
    /// whatever else it holds.
    static func text(_ facts: Facts, mac: Locale = .current, zone: TimeZone = .current) -> String {
        var parts: [(String, [(String, String)])] = []
        let file = facts.file
        var rows = [("Kind", file.kind), ("Length", Clock.text(file.seconds)), ("Size", Bytes.text(file.bytes))]
        if file.bitsPerSecond > 0 { rows.append(("Bitrate", rate(file.bitsPerSecond))) }
        if let made = file.made {
            let format = DateFormatter()
            format.locale = mac
            format.timeZone = zone
            format.dateStyle = .medium
            format.timeStyle = .short
            rows.append(("Made", format.string(from: made)))
        }
        for (key, label) in labels {
            if let value = file.details[key] { rows.append((label, value.replacingOccurrences(of: "\n", with: " "))) }
        }
        parts.append((file.name, rows))

        for (index, picture) in facts.pictures.enumerated() {
            var rows = [
                ("Codec", picture.codec + (picture.profile.map { " (\($0))" } ?? "")),
                ("Stored", "\(picture.width) × \(picture.height)"), ("Shown", "\(picture.shownWidth) × \(picture.shownHeight)"),
                ("Turned", picture.turned),
            ]
            if picture.framesPerSecond > 0 { rows.append(("Frames", number(picture.framesPerSecond) + " a second")) }
            if picture.bitsPerSecond > 0 { rows.append(("Bitrate", rate(picture.bitsPerSecond))) }
            rows.append(("Colour", picture.colour))
            if let depth = picture.bitDepth { rows.append(("Depth", "\(depth) bits")) }
            parts.append((facts.pictures.count > 1 ? "Picture \(index + 1)" : "Picture", rows))
        }
        for (index, sound) in facts.sounds.enumerated() {
            var rows = [
                ("Codec", sound.codec), ("Rate", number(Double(sound.sampleRate) / 1000, places: 2) + " kHz"),
                ("Channels", channels(sound.channels)),
            ]
            if sound.bitsPerSecond > 0 { rows.append(("Bitrate", rate(sound.bitsPerSecond))) }
            if let depth = sound.bitDepth { rows.append(("Depth", "\(depth) bits")) }
            rows.append(("Language", language(sound.language, mac: mac)))
            parts.append((facts.sounds.count > 1 ? "Sound \(index + 1)" : "Sound", rows))
        }
        if !facts.others.isEmpty {
            parts.append(("Also", facts.others.map { ($0.kind, $0.language.map { language($0, mac: mac) } ?? "") }))
        }

        // Every value starts in the same column, two past the longest label.
        let wide = parts.flatMap { $0.1.map(\.0.count) }.max() ?? 0
        return parts.map { title, rows in
            ([title] + rows.map { label, value in
                value.isEmpty ? "  " + label : "  " + label.padding(toLength: wide + 2, withPad: " ", startingAt: 0) + value
            }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// The same facts for a program to read.
    static func json(_ facts: Facts) -> String {
        let coder = JSONEncoder()
        coder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        coder.dateEncodingStrategy = .iso8601
        return (try? coder.encode(facts)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
