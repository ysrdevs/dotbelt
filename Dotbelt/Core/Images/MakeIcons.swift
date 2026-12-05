import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes the icon files an app or a site needs from one picture, in a folder named after it. For a
/// Mac: an icns file and the iconset folder it is built from. For a site: a favicon and the larger
/// icons phones and tablets ask for. For an iPhone: the one large picture Xcode takes. A picture that
/// is not square is cut to its middle square first. Icons are saved in everyday colour.
struct MakeIcons: EachFileTool {
    let info = ToolInfo(
        id: "make-icons", name: "Make Icons", summary: "Turn a picture into the icons an app or site needs.",
        group: .images, symbol: "square.grid.2x2.fill",
        words: ["icns", "ico", "favicon", "iconset", "app icon", "apple touch", "logo", "xcode", "website"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Convert"
    let doing = "Converting"
    let options = [
        Option(key: "for", label: "For", kind: .pick([("mac", "Mac"), ("web", "Web"), ("iphone", "iPhone")]), start: "mac"),
        Option(
            key: "round", label: "Rounded square", kind: .toggle, start: "yes",
            hint: "Draws the picture in the rounded square Mac apps have. Switch it off for a picture with a shape of its own.",
            when: { $0["for"] == "mac" }
        ),
    ]

    /// The ten pictures in a Mac icon: each size in points, at one and at two pixels to the point.
    static let mac: [(points: Int, scale: Int)] = [16, 32, 128, 256, 512].flatMap { [($0, 1), ($0, 2)] }
    /// The sizes inside a favicon.
    static let favicon = [16, 32, 48]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let picture = try Picture.load(input)
        let side = min(picture.width, picture.height)
        let middle = CGRect(x: (picture.width - side) / 2, y: (picture.height - side) / 2, width: side, height: side)
        guard side > 0, let square = picture.cropping(to: middle) else { throw Problem("This is not a picture that can be opened.") }
        let target = job.settings["for"]
        let largest = target == "web" ? 512 : 1024
        // Every size is drawn from this one: the picture no larger than the largest icon wanted.
        var whole = try MakeIcons.sized(square, min(side, largest))

        let name = input.deletingPathExtension().lastPathComponent
        let folder = job.newFolder(name)
        do {
            switch target {
            case "web":
                let sizes = try MakeIcons.favicon.map { (image: try MakeIcons.sized(whole, $0), scale: 1) }
                try MakeIcons.together(sizes, as: "com.microsoft.ico", to: folder.appendingPathComponent("favicon.ico"))
                job.progress(0.4)
                // An iPhone paints black behind a see-through icon on its home screen, so this one is laid on white.
                try Picture.save(try MakeIcons.sized(whole, 180, solid: true), to: folder.appendingPathComponent("apple-touch-icon.png"), as: .png)
                for size in [192, 512] {
                    try job.check()
                    try Picture.save(try MakeIcons.sized(whole, size), to: folder.appendingPathComponent("icon-\(size).png"), as: .png)
                }
            case "iphone":
                // Apple refuses an iPhone icon with anything see-through in it.
                try Picture.save(try MakeIcons.sized(whole, 1024, solid: true), to: folder.appendingPathComponent("\(name)-1024.png"), as: .png)
            default:
                if job.settings.flag("round") { whole = try MakeIcons.rounded(whole) }
                let set = folder.appendingPathComponent("\(name).iconset", isDirectory: true)
                try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
                var made: [Int: CGImage] = [:], parts: [(image: CGImage, scale: Int)] = []
                for (index, part) in MakeIcons.mac.enumerated() {
                    try job.check()
                    let pixels = part.points * part.scale
                    let image = try made[pixels] ?? MakeIcons.sized(whole, pixels)
                    made[pixels] = image
                    parts.append((image, part.scale))
                    let file = "icon_\(part.points)x\(part.points)\(part.scale == 2 ? "@2x" : "").png"
                    try Picture.save(image, to: set.appendingPathComponent(file), as: .png, properties: MakeIcons.density(part.scale))
                    job.progress(Double(index + 1) / Double(MakeIcons.mac.count + 1))
                }
                try MakeIcons.together(parts, as: "com.apple.icns", to: folder.appendingPathComponent("\(name).icns"))
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }

        var remarks: [String] = []
        if picture.width != picture.height { remarks.append("Cut to its middle square") }
        if side < largest { remarks.append("Smaller than \(largest) pixels, so it was enlarged") }
        return Output(source: input, file: folder, note: remarks.joined(separator: " · "))
    }

    /// A square picture drawn `side` pixels across in everyday colour. `solid` lays it on white and
    /// leaves nothing see-through.
    static func sized(_ picture: CGImage, _ side: Int, solid: Bool = false) throws -> CGImage {
        var picture = picture
        // Halved in steps while it is far too large, so that fine detail blends instead of speckling.
        while picture.width >= side * 4 { picture = try drawn(picture, picture.width / 2, solid: false) }
        return try drawn(picture, side, solid: solid)
    }

    private static func drawn(_ picture: CGImage, _ side: Int, solid: Bool) throws -> CGImage {
        guard let canvas = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: (solid ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
        ) else { throw Problem("The icon could not be drawn.") }
        let whole = CGRect(x: 0, y: 0, width: side, height: side)
        if solid {
            canvas.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            canvas.fill(whole)
        }
        canvas.interpolationQuality = .high
        canvas.draw(picture, in: whole)
        guard let made = canvas.makeImage() else { throw Problem("The icon could not be drawn.") }
        return made
    }

    /// A square picture drawn into the rounded square Mac apps have: 824 of 1024 pixels, with the
    /// margin round it left clear.
    static func rounded(_ picture: CGImage) throws -> CGImage {
        guard let canvas = CGContext(
            data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw Problem("The icon could not be drawn.") }
        let box = CGRect(x: 100, y: 100, width: 824, height: 824)
        canvas.addPath(outline(box, radius: 185.4))
        canvas.clip()
        canvas.interpolationQuality = .high
        canvas.draw(picture, in: box)
        guard let made = canvas.makeImage() else { throw Problem("The icon could not be drawn.") }
        return made
    }

    /// A rounded square whose corners curve in gradually, as Apple's do, instead of turning suddenly
    /// from straight to round.
    static func outline(_ box: CGRect, radius: CGFloat) -> CGPath {
        // One corner as three curves: how far each point is back along the side that arrives at the
        // corner, and how far on along the side that leaves it, in radiuses.
        let bend: [(back: CGFloat, on: CGFloat)] = [
            (1.52866483, 0), (1.08849296, 0), (0.86840694, 0), (0.63149379, 0.07491139), (0.37282383, 0.16905956),
            (0.16905956, 0.37282383), (0.07491139, 0.63149379), (0, 0.86840694), (0, 1.08849296), (0, 1.52866483),
        ]
        // Each corner, with the direction back along the side arriving and on along the side leaving.
        let corners: [(CGPoint, CGVector, CGVector)] = [
            (CGPoint(x: box.maxX, y: box.minY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1)),
            (CGPoint(x: box.maxX, y: box.maxY), CGVector(dx: 0, dy: -1), CGVector(dx: -1, dy: 0)),
            (CGPoint(x: box.minX, y: box.maxY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: -1)),
            (CGPoint(x: box.minX, y: box.minY), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0)),
        ]
        let path = CGMutablePath()
        for (index, corner) in corners.enumerated() {
            let points = bend.map {
                CGPoint(
                    x: corner.0.x + ($0.back * corner.1.dx + $0.on * corner.2.dx) * radius,
                    y: corner.0.y + ($0.back * corner.1.dy + $0.on * corner.2.dy) * radius
                )
            }
            if index == 0 { path.move(to: points[0]) } else { path.addLine(to: points[0]) }
            path.addCurve(to: points[3], control1: points[1], control2: points[2])
            path.addCurve(to: points[6], control1: points[4], control2: points[5])
            path.addCurve(to: points[9], control1: points[7], control2: points[8])
        }
        path.closeSubpath()
        return path
    }

    /// How many dots to the inch a picture has at so many pixels to the point.
    private static func density(_ scale: Int) -> [CFString: Any] {
        [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
    }

    /// Saves several sizes of an icon as one file of the given kind. Each comes with how many pixels
    /// it has to the point, which is how an icns file tells its sharper pictures from its plain ones.
    private static func together(_ parts: [(image: CGImage, scale: Int)], as kind: String, to url: URL) throws {
        guard let target = CGImageDestinationCreateWithURL(url as CFURL, kind as CFString, parts.count, nil) else {
            throw Problem("This Mac cannot save that kind of icon.")
        }
        for part in parts { CGImageDestinationAddImage(target, part.image, density(part.scale) as CFDictionary) }
        guard CGImageDestinationFinalize(target) else {
            try? FileManager.default.removeItem(at: url)
            throw Problem("The icon could not be saved.")
        }
    }
}
