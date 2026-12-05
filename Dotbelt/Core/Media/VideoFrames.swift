import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Saves stills from videos as pictures. Each video gets a folder of its own, and each still is named
/// with the time it is from.
struct VideoFrames: EachFileTool {
    let info = ToolInfo(
        id: "video-frames", name: "Grab Frames", summary: "Save stills from a video as pictures.",
        group: .media, symbol: "rectangle.split.3x1",
        words: ["still", "stills", "screenshot", "snapshot", "thumbnail", "poster", "extract", "pictures", "images", "png", "jpeg"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Grab"
    let link = "from"
    /// The video chip takes a few films at once, not dozens.
    let lanes = 3
    let doing = "Grabbing"
    let options = [
        Option(
            key: "every", label: "Grab",
            kind: .pick([
                ("second", "Every second"), ("5-seconds", "Every 5 seconds"), ("10-seconds", "Every 10 seconds"), ("ten", "Ten in all"),
                ("frame", "Every frame"),
            ]),
            start: "second"
        ),
        Option(
            key: "format", label: "Save as", kind: .pick([("png", "PNG"), ("jpeg", "JPEG")]), start: "png",
            hint: "PNG keeps every detail. JPEG files are much smaller."
        ),
    ]

    /// The moments to take stills at, in seconds from the start of a video `length` seconds long.
    /// Ten in all are spread evenly, each in the middle of its tenth, so that none is the black a
    /// video so often opens and closes with.
    static func moments(_ every: String, length: Double) -> [Double] {
        if every == "ten" { return (0..<10).map { (Double($0) + 0.5) * length / 10 } }
        let gap: Double = every == "10-seconds" ? 10 : every == "5-seconds" ? 5 : 1
        return Array(stride(from: 0, to: max(length - 0.001, 0.001), by: gap))
    }

    /// A moment as part of a file's name: "0m05s", "1h02m05s", or "0m05.033s" when `fine`. Minutes and
    /// hours are as wide as the longest in a video of that `length`, so the names sort in order.
    static func name(_ seconds: Double, length: Double, fine: Bool) -> String {
        func digits(_ number: Int, _ width: Int) -> String {
            let text = String(number)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let thousandths = Int((max(seconds, 0) * 1000).rounded()), whole = thousandths / 1000, longest = Int(max(length, seconds))
        var name = longest >= 3600
            ? digits(whole / 3600, String(longest / 3600).count) + "h" + digits(whole / 60 % 60, 2) + "m"
            : digits(whole / 60, String(longest / 60).count) + "m"
        name += digits(whole % 60, 2)
        if fine { name += "." + digits(thousandths % 1000, 3) }
        return name + "s"
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        let every = job.settings["every"], length = movie.range.duration.seconds
        let type: UTType = job.settings["format"] == "jpeg" ? .jpeg : .png
        let stem = input.deletingPathExtension().lastPathComponent
        let folder = job.newFolder(stem)

        // Stills a whole number of seconds apart are named to the second, the others to the thousandth.
        // Two frames can share a name only when they are less than a thousandth of a second apart.
        let fine = every == "frame" || every == "ten"
        let shown = movie.shown
        let savers = Savers(room: max(2, min(8, ProcessInfo.processInfo.activeProcessorCount / 2, Int(268_435_456 / (shown.width * shown.height * 4)))))
        var count = 0, before = ""
        func save(_ still: CGImage, _ seconds: Double) throws {
            var name = "\(stem) \(VideoFrames.name(seconds, length: length, fine: fine))"
            if name == before { name += " \(count + 1)" } else { before = name }
            let place = folder.appendingPathComponent(name + (type == .jpeg ? ".jpg" : ".png"))
            count += 1
            try savers.save { try Picture.save(still, to: place, as: type, quality: 0.9) }
        }
        do {
            if every == "frame" {
                try all(of: movie, job, save)
            } else {
                try some(of: movie, at: VideoFrames.moments(every, length: length), job, save)
            }
            try savers.finish()
            guard count > 0 else { throw Problem("No stills could be taken from this video.") }
        } catch {
            // The stills still being saved are let finish, so that none lands after the folder has gone.
            try? savers.finish()
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return Output(source: input, file: folder, note: count == 1 ? "1 still" : "\(count) stills")
    }

    /// Saves stills on several cores at once, because packing a picture into a PNG takes far longer
    /// than reading it from the video. Only a few are ever waiting to be saved, so memory stays flat
    /// however long the video.
    private final class Savers {
        private let queue = DispatchQueue(label: "stills", attributes: .concurrent)
        private let group = DispatchGroup()
        private let room: DispatchSemaphore
        private let lock = NSLock()
        private var failure: Error?

        /// `room` is how many stills may be in hand at once.
        init(room: Int) {
            self.room = DispatchSemaphore(value: room)
        }

        private var failed: Error? {
            lock.lock()
            defer { lock.unlock() }
            return failure
        }

        /// Waits until there is room, then saves a still in the background. Throws what an earlier one
        /// failed with, if one did.
        func save(_ work: @escaping () throws -> Void) throws {
            room.wait()
            if let failed {
                room.signal()
                throw failed
            }
            queue.async(group: group) {
                defer { self.room.signal() }
                autoreleasepool {
                    do {
                        try work()
                    } catch {
                        self.lock.lock()
                        if self.failure == nil { self.failure = error }
                        self.lock.unlock()
                    }
                }
            }
        }

        /// Waits for every still to be saved, and throws the first failure if there was one.
        func finish() throws {
            group.wait()
            if let failed { throw failed }
        }
    }

    /// Stills at a few moments. Each is asked for by its time, which means working forward from the
    /// key frame before it, but leaves the frames in between unread.
    private func some(of movie: Movie, at moments: [Double], _ job: Job, _ save: (CGImage, Double) throws -> Void) throws {
        let frames = AVAssetImageGenerator(asset: movie.asset)
        frames.appliesPreferredTrackTransform = true
        frames.requestedTimeToleranceBefore = .zero
        frames.requestedTimeToleranceAfter = .zero
        var last: CMTime?
        for (index, moment) in moments.enumerated() {
            try job.check()
            try autoreleasepool {
                let found: (image: CGImage, actualTime: CMTime)
                do {
                    found = try Wait.on { try await frames.image(at: movie.range.start + Clock.time(moment)) }
                } catch {
                    throw Movie.problem(error, or: "The video could not be read all the way through.")
                }
                // A video with very few frames can have the same one on screen at two of the moments.
                guard found.actualTime != last else { return }
                last = found.actualTime
                let size = CGSize(width: found.image.width, height: found.image.height)
                guard let still = VideoFrames.still(found.image, size, move: .identity, in: size) else {
                    throw Problem("This video is too large to take stills from.")
                }
                try save(still, moment)
            }
            job.progress(Double(index + 1) / Double(moments.count))
        }
    }

    /// Every frame. The video is read from start to end, and each frame is turned the right way up
    /// as it comes.
    private func all(of movie: Movie, _ job: Job, _ save: (CGImage, Double) throws -> Void) throws {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: movie.asset)
        } catch {
            throw Movie.problem(error, or: "The video could not be read.")
        }
        var wanted: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        if movie.isBright {
            // A wide range of light is brought down to what a plain screen, and a plain picture, shows.
            wanted[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }
        let from = AVAssetReaderTrackOutput(track: movie.picture, outputSettings: wanted)
        from.alwaysCopiesSampleData = false
        guard reader.canAdd(from) else { throw Problem("The video could not be read.") }
        reader.add(from)
        reader.timeRange = movie.range
        guard reader.startReading() else { throw Movie.problem(reader.error, or: "The video could not be read.") }
        defer { reader.cancelReading() }

        // Video counts its rows from the top and drawing counts them from the bottom, so the file's
        // turn is wrapped in a flip on each side.
        let shown = movie.shown, length = max(movie.range.duration.seconds, 0.001)
        let move = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: movie.stored.height)
            .concatenating(Fitting.upright(movie.stored, movie.turn))
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: shown.height))
        while true {
            try job.check()
            let more: Bool = try autoreleasepool {
                guard let piece = from.copyNextSampleBuffer() else { return false }
                guard let dots = CMSampleBufferGetImageBuffer(piece) else { return true }
                let seconds = max((CMSampleBufferGetPresentationTimeStamp(piece) - movie.range.start).seconds, 0)
                guard let still = VideoFrames.still(of: dots, movie.stored, move: move, in: shown) else {
                    throw Problem("This video is too large to take stills from.")
                }
                try save(still, seconds)
                job.progress(seconds / length)
                return true
            }
            if !more { break }
        }
        if reader.status == .failed {
            throw Movie.problem(reader.error, or: "The video could not be read all the way through.")
        }
    }

    private static let screen = CGColorSpace(name: CGColorSpace.sRGB)!

    /// A picture drawn afresh in a screen's own colours, which every app shows alike. It is drawn
    /// `size` large, moved by `move`, on a sheet as large as `frame`.
    private static func still(_ picture: CGImage, _ size: CGSize, move: CGAffineTransform, in frame: CGSize) -> CGImage? {
        guard let sheet = CGContext(
            data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8, bytesPerRow: 0, space: screen,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        // Quarter turns put every dot exactly on a dot, so none are blended.
        sheet.interpolationQuality = .none
        sheet.concatenate(move)
        sheet.draw(picture, in: CGRect(origin: .zero, size: size))
        return sheet.makeImage()
    }

    /// The same from a frame of video. The frame says which colours its numbers stand for; video's
    /// are not quite a screen's.
    private static func still(of dots: CVPixelBuffer, _ size: CGSize, move: CGAffineTransform, in frame: CGSize) -> CGImage? {
        CVPixelBufferLockBaseAddress(dots, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(dots, .readOnly) }
        var space = CGColorSpace(name: CGColorSpace.itur_709)
        if let said = CVBufferCopyAttachment(dots, kCVImageBufferCGColorSpaceKey, nil), CFGetTypeID(said) == CGColorSpace.typeID {
            space = (said as! CGColorSpace)
        } else if let tags = CVBufferCopyAttachments(dots, .shouldPropagate),
                  let made = CVImageBufferCreateColorSpaceFromAttachments(tags)?.takeRetainedValue() {
            space = made
        }
        // The frame's own memory is looked at, not copied: it is drawn before the frame is let go.
        let rows = CVPixelBufferGetBytesPerRow(dots), height = CVPixelBufferGetHeight(dots)
        guard let space, let memory = CVPixelBufferGetBaseAddress(dots),
              let bytes = CGDataProvider(dataInfo: nil, data: memory, size: rows * height, releaseData: { _, _, _ in }),
              let picture = CGImage(
                  width: CVPixelBufferGetWidth(dots), height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rows,
                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                  provider: bytes, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              )
        else { return nil }
        return still(picture, size, move: move, in: frame)
    }
}
