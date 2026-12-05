// Draws the app's icon and writes it at every size macOS asks for.
//
//   swiftc -O Dotbelt/Core/Kit/*.swift Tools/icon/main.swift -o /tmp/dotbelt-icon && /tmp/dotbelt-icon Dotbelt/Assets.xcassets/AppIcon.appiconset

import AppKit
import CoreImage
import UniformTypeIdentifiers

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Dotbelt/Assets.xcassets/AppIcon.appiconset")
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Nine lights on a dark tile: one for each shelf of tools, and two to grow into.
func icon(_ pixels: Int) -> CGImage {
    let side = CGFloat(pixels), unit = side / 1024
    func canvas() -> CGContext {
        CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
    }
    let lights: [UInt32] = ToolGroup.allCases.map(\.color) + [0xE5534B, 0xE8E9EE]
    let order = [0, 1, 3, 5, 6, 4, 2, 7, 8]
    let pitch = 222 * unit, dot = 150 * unit
    func place(_ index: Int) -> CGRect {
        let x = side / 2 + CGFloat(index % 3 - 1) * pitch, y = side / 2 - CGFloat(index / 3 - 1) * pitch
        return CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot)
    }

    let tile = CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let shape = CGPath(roundedRect: tile, cornerWidth: 186 * unit, cornerHeight: 186 * unit, transform: nil)
    let picture = canvas()

    // The tile, with a soft shadow under it.
    picture.saveGState()
    picture.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 24 * unit, color: color(0x000000, 0.45))
    picture.addPath(shape)
    picture.setFillColor(color(0x0A0A0C))
    picture.fillPath()
    picture.restoreGState()
    picture.saveGState()
    picture.addPath(shape)
    picture.clip()
    picture.drawLinearGradient(
        CGGradient(colorsSpace: space, colors: [color(0x17181C), color(0x060607)] as CFArray, locations: [0, 1])!,
        start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: []
    )

    // The glow: the lights as soft squares, blurred.
    let soft = canvas()
    for index in 0..<9 {
        soft.setFillColor(color(lights[order[index]], 0.58))
        soft.fill(place(index).insetBy(dx: -22 * unit, dy: -22 * unit))
    }
    if let squares = soft.makeImage() {
        let blurred = CIImage(cgImage: squares).applyingGaussianBlur(sigma: Double(46 * unit))
            .cropped(to: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        if let glow = CIContext().createCGImage(blurred, from: blurred.extent, format: .RGBA8, colorSpace: space) {
            picture.draw(glow, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        }
    }
    for index in 0..<9 {
        picture.setFillColor(color(lights[order[index]]))
        picture.fillEllipse(in: place(index))
    }
    picture.restoreGState()

    // A thin light edge.
    picture.addPath(shape)
    picture.setStrokeColor(color(0xFFFFFF, 0.1))
    picture.setLineWidth(max(2 * unit, 1))
    picture.strokePath()
    return picture.makeImage()!
}

func save(_ image: CGImage, _ name: String) {
    guard let file = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(file, image, nil)
    CGImageDestinationFinalize(file)
}

var entries: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        save(icon(points * scale), name)
        entries.append("    { \"filename\" : \"\(name)\", \"idiom\" : \"mac\", \"scale\" : \"\(scale)x\", \"size\" : \"\(points)x\(points)\" }")
    }
}
let contents = "{\n  \"images\" : [\n" + entries.joined(separator: ",\n") + "\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try? contents.write(to: folder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("wrote \(entries.count) pictures to \(folder.path)")
