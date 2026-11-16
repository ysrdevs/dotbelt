import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns pictures by quarter turns and flips them. The pixels themselves are moved, not a note in the
/// file saying which way up it goes, so the result looks the same in every app.
struct RotateImages: EachFileTool {
    let info = ToolInfo(
        id: "rotate-images", name: "Rotate & Flip", summary: "Turn pictures round or mirror them.",
        group: .images, symbol: "rotate.right", words: ["turn", "mirror", "orientation", "sideways", "upside down", "90", "180"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Rotate"
    let doing = "Rotating"
    let options = [
        Option(
            key: "turn", label: "Turn", kind: .pick([("right", "90° right"), ("left", "90° left"), ("half", "180°"), ("none", "No turn")]),
            start: "right"
        ),
        Option(
            key: "flip", label: "Flip", kind: .pick([("none", "None"), ("sideways", "Sideways"), ("upside", "Upside down")]), start: "none",
            hint: "The flip is made after the turn."
        ),
    ]

    func lanes(for job: Job) -> Int {
        ImageKinds.lanes(writing: job.inputs.map(\.kind))
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let turn = job.settings["turn"], flip = job.settings["flip"]
        let flips = flip == "sideways" || flip == "upside"
        guard ["right", "left", "half"].contains(turn) || flips else { throw Problem("Choose a turn or a flip first.") }

        let opened = try Rework.open(input)
        let width = CGFloat(opened.image.width), height = CGFloat(opened.image.height)
        let quarter = turn == "right" || turn == "left"
        let wide = quarter ? height : width, tall = quarter ? width : height

        // Where each point of the picture goes, with the corner at the bottom left as (0, 0). Whole
        // numbers only, so that every pixel lands exactly on a pixel.
        var move = CGAffineTransform.identity
        switch turn {
        case "right": move = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)
        case "left": move = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)
        case "half": move = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
        default: break
        }
        if flip == "sideways" { move = move.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: wide, ty: 0)) }
        if flip == "upside" { move = move.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: tall)) }

        let canvas = try Rework.canvas(width: Int(wide), height: Int(tall), like: opened.image, alpha: Rework.hasAlpha(opened.image))
        canvas.interpolationQuality = .none
        canvas.concatenate(move)
        canvas.draw(opened.image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let turned = canvas.makeImage() else { throw Problem("This picture is too large to work on.") }

        let type = opened.kindToKeep
        let place = job.place(like: input, ImageKinds.ending(type, like: input))
        try Rework.save(turned, from: opened, to: place, as: type)
        return Output(source: input, file: place)
    }
}
