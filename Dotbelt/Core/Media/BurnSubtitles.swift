import AVFoundation
import CoreImage
import UniformTypeIdentifiers

/// Draws a video's subtitles into its picture, so that they show wherever it is played. The words
/// come from a subtitle file (.srt or .vtt) given with the video, or, with none, from the speech in
/// the video, written out on this Mac first. The sound is carried over as it is.
struct BurnSubtitles: FileTool {
    let info = ToolInfo(
        id: "burn-subtitles", name: "Burn In Subtitles", summary: "Draw a video's subtitles into its picture.",
        group: .media, symbol: "rectangle.bottomthird.inset.filled",
        words: ["captions", "srt", "vtt", "hardcode", "hardsub", "open captions", "embed", "permanent", "speech", "text", "words"]
    )
    /// The endings of the subtitle files it reads.
    static let endings = ["srt", "vtt"]
    let accepts: [UTType] = [.movie] + BurnSubtitles.endings.compactMap { UTType(filenameExtension: $0) }
    let verb = "Burn In"
    let doing = "Burning in"
    let together = true
    let inOrder = false

    private static let offered = Transcribe.languages()

    let options = [
        Option(key: "size", label: "Size", kind: .pick([("small", "Small"), ("medium", "Medium"), ("large", "Large")]), start: "medium"),
        Option(key: "place", label: "Place", kind: .pick([("bottom", "Bottom"), ("top", "Top")]), start: "bottom"),
        Option(key: "box", label: "Dark band behind the words", kind: .toggle, start: "no"),
        Option(
            key: "language", label: "Spoken language", kind: .pick(BurnSubtitles.offered), start: BurnSubtitles.offered[0].0,
            hint: "Only for a video with no subtitle file: its speech is written out on this Mac, and nothing is sent anywhere."
        ),
    ]

    private static let wanted = "Drop one video, and its subtitle file if it has one."

    /// Tells the video from the subtitle file, whichever came first.
    static func sort(_ inputs: [URL]) throws -> (video: URL, words: URL?) {
        let words = inputs.filter { endings.contains($0.pathExtension.lowercased()) }
        let videos = inputs.filter { !endings.contains($0.pathExtension.lowercased()) }
        guard let video = videos.first else { throw Problem("Add the video these subtitles go with.") }
        guard videos.count == 1 else { throw Problem("\(wanted) These are \(videos.count) videos.") }
        guard words.count <= 1 else { throw Problem("\(wanted) These are \(words.count) subtitle files.") }
        return (video, words.first)
    }

    func run(_ job: Job) throws -> [Output] {
        let (film, file) = try BurnSubtitles.sort(job.inputs)
        let movie = try Movie.open(film)
        let whole = try Stretch(movie)
        let length = whole.length.seconds

        // The words: read from the file, or heard in the video.
        var lines: [Script.Line], remark = ""
        // Listening, when it is needed, comes first and takes the first part of the bar.
        let first = file == nil ? 0.4 : 0.0
        if let file {
            let read = try Subtitles.read(file)
            lines = Subtitles.within(read.lines, length)
            guard !lines.isEmpty else {
                throw Problem("None of the subtitles in \(file.lastPathComponent) fall inside this video, which is \(Clock.text(length)) long.")
            }
            if read.skipped > 0 { remark = ", \(read.skipped) could not be read" }
        } else {
            guard let sound = movie.sound else {
                throw Problem("This video has no sound, so there is no speech to write out. Add a subtitle file.")
            }
            let language = job.settings["language"].isEmpty ? BurnSubtitles.offered[0].0 : job.settings["language"]
            let listening = Job(inputs: job.inputs, settings: job.settings, folder: job.folder, report: { fraction, _ in
                job.progress(fraction * first)
            }, stopped: { (try? job.check()) == nil })
            let words = try Hearing.words(in: sound, language: language, listening)
            lines = Subtitles.within(Script.lines(words), length)
            guard !lines.isEmpty else {
                throw Problem("No speech in \(Transcribe.name(of: language)) could be made out in this video. Add a subtitle file instead.")
            }
            remark = ", written out from the speech"
        }
        try job.check()

        var look = SubtitleLook()
        look.size = SubtitleLook.Size(rawValue: job.settings["size"]) ?? .medium
        look.top = job.settings["place"] == "top"
        look.box = job.settings.flag("box")

        // The picture is drawn the right way up, at a size with even sides, with the words on top.
        let shown = movie.shown, size = Fitting.even(shown)
        let move = Fitting.upright(movie.stored, movie.turn)
            .concatenating(CGAffineTransform(scaleX: size.width / shown.width, y: size.height / shown.height))
        let stage = AVMutableVideoComposition()
        stage.customVideoCompositorClass = SubtitlePainter.self
        stage.renderSize = size
        stage.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((min(max(movie.rate, 1), 120) * 1000).rounded()))
        // A wide range of light is brought down to what a plain screen shows, as the other tools do.
        let plain = movie.isBright
        if plain {
            stage.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            stage.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            stage.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }
        stage.instructions = [SubtitleStep(
            track: whole.picture.trackID, range: CMTimeRange(start: .zero, duration: whole.length), move: move, stored: movie.stored,
            size: size, lines: lines, look: look
        )]

        // A MOV stays a MOV, which can hold whatever sound it had. Anything else becomes an MP4.
        let mov = film.pathExtension.lowercased() == "mov"
        let type: AVFileType = mov ? .mov : .mp4
        let place = job.place(like: film, mov ? "mov" : "mp4")
        let saving = Job(inputs: job.inputs, settings: job.settings, folder: job.folder, report: { fraction, _ in
            job.progress(first + fraction * (1 - first))
        }, stopped: { (try? job.check()) == nil })

        var work = Recode(asset: whole.whole, length: whole.length)
        work.plain = plain
        work.picture = .drawn(
            [whole.picture], stage,
            form: Recode.Form.picture(hevc: movie.isHEVC || Recode.Form.needsHEVC(size), size, rate: movie.rate, level: .high)
        )
        if let voice = whole.voice, let sound = movie.sound {
            // Sound stored as plain samples is fine in a MOV, but few players expect it in an MP4.
            let loose = !mov && sound.kind == kAudioFormatLinearPCM
            if !loose, Recode.holds(type, sound.format, .audio, at: place) {
                work.audio = .copy(voice, sound.format)
            } else {
                work.audio = .mix([voice], form: Recode.Form.aac(rate: sound.rate, channels: sound.channels, bits: sound.channels > 1 ? 256_000 : 128_000))
            }
        }
        work.details = movie.details
        try work.save(to: place, as: type, saving)
        job.progress(1)
        return [Output(file: place, note: "\(lines.count) \(lines.count == 1 ? "subtitle" : "subtitles")\(remark)")]
    }
}

/// What the painter is told about a video: which track to draw, how to stand it the right way up,
/// and the words to put on it.
final class SubtitleStep: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    /// The same frame can come out differently a moment later, when a subtitle goes up or comes down.
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let track: CMPersistentTrackID
    /// Where each point of the stored picture goes in the new one, counted from the top left.
    let move: CGAffineTransform
    let stored: CGSize
    let size: CGSize
    let lines: [Script.Line]
    let look: SubtitleLook

    init(track: CMPersistentTrackID, range: CMTimeRange, move: CGAffineTransform, stored: CGSize, size: CGSize, lines: [Script.Line], look: SubtitleLook) {
        self.track = track
        timeRange = range
        requiredSourceTrackIDs = [NSNumber(value: track)]
        self.move = move
        self.stored = stored
        self.size = size
        self.lines = lines
        self.look = look
    }

    /// Which subtitle is up at a moment, if any.
    func line(at seconds: Double) -> Int? {
        // The lines are in order and do not overlap, so the last to have started is the only one that can be up.
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].start <= seconds { low = middle + 1 } else { high = middle }
        }
        return low > 0 && seconds < lines[low - 1].end ? low - 1 : nil
    }

    /// True when the picture needs no turning or stretching, so a frame with no words on it can go
    /// through as it is.
    var straight: Bool { move.isIdentity && stored == size }
}

/// Draws each frame of a video as it is saved again: the picture the right way up, and the subtitle
/// that is up at that moment on top. The words of a subtitle are drawn once and laid over every
/// frame it is up for.
final class SubtitlePainter: NSObject, AVVideoCompositing {
    private static let frames: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA], kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    let sourcePixelBufferAttributes: [String: any Sendable]? = SubtitlePainter.frames
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = SubtitlePainter.frames
    /// Frames come with the colours they were stored in and go out the same. A wide range of light
    /// is not taken: such frames are brought to the plain range before they get here.
    let supportsWideColorSourceFrames = true
    let supportsHDRSourceFrames = false

    /// Colours are left exactly as they come: nothing here should shift them.
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    private let lock = NSLock()
    /// The subtitle drawn last, ready to lay over a frame.
    private var drawn: (index: Int, words: CIImage)?

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let step = request.videoCompositionInstruction as? SubtitleStep, let frame = request.sourceFrame(byTrackID: step.track) else {
            return request.finish(with: Problem("The video could not be read all the way through."))
        }
        let index = step.line(at: request.compositionTime.seconds)
        if index == nil, step.straight { return request.finish(withComposedVideoFrame: frame) }
        guard let made = request.renderContext.newPixelBuffer() else {
            return request.finish(with: Problem("The new video could not be saved."))
        }
        var picture = CIImage(cvPixelBuffer: frame, options: [.colorSpace: NSNull()])
        if !step.straight {
            // Video counts down from the top and this drawing counts up from the bottom, so the
            // picture is turned over, moved, and turned back.
            let over = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(CVPixelBufferGetHeight(frame)))
            let back = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: step.size.height)
            picture = picture.transformed(by: over.concatenating(step.move).concatenating(back))
        }
        if let index, let words = words(index, step) { picture = words.composited(over: picture) }
        context.render(picture, to: made, bounds: CGRect(origin: .zero, size: step.size), colorSpace: nil)
        CVBufferPropagateAttachments(frame, made)
        request.finish(withComposedVideoFrame: made)
    }

    /// The words of a subtitle as a picture, set where they go in the frame.
    private func words(_ index: Int, _ step: SubtitleStep) -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        if let drawn, drawn.index == index { return drawn.words }
        let sheet = step.look.sheet(step.lines[index].text, in: step.size)
        guard let image = step.look.picture(of: sheet) else { return nil }
        let words = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(translationX: sheet.reach.minX, y: step.size.height - sheet.reach.maxY))
        drawn = (index, words)
        return words
    }
}
