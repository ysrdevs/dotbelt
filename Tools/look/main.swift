// Draws the dot pictures the app is made of, with no app running, so they can be looked at: every icon
// at a few sizes, and the whole dot font.
//
//   swiftc -O Dotbelt/Core/Kit/*.swift Tools/look/main.swift -o /tmp/dotbelt-look && /tmp/dotbelt-look /tmp/dotbelt-look-out
//
// With the whole of Core and -D WHOLE it also draws the icon of every tool in the app, with its name:
//   swiftc -O -D WHOLE $(find Dotbelt/Core -name '*.swift') Tools/look/main.swift -o /tmp/dotbelt-look

import AppKit
import UniformTypeIdentifiers

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/dotbelt-look-out")
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let scale = 2

func save(_ image: CGImage, _ name: String) {
    let url = folder.appendingPathComponent(name)
    guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(file, image, nil)
    CGImageDestinationFinalize(file)
    print("saved", url.path)
}

/// A dark sheet `width` by `height` points to draw dot pictures on.
func sheet(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(
        data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(srgbRed: 0.024, green: 0.024, blue: 0.027, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width * scale, height: height * scale))
    draw(context)
    return context.makeImage()!
}

/// Puts a dot picture with the top left of its grid at `x`, `y` in points from the top left of the sheet.
func put(_ spec: DotSpec, x: Double, y: Double, on context: CGContext) {
    let image = DotArt.image(spec, scale: scale)
    let edge = Double(DotArt.margin) * spec.pitch * Double(scale)
    context.draw(image, in: CGRect(
        x: x * Double(scale) - edge, y: Double(context.height) - y * Double(scale) - Double(image.height) + edge,
        width: Double(image.width), height: Double(image.height)
    ))
}

let symbols = CommandLine.arguments.count > 2 ? Array(CommandLine.arguments.dropFirst(2)) : [
    "photo", "arrow.down.right.and.arrow.up.left", "arrow.up.left.and.arrow.down.right", "rotate.right",
    "person.crop.rectangle", "tag.slash", "face.dashed", "doc.on.doc", "scissors", "lock.fill", "lock.open.fill",
    "film", "speaker.slash.fill", "waveform", "text.viewfinder", "textformat", "qrcode", "archivebox.fill",
    "curlybraces", "number", "clock.fill", "plus.forwardslash.minus", "link", "key.fill", "cup.and.saucer.fill",
    "eyedropper", "speedometer", "pencil", "trash", "bolt.fill",
]
let colors: [UInt32] = ToolGroup.allCases.map(\.color)

for size in [14, 16, 18, 20] {
    let pitch = 60.0 / Double(size)
    let across = 10, box = 92.0
    let rows = (symbols.count + across - 1) / across
    save(sheet(Int(box) * across + 20, Int(box) * rows + 20) { context in
        for (index, name) in symbols.enumerated() {
            let spec = DotSpec(
                columns: size, rows: size, pitch: pitch, cells: DotArt.symbol(name, size: size),
                color: colors[index % colors.count], rest: true
            )
            put(spec, x: 26 + Double(index % across) * box, y: 26 + Double(index / across) * box, on: context)
        }
    }, "icons-\(size).png")
}

let lines = [
    "ABCDEFGHIJKLMNOPQRSTUVWXYZ", "0123456789 .,:-+=%/!?'\"()&#_<>×→✓·", "DROP IMAGES HERE", "3 FILES · 48.2 MB",
    "COMPRESSING 2 OF 5", "SAVED 31.4 MB · 65% SMALLER", "DOTBELT",
]
save(sheet(900, lines.count * 44 + 20) { context in
    for (index, line) in lines.enumerated() {
        let text = DotArt.text(line)
        let spec = DotSpec(columns: text.columns, rows: 7, pitch: 4, cells: text.cells, color: colors[index % colors.count])
        put(spec, x: 20, y: 20 + Double(index) * 44, on: context)
    }
}, "font.png")

#if WHOLE
// Every tool's icon as it appears on the home page, with the tool's name under it.
do {
    let across = 8, wide = 150.0, tall = 112.0
    let tools = Catalog.all
    save(sheet(Int(wide) * across + 20, Int(tall) * ((tools.count + across - 1) / across) + 20) { context in
        for (index, tool) in tools.enumerated() {
            let x = 20 + Double(index % across) * wide, y = 20 + Double(index / across) * tall
            put(DotSpec(
                columns: 20, rows: 20, pitch: 3, cells: DotArt.symbol(tool.info.symbol, size: 20), color: tool.info.group.color,
                glow: 0.4, rest: true
            ), x: x, y: y, on: context)
            let label = NSAttributedString(string: tool.info.name, attributes: [
                .font: NSFont.systemFont(ofSize: 11 * Double(scale), weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.8),
            ])
            context.textPosition = CGPoint(x: x * Double(scale), y: Double(context.height) - (y + 80) * Double(scale))
            CTLineDraw(CTLineCreateWithAttributedString(label), context)
        }
    }, "tools.png")
}
#endif
