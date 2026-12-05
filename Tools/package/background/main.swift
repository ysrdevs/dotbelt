// Draws the background of the window that opens when the install image is opened, in the app's dots.
//
//   swiftc -O Dotbelt/Core/Kit/*.swift Tools/package/background/main.swift -o /tmp/dotbelt-background
//   /tmp/dotbelt-background <folder> [--preview /absolute/path/to/Dotbelt.app]
//
// Writes background.png and background@2x.png. With --preview it also writes preview-light.png and
// preview-dark.png: the background with both icons and their names about where Finder puts them.
// Finder writes those names in black when the Mac is in Light and in white when it is in Dark, so
// whatever is behind them has to be a middling grey that both can be read on.

import AppKit

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("usage: background <folder> [--preview <app>]")
    exit(1)
}
let output = URL(fileURLWithPath: arguments[1])
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let previewed = arguments.firstIndex(of: "--preview").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }

// Keep these in step with the layout in package.sh.
let size = CGSize(width: 640, height: 460)
let appCenter = CGPoint(x: 178, y: 250)
let applicationsCenter = CGPoint(x: 462, y: 250)
let iconSize: CGFloat = 112

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Drawn with the top left as the start, in points, whatever the sharpness.
func render(scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage {
    let w = Int(size.width * scale), h = Int(size.height * scale)
    let canvas = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    canvas.translateBy(x: 0, y: CGFloat(h))
    canvas.scaleBy(x: scale, y: -scale)
    draw(canvas)
    return canvas.makeImage()!
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func dot(_ canvas: CGContext, _ x: CGFloat, _ y: CGFloat, _ side: CGFloat) {
    canvas.fillEllipse(in: CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side))
}

/// Words in lit dots, centred on `x`, with their top at `y`. A soft glow first, then the dots.
func words(_ canvas: CGContext, _ text: String, centre x: CGFloat, top y: CGFloat, pitch: CGFloat, ink: CGColor, glow: CGFloat) {
    let letters = DotArt.text(text.uppercased())
    let left = x - CGFloat(letters.columns) * pitch / 2
    for pass in 0..<2 {
        if pass == 0, glow <= 0 { continue }
        canvas.saveGState()
        if pass == 0 { canvas.setShadow(offset: .zero, blur: pitch * 2.2, color: ink.copy(alpha: glow)) }
        canvas.setFillColor(ink)
        for row in 0..<DotFont.height {
            for column in 0..<letters.columns where letters.cells[row * letters.columns + column] > 0 {
                dot(canvas, left + (CGFloat(column) + 0.5) * pitch, y + (CGFloat(row) + 0.5) * pitch, pitch * 0.66)
            }
        }
        canvas.restoreGState()
    }
}

func draw(_ canvas: CGContext) {
    let whole = CGRect(origin: .zero, size: size)
    canvas.setFillColor(color(0x08090B))
    canvas.fill(whole)

    // Unlit dots across the whole window, as on every display in the app.
    let pitch: CGFloat = 4
    canvas.setFillColor(color(0xFFFFFF, 0.075))
    var y = pitch / 2
    while y < size.height {
        var x = pitch / 2
        while x < size.width {
            dot(canvas, x, y, 2.4)
            x += pitch
        }
        y += pitch
    }
    // Darker towards the edges, so the middle is where the eye goes.
    let shade = CGGradient(colorsSpace: nil, colors: [color(0x08090B, 0), color(0x08090B, 0.82)] as CFArray, locations: [0.35, 1])!
    canvas.drawRadialGradient(
        shade, startCenter: CGPoint(x: 320, y: 240), startRadius: 0, endCenter: CGPoint(x: 320, y: 240), endRadius: 430, options: []
    )

    // The name, in lights.
    words(canvas, Look.name, centre: 320, top: 44, pitch: 6, ink: color(0xFFFFFF, 0.95), glow: 0.55)
    words(canvas, "Small tools for the Mac", centre: 320, top: 106, pitch: 2, ink: color(0xFFFFFF, 0.42), glow: 0)

    // The tray the two icons sit in. It is the grey their names are read on.
    let tray = CGRect(x: 70, y: 160, width: 500, height: 204)
    canvas.saveGState()
    canvas.setShadow(offset: CGSize(width: 0, height: 10), blur: 28, color: color(0x000000, 0.7))
    canvas.addPath(rounded(tray, 30))
    canvas.setFillColor(color(0x74777E))
    canvas.fillPath()
    canvas.restoreGState()
    canvas.saveGState()
    canvas.addPath(rounded(tray, 30))
    canvas.clip()
    let sheen = CGGradient(colorsSpace: nil, colors: [color(0xFFFFFF, 0.10), color(0xFFFFFF, 0), color(0x000000, 0.10)] as CFArray, locations: [0, 0.45, 1])!
    canvas.drawLinearGradient(sheen, start: CGPoint(x: 0, y: tray.minY), end: CGPoint(x: 0, y: tray.maxY), options: [])
    canvas.restoreGState()
    canvas.addPath(rounded(tray.insetBy(dx: 0.5, dy: 0.5), 30))
    canvas.setStrokeColor(color(0xFFFFFF, 0.16))
    canvas.setLineWidth(1)
    canvas.strokePath()

    // A dark slot between the icons, with the way to go lit in the colours of the shelves.
    let slot = CGRect(x: 258, y: 232, width: 124, height: 36)
    canvas.addPath(rounded(slot, 18))
    canvas.setFillColor(color(0x08090B))
    canvas.fillPath()
    canvas.addPath(rounded(slot.insetBy(dx: 0.5, dy: 0.5), 18))
    canvas.setStrokeColor(color(0x000000, 0.5))
    canvas.strokePath()
    let lights = ToolGroup.allCases.map(\.color)
    let step: CGFloat = 12, first = slot.minX + 20
    for (index, hex) in lights.enumerated() {
        canvas.saveGState()
        canvas.setShadow(offset: .zero, blur: 7, color: color(hex, 0.9))
        canvas.setFillColor(color(hex))
        dot(canvas, first + CGFloat(index) * step, slot.midY, 6)
        canvas.restoreGState()
    }
    // The point of the arrow: the last light, and one above and below a step back.
    let tip = first + CGFloat(lights.count) * step
    canvas.saveGState()
    canvas.setShadow(offset: .zero, blur: 7, color: color(0xFFFFFF, 0.8))
    canvas.setFillColor(color(0xFFFFFF, 0.95))
    dot(canvas, tip, slot.midY, 6)
    dot(canvas, tip - step * 0.75, slot.midY - 8, 5)
    dot(canvas, tip - step * 0.75, slot.midY + 8, 5)
    canvas.restoreGState()

    words(canvas, "Drag \(Look.name) into Applications", centre: 320, top: 400, pitch: 2, ink: color(0xFFFFFF, 0.5), glow: 0)
}

func save(_ image: CGImage, _ name: String) {
    let rep = NSBitmapImageRep(cgImage: image)
    try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name))
}

save(render(scale: 1, draw), "background.png")
save(render(scale: 2, draw), "background@2x.png")

if let previewed {
    for (name, ink) in [("preview-light.png", NSColor.black), ("preview-dark.png", NSColor.white)] {
        let image = render(scale: 2) { canvas in
            draw(canvas)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: true)
            for (path, centre, label) in [(previewed, appCenter, Look.name), ("/Applications", applicationsCenter, "Applications")] {
                let icon = NSWorkspace.shared.icon(forFile: path)
                let box = CGRect(x: centre.x - iconSize / 2, y: centre.y - iconSize / 2, width: iconSize, height: iconSize)
                icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                let text = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
                text.draw(at: CGPoint(x: centre.x - text.size().width / 2, y: box.maxY + 8))
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        save(image, name)
    }
}
print("wrote the background to \(output.path)")
