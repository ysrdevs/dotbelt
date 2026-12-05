import AVFoundation
import UniformTypeIdentifiers

/// Turns videos into animated GIFs that play round and round.
struct VideoToGIF: EachFileTool {
    let info = ToolInfo(
        id: "video-to-gif", name: "Video to GIF", summary: "Turn a video into a GIF that loops for ever.",
        group: .media, symbol: "photo.stack", words: ["animated", "animation", "loop", "meme", "convert"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Make GIF"
    let doing = "Making GIF"
    let options = [
        Option(
            key: "fps", label: "Frames per second", kind: .pick([("10", "10"), ("15", "15"), ("24", "24")]), start: "15",
            hint: "More frames move more smoothly and make a larger file."
        ),
        Option(
            key: "width", label: "Width",
            kind: .pick([("320", "320 px"), ("480", "480 px"), ("640", "640 px"), ("0", "Original")]), start: "480"
        ),
        Option(
            key: "look", label: "Look", kind: .pick([("small", "Small"), ("balanced", "Balanced"), ("best", "Best")]), start: "balanced",
            hint: "Small makes the smallest file. Best keeps the most detail and colour."
        ),
    ]

    /// When frame `index` starts, in the hundredths of a second that GIFs count in. Most frame rates
    /// do not divide into hundredths, so each frame's time is rounded from the start of the video
    /// rather than one by one, and the whole stays the right length.
    static func start(of index: Int, fps: Int) -> Int {
        Int((Double(index) * 100 / Double(fps)).rounded())
    }

    /// Each video keeps two cores busy, one working out its frames and one packing them, and they all
    /// share the one video chip, which stops helping past about eight at a time. Memory is no longer
    /// what holds it back: a video takes the same 35 MB however long it is.
    func lanes(for job: Job) -> Int {
        min(8, max(2, Job.spare / 2))
    }

    /// How a GIF is made for each choice of look.
    static func look(_ name: String) -> GIFLook {
        switch name {
        case "small": return .small
        case "best": return .best
        default: return .balanced
        }
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        let place = job.place(like: input, "gif")
        let frames = try VideoToGIF.write(
            movie, to: place, fps: job.settings.whole("fps"), width: job.settings.whole("width"), look: VideoToGIF.look(job.settings["look"]), job
        )
        return Output(source: input, file: place, note: "\(frames) frames")
    }

    /// Writes `movie` as a GIF at `place` and says how many frames it took. `only` keeps it to a
    /// stretch of the video, in the video's own time.
    static func write(_ movie: Movie, to place: URL, fps: Int, width: Int, look: GIFLook, only: CMTimeRange? = nil, _ job: Job) throws -> Int {
        let range = only ?? movie.range
        let fps = max(fps, 1)
        let shown = movie.shown
        var width = CGFloat(width)
        if width < 1 || width > shown.width { width = shown.width }
        let size = CGSize(width: width, height: max(1, (shown.height * width / shown.width).rounded()))
        let count = max(1, Int((range.duration.seconds * Double(fps)).rounded()))

        // The video is read from start to end, drawn the right way up at the GIF's size, a frame for
        // each tick of the GIF's clock. Asking for single frames by their time instead is five times
        // slower.
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: movie.asset)
        } catch {
            throw Movie.problem(error, or: "The video could not be read.")
        }
        let scene = Recode.Stage.Scene(track: movie.picture, range: range, stored: movie.stored, turn: movie.turn)
        let from = AVAssetReaderVideoCompositionOutput(
            videoTracks: [movie.picture], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        from.videoComposition = Recode.Stage.make([scene], size: size, rate: Double(fps), plain: movie.isBright)
        from.alwaysCopiesSampleData = false
        guard reader.canAdd(from) else { throw Problem("The video could not be read.") }
        reader.add(from)
        reader.timeRange = range
        guard reader.startReading() else { throw Movie.problem(reader.error, or: "The video could not be read.") }

        let file = try GIFWriter(at: place, width: Int(size.width), height: Int(size.height), look: look)
        // Very rarely the system never hands over the next frame. The read is watched, so that a quiet
        // one is ended and said to have failed, and Stop still works, instead of waiting for ever.
        let watch = ReadWatch(reader, job: job)
        defer { watch.end() }
        do {
            // A video with fewer frames a second than the GIF gives fewer, each shown for longer.
            var last = -1
            while true {
                try job.check()
                let more: Bool = try autoreleasepool {
                    let next = from.copyNextSampleBuffer()
                    watch.beat()
                    guard let piece = next else { return false }
                    let time = CMSampleBufferGetPresentationTimeStamp(piece) - range.start
                    let tick = Int((time.seconds * Double(fps)).rounded())
                    guard tick < count else { return false }
                    guard tick > last, let dots = CMSampleBufferGetImageBuffer(piece), let frame = VideoToGIF.image(of: dots) else {
                        return true
                    }
                    try file.add(frame, at: last < 0 ? 0 : VideoToGIF.start(of: tick, fps: fps))
                    last = tick
                    job.progress(Double(tick) / Double(count))
                    return true
                }
                if !more { break }
            }
            try job.check()
            if watch.gaveUp { throw Problem("The video stopped giving frames part of the way through. Try it again.") }
            if reader.status == .failed {
                throw Movie.problem(reader.error, or: "The video could not be read all the way through.")
            }
            guard last >= 0 else { throw Problem("The video could not be read.") }
            try file.finish(at: VideoToGIF.start(of: count, fps: fps))
            return file.frames
        } catch {
            reader.cancelReading()
            file.abandon()
            throw error
        }
    }

    /// About how many bytes the GIFs of these videos will come to, without making them. A short
    /// stretch from the middle of each is made for real, and so is its first frame alone, which a
    /// GIF always stores whole; the rest of the video is taken to go on as that stretch does. Only the
    /// first few videos are tried, and the others are taken to be like them. Nil when none could be read.
    static func guess(_ inputs: [URL], _ settings: Settings, stopped: @escaping () -> Bool) -> Int64? {
        let fps = max(settings.whole("fps"), 1), width = settings.whole("width"), look = VideoToGIF.look(settings["look"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dotbelt-guess-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let job = Job(inputs: [], settings: settings, folder: folder, stopped: stopped)
        var total = 0.0, tried = 0
        for input in inputs.prefix(6) {
            if stopped() { return nil }
            guard let movie = try? Movie.open(input) else { continue }
            let length = movie.range.duration.seconds, tick = 1 / Double(fps)
            let piece = min(2, length)
            let start = movie.range.start + CMTime(seconds: max(0, (length - piece) / 2), preferredTimescale: 600)
            let stretch = folder.appendingPathComponent("stretch.gif"), single = folder.appendingPathComponent("single.gif")
            guard (try? write(movie, to: stretch, fps: fps, width: width, look: look, only: CMTimeRange(start: start, duration: CMTime(seconds: piece, preferredTimescale: 600)), job)) != nil,
                  (try? write(movie, to: single, fps: fps, width: width, look: look, only: CMTimeRange(start: start, duration: CMTime(seconds: tick, preferredTimescale: 600)), job)) != nil
            else { continue }
            let first = Double(single.bytes), after = max(Double(stretch.bytes) - first, 0)
            total += first + after / max(piece - tick, tick) * max(length - tick, 0)
            tried += 1
        }
        guard tried > 0, !stopped() else { return nil }
        return Int64(total * Double(inputs.count) / Double(tried))
    }

    /// A picture made from a frame of the video, with a copy of its dots. The frame says which colours
    /// its numbers stand for. Video's are not quite a screen's, and the GIF would come out too dark or
    /// too pale if that were ignored.
    private static func image(of dots: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(dots, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(dots, .readOnly) }
        var space = CGColorSpace(name: CGColorSpace.itur_709)
        if let said = CVBufferCopyAttachment(dots, kCVImageBufferCGColorSpaceKey, nil), CFGetTypeID(said) == CGColorSpace.typeID {
            space = (said as! CGColorSpace)
        } else if let tags = CVBufferCopyAttachments(dots, .shouldPropagate),
                  let made = CVImageBufferCreateColorSpaceFromAttachments(tags)?.takeRetainedValue() {
            space = made
        }
        guard let space else { return nil }
        return CGContext(
            data: CVPixelBufferGetBaseAddress(dots), width: CVPixelBufferGetWidth(dots), height: CVPixelBufferGetHeight(dots),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(dots), space: space,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        )?.makeImage()
    }
}

/// Watches a video being read, and ends the read if the job is stopped or no frame has come for a
/// long while. Without it, a read that never comes back would hold the tool for ever.
final class ReadWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date()
    private var done = false
    private var quiet = false

    /// True when the read was ended because no frame came.
    var gaveUp: Bool {
        lock.lock()
        defer { lock.unlock() }
        return quiet
    }

    init(_ reader: AVAssetReader, job: Job, patience: TimeInterval = 30) {
        DispatchQueue.global(qos: .utility).async { [self] in
            while true {
                usleep(250_000)
                lock.lock()
                let finished = done, silence = Date().timeIntervalSince(last)
                lock.unlock()
                if finished { return }
                let stopped = (try? job.check()) == nil
                guard stopped || silence > patience else { continue }
                lock.lock()
                quiet = !stopped
                lock.unlock()
                reader.cancelReading()
                return
            }
        }
    }

    /// Says a frame has just come.
    func beat() {
        lock.lock()
        last = Date()
        lock.unlock()
    }

    /// Says the reading is over.
    func end() {
        lock.lock()
        done = true
        lock.unlock()
    }
}

extension VideoToGIF: Forecasting {
    func forecast(_ inputs: [URL], _ settings: Settings, stopped: @escaping () -> Bool) -> String? {
        guard let bytes = VideoToGIF.guess(inputs, settings, stopped: stopped), bytes > 0 else { return nil }
        // A guess is given to two figures and no more.
        let figures = pow(10, max(floor(log10(Double(bytes))) - 1, 0))
        return "About " + Bytes.text(Int64((Double(bytes) / figures).rounded() * figures))
    }
}
