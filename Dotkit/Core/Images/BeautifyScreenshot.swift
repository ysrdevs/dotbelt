import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Puts a screenshot on a soft background with room round it, rounded corners and a shadow under it,
/// ready to share. The screenshot itself is not scaled or changed: its pixels are laid on the new
/// picture one for one, and the result is a PNG at the screenshot's own dots per inch, so one taken
/// on a Retina screen stays as sharp. A screenshot of a window that came with see-through edges and
/// a shadow of its own is taken down to the window first.
struct BeautifyScreenshot: EachFileTool {
    let info = ToolInfo(
        id: "beautify-screenshot", name: "Beautify Screenshot", summary: "Put a screenshot on a soft background, ready to share.",
        group: .images, symbol: "macwindow.on.rectangle",
        words: ["frame", "mockup", "background", "gradient", "shadow", "rounded", "corners", "share", "pretty", "wallpaper", "capture", "padding", "post"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Beautify"
    let doing = "Beautifying"
    /// The new picture is held several times over while its shadow is made, so a few at once is plenty.
    let lanes = 6
    let options = [
        Option(key: "background", label: "Background", kind: .pick(BeautifyScreenshot.backgrounds.map { ($0.key, $0.name) }), start: "dusk"),
        Option(key: "room", label: "Room round it", kind: .slider(2...30, step: 1, unit: "%"), start: "9"),
        Option(key: "corners", label: "Corners", kind: .slider(0...40, step: 1, unit: " pt"), start: "12"),
        Option(
            key: "shape", label: "Shape", kind: .pick([("keep", "Keep"), ("16:9", "16:9"), ("square", "Square"), ("4:3", "4:3")]), start: "keep",
            hint: "The shape of the whole picture. The screenshot sits in the middle."
        ),
    ]

    /// The backgrounds on offer: a key, a name, and the two colours that run into each other from the
    /// top left to the bottom right. One colour twice is a plain background; none at all means the
    /// colours are taken from the screenshot.
    static let backgrounds: [(key: String, name: String, colours: [UInt32])] = [
        ("dusk", "Dusk", [0x8E9BF5, 0xD98BC4]),
        ("ocean", "Ocean", [0x57C7E3, 0x4F7FE0]),
        ("sunset", "Sunset", [0xFFB36B, 0xF0647E]),
        ("meadow", "Meadow", [0x8BE0B0, 0x49B6C9]),
        ("dark", "Dark", [0x1B1C21, 0x1B1C21]),
        ("light", "Light", [0xF1F2F5, 0xF1F2F5]),
        ("match", "From the picture", []),
    ]

    /// Where everything goes in the new picture, in pixels counted from the top left.
    struct Plan: Equatable {
        /// The size of the whole picture.
        let width: Int, height: Int
        /// Where the screenshot's top left corner lies.
        let x: Int, y: Int
        /// How round the screenshot's corners are, and how much background shows at its nearest side.
        let radius: Double, room: Int
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let opened = try Rework.open(input)
        let shot = try BeautifyScreenshot.window(in: opened.image)
        // A Retina screenshot has two pixels to a point, and says so by its dots per inch.
        let dots = (opened.density[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let plan = try BeautifyScreenshot.plan(
            width: shot.width, height: shot.height, room: job.settings.number("room"), corners: job.settings.number("corners"),
            shape: job.settings["shape"], scale: min(max(dots / 72, 1), 4)
        )
        job.progress(0.2)
        let key = job.settings["background"]
        let named = BeautifyScreenshot.backgrounds.first { $0.key == key }?.colours ?? BeautifyScreenshot.backgrounds[0].colours
        let colours = named.isEmpty ? BeautifyScreenshot.tones(of: shot) : named
        let made = try BeautifyScreenshot.draw(shot, plan, colours)
        job.progress(0.7)
        let place = job.place(like: input, "png")
        try Rework.save(made, from: opened, to: place, as: .png)
        return Output(source: input, file: place, note: "\(plan.width) × \(plan.height)")
    }

    /// Works out the size of the new picture and where the screenshot sits in it. `room` is a
    /// percentage: how much background shows on each side, against the screenshot's own size.
    /// `corners` is in points, and `scale` is how many pixels the screenshot has to a point.
    static func plan(width: Int, height: Int, room: Double, corners: Double, shape: String, scale: Double) throws -> Plan {
        guard width > 0, height > 0 else { throw Problem("This picture is empty.") }
        // The same room for a wide strip as for a square of the same area.
        let pad = max(Int((min(max(room, 0), 60) / 100 * (Double(width) * Double(height)).squareRoot()).rounded()), 1)
        var wide = width + 2 * pad, tall = height + 2 * pad
        var across = 0, down = 0
        switch shape {
        case "16:9": (across, down) = (16, 9)
        case "4:3": (across, down) = (4, 3)
        case "square": (across, down) = (1, 1)
        default: break
        }
        if across > 0 {
            // The smallest picture of that shape that holds the screenshot and its room, to the pixel.
            let units = max((wide + across - 1) / across, (tall + down - 1) / down)
            (wide, tall) = (units * across, units * down)
        }
        guard wide <= 250_000_000 / tall else { throw Problem("This picture is too large to put on a background.") }
        let radius = min(max(corners, 0) * scale, Double(min(width, height)) / 2)
        return Plan(width: wide, height: tall, x: (wide - width) / 2, y: (tall - height) / 2, radius: radius, room: pad)
    }

    /// A screenshot of a window as macOS takes it has see-through edges with the window's shadow in
    /// them. This gives back the window alone: the solid part, with the faint shadow round its corners
    /// cleared away. A picture with nothing see-through comes back as it is.
    static func window(in image: CGImage) throws -> CGImage {
        guard Rework.hasAlpha(image) else { return image }
        let width = image.width, height = image.height
        let canvas = try Rework.canvas(width: width, height: height, like: image, alpha: true)
        canvas.setBlendMode(.copy)
        canvas.interpolationQuality = .none
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = canvas.data, canvas.bitsPerPixel == 32 || canvas.bitsPerPixel == 64 else { return image }
        let deep = canvas.bitsPerPixel == 64, row = canvas.bytesPerRow
        func solid(_ x: Int, _ y: Int) -> Double {
            deep ? Double(data.load(fromByteOffset: y * row + x * 8 + 6, as: UInt16.self)) / 65535
                : Double(data.load(fromByteOffset: y * row + x * 4 + 3, as: UInt8.self)) / 255
        }
        var left = width, top = height, right = -1, bottom = -1, faint = false
        for y in 0..<height {
            for x in 0..<width {
                let alpha = solid(x, y)
                if alpha >= 0.98 {
                    left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                } else if alpha < 0.5 {
                    faint = faint || alpha > 0
                }
            }
        }
        // Nothing solid in it at all, or solid from edge to edge with no shadow: leave it be.
        guard right >= left, bottom >= top else { return image }
        if left == 0, top == 0, right == width - 1, bottom == height - 1, !faint { return image }
        for y in top...bottom {
            for x in left...right where solid(x, y) < 0.5 {
                (data + y * row + x * (deep ? 8 : 4)).initializeMemory(as: UInt8.self, repeating: 0, count: deep ? 8 : 4)
            }
        }
        // (A canvas keeps its rows from the top, as the box found here is counted.)
        guard let whole = canvas.makeImage(), let cut = whole.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)) else {
            return image
        }
        return cut
    }

    /// Two soft colours taken from a picture: the colour it has most of, apart from greys, and the
    /// next that is clearly another, or a neighbour of the first. A picture of greys alone gets a
    /// quiet blue-grey.
    static func tones(of image: CGImage) -> [UInt32] {
        let side = 48
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let small = CGContext(
                data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            small.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            small.fill(CGRect(x: 0, y: 0, width: side, height: side))
            small.interpolationQuality = .medium
            small.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        let quiet: [UInt32] = [0x9BB0C9, 0x66789A]
        guard drawn else { return quiet }
        // How much of each of twelve colours round the wheel the picture has, counting strong colour for more.
        var weights = [Double](repeating: 0, count: 12), turns = [Double](repeating: 0, count: 12)
        for index in 0..<(side * side) {
            let red = Double(bytes[index * 4]) / 255, green = Double(bytes[index * 4 + 1]) / 255, blue = Double(bytes[index * 4 + 2]) / 255
            let most = max(red, green, blue), least = min(red, green, blue), spread = most - least
            guard most > 0.15, spread / most > 0.18 else { continue }
            var hue = most == red ? (green - blue) / spread : most == green ? 2 + (blue - red) / spread : 4 + (red - green) / spread
            if hue < 0 { hue += 6 }
            let bin = Int(hue * 2) % 12, weight = spread / most * (0.3 + 0.7 * most)
            weights[bin] += weight
            // A bin's colour is where most of its weight lies within it.
            turns[bin] += weight * (hue * 2 - Double(Int(hue * 2)))
        }
        guard let top = weights.indices.max(by: { weights[$0] < weights[$1] }), weights[top] > Double(side * side) * 0.004 else { return quiet }
        func place(_ bin: Int) -> Double { (Double(bin) + (weights[bin] > 0 ? turns[bin] / weights[bin] : 0.5)) / 12 }
        let others = weights.indices.filter { min(abs($0 - top), 12 - abs($0 - top)) >= 2 && weights[$0] > weights[top] * 0.25 }
        let first = place(top)
        let second = others.max(by: { weights[$0] < weights[$1] }).map(place) ?? (first + 0.1).truncatingRemainder(dividingBy: 1)
        return [colour(hue: first, strength: 0.5, light: 0.93), colour(hue: second, strength: 0.58, light: 0.82)]
    }

    /// A colour from where it is on the wheel (0 to 1), how strong it is and how light.
    private static func colour(hue: Double, strength: Double, light: Double) -> UInt32 {
        let sixth = hue * 6, part = sixth - sixth.rounded(.down)
        let low = light * (1 - strength), falling = light * (1 - strength * part), rising = light * (1 - strength * (1 - part))
        let parts: (Double, Double, Double)
        switch Int(sixth) % 6 {
        case 0: parts = (light, rising, low)
        case 1: parts = (falling, light, low)
        case 2: parts = (low, light, rising)
        case 3: parts = (low, falling, light)
        case 4: parts = (rising, low, light)
        default: parts = (light, low, falling)
        }
        return UInt32((parts.0 * 255).rounded()) << 16 | UInt32((parts.1 * 255).rounded()) << 8 | UInt32((parts.2 * 255).rounded())
    }

    /// Draws the new picture: the background from its top left colour to its bottom right one, the
    /// shadow, and the screenshot on top with its corners rounded.
    static func draw(_ shot: CGImage, _ plan: Plan, _ colours: [UInt32]) throws -> CGImage {
        let canvas = try Rework.canvas(width: plan.width, height: plan.height, like: shot, alpha: false)
        let whole = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
        func tone(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        let from = colours.first ?? 0x1B1C21, to = colours.last ?? from
        if from == to {
            canvas.setFillColor(tone(from))
            canvas.fill(whole)
        } else if let blend = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [tone(from), tone(to)] as CFArray, locations: [0, 1]) {
            // A canvas counts up from the bottom, so its top left is at its full height.
            canvas.drawLinearGradient(
                blend, start: CGPoint(x: 0, y: plan.height), end: CGPoint(x: plan.width, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        let spot = CGRect(x: plan.x, y: plan.height - plan.y - shot.height, width: shot.width, height: shot.height)
        let outline = CGPath(roundedRect: spot, cornerWidth: plan.radius, cornerHeight: plan.radius, transform: nil)
        // The shadow falls a little below the screenshot and fades out within the room round it. It
        // follows whatever is drawn inside the layer, so see-through parts of a screenshot cast none.
        let room = CGFloat(plan.room)
        canvas.saveGState()
        canvas.setShadow(offset: CGSize(width: 0, height: -room * 0.16), blur: room * 0.42, color: CGColor(srgbRed: 0, green: 0, blue: 0.05, alpha: 0.42))
        canvas.beginTransparencyLayer(auxiliaryInfo: nil)
        canvas.addPath(outline)
        canvas.clip()
        canvas.interpolationQuality = .none
        canvas.draw(shot, in: spot)
        canvas.endTransparencyLayer()
        canvas.restoreGState()
        guard let made = canvas.makeImage() else { throw Problem("This picture is too large to put on a background.") }
        return made
    }
}
