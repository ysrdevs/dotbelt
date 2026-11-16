import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Turns videos into animated GIFs that play round and round.
struct VideoToGIF: EachFileTool {
    let info = ToolInfo(
        id: "video-to-gif", name: "Video to GIF", summary: "Turn a video into a GIF that loops for ever.",
        group: .media, symbol: "photo.stack", words: ["animated", "animation", "loop", "meme", "convert"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Make GIF"
    /// Every frame of a GIF is held in memory until it is written.
    let lanes = 2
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
    ]

    /// When frame `index` starts, in the hundredths of a second that GIFs count in. Most frame rates
    /// do not divide into hundredths, so each frame's time is rounded from the start of the video
    /// rather than one by one, and the whole stays the right length.
    static func start(of index: Int, fps: Int) -> Int {
        Int((Double(index) * 100 / Double(fps)).rounded())
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let movie = try Movie.open(input)
        let fps = max(job.settings.whole("fps"), 1)
        let shown = movie.shown
        var width = CGFloat(job.settings.whole("width"))
        if width < 1 || width > shown.width { width = shown.width }
        let size = CGSize(width: width, height: max(1, (shown.height * width / shown.width).rounded()))
        let count = max(1, Int((movie.range.duration.seconds * Double(fps)).rounded()))

        // The video is read from start to end, drawn the right way up at the GIF's size, a frame for
        // each tick of the GIF's clock. Asking for single frames by their time instead is five times
        // slower.
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: movie.asset)
        } catch {
            throw Movie.problem(error, or: "The video could not be read.")
        }
        let scene = Recode.Stage.Scene(track: movie.picture, range: movie.range, stored: movie.stored, turn: movie.turn)
        let from = AVAssetReaderVideoCompositionOutput(
            videoTracks: [movie.picture], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        from.videoComposition = Recode.Stage.make([scene], size: size, rate: Double(fps), plain: movie.isBright)
        from.alwaysCopiesSampleData = false
        guard reader.canAdd(from) else { throw Problem("The video could not be read.") }
        reader.add(from)
        reader.timeRange = movie.range
        guard reader.startReading() else { throw Movie.problem(reader.error, or: "The video could not be read.") }

        let place = job.place(like: input, "gif")
        let file = try GIFFile(at: place)
        do {
            // A frame is written once the next one says when it ends. A video with fewer frames a
            // second than the GIF gives fewer, each shown for longer.
            var waiting: (frame: CGImage, tick: Int)?
            var written = 0
            while true {
                try job.check()
                let more: Bool = try autoreleasepool {
                    guard let piece = from.copyNextSampleBuffer() else { return false }
                    let time = CMSampleBufferGetPresentationTimeStamp(piece) - movie.range.start
                    let tick = Int((time.seconds * Double(fps)).rounded())
                    guard tick < count else { return false }
                    guard tick > waiting?.tick ?? -1, let dots = CMSampleBufferGetImageBuffer(piece), let frame = VideoToGIF.image(of: dots) else {
                        return true
                    }
                    if let waiting {
                        try file.add(waiting.frame, hundredths: VideoToGIF.start(of: tick, fps: fps) - VideoToGIF.start(of: waiting.tick, fps: fps))
                        written += 1
                    }
                    waiting = (frame, tick)
                    job.progress(Double(tick) / Double(count))
                    return true
                }
                if !more { break }
            }
            if reader.status == .failed {
                throw Movie.problem(reader.error, or: "The video could not be read all the way through.")
            }
            guard let waiting else { throw Problem("The video could not be read.") }
            try file.add(waiting.frame, hundredths: VideoToGIF.start(of: count, fps: fps) - VideoToGIF.start(of: waiting.tick, fps: fps))
            try file.finish()
            return Output(source: input, file: place, note: "\(written + 1) frames")
        } catch {
            reader.cancelReading()
            file.abandon()
            throw error
        }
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

/// Writes an animated GIF a frame at a time. ImageIO turns each frame into GIF picture data, and this
/// strings the frames together with their timings. Handed all the frames at once, ImageIO keeps every
/// one of them until the end, which for half a minute of video is about 2 GB; this way only one frame
/// is ever held.
private final class GIFFile {
    private let place: URL
    private let handle: FileHandle
    private var begun = false

    private static let unsaved = Problem("The GIF could not be saved.")

    init(at place: URL) throws {
        guard FileManager.default.createFile(atPath: place.path, contents: nil), let handle = try? FileHandle(forWritingTo: place) else {
            throw GIFFile.unsaved
        }
        self.place = place
        self.handle = handle
    }

    /// Adds a frame, to be shown for so many hundredths of a second.
    func add(_ frame: CGImage, hundredths: Int) throws {
        let single = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(single, UTType.gif.identifier as CFString, 1, nil) else { throw GIFFile.unsaved }
        CGImageDestinationAddImage(target, frame, nil)
        guard CGImageDestinationFinalize(target), let picture = GIFFile.picture(in: [UInt8](single as Data)) else { throw GIFFile.unsaved }

        var bytes: [UInt8] = []
        if !begun {
            begun = true
            // The opening: the size of the picture, then the instruction to loop for ever.
            bytes += Array("GIF89a".utf8) + picture.box[4..<8] + [0x70, 0, 0]
            bytes += [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [0x03, 0x01, 0x00, 0x00, 0x00]
        }
        // How long the frame is shown, then the frame with its own colours.
        let time = UInt16(min(max(hundredths, 0), 65535))
        bytes += [0x21, 0xF9, 0x04, picture.clear == nil ? 0x04 : 0x09, UInt8(time & 0xFF), UInt8(time >> 8), picture.clear ?? 0, 0x00]
        bytes += [0x2C] + picture.box + [0x80 | picture.flags] + picture.colours + picture.dots
        do {
            try handle.write(contentsOf: Data(bytes))
        } catch {
            throw Movie.problem(error, or: "The GIF could not be saved.")
        }
    }

    func finish() throws {
        guard begun else { throw GIFFile.unsaved }
        do {
            try handle.write(contentsOf: Data([0x3B]))
            try handle.close()
        } catch {
            throw Movie.problem(error, or: "The GIF could not be saved.")
        }
    }

    /// Gives up, leaving no file.
    func abandon() {
        try? handle.close()
        try? FileManager.default.removeItem(at: place)
    }

    /// The parts of a one-frame GIF that matter here.
    private struct Picture {
        /// Where the frame sits and how large it is: left, top, width and height, two bytes each.
        var box: [UInt8]
        /// Whether its rows are interlaced, and how many colours it has.
        var flags: UInt8
        var colours: [UInt8]
        /// The dots themselves, packed.
        var dots: [UInt8]
        /// The colour that stands for see-through, if there is one.
        var clear: UInt8?
    }

    /// Finds the frame inside a one-frame GIF by walking its blocks.
    private static func picture(in gif: [UInt8]) -> Picture? {
        guard gif.count > 13, gif[0] == 0x47, gif[1] == 0x49, gif[2] == 0x46 else { return nil }
        var at = 13
        var colours: ArraySlice<UInt8> = [], size: UInt8 = 0, clear: UInt8?
        if gif[10] & 0x80 != 0 {
            size = gif[10] & 7
            let length = 3 << (Int(size) + 1)
            guard at + length <= gif.count else { return nil }
            colours = gif[at..<at + length]
            at += length
        }
        // Skips a run of counted pieces, which ends with a zero.
        func skip(from start: Int) -> Int? {
            var next = start
            while next < gif.count, gif[next] != 0 { next += Int(gif[next]) + 1 }
            return next < gif.count ? next + 1 : nil
        }
        while at + 1 < gif.count {
            switch gif[at] {
            case 0x21:
                // An extension. The one that matters says which colour is see-through.
                if gif[at + 1] == 0xF9, at + 6 < gif.count, gif[at + 2] == 4, gif[at + 3] & 1 != 0 { clear = gif[at + 6] }
                guard let next = skip(from: at + 2) else { return nil }
                at = next
            case 0x2C:
                guard at + 10 < gif.count else { return nil }
                let flags = gif[at + 9]
                var next = at + 10
                if flags & 0x80 != 0 {
                    size = flags & 7
                    let length = 3 << (Int(size) + 1)
                    guard next + length < gif.count else { return nil }
                    colours = gif[next..<next + length]
                    next += length
                }
                guard !colours.isEmpty, let end = skip(from: next + 1) else { return nil }
                return Picture(
                    box: Array(gif[at + 1..<at + 9]), flags: (flags & 0x40) | size, colours: Array(colours),
                    dots: Array(gif[next..<end]), clear: clear
                )
            default:
                return nil
            }
        }
        return nil
    }
}
