import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Saves animated GIFs as MP4 videos (H.264) that play anywhere. Every frame is shown for as long as
/// the GIF shows it.
struct GIFToVideo: EachFileTool {
    let info = ToolInfo(
        id: "gif-to-video", name: "GIF to Video", summary: "Save a GIF as an MP4 video that plays anywhere.",
        group: .media, symbol: "play.rectangle.fill", words: ["animated", "animation", "mp4", "movie", "convert", "loop", "h264"]
    )
    let accepts: [UTType] = [.gif]
    let verb = "Make Video"
    /// The video chip takes a few films at once, not dozens.
    let lanes = 3
    let doing = "Making video"
    let options = [
        Option(
            key: "loops", label: "Play it", kind: .slider(1...10, step: 1, unit: "×"), start: "1",
            hint: "A GIF goes round for ever and a video plays once, so a short GIF makes a very short video."
        ),
    ]

    /// How long each frame of a GIF is shown, in hundredths of a second, which is what GIFs count in.
    /// A frame that asks for no time at all, or a hundredth, is given a tenth of a second, as browsers do.
    static func delays(in source: CGImageSource) -> [Int] {
        (0..<CGImageSourceGetCount(source)).map { index in
            let all = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let frame = all?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let seconds = frame?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? frame?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
            let hundredths = Int((seconds * 100).rounded())
            return hundredths < 2 ? 10 : hundredths
        }
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let wrong = "This is not a GIF that can be opened."
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetType(source) == UTType.gif.identifier as CFString,
              let first = CGImageSourceCreateImageAtIndex(source, 0, nil), first.width > 0, first.height > 0
        else { throw Problem(wrong) }
        var delays = GIFToVideo.delays(in: source)
        // A GIF that does not move is shown for a second each time round.
        if delays.count == 1 { delays = [100] }
        let loops = min(max(job.settings.whole("loops"), 1), 10)
        let size = Fitting.even(CGSize(width: first.width, height: first.height))
        let round = delays.reduce(0, +)
        let rate = Double(delays.count) * 100 / Double(max(round, 1))

        let place = job.place(like: input, "mp4")
        // The writer keeps working files of its own until it is let go, so it is let go before this
        // returns, leaving only the finished file, or nothing.
        try autoreleasepool {
            do {
                try write(source, delays: delays, loops: loops, size: size, rate: rate, to: place, job)
            } catch {
                try? FileManager.default.removeItem(at: place)
                throw error
            }
        }
        let frames = delays.count * loops
        return Output(source: input, file: place, note: "\(frames) frames, \(Clock.text(Double(round * loops) / 100)) long")
    }

    private func write(_ source: CGImageSource, delays: [Int], loops: Int, size: CGSize, rate: Double, to place: URL, _ job: Job) throws {
        let unsaved = "The video could not be saved."
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: place, fileType: .mp4)
        } catch {
            throw Movie.problem(error, or: unsaved)
        }
        writer.shouldOptimizeForNetworkUse = true
        var form = Recode.Form.picture(hevc: Recode.Form.needsHEVC(size), size, rate: rate, level: .high)
        // A GIF's colours are a screen's. The video says so, and they are carried over as they are.
        form[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        guard writer.canApply(outputSettings: form, forMediaType: .video) else { throw Problem("This GIF is too large to save as a video.") }
        let picture = AVAssetWriterInput(mediaType: .video, outputSettings: form)
        picture.expectsMediaDataInRealTime = false
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        guard writer.canAdd(picture) else { throw Problem(unsaved) }
        writer.add(picture)
        guard writer.startWriting() else { throw Movie.problem(writer.error, or: unsaved) }
        writer.startSession(atSourceTime: .zero)

        do {
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let total = delays.count * loops
            // Times are counted in hundredths of a second from the start.
            var shown = 0
            for round in 0..<loops {
                for index in delays.indices {
                    while !picture.isReadyForMoreMediaData {
                        try job.check()
                        guard writer.status == .writing else { throw Movie.problem(writer.error, or: unsaved) }
                        usleep(2000)
                    }
                    try job.check()
                    try autoreleasepool {
                        var made: CVPixelBuffer?
                        guard let pool = frames.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess,
                              let dots = made, let frame = CGImageSourceCreateImageAtIndex(source, index, nil)
                        else { throw Problem("The GIF could not be read all the way through.") }
                        CVPixelBufferLockBaseAddress(dots, [])
                        guard let sheet = CGContext(
                            data: CVPixelBufferGetBaseAddress(dots), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(dots), space: space,
                            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                        ) else {
                            CVPixelBufferUnlockBaseAddress(dots, [])
                            throw Problem(unsaved)
                        }
                        // See-through parts go on white. A GIF with an odd side is stretched by the one
                        // dot it takes to make it even, without blending, which repeats a single row.
                        sheet.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                        sheet.fill(CGRect(origin: .zero, size: size))
                        sheet.interpolationQuality = .none
                        sheet.draw(frame, in: CGRect(origin: .zero, size: size))
                        CVPixelBufferUnlockBaseAddress(dots, [])
                        CVBufferSetAttachment(dots, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                        CVBufferSetAttachment(dots, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
                        CVBufferSetAttachment(dots, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
                        guard frames.append(dots, withPresentationTime: CMTime(value: CMTimeValue(shown * 6), timescale: 600)) else {
                            throw Movie.problem(writer.error, or: unsaved)
                        }
                    }
                    shown += delays[index]
                    job.progress(Double(round * delays.count + index + 1) / Double(total) * 0.97)
                }
            }
            picture.markAsFinished()
            // The last frame stays up for its own time, as the others do.
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(shown * 6), timescale: 600))
            let finished = DispatchSemaphore(value: 0)
            writer.finishWriting { finished.signal() }
            finished.wait()
            guard writer.status == .completed else { throw Movie.problem(writer.error, or: unsaved) }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }
}
