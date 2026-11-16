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
            check(choices.map(\.0) == ["m4a", "wav", "aiff"] + (ConvertAudio.writesFLAC ? ["flac"] : []) && !choices.contains { $0.0 == "mp3" }, "Convert Audio offers M4A, WAV, AIFF, and FLAC only where it can be written; never MP3")
        }
        check(kinds.hint == "MP3 can be read, but macOS cannot write it.", "the reason there is no MP3 is given")
        check(tool.options[1].when?(Settings(["format": "m4a"])) == true && tool.options[1].when?(Settings(["format": "wav"])) == false, "the bitrate is only offered for M4A")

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
