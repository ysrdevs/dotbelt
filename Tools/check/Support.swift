// What every check shares: the counting of passes and failures, a way to run a tool with no app, and
// made-up files to run it on. Nothing here ever touches a file outside the folder it is given.

import AVFoundation
import AppKit
import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers

var failures = 0
var passes = 0

func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok   " : "FAIL ", what)
    if ok { passes += 1 } else { failures += 1 }
}

func section(_ name: String) {
    print("\n== \(name)")
}

/// The folder all made-up files and all results go into. Set by main.swift.
var scratch = URL(fileURLWithPath: "/tmp/dotbelt-check")
private var runs = 0

/// Runs a file tool on `inputs` with its usual settings plus `changes`, into a fresh folder.
@discardableResult
func run(_ tool: FileTool, _ inputs: [URL], _ changes: [String: String] = [:]) -> [Output] {
    runs += 1
    let folder = scratch.appendingPathComponent("out/\(tool.info.id)-\(runs)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let job = Job(inputs: inputs, settings: Settings(for: tool.options, changes), folder: folder)
    do {
        return try tool.run(job)
    } catch {
        return [Output(note: error.localizedDescription, failed: true)]
    }
}

/// Runs a text tool with its usual settings plus `changes`.
func run(_ tool: TextTool, _ input: [String: String], _ changes: [String: String] = [:]) -> TextResult {
    tool.run(input, Settings(for: tool.options, changes))
}

/// Checks every tool on a shelf says enough about itself to be listed and found.
func checkShelf(_ tools: [Tool], _ group: ToolGroup) {
    for tool in tools {
        let info = tool.info
        let good = info.group == group && !info.name.isEmpty && info.summary.hasSuffix(".")
            && info.id == info.id.lowercased() && !info.id.contains(" ")
            && NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil) != nil
        check(good, "\(info.id) is listed properly, and its symbol \(info.symbol) exists")
    }
    check(Set(tools.map(\.info.id)).count == tools.count, "no two tools on the \(group.name) shelf share an id")
}

enum Fixture {
    static var folder: URL {
        let url = scratch.appendingPathComponent("fixtures", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    /// A drawn picture with plenty of detail: a gradient, soft noise and shapes. `words` are written
    /// large in black on a white band, for reading back. `alpha` leaves the corners see-through.
    static func drawing(width: Int = 1600, height: Int = 1200, alpha: Bool = false, words: String? = nil) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let w = CGFloat(width), h = CGFloat(height)
        if alpha { context.addEllipse(in: CGRect(x: 0, y: 0, width: w, height: h)); context.clip() }
        let colors = [CGColor(srgbRed: 0.1, green: 0.3, blue: 0.7, alpha: 1), CGColor(srgbRed: 0.95, green: 0.6, blue: 0.2, alpha: 1)] as CFArray
        context.drawLinearGradient(
            CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!, start: .zero, end: CGPoint(x: w, y: h), options: []
        )
        // Noise, so that the picture does not squeeze down to nothing.
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> CGFloat {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return CGFloat(seed % 10_000) / 10_000
        }
        for _ in 0..<(width * height / 900) {
            context.setFillColor(CGColor(srgbRed: next(), green: next(), blue: next(), alpha: 0.5))
            context.fill(CGRect(x: next() * w, y: next() * h, width: 2 + next() * 6, height: 2 + next() * 6))
        }
        for index in 0..<6 {
            context.setFillColor(CGColor(srgbRed: next(), green: next(), blue: next(), alpha: 0.85))
            let side = h * (0.12 + next() * 0.2)
            let box = CGRect(x: next() * (w - side), y: next() * (h - side), width: side, height: side)
            if index % 2 == 0 { context.fillEllipse(in: box) } else { context.fill(box) }
        }
        if let words {
            let band = CGRect(x: w * 0.08, y: h * 0.38, width: w * 0.84, height: h * 0.24)
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(band)
            draw(words, in: band.insetBy(dx: band.height * 0.2, dy: band.height * 0.22), size: band.height * 0.42, on: context)
        }
        return context.makeImage()!
    }

    private static func draw(_ words: String, in box: CGRect, size: CGFloat, on context: CGContext) {
        let text = NSAttributedString(string: words, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.black,
        ])
        let frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), nil
        )
        CTFrameDraw(frame, context)
    }

    /// A picture file. `gps` adds a place, a camera and a date to it. `turn` is the EXIF orientation
    /// stored in the file (6 means the camera was held on its side).
    @discardableResult
    static func photo(
        _ name: String, width: Int = 1600, height: Int = 1200, kind: UTType = .jpeg, alpha: Bool = false,
        gps: Bool = false, turn: Int = 1, words: String? = nil
    ) -> URL {
        let url = folder.appendingPathComponent(name)
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95, kCGImagePropertyOrientation: turn]
        if gps {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 51.5007, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 0.1246, kCGImagePropertyGPSLongitudeRef: "W",
            ] as [CFString: Any]
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "Dotbelt", kCGImagePropertyTIFFModel: "Check Camera"] as [CFString: Any]
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"] as [CFString: Any]
        }
        let target = CGImageDestinationCreateWithURL(url as CFURL, kind.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(target, drawing(width: width, height: height, alpha: alpha, words: words), properties as CFDictionary)
        CGImageDestinationFinalize(target)
        return url
    }

    /// A PDF with `pages` pages, each saying "Page 1", "Page 2" and so on (or what `words` gives), on
    /// US Letter paper. `picture` puts a large photograph on every page. `password` locks it.
    @discardableResult
    static func pdf(
        _ name: String, pages: Int = 3, picture: Bool = false, password: String? = nil,
        words: (Int) -> String = { "Page \($0 + 1)" }
    ) -> URL {
        let url = folder.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = CGContext(url as CFURL, mediaBox: &box, nil)!
        let image = picture ? drawing(width: 2400, height: 1800) : nil
        for page in 0..<pages {
            context.beginPDFPage(nil)
            if let image { context.draw(image, in: CGRect(x: 56, y: 300, width: 500, height: 375)) }
            draw(words(page), in: CGRect(x: 56, y: 700, width: 500, height: 60), size: 36, on: context)
            context.endPDFPage()
        }
        context.closePDF()
        if let password, let document = PDFDocument(url: url) {
            document.write(to: url, withOptions: [.userPasswordOption: password, .ownerPasswordOption: password])
        }
        return url
    }

    /// A short video: a bar moving over a changing colour, with a steady tone if `sound` is on.
    @discardableResult
    static func video(
        _ name: String, seconds: Double = 2, width: Int = 640, height: Int = 360, fps: Int = 30, sound: Bool = true
    ) -> URL {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let writer = try! AVAssetWriter(outputURL: url, fileType: url.pathExtension == "mov" ? .mov : .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000] as [String: Any],
        ])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)
        var audio: AVAssetWriterInput?
        if sound {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
            ])
            writer.add(input)
            audio = input
        }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let count = Int(seconds * Double(fps)), samples = Int(seconds * 44100)
        var drawn = 0, sounded = 0
        var layout = AudioStreamBasicDescription(
            mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &layout, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format
        )
        // The writer weaves picture and sound, so give it whichever it will take.
        while drawn < count || (audio != nil && sounded < samples) {
            var took = false
            if let audio, sounded < samples, audio.isReadyForMoreMediaData {
                let piece = min(8820, samples - sounded)
                var mixed = [Float](repeating: 0, count: piece * 2)
                for index in 0..<piece {
                    let value = Float(sin(Double(sounded + index) * 2 * .pi * 440 / 44100) * 0.4)
                    mixed[index * 2] = value
                    mixed[index * 2 + 1] = value
                }
                var block: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: piece * 8, blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil, offsetToData: 0, dataLength: piece * 8, flags: kCMBlockBufferAssureMemoryNowFlag,
                    blockBufferOut: &block
                )
                CMBlockBufferReplaceDataBytes(with: mixed, blockBuffer: block!, offsetIntoDestination: 0, dataLength: piece * 8)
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
                let along = CGFloat(drawn) / CGFloat(max(count - 1, 1))
                context.setFillColor(CGColor(srgbRed: 0.1 + 0.5 * along, green: 0.3, blue: 0.7 - 0.5 * along, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.setFillColor(CGColor(srgbRed: 1, green: 0.9, blue: 0.3, alpha: 1))
                context.fill(CGRect(x: along * CGFloat(width - 80), y: CGFloat(height) * 0.3, width: 80, height: CGFloat(height) * 0.4))
                CVPixelBufferUnlockBaseAddress(buffer, [])
                frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(drawn), timescale: CMTimeScale(fps)))
                drawn += 1
                if drawn == count { video.markAsFinished() }
                took = true
            }
            if !took { usleep(1000) }
        }
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(samples), timescale: 44100))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return url
    }

    /// A sound file with a steady tone: .wav, .aiff, .caf or .m4a, going by the name.
    @discardableResult
    static func audio(_ name: String, seconds: Double = 2, pitch: Double = 440) -> URL {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let ext = url.pathExtension.lowercased()
        let settings: [String: Any] = ext == "m4a"
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
            : [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: ext == "aiff" || ext == "aif",
            ]
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let count = AVAudioFrameCount(seconds * 44100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        for channel in 0..<2 {
            let data = buffer.floatChannelData![channel]
            for index in 0..<Int(count) { data[index] = Float(sin(Double(index) * 2 * .pi * pitch / 44100) * 0.4) }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            try file.write(from: buffer)
        } catch {
            print("     could not make \(name): \(error.localizedDescription)")
        }
        return url
    }

    /// A text file.
    @discardableResult
    static func text(_ name: String, _ contents: String) -> URL {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

/// How long a video or sound file plays, in seconds.
func playingTime(_ url: URL) -> Double {
    (try? Wait.on { try await AVURLAsset(url: url).load(.duration).seconds }) ?? 0
}

/// The picture size of a video, as it is shown.
func videoSize(_ url: URL) -> CGSize {
    (try? Wait.on { () -> CGSize in
        guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else { return .zero }
        let size = try await track.load(.naturalSize).applying(try await track.load(.preferredTransform))
        return CGSize(width: abs(size.width), height: abs(size.height))
    }) ?? .zero
}

/// Whether a video or sound file has sound in it.
func hasSound(_ url: URL) -> Bool {
    (try? Wait.on { try await !AVURLAsset(url: url).loadTracks(withMediaType: .audio).isEmpty }) ?? false
}
