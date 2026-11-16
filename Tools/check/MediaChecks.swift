import AVFoundation
import Foundation
import ImageIO
import VideoToolbox

// MARK: Made-up files of this shelf's own

/// Videos with more going on than `Fixture.video` makes, so that they have something to squeeze, and
/// with the turns, sizes and kinds of sound that real files come with.
private enum Clip {
    enum Noise { case aac, plain, none }

    /// The turn a phone stores when it is held upright: the picture is kept on its side.
    static func upright(height: Int) -> CGAffineTransform {
        CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
    }

    /// A blue to orange slope with a white square in the top left corner, a yellow bar that moves from
    /// left to right, and, when `busy`, speckles that change with every frame. `plain` sound is stored
    /// as samples, as cameras do; `pitch` is the note it plays.
    @discardableResult
    static func make(
        _ name: String, seconds: Double = 2, width: Int = 640, height: Int = 360, fps: Int = 30,
        turn: CGAffineTransform = .identity, busy: Bool = true, sound: Noise = .aac, pitch: Double = 440,
        rate: Int = 44100, channels: Int = 2, codec: AVVideoCodecType = .h264, title: String? = nil
    ) -> URL {
        let url = Fixture.folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let writer = try! AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mov" ? .mov : .mp4)
        var form: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height]
        if codec != .proRes422 {
            form[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: width * height * fps / 3] as [String: Any]
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: form)
        video.transform = turn
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)
        var audio: AVAssetWriterInput?
        if sound != .none {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: sound == .aac
                ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 64000 * channels]
                : [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                ])
            writer.add(input)
            audio = input
        }
        if let title {
            let item = AVMutableMetadataItem()
            item.identifier = .commonIdentifierTitle
            item.value = title as NSString
            writer.metadata = [item]
        }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let count = Int(seconds * Double(fps)), samples = Int(seconds * Double(rate))
        var drawn = 0, sounded = 0
        var layout = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &layout, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format
        )
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let slope = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.1, green: 0.3, blue: 0.75, alpha: 1), CGColor(srgbRed: 0.95, green: 0.55, blue: 0.15, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func next() -> CGFloat {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return CGFloat(seed % 10_000) / 10_000
        }
        while drawn < count || (audio != nil && sounded < samples) {
            var took = false
            if let audio, sounded < samples, audio.isReadyForMoreMediaData {
                let piece = min(rate / 5, samples - sounded)
                var mixed = [Float](repeating: 0, count: piece * channels)
                for index in 0..<piece {
                    let value = Float(sin(Double(sounded + index) * 2 * .pi * pitch / Double(rate)) * 0.4)
                    for channel in 0..<channels { mixed[index * channels + channel] = value }
                }
                var block: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: mixed.count * 4, blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil, offsetToData: 0, dataLength: mixed.count * 4, flags: kCMBlockBufferAssureMemoryNowFlag,
                    blockBufferOut: &block
                )
                CMBlockBufferReplaceDataBytes(with: mixed, blockBuffer: block!, offsetIntoDestination: 0, dataLength: mixed.count * 4)
                var buffer: CMSampleBuffer?
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                    allocator: kCFAllocatorDefault, dataBuffer: block!, formatDescription: format!, sampleCount: piece,
                    presentationTimeStamp: CMTime(value: CMTimeValue(sounded), timescale: CMTimeScale(rate)), packetDescriptions: nil,
                    sampleBufferOut: &buffer
                )
                audio.append(buffer!)
                sounded += piece
                if sounded == samples { audio.markAsFinished() }
                took = true
            }
            if drawn < count, video.isReadyForMoreMediaData, let pool = frames.pixelBufferPool {
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                let buffer = made!
                CVPixelBufferLockBaseAddress(buffer, [])
                let context = CGContext(
                    data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                )!
                let w = CGFloat(width), h = CGFloat(height), along = CGFloat(drawn) / CGFloat(max(count - 1, 1))
                context.drawLinearGradient(slope, start: .zero, end: CGPoint(x: w, y: 0), options: [])
                if busy {
                    // Speckles that drift sideways like a view from a moving camera, with a few new
                    // ones in every frame.
                    let total = width * height / 400
                    seed = 0x2545F4914F6CDD1D
                    for index in 0..<total {
                        if index == total * 9 / 10 { seed = 0x9E3779B97F4A7C15 &+ UInt64(drawn) &* 0x1234567 }
                        context.setFillColor(CGColor(srgbRed: next(), green: next(), blue: next(), alpha: 0.6))
                        let x = (next() * w + CGFloat(drawn) * 3).truncatingRemainder(dividingBy: w)
                        context.fill(CGRect(x: x, y: next() * h, width: 3 + next() * 5, height: 3 + next() * 5))
                    }
                }
                context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: h * 2 / 3, width: h / 3, height: h / 3))
                context.setFillColor(CGColor(srgbRed: 1, green: 0.9, blue: 0.2, alpha: 1))
                context.fill(CGRect(x: along * (w - w / 8), y: h * 0.1, width: w / 8, height: h * 0.3))
                CVPixelBufferUnlockBaseAddress(buffer, [])
                frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(drawn), timescale: CMTimeScale(fps)))
                drawn += 1
                if drawn == count { video.markAsFinished() }
                took = true
            }
            if !took { usleep(1000) }
        }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: CMTimeScale(fps)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return url
    }
}

private extension Clip {
    /// A video as newer phones record it: HEVC with ten bits for each colour and a wide range of light
    /// (HDR). A slope from dark to bright with a bright corner, a moving bar and drifting speckles.
    @discardableResult
    static func bright(_ name: String, seconds: Double = 2, width: Int = 1280, height: Int = 720, fps: Int = 30) -> URL {
        let url = Fixture.folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let writer = try! AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoAverageBitRateKey: width * height * fps / 3,
            ] as [String: Any],
        ])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var seed: UInt64 = 0x2545F4914F6CDD1D
        let speckles = (0..<(width * height)).map { _ -> Int in
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % 7 == 0 ? seed % 240 : 0)
        }
        let count = Int(seconds * Double(fps))
        var drawn = 0
        while drawn < count {
            guard video.isReadyForMoreMediaData, let pool = frames.pixelBufferPool else { usleep(1000); continue }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            let buffer = made!
            CVPixelBufferLockBaseAddress(buffer, [])
            // Each sample is ten bits, kept in the top of sixteen.
            let bar = drawn * (width - width / 8) / max(count - 1, 1)
            let light = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, lightRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            for y in 0..<height {
                let row = (light + y * lightRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    var value = 100 + x * 500 / width + speckles[y * width + (x + drawn * 3) % width]
                    if x >= bar, x < bar + width / 8, y > height * 6 / 10, y < height * 9 / 10 { value = 900 }
                    if x < height / 3, y < height / 3 { value = 940 }
                    row[x] = UInt16(value << 6)
                }
            }
            let colour = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!, colourRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            for y in 0..<(height / 2) {
                let row = (colour + y * colourRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<(width / 2) {
                    row[x * 2] = UInt16((512 + (x * 2 - width / 2) * 200 / width) << 6)
                    row[x * 2 + 1] = UInt16((512 - (x * 2 - width / 2) * 200 / width) << 6)
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(drawn), timescale: CMTimeScale(fps)))
            drawn += 1
        }
        video.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return url
    }
}

// MARK: Reading results back

private func letters(_ code: UInt32) -> String {
    String(bytes: [UInt8(code >> 24), UInt8((code >> 16) & 255), UInt8((code >> 8) & 255), UInt8(code & 255)], encoding: .ascii) ?? "?"
}

/// What is inside a video or sound file.
private struct Inside {
    /// How the picture and the sound are stored, such as "avc1" and "aac ".
    var picture = "", sound = ""
    /// How many bytes of picture and of sound there are. Equal to the original's when nothing was saved again.
    var pictureBytes: Int64 = 0, soundBytes: Int64 = 0
    var frames = 0
    var title = ""
    var channels = 0, rate = 0.0, depth = 0
    /// The way light is stored in the picture, and whether each colour has ten bits.
    var curve = "", deep = false
}

private func inside(_ url: URL) -> Inside {
    let asset = AVURLAsset(url: url)
    return (try? Wait.on {
        var found = Inside()
        if let track = try await asset.loadTracks(withMediaType: .video).first, let format = try await track.load(.formatDescriptions).first {
            found.picture = letters(format.mediaSubType.rawValue)
            found.pictureBytes = try await track.load(.totalSampleDataLength)
            found.curve = format.extensions[.transferFunction]?.propertyListRepresentation as? String ?? ""
            found.deep = (format.extensions[.bitsPerComponent]?.propertyListRepresentation as? Int ?? 8) > 8
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            reader.startReading()
            while let piece = output.copyNextSampleBuffer() { found.frames += CMSampleBufferGetNumSamples(piece) }
        }
        if let track = try await asset.loadTracks(withMediaType: .audio).first, let format = try await track.load(.formatDescriptions).first,
           let layout = format.audioStreamBasicDescription {
            found.sound = letters(layout.mFormatID)
            found.soundBytes = try await track.load(.totalSampleDataLength)
            found.channels = Int(layout.mChannelsPerFrame)
            found.rate = layout.mSampleRate
            found.depth = layout.mFormatID == kAudioFormatLinearPCM ? Int(layout.mBitsPerChannel) : [0, 16, 20, 24, 32][min(Int(layout.mFormatFlags), 4)]
        }
        for item in try await asset.load(.metadata) where item.commonKey == .commonKeyTitle {
            found.title = (try? await item.load(.stringValue)) ?? ""
        }
        return found
    }) ?? Inside()
}

/// A picture shrunk to a few dots, top row first, for comparing by eye-level look rather than exactly.
private func dots(_ image: CGImage?, side: Int = 24) -> [UInt8] {
    guard let image else { return [] }
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    bytes.withUnsafeMutableBytes { raw in
        let context = CGContext(
            data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    }
    return bytes
}

/// What a video shows at a moment, the way a player would show it (turned as the file asks).
private func look(_ url: URL, at seconds: Double) -> [UInt8] {
    let frames = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    frames.appliesPreferredTrackTransform = true
    frames.requestedTimeToleranceBefore = .zero
    frames.requestedTimeToleranceAfter = .zero
    return dots(try? Wait.on { try await frames.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image })
}

/// How far apart two looks are: 0 for the same, 255 for black against white.
private func apart(_ one: [UInt8], _ two: [UInt8]) -> Double {
    guard !one.isEmpty, one.count == two.count else { return 255 }
    var total = 0
    for index in one.indices where index % 4 != 3 { total += abs(Int(one[index]) - Int(two[index])) }
    return Double(total) / Double(one.count * 3 / 4)
}

/// How bright a look is at one of its dots, from 0 to 255.
private func bright(_ look: [UInt8], x: Int, y: Int, side: Int = 24) -> Int {
    guard look.count == side * side * 4 else { return -1 }
    let at = (y * side + x) * 4
    return (Int(look[at]) + Int(look[at + 1]) + Int(look[at + 2])) / 3
}

/// How loud the sound in a file is between two moments (0.28 for the tone the made-up files play in
/// one channel and 0.4 in two, 0 for silence) and the note it plays, counted from how often the wave
/// swings from low to high. Left to itself it listens to the whole file but for the first and last
/// twentieth of a second.
private func tone(_ url: URL, from: Double? = nil, to: Double? = nil) -> (level: Double, pitch: Double) {
    let asset = AVURLAsset(url: url)
    guard let tracks = try? Wait.on({ try await asset.loadTracks(withMediaType: .audio) }), !tracks.isEmpty,
          let reader = try? AVAssetReader(asset: asset)
    else { return (0, 0) }
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
    ])
    reader.add(output)
    reader.startReading()
    var samples: [Float] = []
    while let piece = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(piece) {
        let length = CMBlockBufferGetDataLength(block)
        var part = [Float](repeating: 0, count: length / 4)
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &part)
        samples += part
    }
    let time = playingTime(url)
    let first = min(Int((from ?? 0.05) * 44100), samples.count), last = min(Int((to ?? time - 0.05) * 44100), samples.count)
    guard last - first > 1000 else { return (0, 0) }
    var squares = 0.0, swings = 0, low = false
    for index in first..<last {
        squares += Double(samples[index] * samples[index])
        if samples[index] < -0.05 { low = true } else if samples[index] > 0.05, low { low = false; swings += 1 }
    }
    return (sqrt(squares / Double(last - first)), Double(swings) / (Double(last - first) / 44100))
}

/// The frames of a GIF: how many, how long each is shown, how many times it loops (0 is for ever),
/// and its size.
private func animation(_ url: URL) -> (count: Int, delays: [Double], loops: Int?, width: Int, height: Int) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (0, [], nil, 0, 0) }
    let count = CGImageSourceGetCount(source)
    var delays: [Double] = []
    for index in 0..<count {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let frame = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        delays.append(frame?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? -1)
    }
    let whole = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
    let size = Picture.size(url)
    return (count, delays, whole?[kCGImagePropertyGIFLoopCount] as? Int, size?.width ?? 0, size?.height ?? 0)
}

/// The first few bytes of a file as text, which name its kind ("RIFF" for WAV, "fLaC" for FLAC).
private func opening(_ url: URL, _ count: Int = 4, skip: Int = 0) -> String {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
    defer { try? handle.close() }
    try? handle.seek(toOffset: UInt64(skip))
    return String(data: handle.readData(ofLength: count), encoding: .isoLatin1) ?? ""
}

private var watches = 0

/// Runs a tool while watching the progress it reports. With `stopAt`, the person presses Stop once that
/// much has been reported. Says whether it stopped, what was reported, and what is left in the folder.
private func watch(_ tool: FileTool, _ inputs: [URL], _ changes: [String: String] = [:], stopAt: Double? = nil)
    -> (stopped: Bool, reports: [Double], left: [String], outputs: [Output])
{
    watches += 1
    let folder = scratch.appendingPathComponent("out/\(tool.info.id)-watch-\(watches)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var reports: [Double] = []
    let job = Job(
        inputs: inputs, settings: Settings(for: tool.options, changes), folder: folder,
        report: { fraction, _ in reports.append(fraction) },
        stopped: { stopAt.map { limit in reports.contains { $0 >= limit } } ?? false }
    )
    var stopped = false, outputs: [Output] = []
    do {
        outputs = try tool.run(job)
    } catch is Stopped {
        stopped = true
    } catch {
        outputs = [Output(note: error.localizedDescription, failed: true)]
    }
    let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
    var left: [String] = []
    while let file = walker?.nextObject() as? URL { left.append(file.lastPathComponent) }
    return (stopped, reports, left, outputs)
}

private func near(_ one: Double, _ two: Double, _ slack: Double = 0.1) -> Bool { abs(one - two) <= slack }

private func size(_ url: URL?, is width: Int, _ height: Int) -> Bool {
    guard let url else { return false }
    return videoSize(url) == CGSize(width: width, height: height)
}

// MARK: The checks

func checkMedia() {
    section("Media")
    checkShelf(MediaShelf.tools, .media)

    // The files every tool is tried on.
    let busy = Clip.make("busy.mov", seconds: 3, width: 1280, height: 720, title: "Check Film")
    let plain = Clip.make("plain.mp4")
    let turned = Clip.make("turned.mov", turn: Clip.upright(height: 360))
    let silent = Clip.make("silent.mp4", sound: .none)
    let camera = Clip.make("camera.mov", sound: .plain)
    let wrong = Fixture.text("not-a-video.mp4", "hello")
    let long = Clip.make("long.mp4", seconds: 8)
    let originals = [busy, plain, turned, silent, camera, long].map { ($0, try? Data(contentsOf: $0)) }
    print("     busy.mov is \(Bytes.text(busy.bytes)), turned.mov is shown at \(videoSize(turned))")
    check(size(turned, is: 360, 640) && inside(busy).title == "Check Film", "the made-up videos are as meant: one on its side, one with a title")

    // Compress Video
    do {
        let tool = CompressVideo()
        let watched = watch(tool, [busy])
        let made = watched.outputs.first?.file
        check(watched.outputs.count == 1 && watched.outputs[0].failed == false && made?.pathExtension == "mp4" && watched.left == ["busy.mp4"], "Compress Video makes an MP4, and nothing else")
        if let made {
            let now = inside(made)
            print("     \(Bytes.text(busy.bytes)) became \(Bytes.text(made.bytes)), \(playingTime(busy)) s became \(playingTime(made)) s")
            check(made.bytes < busy.bytes / 2, "a busy video comes out less than half the size")
            check(near(playingTime(made), playingTime(busy)), "it plays for the same time")
            check(size(made, is: 1280, 720) && now.picture == "avc1" && now.frames == 90, "it is H.264 of the same size, with every frame")
            check(hasSound(made) && now.sound == "aac " && near(tone(made).pitch, 440, 5) && tone(made).level > 0.2, "it still has its sound, as AAC")
            print("     look differs by \(apart(look(busy, at: 1.5), look(made, at: 1.5)))")
            check(apart(look(busy, at: 1.5), look(made, at: 1.5)) < 12, "it looks like the original")
            check(now.title == "Check Film", "it keeps its title")
        }
        let steps = watched.reports
        print("     progress was reported \(steps.count) times")
        check(steps.count > 20 && steps == steps.sorted() && steps.last == 1 && steps.contains { $0 > 0.3 && $0 < 0.7 }, "progress climbs steadily to the end")

        let sizes = ["high", "balanced", "small"].map { run(tool, [busy], ["quality": $0]).first?.file?.bytes ?? 0 }
        print("     high \(Bytes.text(sizes[0])), balanced \(Bytes.text(sizes[1])), small \(Bytes.text(sizes[2]))")
        check(sizes[2] > 0 && sizes[0] > sizes[1] && sizes[1] > sizes[2], "High is larger than Balanced, which is larger than Small")
        let hevc = run(tool, [busy], ["codec": "hevc"]).first?.file
        print("     as HEVC \(Bytes.text(hevc?.bytes ?? 0))")
        check(hevc.map { inside($0).picture == "hvc1" && $0.bytes < sizes[1] && near(playingTime($0), 3) } == true, "HEVC is smaller still and plays as long")
        let shrunk = run(tool, [busy], ["size": "480"]).first?.file
        check(size(shrunk, is: 854, 480), "480p makes a 1280 by 720 video 854 by 480")
        check(size(run(tool, [busy], ["size": "1080"]).first?.file, is: 1280, 720), "1080p does not enlarge a 720p video")

        let side = run(tool, [turned], ["size": "480"]).first?.file
        check(size(side, is: 360, 640), "a video held upright is still 360 by 640, not enlarged")
        if let side {
            print("     turned look differs by \(apart(look(turned, at: 1), look(side, at: 1)))")
            check(apart(look(turned, at: 1), look(side, at: 1)) < 12, "and is still the right way up")
        }
        let quiet = run(tool, [silent]).first
        check(quiet?.failed == false && quiet?.file.map { !hasSound($0) && near(playingTime($0), 2) } == true, "a video with no sound stays without")

        if let small = run(tool, [busy], ["quality": "small", "size": "480"]).first?.file {
            let again = run(tool, [small], ["quality": "high"]).first
            check(again?.note == "Already small" && again?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: small)), "a video that would not get smaller is copied, with the note \"Already small\"")
        }
        if let small = run(tool, [busy], ["quality": "small", "size": "480"]).first?.file,
           let wrapped = run(ConvertVideo(), [small], ["container": "mov"]).first?.file {
            let again = run(tool, [wrapped], ["quality": "high"]).first
            check(again?.note == "Already small" && again?.file?.lastPathComponent == "busy.mov" && again?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: wrapped)), "such a MOV is copied as the MOV it is")
        }
        let single = Clip.make("single.mp4", rate: 48000, channels: 1)
        let voice = run(tool, [single]).first?.file.map { (inside($0), tone($0)) }
        check(voice?.0.channels == 1 && voice?.0.rate == 48000 && near(voice?.1.pitch ?? 0, 440, 5) && (voice?.1.level ?? 0) > 0.2, "sound with one channel, at 48,000 a second, stays so")
        let mixed = run(tool, [wrong, plain])
        check(mixed.count == 2 && mixed[0].failed && mixed[0].note == "This is not a video that this Mac can open." && !mixed[1].failed, "a file that is not a video fails with a plain reason and the rest carry on")
        let halted = watch(tool, [long], stopAt: 0.3)
        check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")
    }

    // Convert Video
    do {
        let tool = ConvertVideo()
        let was = inside(busy)
        for (ending, brand) in [("mp4", "mp4"), ("mov", "qt "), ("m4v", "M4V")] {
            let made = run(tool, [busy], ["container": ending]).first
            let now = made?.file.map { inside($0) } ?? Inside()
            check(
                made?.failed == false && made?.file?.pathExtension == ending && now.pictureBytes == was.pictureBytes && now.soundBytes == was.soundBytes
                    && now.picture == "avc1" && now.sound == "aac " && now.frames == 90 && now.title == "Check Film",
                "Convert Video moves a MOV into an \(ending.uppercased()) with the picture and sound untouched"
            )
            print("     the \(ending.uppercased()) file calls itself \"\(made?.file.map { opening($0, 4, skip: 8) } ?? "")\"")
            check(made?.file.map { opening($0, 4, skip: 4) == "ftyp" && opening($0, 3, skip: 8) == brand && near(playingTime($0), 3) && size($0, is: 1280, 720) } == true, "which really is that kind of file, and plays as long at the same size")
        }
        let same = run(tool, [busy], ["codec": "h264"]).first?.file
        check(same.map { inside($0).pictureBytes == was.pictureBytes } == true, "asking for H.264 of an H.264 video saves nothing again")

        let hevc = run(tool, [busy], ["codec": "hevc"]).first
        if let file = hevc?.file {
            let now = inside(file)
            print("     as HEVC: \(Bytes.text(file.bytes)), \(now.frames) frames, \(playingTime(file)) s, look differs by \(apart(look(busy, at: 2), look(file, at: 2)))")
            check(now.picture == "hvc1" && now.frames == 90 && near(playingTime(file), 3) && size(file, is: 1280, 720), "it can save the picture again as HEVC")
            check(now.soundBytes == was.soundBytes && now.sound == "aac " && near(tone(file).pitch, 440, 5), "leaving AAC sound untouched")
            check(apart(look(busy, at: 2), look(file, at: 2)) < 12 && now.title == "Check Film", "and it looks the same and keeps its title")
        } else {
            check(false, "it can save the picture again as HEVC: \(hevc?.note ?? "")")
        }
        let back = hevc?.file.flatMap { run(tool, [$0], ["codec": "h264", "container": "mov"]).first?.file }
        check(back.map { inside($0).picture == "avc1" && $0.pathExtension == "mov" } == true, "and HEVC back to H.264 in a MOV")

        let shot = inside(camera)
        let moved = run(tool, [camera], ["container": "mp4"]).first
        let now = moved?.file.map { inside($0) } ?? Inside()
        print("     camera.mov holds \(shot.picture) and \(shot.sound); as MP4 \(now.picture) and \(now.sound), note: \(moved?.note ?? "")")
        check(now.pictureBytes == shot.pictureBytes && now.frames == 60 && now.sound == "aac " && moved?.note == "Sound saved as AAC", "a camera's MOV becomes an MP4 with the picture untouched and its plain sound as AAC")
        check(moved?.file.map { near(playingTime($0), 2) && near(tone($0).pitch, 440, 5) && tone($0).level > 0.2 } == true, "which plays as long and sounds the same")
        let kept = run(tool, [camera], ["container": "mov"]).first?.file.map { inside($0) }
        check(kept?.sound == "lpcm" && kept?.soundBytes == shot.soundBytes, "in a MOV its plain sound is left alone")

        let studio = Clip.make("studio.mov", seconds: 1, codec: .proRes422)
        let plainer = run(tool, [studio], ["container": "mp4"]).first
        print("     studio.mov holds \(inside(studio).picture); as MP4 \(plainer?.file.map { inside($0).picture } ?? "nothing"), note: \(plainer?.note ?? "")")
        check(plainer?.file.map { inside($0).picture == "avc1" && near(playingTime($0), 1) } == true && plainer?.note == "Picture saved as H.264", "a picture an MP4 cannot hold is saved as H.264, and the note says so")

        for codec in ["keep", "hevc"] {
            let side = run(tool, [turned], ["codec": codec]).first?.file
            check(size(side, is: 360, 640) && side.map { apart(look(turned, at: 1), look($0, at: 1)) < 12 } == true, "a video held upright stays the right way up (\(codec))")
        }
        let mixed = run(tool, [wrong, plain])
        check(mixed.count == 2 && mixed[0].failed && mixed[0].note.contains("not a video") && !mixed[1].failed, "a file that is not a video fails with a plain reason")
        let halted = watch(tool, [long], ["codec": "hevc"], stopAt: 0.3), early = watch(tool, [long], stopAt: 0)
        check(halted.stopped && halted.left.isEmpty && early.stopped && early.left.isEmpty, "stopped, it leaves no half-made file, saving again or not")
    }

    // Mute Video
    do {
        let tool = MuteVideo()
        let made = run(tool, [busy, plain])
        let was = inside(busy)
        if made.count == 2, let first = made[0].file, let second = made[1].file {
            let now = inside(first)
            check(!hasSound(first) && !hasSound(second) && first.pathExtension == "mov" && second.pathExtension == "mp4", "Mute Video takes the sound out, keeping the kind of file")
            check(now.pictureBytes == was.pictureBytes && now.frames == 90 && now.picture == "avc1" && size(first, is: 1280, 720), "the picture is untouched")
            check(near(playingTime(first), 3) && now.title == "Check Film" && first.bytes < busy.bytes, "it plays as long, keeps its title and is smaller")
        } else {
            check(false, "Mute Video takes the sound out: \(made.map(\.note))")
        }
        let none = run(tool, [silent]).first
        check(none?.note == "Had no sound" && none?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: silent)), "a video with no sound is copied, with the note \"Had no sound\"")
        let side = run(tool, [turned]).first?.file
        check(size(side, is: 360, 640) && side.map { apart(look(turned, at: 1), look($0, at: 1)) < 4 } == true, "a video held upright stays the right way up")
        check(run(tool, [wrong]).first.map { $0.failed && $0.note.contains("not a video") } == true, "a file that is not a video fails with a plain reason")
        let halted = watch(tool, [long], stopAt: 0)
        check(halted.stopped && halted.left.isEmpty, "stopped, it leaves no half-made file")
    }

    // Video to GIF
    do {
        let tool = VideoToGIF()
        for (fps, each) in [(10, [10]), (15, [6, 7]), (24, [4, 5])] {
            let made = run(tool, [plain], ["fps": "\(fps)"]).first?.file
            let found = made.map { animation($0) } ?? (count: 0, delays: [], loops: nil, width: 0, height: 0)
            let hundredths = found.delays.map { Int(($0 * 100).rounded()) }
            print("     \(fps) a second: \(found.count) frames, shown for \(Set(hundredths).sorted()) hundredths, \(found.delays.reduce(0, +)) s in all, \(Bytes.text(made?.bytes ?? 0))")
            check(found.count == 2 * fps && Set(hundredths).isSubset(of: Set(each)) && near(found.delays.reduce(0, +), 2, 0.001), "Video to GIF at \(fps) a second has \(2 * fps) frames that last 2 seconds in all")
            check(found.loops == 0 && found.width == 480 && found.height == 270, "it loops for ever and is 480 wide")
            if fps == 15, let made, let source = CGImageSourceCreateWithURL(made as CFURL, nil) {
                let gaps = [3, 14, 27].map { apart(dots(CGImageSourceCreateImageAtIndex(source, $0, nil)), look(plain, at: Double($0) / 15)) }
                let stray = apart(dots(CGImageSourceCreateImageAtIndex(source, 3, nil)), look(plain, at: 27.0 / 15))
                print("     frames differ from the video's by \(gaps), and from the wrong moment by \(stray)")
                check(gaps.allSatisfy { $0 < 2.5 } && stray > gaps[0] * 2, "each frame shows the video at its own moment, in its own colours")
            }
        }
        let widths = ["320", "640", "0"].map { run(tool, [plain], ["width": $0]).first?.file.map { animation($0) } }
        check(widths[0]?.width == 320 && widths[0]?.height == 180 && widths[1]?.width == 640 && widths[2]?.width == 640 && widths[2]?.height == 360, "width can be 320, 640 or the original's")
        let narrow = Clip.make("narrow.mp4", seconds: 1, width: 200, height: 120, busy: false)
        check(run(tool, [narrow], ["width": "640"]).first?.file.map { animation($0).width } == 200, "a narrow video is never enlarged")
        for (width, height) in [(360, 640), (320, 569)] {
            let side = run(tool, [turned], ["width": width == 360 ? "0" : "320"]).first?.file
            let found = side.map { animation($0) } ?? (count: 0, delays: [], loops: nil, width: 0, height: 0)
            let gap = side.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.map { apart(dots(CGImageSourceCreateImageAtIndex($0, 15, nil)), look(turned, at: 1)) } ?? 255
            print("     upright at \(found.width) by \(found.height), differs by \(gap)")
            check(found.width == width && found.height == height && found.count == 30 && gap < 2.5, "a video held upright makes an upright GIF, \(width) by \(height)")
        }
        let jerky = Clip.make("jerky.mp4", fps: 10, busy: false)
        let few = run(tool, [jerky], ["fps": "24"]).first?.file.map { animation($0) }
        print("     a video of 10 frames a second, asked for 24: \(few?.count ?? 0) frames, \(few?.delays.reduce(0, +) ?? 0) s in all")
        check(few?.count == 20 && near(few?.delays.reduce(0, +) ?? 0, 2, 0.001), "a video with fewer frames than asked for keeps its own, and still lasts as long")
        check(run(tool, [wrong]).first.map { $0.failed && $0.note.contains("not a video") } == true, "a file that is not a video fails with a plain reason")
        let halted = watch(tool, [long], stopAt: 0.3)
        check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")
    }

    // Extract Audio
    do {
        let tool = ExtractAudio()
        let was = inside(busy)
        let made = run(tool, [busy]).first
        if let file = made?.file {
            let now = inside(file), heard = tone(file)
            print("     M4A: \(Bytes.text(file.bytes)), \(playingTime(file)) s, \(heard.pitch) Hz at \(heard.level)")
            check(file.pathExtension == "m4a" && now.picture.isEmpty && now.sound == "aac " && now.soundBytes == was.soundBytes, "Extract Audio saves AAC sound as an M4A without saving it again")
            check(near(playingTime(file), 3) && near(heard.pitch, 440, 5) && heard.level > 0.2, "which plays as long and sounds the same")
        } else {
            check(false, "Extract Audio saves AAC sound as an M4A: \(made?.note ?? "")")
        }
        let wave = run(tool, [busy], ["format": "wav"]).first?.file
        check(wave.map { opening($0) == "RIFF" && inside($0).sound == "lpcm" && inside($0).depth == 16 && near(playingTime($0), 3) && near(tone($0).pitch, 440, 5) && tone($0).level > 0.2 } == true, "it can save a WAV")
        let fresh = run(tool, [camera]).first?.file
        check(fresh.map { inside($0).sound == "aac " && near(playingTime($0), 2) && near(tone($0).pitch, 440, 5) && tone($0).level > 0.2 } == true, "sound that is not AAC is saved as AAC for an M4A")
        let none = run(tool, [silent, plain])
        check(none.count == 2 && none[0].failed && none[0].note == "This video has no sound." && !none[1].failed, "a video with no sound fails with a plain reason")
        check(run(tool, [wrong]).first.map { $0.failed && $0.note.contains("not a video") } == true, "a file that is not a video fails with a plain reason")
        let halted = watch(tool, [long], ["format": "wav"], stopAt: 0.3), copied = watch(tool, [long], stopAt: 0.3)
        check(halted.stopped && halted.left.isEmpty && copied.stopped && copied.left.isEmpty, "stopped part way, it leaves no half-made file")
    }

    // Change Speed
    do {
        let tool = ChangeSpeed()
        for speed in ["0.25", "0.5", "0.75", "1.25", "1.5", "2", "4"] {
            let made = run(tool, [plain], ["speed": speed]).first
            let time = made?.file.map { playingTime($0) } ?? 0, heard = made?.file.map { tone($0) } ?? (level: 0, pitch: 0)
            print("     at \(speed)×: \(time) s, \(made?.file.map { inside($0).frames } ?? 0) frames, \(heard.pitch) Hz at \(heard.level)")
            check(made?.failed == false && near(time, 2 / Double(speed)!) && size(made?.file, is: 640, 360), "Change Speed at \(speed)× plays for \(2 / Double(speed)!) seconds")
            check(near(heard.pitch, 440, 9) && heard.level > 0.15, "and the note is still 440")
        }
        if let fast = run(tool, [plain], ["speed": "2"]).first?.file, let slow = run(tool, [plain], ["speed": "0.5"]).first?.file {
            let gaps = [apart(look(plain, at: 1.5), look(fast, at: 0.75)), apart(look(plain, at: 0.5), look(slow, at: 1)), apart(look(plain, at: 1.5), look(fast, at: 0.25))]
            print("     looks differ by \(gaps[0]) and \(gaps[1]); from the wrong moment by \(gaps[2])")
            check(gaps[0] < 10 && gaps[1] < 10 && gaps[2] > gaps[0] * 2, "what was at 1.5 seconds is at 0.75 when twice as fast, and what was at 0.5 is at 1 when half as fast")
            check(inside(fast).frames == 30 && inside(slow).frames == 60 && inside(fast).picture == "avc1", "faster, it keeps 30 frames a second; slower, it keeps every frame and shows each for longer")
        }
        let mute = run(tool, [plain], ["mute": "yes"]).first?.file
        check(mute.map { !hasSound($0) && near(playingTime($0), 1) } == true, "it can drop the sound")
        let side = run(tool, [turned], ["speed": "2"]).first?.file
        check(size(side, is: 360, 640) && side.map { apart(look(turned, at: 1), look($0, at: 0.5)) < 10 } == true, "a video held upright stays the right way up")
        let flipped = Clip.make("flipped.mov", seconds: 1, turn: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 640, ty: 360))
        let righted = run(tool, [flipped], ["speed": "0.5"]).first?.file
        check(bright(look(flipped, at: 0.5), x: 22, y: 22) > 200 && bright(look(flipped, at: 0.5), x: 1, y: 1) < 200, "a player shows an upside-down clip with its white corner at the bottom right")
        check(size(righted, is: 640, 360) && righted.map { apart(look(flipped, at: 0.5), look($0, at: 1)) < 10 } == true, "and so does the slowed video")
        check(run(tool, [silent], ["speed": "0.5"]).first?.file.map { near(playingTime($0), 4) && !hasSound($0) } == true, "a video with no sound works too")
        check(run(tool, [wrong]).first.map { $0.failed && $0.note.contains("not a video") } == true, "a file that is not a video fails with a plain reason")
        let halted = watch(tool, [long], stopAt: 0.3)
        check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")
    }

    // Merge Videos
    do {
        let tool = MergeVideos()
        let tall = Clip.make("tall.mp4", seconds: 1.5, width: 320, height: 480, sound: .none)
        let high = Clip.make("high.mov", seconds: 1, turn: Clip.upright(height: 360), pitch: 880, rate: 48000, channels: 1)
        let made = run(tool, [plain, tall, high]).first
        if let file = made?.file {
            let time = playingTime(file)
            print("     2 + 1.5 + 1 seconds made \(time) s, \(Bytes.text(file.bytes)), \(inside(file).frames) frames")
            check(made?.failed == false && file.pathExtension == "mp4" && near(time, 4.5), "Merge Videos joins three clips into one that plays for the sum of them")
            check(size(file, is: 640, 360) && inside(file).picture == "avc1", "the first clip sets the size")
            let first = look(file, at: 1), second = look(file, at: 2.75), third = look(file, at: 4)
            print("     first clip differs by \(apart(first, look(plain, at: 1))); second is \(bright(second, x: 2, y: 12)) at the side and \(bright(second, x: 12, y: 12)) in the middle; third \(bright(third, x: 2, y: 12)) and \(bright(third, x: 12, y: 12))")
            check(apart(first, look(plain, at: 1)) < 10, "the first clip looks as it did")
            check(bright(second, x: 2, y: 12) < 12 && bright(second, x: 21, y: 12) < 12 && bright(second, x: 12, y: 12) > 60, "a clip of another shape sits in the middle with black at the sides")
            // Turned upright, the white corner of the stored picture is at the top right.
            check(bright(look(high, at: 0.5), x: 20, y: 1) > 200 && bright(look(high, at: 0.5), x: 3, y: 1) < 200, "a player shows the upright clip with its white corner at the top right")
            check(bright(third, x: 2, y: 12) < 12 && bright(third, x: 12, y: 12) > 60 && bright(third, x: 14, y: 1) > 200 && bright(third, x: 9, y: 1) < 200, "and so does the merged video, with black at its sides")
            let start = tone(file, from: 0.2, to: 1.8), gap = tone(file, from: 2.2, to: 3.3), end = tone(file, from: 3.7, to: 4.4)
            print("     sound: \(start.pitch) Hz at \(start.level), then \(gap.level), then \(end.pitch) Hz at \(end.level)")
            check(near(start.pitch, 440, 5) && start.level > 0.2 && gap.level < 0.01 && near(end.pitch, 880, 10) && end.level > 0.2, "each clip's sound is in its place, with silence under the clip that had none")
        } else {
            check(false, "Merge Videos joins three clips: \(made?.note ?? "")")
        }
        let other = run(tool, [tall, plain]).first?.file
        check(size(other, is: 320, 480) && other.map { near(playingTime($0), 3.5) && bright(look($0, at: 2.5), x: 12, y: 2) < 12 && near(tone($0, from: 1.7, to: 3.3).pitch, 440, 5) } == true, "in the other order the tall clip sets the size, and the wide one gets black above and below")
        let quiet = run(tool, [silent, tall]).first?.file
        check(quiet.map { !hasSound($0) && near(playingTime($0), 3.5) } == true, "clips with no sound at all make a video with none")
        let bad = run(tool, [plain, wrong]).first
        check(bad?.failed == true && bad?.note == "not-a-video.mp4: This is not a video that this Mac can open.", "a file that is not a video is named in a plain reason")
        check(run(tool, [plain]).first?.failed == true, "one video alone is refused")
        let halted = watch(tool, [long, plain], stopAt: 0.3)
        check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")
    }

    // Convert Audio
    do {
        let tool = ConvertAudio()
        let wave = Fixture.audio("tone.wav"), packed = Fixture.audio("tone.m4a", seconds: 3, pitch: 660), old = Fixture.audio("tone.aiff")
        let before = try? Data(contentsOf: wave)
        let kinds = tool.options[0]
        if case .pick(let choices) = kinds.kind {
            print("     this Mac \(ConvertAudio.writesFLAC ? "can" : "cannot") write FLAC; offered: \(choices.map(\.1))")
            check(choices.map(\.0) == (MP3File.available ? ["mp3"] : []) + ["m4a", "wav", "aiff"] + (ConvertAudio.writesFLAC ? ["flac"] : []), "Convert Audio offers M4A, WAV and AIFF, and MP3 and FLAC only where they can be written")
        }
        check(MP3File.available ? kinds.hint == nil : kinds.hint == "MP3 can be read, but this copy cannot write it.", "where there is no MP3, the reason is given")
        check(tool.options[1].when?(Settings(["format": "m4a"])) == true && tool.options[1].when?(Settings(["format": "mp3"])) == true && tool.options[1].when?(Settings(["format": "wav"])) == false, "the bitrate is only offered for M4A and MP3")

        let made = run(tool, [wave]).first?.file
        check(made.map { $0.pathExtension == "m4a" && inside($0).sound == "aac " && near(playingTime($0), 2) && near(tone($0).pitch, 440, 5) && tone($0).level > 0.2 } == true, "a WAV becomes an M4A that plays as long and sounds the same")
        // A steady note needs few bits at any setting, so the bitrates are tried on a hiss.
        let hiss = Fixture.folder.appendingPathComponent("hiss.wav")
        do {
            let file = try AVAudioFile(forWriting: hiss, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 132_300)!
            buffer.frameLength = 132_300
            var seed: UInt64 = 0x2545F4914F6CDD1D
            for channel in 0..<2 {
                for index in 0..<132_300 {
                    seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                    buffer.floatChannelData![channel][index] = Float(seed % 2000) / 4000 - 0.25
                }
            }
            try file.write(from: buffer)
        } catch {
            print("     could not make hiss.wav: \(error.localizedDescription)")
        }
        let rates = ["96", "128", "192", "256"].map { run(tool, [hiss], ["bitrate": $0]).first?.file?.bytes ?? 0 }
        print("     3 seconds of hiss, \(Bytes.text(hiss.bytes)) as WAV: \(rates.map { Bytes.text($0) }) at 96, 128, 192 and 256")
        check(rates[0] > 0 && rates == rates.sorted() && zip(rates, [96, 128, 192, 256]).allSatisfy { abs(Double($0) * 8 / 3 / 1000 - Double($1)) < Double($1) * 0.15 }, "each bitrate makes a file of about that many kilobits a second")
        for (ending, mark, skip) in [("wav", "WAVE", 8), ("aiff", "AIFF", 8), ("flac", "fLaC", 0)] where ending != "flac" || ConvertAudio.writesFLAC {
            let made = run(tool, [packed], ["format": ending]).first
            let heard = made?.file.map { tone($0) } ?? (level: 0, pitch: 0)
            let now = made?.file.map { inside($0) } ?? Inside()
            print("     M4A to \(ending.uppercased()): \(Bytes.text(made?.file?.bytes ?? 0)), \(made?.file.map { playingTime($0) } ?? 0) s, \(now.sound), \(now.depth) bits, \(heard.pitch) Hz at \(heard.level)\(made?.failed == true ? ", " + made!.note : "")")
            check(made?.file.map { $0.pathExtension == ending && opening($0, 4, skip: skip) == mark && near(playingTime($0), 3) } == true && now.sound == (ending == "flac" ? "flac" : "lpcm") && now.depth == 16, "an M4A becomes a real \(ending.uppercased()) that plays as long")
            check(near(heard.pitch, 660, 5) && heard.level > 0.2 && now.channels == 2 && now.rate == 44100, "and sounds the same")
        }
        // macOS cannot write MP3, so this one is put together by hand: a hundred frames of silence.
        let quiet = Fixture.folder.appendingPathComponent("silence.mp3")
        try? Data((0..<100).flatMap { _ in [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 413) }).write(to: quiet)
        let heard = run(tool, [quiet], ["format": "wav"]).first
        print("     an MP3 of \(playingTime(quiet)) s became a WAV of \(heard?.file.map { playingTime($0) } ?? 0) s\(heard?.failed == true ? ": " + heard!.note : "")")
        check(heard?.file.map { opening($0) == "RIFF" && near(playingTime($0), 100 * 1152 / 44100.0, 0.06) && inside($0).rate == 44100 && tone($0).level < 0.001 } == true, "an MP3 can be read: silence becomes a WAV of the same length")
        let aged = run(tool, [old], ["format": "wav"]).first?.file
        check(aged.map { opening($0) == "RIFF" && near(tone($0).pitch, 440, 5) && near(playingTime($0), 2) } == true, "an AIFF becomes a WAV")
        if ConvertAudio.writesFLAC, let flac = run(tool, [wave], ["format": "flac"]).first?.file {
            let round = run(tool, [flac], ["format": "wav"]).first?.file
            print("     WAV \(Bytes.text(wave.bytes)) as FLAC \(Bytes.text(flac.bytes))")
            check(flac.bytes < wave.bytes && round.map { samples($0) == samples(wave) && !samples($0).isEmpty } == true, "FLAC is smaller and gives back every sample exactly")
        }

        // Sound with 24 bits, one channel, and an uncommon rate.
        let fine = Fixture.folder.appendingPathComponent("fine.wav")
        do {
            let file = try AVAudioFile(forWriting: fine, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 24,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ])
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 22050)!
            buffer.frameLength = 22050
            for index in 0..<22050 { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * 330 / 22050) * 0.4) }
            try file.write(from: buffer)
        } catch {
            print("     could not make fine.wav: \(error.localizedDescription)")
        }
        let deep = run(tool, [fine], ["format": "aiff"]).first?.file.map { inside($0) }
        check(deep?.depth == 24 && deep?.channels == 1 && deep?.rate == 22050, "24 bits, one channel and 22,050 a second stay so in an AIFF")
        if ConvertAudio.writesFLAC {
            let lossless = run(tool, [fine], ["format": "flac"]).first?.file
            check(lossless.map { inside($0).depth == 24 && inside($0).channels == 1 && near(tone($0).pitch, 330, 5) && near(playingTime($0), 1) } == true, "and in a FLAC")
        }
        let squeezed = run(tool, [fine]).first
        check(squeezed?.file.map { inside($0).sound == "aac " && inside($0).rate == 44100 && inside($0).channels == 1 && near(tone($0).pitch, 330, 5) && near(playingTime($0), 1) } == true, "as M4A it is brought to 44,100 a second and sounds the same\(squeezed?.failed == true ? ": " + squeezed!.note : "")")

        let noise = Fixture.text("not-sound.wav", "hello")
        let mixed = run(tool, [noise, wave])
        check(mixed.count == 2 && mixed[0].failed && mixed[0].note == "This is not a sound file that this Mac can open." && !mixed[1].failed, "a file that is not sound fails with a plain reason and the rest carry on")
        let hour = Fixture.audio("long.wav", seconds: 120)
        for ending in ["m4a", "wav"] + (ConvertAudio.writesFLAC ? ["flac"] : []) {
            let halted = watch(tool, [hour], ["format": ending], stopAt: 0.3)
            check(halted.stopped && halted.left.isEmpty, "stopped part way to \(ending.uppercased()), it leaves no half-made file")
        }
        check((try? Data(contentsOf: wave)) == before, "the sound file it was given is unchanged")
    }

    // Nothing but the result is left in the folder
    do {
        let runs: [(FileTool, [URL], [String: String], String)] = [
            (ConvertVideo(), [plain], ["container": "mov"], "plain.mov"), (ConvertVideo(), [camera], [:], "camera.mp4"),
            (MuteVideo(), [plain], [:], "plain.mp4"), (VideoToGIF(), [plain], [:], "plain.gif"),
            (ExtractAudio(), [plain], [:], "plain.m4a"), (ExtractAudio(), [plain], ["format": "wav"], "plain.wav"),
            (ChangeSpeed(), [plain], [:], "plain.mp4"), (MergeVideos(), [plain, silent], [:], "Merged.mp4"),
            (ConvertAudio(), [Fixture.audio("left.wav")], [:], "left.m4a"), (ConvertAudio(), [Fixture.audio("left.m4a")], ["format": "aiff"], "left.aiff"),
        ]
        let left = runs.map { watch($0.0, $0.1, $0.2).left }
        check(left == runs.map { [$0.3] }, "every tool leaves its result in the folder and nothing else")
        if left != runs.map({ [$0.3] }) { print("     left: \(left)") }
    }

    // Videos with a wide range of light (HDR), as newer phones record
    do {
        let hdr = Clip.bright("bright.mov")
        let was = inside(hdr)
        print("     bright.mov is \(Bytes.text(hdr.bytes)), \(was.picture), \(was.curve), \(was.deep ? "ten" : "eight") bits")
        check(was.curve == "ITU_R_2100_HLG" && was.deep && was.picture == "hvc1", "the made-up HDR video is as meant")
        let wide = run(CompressVideo(), [hdr], ["codec": "hevc"]).first
        if let file = wide?.file {
            let now = inside(file)
            print("     as HEVC: \(Bytes.text(file.bytes)), \(now.curve), \(now.deep ? "ten" : "eight") bits, look differs by \(apart(look(hdr, at: 1), look(file, at: 1)))\(wide?.note.isEmpty == false ? ", note: " + wide!.note : "")")
            check(now.picture == "hvc1" && now.deep && now.curve == "ITU_R_2100_HLG" && file.bytes < hdr.bytes && now.frames == 60, "Compress Video as HEVC keeps an HDR video's ten bits and wide range")
            check(apart(look(hdr, at: 1), look(file, at: 1)) < 4, "and it looks the same")
        } else {
            check(false, "Compress Video as HEVC keeps an HDR video's ten bits: \(wide?.note ?? "")")
        }
        let less = run(CompressVideo(), [hdr], ["codec": "hevc", "size": "480"]).first?.file
        check(size(less, is: 854, 480) && less.map { inside($0).deep && apart(look(hdr, at: 1), look($0, at: 1)) < 4 } == true, "also when made smaller")
        let usual = run(CompressVideo(), [hdr]).first
        if let file = usual?.file {
            let now = inside(file)
            print("     as H.264: \(Bytes.text(file.bytes)), \(now.curve), \(now.deep ? "ten" : "eight") bits, look differs by \(apart(look(hdr, at: 1), look(file, at: 1)))")
            check(now.picture == "avc1" && !now.deep && now.curve == "ITU_R_709_2" && file.bytes < hdr.bytes, "as H.264 it is brought to the plain range every device shows")
            check(apart(look(hdr, at: 1), look(file, at: 1)) < 12, "and still looks much the same")
        } else {
            check(false, "as H.264 an HDR video is brought to the plain range: \(usual?.note ?? "")")
        }
        let moved = run(ConvertVideo(), [hdr]).first?.file.map { inside($0) }
        check(moved?.pictureBytes == was.pictureBytes && moved?.deep == true && moved?.curve == was.curve, "Convert Video moves it into an MP4 untouched")
        let other = run(ConvertVideo(), [hdr], ["codec": "h264"]).first?.file
        check(other.map { inside($0).curve == "ITU_R_709_2" && apart(look(hdr, at: 1), look($0, at: 1)) < 12 } == true, "and saves it as H.264 in the plain range")
        let fast = run(ChangeSpeed(), [hdr], ["speed": "2"]).first?.file
        let joined = run(MergeVideos(), [hdr, hdr]).first?.file
        print("     faster: \(fast.map { inside($0).picture + " " + inside($0).curve } ?? "nothing"), look differs by \(fast.map { apart(look(hdr, at: 1), look($0, at: 0.5)) } ?? 255); merged: \(joined.map { inside($0).picture + " " + inside($0).curve } ?? "nothing"), by \(joined.map { apart(look(hdr, at: 1), look($0, at: 3)) } ?? 255)")
        check(fast.map { inside($0).curve == "ITU_R_709_2" && near(playingTime($0), 1) && apart(look(hdr, at: 1), look($0, at: 0.5)) < 12 } == true, "Change Speed brings it to the plain range")
        check(joined.map { inside($0).curve == "ITU_R_709_2" && near(playingTime($0), 4) && apart(look(hdr, at: 1), look($0, at: 3)) < 12 } == true, "and so does Merge Videos")
        let moving = run(VideoToGIF(), [hdr]).first?.file
        let gap = moving.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.map { apart(dots(CGImageSourceCreateImageAtIndex($0, 15, nil)), look(hdr, at: 1)) } ?? 255
        print("     as a GIF its frame differs by \(gap)")
        check(gap < 12, "Video to GIF makes a GIF of it that looks much the same")
        check((try? Data(contentsOf: hdr)) != nil && inside(hdr).pictureBytes == was.pictureBytes, "the HDR video is unchanged")
    }

    check(originals.allSatisfy { (try? Data(contentsOf: $0.0)) == $0.1 && $0.1 != nil }, "every video the tools were given is still there, unchanged")

    checkMoreMedia()
    checkInfoSoundAndSubtitles()
}

/// Every sample of a sound file as 16-bit numbers, for telling whether two files hold the same sound.
private func samples(_ url: URL) -> [Int16] {
    guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)
    else { return [] }
    var all: [Int16] = []
    while file.framePosition < file.length, (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let data = buffer.int16ChannelData {
        all += UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength) * Int(file.processingFormat.channelCount))
    }
    return all
}

// MARK: Trimming, cropping, turning, stills, GIFs back to video, and speech

import UniformTypeIdentifiers

/// Videos whose every frame says which it is, for telling exactly where a cut fell: twelve blocks
/// across the middle spell the frame's number in white and black. A white square sits in the top left
/// corner. The sound steps up a note each second: 400 Hz, then 600, then 800.
private enum Reel {
    /// Draws the picture that says `number`.
    static func draw(_ number: Int, on context: CGContext, width: Int, height: Int) {
        let w = CGFloat(width), h = CGFloat(height)
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for bit in 0..<12 {
            let on = (number >> (11 - bit)) & 1 == 1
            context.setFillColor(CGColor(srgbRed: on ? 1 : 0, green: on ? 1 : 0, blue: on ? 1 : 0, alpha: 1))
            context.fill(CGRect(x: CGFloat(bit) * w / 12, y: h / 4, width: w / 12, height: h / 2))
        }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: h * 3 / 4, width: h / 4, height: h / 4))
    }

    @discardableResult
    static func make(
        _ name: String, seconds: Double = 3, width: Int = 320, height: Int = 180, fps: Int = 30, key: Int = 30,
        reorder: Bool = false, turn: CGAffineTransform = .identity, sound: Bool = true
    ) -> URL {
        let url = Fixture.folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let writer = try! AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mov" ? .mov : .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width * height * 8, AVVideoMaxKeyFrameIntervalKey: key, AVVideoAllowFrameReorderingKey: reorder,
            ] as [String: Any],
        ])
        video.transform = turn
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)
        var audio: AVAssetWriterInput?
        if sound {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000,
            ])
            writer.add(input)
            audio = input
        }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let count = Int((seconds * Double(fps)).rounded()), samples = Int(seconds * 44100)
        var drawn = 0, sounded = 0
        var layout = AudioStreamBasicDescription(
            mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &layout, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format
        )
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var phase = 0.0
        while drawn < count || (audio != nil && sounded < samples) {
            var took = false
            if let audio, sounded < samples, audio.isReadyForMoreMediaData {
                let piece = min(4410, samples - sounded)
                var mixed = [Float](repeating: 0, count: piece)
                for index in 0..<piece {
                    phase += 2 * .pi * (400 + 200 * Double((sounded + index) / 44100)) / 44100
                    mixed[index] = Float(sin(phase) * 0.4)
                }
                var block: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: piece * 4, blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil, offsetToData: 0, dataLength: piece * 4, flags: kCMBlockBufferAssureMemoryNowFlag,
                    blockBufferOut: &block
                )
                CMBlockBufferReplaceDataBytes(with: mixed, blockBuffer: block!, offsetIntoDestination: 0, dataLength: piece * 4)
                var buffer: CMSampleBuffer?
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                    allocator: kCFAllocatorDefault, dataBuffer: block!, formatDescription: format!, sampleCount: piece,
                    presentationTimeStamp: CMTime(value: CMTimeValue(sounded), timescale: 44100), packetDescriptions: nil,
                    sampleBufferOut: &buffer
                )
                audio.append(buffer!)
                sounded += piece
                if sounded == samples { audio.markAsFinished() }
                took = true
            }
            if drawn < count, video.isReadyForMoreMediaData, let pool = frames.pixelBufferPool {
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                let buffer = made!
                CVPixelBufferLockBaseAddress(buffer, [])
                let context = CGContext(
                    data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                )!
                draw(drawn, on: context, width: width, height: height)
                CVPixelBufferUnlockBaseAddress(buffer, [])
                frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(drawn), timescale: CMTimeScale(fps)))
                drawn += 1
                if drawn == count { video.markAsFinished() }
                took = true
            }
            if !took { usleep(1000) }
        }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: CMTimeScale(fps)))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return url
    }

    /// The number a picture spells, or nil when it cannot be read.
    static func number(_ image: CGImage?) -> Int? {
        let look = dots(image, side: 48)
        guard look.count == 48 * 48 * 4 else { return nil }
        var number = 0
        for bit in 0..<12 {
            let level = (bright(look, x: bit * 4 + 1, y: 24, side: 48) + bright(look, x: bit * 4 + 2, y: 24, side: 48)) / 2
            guard level < 70 || level > 185 else { return nil }
            number = number << 1 | (level > 185 ? 1 : 0)
        }
        return number
    }

    /// The number a picture file spells.
    static func number(in file: URL) -> Int? {
        number(try? Picture.load(file))
    }

    /// Every frame of a video in the order it is shown: the number it spells and when it is shown.
    static func frames(_ url: URL) -> [(number: Int, time: Double)] {
        let asset = AVURLAsset(url: url)
        guard let track = try? Wait.on({ try await asset.loadTracks(withMediaType: .video).first }), let reader = try? AVAssetReader(asset: asset) else {
            return []
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        var found: [(number: Int, time: Double)] = []
        while let piece = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(piece) else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            let image = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
            )?.makeImage()
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            found.append((number(image) ?? -1, CMSampleBufferGetPresentationTimeStamp(piece).seconds))
        }
        return found.sorted { $0.time < $1.time }
    }

    /// The numbers its frames spell, in the order they are shown.
    static func numbers(_ url: URL?) -> [Int] {
        url.map { frames($0).map(\.number) } ?? []
    }

    /// The numbers from `first` up to but not including `end`.
    static func span(_ first: Int, _ end: Int) -> [Int] { Array(first..<end) }
}

/// Animated GIFs for turning back into video.
private enum Loop {
    /// A GIF whose frames are numbered as a reel's are, each shown for its own time. `clear` leaves the
    /// top right corner of every frame see-through.
    @discardableResult
    static func make(_ name: String, delays: [Double], width: Int = 101, height: Int = 75, clear: Bool = false) -> URL {
        let url = Fixture.folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, delays.count, nil)!
        CGImageDestinationSetProperties(file, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (index, delay) in delays.enumerated() {
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            Reel.draw(index, on: context, width: width, height: height)
            if clear { context.clear(CGRect(x: width - height / 4, y: height * 3 / 4, width: height / 4, height: height / 4)) }
            CGImageDestinationAddImage(file, context.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        CGImageDestinationFinalize(file)
        return url
    }

    /// A GIF put together byte by byte, the way GIFs from elsewhere are often stored: a red frame 160
    /// by 120, then a frame that is only a blue patch, 40 by 40, to lay over the red one.
    static func patched(_ name: String) -> URL {
        func short(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8)] }
        // Dots are written as codes of three bits. The table of codes is cleared after every second
        // dot, so that the codes never grow.
        func packed(_ dots: [UInt8]) -> [UInt8] {
            var codes: [UInt8] = []
            for (index, dot) in dots.enumerated() {
                if index % 2 == 0 { codes.append(4) }
                codes.append(dot)
            }
            codes.append(5)
            var bytes: [UInt8] = [], held: UInt32 = 0, bits: UInt32 = 0
            for code in codes {
                held |= UInt32(code) << bits
                bits += 3
                while bits >= 8 {
                    bytes.append(UInt8(held & 0xFF))
                    held >>= 8
                    bits -= 8
                }
            }
            if bits > 0 { bytes.append(UInt8(held & 0xFF)) }
            var blocks: [UInt8] = [2], at = 0
            while at < bytes.count {
                let count = min(255, bytes.count - at)
                blocks.append(UInt8(count))
                blocks += bytes[at..<at + count]
                at += count
            }
            return blocks + [0]
        }
        var bytes = Array("GIF89a".utf8) + short(160) + short(120) + [0x91, 0, 0]
        bytes += [255, 0, 0, 0, 0, 255, 255, 255, 255, 0, 0, 0]
        bytes += [0x21, 0xF9, 0x04, 0x04, 20, 0, 0, 0, 0x2C] + short(0) + short(0) + short(160) + short(120) + [0]
        bytes += packed([UInt8](repeating: 0, count: 160 * 120))
        bytes += [0x21, 0xF9, 0x04, 0x04, 30, 0, 0, 0, 0x2C] + short(80) + short(40) + short(40) + short(40) + [0]
        bytes += packed([UInt8](repeating: 1, count: 40 * 40))
        bytes.append(0x3B)
        let url = Fixture.folder.appendingPathComponent(name)
        try? Data(bytes).write(to: url)
        return url
    }
}

/// Every stored frame of a video as it lies in the file, not decoded: when it is shown, how many bytes
/// it takes, and whether it is a key frame.
private func stored(_ url: URL) -> [(time: Double, bytes: Int, key: Bool)] {
    let asset = AVURLAsset(url: url)
    guard let track = try? Wait.on({ try await asset.loadTracks(withMediaType: .video).first }), let reader = try? AVAssetReader(asset: asset) else {
        return []
    }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    reader.startReading()
    var found: [(time: Double, bytes: Int, key: Bool)] = []
    while let piece = output.copyNextSampleBuffer() {
        guard CMSampleBufferGetNumSamples(piece) > 0 else { continue }
        let notes = (CMSampleBufferGetSampleAttachmentsArray(piece, createIfNecessary: false) as? [[CFString: Any]])?.first
        found.append((
            CMSampleBufferGetPresentationTimeStamp(piece).seconds, CMSampleBufferGetTotalSampleSize(piece),
            notes?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        ))
    }
    return found
}

/// What a video shows at a moment, as a picture: the way a player shows it, or, with `upright` off,
/// as its frames are stored.
private func frame(_ url: URL?, at seconds: Double, upright: Bool = true) -> CGImage? {
    guard let url else { return nil }
    let frames = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    frames.appliesPreferredTrackTransform = upright
    frames.requestedTimeToleranceBefore = .zero
    frames.requestedTimeToleranceAfter = .zero
    return try? Wait.on { try await frames.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image }
}

/// A part of a picture, counted from its top left corner.
private func part(_ image: CGImage?, _ x: Int, _ y: Int, _ width: Int, _ height: Int) -> CGImage? {
    image?.cropping(to: CGRect(x: x, y: y, width: width, height: height))
}

/// A look as it would be after a turn ("right", "left", "half") or a flip ("sideways", "upside").
private func turnedLook(_ look: [UInt8], _ how: String, side: Int = 24) -> [UInt8] {
    guard look.count == side * side * 4 else { return [] }
    var turned = look
    for row in 0..<side {
        for column in 0..<side {
            let from: (row: Int, column: Int)
            switch how {
            case "right": from = (side - 1 - column, row)
            case "left": from = (column, side - 1 - row)
            case "half": from = (side - 1 - row, side - 1 - column)
            case "sideways": from = (row, side - 1 - column)
            default: from = (side - 1 - row, column)
            }
            for part in 0..<4 { turned[(row * side + column) * 4 + part] = look[(from.row * side + from.column) * 4 + part] }
        }
    }
    return turned
}

/// Which corners of a look are white. The made-up videos have a white square in one corner.
private func whiteCorner(_ look: [UInt8]) -> String {
    let corners = [("top left", 1, 1), ("top right", 22, 1), ("bottom left", 1, 22), ("bottom right", 22, 22)]
    return corners.filter { bright(look, x: $0.1, y: $0.2) > 200 }.map(\.0).joined(separator: " and ")
}

/// The red, green and blue of one dot of a look.
private func colour(_ look: [UInt8], x: Int, y: Int, side: Int = 24) -> (red: Int, green: Int, blue: Int) {
    guard look.count == side * side * 4 else { return (-1, -1, -1) }
    let at = (y * side + x) * 4
    return (Int(look[at]), Int(look[at + 1]), Int(look[at + 2]))
}

/// The names of everything inside a folder, in order.
private func names(in folder: URL?) -> [String] {
    guard let folder else { return [] }
    return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

/// How much memory this program holds, in megabytes.
private func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

/// A sound file whose note steps up each second: 400 Hz, then 600, 800 and 1,000. Its kind goes by
/// its name; `lossless` makes an M4A that loses nothing.
@discardableResult
private func steps(_ name: String, seconds: Double = 4, lossless: Bool = false) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    let ext = url.pathExtension.lowercased()
    var settings: [String: Any] = [AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2]
    if ext == "m4a" {
        settings[AVFormatIDKey] = lossless ? kAudioFormatAppleLossless : kAudioFormatMPEG4AAC
        if lossless { settings[AVEncoderBitDepthHintKey] = 16 } else { settings[AVEncoderBitRateKey] = 128_000 }
    } else {
        settings[AVFormatIDKey] = kAudioFormatLinearPCM
        settings[AVLinearPCMBitDepthKey] = 16
        settings[AVLinearPCMIsFloatKey] = false
        settings[AVLinearPCMIsBigEndianKey] = ext == "aiff" || ext == "aif"
    }
    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    let count = AVAudioFrameCount(seconds * 44100)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
    buffer.frameLength = count
    var phase = 0.0
    for index in 0..<Int(count) {
        phase += 2 * .pi * (400 + 200 * Double(index / 44100)) / 44100
        let value = Float(sin(phase) * 0.4)
        buffer.floatChannelData![0][index] = value
        buffer.floatChannelData![1][index] = value
    }
    do {
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
    } catch {
        print("     could not make \(name): \(error.localizedDescription)")
    }
    return url
}

/// How loud a sound file is between two moments, going by its first channel: 0.28 for the made-up
/// tones, 0 for silence.
private func loud(_ url: URL?, from: Double, to: Double) -> Double {
    guard let url, let file = try? AVAudioFile(forReading: url),
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65536)
    else { return -1 }
    let rate = file.processingFormat.sampleRate
    var all: [Float] = []
    while file.framePosition < file.length, (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData {
        all += UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
    }
    let first = min(Int(from * rate), all.count), last = min(Int(to * rate), all.count)
    guard last > first else { return -1 }
    return sqrt(all[first..<last].reduce(0.0) { $0 + Double($1 * $1) } / Double(last - first))
}

/// Words spoken by the Mac's own voice into a sound file, with /usr/bin/say. Nil when that cannot be
/// done here.
private func spoken(_ name: String, _ words: String) -> URL? {
    let url = Fixture.folder.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    for voice in [["-v", "Samantha"], []] {
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = voice + ["-o", url.path, words]
        say.standardOutput = FileHandle.nullDevice
        say.standardError = FileHandle.nullDevice
        guard (try? say.run()) != nil else { return nil }
        // It is given a minute, then stopped.
        let limit = Date().addingTimeInterval(60)
        while say.isRunning, Date() < limit { usleep(20000) }
        if say.isRunning {
            kill(say.processIdentifier, SIGKILL)
            say.waitUntilExit()
            return nil
        }
        if say.terminationStatus == 0, url.bytes > 1000 { return url }
    }
    return nil
}

/// The lines of a subtitle file: when each goes up and comes down, and its rows of text.
private func cues(_ srt: String) -> [(number: Int, start: Double, end: Double, rows: [String])] {
    func seconds(_ stamp: Substring) -> Double {
        let parts = stamp.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) ?? -1 }
        return parts.count == 3 ? parts[0] * 3600 + parts[1] * 60 + parts[2] : -1
    }
    return srt.components(separatedBy: "\n\n").compactMap { entry in
        let rows = entry.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard rows.count >= 3, let number = Int(rows[0]) else { return nil }
        let times = rows[1].components(separatedBy: " --> ")
        guard times.count == 2 else { return nil }
        return (number, seconds(Substring(times[0])), seconds(Substring(times[1])), Array(rows[2...]))
    }
}

/// Text as bare words: lower case, with nothing but letters and digits.
private func bare(_ text: String) -> String {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
}

/// The made-up files the checks below share.
private struct Shots {
    /// The reel is meant to have a key frame each second. When the Mac's video chip is busy with other
    /// work the system encodes without it, and puts key frames where it pleases; a moment later it
    /// does as asked. So the reel is made again, a few times at most, until it is as meant.
    let reel: URL = {
        var made = Reel.make("reel.mp4")
        for _ in 0..<5 where stored(made).filter(\.key).map(\.time) != [0, 1, 2] {
            sleep(2)
            made = Reel.make("reel.mp4")
        }
        return made
    }()
    let wide = Clip.make("wide.mp4")
    let upright = Clip.make("upright.mov", turn: Clip.upright(height: 360))
    let mute = Clip.make("mute.mp4", sound: .none)
    let eight = Clip.make("eight.mp4", seconds: 8)
    let titled = Clip.make("titled.mov", seconds: 3, width: 1280, height: 720, title: "Check Film")
    let hdr = Clip.bright("hdr.mov")
    let wrong = Fixture.text("not-a-film.mp4", "hello")

    var all: [URL] { [reel, wide, upright, mute, eight, titled, hdr] }
}

func checkMoreMedia() {
    section("Media: trimming, cropping, turning, stills and speech")
    let shots = Shots()
    let kept = shots.all.map { ($0, try? Data(contentsOf: $0)) }
    let keys = stored(shots.reel).filter(\.key).map(\.time)
    print("     reel.mp4: \(Reel.numbers(shots.reel).count) frames, key frames at \(keys)")
    check(Reel.numbers(shots.reel) == Reel.span(0, 90) && keys == [0, 1, 2], "the made-up reel is as meant: 90 numbered frames, a key frame each second")

    checkTimes()
    checkTrimVideo(shots)
    checkCropVideo(shots)
    checkRotateVideo(shots)
    checkVideoFrames(shots)
    checkGIFToVideo(shots)
    checkTrimAudio()
    checkTranscribe(shots)

    check(kept.allSatisfy { (try? Data(contentsOf: $0.0)) == $0.1 && $0.1 != nil }, "every video these tools were given is still there, unchanged")
}

private func checkTimes() {
    let good: [(String, Double)] = [
        ("75", 75), ("62.5", 62.5), ("0:05", 5), ("1:02.5", 62.5), ("1:02:03", 3723), (" 1:2 ", 62), ("1m2s", 62), ("1m 2.5s", 62.5),
        ("90s", 90), ("2m", 120), ("1h2m3s", 3723), ("1h", 3600), ("1 min 30 sec", 90), ("1m30", 90), ("1h30", 5400), ("0", 0),
        ("1:02,5", 62.5), (".5", 0.5), ("2 Minutes", 120), ("1:75", 135),
    ]
    let read = good.map { Clock.read($0.0) }
    check(zip(read, good).allSatisfy { $0 == $1.1 }, "times are read however they are typed: \(good.map(\.0).prefix(8).joined(separator: ", ")) and so on")
    if !zip(read, good).allSatisfy({ $0 == $1.1 }) { print("     read: \(read)") }
    let bad = ["", "abc", "-5", "1:", ":30", "1:2:3:4", "1.5:00", "5x", "1s2m", "1m2m", "ten", "1e5", "1 2", "٣"]
    check(bad.allSatisfy { Clock.read($0) == nil }, "and what is not a time is not taken for one")
    if !bad.allSatisfy({ Clock.read($0) == nil }) { print("     taken for times: \(bad.filter { Clock.read($0) != nil })") }
    let shown = [0, 5, 7.5, 62, 62.25, 3723, 59.999].map { Clock.text($0) }
    check(shown == ["0:00", "0:05", "0:07.5", "1:02", "1:02.25", "1:02:03", "1:00"], "lengths are written as a clock: \(shown.joined(separator: ", "))")
    check(Clock.time(0.7) == CMTime(value: 63000, timescale: 90000) && Clock.time(1001.0 / 30000) == CMTime(value: 3003, timescale: 90000), "a typed time lands exactly on the frame that starts then")
}

private func checkTrimVideo(_ shots: Shots) {
    let tool = TrimVideo(), reel = shots.reel
    let made = watch(tool, [reel], ["from": "0:00.5", "to": "1.5"])
    if let file = made.outputs.first?.file {
        let now = Reel.frames(file)
        print("     0:00.5 to 1.5, exact: frames \(now.first?.number ?? -1) to \(now.last?.number ?? -1), \(now.count) in all, \(playingTime(file)) s, note \"\(made.outputs[0].note)\"")
        check(now.map(\.number) == Reel.span(15, 45), "Trim Video, exact, from 0:00.5 to 1.5 keeps frames 15 to 44 and no others")
        check(zip(now, 0...).allSatisfy { near($0.time, Double($1) / 30, 0.002) }, "each is shown a thirtieth of a second after the last, from nought")
        check(near(playingTime(file), 1, 0.03) && size(file, is: 320, 180) && inside(file).picture == "avc1" && file.pathExtension == "mp4", "it plays for a second, at the same size, as H.264 in an MP4")
        check(made.outputs[0].note == "0:01 long" && made.left == ["reel.mp4"], "the note says the new length, and nothing else is left in the folder")
        let first = tone(file, from: 0.05, to: 0.45), second = tone(file, from: 0.55, to: 0.95)
        print("     sound: \(first.pitch) Hz then \(second.pitch) Hz")
        check(near(first.pitch, 400, 12) && near(second.pitch, 600, 12) && first.level > 0.2, "the sound is cut at the same place: the first note for half a second, then the second")
        check(made.reports.count > 5 && made.reports == made.reports.sorted() && made.reports.last == 1, "progress climbs to the end")
    } else {
        check(false, "Trim Video, exact: \(made.outputs.first?.note ?? "")")
    }
    let head = Reel.numbers(run(tool, [reel], ["to": "0:02"]).first?.file)
    let tail = run(tool, [reel], ["from": "2.5"]).first
    check(head == Reel.span(0, 60) && Reel.numbers(tail?.file) == Reel.span(75, 90) && tail?.note == "0:00.5 long", "an empty start means the start, and an empty end the end")
    let between = run(tool, [reel], ["from": "0.51", "to": "1m"]).first?.file.map { Reel.frames($0) } ?? []
    print("     from 0.51: frames \(between.first?.number ?? -1) to \(between.last?.number ?? -1), the first two shown at \(between.prefix(2).map(\.time))")
    check(between.first?.number == 15 && between.last?.number == 89, "a time between two frames starts with the frame on screen then, and an end past the end is the end")

    // Fast: nothing is saved again, so it starts at a key frame.
    let lying = stored(reel)
    let quick = watch(tool, [reel], ["from": "1.5", "to": "2.5", "cut": "fast"])
    if let file = quick.outputs.first?.file {
        let now = Reel.frames(file)
        let bytes = lying.filter { $0.time >= 0.999 && $0.time < 2.499 }.map(\.bytes).reduce(0, +)
        print("     1.5 to 2.5, fast: frames \(now.first?.number ?? -1) to \(now.last?.number ?? -1), \(playingTime(file)) s, \(inside(file).pictureBytes) bytes of picture against \(bytes) in the original, note \"\(quick.outputs[0].note)\"")
        check(now.map(\.number) == Reel.span(30, 75), "Fast from 1.5 to 2.5 starts at the key frame before, at 1 second: frames 30 to 74")
        check(Int(inside(file).pictureBytes) == bytes && stored(file).first?.key == true && stored(file).count == 45, "the picture is the original's own bytes, not saved again, and opens with a key frame")
        check(near(playingTime(file), 1.5, 0.03) && quick.outputs[0].note == "0:01.5 long, starts 0:00.5 early" && quick.left == ["reel.mp4"], "the note says how long it is and how early it starts")
        let first = tone(file, from: 0.05, to: 0.95), second = tone(file, from: 1.05, to: 1.45)
        check(near(first.pitch, 600, 12) && near(second.pitch, 800, 12), "and the sound starts at the same place")
    } else {
        check(false, "Trim Video, fast: \(quick.outputs.first?.note ?? "")")
    }
    let onKey = run(tool, [reel], ["from": "1", "cut": "fast"]).first
    check(onKey?.note == "0:02 long" && Reel.numbers(onKey?.file) == Reel.span(30, 90), "Fast from a key frame starts on the very frame")
    let shuffled = Reel.make("shuffled.mov", key: 45, reorder: true)
    let order = stored(shuffled)
    print("     shuffled.mov: stored in the order \(order.prefix(8).map { Int(($0.time * 30).rounded()) }), key frames at \(order.filter(\.key).map(\.time))")
    let cut = run(tool, [shuffled], ["from": "2", "cut": "fast"]).first
    print("     fast from 2 seconds: frames \(Reel.numbers(cut?.file).first ?? -1) to \(Reel.numbers(cut?.file).last ?? -1), note \"\(cut?.note ?? "")\"")
    // The encoder does not always put key frames where it was asked to, so the cut is looked for at
    // the last key frame this file really has before two seconds.
    let keyBefore = Int(((order.filter(\.key).map(\.time).filter { $0 <= 2.0001 }.max() ?? 0) * 30).rounded())
    check(order.map(\.time) != order.map(\.time).sorted() && Reel.numbers(cut?.file) == Reel.span(keyBefore, 90) && cut?.file?.pathExtension == "mov", "a MOV whose frames are stored out of order is cut at its key frame too, and stays a MOV")
    check(Reel.numbers(run(tool, [shuffled], ["from": "2", "to": "2.5"]).first?.file) == Reel.span(60, 75), "and exactly, on the very frame")

    // A video that was cut before can start part way into its stored frames, which keep their old times.
    if let before = try? Movie.open(reel), let part = try? Stretch(before, CMTimeRange(start: Clock.time(0.5), end: before.length)) {
        let again = Fixture.folder.appendingPathComponent("cut-before.mp4")
        try? Rewrap.save(part.whole, to: again, as: .mp4, Job(inputs: [], settings: Settings(), folder: Fixture.folder))
        let once = run(tool, [again], ["from": "0.7", "cut": "fast"]).first
        print("     a video that starts at its frame \(Reel.numbers(again).first ?? -1), with \(stored(again).count) stored for \(Reel.numbers(again).count) shown: fast from 0.7 gives frames from \(Reel.numbers(once?.file).first ?? -1), \(once?.file.map { stored($0).count } ?? 0) stored, note \"\(once?.note ?? "")\"")
        check(Reel.numbers(again).first == 15 && stored(again).count > 75, "a video cut before can hold frames from before its start")
        check(Reel.numbers(once?.file) == Reel.span(30, 90) && once?.file.map { stored($0).count } == 60 && once?.note == "0:02 long, starts 0:00.2 early", "Fast finds its true key frame, and takes none from before it")
        check(Reel.numbers(run(tool, [again], ["from": "0.7", "to": "1"]).first?.file) == Reel.span(36, 45), "and exact still cuts on the very frame")
    } else {
        check(false, "a video cut before could not be made")
    }

    for cut in ["exact", "fast"] {
        let side = run(tool, [shots.upright], ["from": "0.5", "to": "1.5", "cut": cut]).first?.file
        let gap = side.map { apart(look(shots.upright, at: 1), look($0, at: playingTime($0) - 0.5)) } ?? 255
        print("     upright, \(cut): shown at \(side.map { videoSize($0) } ?? .zero), \(side.map { playingTime($0) } ?? 0) s, differs by \(gap)")
        check(size(side, is: 360, 640) && gap < 12, "a video held upright stays the right way up (\(cut))")
    }
    check(run(tool, [shots.titled], ["to": "1"]).first?.file.map { inside($0).title } == "Check Film" && run(tool, [shots.titled], ["to": "1", "cut": "fast"]).first?.file.map { inside($0).title } == "Check Film", "the title is kept either way")
    let quiet = run(tool, [shots.mute], ["from": "1"]).first?.file
    check(quiet.map { !hasSound($0) && near(playingTime($0), 1, 0.03) } == true, "a video with no sound works too")
    let wide = run(tool, [shots.hdr], ["from": "0.5", "to": "1.5"]).first?.file
    let was = inside(shots.hdr), now = wide.map { inside($0) } ?? Inside()
    print("     HDR, exact: \(now.picture), \(now.curve), \(now.deep ? "ten" : "eight") bits, \(now.frames) frames, look differs by \(wide.map { apart(look(shots.hdr, at: 1), look($0, at: 0.5)) } ?? 255)")
    check(now.picture == "hvc1" && now.deep && now.curve == was.curve && now.frames == 30 && wide.map { apart(look(shots.hdr, at: 1), look($0, at: 0.5)) < 4 } == true, "an HDR video keeps its ten bits and wide range of light")

    let all = run(tool, [reel], ["from": "0", "to": "10"]).first
    check(all?.note == "Nothing to trim" && all?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: reel)), "times that keep everything give a copy, with the note \"Nothing to trim\"")
    let wants: [([String: String], String)] = [
        (["from": "soon"], "\"soon\" is not a time. Write it like 1:30 or 90."), ([:], "Type where to start, where to end, or both."),
        (["from": "2", "to": "1"], "The end has to come after the start."), (["from": "0:05"], "This video is only 0:03 long, so it cannot start at 0:05."),
        (["to": "0"], "The end cannot be at the very start."), (["from": "1", "to": "1"], "The end has to come after the start."),
    ]
    let said = wants.map { run(tool, [reel], $0.0).first }
    check(zip(said, wants).allSatisfy { $0?.failed == true && $0?.note == $1.1 }, "times that make no sense fail plainly: \(wants.map(\.1).joined(separator: " "))")
    if !zip(said, wants).allSatisfy({ $0?.failed == true && $0?.note == $1.1 }) { print("     said: \(said.map { $0?.note ?? "" })") }
    let mixed = run(tool, [shots.wrong, reel], ["to": "1"])
    check(mixed.count == 2 && mixed[0].failed && mixed[0].note.contains("not a video") && !mixed[1].failed, "a file that is not a video fails with a plain reason and the rest carry on")
    let halted = watch(tool, [shots.eight], ["from": "1"], stopAt: 0.3), early = watch(tool, [shots.eight], ["from": "1", "cut": "fast"], stopAt: 0)
    check(halted.stopped && halted.left.isEmpty && early.stopped && early.left.isEmpty, "stopped, it leaves no half-made file, exact or fast")

    let dozen = (0..<12).map { Reel.make("many-\($0).mp4", seconds: 2, sound: $0 % 3 != 0) }
    for cut in ["exact", "fast"] {
        let settings = ["from": "0.7", "to": "1.6", "cut": cut]
        let together = run(tool, dozen, settings)
        let alone = dozen.map { run(tool, [$0], settings).first }
        let same = together.count == 12 && zip(together, alone).allSatisfy { both, one in
            guard let both = both.file, let one = one?.file else { return false }
            return Reel.numbers(both) == Reel.numbers(one) && near(playingTime(both), playingTime(one), 0.001) && hasSound(both) == hasSound(one)
        }
        check(same && Reel.numbers(together.first?.file) == (cut == "exact" ? Reel.span(21, 48) : Reel.span(0, 48)), "a dozen videos trimmed at once (\(cut)) come out as each does alone")
    }
}

private func checkCropVideo(_ shots: Shots) {
    let tool = CropVideo(), wide = shots.wide
    let sizes: [(CGSize, Double, Double, String, CGRect)] = [
        (CGSize(width: 1920, height: 1080), 1, 1, "middle", CGRect(x: 420, y: 0, width: 1080, height: 1080)),
        (CGSize(width: 1080, height: 1920), 4, 5, "start", CGRect(x: 0, y: 0, width: 1080, height: 1350)),
        (CGSize(width: 1080, height: 1920), 4, 5, "end", CGRect(x: 0, y: 570, width: 1080, height: 1350)),
        (CGSize(width: 853, height: 480), 9, 16, "end", CGRect(x: 583, y: 0, width: 270, height: 480)),
        (CGSize(width: 640, height: 360), 9, 16, "middle", CGRect(x: 219, y: 0, width: 202, height: 360)),
        (CGSize(width: 641, height: 361), 16, 9, "middle", CGRect(x: 1, y: 1, width: 640, height: 360)),
    ]
    let parts = sizes.map { CropVideo.part(of: $0.0, wide: $0.1, tall: $0.2, keep: $0.3) }
    check(parts == sizes.map(\.4), "Crop Video works out the part to keep: as much as fits, with whole, even sides")
    if parts != sizes.map(\.4) { print("     parts: \(parts)") }

    let was = inside(wide), whole = frame(wide, at: 1)
    let made = watch(tool, [wide])
    if let file = made.outputs.first?.file {
        let now = inside(file)
        let gap = apart(dots(part(whole, 140, 0, 360, 360)), look(file, at: 1)), stray = apart(dots(part(whole, 0, 0, 360, 360)), look(file, at: 1))
        print("     640 by 360 to a square: \(videoSize(file)), \(now.frames) frames, \(playingTime(file)) s, differs from the middle of the original by \(gap) and from its left by \(stray), note \"\(made.outputs[0].note)\"")
        check(size(file, is: 360, 360) && file.pathExtension == "mp4" && now.picture == "avc1" && now.frames == 60 && near(playingTime(file), 2, 0.03), "a 640 by 360 video becomes a square 360 by 360, with every frame")
        check(gap < 12 && stray > gap * 2, "it shows the middle of the picture, and not some other part")
        check(now.sound == "aac " && now.soundBytes == was.soundBytes && near(tone(file).pitch, 440, 5), "the sound is kept as it was, not saved again")
        check(made.outputs[0].note == "360 × 360" && made.left == ["wide.mp4"] && made.reports.last == 1, "the note says the new size, and nothing else is left in the folder")
    } else {
        check(false, "Crop Video: \(made.outputs.first?.note ?? "")")
    }
    let left = run(tool, [wide], ["keep": "start"]).first?.file, right = run(tool, [wide], ["keep": "end"]).first?.file
    let gaps = [apart(dots(part(whole, 0, 0, 360, 360)), left.map { look($0, at: 1) } ?? []), apart(dots(part(whole, 280, 0, 360, 360)), right.map { look($0, at: 1) } ?? [])]
    print("     keeping the start differs from the left of the original by \(gaps[0]), the end from its right by \(gaps[1])")
    check(gaps[0] < 12 && left.map { whiteCorner(look($0, at: 1)) } == "top left", "Start keeps the left of a wide picture, white corner and all")
    check(gaps[1] < 12 && right.map { whiteCorner(look($0, at: 1)) } == "", "End keeps the right")
    for (shape, width, height) in [("9:16", 202, 360), ("4:5", 288, 360), ("4:3", 480, 360)] {
        let shaped = run(tool, [wide], ["shape": shape]).first?.file
        let gap = apart(dots(part(whole, (640 - width) / 2, 0, width, height)), shaped.map { look($0, at: 1) } ?? [])
        check(size(shaped, is: width, height) && gap < 12, "\(shape) makes it \(width) by \(height)")
    }
    let same = run(tool, [wide], ["shape": "16:9"]).first
    check(same?.note == "Already that shape" && same?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: wide)), "a video that has the shape already is copied, with the note \"Already that shape\"")

    // Held upright, the picture is 360 by 640 with its white corner at the top right.
    let tall = frame(shots.upright, at: 1)
    let top = run(tool, [shots.upright], ["keep": "start"]).first?.file, bottom = run(tool, [shots.upright], ["keep": "end"]).first?.file
    let ups = [apart(dots(part(tall, 0, 0, 360, 360)), top.map { look($0, at: 1) } ?? []), apart(dots(part(tall, 0, 280, 360, 360)), bottom.map { look($0, at: 1) } ?? [])]
    print("     upright: the start differs from the top of the original by \(ups[0]), the end from its bottom by \(ups[1])")
    check(size(top, is: 360, 360) && ups[0] < 12 && top.map { whiteCorner(look($0, at: 1)) } == "top right", "Start keeps the top of a video held upright, the right way up")
    check(size(bottom, is: 360, 360) && ups[1] < 12 && bottom.map { whiteCorner(look($0, at: 1)) } == "", "End keeps the bottom")
    let across = run(tool, [shots.upright], ["shape": "16:9"]).first?.file
    check(size(across, is: 360, 202) && apart(dots(part(tall, 0, 219, 360, 202)), across.map { look($0, at: 1) } ?? []) < 12, "16:9 of an upright video is 360 by 202, from its middle")
    check(across.map { apart(look($0, at: 1), dots(frame($0, at: 1, upright: false))) < 1 } == true, "the new video is stored the right way up, with no turn left for a player to make")
    check(run(tool, [shots.upright], ["shape": "9:16"]).first?.note == "Already that shape", "and 9:16 is the shape it has already")

    let bright = run(tool, [shots.hdr]).first?.file
    let hdr = bright.map { apart(dots(part(frame(shots.hdr, at: 1), 280, 0, 720, 720)), look($0, at: 1)) } ?? 255
    print("     HDR: \(bright.map { inside($0).curve } ?? ""), differs by \(hdr)")
    check(size(bright, is: 720, 720) && bright.map { inside($0).curve } == "ITU_R_709_2" && hdr < 12, "an HDR video is cropped and brought to the plain range")
    check(run(tool, [shots.titled]).first?.file.map { inside($0).title == "Check Film" && videoSize($0) == CGSize(width: 720, height: 720) } == true, "the title is kept")
    check(run(tool, [shots.mute]).first?.file.map { !hasSound($0) && near(playingTime($0), 2, 0.03) } == true, "a video with no sound works too")
    let mixed = run(tool, [shots.wrong, wide])
    check(mixed.count == 2 && mixed[0].failed && mixed[0].note.contains("not a video") && !mixed[1].failed, "a file that is not a video fails with a plain reason and the rest carry on")
    let halted = watch(tool, [shots.eight], stopAt: 0.3)
    check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")

    let dozen = (0..<12).map { Clip.make("crop-\($0).mp4", seconds: 1, width: 320 + $0 * 16, height: 180, busy: false, sound: $0 % 2 == 0 ? .aac : .none) }
    let together = run(tool, dozen, ["keep": "end"]), alone = dozen.map { run(tool, [$0], ["keep": "end"]).first }
    let same12 = together.count == 12 && zip(together, alone).allSatisfy { both, one in
        guard let both = both.file, let one = one?.file else { return false }
        return videoSize(both) == CGSize(width: 180, height: 180) && inside(both).frames == 30 && hasSound(both) == hasSound(one)
            && apart(look(both, at: 0.5), look(one, at: 0.5)) < 1
    }
    check(same12, "a dozen videos cropped at once come out as each does alone")
}

private func checkRotateVideo(_ shots: Shots) {
    let tool = RotateVideo(), wide = shots.wide
    let was = inside(wide), before = look(wide, at: 1)
    check(whiteCorner(before) == "top left" && size(wide, is: 640, 360), "the made-up video has its white corner at the top left")

    // A turn alone: only the file's note of which way up it goes changes.
    for (turn, width, height, corner) in [("right", 360, 640, "top right"), ("left", 360, 640, "bottom left"), ("half", 640, 360, "bottom right")] {
        let made = watch(tool, [wide], ["turn": turn])
        let file = made.outputs.first?.file, now = file.map { inside($0) } ?? Inside()
        let after = file.map { look($0, at: 1) } ?? []
        print("     \(turn): players show \(file.map { videoSize($0) } ?? .zero), white corner \(whiteCorner(after)), differs from the original turned by \(apart(after, turnedLook(before, turn))), \(now.pictureBytes) bytes of picture against \(was.pictureBytes)")
        check(size(file, is: width, height) && whiteCorner(after) == corner, "Rotate Video, \(turn): players show it \(width) by \(height), and a frame read back has the white corner at the \(corner)")
        check(apart(after, turnedLook(before, turn)) < 1, "the whole frame is the original's, turned")
        check(now.pictureBytes == was.pictureBytes && now.soundBytes == was.soundBytes && now.frames == 60 && file?.pathExtension == "mp4" && made.left == ["wide.mp4"], "nothing is saved again: the picture and sound are the original's own bytes, in an MP4")
    }
    // A video that is already turned: the new turn is added to its own.
    let up = shots.upright
    for (turn, width, height, corner) in [("right", 640, 360, "bottom right"), ("left", 640, 360, "top left"), ("half", 360, 640, "bottom left")] {
        let file = run(tool, [up], ["turn": turn]).first?.file
        let after = file.map { look($0, at: 1) } ?? []
        check(size(file, is: width, height) && whiteCorner(after) == corner && apart(after, turnedLook(look(up, at: 1), turn)) < 1 && file.map { inside($0).pictureBytes } == inside(up).pictureBytes && file?.pathExtension == "mov", "a video held upright, turned \(turn), is \(width) by \(height) with its corner at the \(corner), untouched, still a MOV")
    }
    let round = run(tool, [wide], ["turn": "right"]).first?.file.flatMap { run(tool, [$0], ["turn": "left"]).first?.file }
    check(round.map { apart(look($0, at: 1), before) < 0.001 && videoSize($0) == CGSize(width: 640, height: 360) } == true, "right and then left is back where it started")

    // A flip: the picture is drawn again, so that every player shows it flipped.
    let flips: [(String, String, Int, Int, String, [String])] = [
        ("none", "sideways", 640, 360, "top right", ["sideways"]), ("none", "upside", 640, 360, "bottom left", ["upside"]),
        ("right", "sideways", 360, 640, "top left", ["right", "sideways"]), ("left", "upside", 360, 640, "top left", ["left", "upside"]),
        ("half", "sideways", 640, 360, "bottom left", ["half", "sideways"]),
    ]
    for (turn, flip, width, height, corner, steps) in flips {
        let made = run(tool, [wide], ["turn": turn, "flip": flip]).first
        let file = made?.file, now = file.map { inside($0) } ?? Inside()
        let after = file.map { look($0, at: 1) } ?? []
        let meant = steps.reduce(before) { turnedLook($0, $1) }
        print("     turn \(turn), flip \(flip): \(file.map { videoSize($0) } ?? .zero), white corner \(whiteCorner(after)), differs by \(apart(after, meant))")
        check(size(file, is: width, height) && whiteCorner(after) == corner && apart(after, meant) < 12, "turn \(turn) with flip \(flip) is \(width) by \(height) with the white corner at the \(corner)")
        check(file.map { apart(after, dots(frame($0, at: 1, upright: false))) < 1 } == true && now.picture == "avc1" && now.frames == 60 && now.soundBytes == was.soundBytes && made?.note == "Saved again to flip it", "the flip is in the picture itself, saved again, with the sound as it was")
    }
    let both = run(tool, [up], ["turn": "none", "flip": "sideways"]).first?.file
    check(size(both, is: 360, 640) && both.map { whiteCorner(look($0, at: 1)) } == "top left" && both.map { apart(look($0, at: 1), turnedLook(look(up, at: 1), "sideways")) < 12 } == true, "a video held upright is flipped the way it is shown")

    let points: [(String, String, CGPoint)] = [("right", "none", CGPoint(x: 360, y: 0)), ("left", "none", CGPoint(x: 0, y: 640)), ("half", "none", CGPoint(x: 640, y: 360)), ("none", "sideways", CGPoint(x: 640, y: 0)), ("right", "upside", CGPoint(x: 360, y: 640))]
    check(points.allSatisfy { CGPoint.zero.applying(RotateVideo.move(CGSize(width: 640, height: 360), .identity, turning: $0.0, flipping: $0.1)) == $0.2 }, "the top left corner of a 640 by 360 picture goes where each turn and flip should send it")

    let hdr = run(tool, [shots.hdr], ["turn": "left"]).first?.file
    check(size(hdr, is: 720, 1280) && hdr.map { inside($0).pictureBytes == inside(shots.hdr).pictureBytes && inside($0).curve == inside(shots.hdr).curve && inside($0).deep } == true, "an HDR video is turned untouched, wide range and all")
    let flipped = run(tool, [shots.hdr], ["turn": "none", "flip": "upside"]).first?.file
    let gap = flipped.map { apart(look($0, at: 1), turnedLook(look(shots.hdr, at: 1), "upside")) } ?? 255
    print("     HDR flipped: \(flipped.map { inside($0).curve } ?? ""), differs by \(gap)")
    check(flipped.map { inside($0).curve } == "ITU_R_709_2" && gap < 12, "flipped, it is brought to the plain range")
    check(run(tool, [shots.titled]).first?.file.map { inside($0).title } == "Check Film" && run(tool, [shots.titled], ["flip": "upside"]).first?.file.map { inside($0).title } == "Check Film", "the title is kept either way")
    check(run(tool, [shots.mute], ["turn": "half"]).first?.file.map { !hasSound($0) && near(playingTime($0), 2, 0.03) } == true, "a video with no sound works too")
    check(run(tool, [wide], ["turn": "none"]).first.map { $0.failed && $0.note == "Choose a turn or a flip first." } == true, "no turn and no flip is refused plainly")
    let mixed = run(tool, [shots.wrong, wide])
    check(mixed.count == 2 && mixed[0].failed && mixed[0].note.contains("not a video") && !mixed[1].failed, "a file that is not a video fails with a plain reason and the rest carry on")
    let halted = watch(tool, [shots.eight], ["flip": "sideways"], stopAt: 0.3), early = watch(tool, [shots.eight], stopAt: 0)
    check(halted.stopped && halted.left.isEmpty && early.stopped && early.left.isEmpty, "stopped, it leaves no half-made file, flipping or only turning")

    let dozen = (0..<12).map { Clip.make("turn-\($0).mp4", seconds: 1, width: 320 + $0 * 16, height: 180, busy: false, sound: $0 % 2 == 0 ? .aac : .none) }
    for settings in [["turn": "right"], ["turn": "right", "flip": "upside"]] {
        let together = run(tool, dozen, settings), alone = dozen.map { run(tool, [$0], settings).first }
        let same = together.count == 12 && zip(zip(together, alone), dozen).allSatisfy { made, original in
            guard let both = made.0.file, let one = made.1?.file else { return false }
            return videoSize(both) == CGSize(width: 180, height: videoSize(original).width) && inside(both).frames == 30 && hasSound(both) == hasSound(original)
                && apart(look(both, at: 0.5), look(one, at: 0.5)) < 1
        }
        check(same, "a dozen videos turned at once\(settings.count > 1 ? " and flipped" : "") come out as each does alone")
    }
}

private func checkVideoFrames(_ shots: Shots) {
    let tool = VideoFrames(), reel = shots.reel
    let named = [VideoFrames.name(5, length: 60, fine: false), VideoFrames.name(65, length: 600, fine: false), VideoFrames.name(3725, length: 7300, fine: false), VideoFrames.name(5.0333, length: 60, fine: true), VideoFrames.name(599.5, length: 36000, fine: true)]
    check(named == ["0m05s", "01m05s", "1h02m05s", "0m05.033s", "00h09m59.500s"], "Grab Frames names a still by its time: \(named.joined(separator: ", "))")
    let whens = [VideoFrames.moments("second", length: 3), VideoFrames.moments("5-seconds", length: 12.5), VideoFrames.moments("10-seconds", length: 9), VideoFrames.moments("ten", length: 20)]
    check(whens == [[0, 1, 2], [0, 5, 10], [0], [1, 3, 5, 7, 9, 11, 13, 15, 17, 19]], "and works out the moments to take them at")

    let made = watch(tool, [reel])
    let folder = made.outputs.first?.file
    let stills = names(in: folder)
    print("     every second of a 3 second video: \(stills), note \"\(made.outputs.first?.note ?? "")\"")
    check(folder?.lastPathComponent == "reel" && folder?.isFolder == true && stills == ["reel 0m00s.png", "reel 0m01s.png", "reel 0m02s.png"], "every second of a 3 second video makes a folder with three stills, each named with its time")
    check(stills.map { Reel.number(in: folder!.appendingPathComponent($0)) } == [0, 30, 60], "each is the very frame on screen at that time: numbers 0, 30 and 60")
    check(stills.allSatisfy { Picture.size(folder!.appendingPathComponent($0)).map { $0.width == 320 && $0.height == 180 } == true && opening(folder!.appendingPathComponent($0), 3, skip: 1) == "PNG" }, "each is a PNG the size of the video")
    check(made.outputs.first?.note == "3 stills" && made.left.count == 4 && made.reports.last == 1, "the note counts them, and the folder holds nothing else")

    let every = run(tool, [reel], ["every": "frame"]).first
    let all = names(in: every?.file)
    let numbers = all.map { Reel.number(in: every!.file!.appendingPathComponent($0)) }
    print("     every frame: \(all.count) stills, from \(all.first ?? "") to \(all.last ?? "")")
    check(all.count == 90 && numbers == Reel.span(0, 90).map { Optional($0) } && every?.note == "90 stills", "every frame makes one still for each of the 90 frames, in order")
    check(all.first == "reel 0m00.000s.png" && all.dropFirst().first == "reel 0m00.033s.png" && all.last == "reel 0m02.967s.png", "named to the thousandth of a second")
    let ten = run(tool, [reel], ["every": "ten"]).first
    let spread = names(in: ten?.file)
    check(spread.map { Reel.number(in: ten!.file!.appendingPathComponent($0)) } == [4, 13, 22, 31, 40, 49, 58, 67, 76, 85] && spread.first == "reel 0m00.150s.png" && ten?.note == "10 stills", "ten in all are spread evenly through the video")
    let fives = run(tool, [shots.eight], ["every": "5-seconds"]).first, tens = run(tool, [shots.eight], ["every": "10-seconds"]).first
    check(names(in: fives?.file) == ["eight 0m00s.png", "eight 0m05s.png"] && names(in: tens?.file) == ["eight 0m00s.png"] && tens?.note == "1 still", "every 5 seconds of 8 makes two stills, and every 10 makes one")
    let few = Reel.make("few.mp4", seconds: 1, fps: 4, sound: false)
    let short = run(tool, [few], ["every": "ten"]).first
    check(names(in: short?.file).map { Reel.number(in: short!.file!.appendingPathComponent($0)) } == [0, 1, 2, 3] && short?.note == "4 stills", "a video with only four frames gives four stills, not the same ones over again")

    let jpeg = run(tool, [shots.wide], ["format": "jpeg"]).first, png = run(tool, [shots.wide]).first
    let small = names(in: jpeg?.file)
    print("     as JPEG \(Bytes.text(jpeg?.file?.bytes ?? 0)), as PNG \(Bytes.text(png?.file?.bytes ?? 0))")
    check(small == ["wide 0m00s.jpg", "wide 0m01s.jpg"] && small.allSatisfy { opening(jpeg!.file!.appendingPathComponent($0), 2) == "\u{FF}\u{D8}" } && (jpeg?.file?.bytes ?? 0) < (png?.file?.bytes ?? 0) / 2, "JPEG stills are real JPEGs, less than half the size")
    if let folder = png?.file, let frames = run(tool, [shots.wide], ["every": "frame"]).first?.file {
        let still = dots(try? Picture.load(folder.appendingPathComponent("wide 0m01s.png")))
        let same = dots(try? Picture.load(frames.appendingPathComponent("wide 0m01.000s.png"))), other = dots(try? Picture.load(frames.appendingPathComponent("wide 0m00.500s.png")))
        print("     a still differs from what a player shows by \(apart(still, look(shots.wide, at: 1))), from the same frame taken the other way by \(apart(still, same)), from another frame by \(apart(still, other))")
        check(apart(still, look(shots.wide, at: 1)) < 2 && apart(still, same) < 2 && apart(still, other) > 4, "a still has the colours a player shows, whichever way it was taken")
    } else {
        check(false, "stills of wide.mp4 could not be taken")
    }

    for kind in ["second", "frame"] {
        let side = run(tool, [shots.upright], ["every": kind]).first?.file
        let name = kind == "second" ? "upright 0m01s.png" : "upright 0m01.000s.png"
        let still = side.map { $0.appendingPathComponent(name) }
        let seen = dots(still.flatMap { try? Picture.load($0) })
        print("     upright, every \(kind): \(still.flatMap { Picture.size($0) }.map { "\($0.width) by \($0.height)" } ?? "nothing"), white corner \(whiteCorner(seen)), differs by \(apart(seen, look(shots.upright, at: 1)))")
        check(still.flatMap { Picture.size($0) }.map { $0.width == 360 && $0.height == 640 } == true && whiteCorner(seen) == "top right" && apart(seen, look(shots.upright, at: 1)) < 2, "a video held upright gives upright stills (every \(kind))")
        let light = run(tool, [shots.hdr], ["every": kind]).first?.file.map { $0.appendingPathComponent(kind == "second" ? "hdr 0m01s.png" : "hdr 0m01.000s.png") }
        let gap = apart(dots(light.flatMap { try? Picture.load($0) }), look(shots.hdr, at: 1))
        print("     HDR, every \(kind): differs from what a player shows by \(gap)")
        check(gap < 12, "an HDR video gives stills that look as a player shows it (every \(kind))")
    }

    let twin = Reel.make("reel.mov", seconds: 1)
    let pair = run(tool, [reel, twin], ["every": "ten"])
    let firsts = pair.map { made in names(in: made.file).first.flatMap { Reel.number(in: made.file!.appendingPathComponent($0)) } ?? -1 }
    check(pair.count == 2 && Set(pair.compactMap { $0.file?.lastPathComponent }) == ["reel", "reel 2"] && firsts == [4, 1] && pair.allSatisfy { names(in: $0.file).count == 10 }, "two videos with the same name get a folder each, with their own stills")
    let mixed = run(tool, [shots.wrong, reel])
    check(mixed.count == 2 && mixed[0].failed && mixed[0].note.contains("not a video") && !mixed[1].failed, "a file that is not a video fails with a plain reason and the rest carry on")
    let halted = watch(tool, [shots.eight], ["every": "frame"], stopAt: 0.3), timed = watch(tool, [Reel.make("minute.mp4", seconds: 40, fps: 10, sound: false)], stopAt: 0.3)
    check(halted.stopped && halted.left.isEmpty && timed.stopped && timed.left.isEmpty, "stopped part way, it leaves no folder behind, every frame or every second")

    // Memory: a still is saved and let go before the next is read, however many there are.
    var most: [Double] = [], took = 0.0
    for film in [Clip.make("short.mov", seconds: 1, width: 1280, height: 720), Clip.make("longer.mov", seconds: 6, width: 1280, height: 720)] {
        let folder = scratch.appendingPathComponent("out/frames-memory-\(most.count)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let before = footprint(), began = Date()
        var peak = before
        let job = Job(inputs: [film], settings: Settings(for: tool.options, ["every": "frame"]), folder: folder, report: { _, _ in peak = max(peak, footprint()) })
        let made = try? tool.run(job)
        most.append(peak - before)
        took = Date().timeIntervalSince(began)
        if most.count == 2 { check(made?.first?.note == "180 stills", "six seconds of 720p video gives 180 stills") }
    }
    print("     memory grew by \(Int(most[0])) MB for 30 stills of 720p and by \(Int(most[1])) MB for 180, which took \(String(format: "%.1f", took)) seconds")
    check(most[1] < most[0] + 40, "taking six times as many stills takes no more memory")

    let dozen = (0..<12).map { Reel.make("stills-\($0).mp4", seconds: 1, fps: 10 + $0, sound: false) }
    let together = run(tool, dozen, ["every": "frame"]), alone = dozen.map { run(tool, [$0], ["every": "frame"]).first }
    let same = together.count == 12 && zip(together, alone).enumerated().allSatisfy { index, made in
        guard let both = made.0.file, let one = made.1?.file else { return false }
        let files = names(in: both)
        return files.count == 10 + index && files == names(in: one)
            && files.map { Reel.number(in: both.appendingPathComponent($0)) } == Reel.span(0, 10 + index).map { Optional($0) }
    }
    check(same, "a dozen videos done at once each get their own folder, with the stills each gets alone")
}

private func checkGIFToVideo(_ shots: Shots) {
    let tool = GIFToVideo()
    let delays = [0.1, 0.25, 0.5, 0.07]
    let count = Loop.make("count.gif", delays: delays)
    let found = animation(count)
    check(found.count == 4 && found.width == 101 && found.height == 75 && zip(found.delays, delays).allSatisfy { near($0, $1, 0.001) }, "the made-up GIF is as meant: four frames with times of their own, 101 by 75")
    check(tool.accepts == [.gif] && FileList.gather([count, shots.wide, Fixture.photo("still.png", width: 100, height: 80, kind: .png)], kinds: tool.accepts) == [count], "GIF to Video takes GIFs and nothing else")

    let made = watch(tool, [count], ["loops": "1"])
    if let file = made.outputs.first?.file {
        let now = Reel.frames(file)
        print("     four frames shown for \(delays): \(now.map(\.number)) at \(now.map(\.time)), \(playingTime(file)) s in all, \(videoSize(file)), \(inside(file).picture), note \"\(made.outputs[0].note)\"")
        check(now.map(\.number) == [0, 1, 2, 3] && zip(now.map(\.time), [0, 0.1, 0.35, 0.85]).allSatisfy { near($0, $1, 0.001) }, "each frame goes up when the GIF shows it: at 0, 0.1, 0.35 and 0.85 seconds")
        check(near(playingTime(file), 0.92, 0.005), "and the last stays up for its own time, 0.92 seconds in all")
        check(size(file, is: 102, 76) && inside(file).picture == "avc1" && file.pathExtension == "mp4" && opening(file, 4, skip: 4) == "ftyp" && !hasSound(file), "it is an H.264 MP4, with its odd sides made even: 102 by 76")
        if let source = CGImageSourceCreateWithURL(count as CFURL, nil) {
            let gaps = [(1, 0.2), (2, 0.6)].map { apart(dots(CGImageSourceCreateImageAtIndex(source, $0.0, nil)), look(file, at: $0.1)) }
            let own = colour(look(file, at: 0.6), x: 12, y: 3), meant = colour(dots(CGImageSourceCreateImageAtIndex(source, 2, nil)), x: 12, y: 3)
            print("     frames differ from the GIF's by \(gaps); its blue is \(meant), the video's \(own)")
            check(gaps.allSatisfy { $0 < 3 } && abs(own.red - meant.red) < 8 && abs(own.green - meant.green) < 8 && abs(own.blue - meant.blue) < 8, "the video has the GIF's own colours")
        }
        check(made.outputs[0].note == "4 frames, 0:00.92 long" && made.left == ["count.mp4"] && made.reports.last == 1, "the note says how many frames and how long, and nothing else is left in the folder")
    } else {
        check(false, "GIF to Video: \(made.outputs.first?.note ?? "")")
    }
    let thrice = run(tool, [count], ["loops": "3"]).first
    let rounds = thrice?.file.map { Reel.frames($0) } ?? []
    check(rounds.map(\.number) == [0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3] && near(rounds.last?.time ?? 0, 0.92 * 2 + 0.85, 0.001) && thrice?.file.map { near(playingTime($0), 2.76, 0.005) } == true && thrice?.note == "12 frames, 0:02.76 long", "played three times it has the frames three times over and lasts 2.76 seconds")
    check(tool.options[0].start == "1" && run(tool, [count]).first?.file.map { near(playingTime($0), 0.92, 0.005) } == true && run(tool, [count], ["loops": "99"]).first?.file.map { near(playingTime($0), 9.2, 0.01) } == true, "left alone it plays once, and never more than ten times")

    let holed = Loop.make("holed.gif", delays: [0.2, 0.2], width: 120, height: 80, clear: true)
    let through = CGImageSourceCreateWithURL(holed as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    let onWhite = run(tool, [holed]).first?.file
    let corner = colour(onWhite.map { look($0, at: 0.1) } ?? [], x: 22, y: 1)
    print("     a see-through corner (alpha \(through.map { "\($0.alphaInfo.rawValue)" } ?? "?")) comes out \(corner)")
    check(through.map { $0.alphaInfo != .none && $0.alphaInfo != .noneSkipLast && $0.alphaInfo != .noneSkipFirst } == true && corner.red > 235 && corner.green > 235 && corner.blue > 235, "see-through parts of a GIF go on white")
    check(onWhite.map { Reel.numbers($0) } == [0, 1] && size(onWhite, is: 120, 80), "and the rest of the picture is as it was")

    // A GIF as they are often stored: later frames hold only the part that changed.
    let patched = Loop.patched("patched.gif")
    let laid = run(tool, [patched]).first
    let first = laid?.file.map { look($0, at: 0.1) } ?? [], second = laid?.file.map { look($0, at: 0.35) } ?? []
    print("     a hand-made GIF of \(animation(patched).count) frames: \(laid?.note ?? ""); first frame \(colour(first, x: 15, y: 12)) in the middle, second \(colour(second, x: 15, y: 12)) there and \(colour(second, x: 3, y: 3)) at the edge")
    check(laid?.failed == false && colour(first, x: 15, y: 12).red > 200 && colour(first, x: 15, y: 12).blue < 60, "a GIF whose second frame is only a patch: the first frame is all red")
    check(colour(second, x: 15, y: 12).blue > 200 && colour(second, x: 15, y: 12).red < 60 && colour(second, x: 3, y: 3).red > 200 && colour(second, x: 3, y: 3).blue < 60 && laid?.file.map { near(playingTime($0), 0.5, 0.005) } == true, "and the second is the blue patch laid over the red, not the patch alone")

    let quick = Loop.make("quick.gif", delays: [0, 0.01, 0.02, 0.03])
    let paced = run(tool, [quick]).first?.file.map { Reel.frames($0).map(\.time) } ?? []
    print("     a GIF that asks for \(animation(quick).delays) seconds a frame: frames at \(paced)")
    check(zip(paced, [0, 0.1, 0.2, 0.22]).allSatisfy { near($0, $1, 0.001) } && paced.count == 4, "frames that ask for no time at all are given a tenth of a second, as browsers give them")
    let single = run(tool, [Loop.make("single.gif", delays: [0.3])], ["loops": "2"]).first
    check(single?.file.map { near(playingTime($0), 2, 0.005) && Reel.numbers($0) == [0, 0] } == true, "a GIF that does not move is shown for a second each time round")

    if let gif = run(VideoToGIF(), [shots.wide], ["fps": "10", "width": "320"]).first?.file {
        let back = run(tool, [gif]).first?.file
        let times = back.map { Reel.frames($0).map(\.time) } ?? []
        let gap = back.map { apart(look($0, at: 1.05), look(shots.wide, at: 1)) } ?? 255
        print("     a video made into a GIF and back: \(times.count) frames, \(back.map { playingTime($0) } ?? 0) s, differs from the first video by \(gap)")
        check(times.count == 20 && zip(times, 0...).allSatisfy { near($0, Double($1) / 10, 0.001) } && back.map { near(playingTime($0), 2, 0.005) } == true && size(back, is: 320, 180) && gap < 12, "a GIF made by Video to GIF comes back as a video of the same length that looks the same")
    }
    let fake = Fixture.text("fake.gif", "GIF89a but not really")
    let bad = run(tool, [fake, count])
    check(bad.count == 2 && bad[0].failed && bad[0].note == "This is not a GIF that can be opened." && !bad[1].failed, "a file that is not a GIF fails with a plain reason and the rest carry on")
    let before = try? Data(contentsOf: count)
    let big = Loop.make("big.gif", delays: [Double](repeating: 0.05, count: 80), width: 320, height: 180)
    let halted = watch(tool, [big], ["loops": "5"], stopAt: 0.3)
    check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")

    let dozen = (0..<12).map { Loop.make("round-\($0).gif", delays: [Double](repeating: 0.04 + Double($0) / 100, count: 5 + $0), width: 100 + $0 * 3, height: 60) }
    let together = run(tool, dozen, ["loops": "2"]), alone = dozen.map { run(tool, [$0], ["loops": "2"]).first }
    let same = together.count == 12 && zip(together, alone).enumerated().allSatisfy { index, made in
        guard let both = made.0.file, let one = made.1?.file else { return false }
        let frames = Reel.frames(both)
        return frames.map(\.number) == Reel.span(0, 5 + index) + Reel.span(0, 5 + index) && frames.map(\.time) == Reel.frames(one).map(\.time)
            && near(playingTime(both), Double(2 * (5 + index)) * (0.04 + Double(index) / 100), 0.005) && videoSize(both) == videoSize(one)
    }
    check(same, "a dozen GIFs done at once come out as each does alone")
    check((try? Data(contentsOf: count)) == before && before != nil, "the GIF it was given is unchanged")
}

private func checkTrimAudio() {
    let tool = TrimAudio()
    let wave = steps("steps.wav"), packed = steps("steps.m4a"), old = steps("steps.aiff"), exact = steps("lossless.m4a", lossless: true)
    let whole = samples(wave)
    let before = [wave, packed, old, exact].map { try? Data(contentsOf: $0) }
    check(whole.count == 4 * 44100 * 2 && inside(exact).sound == "alac" && near(tone(wave, from: 2.1, to: 2.9).pitch, 800, 5), "the made-up sounds are as meant: four notes of a second each, one file an M4A that loses nothing")

    let made = watch(tool, [wave], ["from": "1", "to": "2.5"])
    if let file = made.outputs.first?.file {
        let now = inside(file), kept = samples(file)
        print("     WAV from 1 to 2.5: \(kept.count / 2) samples, \(playingTime(file)) s, \(now.sound) \(now.depth) bits, note \"\(made.outputs[0].note)\"")
        check(file.pathExtension == "wav" && opening(file) == "RIFF" && now.sound == "lpcm" && now.depth == 16 && now.channels == 2 && now.rate == 44100, "Trim Audio keeps a WAV a WAV, with the same bits, channels and rate")
        check(kept == Array(whole[(44100 * 2)..<(110_250 * 2)]), "from 1 to 2.5 seconds it holds exactly the samples from there to there: cut on the very sample, nothing changed")
        check(made.outputs[0].note == "0:01.5 long" && made.left == ["steps.wav"] && made.reports.last == 1, "the note says the new length, and nothing else is left in the folder")
    } else {
        check(false, "Trim Audio: \(made.outputs.first?.note ?? "")")
    }
    let head = run(tool, [wave], ["to": "0:01"]).first?.file, tail = run(tool, [wave], ["from": "3s"]).first?.file
    check(head.map { samples($0) == Array(whole[..<(44100 * 2)]) } == true && tail.map { samples($0) == Array(whole[(3 * 44100 * 2)...]) } == true, "an empty start means the start, and an empty end the end")
    let aged = run(tool, [old], ["from": "1", "to": "2.5"]).first?.file
    check(aged.map { $0.pathExtension == "aiff" && opening($0, 4, skip: 8) == "AIFF" && samples($0) == Array(whole[(44100 * 2)..<(110_250 * 2)]) } == true, "an AIFF stays an AIFF, cut as exactly")
    if ConvertAudio.writesFLAC, let flac = run(ConvertAudio(), [wave], ["format": "flac"]).first?.file {
        let cut = run(tool, [flac], ["from": "1", "to": "2.5"]).first?.file
        check(cut.map { $0.pathExtension == "flac" && opening($0) == "fLaC" && samples($0) == Array(whole[(44100 * 2)..<(110_250 * 2)]) } == true, "a FLAC stays a FLAC, cut as exactly")
    }
    let fine = Fixture.folder.appendingPathComponent("deep.wav")
    do {
        let file = try AVAudioFile(forWriting: fine, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 22050, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100)!
        buffer.frameLength = 44100
        for index in 0..<44100 { buffer.floatChannelData![0][index] = Float(sin(Double(index) * 2 * .pi * 330 / 22050) * 0.4) }
        try file.write(from: buffer)
    } catch {
        print("     could not make deep.wav: \(error.localizedDescription)")
    }
    let deep = run(tool, [fine], ["from": "0.5", "to": "1.5"]).first?.file
    check(deep.map { inside($0).depth == 24 && inside($0).channels == 1 && inside($0).rate == 22050 && near(playingTime($0), 1, 0.0001) && near(tone($0).pitch, 330, 5) } == true, "24 bits, one channel and 22,050 a second stay so")

    let pressed = watch(tool, [packed], ["from": "1", "to": "3"])
    let squeezed = pressed.outputs.first?.file
    let notes = squeezed.map { [tone($0, from: 0.05, to: 0.95).pitch, tone($0, from: 1.05, to: 1.95).pitch] } ?? []
    print("     M4A from 1 to 3: \(squeezed.map { playingTime($0) } ?? 0) s, \(squeezed.map { inside($0).sound } ?? ""), notes \(notes), \(Bytes.text(squeezed?.bytes ?? 0)) from \(Bytes.text(packed.bytes))")
    check(squeezed.map { $0.pathExtension == "m4a" && inside($0).sound == "aac " && near(playingTime($0), 2, 0.005) && inside($0).channels == 2 } == true && pressed.left == ["steps.m4a"], "an M4A stays an M4A, as AAC, two seconds long, with nothing else left in the folder")
    check(notes.count == 2 && near(notes[0], 600, 6) && near(notes[1], 800, 6), "holding the second and third notes")
    // A steady note needs few bits at any setting, so the bits kept for each second are tried on a hiss.
    let hiss = Fixture.folder.appendingPathComponent("rush.wav")
    do {
        let file = try AVAudioFile(forWriting: hiss, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 176_400)!
        buffer.frameLength = 176_400
        var seed: UInt64 = 0x2545F4914F6CDD1D
        for channel in 0..<2 {
            for index in 0..<176_400 {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                buffer.floatChannelData![channel][index] = Float(seed % 2000) / 4000 - 0.25
            }
        }
        try file.write(from: buffer)
    } catch {
        print("     could not make rush.wav: \(error.localizedDescription)")
    }
    let rates = ["128", "256"].map { bitrate -> Double in
        guard let noisy = run(ConvertAudio(), [hiss], ["bitrate": bitrate]).first?.file, let cut = run(tool, [noisy], ["from": "1", "to": "3"]).first?.file else { return 0 }
        return Double(cut.bytes) * 8 / 2 / 1000
    }
    print("     two seconds cut from a hiss stored at 128 and at 256 kilobits a second take \(rates.map { Int($0) }) kilobits a second")
    check(abs(rates[0] - 128) < 128 * 0.2 && abs(rates[1] - 256) < 256 * 0.2, "it is given about the bits for each second that it had")
    let pure = run(tool, [exact], ["from": "1", "to": "2.5"]).first?.file
    check(pure.map { $0.pathExtension == "m4a" && inside($0).sound == "alac" && samples($0) == Array(whole[(44100 * 2)..<(110_250 * 2)]) } == true, "an M4A that loses nothing still loses nothing, cut on the very sample")
    // A song with a title, made from the sound of a video that has one.
    let song = Fixture.folder.appendingPathComponent("song.m4a")
    try? FileManager.default.removeItem(at: song)
    if let export = AVAssetExportSession(asset: AVURLAsset(url: Clip.make("named.mov", seconds: 2, busy: false, title: "Check Song")), presetName: AVAssetExportPresetAppleM4A) {
        export.outputURL = song
        export.outputFileType = .m4a
        let done = DispatchSemaphore(value: 0)
        export.exportAsynchronously { done.signal() }
        done.wait()
    }
    let sung = run(tool, [song], ["from": "0.5", "to": "1.5"]).first?.file
    print("     a song called \"\(inside(song).title)\", cut: \"\(sung.map { inside($0).title } ?? "")\", \(sung.map { playingTime($0) } ?? 0) s")
    check(inside(song).title == "Check Song" && sung.map { inside($0).title == "Check Song" && near(playingTime($0), 1, 0.005) && near(tone($0).pitch, 440, 6) } == true, "an M4A keeps its title")
    let quiet = Fixture.folder.appendingPathComponent("hush.mp3")
    try? Data((0..<100).flatMap { _ in [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 413) }).write(to: quiet)
    let other = run(tool, [quiet], ["from": "0.5", "to": "1.5"]).first
    print("     an MP3 of \(playingTime(quiet)) s, from 0.5 to 1.5: \(other?.file?.lastPathComponent ?? other?.note ?? ""), \(other?.file.map { playingTime($0) } ?? 0) s")
    // With the library that writes MP3 it stays an MP3; without it, it becomes an M4A.
    check(other?.file.map { file in
        MP3File.available ? file.pathExtension == "mp3" && near(playingTime(file), 1, 0.06) : file.pathExtension == "m4a" && inside(file).sound == "aac " && near(playingTime(file), 1, 0.005)
    } == true, "an MP3 stays an MP3 where it can be written, and becomes an M4A where it cannot")

    // Fades: half a second at each cut.
    let hard = run(tool, [wave], ["from": "1", "to": "3"]).first?.file, soft = run(tool, [wave], ["from": "1", "to": "3", "fade": "yes"]).first?.file
    let rise = [(0.0, 0.05), (0.2, 0.3), (0.45, 0.5), (0.6, 1.4), (1.5, 1.55), (1.7, 1.8), (1.95, 2.0)].map { loud(soft, from: $0.0, to: $0.1) }
    print("     with a fade the sound is \(rise.map { String(format: "%.3f", $0) }) at the start, a quarter second in, at half a second, in the middle, and likewise at the end; without, \(String(format: "%.3f", loud(hard, from: 0, to: 0.05))) at the start")
    check(near(loud(hard, from: 0, to: 0.05), 0.28, 0.02) && near(loud(hard, from: 1.95, to: 2), 0.28, 0.02), "without a fade the sound is at full strength from its first moment to its last")
    check(rise[0] < 0.03 && rise[1] > 0.1 && rise[1] < 0.2 && rise[2] > 0.24 && near(rise[3], 0.28, 0.01), "with one it comes up over half a second")
    check(near(rise[4], 0.28, 0.02) && rise[5] > 0.1 && rise[5] < 0.2 && rise[6] < 0.03 && soft.map { samples($0).count } == 2 * 44100 * 2, "and dies away over the last half second, the length unchanged")
    let ends = run(tool, [wave], ["to": "2", "fade": "yes"]).first?.file, starts = run(tool, [wave], ["from": "2", "fade": "yes"]).first?.file
    check(near(loud(ends, from: 0, to: 0.05), 0.28, 0.02) && loud(ends, from: 1.95, to: 2) < 0.03 && loud(starts, from: 0, to: 0.05) < 0.03 && near(loud(starts, from: 1.95, to: 2), 0.28, 0.02), "only a cut end is faded: the sound's own start and end are left alone")
    let brief = run(tool, [wave], ["from": "1", "to": "1.4", "fade": "yes"]).first?.file
    check(near(loud(brief, from: 0.15, to: 0.25), 0.28, 0.02) && loud(brief, from: 0, to: 0.02) < 0.05 && loud(brief, from: 0.38, to: 0.4) < 0.05, "a very short piece gets shorter fades, so that some of it is at full strength")
    let faded = run(tool, [packed], ["from": "1", "to": "3", "fade": "yes"]).first?.file
    check(loud(faded, from: 0, to: 0.05) < 0.04 && near(loud(faded, from: 0.6, to: 1.4), 0.28, 0.02) && loud(faded, from: 1.95, to: 2) < 0.04, "an M4A fades too")

    let all = run(tool, [wave], ["from": "0", "to": "1h"]).first
    check(all?.note == "Nothing to trim" && all?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: wave)), "times that keep everything give a copy, with the note \"Nothing to trim\"")
    let wants: [([String: String], String)] = [
        (["to": "later"], "\"later\" is not a time. Write it like 1:30 or 90."), ([:], "Type where to start, where to end, or both."),
        (["from": "3", "to": "2"], "The end has to come after the start."), (["from": "1:00"], "This sound is only 0:04 long, so it cannot start at 1:00."),
    ]
    let said = wants.map { run(tool, [wave], $0.0).first }
    check(zip(said, wants).allSatisfy { $0?.failed == true && $0?.note == $1.1 }, "times that make no sense fail plainly")
    if !zip(said, wants).allSatisfy({ $0?.failed == true && $0?.note == $1.1 }) { print("     said: \(said.map { $0?.note ?? "" })") }
    let noise = Fixture.text("not-a-sound.wav", "hello")
    let mixed = run(tool, [noise, wave], ["to": "1"])
    check(mixed.count == 2 && mixed[0].failed && mixed[0].note == "This is not a sound file that this Mac can open." && !mixed[1].failed, "a file that is not sound fails with a plain reason and the rest carry on")
    let hour = Fixture.audio("minutes.wav", seconds: 120), hours = Fixture.audio("minutes.m4a", seconds: 120)
    let halted = watch(tool, [hour], ["from": "1"], stopAt: 0.3), stopped = watch(tool, [hours], ["from": "1"], stopAt: 0.3)
    check(halted.stopped && halted.left.isEmpty && stopped.stopped && stopped.left.isEmpty, "stopped part way, it leaves no half-made file, WAV or M4A")

    let dozen = (0..<12).map { steps("cut-\($0).\(["wav", "aiff", "m4a"][$0 % 3])", seconds: 2 + Double($0) / 4) }
    let settings = ["from": "0.5", "to": "1.75", "fade": "yes"]
    let together = run(tool, dozen, settings), alone = dozen.map { run(tool, [$0], settings).first }
    let same = together.count == 12 && zip(zip(together, alone), dozen).allSatisfy { made, original in
        guard let both = made.0.file, let one = made.1?.file else { return false }
        return both.pathExtension == original.pathExtension && near(playingTime(both), 1.25, 0.005) && samples(both) == samples(one) && !samples(both).isEmpty
    }
    check(same, "a dozen sounds trimmed at once come out as each does alone")
    check(zip([wave, packed, old, exact], before).allSatisfy { (try? Data(contentsOf: $0)) == $1 && $1 != nil }, "the sounds it was given are unchanged")
}

private func checkTranscribe(_ shots: Shots) {
    let tool = Transcribe()

    // From timed words to text and to subtitles. These need no speech to be recognised.
    func words(_ text: String, from start: Double = 0, each: Double = 0.3) -> [Spoken] {
        text.split(separator: " ").enumerated().map { Spoken(text: String($1), start: start + Double($0) * each, end: start + Double($0) * each + each - 0.05) }
    }
    let talk = words("Hello there. This is a test.") + words("After a pause it goes on.", from: 5)
    check(Script.text(talk) == "Hello there. This is a test.\n\nAfter a pause it goes on.", "timed words become plain text, with a new paragraph after a long silence")
    check(Script.text(words("One two three")) == "One two three" && Script.text([]) == "", "and no paragraphs where there is none")
    let joined = [Spoken(text: "こんにちは", start: 0, end: 0.5, spaced: false), Spoken(text: "世界", start: 0.5, end: 1, spaced: false)]
    check(Script.text(joined) == "こんにちは世界", "languages written without spaces get none")

    let story = words("The quick brown fox jumps over the lazy dog.") + words("It sleeps.", from: 3.5)
        + words("After a long pause, the second sentence begins, and it carries on for quite a while, so that it is too long to fit on a single line of subtitles.", from: 6)
    let lines = Script.lines(story)
    print("     subtitles:\n" + lines.map { "       \(Script.stamp($0.start)) --> \(Script.stamp($0.end))  \($0.text.replacingOccurrences(of: "\n", with: " / "))" }.joined(separator: "\n"))
    check(lines.first?.text == "The quick brown fox\njumps over the lazy dog." && lines.first?.start == 0 && near(lines.first?.end ?? 0, 2.85, 0.001), "a subtitle goes up with its first word and comes down a moment after its last")
    check(lines.count >= 2 && lines[1].text == "It sleeps." && near(lines[1].start, 3.5, 0.001) && near(lines[1].end, 4.5, 0.001), "a short one stays up for a second")
    let close = Script.lines(words("This sentence is followed at once by another one. And here it is, right behind."))
    check(close.count == 2 && close[0].end < close[1].start && close[0].end > close[1].start - 0.1, "one that is followed at once comes down just before the next goes up")
    let rows = lines.flatMap { $0.text.components(separatedBy: "\n") }
    check(lines.allSatisfy { $0.text.components(separatedBy: "\n").count <= 2 } && rows.allSatisfy { $0.count <= Script.row && !$0.hasPrefix(" ") && !$0.hasSuffix(" ") }, "no subtitle has more than two rows, and no row more than \(Script.row) letters")
    check(lines.allSatisfy { $0.end - $0.start <= Script.longest + 0.3 && $0.end > $0.start } && zip(lines, lines.dropFirst()).allSatisfy { $0.end <= $1.start }, "none stays up longer than \(Int(Script.longest)) seconds, and none overlaps the next")
    check(lines.map(\.text).joined(separator: " ").replacingOccurrences(of: "\n", with: " ") == story.map(\.text).joined(separator: " "), "every word is in one of them, in order")
    let long = lines.filter { $0.start >= 6 }
    check(long.count >= 2 && long.dropLast().allSatisfy { $0.text.hasSuffix(",") } && long[0].text.contains("\n"), "a sentence too long for one subtitle is broken at its commas, and a long subtitle into two rows")
    let breathless = Script.lines(words("word " + [String](repeating: "and another", count: 30).joined(separator: " "), each: 0.2))
    check(breathless.count > 3 && breathless.allSatisfy { $0.text.components(separatedBy: "\n").allSatisfy { $0.count <= Script.row } && $0.end - $0.start <= Script.longest + 0.3 }, "speech with no stops or commas at all is still broken to fit")
    check(Script.rows("A short line.") == "A short line." && Script.rows("The first half of this one is here, and the second half is over there.") == "The first half of this one is here,\nand the second half is over there.", "a row is split after a comma where that is nearly even")
    check(Script.stamp(3723.5) == "01:02:03,500" && Script.stamp(0) == "00:00:00,000" && Script.stamp(59.9996) == "00:01:00,000", "times are written the way subtitle files write them")
    let file = Script.srt([Script.Line(start: 0, end: 1.5, text: "One."), Script.Line(start: 2, end: 3, text: "Two,\nthree.")])
    check(file == "1\n00:00:00,000 --> 00:00:01,500\nOne.\n\n2\n00:00:02,000 --> 00:00:03,000\nTwo,\nthree.\n", "and the file is laid out as an .srt is")

    let offered = Transcribe.languages(mac: Locale(identifier: "fr_FR")), home = Transcribe.languages(mac: Locale(identifier: "en_US")), far = Transcribe.languages(mac: Locale(identifier: "nl_NL"))
    print("     on a French Mac: \(offered.prefix(3).map { "\($0.0) \($0.1)" }) and so on")
    check(offered.first?.0 == "fr-FR" && offered.first?.1 == "français (France)" && offered.count == 10 && Set(offered.map(\.0)).count == 10 && home.first?.0 == "en-US" && home.count == 10 && far.first?.0 == "nl-NL" && far.count == 11, "the Mac's own language is offered first, then a handful of common ones, none twice")
    if case .pick(let choices) = tool.options[1].kind {
        check(choices.first?.0 == tool.options[1].start && choices.count >= 10 && tool.options[0].start == "text", "the language starts as the Mac's own, and the result as text")
    }

    // Real speech, made by the Mac's own voice.
    guard let speech = spoken("speech.aiff", "The quick brown fox jumps over the lazy dog. [[slnc 2500]] After a long pause, the second sentence begins, and it carries on for quite a while, so that it is too long to fit on a single line of subtitles.") else {
        print("     NOT CHECKED: the Mac's voice could not be recorded, so no speech was recognised")
        return
    }
    let before = try? Data(contentsOf: speech)
    let made = watch(tool, [speech], ["language": "en-US"])
    if let problem = made.outputs.first, problem.failed, problem.note.contains("has not yet got") || problem.note.contains("needs macOS") || problem.note.contains("not allowed") {
        print("     NOT CHECKED: speech cannot be recognised here: \(problem.note)")
        return
    }
    let text = made.outputs.first?.file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    print("     heard: \(text.replacingOccurrences(of: "\n", with: " / "))")
    check(made.outputs.first?.file?.pathExtension == "txt" && bare(text).contains("the quick brown fox jumps over the lazy dog") && bare(text).contains("after a long pause the second sentence begins"), "Transcribe writes out what was said, on this Mac")
    check(text.components(separatedBy: "\n\n").count == 2 && text.hasSuffix("\n") && bare(text.components(separatedBy: "\n\n")[0]).hasSuffix("lazy dog"), "the long silence starts a new paragraph")
    let count = bare(text).split(separator: " ").count
    check(made.outputs.first?.note == "\(count) words" && count >= 35 && made.outputs.first?.text == text && made.left == ["speech.txt"] && made.reports.last == 1, "the note counts the words, the text can be copied, and nothing else is left in the folder")

    let titles = run(tool, [speech], ["as": "subtitles", "language": "en-US"]).first
    let srt = titles?.file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    let shown = cues(srt)
    print("     as subtitles:\n" + shown.map { "       \($0.number): \(Script.stamp($0.start)) --> \(Script.stamp($0.end))  \($0.rows.joined(separator: " / "))" }.joined(separator: "\n"))
    check(titles?.file?.pathExtension == "srt" && shown.count >= 3 && shown.map(\.number) == Array(1...max(shown.count, 1)) && titles?.note == "\(shown.count) lines", "as subtitles it makes an .srt file of numbered lines")
    check(bare(shown.flatMap(\.rows).joined(separator: " ")) == bare(text), "holding the same words")
    check(shown.allSatisfy { $0.rows.count <= 2 && $0.rows.allSatisfy { $0.count <= Script.row } && $0.end > $0.start && $0.end - $0.start <= Script.longest + 0.3 } && zip(shown, shown.dropFirst()).allSatisfy { $0.end <= $1.start }, "in rows that fit, each up for a sensible time, none over another")
    // The voice stops for two and a half seconds after the first sentence. The sound itself says when.
    let length = playingTime(speech)
    let hush = stride(from: 0.5, to: length - 0.5, by: 0.05).filter { loud(speech, from: $0, to: $0 + 0.05) < 0.002 }
    if let silent = hush.first, let resumes = hush.last(where: { $0 < silent + 3 }).map({ $0 + 0.05 }), shown.count >= 2 {
        print("     the voice is silent from \(String(format: "%.2f", silent)) to \(String(format: "%.2f", resumes)) of \(String(format: "%.2f", length)) seconds; the first subtitle comes down at \(shown[0].end) and the second goes up at \(shown[1].start)")
        check(shown[0].start < 0.4 && shown[0].end > silent - 0.3 && shown[0].end < silent + 1 && near(shown[1].start, resumes, 0.35) && (shown.last?.end ?? 0) < length + 0.5, "the subtitles go up and come down when the words are really spoken")
    } else {
        check(false, "the silence in the spoken file could not be found")
    }

    // Speech in a video, and in other kinds of sound file.
    if let film = try? Movie.open(shots.reel), let sound = try? Soundtrack.open(speech, unreadable: "", silent: "") {
        let both = AVMutableComposition()
        let picture = both.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let voice = both.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        try? picture?.insertTimeRange(film.range, of: film.picture, at: .zero)
        try? voice?.insertTimeRange(sound.range, of: sound.track, at: .zero)
        let talkie = Fixture.folder.appendingPathComponent("talkie.mov")
        try? Rewrap.save(both, to: talkie, as: .mov, Job(inputs: [], settings: Settings(), folder: Fixture.folder))
        let heard = run(tool, [talkie], ["language": "en-US"]).first
        check(videoSize(talkie) == CGSize(width: 320, height: 180) && heard?.file?.lastPathComponent == "talkie.txt" && heard?.text == text, "the speech in a video is written out the same")
    }
    let packed = run(ConvertAudio(), [speech]).first?.file
    check(packed.flatMap { run(tool, [$0], ["language": "en-US"]).first?.text }.map { bare($0) } == bare(text), "and so is the same speech as an M4A")
    let british = run(tool, [speech], ["language": "en-GB"]).first
    check(british?.failed == true ? british?.note.contains("English (United Kingdom)") == true : bare(british?.text ?? "").contains("quick brown fox"), "another kind of English can be asked for")

    // What cannot be done fails plainly.
    let welsh = run(tool, [speech], ["language": "cy-GB"]).first
    check(welsh?.failed == true && welsh?.note == "This Mac cannot write out speech in Welsh (United Kingdom).", "a language that cannot be done on this Mac fails plainly: \(welsh?.note ?? "")")
    let french = run(tool, [speech], ["language": "fr-FR"]).first
    print("     asked for French: \(french?.failed == true ? french!.note : "this Mac has French, and heard \"\(french?.text ?? "")\"")")
    check(french?.failed == false || french?.note == "This Mac has not yet got what it needs to understand French (France), so its speech cannot be written out here.", "one this Mac has not got the means for yet says so, and fetches nothing")
    let tone = run(tool, [Fixture.audio("hum.wav", seconds: 3)], ["language": "en-US"]).first
    check(tone?.failed == true && tone?.note == "No speech in English (United States) could be made out in this file.", "a sound with no speech in it fails plainly")
    let none = run(tool, [shots.mute, shots.wrong, speech], ["language": "en-US"])
    check(none.count == 3 && none[0].note == "This file has no sound." && none[1].note == "This is not a sound or video file that this Mac can open." && none[0].failed && none[1].failed && !none[2].failed, "a video with no sound and a file that is neither fail plainly, and the rest carry on")

    let sentence = "Sentence number one of the long recording goes on for a little while, so that there is plenty to listen to. "
    if let lecture = spoken("lecture.aiff", String(repeating: sentence, count: 20)) {
        let began = Date()
        let whole = run(tool, [lecture], ["language": "en-US"]).first
        let took = Date().timeIntervalSince(began)
        print("     \(Int(playingTime(lecture))) seconds of speech written out in \(String(format: "%.1f", took)) seconds: \(whole?.note ?? "")")
        check(bare(whole?.text ?? "").components(separatedBy: "plenty to listen to").count == 21, "a longer recording is written out to the end")
        let halted = watch(tool, [lecture], ["language": "en-US"], stopAt: 0.3)
        check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")
    }

    let colours = ["red", "orange", "yellow", "green", "blue", "purple", "pink", "brown", "black", "white", "silver", "golden"]
    let dozen = colours.compactMap { spoken("say-\($0).aiff", "My favourite colour is \($0), and that is all I have to say about it.") }
    let together = run(tool, dozen, ["language": "en-US"]), alone = dozen.map { run(tool, [$0], ["language": "en-US"]).first }
    let same = dozen.count == 12 && together.count == 12 && zip(zip(together, alone), colours).allSatisfy { made, colour in
        made.0.text != nil && made.0.text == made.1?.text && bare(made.0.text ?? "").contains(colour) && bare(made.0.text ?? "").contains("all i have to say about it")
    }
    check(same, "a dozen recordings written out at once come out as each does alone")
    if !same { print("     together: \(together.map { $0.text ?? $0.note })\n     alone: \(alone.map { $0?.text ?? $0?.note ?? "" })") }
    check((try? Data(contentsOf: speech)) == before && before != nil, "the recording it was given is unchanged")
}

// MARK: Media Info, Replace Audio and Burn In Subtitles

import Vision

func checkInfoSoundAndSubtitles() {
    checkMediaInfo()
    checkReplaceAudio()
    checkBurnSubtitles()
}

/// The sound of a file as one channel of samples, 44,100 to the second.
private func heard(_ url: URL?) -> [Float] {
    guard let url else { return [] }
    let asset = AVURLAsset(url: url)
    guard let tracks = try? Wait.on({ try await asset.loadTracks(withMediaType: .audio) }), !tracks.isEmpty,
          let reader = try? AVAssetReader(asset: asset)
    else { return [] }
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
    ])
    reader.add(output)
    reader.startReading()
    var samples: [Float] = []
    while let piece = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(piece) {
        let length = CMBlockBufferGetDataLength(block)
        var part = [Float](repeating: 0, count: length / 4)
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &part)
        samples += part
    }
    return samples
}

/// How strong one note is in a sound between two moments: the size of its wave, whatever else is
/// playing. 0 where there is no sound at all.
private func note(_ samples: [Float], _ pitch: Double, from: Double, to: Double) -> Double {
    let first = min(Int(from * 44100), samples.count), last = min(Int(to * 44100), samples.count)
    guard last - first > 1000 else { return 0 }
    var along = 0.0, across = 0.0
    for index in first..<last {
        let angle = 2 * Double.pi * pitch * Double(index) / 44100
        along += Double(samples[index]) * sin(angle)
        across += Double(samples[index]) * cos(angle)
    }
    return 2 * (along * along + across * across).squareRoot() / Double(last - first)
}

/// Every byte of a video's picture as it lies in the file, frame after frame, not decoded.
private func pictureData(_ url: URL?) -> Data {
    guard let url else { return Data() }
    let asset = AVURLAsset(url: url)
    guard let track = try? Wait.on({ try await asset.loadTracks(withMediaType: .video).first }), let reader = try? AVAssetReader(asset: asset) else {
        return Data()
    }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    reader.startReading()
    var all = Data()
    while let piece = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(piece) else { continue }
        var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes)
        all.append(contentsOf: bytes)
    }
    return all
}

/// A sound file a second long that plays one note for its first half and another for its second.
private func twoNotes(_ name: String, _ first: Double, _ second: Double, level: Double = 0.4) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
    buffer.frameLength = 44100
    for index in 0..<44100 {
        let value = Float(sin(Double(index) * 2 * .pi * (index < 22050 ? first : second) / 44100) * level)
        buffer.floatChannelData![0][index] = value
        buffer.floatChannelData![1][index] = value
    }
    let file = try? AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
    ])
    try? file?.write(from: buffer)
    return url
}

/// A film put together from the picture of one file and the sounds of others, each sound in its own
/// language, with details of its own. Nothing is saved again.
private func assembled(_ name: String, picture: URL, sounds: [(URL, String)], details: [(AVMetadataIdentifier, String)] = []) -> URL? {
    guard let film = try? Movie.open(picture) else { return nil }
    let whole = AVMutableComposition()
    guard let shown = whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
          (try? shown.insertTimeRange(film.range, of: film.picture, at: .zero)) != nil
    else { return nil }
    shown.preferredTransform = film.turn
    for (file, language) in sounds {
        guard let sound = try? Soundtrack.open(file, unreadable: "", silent: ""),
              let track = whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? track.insertTimeRange(sound.range.intersection(film.range), of: sound.track, at: .zero)) != nil
        else { return nil }
        track.extendedLanguageTag = language
    }
    let url = Fixture.folder.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    let items = details.map { identifier, value -> AVMetadataItem in
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        return item
    }
    try? Rewrap.save(whole, to: url, as: .mov, details: items, Job(inputs: [], settings: Settings(), folder: Fixture.folder))
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
}

/// A copy of a film with two more tracks beside its picture: subtitles in Spanish and a timecode.
private func subtitled(_ name: String, from film: URL) -> URL? {
    let asset = AVURLAsset(url: film)
    guard let track = try? Wait.on({ try await asset.loadTracks(withMediaType: .video).first }),
          let format = try? Wait.on({ try await track.load(.formatDescriptions).first }),
          let reader = try? AVAssetReader(asset: asset)
    else { return nil }
    let url = Fixture.folder.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
    let from = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(from)
    let picture = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)

    let white: [CFString: Any] = [
        kCMTextFormatDescriptionColor_Red: 1.0, kCMTextFormatDescriptionColor_Green: 1.0, kCMTextFormatDescriptionColor_Blue: 1.0,
        kCMTextFormatDescriptionColor_Alpha: 1.0,
    ]
    let about: [CFString: Any] = [
        kCMTextFormatDescriptionExtension_DisplayFlags: 0,
        kCMTextFormatDescriptionExtension_BackgroundColor: white,
        kCMTextFormatDescriptionExtension_DefaultTextBox: [
            kCMTextFormatDescriptionRect_Top: 0, kCMTextFormatDescriptionRect_Left: 0, kCMTextFormatDescriptionRect_Bottom: 60,
            kCMTextFormatDescriptionRect_Right: 640,
        ] as [CFString: Any],
        kCMTextFormatDescriptionExtension_DefaultStyle: [
            kCMTextFormatDescriptionStyle_StartChar: 0, kCMTextFormatDescriptionStyle_EndChar: 0, kCMTextFormatDescriptionStyle_Font: 1,
            kCMTextFormatDescriptionStyle_FontFace: 0, kCMTextFormatDescriptionStyle_FontSize: 18,
            kCMTextFormatDescriptionStyle_ForegroundColor: white,
        ] as [CFString: Any],
        kCMTextFormatDescriptionExtension_HorizontalJustification: 0, kCMTextFormatDescriptionExtension_VerticalJustification: 0,
        kCMTextFormatDescriptionExtension_FontTable: ["1": "Helvetica"],
    ]
    var words: CMFormatDescription?, clock: CMTimeCodeFormatDescription?
    CMFormatDescriptionCreate(
        allocator: kCFAllocatorDefault, mediaType: kCMMediaType_Subtitle, mediaSubType: kCMTextFormatType_3GText,
        extensions: about as CFDictionary, formatDescriptionOut: &words
    )
    CMTimeCodeFormatDescriptionCreate(
        allocator: kCFAllocatorDefault, timeCodeFormatType: kCMTimeCodeFormatType_TimeCode32, frameDuration: CMTime(value: 1, timescale: 30),
        frameQuanta: 30, flags: kCMTimeCodeFlag_24HourMax, extensions: nil, formatDescriptionOut: &clock
    )
    guard let words, let clock else { return nil }
    let subtitles = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: words)
    subtitles.languageCode = "spa"
    let timecode = AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: clock)
    guard writer.canAdd(picture), writer.canAdd(subtitles), writer.canAdd(timecode) else { return nil }
    writer.add(picture)
    writer.add(subtitles)
    writer.add(timecode)
    picture.addTrackAssociation(withTrackOf: timecode, type: AVAssetTrack.AssociationType.timecode.rawValue)
    guard reader.startReading(), writer.startWriting() else { return nil }
    writer.startSession(atSourceTime: .zero)

    func piece(_ bytes: [UInt8], _ format: CMFormatDescription, at: Double, for long: Double) -> CMSampleBuffer? {
        var block: CMBlockBuffer?, buffer: CMSampleBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard let block else { return nil }
        CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        var timing = CMSampleTimingInfo(
            duration: CMTime(seconds: long, preferredTimescale: 600), presentationTimeStamp: CMTime(seconds: at, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var size = bytes.count
        CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer
        )
        return buffer
    }
    /// A subtitle as such a track stores it: how many bytes of words, then the words.
    func line(_ text: String) -> [UInt8] { [UInt8(text.utf8.count >> 8), UInt8(text.utf8.count & 255)] + Array(text.utf8) }
    let length = playingTime(film)
    var given = false, ended = false
    let limit = Date().addingTimeInterval(30)
    while !ended, Date() < limit {
        var moved = false
        if picture.isReadyForMoreMediaData {
            moved = true
            if let next = from.copyNextSampleBuffer() { picture.append(next) } else { ended = true }
        }
        if !given, subtitles.isReadyForMoreMediaData, timecode.isReadyForMoreMediaData {
            moved = true
            for (index, text) in ["Hola.", "Adiós."].enumerated() {
                if let made = piece(line(text), words, at: Double(index) * length / 2, for: length / 2) { subtitles.append(made) }
            }
            if let made = piece([0, 0, 0, 0], clock, at: 0, for: length) { timecode.append(made) }
            subtitles.markAsFinished()
            timecode.markAsFinished()
            given = true
        }
        if !moved { usleep(2000) }
    }
    picture.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    return writer.status == .completed && given ? url : nil
}

func checkMediaInfo() {
    section("Media Info")
    let tool = MediaInfo()
    let english = Locale(identifier: "en_GB"), greenwich = TimeZone(identifier: "UTC")!
    func facts(_ url: URL?) -> MediaInfo.Facts? { url.flatMap { try? MediaInfo.read($0) } }

    // A film of known make-up: H.264 at 1280 by 720, thirty frames a second, with a title and AAC sound in two channels.
    let film = Clip.make("known.mov", seconds: 3, width: 1280, height: 720, title: "Check Film")
    let before = try? Data(contentsOf: film)
    let watched = watch(tool, [film])
    let said = watched.outputs.first
    print((said?.text ?? said?.note ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "     " + $0 }.joined(separator: "\n"))
    check(watched.outputs.count == 1 && said?.failed == false && said?.file == nil && said?.source == film && watched.left.isEmpty,
          "Media Info answers with text for each file, and makes no file")
    check(said?.note == "H.264 · 1280 × 720 · 0:03", "the few words for the list say how the picture is stored, its size and its length: \(said?.note ?? "")")
    if let known = facts(film), let picture = known.pictures.first, let sound = known.sounds.first {
        let now = inside(film)
        check(known.file.name == "known.mov" && known.file.kind == "QuickTime movie (MOV)" && near(known.file.seconds, 3, 0.01) && known.file.bytes == film.bytes,
              "the file: its name, that it is a QuickTime movie, three seconds long, and its size to the byte")
        check(known.file.bitsPerSecond == Int((Double(film.bytes) * 8 / known.file.seconds).rounded()) && known.file.details == ["title": "Check Film"],
              "its overall bitrate is every bit of it shared over its length, and its title is read")
        check(known.file.made.map { abs($0.timeIntervalSinceNow) < 600 } == true, "when it was made is read from the file: a moment ago")
        check(known.pictures.count == 1 && picture.codec == "H.264" && picture.width == 1280 && picture.height == 720 && picture.shownWidth == 1280
            && picture.shownHeight == 720 && picture.turned == "No" && picture.framesPerSecond == 30, "the picture: H.264, 1280 by 720 as stored and as shown, not turned, 30 frames a second")
        check(["Baseline", "Main", "High"].contains { picture.profile == "\($0), level 3.1" }, "with its profile and level: \(picture.profile ?? "none")")
        let real = Double(now.pictureBytes) * 8 / 3
        check(abs(Double(picture.bitsPerSecond) - real) < real * 0.05 && !picture.hdr && picture.colour.hasPrefix("Standard") && picture.bitDepth == 8,
              "its bitrate is that of the picture's own bytes, and it is plain, not HDR, with eight bits")
        check(known.sounds.count == 1 && sound.codec == "AAC" && sound.sampleRate == 44100 && sound.channels == 2 && sound.bitDepth == nil && sound.language == nil
            && abs(Double(sound.bitsPerSecond) - Double(now.soundBytes) * 8 / 3) < Double(now.soundBytes) * 8 / 3 * 0.1 && known.others.isEmpty,
              "the sound: AAC, 44,100 samples a second, two channels, its own bitrate, no language given")

        // The text, lined up.
        let text = MediaInfo.text(known, mac: english, zone: greenwich)
        let rows = text.components(separatedBy: "\n")
        let parts = text.components(separatedBy: "\n\n").map { $0.components(separatedBy: "\n") }
        check(parts.map { $0[0] } == ["known.mov", "Picture", "Sound"], "the text has a part for the file, one for the picture and one for the sound")
        let valued = rows.filter { $0.hasPrefix("  ") }
        check(valued.count == rows.count - 5 && valued.allSatisfy { Array($0)[11] == " " && Array($0)[12] != " " && Array($0)[2] != " " },
              "every line is a name and a value, and every value starts in the same column")
        check(rows.contains("  Kind      QuickTime movie (MOV)") && rows.contains("  Length    0:03") && rows.contains("  Size      \(Bytes.text(film.bytes))")
            && rows.contains("  Title     Check Film") && rows.contains("  Stored    1280 × 720") && rows.contains("  Shown     1280 × 720") && rows.contains("  Turned    No")
            && rows.contains("  Frames    30 a second") && rows.contains("  Depth     8 bits") && rows.contains("  Codec     AAC") && rows.contains("  Rate      44.1 kHz")
            && rows.contains("  Channels  Stereo") && rows.contains("  Language  Not stated"), "and they say what was found, in plain words")
        check(said?.text == MediaInfo.text(known), "the tool's answer is that text")

        // The same as JSON.
        let json = run(tool, [film], ["as": "json"]).first?.text ?? ""
        let coder = JSONDecoder()
        coder.dateDecodingStrategy = .iso8601
        let back = try? coder.decode(MediaInfo.Facts.self, from: Data(json.utf8))
        var whole = known
        whole.file.made = whole.file.made.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
        check(back == whole, "as JSON it holds the very same facts, read back")
        let loose = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        check(Set(loose?.keys.map { $0 } ?? []) == ["file", "pictures", "sounds", "others"] && ((loose?["pictures"] as? [[String: Any]])?.first?["width"] as? Int) == 1280
            && ((loose?["file"] as? [String: Any])?["seconds"] as? Double).map { near($0, 3, 0.01) } == true, "with numbers as numbers, for a program to read")
    } else {
        check(false, "Media Info reads a film: \(said?.note ?? "")")
    }

    // Turned, HDR, and other ways of storing a picture.
    let held = Clip.make("held-info.mov", turn: Clip.upright(height: 360))
    check(facts(held)?.pictures.first.map { $0.width == 640 && $0.height == 360 && $0.shownWidth == 360 && $0.shownHeight == 640 && $0.turned == "90° right" } == true,
          "a video held upright is 640 by 360 as stored, 360 by 640 as shown, and turned 90° right")
    let turns: [(CGAffineTransform, String)] = [
        (.identity, "No"), (CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 9, ty: 0), "90° right"), (CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 9, ty: 9), "180°"),
        (CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 9), "90° left"), (CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 9, ty: 0), "Mirrored"),
        (CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0), "90° right, mirrored"),
    ]
    check(turns.allSatisfy { MediaInfo.turned($0.0) == $0.1 }, "every turn a file can ask for is named: \(turns.map { MediaInfo.turned($0.0) }.joined(separator: "; "))")
    let bright = facts(Clip.bright("bright-info.mov"))?.pictures.first
    print("     HDR film: \(bright.map { "\($0.codec) (\($0.profile ?? "")), \($0.colour), \($0.bitDepth ?? 0) bits" } ?? "not read")")
    // This Mac's own encoder marks such a film as Dolby Vision as well, as iPhones do. Older ones do not.
    check(bright.map { $0.codec == "HEVC" && $0.profile?.hasPrefix("Main 10, level ") == true && $0.hdr && ["HDR (HLG)", "HDR (Dolby Vision, HLG)"].contains($0.colour) && $0.bitDepth == 10 } == true,
          "an HDR video is HEVC, Main 10, HDR of the HLG kind, with ten bits")
    // This Mac's encoder makes such a film with eight bits at some times and ten at others, so what
    // the film really holds is asked of the film itself.
    let plainer = Clip.make("hevc-info.mp4", codec: .hevc)
    let other = facts(plainer), deep = inside(plainer).deep
    print("     HEVC film: \(other?.file.kind ?? "not read"), \(other?.pictures.first.map { "\($0.codec) (\($0.profile ?? "")), \($0.colour), \($0.bitDepth ?? 0) bits" } ?? "no picture")")
    check(other?.file.kind == "MPEG-4 movie (MP4)" && other?.pictures.first.map { $0.codec == "HEVC" && $0.profile?.hasPrefix(deep ? "Main 10, level " : "Main, level ") == true && !$0.hdr && $0.bitDepth == (deep ? 10 : 8) } == true,
          "a plain HEVC video in an MP4 is HEVC, with the profile and the bits it really has, and not HDR")
    let pro = facts(Clip.make("prores-info.mov", seconds: 1, codec: .proRes422))?.pictures.first
    print("     ProRes film: \(pro.map { "\($0.codec), \($0.colour), \($0.bitDepth ?? 0) bits" } ?? "not read")")
    check(pro.map { $0.codec == "ProRes 422" && $0.profile == nil && $0.bitDepth == 10 } == true, "a ProRes video is named as ProRes 422, with ten bits")
    let known: [(String, String)] = [("avc1", "H.264"), ("hvc1", "HEVC"), ("apch", "ProRes 422 HQ"), ("ap4h", "ProRes 4444"), ("av01", "AV1"), ("jpeg", "Motion JPEG"), ("zzzz", "\"zzzz\"")]
    check(known.allSatisfy { MediaInfo.codec($0.0).name == $0.1 }, "codecs are named in plain words, and one that is not known by its four letters")
    let avc = Data([1, 100, 0, 41]), hevc = Data([1, 2] + [UInt8](repeating: 0, count: 10) + [153, 0, 0, 0, 0, 2])
    check(MediaInfo.codec("avc1", ["avcC": avc]).profile == "High, level 4.1" && MediaInfo.codec("hvc1", ["hvcC": hevc]).profile == "Main 10, level 5.1"
        && MediaInfo.codec("hvc1", ["hvcC": hevc]).depth == 10, "a profile and level are read from the notes a file keeps: High, level 4.1; Main 10, level 5.1")

    // Sound files.
    let wave = facts(Fixture.audio("info.wav")), packed = facts(Fixture.audio("info.m4a")), old = facts(Fixture.audio("info.aiff")), core = facts(Fixture.audio("info.caf"))
    check(wave?.file.kind == "WAV sound" && wave?.pictures.isEmpty == true && wave?.sounds.first.map { $0.codec == "Uncompressed (PCM)" && $0.bitDepth == 16 && $0.sampleRate == 44100
        && $0.channels == 2 && $0.bitsPerSecond == 1_411_200 } == true, "a WAV is plain samples: 16 bits, 44,100 a second, two channels, 1,411,200 bits a second")
    check(packed?.file.kind == "MPEG-4 sound (M4A)" && packed?.sounds.first?.codec == "AAC" && old?.file.kind == "AIFF sound" && core?.file.kind == "Core Audio sound (CAF)",
          "an M4A, an AIFF and a CAF are each named for what they are")
    let exact = facts(steps("info-lossless.m4a", lossless: true))?.sounds.first
    check(exact?.codec == "Apple Lossless" && exact?.bitDepth == 16, "an M4A that loses nothing is Apple Lossless with 16 bits")
    let mono = facts(Clip.make("mono-info.mp4", rate: 48000, channels: 1))?.sounds.first
    check(mono?.sampleRate == 48000 && mono?.channels == 1, "one channel at 48,000 samples a second is read as such")
    let disguised = Fixture.folder.appendingPathComponent("really-a-wav.m4a")
    try? FileManager.default.removeItem(at: disguised)
    try? FileManager.default.copyItem(at: Fixture.folder.appendingPathComponent("info.wav"), to: disguised)
    check(MediaInfo.kind(of: disguised, moving: false) == "WAV sound", "the kind of file goes by how the file begins, not by its name")
    check(run(tool, [Fixture.folder.appendingPathComponent("info.wav")]).first?.note == "Uncompressed (PCM) · 44.1 kHz · 0:02", "the few words for a sound say how it is stored, its rate and its length")
    check(MediaInfo.rate(128_000) == "128 kbps" && MediaInfo.rate(3_680_000) == "3.7 Mbps" && MediaInfo.rate(12_000_000) == "12 Mbps" && MediaInfo.number(29.97) == "29.97"
        && MediaInfo.number(23.976) == "23.976" && MediaInfo.number(30) == "30" && MediaInfo.channels(1) == "Mono" && MediaInfo.channels(6) == "6 channels", "numbers are written the way they are said: 128 kbps, 3.7 Mbps, 29.97, 23.976")

    // Languages, details and the date, and tracks that are neither picture nor sound.
    let second = Fixture.audio("info-second.m4a", seconds: 3, pitch: 880)
    if let many = assembled("many.mov", picture: film, sounds: [(film, "en-GB"), (second, "fr-CA")], details: [
        (.quickTimeMetadataCreationDate, "2026-01-02T03:04:05Z"), (.commonIdentifierArtist, "The Checkers"), (.commonIdentifierTitle, "Two Tongues"),
    ]), let found = facts(many) {
        let text = MediaInfo.text(found, mac: english, zone: greenwich)
        print(text.split(separator: "\n", omittingEmptySubsequences: false).map { "     " + $0 }.joined(separator: "\n"))
        check(found.sounds.count == 2 && found.sounds.map(\.language) == ["en-GB", "fr-CA"] && text.contains("Sound 1\n") && text.contains("Sound 2\n")
            && text.contains("  Language  English (United Kingdom)") && text.contains("  Language  French (Canada)"), "two sounds in two languages are each listed, with the language of each")
        check(found.file.made == Date(timeIntervalSince1970: 1_767_323_045) && text.contains("  Made      2 Jan 2026 at 03:04"), "the date a file says it was made on is read and written out")
        check(found.file.details == ["title": "Two Tongues", "artist": "The Checkers"] && text.contains("  Title     Two Tongues\n  Artist    The Checkers"), "its title and artist are listed, the title first")
    } else {
        check(false, "a film with two sounds could be made and read")
    }
    if let more = subtitled("subtitled.mov", from: film), let found = facts(more) {
        let text = MediaInfo.text(found, mac: english, zone: greenwich)
        check(found.others.map(\.kind) == ["Subtitles", "Timecode"] && found.others.first?.language == "spa" && found.others.map(\.form) == ["tx3g", "tmcd"],
              "a subtitle track and a timecode track are found, each by its kind")
        check(text.hasSuffix("Also\n  Subtitles  Spanish\n  Timecode"), "and listed after the picture and the sound")
    } else {
        print("     NOT CHECKED: a film with a subtitle track could not be made here")
    }

    // What cannot be read, and many at once.
    let wrong = run(tool, [Fixture.text("not-media.mp4", "hello"), film])
    check(wrong.count == 2 && wrong[0].failed && wrong[0].note == "This is not a video or sound file that this Mac can open." && !wrong[1].failed, "a file that is neither fails plainly, and the rest are still read")
    let dozen = (0..<12).map { index -> URL in
        index % 3 == 0 ? Clip.make("info-\(index).mp4", seconds: 1, width: 320 + index * 16, height: 180, sound: index % 2 == 0 ? .aac : .none)
            : Fixture.audio("info-\(index).\(index % 3 == 1 ? "wav" : "m4a")", seconds: 1 + Double(index) / 4)
    }
    let together = run(tool, dozen), alone = dozen.map { run(tool, [$0]).first }
    check(together.count == 12 && zip(together, alone).allSatisfy { $0.text != nil && $0.text == $1?.text && $0.note == $1?.note } && Set(together.compactMap(\.text)).count == 12,
          "a dozen files read at once are answered as each is alone")
    check((try? Data(contentsOf: film)) == before && before != nil, "the film it was given is unchanged")
}

func checkReplaceAudio() {
    section("Replace Audio")
    let tool = ReplaceAudio()
    // The film plays the note A (440); the sound files play the A above it (880), so each can be told by ear.
    let film = Clip.make("silver.mp4", seconds: 3, title: "Check Film")
    let song = Fixture.audio("song.m4a", seconds: 5, pitch: 880), blip = twoNotes("blip.wav", 660, 990)
    let kept = [film, song, blip].map { ($0, try? Data(contentsOf: $0)) }
    let own = heard(film), new = heard(song)
    let ownLevel = note(own, 440, from: 0.2, to: 2.8), newLevel = note(new, 880, from: 0.2, to: 2.8)
    print(String(format: "     the film's own note is %.3f strong, the new sound's %.3f", ownLevel, newLevel))
    check(ownLevel > 0.3 && newLevel > 0.3 && note(own, 880, from: 0.2, to: 2.8) < 0.01, "the made-up film plays one note and the sound file another")

    let made = watch(tool, [film, song])
    if let file = made.outputs.first?.file {
        let now = inside(file), was = inside(film), sound = heard(file)
        print(String(format: "     replaced: %@, %.3f s, new note %.3f, old note %.3f, note \"%@\"", file.lastPathComponent, playingTime(file), note(sound, 880, from: 0.2, to: 2.8), note(sound, 440, from: 0.2, to: 2.8), made.outputs[0].note))
        check(made.outputs.count == 1 && made.outputs[0].source == nil && file.lastPathComponent == "silver.mp4" && made.left == ["silver.mp4"], "Replace Audio makes one video from the two, named after the video, and nothing else")
        check(pictureData(file) == pictureData(film) && !pictureData(film).isEmpty && now.picture == was.picture && now.frames == was.frames, "its picture is the original's, byte for byte: nothing was saved again")
        check(near(note(sound, 880, from: 0.2, to: 2.8), newLevel, newLevel * 0.08), "the new sound is heard, as loud as it was")
        check(note(sound, 440, from: 0.2, to: 2.8) < 0.01, "and the video's own sound is not")
        check(near(playingTime(file), playingTime(film), 0.02) && sound.count <= Int(44100 * 3.06), "it is as long as the video: the longer sound is cut off there")
        check(now.sound == "aac " && now.channels == 2 && now.title == "Check Film" && made.outputs[0].note == "New sound, cut to the video's length", "the sound is AAC, the title is kept, and the note says what was done")
        check(made.reports.count > 5 && made.reports == made.reports.sorted() && made.reports.last == 1, "progress climbs to the end")
    } else {
        check(false, "Replace Audio: \(made.outputs.first?.note ?? "")")
    }
    let turned = run(tool, [song, film]).first?.file
    check(turned.map { pictureData($0) == pictureData(film) && near(note(heard($0), 880, from: 0.2, to: 2.8), newLevel, newLevel * 0.08) } == true, "the sound file may come first: the two are told apart by what is in them")

    // Mix, and how loud.
    let both = run(tool, [film, song], ["keep": "mix"]).first
    let mixed = heard(both?.file)
    print(String(format: "     mixed: new note %.3f, old note %.3f", note(mixed, 880, from: 0.2, to: 2.8), note(mixed, 440, from: 0.2, to: 2.8)))
    check(near(note(mixed, 880, from: 0.2, to: 2.8), newLevel, newLevel * 0.08) && near(note(mixed, 440, from: 0.2, to: 2.8), ownLevel, ownLevel * 0.08) && both?.note == "New sound laid over the old, cut to the video's length",
          "Mix: both are heard, each as loud as it was")
    let half = heard(run(tool, [film, song], ["keep": "mix", "level": "50"]).first?.file)
    check(near(note(half, 880, from: 0.2, to: 2.8), newLevel / 2, newLevel * 0.05) && near(note(half, 440, from: 0.2, to: 2.8), ownLevel, ownLevel * 0.08), "at 50 per cent the new sound is half as strong, and the video's own as it was")
    let quiet = twoNotes("quiet.wav", 880, 880, level: 0.1)
    let soft = note(heard(quiet), 880, from: 0.1, to: 0.9)
    let loud = heard(run(tool, [film, quiet], ["level": "200"]).first?.file), none = heard(run(tool, [film, song], ["level": "0"]).first?.file)
    print(String(format: "     a quiet sound %.3f strong comes out %.3f at 200 per cent", soft, note(loud, 880, from: 0.1, to: 0.9)))
    check(near(note(loud, 880, from: 0.1, to: 0.9), soft * 2, soft * 0.15), "at 200 per cent a quiet sound is twice as strong")
    check(note(none, 880, from: 0.2, to: 2.8) < 0.005 && note(none, 440, from: 0.2, to: 2.8) < 0.005, "and at nought nothing is heard")

    // A sound shorter than the video.
    let cut = run(tool, [film, blip]).first
    let once = heard(cut?.file)
    check(note(once, 660, from: 0.05, to: 0.45) > 0.3 && note(once, 990, from: 0.55, to: 0.95) > 0.3, "a short sound is heard from the start")
    check(tone(cut?.file ?? film, from: 1.2, to: 2.8).level < 0.005 && cut?.file.map { near(playingTime($0), 3, 0.02) } == true && cut?.note == "New sound", "Cut: after it ends there is silence, and the video is as long as ever")
    let round = run(tool, [film, blip], ["fit": "loop"]).first
    let again = heard(round?.file)
    let turnsOf: [[Double]] = (0..<3).map { turn in
        let start = Double(turn)
        return [
            note(again, 660, from: start + 0.05, to: start + 0.45), note(again, 990, from: start + 0.05, to: start + 0.45),
            note(again, 660, from: start + 0.55, to: start + 0.95), note(again, 990, from: start + 0.55, to: start + 0.95),
        ]
    }
    print("     looped: " + turnsOf.map { String(format: "%.2f/%.2f then %.2f/%.2f", $0[0], $0[1], $0[2], $0[3]) }.joined(separator: ", "))
    check(turnsOf.allSatisfy { $0[0] > 0.3 && $0[1] < 0.03 && $0[2] < 0.03 && $0[3] > 0.3 }, "Loop: it comes round again and again, the first note then the second, to the end of the video")
    check(round?.note == "New sound, played 3 times" && round?.file.map { near(playingTime($0), 3, 0.02) && pictureData($0) == pictureData(film) } == true, "the note counts the times, and the video is still as long")
    // Where one turn meets the next, the sound carries straight on: no gap and no click.
    let join = again.count > 46000 ? again[43600..<44600].map { abs($0) }.max() ?? 9 : 9
    check(join < 0.75 && note(again, 990, from: 0.96, to: 0.995) > 0.2 && note(again, 660, from: 1.005, to: 1.04) > 0.2, "one turn runs straight into the next")

    // Other kinds of video.
    let held = Clip.make("held-sound.mov", turn: Clip.upright(height: 360))
    let upright = run(tool, [held, song]).first?.file
    check(upright.map { $0.pathExtension == "mov" && size($0, is: 360, 640) && pictureData($0) == pictureData(held) && apart(look($0, at: 1), look(held, at: 1)) < 1 } == true, "a video held upright stays upright, and a MOV stays a MOV")
    let hdr = Clip.bright("bright-sound.mov")
    let wide = run(tool, [hdr, song]).first?.file.map { inside($0) }
    check(wide?.pictureBytes == inside(hdr).pictureBytes && wide?.deep == true && wide?.curve == "ITU_R_2100_HLG" && wide?.sound == "aac ", "an HDR video keeps its picture as it is, and gains the sound")
    let silent = Clip.make("silent-sound.mp4", sound: .none)
    let voiced = run(tool, [silent, song], ["keep": "mix"]).first
    check(voiced?.note == "New sound, cut to the video's length" && near(note(heard(voiced?.file), 880, from: 0.2, to: 1.8), newLevel, newLevel * 0.08), "a video with no sound of its own simply gets the new one, even with Mix")
    let pro = Clip.make("prores-sound.mov", seconds: 1, codec: .proRes422)
    check(run(tool, [pro, song]).first?.file.map { inside($0).picture == "apcn" && pictureData($0) == pictureData(pro) } == true, "a ProRes video keeps its ProRes picture")

    // What it will not take.
    func refusal(_ inputs: [URL]) -> String {
        let made = run(tool, inputs)
        return made.count == 1 && made[0].failed && made[0].file == nil ? made[0].note : "not refused"
    }
    check(refusal([film, held]) == "Drop one video and one sound file. These are both videos.", "two videos are refused: \(refusal([film, held]))")
    check(refusal([song, blip]) == "Drop one video and one sound file. These are both sound files.", "two sound files are refused: \(refusal([song, blip]))")
    check(refusal([film, song, blip]) == "Drop one video and one sound file. These are 3 files." && refusal([film]) == "Drop one video and one sound file.", "three files, or one, are refused")
    let fake = Fixture.text("not-a-song.mp3", "hello")
    check(refusal([film, fake]) == "not-a-song.mp3 is not a video or a sound file that this Mac can open.", "a file that is neither is named: \(refusal([film, fake]))")

    let long = Clip.make("long-sound.mp4", seconds: 20, width: 1280, height: 720)
    let halted = watch(tool, [long, song], ["fit": "loop"], stopAt: 0.3)
    check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")
    check(kept.allSatisfy { (try? Data(contentsOf: $0.0)) == $0.1 && $0.1 != nil }, "the video and the sounds it was given are unchanged")
}

/// The colours of every dot of a picture, four bytes each, top row first.
private func colours(_ image: CGImage?) -> (bytes: [UInt8], wide: Int, high: Int)? {
    guard let image else { return nil }
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
        guard let context = CGContext(
            data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    return drawn ? (bytes, image.width, image.height) : nil
}

/// How two pictures of one size differ: on average inside a part of them and outside it (0 for the
/// same, 255 for black against white), how many dots differ a lot, and the box round those. The
/// part and the box are counted from the top left.
private func differ(_ one: CGImage?, _ two: CGImage?, in part: CGRect = .zero) -> (inside: Double, outside: Double, strong: Int, box: CGRect) {
    guard let a = colours(one), let b = colours(two), a.wide == b.wide, a.high == b.high else { return (255, 255, -1, .null) }
    var inside = 0, outside = 0, within = 0, strong = 0
    var left = a.wide, right = -1, top = a.high, bottom = -1
    for y in 0..<a.high {
        for x in 0..<a.wide {
            let at = (y * a.wide + x) * 4
            let red = abs(Int(a.bytes[at]) - Int(b.bytes[at])), green = abs(Int(a.bytes[at + 1]) - Int(b.bytes[at + 1]))
            let blue = abs(Int(a.bytes[at + 2]) - Int(b.bytes[at + 2]))
            if part.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
                inside += red + green + blue
                within += 1
            } else {
                outside += red + green + blue
            }
            if max(red, green, blue) > 90 {
                strong += 1
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
    }
    let rest = a.wide * a.high - within
    return (
        within > 0 ? Double(inside) / Double(within * 3) : 0, rest > 0 ? Double(outside) / Double(rest * 3) : 0, strong,
        strong > 0 ? CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1) : .null
    )
}

/// The words that can be read in a picture, by the Mac's own reading of text in pictures.
private func wordsSeen(_ image: CGImage?, _ languages: [String] = ["en-US"]) -> String {
    guard let image else { return "" }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = languages
    request.usesLanguageCorrection = true
    try? VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}

func checkBurnSubtitles() {
    section("Burn In Subtitles")
    let tool = BurnSubtitles()

    // Reading subtitle files. These need no video.
    do {
        let srt = "\u{FEFF}1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>Hello</i> there\r\nSecond row\r\n\r\n2\r\n00:00:03,000 --> 00:00:04,000 X1:10 Y1:20\r\n{\\an8}Up top &amp; more\r\n\r\n"
        let read = Subtitles.parse(srt)
        check(read.lines == [Script.Line(start: 1, end: 2.5, text: "Hello there\nSecond row"), Script.Line(start: 3, end: 4, text: "Up top & more")] && read.skipped == 0,
              "an .srt file is read: its times, its rows of words, and none of its numbers or marks")
        let vtt = "WEBVTT - made up\n\nNOTE a note\nover two rows\n\nSTYLE\n::cue { color: red }\n\nintro\n00:01.000 --> 00:02.500 line:0 position:50%\n<v Anna>Hello <b>there</b>\n\n01:00:03.000 --> 01:00:04.5\nAn hour in\n"
        let web = Subtitles.parse(vtt)
        check(web.lines == [Script.Line(start: 1, end: 2.5, text: "Hello there"), Script.Line(start: 3603, end: 3604.5, text: "An hour in")] && web.skipped == 0,
              "a .vtt file is read: times with or without hours, and its heading, notes, styles and names passed over")
        let crowded = Subtitles.parse("1\n00:00:01,000 --> 00:00:02,000\nOne\n2\n00:00:03,000 --> 00:00:04,000\nTwo\n")
        check(crowded.lines.map(\.text) == ["One", "Two"], "entries with no empty row between them are still told apart")
        let over = Subtitles.parse("00:00:05,000 --> 00:00:08,000\nLater\n\n00:00:01,000 --> 00:00:06,000\nSooner\n")
        check(over.lines == [Script.Line(start: 1, end: 5, text: "Sooner"), Script.Line(start: 5, end: 8, text: "Later")], "lines come back in the order they go up, and one comes down when the next goes up")
        let part = Subtitles.parse("1\n00:00:01,000 --> soon\nLost\n\n2\n00:00:05,000 --> 00:00:04,000\nBackwards\n\n3\n00:00:06,000 --> 00:00:07,000\nKept\n")
        check(part.lines.map(\.text) == ["Kept"] && part.skipped == 2, "an entry whose times cannot be read, or that ends before it starts, is counted and left out")
        check(Subtitles.parse("Just some words.\nNothing like a subtitle.\n").lines.isEmpty && Subtitles.parse("").lines.isEmpty, "a file with no times in it holds no subtitles")
        let inside = Subtitles.within([Script.Line(start: 1, end: 2, text: "a"), Script.Line(start: 2.5, end: 9, text: "b"), Script.Line(start: 3, end: 4, text: "c"), Script.Line(start: 100, end: 104, text: "d")], 3)
        check(inside == [Script.Line(start: 1, end: 2, text: "a"), Script.Line(start: 2.5, end: 3, text: "b")], "a line that starts after the end is left out, and one that runs past it comes down at the end")
        let western = Fixture.folder.appendingPathComponent("western.srt")
        try? Data([0x31, 0x0A] + Array("00:00:01,000 --> 00:00:02,000\nCaf".utf8) + [0xE9, 0x0A]).write(to: western)
        check((try? Subtitles.read(western))?.lines.first?.text == "Café", "an older file in the letters of western Europe is read too")
    }

    // Laying the words out, for pictures of every shape.
    do {
        let sizes = [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920), CGSize(width: 1080, height: 1080), CGSize(width: 320, height: 180), CGSize(width: 3840, height: 2160)]
        let long = "This one is a long line that goes on and on, far past what one row can hold, so that it has to be wrapped into two rows of much the same width."
        let texts = [
            "Short.", "Two rows,\nas they came.", "Three\nrows\ngiven.", long, String(repeating: "Pneumono", count: 12), String(repeating: "字幕", count: 40),
            "مرحبا بالعالم، كيف حالك اليوم؟", String(repeating: "word ", count: 80),
        ]
        var fits = true, whole = true, placed = true
        for size in sizes {
            for text in texts {
                for (kind, top, box) in [(SubtitleLook.Size.small, false, false), (.medium, true, false), (.large, false, true), (.large, true, true)] {
                    let look = SubtitleLook(size: kind, top: top, box: box), sheet = look.sheet(text, in: size)
                    let edge = (min(size.width, size.height) * 0.05).rounded()
                    if !(1...2).contains(sheet.rows.count) || sheet.frame.minX < size.width * 0.05 - 1 || sheet.frame.maxX > size.width * 0.95 + 1
                        || sheet.letters > look.height(in: size) || !CGRect(origin: .zero, size: size).contains(sheet.reach) || !sheet.reach.contains(sheet.frame) {
                        fits = false
                        print("     does not fit: \(text.prefix(20)) at \(size): \(sheet.rows.count) rows, \(sheet.frame)")
                    }
                    let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).joined(separator: " ")
                    if text.contains(" ") ? sheet.rows.joined(separator: " ") != words : sheet.rows.joined() != words {
                        whole = false
                        print("     words lost: \(text.prefix(20)) at \(size): \(sheet.rows)")
                    }
                    if top ? sheet.frame.minY != edge : sheet.frame.maxY != size.height - edge { placed = false }
                }
            }
        }
        check(fits, "whatever the words and the shape of the picture, they are laid out in one row or two, inside the picture with room at the sides")
        check(whole, "with every word kept, in order")
        check(placed, "near the bottom, or near the top when asked")
        let wide = CGSize(width: 1920, height: 1080), tall = CGSize(width: 1080, height: 1920)
        let look = SubtitleLook()
        check(look.height(in: wide) == 54 && look.height(in: tall) == 54 && SubtitleLook(size: .small).height(in: wide) < 54 && SubtitleLook(size: .large).height(in: wide) > 54,
              "the letters are a share of the picture's shorter side, so a tall video and a wide one read alike")
        check(look.sheet("Two rows,\nas they came.", in: wide).rows == ["Two rows,", "as they came."] && look.sheet("Three\nrows\ngiven.", in: wide).rows == ["Three rows given."],
              "two rows that fit are kept as they came, and three are run together")
        let halved = look.sheet("The first half of this long line ends here, and the second half of it goes on over there.", in: wide)
        check(halved.rows == ["The first half of this long line ends here,", "and the second half of it goes on over there."] && halved.letters == 54,
              "a line too long for one row is split after a comma, into two of much the same width")
        let split = look.sheet(long, in: wide)
        print("     the long line at 1920 by 1080: \(split.rows) in letters \(Int(split.letters)) high; at 1080 by 1920: letters \(Int(look.sheet(long, in: tall).letters)) high")
        check(split.rows == ["This one is a long line that goes on and on, far past what one row can hold,", "so that it has to be wrapped into two rows of much the same width."]
            && split.letters < 54 && split.letters > 40 && look.sheet(long, in: tall).letters < split.letters && look.sheet(long, in: tall).rows.count == 2,
              "and where two rows are still too wide, the letters are made smaller until they fit")
        let image = look.picture(of: split)
        let dots = colours(image)?.bytes ?? []
        var white = 0, black = 0, clear = 0
        for at in stride(from: 0, to: dots.count, by: 4) {
            if dots[at + 3] == 0 { clear += 1 } else if dots[at + 3] > 240 { if dots[at] > 240 { white += 1 } else if dots[at] < 15 { black += 1 } }
        }
        check(image.map { CGFloat($0.width) == split.reach.width && CGFloat($0.height) == split.reach.height } == true && white > 5000 && black > 5000 && clear > white,
              "the words are drawn white with a dark edge on a clear sheet (\(white) white dots, \(black) black)")
    }

    // A film to draw on: plain enough that a change in it can be told from the wear of saving it again.
    let film = Clip.make("words.mp4", seconds: 4, width: 1280, height: 720, busy: false, title: "Check Film")
    let picture = CGSize(width: 1280, height: 720)
    let long = "This one is a long line that goes on and on, far past what one row can hold, so that it has to be wrapped into two rows of much the same width."
    let script = """
    1
    00:00:00,500 --> 00:00:01,500
    The quick brown fox jumps over the lazy dog.

    2
    00:00:02,000 --> 00:00:03,000
    Café déjà vu, señor. Ångström!
    مرحبا بالعالم، كيف حالك اليوم؟

    3
    00:00:03,200 --> 00:00:09,000
    \(long)

    4
    00:01:40,000 --> 00:01:44,000
    Past the end.

    """
    let srt = Fixture.text("words.srt", script)
    let kept = [film, srt].map { ($0, try? Data(contentsOf: $0)) }
    let first = "The quick brown fox jumps over the lazy dog."

    let made = watch(tool, [film, srt])
    guard let file = made.outputs.first?.file, made.outputs.first?.failed == false else {
        check(false, "Burn In Subtitles: \(made.outputs.first?.note ?? "")")
        return
    }
    let now = inside(file), was = inside(film)
    print("     \(file.lastPathComponent): \(Bytes.text(file.bytes)) from \(Bytes.text(film.bytes)), \(now.picture), \(now.frames) frames, note \"\(made.outputs[0].note)\"")
    check(made.outputs.count == 1 && made.outputs[0].source == nil && file.lastPathComponent == "words.mp4" && made.left == ["words.mp4"], "Burn In Subtitles makes one video from the video and its subtitle file, and nothing else")
    check(size(file, is: 1280, 720) && near(playingTime(file), 4, 0.02) && now.picture == "avc1" && now.frames == was.frames && now.title == "Check Film", "it is the same size and length, with every frame and its title")
    check(now.sound == "aac " && now.soundBytes == was.soundBytes && near(tone(file).pitch, 440, 5), "its sound is the original's, byte for byte")
    check(made.outputs[0].note == "3 subtitles" && made.reports.count > 20 && made.reports == made.reports.sorted() && made.reports.last == 1, "the note counts the subtitles that fall inside the video, and progress climbs to the end")

    // At a moment inside a subtitle, the dots where the words go have changed, and no others.
    let usual = SubtitleLook(), sheet = usual.sheet(first, in: picture)
    let during = differ(frame(film, at: 1), frame(file, at: 1), in: sheet.reach)
    print(String(format: "     at 1 s: changed by %.1f where the words go and %.2f elsewhere; %d dots changed a lot, inside %@; the words go in %@", during.inside, during.outside, during.strong, "\(during.box)", "\(sheet.reach)"))
    check(during.inside > 25 && during.strong > 3000, "at a moment inside a subtitle the dots where its words go have changed")
    check(during.outside < 2 && sheet.reach.insetBy(dx: -2, dy: -2).contains(during.box), "and elsewhere they have not")
    check(during.box.width > sheet.frame.width * 0.95 && abs(during.box.midX - 640) < 4, "the words are as wide as they were laid out, in the middle")
    let seen = wordsSeen(frame(file, at: 1))
    print("     read back from the picture: \(seen.replacingOccurrences(of: "\n", with: " / "))")
    check(seen.contains(first), "they can be read back from the picture: \(first)")
    let between = differ(frame(film, at: 1.75), frame(file, at: 1.75), in: sheet.reach)
    print(String(format: "     at 1.75 s, between subtitles: changed by %.2f there and %.2f elsewhere, %d dots a lot", between.inside, between.outside, between.strong))
    check(between.inside < 2 && between.outside < 2 && between.strong == 0 && !wordsSeen(frame(file, at: 1.75)).contains("fox"), "between subtitles nothing has changed")
    let edges = [14.0 / 30, 15.0 / 30, 44.0 / 30, 45.0 / 30].map { differ(frame(film, at: $0), frame(file, at: $0)).strong }
    check(edges[0] == 0 && edges[1] > 3000 && edges[2] > 3000 && edges[3] == 0, "a subtitle goes up on the frame its time falls on and is gone on the frame it ends at \(edges)")

    // Accents, and a line written from right to left.
    let both = "Café déjà vu, señor. Ångström!\nمرحبا بالعالم، كيف حالك اليوم؟"
    let pair = usual.sheet(both, in: picture), second = differ(frame(film, at: 2.5), frame(file, at: 2.5), in: pair.reach)
    let accents = wordsSeen(frame(file, at: 2.5), ["fr-FR", "es-ES", "sv-SE"])
    print("     read back at 2.5 s: \(accents.replacingOccurrences(of: "\n", with: " / "))")
    check(pair.rows.count == 2 && second.inside > 25 && second.outside < 2 && second.box.height > pair.frame.height * 0.8, "a subtitle of two rows is drawn as two rows")
    check(accents.contains("Café déjà vu, señor."), "letters with accents are drawn, and read back")
    let reads = (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? []
    if reads.contains("ar-SA") {
        let arabic = wordsSeen(frame(file, at: 2.5), ["ar-SA"])
        print("     read back as Arabic: \(arabic.replacingOccurrences(of: "\n", with: " / "))")
        check(arabic.contains("مرحبا بالعالم") && arabic.contains("كيف حالك اليوم"), "a line written from right to left is drawn joined up and in its own order, and read back")
    } else {
        print("     NOT CHECKED: this Mac does not read Arabic in pictures, so the right-to-left line was only seen to be drawn")
    }
    // The Arabic row is as wide as its letters, joined up, are laid out: loose letters would be wider.
    check(second.box.maxY > pair.frame.minY + pair.frame.height * 0.75, "the right-to-left row is drawn under the first")

    // A long line, and one that runs past the end of the video.
    let wrapped = usual.sheet(long, in: picture), third = differ(frame(film, at: 3.5), frame(file, at: 3.5), in: wrapped.reach)
    check(wrapped.rows.count == 2 && third.inside > 25 && third.outside < 2 && third.box.minX >= 1280 * 0.05 - 3 && third.box.maxX <= 1280 * 0.95 + 3, "a long line is wrapped into two rows that stay inside the picture")
    check(differ(frame(film, at: 3.9), frame(file, at: 3.9)).strong > 3000, "a subtitle that runs past the end of the video stays up to the end, and one that starts after it is ignored")

    // The options.
    let small = run(tool, [film, srt], ["size": "small"]).first?.file, large = run(tool, [film, srt], ["size": "large"]).first?.file
    let heights = [small, file, large].map { differ(frame(film, at: 1), frame($0, at: 1)).box }
    let reaches = [SubtitleLook.Size.small, .medium, .large].map { SubtitleLook(size: $0).sheet(first, in: picture).reach }
    print("     small, medium and large words are \(heights.map { Int($0.height) }) dots high and \(heights.map { Int($0.width) }) wide")
    check(heights[0].height < heights[1].height && heights[1].height < heights[2].height && heights[0].width < heights[1].width && heights[1].width < heights[2].width
        && zip(heights, reaches).allSatisfy { $1.insetBy(dx: -2, dy: -2).contains($0) }, "Small, Medium and Large draw the words smaller and larger, each where it was laid out")
    let top = run(tool, [film, srt], ["place": "top"]).first?.file
    let above = SubtitleLook(top: true).sheet(first, in: picture), high = differ(frame(film, at: 1), frame(top, at: 1), in: above.reach)
    check(above.reach.maxY < 120 && high.inside > 25 && high.outside < 2 && above.reach.insetBy(dx: -2, dy: -2).contains(high.box) && wordsSeen(frame(top, at: 1)).contains(first), "Top draws them near the top instead")
    let boxed = run(tool, [film, srt], ["box": "yes"]).first?.file
    let band = SubtitleLook(box: true).sheet(first, in: picture), dark = differ(frame(film, at: 1), frame(boxed, at: 1), in: band.reach)
    // A dot of the band well clear of the letters: just inside its left end, half way up.
    let spot = CGRect(x: band.reach.minX + 4, y: band.reach.midY - 3, width: 6, height: 6)
    let plainSpot = colours(frame(film, at: 1)?.cropping(to: spot)), bandSpot = colours(frame(boxed, at: 1)?.cropping(to: spot))
    let lightBefore = plainSpot.map { Double($0.bytes.reduce(0) { $0 + Int($1) }) } ?? 0, lightAfter = bandSpot.map { Double($0.bytes.reduce(0) { $0 + Int($1) }) } ?? 1e9
    print(String(format: "     with the band: changed by %.1f inside it (%.1f without), and a dot of the band is %.0f%% as bright as it was", dark.inside, during.inside, (lightAfter - 255 * 36) / max(lightBefore - 255 * 36, 1) * 100))
    check(band.reach.contains(sheet.reach) && dark.inside > during.inside && dark.outside < 2 && (lightAfter - 255 * 36) < (lightBefore - 255 * 36) * 0.6 && wordsSeen(frame(boxed, at: 1)).contains(first),
          "the band darkens the picture behind the words, and only there")

    // A .vtt file, and the files in the other order.
    let vtt = Fixture.text("words.vtt", "WEBVTT\n\n00:00.500 --> 00:01.500\n\(first)\n")
    let web = run(tool, [vtt, film]).first
    check(web?.note == "1 subtitle" && differ(frame(file, at: 1), frame(web?.file, at: 1)).inside < 1.5 && differ(frame(film, at: 2.5), frame(web?.file, at: 2.5)).strong == 0,
          "a .vtt file given before the video draws the same words")
    check(FileList.gather([film, srt, vtt], kinds: tool.accepts) == [film, srt, vtt], "videos, .srt and .vtt files are all taken when dropped")

    // Videos stored turned, tall videos, and HDR.
    let held = Clip.make("held-words.mov", seconds: 3, turn: Clip.upright(height: 360), busy: false)
    let stood = run(tool, [held, srt]).first?.file
    let narrow = usual.sheet(first, in: CGSize(width: 360, height: 640)), upright = differ(frame(held, at: 1), frame(stood, at: 1), in: narrow.reach)
    print(String(format: "     held upright: %@, changed by %.1f where the words go and %.2f elsewhere, read back: %@", "\(videoSize(stood ?? held))", upright.inside, upright.outside, wordsSeen(frame(stood, at: 1)).replacingOccurrences(of: "\n", with: " / ")))
    check(stood?.pathExtension == "mov" && size(stood, is: 360, 640) && whiteCorner(look(stood ?? film, at: 1.75)) == whiteCorner(look(held, at: 1.75)) && apart(look(stood ?? film, at: 1.75), look(held, at: 1.75)) < 3,
          "a video stored on its side comes out the right way up, as it was shown")
    check(narrow.rows.count == 2 && upright.inside > 20 && upright.outside < 2 && narrow.reach.insetBy(dx: -2, dy: -2).contains(upright.box) && bare(wordsSeen(frame(stood, at: 1))) == bare(first),
          "with the words across the bottom of the picture as it is shown, the right way up")
    let tall = Clip.make("tall-words.mp4", seconds: 4, width: 540, height: 960, busy: false)
    let thin = run(tool, [tall, srt]).first?.file
    let squeezed = usual.sheet(long, in: CGSize(width: 540, height: 960)), stack = differ(frame(tall, at: 3.5), frame(thin, at: 3.5), in: squeezed.reach)
    print("     tall: letters \(Int(squeezed.letters)) high, \(stack.strong) dots changed a lot inside \(stack.box), \(String(format: "%.2f", stack.outside)) elsewhere")
    check(squeezed.rows.count == 2 && stack.strong > 500 && stack.outside < 2 && stack.box.minX >= 540 * 0.05 - 3 && stack.box.maxX <= 540 * 0.95 + 3 && squeezed.reach.insetBy(dx: -2, dy: -2).contains(stack.box) && squeezed.frame.maxY <= 960 - 27,
          "on a tall video a long line still goes in two rows inside the picture")
    let odd = Clip.make("odd-words.mp4", seconds: 2, width: 854, height: 480, busy: false)
    check(run(tool, [odd, srt]).first?.file.map { size($0, is: 854, 480) && wordsSeen(frame($0, at: 1)).contains(first) } == true, "a video of another size is drawn on at its own size")
    let hdr = Clip.bright("bright-words.mov")
    let toned = run(tool, [hdr, srt]).first?.file
    if let toned {
        let after = inside(toned), usual = run(CropVideo(), [hdr], ["shape": "4:3"]).first?.file.map { inside($0) }
        print("     HDR: \(after.picture), \(after.curve), \(after.deep ? "ten" : "eight") bits, look differs by \(apart(look(hdr, at: 1.75), look(toned, at: 1.75))); Crop Video makes \(usual?.picture ?? "?"), \(usual?.curve ?? "?")")
        check(after.curve == "ITU_R_709_2" && !after.deep && after.picture == usual?.picture && after.curve == usual?.curve && after.deep == usual?.deep, "an HDR video is brought to the plain range, as Crop Video does")
        check(apart(look(hdr, at: 1.75), look(toned, at: 1.75)) < 12 && bare(wordsSeen(frame(toned, at: 1))) == bare(first), "it still looks much the same, with the words on it")
    } else {
        check(false, "an HDR video has its subtitles burned in")
    }
    let camera = Clip.make("camera-words.mov", sound: .plain)
    let raw = run(tool, [camera, srt]).first?.file.map { inside($0) }
    check(raw?.sound == "lpcm" && raw?.soundBytes == inside(camera).soundBytes && raw?.depth == 16, "sound stored as plain samples in a MOV is carried over as it is too")

    // What it will not take.
    func refusal(_ inputs: [URL], _ changes: [String: String] = [:]) -> String {
        let made = run(tool, inputs, changes)
        return made.count == 1 && made[0].failed && made[0].file == nil ? made[0].note : "not refused"
    }
    let prose = Fixture.text("prose.srt", "Just some words.\nNothing like a subtitle.\n"), empty = Fixture.text("empty.vtt", "")
    check(refusal([film, prose]) == "prose.srt has no subtitles in it that can be read. Each needs a line of times, such as 00:00:01,000 --> 00:00:04,000."
        && refusal([film, empty]).hasPrefix("empty.vtt has no subtitles in it"), "a broken subtitle file fails plainly: \(refusal([film, prose]))")
    let late = Fixture.text("late.srt", "1\n00:01:40,000 --> 00:01:44,000\nPast the end.\n")
    check(refusal([film, late]) == "None of the subtitles in late.srt fall inside this video, which is 0:04 long.", "so does one whose every line comes after the video has ended")
    let some = run(tool, [film, Fixture.text("some.srt", "1\n00:00:01,000 --> soon\nLost\n\n2\n00:00:02,000 --> 00:00:03,000\nKept\n")]).first
    check(some?.failed == false && some?.note == "1 subtitle, 1 could not be read", "one bad entry among good ones is left out, and the note says so")
    check(refusal([film, held, srt]) == "Drop one video, and its subtitle file if it has one. These are 2 videos." && refusal([film, srt, late]) == "Drop one video, and its subtitle file if it has one. These are 2 subtitle files."
        && refusal([srt]) == "Add the video these subtitles go with.", "two videos, two subtitle files, or subtitles with no video are refused, saying what to drop")
    check(refusal([Fixture.text("not-a-film.mp4", "hello"), srt]) == Movie.unreadable, "a file that is no video fails plainly")
    let mute = Clip.make("mute-words.mp4", sound: .none)
    check(refusal([mute]) == "This video has no sound, so there is no speech to write out. Add a subtitle file.", "with no subtitle file, a video with no sound fails plainly")
    check(run(tool, [mute, srt]).first?.file.map { !hasSound($0) && wordsSeen(frame($0, at: 1)).contains(first) } == true, "though with a subtitle file it needs no sound")

    let lengthy = Clip.make("long-words.mp4", seconds: 20, width: 1280, height: 720)
    let halted = watch(tool, [lengthy, srt], stopAt: 0.3)
    check(halted.stopped && halted.left.isEmpty, "stopped part way, it leaves no half-made file")

    // With no subtitle file, the speech is written out first.
    checkSpokenSubtitles(tool)
    check(kept.allSatisfy { (try? Data(contentsOf: $0.0)) == $0.1 && $0.1 != nil }, "the video and the subtitle file it was given are unchanged")
}

private func checkSpokenSubtitles(_ tool: BurnSubtitles) {
    let said = "The quick brown fox jumps over the lazy dog. [[slnc 1500]] After a pause, the second sentence begins."
    guard let speech = spoken("burn-speech.aiff", said) else {
        print("     NOT CHECKED: the Mac's voice could not be recorded, so no speech was burned in")
        return
    }
    let length = playingTime(speech)
    let silent = Clip.make("talk-picture.mp4", seconds: (length + 0.5).rounded(.up), width: 1280, height: 720, busy: false, sound: .none)
    guard let talkie = assembled("talkie-words.mov", picture: silent, sounds: [(speech, "en-US")]) else {
        check(false, "a film with speech in it could be made")
        return
    }
    // What Transcribe makes of the same speech says which words to expect, and when.
    let titles = run(Transcribe(), [talkie], ["as": "subtitles", "language": "en-US"]).first
    if let titles, titles.failed, titles.note.contains("has not yet got") || titles.note.contains("needs macOS") || titles.note.contains("not allowed") {
        let burned = run(tool, [talkie], ["language": "en-US"]).first
        check(burned?.failed == true && burned?.note == titles.note, "where speech cannot be written out, it fails plainly: \(burned?.note ?? "")")
        print("     NOT CHECKED: speech cannot be recognised here, so none was burned in")
        return
    }
    let shown = cues(titles?.text ?? "")
    let made = watch(tool, [talkie], ["language": "en-US"])
    guard let file = made.outputs.first?.file, !shown.isEmpty else {
        check(false, "with no subtitle file the speech is written out and burned in: \(made.outputs.first?.note ?? "")")
        return
    }
    print("     heard: \(shown.map { "\(Script.stamp($0.start)) \($0.rows.joined(separator: " / "))" }.joined(separator: "; ")); note \"\(made.outputs[0].note)\"")
    check(made.outputs[0].note == "\(shown.count) \(shown.count == 1 ? "subtitle" : "subtitles"), written out from the speech" && file.lastPathComponent == "talkie-words.mov" && made.left == ["talkie-words.mov"],
          "with no subtitle file, the speech in the video is written out and burned in")
    let middle = (shown[0].start + min(shown[0].end, playingTime(talkie))) / 2
    let read = wordsSeen(frame(file, at: middle))
    print("     read back at \(String(format: "%.2f", middle)) s: \(read.replacingOccurrences(of: "\n", with: " / "))")
    check(bare(read) == bare(shown[0].rows.joined(separator: " ")) && bare(read).contains("quick brown fox"), "the words on the picture are the words spoken then")
    print("     sound \(inside(file).sound) \(inside(file).soundBytes) bytes from \(inside(talkie).sound) \(inside(talkie).soundBytes); progress \(made.reports.prefix(6).map { String(format: "%.2f", $0) }) and \(made.reports.count - 6) more")
    // The voice's samples do not end on a tick of the film's own clock, which counts in six-hundredths
    // of a second, so the last fraction of a tick is not taken: at most 37 samples here.
    check(inside(file).sound == inside(talkie).sound && abs(inside(file).soundBytes - inside(talkie).soundBytes) <= 148 && made.reports == made.reports.sorted() && made.reports.last == 1 && made.reports.contains { $0 > 0.05 && $0 < 0.4 } && made.reports.contains { $0 > 0.45 && $0 < 0.95 },
          "the sound is carried over as it is, to the last tick of the film's clock, and progress climbs through the listening and the drawing")
    let welsh = run(tool, [talkie], ["language": "cy-GB"]).first
    check(welsh?.failed == true && welsh?.note == "This Mac cannot write out speech in Welsh (United Kingdom).", "a language that cannot be done on this Mac fails plainly: \(welsh?.note ?? "")")
    let hum = Clip.make("hum-words.mp4", seconds: 3)
    let none = run(tool, [hum], ["language": "en-US"]).first
    check(none?.failed == true && none?.note == "No speech in English (United States) could be made out in this video. Add a subtitle file instead.", "a video with no speech in it fails plainly: \(none?.note ?? "")")
}
