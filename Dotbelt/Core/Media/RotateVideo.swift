import AVFoundation
import UniformTypeIdentifiers

/// Turns videos by quarter turns and flips them. A turn alone is only a note in the file saying which
/// way up to show it, the same note a phone writes, so the picture is moved across untouched. Few
/// players heed such a note when it asks for a flip, so a flipped picture is drawn and saved again.
struct RotateVideo: EachFileTool {
    let info = ToolInfo(
        id: "rotate-video", name: "Rotate Video", summary: "Turn videos round or mirror them.",
        group: .media, symbol: "arrow.clockwise",
        words: ["turn", "flip", "mirror", "orientation", "sideways", "upside down", "portrait", "landscape", "90", "180"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Rotate"
    let doing = "Rotating"
    let options = [
        Option(
            key: "turn", label: "Turn", kind: .pick([("right", "90° right"), ("left", "90° left"), ("half", "180°"), ("none", "No turn")]),
            start: "right"
        ),
        Option(
            key: "flip", label: "Flip", kind: .pick([("none", "None"), ("sideways", "Sideways"), ("upside", "Upside down")]), start: "none",
            hint: "The flip is made after the turn. A turn alone is instant and loses nothing."
        ),
    ]

    /// A turn alone is mostly reading and writing the disk. A flip is work for the video chip, which
    /// takes a few films at once.
    func lanes(for job: Job) -> Int {
        ["sideways", "upside"].contains(job.settings["flip"]) ? 3 : 4
    }

    /// Where each point of a stored picture goes once it has been turned as its file asks, then
    /// turned and flipped as asked here, with the top left corner of the result at nought. Points are
    /// counted from the top left, as video counts them.
    static func move(_ stored: CGSize, _ turn: CGAffineTransform, turning: String, flipping: String) -> CGAffineTransform {
        var move = Fitting.upright(stored, turn)
        let shown = Fitting.shown(stored, turn)
        var wide = shown.width, tall = shown.height
        switch turning {
        case "right":
            move = move.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: tall, ty: 0))
            (wide, tall) = (tall, wide)
        case "left":
            move = move.concatenating(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: wide))
            (wide, tall) = (tall, wide)
        case "half":
            move = move.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: wide, ty: tall))
        default:
            break
        }
        if flipping == "sideways" { move = move.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: wide, ty: 0)) }
        if flipping == "upside" { move = move.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: tall)) }
        return move
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let turn = job.settings["turn"], flip = job.settings["flip"]
        let flips = flip == "sideways" || flip == "upside"
        guard ["right", "left", "half"].contains(turn) || flips else { throw Problem("Choose a turn or a flip first.") }
        let movie = try Movie.open(input)
        let move = RotateVideo.move(movie.stored, movie.turn, turning: turn, flipping: flip)
        return flips ? try draw(movie, move, input, job) : try note(movie, move, input, job)
    }

    /// A turn alone: everything is moved across as it is, with a new note of which way up it goes.
    private func note(_ movie: Movie, _ move: CGAffineTransform, _ input: URL, _ job: Job) throws -> Output {
        let turned = AVMutableComposition()
        guard let picture = turned.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Problem("The video could not be read.")
        }
        do {
            try picture.insertTimeRange(movie.range, of: movie.picture, at: movie.range.start)
            if let sound = movie.sound, let voice = turned.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try voice.insertTimeRange(sound.range, of: sound.track, at: sound.range.start)
            }
        } catch {
            throw Movie.problem(error, or: "The video could not be read.")
        }
        picture.preferredTransform = move

        // The same kind of file as the original where that can be written, otherwise a MOV, which
        // holds any picture.
        var ending = input.pathExtension.lowercased()
        var type: AVFileType = ending == "mp4" ? .mp4 : ending == "m4v" ? .m4v : .mov
        if type == .mov || !Rewrap.can(turned, as: type) { (ending, type) = ("mov", .mov) }
        let place = job.place(like: input, ending)
        try Rewrap.save(turned, to: place, as: type, details: movie.details, job)
        return Output(source: input, file: place)
    }

    /// With a flip: the picture is drawn turned and flipped, and saved again.
    private func draw(_ movie: Movie, _ move: CGAffineTransform, _ input: URL, _ job: Job) throws -> Output {
        let whole = try Stretch(movie)
        let shown = Fitting.shown(movie.stored, move), size = Fitting.even(shown)
        // A picture with an odd side is stretched by the one dot it takes to make it even.
        let fitted = move.concatenating(CGAffineTransform(scaleX: size.width / shown.width, y: size.height / shown.height))
        let hevc = movie.isHEVC || Recode.Form.needsHEVC(size)
        let place = job.place(like: input, "mp4")
        var work = Recode(asset: whole.whole, length: whole.length)
        work.plain = movie.isBright
        work.picture = .drawn(
            [whole.picture], whole.stage(move: fitted, size: size, rate: movie.rate, plain: work.plain),
            form: Recode.Form.picture(hevc: hevc, size, rate: movie.rate, level: .high)
        )
        work.audio = whole.sound(of: movie, at: place)
        work.details = movie.details
        try work.save(to: place, as: .mp4, job)
        return Output(source: input, file: place, note: "Saved again to flip it")
    }
}
