// Checks for the GIF writer and the tools that use it. Every GIF is read back two ways: by ImageIO, as
// a player would show it, and by a reader written here by hand, which also says what is really stored
// in each frame.

import AVFoundation
import AppKit
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: Reading a GIF back

private let plainColour = CGColorSpace(name: CGColorSpace.sRGB)!
private let dotOrder = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue

/// The dots of a picture, 0xRRGGBB each, top row first, at its own size or drawn at another.
private func dots(of image: CGImage, width: Int? = nil, height: Int? = nil) -> [UInt32] {
    let wide = width ?? image.width, tall = height ?? image.height
    var all = [UInt32](repeating: 0, count: wide * tall)
    all.withUnsafeMutableBytes { raw in
        let context = CGContext(data: raw.baseAddress, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide * 4, space: plainColour, bitmapInfo: dotOrder)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: tall))
    }
    return all.map { $0 & 0xFF_FFFF }
}

/// A picture made of the given dots. The spare byte of each is filled in: ImageIO's own GIF writer
/// takes a nought there for see-through, even in a picture that says it has nothing see-through.
private func picture(_ dots: [UInt32], _ width: Int, _ height: Int) -> CGImage {
    var copy = dots.map { $0 | 0xFF00_0000 }
    return copy.withUnsafeMutableBytes { raw in
        CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: plainColour, bitmapInfo: dotOrder)!.makeImage()!
    }
}

/// A GIF as ImageIO shows it: every frame as a player would have it on screen.
private struct Played {
    var width = 0, height = 0
    var frames: [[UInt32]] = []
    /// How long each frame is shown, in hundredths of a second.
    var times: [Int] = []
    /// How many times it plays: 0 is for ever, nil when the file does not say.
    var loops: Int?

    init(_ url: URL?) {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
        for index in 0..<CGImageSourceGetCount(source) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            width = image.width
            height = image.height
            frames.append(dots(of: image))
            let frame = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            times.append(Int(((frame?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? -1) * 100).rounded()))
        }
        let whole = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        loops = whole?[kCGImagePropertyGIFLoopCount] as? Int
    }

    /// The frame on show at a moment, in hundredths of a second from the start.
    func frame(at time: Int) -> [UInt32] {
        var index = 0, passed = 0
        while index + 1 < frames.count, passed + times[index] <= time {
            passed += times[index]
            index += 1
        }
        return frames.isEmpty ? [] : frames[index]
    }
}

/// A GIF taken apart by hand, block by block, with its picture data unpacked: what is really in the
/// file, as against what a player makes of it.
private struct Parts {
    struct Frame {
        var left = 0, top = 0, wide = 0, tall = 0
        /// How long it is shown, in hundredths of a second.
        var time = 0
        /// The colour number that is see-through, if one is.
        var clear: Int?
        /// What happens to it when the next frame comes: 1 leaves it in place.
        var after = 0
        /// The colours it carries, if it carries its own.
        var own: [UInt32]?
        /// The colour number of each of its dots.
        var marks: [UInt8] = []
        /// The fewest and most bits any of its codes took, and how often its list of runs began again.
        var narrow = 0, widest = 0, starts = 0
    }

    var width = 0, height = 0
    var common: [UInt32] = []
    var loops: Int?
    var frames: [Frame] = []
    /// False if anything in the file is not as GIF lays down.
    var sound = false

    init(_ url: URL?) {
        guard let url, let data = try? Data(contentsOf: url) else { return }
        let bytes = [UInt8](data)
        guard bytes.count > 13, String(bytes: bytes[0..<6], encoding: .ascii) == "GIF89a" else { return }
        func pair(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func colours(_ at: Int, _ count: Int) -> [UInt32] {
            (0..<count).map { UInt32(bytes[at + $0 * 3]) << 16 | UInt32(bytes[at + $0 * 3 + 1]) << 8 | UInt32(bytes[at + $0 * 3 + 2]) }
        }
        width = pair(6)
        height = pair(8)
        var at = 13
        if bytes[10] & 0x80 != 0 {
            let count = 2 << Int(bytes[10] & 7)
            guard at + count * 3 <= bytes.count else { return }
            common = colours(at, count)
            at += count * 3
        }
        /// The counted pieces that start at a place, joined up, and where they end.
        func pieces(_ from: Int) -> (all: [UInt8], end: Int)? {
            var all: [UInt8] = [], next = from
            while next < bytes.count, bytes[next] != 0 {
                let length = Int(bytes[next])
                guard next + 1 + length <= bytes.count else { return nil }
                all += bytes[next + 1..<next + 1 + length]
                next += 1 + length
            }
            return next < bytes.count ? (all, next + 1) : nil
        }
        var coming = Frame()
        while at < bytes.count {
            switch bytes[at] {
            case 0x21:
                guard at + 2 < bytes.count, let block = pieces(at + 2) else { return }
                if bytes[at + 1] == 0xF9, block.all.count == 4 {
                    coming.after = Int(block.all[0] >> 2) & 7
                    coming.time = Int(block.all[1]) | Int(block.all[2]) << 8
                    coming.clear = block.all[0] & 1 != 0 ? Int(block.all[3]) : nil
                } else if bytes[at + 1] == 0xFF, block.all.count == 14, String(bytes: block.all[0..<11], encoding: .ascii) == "NETSCAPE2.0", block.all[11] == 1 {
                    loops = Int(block.all[12]) | Int(block.all[13]) << 8
                }
                at = block.end
            case 0x2C:
                guard at + 10 < bytes.count else { return }
                var frame = coming
                coming = Frame()
                (frame.left, frame.top, frame.wide, frame.tall) = (pair(at + 1), pair(at + 3), pair(at + 5), pair(at + 7))
                let flags = bytes[at + 9]
                at += 10
                // Rows out of order are not something this reader, or the writer, deals in.
                guard flags & 0x40 == 0, frame.wide > 0, frame.tall > 0, frame.left + frame.wide <= width, frame.top + frame.tall <= height else { return }
                if flags & 0x80 != 0 {
                    let count = 2 << Int(flags & 7)
                    guard at + count * 3 <= bytes.count else { return }
                    frame.own = colours(at, count)
                    at += count * 3
                }
                guard at < bytes.count, let block = pieces(at + 1), Parts.unpack(block.all, bits: Int(bytes[at]), into: &frame) else { return }
                guard frame.marks.allSatisfy({ Int($0) < (frame.own ?? common).count }) else { return }
                frames.append(frame)
                at = block.end
            case 0x3B:
                sound = at == bytes.count - 1 && !frames.isEmpty
                return
            default:
                return
            }
        }
    }

    /// Unpacks a frame's picture data (LZW), the way the GIF papers describe a reader. False if the
    /// data is not sound or does not give exactly as many dots as the frame has.
    private static func unpack(_ data: [UInt8], bits: Int, into frame: inout Frame) -> Bool {
        guard (2...8).contains(bits) else { return false }
        let clear = 1 << bits, end = clear + 1, wanted = frame.wide * frame.tall
        var size = bits + 1, next = end + 1, before = -1
        var head = [Int](repeating: 0, count: 4096), tail = [UInt8](repeating: 0, count: 4096)
        var marks: [UInt8] = []
        marks.reserveCapacity(wanted)
        var hold = 0, held = 0, at = 0
        frame.narrow = 99
        /// The numbers a code stands for.
        func run(_ code: Int) -> [UInt8] {
            var all: [UInt8] = [], code = code
            while code >= clear {
                all.append(tail[code])
                code = head[code]
            }
            all.append(UInt8(code))
            return all.reversed()
        }
        while true {
            while held < size {
                guard at < data.count else { return false }
                hold |= Int(data[at]) << held
                held += 8
                at += 1
            }
            let code = hold & ((1 << size) - 1)
            hold >>= size
            held -= size
            if code == clear {
                size = bits + 1
                next = end + 1
                before = -1
                frame.starts += 1
                continue
            }
            if code == end { break }
            frame.narrow = min(frame.narrow, size)
            frame.widest = max(frame.widest, size)
            if before < 0 {
                guard code < clear else { return false }
                marks.append(UInt8(code))
            } else {
                guard code <= next else { return false }
                let known = code < next ? run(code) : run(before) + [run(before)[0]]
                marks += known
                if next < 4096 {
                    head[next] = before
                    tail[next] = known[0]
                    next += 1
                    if next == 1 << size, size < 12 { size += 1 }
                }
            }
            before = code
        }
        // Nothing but padding may follow the end.
        guard at >= data.count - 1, marks.count == wanted else { return false }
        frame.marks = marks
        return true
    }

    /// Each frame as a player would show it: laid over what was there, leaving what is see-through.
    func shown() -> [[UInt32]] {
        var canvas = [UInt32](repeating: 0, count: width * height), all: [[UInt32]] = []
        for frame in frames {
            let table = frame.own ?? common
            for y in 0..<frame.tall {
                for x in 0..<frame.wide {
                    let mark = Int(frame.marks[y * frame.wide + x])
                    if mark != frame.clear { canvas[(frame.top + y) * width + frame.left + x] = table[mark] }
                }
            }
            all.append(canvas)
        }
        return all
    }
}

// MARK: Pictures to write

/// The furthest any one colour of any one dot is from the same dot of another picture, out of 255.
private func furthest(_ one: [UInt32], _ two: [UInt32], where include: ((Int) -> Bool)? = nil) -> Int {
    guard one.count == two.count, !one.isEmpty else { return 255 }
    var most = 0
    for index in one.indices where include?(index) ?? true {
        for shift in [16, 8, 0] { most = max(most, abs(Int((one[index] >> UInt32(shift)) & 255) - Int((two[index] >> UInt32(shift)) & 255))) }
    }
    return most
}

/// How far the colours of one picture are from another's on average, out of 255. `soft` compares
/// each dot with its eight neighbours taken together, as an eye that does not see single dots would.
private func drift(_ one: [UInt32], _ two: [UInt32], width: Int, soft: Bool = false) -> Double {
    guard one.count == two.count, !one.isEmpty, width > 2 else { return 255 }
    let height = one.count / width
    var total = 0.0, counted = 0
    for y in (soft ? 1 : 0)..<(soft ? height - 1 : height) {
        for x in (soft ? 1 : 0)..<(soft ? width - 1 : width) {
            for shift in [UInt32(16), 8, 0] {
                if soft {
                    var first = 0, second = 0
                    for dy in -1...1 { for dx in -1...1 {
                        first += Int((one[(y + dy) * width + x + dx] >> shift) & 255)
                        second += Int((two[(y + dy) * width + x + dx] >> shift) & 255)
                    } }
                    total += abs(Double(first - second)) / 9
                } else {
                    total += abs(Double(Int((one[y * width + x] >> shift) & 255) - Int((two[y * width + x] >> shift) & 255)))
                }
                counted += 1
            }
        }
    }
    return total / Double(counted)
}

private struct Dice {
    var seed: UInt64
    mutating func roll(_ sides: Int) -> Int {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return Int(seed % UInt64(sides))
    }
}

/// Colour number `index` of 255 that lie far apart, so that each is told from the rest for certain.
private func far(_ index: Int) -> UInt32 {
    UInt32(index % 7 * 40) << 16 | UInt32(index / 7 % 7 * 40) << 8 | UInt32(index / 49 * 48)
}

/// Grain: every dot one of `count` colours, by chance.
private func grain(_ count: Int, _ width: Int, _ height: Int, seed: UInt64) -> [UInt32] {
    var dice = Dice(seed: seed &* 2 &+ 1)
    return (0..<width * height).map { _ in far(dice.roll(count)) }
}

/// The drawing every shelf's checks use, as dots.
private func drawing(_ width: Int, _ height: Int) -> [UInt32] {
    dots(of: Fixture.drawing(width: width, height: height))
}

/// A picture with a block of one colour laid on it.
private func with(_ block: (x: Int, y: Int, wide: Int, tall: Int), _ colour: UInt32, on dots: [UInt32], _ width: Int) -> [UInt32] {
    var all = dots
    for y in block.y..<block.y + block.tall { for x in block.x..<block.x + block.wide { all[y * width + x] = colour } }
    return all
}

/// A picture with every colour of every dot moved up or down by chance, by no more than `most`.
private func shaken(_ dots: [UInt32], by most: Int, seed: UInt64) -> [UInt32] {
    var dice = Dice(seed: seed &* 2 &+ 1)
    return dots.map { dot in
        var moved: UInt32 = 0
        for shift in [UInt32(16), 8, 0] {
            moved |= UInt32(min(max(Int((dot >> shift) & 255) + dice.roll(most * 2 + 1) - most, 0), 255)) << shift
        }
        return moved
    }
}

private var written = 0

/// Writes pictures of one size as a GIF, each shown from its own time in hundredths of a second, and
/// says where the file is and how many frames the writer counted.
private func gif(_ look: GIFLook, _ width: Int, _ height: Int, _ shots: [(at: Int, dots: [UInt32])], end: Int) -> (url: URL, frames: Int)? {
    written += 1
    let folder = scratch.appendingPathComponent("gif", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("written-\(written).gif")
    guard let writer = try? GIFWriter(at: url, width: width, height: height, look: look) else { return nil }
    do {
        for shot in shots {
            let image = picture(shot.dots, width, height)
            try writer.add(at: shot.at) { context in
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        try writer.finish(at: end)
    } catch {
        writer.abandon()
        return nil
    }
    return (url, writer.frames)
}

/// How much memory this program has in use, in bytes.
private func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}

// MARK: Videos to turn into GIFs

/// Short videos of the two kinds that matter most to a GIF: a screen recording, which is mostly
/// still, and a camera shot, in which everything moves and every dot has grain.
private enum Reel {
    /// Writes an H.264 video, calling `draw` for each frame with a canvas and the frame's own bytes.
    static func make(_ name: String, seconds: Double, width: Int, height: Int, draw: (CGContext, Int, UnsafeMutablePointer<UInt8>, Int) -> Void) -> URL {
        let url = Fixture.folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let writer = try! AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * 10] as [String: Any],
        ])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let count = Int(seconds * 30)
        var drawn = 0
        while drawn < count {
            guard video.isReadyForMoreMediaData, let pool = frames.pixelBufferPool else { usleep(1000); continue }
            autoreleasepool {
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
                let buffer = made!
                CVPixelBufferLockBaseAddress(buffer, [])
                let base = CVPixelBufferGetBaseAddress(buffer)!, row = CVPixelBufferGetBytesPerRow(buffer)
                let context = CGContext(
                    data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row, space: plainColour,
                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                )!
                draw(context, drawn, base.assumingMemoryBound(to: UInt8.self), row)
                CVPixelBufferUnlockBaseAddress(buffer, [])
                frames.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(drawn), timescale: 30))
            }
            drawn += 1
        }
        video.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: 30))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        return url
    }

    private static func tint(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    /// A screen recording: a window that stays put, with a small photograph in it, text typed a
    /// letter at a time, and a pointer that moves and then rests.
    static func screen(_ name: String, seconds: Double = 3, width: Int = 640, height: Int = 360) -> URL {
        let w = CGFloat(width), h = CGFloat(height)
        let still = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: plainColour, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        still.setFillColor(tint(0.95, 0.95, 0.96)); still.fill(CGRect(x: 0, y: 0, width: w, height: h))
        still.setFillColor(tint(0.86, 0.87, 0.9)); still.fill(CGRect(x: 0, y: h - 26, width: w, height: 26))
        still.setFillColor(tint(0.9, 0.91, 0.94)); still.fill(CGRect(x: 0, y: 0, width: w * 0.2, height: h - 26))
        for (index, colour) in [tint(0.2, 0.5, 0.95), tint(0.95, 0.45, 0.2), tint(0.3, 0.75, 0.4), tint(0.7, 0.35, 0.85)].enumerated() {
            still.setFillColor(colour); still.fill(CGRect(x: 12, y: h - 60 - CGFloat(index) * 26, width: 14, height: 14))
        }
        still.setFillColor(tint(1, 1, 1)); still.fill(CGRect(x: w * 0.23, y: 20, width: w * 0.74, height: h - 66))
        still.draw(Fixture.drawing(width: 300, height: 200), in: CGRect(x: w * 0.7, y: h * 0.45, width: w * 0.24, height: h * 0.3))
        let background = still.makeImage()!
        let lines = ["let dots = picture.dots", "for dot in dots where dot.changed {", "    frame.write(dot)", "}", "// only what changed is kept"]
        return make(name, seconds: seconds, width: width, height: height) { context, frame, _, _ in
            let time = Double(frame) / 30
            context.draw(background, in: CGRect(x: 0, y: 0, width: w, height: h))
            var left = Int(time * 14)
            for (index, line) in lines.enumerated() where left > 0 {
                let text = NSAttributedString(string: String(line.prefix(left)), attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor(white: 0.1, alpha: 1),
                ])
                context.textPosition = CGPoint(x: w * 0.25, y: h - 70 - CGFloat(index) * 18)
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
                left -= line.count
            }
            // The pointer crosses in the first second and a half, then rests.
            let along = CGFloat(min(time / 1.5, 1))
            context.setFillColor(tint(0, 0, 0))
            context.fill(CGRect(x: w * (0.3 + 0.5 * along), y: h * (0.25 + 0.3 * along), width: 9, height: 13))
        }
    }

    /// A camera shot: the view drifts across a busy scene, and every dot is a little lighter or
    /// darker than it should be, anew in each frame.
    static func camera(_ name: String, seconds: Double = 3, width: Int = 640, height: Int = 360, seed: UInt64 = 1) -> URL {
        let scene = Fixture.drawing(width: width * 2, height: height * 2)
        var dice = Dice(seed: seed &* 2 &+ 1)
        let start = CGFloat(dice.roll(width / 2))
        return make(name, seconds: seconds, width: width, height: height) { context, frame, bytes, row in
            let time = CGFloat(frame) / 30
            context.interpolationQuality = .low
            context.draw(scene, in: CGRect(x: -start - time * 60, y: -CGFloat(height) / 2 + sin(time * 3) * 8, width: CGFloat(width) * 2, height: CGFloat(height) * 2))
            for line in 0..<height {
                let dots = bytes + line * row
                for dot in 0..<width {
                    let shift = dice.roll(7) + dice.roll(7) - 6
                    for part in 0..<3 { dots[dot * 4 + part] = UInt8(min(max(Int(dots[dot * 4 + part]) + shift, 0), 255)) }
                }
            }
        }
    }
}

/// What a video shows at a moment, at a given size, as a player would show it.
private func moment(_ url: URL, at seconds: Double, width: Int, height: Int) -> [UInt32] {
    let frames = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    frames.appliesPreferredTrackTransform = true
    frames.requestedTimeToleranceBefore = .zero
    frames.requestedTimeToleranceAfter = .zero
    guard let image = try? Wait.on({ try await frames.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image }) else { return [] }
    return dots(of: image, width: width, height: height)
}

/// How many bytes a GIF of these pictures takes when every frame is stored whole with colours of its
/// own, which is what ImageIO makes of each: the way this app made GIFs before it had a writer.
private func wholeFrames(_ pictures: [[UInt32]], _ width: Int, _ height: Int) -> Int64 {
    var total: Int64 = 0
    for dots in pictures {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 1, nil) else { return 0 }
        CGImageDestinationAddImage(target, picture(dots, width, height), nil)
        guard CGImageDestinationFinalize(target) else { return 0 }
        total += Int64(data.length)
    }
    return total
}

/// Nothing lost: no tolerance, no mixing, one set of colours.
private let exact = GIFLook(tolerance: 0, speckle: 0, fresh: 0)

// MARK: The checks

func checkGIF() {
    checkPacking()
    checkFrames()
    checkColours()
    checkVideoLooks()
    checkImagesToGIF()
    checkGuess()
}

/// A picture file made of the given dots, kept exactly.
private func saved(_ dots: [UInt32], _ width: Int, _ height: Int, _ name: String, kind: UTType = .png) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    let target = CGImageDestinationCreateWithURL(url as CFURL, kind.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(target, picture(dots, width, height), [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    CGImageDestinationFinalize(target)
    return url
}

/// A picture in blocks of colours that lie far apart, with a border of one colour, so that it can be
/// told exactly whether it came back whole.
private func blocks(_ width: Int, _ height: Int, seed: UInt64, border: UInt32) -> [UInt32] {
    var dice = Dice(seed: seed &* 2 &+ 1)
    let across = (width + 39) / 40, colours = (0..<across * ((height + 39) / 40)).map { _ in far(dice.roll(200) + 20) }
    return (0..<width * height).map { index in
        let x = index % width, y = index / width
        return x < 8 || y < 8 || x >= width - 8 || y >= height - 8 ? border : colours[y / 40 * across + x / 40]
    }
}

/// Images to GIF: pictures in, one looping GIF out.
private func checkImagesToGIF() {
    section("Images to GIF")
    let tool = ImagesToGIF()
    checkShelf([tool], .images)
    let starts = tool.options.map { "\($0.key)=\($0.start)" }
    check(starts == ["seconds=0.5", "width=480", "fit=fit"] && tool.together && tool.least == 2 && tool.accepts == [.image], "Images to GIF takes two pictures or more, and offers seconds for each, width and fit")
    if case .slider(let range, let step, _) = tool.options[0].kind {
        check(range == 0.1...5 && step == 0.1, "each picture can show for 0.1 to 5 seconds")
    } else {
        check(false, "seconds is a slider")
    }

    let width = 480, height = 360
    let red: UInt32 = 0xD0_20_20, blue: UInt32 = 0x20_30_C0
    let went = (0..<4).map { blocks(width, height, seed: UInt64($0) + 1, border: far($0 + 1)) }
    let files = went.enumerated().map { saved($0.element, width, height, "slide-\($0.offset).png") }
    let before = files.map { try? Data(contentsOf: $0) }

    // The usual case: every picture, in order, each for half a second.
    do {
        let made = run(tool, files).first
        let played = Played(made?.file), parts = Parts(made?.file)
        print("     four pictures: \(made?.note ?? ""), \(Bytes.text(made?.file?.bytes ?? 0)), frames shown for \(played.times) hundredths")
        check(made?.failed == false && made?.file?.lastPathComponent == "Animation.gif" && made?.note == "4 pictures, 480 × 360", "Images to GIF makes one GIF of four pictures, and says so")
        check(played.frames == went && parts.shown() == went, "each picture comes back exactly, dot for dot, in the order given")
        check(played.times == [50, 50, 50, 50] && played.loops == 0 && parts.loops == 0 && parts.sound && played.width == width && played.height == height, "each is shown for half a second, and the GIF loops for ever")
        let turned = Played(run(tool, files.reversed()).first?.file)
        check(turned.frames == went.reversed(), "given in another order, they are shown in that order")
    }

    // Seconds for each picture.
    do {
        var right = true, said = ""
        for (seconds, each) in [("0.1", [10, 10, 10, 10]), ("1.3", [130, 130, 130, 130]), ("0.25", [25, 25, 25, 25]), ("0.33", [33, 33, 33, 33]), ("5", [500, 500, 500, 500])] {
            let times = Played(run(tool, files, ["seconds": seconds]).first?.file).times
            said += " \(seconds) s: \(times)"
            if times != each { right = false }
        }
        print("    \(said)")
        check(right, "seconds for each picture can be anything from a tenth of a second to five")
        check(ImagesToGIF.start(of: 3, seconds: 0.33) == 99 && ImagesToGIF.start(of: 7, seconds: 0.125) == 88, "times are rounded from the start, so the whole stays the right length")
        // The same picture twice running is shown for twice as long.
        let twice = Played(run(tool, [files[0], files[1], files[1], files[2]]).first?.file)
        check(twice.frames == [went[0], went[1], went[2]] && twice.times == [50, 100, 50], "the same picture twice running is one frame shown for twice as long")
    }

    // Width.
    do {
        let narrow = Played(run(tool, files, ["width": "320"]).first?.file), wide = Played(run(tool, files, ["width": "640"]).first?.file)
        let own = Played(run(tool, files, ["width": "0"]).first?.file)
        check(narrow.width == 320 && narrow.height == 240 && narrow.frames.count == 4, "width can be 320")
        check(wide.width == 480 && wide.height == 360 && own.width == 480 && own.frames == went, "pictures are never enlarged, and Original keeps their own size")
        check(narrow.frames.first.map { $0[120 * 320 + 2] == far(1) && $0[2 * 320 + 160] == far(1) } == true, "made smaller, a picture still has its border on every side")
        let huge = ImagesToGIF.size(first: (width: 8064, height: 6048), width: 0), tall = ImagesToGIF.size(first: (width: 1000, height: 9000), width: 0)
        check(huge.width == 4096 && huge.height == 3072 && tall.height == 4096 && tall.width == 455, "a GIF at the pictures' own size is kept to 4096 on its longer side")
    }

    // Pictures of other shapes: fitted on white, or cropped to cover.
    do {
        let upright = saved(blocks(360, 480, seed: 9, border: red), 360, 480, "slide-upright.png")
        let lying = saved(blocks(480, 200, seed: 10, border: blue), 480, 200, "slide-lying.png")
        let fit = Played(run(tool, [files[0], upright, lying]).first?.file), fill = Played(run(tool, [files[0], upright, lying], ["fit": "fill"]).first?.file)
        let at = { (frame: [UInt32], x: Int, y: Int) in frame.isEmpty ? 0 : frame[y * width + x] }
        if fit.frames.count == 3, fill.frames.count == 3 {
            // Fitted, the upright picture is 270 wide in the middle, with white either side.
            check(at(fit.frames[1], 20, 180) == 0xFF_FF_FF && at(fit.frames[1], 460, 180) == 0xFF_FF_FF && at(fit.frames[1], 240, 2) == red && at(fit.frames[1], 240, 357) == red
                && at(fit.frames[1], 107, 180) == red && at(fit.frames[1], 372, 180) == red, "Fit shows the whole of an upright picture in the middle, with plain white either side")
            check(at(fit.frames[2], 240, 20) == 0xFF_FF_FF && at(fit.frames[2], 240, 340) == 0xFF_FF_FF && at(fit.frames[2], 2, 180) == blue && at(fit.frames[2], 477, 180) == blue
                && at(fit.frames[2], 240, 82) == blue && at(fit.frames[2], 240, 277) == blue, "and the whole of a wide one, with white above and below")
            // Filled, the upright picture is 480 by 640, so its top and bottom are cropped away.
            check(!fill.frames[1].contains(0xFF_FF_FF) && at(fill.frames[1], 2, 180) == red && at(fill.frames[1], 477, 180) == red && at(fill.frames[1], 240, 2) != red && at(fill.frames[1], 240, 357) != red,
                  "Fill crops an upright picture to cover: no white, its sides at the sides, its top and bottom cut off")
            check(!fill.frames[2].contains(0xFF_FF_FF) && at(fill.frames[2], 240, 2) == blue && at(fill.frames[2], 240, 357) == blue && at(fill.frames[2], 2, 180) != blue, "and a wide one too: its top and bottom at the top and bottom, its sides cut off")
            check(fit.frames[0] == went[0] && fill.frames[0] == went[0] && fit.width == 480 && fit.height == 360, "the first picture sets the shape, and is untouched either way")
        } else {
            check(false, "pictures of three shapes make a GIF of three frames")
        }
    }

    // Photographs: many colours, another kind of file, one taken with the camera on its side.
    do {
        let photos = [Fixture.photo("gif-photo-a.jpg"), Fixture.photo("gif-photo-b.jpg", width: 1200, height: 900, kind: .png), Fixture.photo("gif-photo-c.heic", kind: .heic)]
        let made = run(tool, photos).first
        let played = Played(made?.file)
        let wanted = photos.compactMap { try? Picture.load($0) }.map { dots(of: $0, width: 480, height: 360) }
        let off = zip(played.frames, wanted).map { drift($0, $1, width: 480, soft: true) }
        print("     three photographs: \(Bytes.text(made?.file?.bytes ?? 0)), off by \(off) to the eye")
        check(played.frames.count == 3 && off.count == 3 && off.allSatisfy { $0 < 2 } && Parts(made?.file).sound, "JPEG, PNG and HEIC photographs come out close to what went in")
        let sideways = Fixture.photo("gif-photo-turned.jpg", turn: 6)
        let upright = Played(run(tool, [sideways, photos[0]]).first?.file)
        let stood = (try? Picture.load(sideways)).map { dots(of: $0, width: 480, height: 640) } ?? []
        check(upright.width == 480 && upright.height == 640 && upright.frames.first.map { drift($0, stood, width: 480, soft: true) < 2 } == true, "a photograph taken with the camera on its side is shown upright, and sets an upright shape")
        // A picture that can be seen through is laid on white.
        let clear = Fixture.photo("gif-clear.png", width: 480, height: 360, kind: .png, alpha: true)
        let laid = Played(run(tool, [clear, files[0]]).first?.file).frames.first ?? []
        check(laid.count == width * height && laid[2 * width + 2] == 0xFF_FF_FF && laid[357 * width + 477] == 0xFF_FF_FF && laid[180 * width + 240] != 0xFF_FF_FF, "a picture that can be seen through is laid on white")
    }

    // What it will not do.
    do {
        let alone = run(tool, [files[0]]).first
        check(alone?.failed == true && alone?.note == "Choose at least two pictures to make a GIF of.", "one picture alone is refused, in plain words")
        let wrong = Fixture.text("not-a-picture.png", "hello")
        let folder = scratch.appendingPathComponent("out/images-to-gif-wrong", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var said = ""
        do { _ = try tool.run(Job(inputs: [files[0], wrong, files[1]], settings: Settings(for: tool.options), folder: folder)) } catch { said = error.localizedDescription }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"]
        check(said == "not-a-picture.png is not a picture that can be opened." && left.isEmpty, "a file that is not a picture is named in a plain reason, and no half-made GIF is left")
        // Stopped part way.
        let halted = scratch.appendingPathComponent("out/images-to-gif-stopped", isDirectory: true)
        try? FileManager.default.createDirectory(at: halted, withIntermediateDirectories: true)
        var reports: [Double] = [], stopped = false
        let job = Job(inputs: files + files, settings: Settings(for: tool.options), folder: halted, report: { fraction, _ in reports.append(fraction) }, stopped: { reports.contains { $0 >= 0.3 } })
        do { _ = try tool.run(job) } catch is Stopped { stopped = true } catch {}
        check(stopped && ((try? FileManager.default.contentsOfDirectory(atPath: halted.path)) ?? ["?"]).isEmpty, "stopped part way, it leaves no half-made file")
        let whole = scratch.appendingPathComponent("out/images-to-gif-whole", isDirectory: true)
        try? FileManager.default.createDirectory(at: whole, withIntermediateDirectories: true)
        var steps: [Double] = []
        _ = try? tool.run(Job(inputs: files, settings: Settings(for: tool.options), folder: whole, report: { fraction, _ in steps.append(fraction) }))
        check(steps == steps.sorted() && steps.last == 1 && steps.count >= 4 && ((try? FileManager.default.contentsOfDirectory(atPath: whole.path)) ?? []) == ["Animation.gif"], "progress climbs to the end, and the GIF is the only thing left in the folder")
        check(zip(files, before).allSatisfy { (try? Data(contentsOf: $0.0)) == $0.1 && $0.1 != nil }, "the pictures it was given are still there, unchanged")
    }
}

/// Video to GIF with the writer: each look, on a screen recording and on a camera shot.
private func checkVideoLooks() {
    section("Video to GIF: looks")
    let tool = VideoToGIF()
    let looks: [String] = tool.options.first { $0.key == "look" }.map { if case .pick(let all) = $0.kind { return all.map(\.0) } else { return [] } } ?? []
    check(tool.options.map(\.key) == ["fps", "width", "look"] && looks == ["small", "balanced", "best"] && tool.options.last?.start == "balanced",
          "Video to GIF offers frames a second, width, and a look of Small, Balanced or Best, starting at Balanced")
    check(VideoToGIF.look("small").tolerance > VideoToGIF.look("balanced").tolerance && VideoToGIF.look("balanced").tolerance > VideoToGIF.look("best").tolerance
        && VideoToGIF.look("small").speckle == 0 && VideoToGIF.look("best").speckle > 0, "the look sets the tolerance and whether colours are mixed")

    let width = 480, height = 270, ticks = 45
    let reels = [("a screen recording", Reel.screen("screen.mp4")), ("a camera shot", Reel.camera("shot.mp4"))]
    let before = reels.map { try? Data(contentsOf: $0.1) }
    for (kind, reel) in reels {
        let wanted = (0..<ticks).map { moment(reel, at: Double($0) / 15, width: width, height: height) }
        let whole = wholeFrames(wanted, width, height)
        var sizes: [Int64] = [], good = true, close = true, quiet = true
        var report = "     \(kind), 3 seconds: every frame whole \(Bytes.text(whole))"
        for look in looks {
            let made = run(tool, [reel], ["look": look]).first
            let played = Played(made?.file), parts = Parts(made?.file)
            sizes.append(made?.file?.bytes ?? 0)
            if made?.failed != false || !parts.sound || parts.loops != 0 || played.loops != 0 || played.width != width || played.height != height
                || played.times.reduce(0, +) != 300 || parts.frames.map(\.time).reduce(0, +) != 300 || played.frames != parts.shown() || made?.note != "\(parts.frames.count) frames" {
                good = false
            }
            // How far each moment of the GIF is from the same moment of the video.
            let off = (0..<ticks).map { drift(played.frame(at: VideoToGIF.start(of: $0, fps: 15)), wanted[$0], width: width, soft: true) }
            if (off.max() ?? 255) > VideoToGIF.look(look).tolerance / 2 + 2 { close = false }
            // Dots that the video leaves alone from one moment to the next, and the GIF does not.
            var still = 0, restless = 0
            for tick in 1..<ticks {
                let now = played.frame(at: VideoToGIF.start(of: tick, fps: 15)), last = played.frame(at: VideoToGIF.start(of: tick - 1, fps: 15))
                for index in wanted[tick].indices where furthestOne(wanted[tick][index], wanted[tick - 1][index]) <= 1 {
                    still += 1
                    if now[index] != last[index] { restless += 1 }
                }
            }
            if still > 0, Double(restless) / Double(still) > 0.001 { quiet = false }
            report += String(format: "; %@ %@ (%.0f%%) in %d frames, off by %.2f at most, %.3f%% of still dots restless", look, Bytes.text(sizes.last!), Double(sizes.last!) * 100 / Double(max(whole, 1)), parts.frames.count, off.max() ?? 255, still == 0 ? 0 : Double(restless) * 100 / Double(still))
        }
        print(report)
        check(good, "\(kind) under each look is a sound GIF, 480 by 270, that loops for ever and lasts the 3 seconds of the video")
        check(close, "every moment of it shows what the video shows at that moment")
        check(sizes.count == 3 && sizes[0] > 0 && sizes[0] < sizes[1] && sizes[1] < sizes[2], "Small is smaller than Balanced, which is smaller than Best")
        if kind == "a screen recording" {
            // In a camera shot nothing is still, so this is only asked of the screen recording.
            check(quiet, "what is still in the video is still in the GIF: not one dot in a thousand stirs")
            check(sizes.count == 3 && sizes[2] * 5 < whole && sizes[1] * 10 < whole, "Balanced is less than a tenth of the size of storing every frame whole, and even Best less than a fifth")
        } else {
            // Grain is the worst a GIF can be given. Best keeps nearly all of it, and so saves nothing here.
            check(sizes.count == 3 && sizes[0] * 10 < whole * 5 && sizes[1] * 10 < whole * 7 && sizes[2] * 10 < whole * 12, "Small is under half the size of storing every frame whole and Balanced under seven tenths; Best, which keeps the grain, is about the same")
        }
    }
    check(zip(reels, before).allSatisfy { (try? Data(contentsOf: $0.0.1)) == $0.1 && $0.1 != nil }, "the videos are still there, unchanged")

    // A dozen at once come out the same as each alone.
    do {
        let clips = (0..<12).map { $0 % 4 == 0 ? Reel.screen("dozen-\($0).mp4", seconds: 1, width: 320, height: 180) : Reel.camera("dozen-\($0).mp4", seconds: 1, width: 320, height: 180, seed: UInt64($0)) }
        let began = Date()
        let together = run(tool, clips, ["width": "320"])
        let took = Date().timeIntervalSince(began)
        let alone = clips.map { run(tool, [$0], ["width": "320"]).first }
        let same = together.count == 12 && zip(together, alone).allSatisfy { pair in
            guard let one = pair.0.file, let two = pair.1?.file, let data = try? Data(contentsOf: one) else { return false }
            return !pair.0.failed && data.count > 1000 && data == (try? Data(contentsOf: two))
        }
        print("     a dozen clips at once took \(String(format: "%.2f", took)) s, \(tool.lanes(for: Job(inputs: clips, settings: Settings(), folder: scratch))) at a time")
        check(same && Set(together.compactMap { $0.file?.lastPathComponent }).count == 12, "a dozen videos made into GIFs at once come out byte for byte as each does alone")
    }

    // A second opinion, where there is one to be had.
    do {
        let probe = "/opt/homebrew/bin/ffprobe"
        func ask(_ arguments: [String]) -> (code: Int32, said: String)? {
            guard FileManager.default.isExecutableFile(atPath: probe) else { return nil }
            let task = Process(), pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: probe)
            task.arguments = arguments
            task.standardOutput = pipe
            task.standardError = Pipe()
            guard (try? task.run()) != nil else { return nil }
            let said = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            task.waitUntilExit()
            return (task.terminationStatus, said)
        }
        if ask(["-version"])?.code == 0, let made = run(tool, [reels[0].1], [:]).first?.file {
            let found = ask(["-v", "error", "-count_frames", "-show_entries", "stream=width,height,nb_read_frames", "-of", "csv=p=0", made.path])
            print("     ffprobe says: \(found?.said.trimmingCharacters(in: .whitespacesAndNewlines) ?? "nothing")")
            check(found?.code == 0 && found?.said.hasPrefix("480,270,\(Parts(made).frames.count)") == true, "ffprobe reads the GIF as the same size and number of frames")
        } else {
            print("     ffprobe is not here, or does not run on this Mac: no second opinion from it")
        }
    }
}

/// The furthest apart two colours are in any one of red, green and blue.
private func furthestOne(_ one: UInt32, _ two: UInt32) -> Int {
    max(abs(Int((one >> 16) & 255) - Int((two >> 16) & 255)), abs(Int((one >> 8) & 255) - Int((two >> 8) & 255)), abs(Int(one & 255) - Int(two & 255)))
}

/// The packing: every width of code, every fresh start of the list of runs, every size of colour list.
private func checkPacking() {
    section("GIF writer: packing")
    var faithful = true, agreed = true, sound = true
    var narrow = 99, widest = 0, starts = 0, sizes = Set<Int>()
    for count in [1, 2, 3, 4, 5, 8, 9, 16, 17, 32, 33, 64, 65, 128, 129, 200, 255] {
        let (width, height) = count == 2 || count >= 128 ? (301, 233) : (97, 61)
        let went = grain(count, width, height, seed: UInt64(count) &* 0x9E37_79B9)
        let made = gif(exact, width, height, [(0, went)], end: 10)
        let played = Played(made?.url), parts = Parts(made?.url)
        if played.frames.first != went || played.width != width || played.height != height {
            faithful = false
            print("     \(count) colours: ImageIO's dots differ by up to \(furthest(played.frames.first ?? [], went))")
        }
        if parts.shown().first != went { agreed = false }
        if !parts.sound || parts.frames.count != 1 { sound = false }
        for frame in parts.frames {
            narrow = min(narrow, frame.narrow)
            widest = max(widest, frame.widest)
            starts += frame.starts - 1
            sizes.insert(parts.common.count)
        }
    }
    check(faithful, "grain in 1 to 255 colours comes back from ImageIO exactly, dot for dot")
    check(agreed && sound, "and from a reader written here by hand, which finds every block of every file in order")
    print("     codes from \(narrow) to \(widest) bits wide; the list of runs was started afresh \(starts) times; colour lists of \(sizes.sorted())")
    check(narrow == 3 && widest == 12 && starts >= 40 && sizes == [2, 4, 8, 16, 32, 64, 128, 256], "which took codes of every width from 3 bits to 12, many fresh starts of the list of runs, and colour lists of every size")

    // A second and third frame: a patch of a few colours, then everything changed.
    var held = true, lists = Set<Int>(), patched = true
    for count in [1, 2, 3, 5, 9, 17, 33, 100] {
        let width = 160, height = 120, patch = (x: 31, y: 17, wide: 53, tall: 41)
        let first = grain(255, width, height, seed: 77)
        var second = first
        let fresh = grain(count, patch.wide, patch.tall, seed: UInt64(count) + 5)
        for y in 0..<patch.tall { for x in 0..<patch.wide { second[(patch.y + y) * width + patch.x + x] = fresh[y * patch.wide + x] } }
        let third = grain(200, width, height, seed: 99)
        let made = gif(exact, width, height, [(0, first), (10, second), (20, third)], end: 30)
        let played = Played(made?.url), parts = Parts(made?.url)
        if played.frames != [first, second, third] || parts.shown() != [first, second, third] || !parts.sound { held = false }
        if parts.frames.count == 3 {
            let frame = parts.frames[1]
            if frame.left < patch.x || frame.top < patch.y || frame.left + frame.wide > patch.x + patch.wide || frame.top + frame.tall > patch.y + patch.tall { patched = false }
            lists.insert(frame.own?.count ?? 0)
        }
    }
    check(held, "a patch of 1 to 100 colours, and then a whole new picture, come back exactly from both readers")
    print("     the patch frames carried colour lists of \(lists.sorted())")
    check(patched && lists.isSuperset(of: [2, 4, 8, 16, 32]), "the patch frame holds no more than the patch, with a short colour list of its own where that is smaller")

    // Shapes that have tripped up packers: one dot, one row, one column, one colour, stripes.
    var shapes = true
    let stripes = (0..<200 * 100).map { far($0 / 200 % 2 * 30) }, flat = [UInt32](repeating: far(100), count: 300 * 300)
    for (width, height, went) in [(1, 1, [far(3)]), (50, 1, grain(9, 50, 1, seed: 3)), (1, 50, grain(9, 1, 50, seed: 4)), (300, 300, flat), (200, 100, stripes)] {
        let made = gif(exact, width, height, [(0, went)], end: 5)
        if Played(made?.url).frames != [went] || Parts(made?.url).shown() != [went] { shapes = false }
    }
    check(shapes, "one dot, one row, one column, one flat colour and stripes all come back exactly")

    // The last code of a frame can be the very one after which codes grow a bit wider, and the end
    // mark has to be written at the new width. Rows of every length land on every such place.
    var ends = true, strict = true
    for length in 1...400 {
        for count in [1, 2, 3] {
            let went = grain(count, length, 1, seed: UInt64(length * 3 + count))
            let made = gif(exact, length, 1, [(0, went)], end: 5)
            let parts = Parts(made?.url)
            if Played(made?.url).frames != [went] { ends = false }
            if !parts.sound || parts.shown() != [went] { strict = false }
        }
    }
    check(ends && strict, "rows of every length from 1 to 400 come back exactly, with the end mark where a strict reader looks for it")
}

/// What is stored: only what changed, when it changed, for as long as it is shown.
private func checkFrames() {
    section("GIF writer: frames")
    let width = 200, height = 120
    let base = drawing(width, height)
    let red: UInt32 = 0xE0_1010, green: UInt32 = 0x10_C020
    let one = with((50, 40, 20, 10), red, on: base, width), two = with((150, 90, 8, 8), green, on: one, width)

    // The same picture twice running is one frame shown for longer.
    do {
        let made = gif(.balanced, width, height, [(0, base), (10, one), (20, one), (30, two)], end: 40)
        let played = Played(made?.url), parts = Parts(made?.url)
        print("     four pictures, two the same: \(parts.frames.count) frames of \(parts.frames.map { "\($0.wide)×\($0.tall)" }), shown for \(parts.frames.map(\.time)), \(Bytes.text(made?.url.bytes ?? 0))")
        check(made?.frames == 3 && parts.frames.count == 3 && played.frames.count == 3, "a picture that changes nothing adds no frame")
        check(parts.frames.map(\.time) == [10, 20, 10] && played.times == [10, 20, 10], "the frame before it is shown for longer instead, so the whole still lasts as long")
        check(parts.frames.count == 3 && [parts.frames[1].left, parts.frames[1].top, parts.frames[1].wide, parts.frames[1].tall] == [50, 40, 20, 10]
            && [parts.frames[2].left, parts.frames[2].top, parts.frames[2].wide, parts.frames[2].tall] == [150, 90, 8, 8], "a frame is cut down to the rectangle that changed")
        check(parts.sound && parts.loops == 0 && played.loops == 0 && parts.width == width && parts.height == height && played.width == width, "it is a sound GIF of the right size that says to loop for ever")
        check(parts.frames.allSatisfy { $0.after == 1 } && parts.frames[0].clear == nil, "every frame is left in place for the next to be laid over")
        if played.frames.count == 3 {
            let inside = { (index: Int) in (50..<70).contains(index % width) && (40..<50).contains(index / width) }
            print("     the block is off by \(furthest(played.frames[1], one, where: inside)) of 255 at most; the first frame by \(drift(played.frames[0], base, width: width)) on average")
            check(played.frames[1].indices.allSatisfy { inside($0) || played.frames[1][$0] == played.frames[0][$0] }, "outside that rectangle the picture is untouched, dot for dot")
            check(furthest(played.frames[1], one, where: inside) <= 2 && drift(played.frames[0], base, width: width) < 4 && played.frames == parts.shown(), "what comes back is what went in, and both readers agree on it")
        }
    }

    // Grain within the tolerance is not change.
    do {
        let inside = { (index: Int) in (50..<70).contains(index % width) && (40..<50).contains(index / width) }
        let noisy = [(0, base), (10, shaken(base, by: 2, seed: 5)), (20, shaken(one, by: 2, seed: 6)), (30, shaken(one, by: 2, seed: 7))]
        let calm = Parts(gif(.balanced, width, height, noisy, end: 40)?.url), strict = Parts(gif(exact, width, height, noisy, end: 40)?.url)
        print("     with grain of 2 in 255: \(calm.frames.count) frames of \(calm.frames.map { "\($0.wide)×\($0.tall)" }) with tolerance, \(strict.frames.count) of \(strict.frames.map { "\($0.wide)×\($0.tall)" }) without")
        check(calm.frames.count == 2 && calm.frames.map(\.time) == [20, 20], "grain in a still picture does not count as change")
        check(calm.frames.count == 2 && [calm.frames[1].left, calm.frames[1].top, calm.frames[1].wide, calm.frames[1].tall] == [50, 40, 20, 10], "and a real change in the grain is still cut down to its own rectangle")
        check(strict.frames.count == 4 && strict.frames[1].wide * strict.frames[1].tall > width * height * 9 / 10, "with no tolerance the grain is written, nearly the whole frame of it")
        let played = Played(gif(.balanced, width, height, noisy, end: 40)?.url)
        check(played.frames.count == 2 && furthest(played.frames[1], one, where: inside) <= 4, "the change comes out as it went in")
    }

    // A slow fade is followed, never left behind.
    do {
        // The left half gets a shade lighter with every frame for 60 frames, then holds.
        func faded(_ step: Int) -> [UInt32] {
            let shade = UInt32(40 + min(step, 60)), flat = shade << 16 | (shade + 50) << 8 | (shade + 90)
            return with((0, 0, width / 2, height), flat, on: base, width)
        }
        let left = { (index: Int) in index % width < width / 2 }
        for (name, look) in [("Small", GIFLook.small), ("Balanced", .balanced), ("Best", .best)] {
            let shots = (0..<70).map { (at: $0 * 7, dots: faded($0)) }
            let made = gif(look, width, height, shots, end: 490)
            let played = Played(made?.url)
            let behind = (0..<70).map { furthest(played.frame(at: $0 * 7), faded($0), where: left) }
            print("     \(name): a fade of 60 shades took \(made?.frames ?? 0) frames; never more than \(behind.max() ?? 255) behind, \(behind.last ?? 255) at the end")
            check((behind.max() ?? 255) <= Int(look.tolerance) + 2 && (behind.last ?? 255) <= Int(look.tolerance) + 1, "\(name): a slow fade is followed to within the tolerance all the way, and leaves no ghost")
            check((made?.frames ?? 99) < 70 && played.times.reduce(0, +) == 490, "\(name): in fewer frames than went in, lasting just as long")
        }
    }

    // A small patch that turns a colour the picture never had.
    do {
        let flat = [UInt32](repeating: 0xF2_F2_F5, count: width * height)
        let scene = with((0, 0, width, 20), 0x30_30_38, on: with((10, 30, 60, 60), 0xFF_FF_FF, on: flat, width), width)
        func turned(_ step: Int) -> [UInt32] {
            let part = UInt32(step * 12)
            return with((120, 50, 24, 24), (250 - part) << 16 | (20 + part) << 8 | 60, on: scene, width)
        }
        let made = gif(.balanced, width, height, (0..<20).map { (at: $0 * 10, dots: turned($0)) }, end: 200)
        let played = Played(made?.url)
        let off = (0..<20).map { furthest(played.frame(at: $0 * 10), turned($0)) }
        print("     a patch of 24 by 24 turning from red to green: off by \(off.max() ?? 255) at most")
        check((off.max() ?? 255) <= 4, "a small patch that turns colours the picture never had is shown in those colours")
    }

    // Times: any start, any length.
    do {
        let pictures = (0..<24).map { with((($0 * 7) % 180, 30, 12, 12), red, on: base, width) }
        let starts = (0..<24).map { VideoToGIF.start(of: $0, fps: 24) }
        let made = gif(.balanced, width, height, zip(starts, pictures).map { (at: $0, dots: $1) }, end: 100)
        let played = Played(made?.url)
        check(played.times == (0..<24).map { VideoToGIF.start(of: $0 + 1, fps: 24) - VideoToGIF.start(of: $0, fps: 24) } && played.times.reduce(0, +) == 100 && Set(played.times) == [4, 5],
              "24 frames a second come out as frames of 4 and 5 hundredths that add up to the second exactly")
        // A frame can be shown for 655.35 seconds at most; longer has to be made up.
        let long = gif(.balanced, width, height, [(0, base), (70_000, one)], end: 70_010)
        let parts = Parts(long?.url), slow = Played(long?.url)
        print("     a picture held for 700 seconds: frames shown for \(parts.frames.map(\.time)) hundredths")
        check(parts.sound && parts.frames.map(\.time).reduce(0, +) == 70_010 && slow.times.reduce(0, +) == 70_010 && slow.frames.last.map { drift($0, one, width: width) < 3 } == true,
              "a picture held longer than one frame can last still lasts as long as it should")
    }

    // Giving up, and finishing with nothing.
    do {
        let folder = scratch.appendingPathComponent("gif", isDirectory: true)
        let place = folder.appendingPathComponent("given-up.gif"), empty = folder.appendingPathComponent("empty.gif")
        let writer = try? GIFWriter(at: place, width: 40, height: 30)
        try? writer?.add(picture(grain(9, 40, 30, seed: 1), 40, 30), at: 0)
        writer?.abandon()
        let none = try? GIFWriter(at: empty, width: 40, height: 30)
        var refused = false
        do { try none?.finish(at: 10) } catch { refused = true }
        none?.abandon()
        check(writer != nil && !FileManager.default.fileExists(atPath: place.path), "a GIF given up on leaves no file")
        check(refused && !FileManager.default.fileExists(atPath: empty.path), "a GIF with no frames is refused, and leaves none either")
        check((try? GIFWriter(at: empty, width: 0, height: 30)) == nil && (try? GIFWriter(at: empty, width: 70_000, height: 30)) == nil && !FileManager.default.fileExists(atPath: empty.path), "a size no GIF can have is refused")
    }

    // However long it runs, it holds no more.
    do {
        let width = 320, height = 180
        let place = scratch.appendingPathComponent("gif/long.gif")
        if let writer = try? GIFWriter(at: place, width: width, height: height, look: .best) {
            var early = 0, late = 0
            for frame in 0..<600 {
                autoreleasepool {
                    try? writer.add(picture(grain(255, width, height, seed: UInt64(frame) + 11), width, height), at: frame * 7)
                }
                if frame == 59 { early = footprint() }
                if frame == 599 { late = footprint() }
            }
            try? writer.finish(at: 4200)
            let played = CGImageSourceCreateWithURL(place as CFURL, nil).map { CGImageSourceGetCount($0) } ?? 0
            print("     600 frames of grain: the file grew to \(Bytes.text(place.bytes)); memory in use went from \(Bytes.text(Int64(early))) after 60 frames to \(Bytes.text(Int64(late))) after 600")
            // Held frames would add at least the size of the file. With the other shelves' leftovers
            // coming and going in a full run, a few megabytes either way mean nothing.
            check(played == 600 && place.bytes > 20_000_000 && late - early < Int(place.bytes / 4), "memory stays flat however many frames are written: each goes to the file as it is made")
        } else {
            check(false, "a long GIF can be started")
        }
    }
}

/// The colours: chosen to suit, chosen again when the picture changes, mixed where that helps, and
/// never shimmering.
private func checkColours() {
    section("GIF writer: colours")
    let width = 320, height = 240
    let photo = drawing(width, height)

    // A photograph under each look.
    var soft: [String: Double] = [:], sizes: [String: Int64] = [:]
    for (name, look) in [("Small", GIFLook.small), ("Balanced", .balanced), ("Best", .best)] {
        let made = gif(look, width, height, [(0, photo)], end: 10)
        let played = Played(made?.url), parts = Parts(made?.url)
        let plain = drift(played.frames.first ?? [], photo, width: width)
        soft[name] = drift(played.frames.first ?? [], photo, width: width, soft: true)
        sizes[name] = made?.url.bytes ?? 0
        print("     \(name): a drawing with \(Set(photo).count) colours in \(Set(played.frames.first ?? []).count): off by \(plain) on average, \(soft[name]!) to an eye that blends neighbouring dots, \(Bytes.text(sizes[name]!))")
        check(plain < look.tolerance / 2 + 1 && soft[name]! < look.tolerance / 2 && Set(played.frames.first ?? []).count <= 255 && parts.sound, "\(name): a picture of many colours comes back close to what went in, in 255 colours or fewer")
    }

    // Plain parts stay exactly the colour they are, with nothing mixed into them.
    do {
        let plain: UInt32 = 0xF4_F1_EA, half = with((0, 0, width / 2, height), plain, on: photo, width)
        let white = with((0, 0, width / 2, 40), 0xFF_FF_FF, on: half, width)
        var kept = true
        for look in [GIFLook.small, .balanced, .best] {
            let frame = Played(gif(look, width, height, [(0, white)], end: 10)?.url).frames.first ?? []
            if !frame.indices.allSatisfy({ $0 % width >= width / 2 || frame[$0] == white[$0] }) { kept = false }
        }
        check(kept, "a plain part of a picture keeps its own colour exactly, with no speckle, under every look")
    }

    // A smooth slope needs mixing to look smooth, and the mix must not move.
    do {
        let slope = (0..<width * height).map { index -> UInt32 in
            let x = index % width, y = index / width
            return UInt32(x * 255 / width) << 16 | UInt32(y * 255 / height) << 8 | UInt32(128 + x * 60 / width - y * 60 / height)
        }
        let mixed = Played(gif(.best, width, height, [(0, slope)], end: 10)?.url).frames.first ?? []
        let single = Played(gif(GIFLook(tolerance: 2, speckle: 0), width, height, [(0, slope)], end: 10)?.url).frames.first ?? []
        let both = (drift(mixed, slope, width: width, soft: true), drift(single, slope, width: width, soft: true))
        print("     a smooth slope of \(Set(slope).count) colours: off by \(both.0) to the eye with mixing, \(both.1) without")
        check(both.0 < both.1 * 0.7, "a smooth slope is closer to the eye with colours mixed than without")
        // Drawn again later, after something else, it is drawn the very same way.
        let black = [UInt32](repeating: 0, count: width * height)
        let again = Played(gif(.best, width, height, [(0, black), (10, slope)], end: 20)?.url).frames
        check(again.count == 2 && again[1] == mixed, "the same picture is mixed the same way whenever it is drawn, so nothing shimmers")
        // And a part of it that does not change is not drawn again at all.
        let moving = Played(gif(.best, width, height, (0..<8).map { (at: $0 * 10, dots: with((20 + $0 * 30, 100, 16, 16), 0xFF_FF_FF, on: slope, width)) }, end: 80)?.url).frames
        let still = { (index: Int) in !(100..<116).contains(index / width) }
        check(moving.count == 8 && moving.allSatisfy { frame in frame.indices.allSatisfy { !still($0) || frame[$0] == moving[0][$0] } }, "while a block moves across it, not a dot of the rest changes")
    }

    // A change of scene gets colours of its own, and the first scene gets its colours back.
    do {
        let other = (0..<width * height).map { index -> UInt32 in
            let x = index % width, y = index / width
            return UInt32(250 - y * 150 / height) << 16 | UInt32(30 + (x * 7 + y * 3) % 90) << 8 | UInt32(20 + x * 60 / width)
        }
        let shots = [(at: 0, dots: photo), (at: 10, dots: other), (at: 20, dots: photo)]
        let made = gif(.balanced, width, height, shots, end: 30)
        let played = Played(made?.url), parts = Parts(made?.url)
        let stuck = Played(gif(GIFLook(tolerance: 4, speckle: 0.5, fresh: 0), width, height, shots, end: 30)?.url)
        if played.frames.count == 3, stuck.frames.count == 3, parts.frames.count == 3 {
            let fits = (drift(played.frames[1], other, width: width, soft: true), drift(stuck.frames[1], other, width: width, soft: true))
            print("     a new scene is off by \(fits.0) with colours of its own, \(fits.1) with the first scene's; the frames carry \(parts.frames.map { $0.own?.count ?? 0 }) colours")
            check(fits.0 < 3.5 && fits.0 < fits.1 / 2, "a change of scene gets fresh colours that suit it")
            check(parts.frames[0].own == nil && parts.frames[1].own != nil && parts.frames[2].own == nil && drift(played.frames[2], photo, width: width, soft: true) < 2.5,
                  "and when the first scene comes back, so do its colours, without the frame having to carry them")
        } else {
            check(false, "three scenes make three frames")
        }
    }
}

// MARK: The size said before it runs

/// Video to GIF says about how large the GIF will be before it is made.
private func checkGuess() {
    section("Video to GIF: the size, before it runs")
    let tool = VideoToGIF()
    let short = Fixture.video("guess-short.mp4", seconds: 3), long = Fixture.video("guess-long.mp4", seconds: 8)
    for (name, changes) in [("as it comes", [:]), ("small and narrow", ["look": "small", "width": "320"]), ("best at 24 a second", ["look": "best", "fps": "24"])] as [(String, [String: String])] {
        let settings = Settings(for: tool.options, changes)
        let guess = VideoToGIF.guess([short, long], settings, stopped: { false }) ?? 0
        let real = run(tool, [short, long], changes).reduce(Int64(0)) { $0 + ($1.file?.bytes ?? 0) }
        print("     \(name): guessed \(Bytes.text(guess)), really \(Bytes.text(real))")
        check(real > 0 && Double(guess) > Double(real) * 0.5 && Double(guess) < Double(real) * 2, "\(name), the guess for two videos is within half and double of what they really come to")
    }
    let usual = Settings(for: tool.options)
    let said = tool.forecast([short], usual, stopped: { false }) ?? ""
    check(said.hasPrefix("About ") && said.count < 16, "it is said in a few words: \(said)")
    check(tool.forecast([Fixture.text("guess-not.mp4", "not a video")], usual, stopped: { false }) == nil, "nothing is said of a file that is not a video")
    check(VideoToGIF.guess([short, long], usual, stopped: { true }) == nil, "a guess that is no longer wanted stops and says nothing")
    let left = ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("dotbelt-guess-") }
    check(left.isEmpty, "and no working files are left behind")
}
