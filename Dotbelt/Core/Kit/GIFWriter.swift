import CoreGraphics
import Foundation

/// How a GIF weighs its size against its looks.
struct GIFLook {
    /// How far a dot's colour may be from the colour on show there, or from the colour of the dot
    /// before it, and still be left as that colour, out of 255. Video is never quite still, and this
    /// keeps its grain from counting as change.
    var tolerance: Double
    /// What the speckle of mixing two colours counts for, against the error of using one alone. The
    /// smaller, the more readily colours are mixed; 0 never mixes.
    var speckle: Double
    /// How many times worse than when they were chosen the colours may suit a frame before fresh
    /// ones are chosen. 0 keeps one set of colours for the whole GIF.
    var fresh = 1.3

    static let small = GIFLook(tolerance: 8, speckle: 0)
    static let balanced = GIFLook(tolerance: 4, speckle: 0.5)
    static let best = GIFLook(tolerance: 2, speckle: 0.3, fresh: 1.2)
}

/// Writes an animated GIF that loops for ever, a frame at a time, so that however long it is only one
/// frame is ever in hand. Each frame holds only the dots that changed, in the smallest rectangle that
/// takes them all in, with the rest left see-through. The colours are chosen from the first frame and
/// chosen again when the picture has changed too much for them. The packing is done here, on a line
/// of its own, so that one frame is packed and written while the next is being worked out.
final class GIFWriter {
    let width: Int, height: Int
    /// How many frames have been written. Frames that changed nothing are not counted: the one before
    /// is shown for longer instead.
    private(set) var frames = 0

    private let look: GIFLook
    private let place: URL
    private let handle: FileHandle
    private let canvas: CGContext
    /// The frame being added, as it was drawn: 0xRRGGBB for each dot, top row first.
    private let dots: UnsafeMutablePointer<UInt32>
    /// For each dot, the colour it was meant to be when it was last written, and the colour of the set
    /// that was written for it. Change is measured against these, not against the frame before, so
    /// that a slow fade is followed in steps instead of being lost a little at a time.
    private let meant: UnsafeMutablePointer<UInt32>, shown: UnsafeMutablePointer<UInt32>
    /// The colour number each dot of this frame is written as; 255 is see-through. And the same for
    /// the frame before, which is still being packed.
    private var marks: UnsafeMutablePointer<UInt8>, packing: UnsafeMutablePointer<UInt8>
    private let packer: GIFPacker
    /// Where frames are packed and written, one at a time, and what tells when the one in hand is done.
    private let line = DispatchQueue(label: "GIF frames"), busy = DispatchGroup()
    /// What went wrong there, to be passed on when the next frame is added.
    private var failure: Error?
    /// The colours chosen at the start, which any frame may use without carrying them, and the
    /// colours chosen since, which a frame that uses them has to carry. `colours` is whichever of the
    /// two is in use.
    private var common: GIFColours?, later: GIFColours?, colours: GIFColours?
    /// How many bits number the colours chosen at the start.
    private var commonBits = 0
    /// How far the dots lay from each set of colours when it was chosen.
    private var calm = (common: 0.0, later: 0.0)
    /// How many frames have been added since colours were last chosen.
    private var since = 0
    /// The last frame, held back until the next one says how long it was shown.
    private var waiting: [UInt8] = [], began = 0
    private var done = false
    private let pattern: [Float]

    private static let unsaved = "The GIF could not be saved."
    /// How close a dot must be to the one before it for the picture to count as smooth there: 3 in
    /// 255, as `apart` measures.
    private static let even: Int32 = 9 * 3 * 3
    private static let through: UInt8 = 255

    /// Starts a GIF at `place`.
    init(at place: URL, width: Int, height: Int, look: GIFLook = .balanced) throws {
        guard (1...65535).contains(width), (1...65535).contains(height) else { throw Problem("That is too large for a GIF.") }
        let count = width * height
        dots = .allocate(capacity: count)
        meant = .allocate(capacity: count)
        shown = .allocate(capacity: count)
        marks = .allocate(capacity: count)
        packing = .allocate(capacity: count)
        // Nothing is on show yet, which no colour of 24 bits can equal.
        meant.initialize(repeating: 0xFF00_0000, count: count)
        shown.initialize(repeating: 0xFF00_0000, count: count)
        dots.initialize(repeating: 0, count: count)
        marks.initialize(repeating: GIFWriter.through, count: count)
        packing.initialize(repeating: GIFWriter.through, count: count)
        packer = GIFPacker(room: count)
        var made: CGContext?
        var opened: FileHandle?
        if let context = CGContext(
            data: dots, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        ), FileManager.default.createFile(atPath: place.path, contents: nil) {
            made = context
            opened = try? FileHandle(forWritingTo: place)
        }
        guard let made, let opened else {
            dots.deallocate(); meant.deallocate(); shown.deallocate(); marks.deallocate(); packing.deallocate()
            if made != nil { try? FileManager.default.removeItem(at: place) }
            throw Problem(GIFWriter.unsaved)
        }
        canvas = made
        handle = opened
        self.place = place
        self.width = width
        self.height = height
        self.look = look
        pattern = GIFPattern.levels(speckle: look.speckle)
    }

    deinit {
        busy.wait()
        dots.deallocate()
        meant.deallocate()
        shown.deallocate()
        marks.deallocate()
        packing.deallocate()
    }

    /// Adds the frame that is shown from `start`, in hundredths of a second from the beginning. `draw`
    /// paints the whole of it on a canvas the size of the GIF. Each frame lasts until the next starts.
    func add(at start: Int, _ draw: (CGContext) -> Void) throws {
        guard !done else { throw Problem(GIFWriter.unsaved) }
        draw(canvas)
        if colours == nil {
            common = GIFColours(choose(), speckle: look.speckle)
            colours = common
            try open()
            calm.common = probe(common!).error
        } else if look.fresh > 0 {
            var fit = probe(colours!)
            // The colours chosen at the start are gone back to as soon as they suit as well: a frame
            // that uses them is smaller for not having to carry its own. Fresh colours are only
            // taken up when they are a tenth better, so the two are not swapped to and fro.
            if colours !== common, fit.count > 0 {
                let old = probe(common!)
                if old.error <= fit.error * 1.03 + 0.5 {
                    colours = common
                    fit = old
                }
            }
            // When the picture has changed too much for the colours in use, fresh ones are chosen:
            // a small change has to be badly served to count, a large one less so. If the fresh
            // ones turn out to suit it little better, the picture is simply a hard one: the colours
            // in use stay, and are no longer expected to do better than this.
            // Choosing takes as long as several frames do, so for colours that have only gone a
            // little stale it is not done more than once in ten frames.
            let settled = colours === common ? calm.common : calm.later
            let enough = Double(max(64, width * height / 3200)) * 40
            since += 1
            if fit.count >= 4, Double(fit.count) * fit.error >= enough, fit.error > max(settled * look.fresh, settled + 4),
               since >= 10 || fit.error > settled * 1.5 + 4 {
                since = 0
                let chosen = GIFColours(choose(), speckle: look.speckle)
                let fresh = probe(chosen).error
                if fresh <= fit.error * 0.9 {
                    later = chosen
                    colours = chosen
                    calm.later = fresh
                } else if colours === common {
                    calm.common = fit.error
                } else {
                    calm.later = fit.error
                }
            }
        }
        guard let box = scan() else { return }
        // The frame is handed over to be packed and written, once the one before it is done.
        busy.wait()
        if let failure { throw failure }
        swap(&marks, &packing)
        let marks = packing, colours = colours!
        busy.enter()
        line.async { [self] in
            do {
                let frame = pack(box, marks, colours)
                try flush(until: start)
                waiting = frame
                began = start
            } catch {
                failure = error
            }
            busy.leave()
        }
        frames += 1
    }

    /// Adds a picture as the frame shown from `start`, stretched to the size of the GIF.
    func add(_ image: CGImage, at start: Int) throws {
        try add(at: start) { $0.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) }
    }

    /// Ends the GIF at `end`, in hundredths of a second from the beginning.
    func finish(at end: Int) throws {
        busy.wait()
        if let failure { throw failure }
        guard frames > 0, !done else { throw Problem(GIFWriter.unsaved) }
        try flush(until: end)
        try write([0x3B])
        done = true
        do { try handle.close() } catch { throw GIFWriter.problem(error) }
    }

    /// Gives up, leaving no file.
    func abandon() {
        busy.wait()
        done = true
        try? handle.close()
        try? FileManager.default.removeItem(at: place)
    }

    // MARK: Colours

    /// The colours that suit the frame in hand.
    private func choose() -> [UInt32] {
        let tally = GIFTally()
        tally.add(dots, count: width * height)
        return tally.choose()
    }

    /// The opening: the size of the picture, the colours every frame may use, and the instruction to
    /// loop for ever.
    private func open() throws {
        let common = common!.packed
        commonBits = GIFWriter.bits(for: common.count + 1)
        var bytes = Array("GIF89a".utf8) + GIFWriter.pair(width) + GIFWriter.pair(height)
        bytes += [UInt8(0xF0 | (commonBits - 1)), 0, 0]
        bytes += GIFWriter.table(common, bits: commonBits)
        bytes += [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [0x03, 0x01, 0x00, 0x00, 0x00]
        try write(bytes)
    }

    // MARK: A frame

    private struct Box {
        var left: Int, top: Int, wide: Int, tall: Int
    }

    /// How far a colour is from another, as the eye weighs it, times nine.
    @inline(__always) private static func apart(_ one: UInt32, _ two: UInt32) -> Int32 {
        let r = Int32((one >> 16) & 255) &- Int32((two >> 16) & 255), g = Int32((one >> 8) & 255) &- Int32((two >> 8) & 255)
        let b = Int32(one & 255) &- Int32(two & 255)
        return 3 &* r &* r &+ 4 &* g &* g &+ 2 &* b &* b
    }

    /// All ones when two colours are within `limit` of each other, nothing when not.
    @inline(__always) private static func within(_ one: UInt32, _ two: UInt32, _ limit: Int32) -> UInt32 {
        ~UInt32(bitPattern: (limit &- apart(one, two)) >> 31)
    }

    /// All ones when two numbers differ, nothing when they are the same.
    @inline(__always) private static func differ(_ one: UInt32, _ two: UInt32) -> UInt32 {
        let both = Int32(bitPattern: one ^ two)
        return UInt32(bitPattern: (both | (0 &- both)) >> 31)
    }

    /// Looks at one dot in every sixteen and says, of those that have changed, how many there are
    /// and how far on average they lie from the nearest of the colours in use.
    private func probe(_ colours: GIFColours) -> (count: Int, error: Double) {
        let limit = Int32((9 * look.tolerance * look.tolerance).rounded())
        var count = 0, error = 0
        for y in stride(from: 1, to: height, by: 4) {
            for at in stride(from: y * width + 1, to: (y + 1) * width, by: 4) {
                let now = dots[at] & 0xFF_FFFF, on = shown[at]
                guard now != meant[at], on > 0xFF_FFFF || (GIFWriter.apart(now, meant[at]) > limit && GIFWriter.apart(now, on) > limit) else { continue }
                let key = Int(((now >> 6) & 0x3F000) | ((now >> 4) & 0xFC0) | ((now >> 2) & 0x3F))
                var cell = colours.cells[key]
                if cell.pair == 0 { cell = colours.fill(key) }
                error += Int(GIFWriter.apart(now, colours.list[Int(cell.pair & 0xFF)]))
                count += 1
            }
        }
        return (count, count == 0 ? 0 : Double(error) / 9 / Double(count))
    }

    /// Works out the colour number of every dot that has to be written, leaving the rest see-through,
    /// and notes what is then on show. Gives the rectangle that takes in every dot written.
    private func scan() -> Box? {
        let colours = colours!
        let dots = dots, meant = meant, shown = shown, marks = marks, width = width
        let cells = colours.cells, packed = colours.list
        let limit = Int32((9 * look.tolerance * look.tolerance).rounded())
        var left = width, right = -1, top = -1, bottom = -1

        // All ones for the first frame, where every dot is written whatever it is.
        let all: UInt32 = frames == 0 ? 0xFFFF_FFFF : 0
        let through = UInt32(GIFWriter.through)
        pattern.withUnsafeBufferPointer { pattern in
            for y in 0..<height {
                let row = y &* width, line = (y & 31) << 5
                var from = UInt32(width), to: UInt32 = 0, any: UInt32 = 0
                // Whether the dot before this one was written, and if so its number and colour.
                var wrote: UInt32 = 0, last = through, before: UInt32 = 0
                // What the dot before this one looked like in the picture as it was drawn.
                var beside = dots[row] & 0xFF_FFFF
                for x in 0..<width {
                    let at = row &+ x
                    let now = dots[at] & 0xFF_FFFF, was = meant[at]
                    // Colours are mixed only where the picture is smooth. Where it has grain or
                    // detail the mixing would not be seen, and it packs badly.
                    let smooth = GIFWriter.within(now, beside, GIFWriter.even)
                    beside = now
                    var mark = through, write: UInt32 = 0
                    if now != was {
                        // Every answer below is all ones for yes and nothing for no, and is used
                        // to pick between two values rather than to choose a path. With grain the
                        // path cannot be guessed ahead, and a wrong guess costs more than the sums.
                        // Only the colour of the dot before is carried from one dot to the next,
                        // so that the sums for neighbouring dots can run side by side.
                        let on = shown[at]
                        let key = Int(((now >> 6) & 0x3F000) | ((now >> 4) & 0xFC0) | ((now >> 2) & 0x3F))
                        var cell = cells[key]
                        if cell.pair == 0 { cell = colours.fill(key) }
                        let along = Float((now >> 16) & 255) * cell.red + Float((now >> 8) & 255) * cell.green + Float(now & 255) * cell.blue + cell.base
                        let second = along > (smooth != 0 ? pattern[line | (x & 31)] : 32) ? 8 : 0
                        let own = (cell.pair >> UInt32(second)) & 0xFF
                        // A dot is left alone while it is close to what it was meant to be when it
                        // was written, or to what is on show.
                        let moved = ~GIFWriter.within(now, was, limit) & ~GIFWriter.within(now, on, limit)
                        // Where the picture has grain or detail, a dot close enough to the colour of
                        // the dot before takes that colour: a run of one colour packs far smaller
                        // than grain does. Where it is smooth that would show as bands.
                        let run = GIFWriter.within(now, before, limit) & wrote & ~smooth
                        let colour = (before & run) | (packed[Int(own)] & ~run)
                        let pick = (last & run) | (own & ~run)
                        write = all | (moved & GIFWriter.differ(colour, on))
                        mark = (pick & write) | (through & ~write)
                        shown[at] = (colour & write) | (on & ~write)
                        meant[at] = (now & write) | (was & ~write)
                        before = colour
                        last = pick
                        from = min(from, UInt32(truncatingIfNeeded: x) | ~write)
                        to = max(to, UInt32(truncatingIfNeeded: x) & write)
                        any |= write
                    }
                    wrote = write
                    marks[at] = UInt8(truncatingIfNeeded: mark)
                }
                if any != 0 {
                    left = min(left, Int(from))
                    right = max(right, Int(to))
                    if top < 0 { top = y }
                    bottom = y
                }
            }
        }
        return right < 0 ? nil : Box(left: left, top: top, wide: right - left + 1, tall: bottom - top + 1)
    }

    /// A frame as it goes in the file, with its time still to be filled in.
    private func pack(_ box: Box, _ marks: UnsafeMutablePointer<UInt8>, _ colours: GIFColours) -> [UInt8] {
        var used = [Int](repeating: 0, count: 256)
        used.withUnsafeMutableBufferPointer { used in
            for y in box.top..<box.top + box.tall {
                let line = marks + y * width + box.left
                for x in 0..<box.wide { used[Int(line[x])] &+= 1 }
            }
        }
        let clear = used[255] > 0
        let own = used[0..<255].reduce(0) { $0 + ($1 > 0 ? 1 : 0) } + (clear ? 1 : 0)
        let ownBits = GIFWriter.bits(for: own)

        /// With the colours every frame may use.
        func shared() -> [UInt8] {
            var names = [UInt8](0...255)
            names[255] = UInt8(colours.packed.count)
            return frame(box, marks, names: names, clear: clear ? colours.packed.count : nil, table: [], bits: commonBits)
        }
        /// With only the colours this frame uses, carried in the frame.
        func compact() -> [UInt8] {
            var names = [UInt8](repeating: 0, count: 256), table: [UInt32] = []
            for index in 0..<255 where used[index] > 0 {
                names[index] = UInt8(table.count)
                table.append(colours.packed[index])
            }
            names[255] = UInt8(table.count)
            return frame(box, marks, names: names, clear: clear ? table.count : nil, table: table, bits: ownBits)
        }

        guard colours === common else { return compact() }
        // A small change in a few colours packs smaller with a short list of its own, since each
        // number then takes fewer bits. Whether it does is settled by trying both.
        if ownBits < commonBits, box.wide * box.tall <= 65536 {
            let one = shared(), two = compact()
            return two.count < one.count ? two : one
        }
        return shared()
    }

    private func frame(_ box: Box, _ marks: UnsafeMutablePointer<UInt8>, names: [UInt8], clear: Int?, table: [UInt32], bits: Int) -> [UInt8] {
        // How it is shown: left in place when the next frame comes, with one colour see-through.
        var bytes: [UInt8] = [0x21, 0xF9, 0x04, clear == nil ? 0x04 : 0x05, 0, 0, UInt8(clear ?? 0), 0x00]
        bytes += [0x2C] + GIFWriter.pair(box.left) + GIFWriter.pair(box.top) + GIFWriter.pair(box.wide) + GIFWriter.pair(box.tall)
        bytes.append(table.isEmpty ? 0x00 : UInt8(0x80 | (bits - 1)))
        if !table.isEmpty { bytes += GIFWriter.table(table, bits: bits) }
        let packed = names.withUnsafeBufferPointer {
            packer.pack(marks + box.top * width + box.left, across: width, wide: box.wide, tall: box.tall, names: $0.baseAddress!, bits: max(bits, 2))
        }
        bytes.append(contentsOf: packed)
        return bytes
    }

    /// Writes the frame that was held back, now that it is known to be shown until `time`.
    private func flush(until time: Int) throws {
        guard !waiting.isEmpty else { return }
        var length = max(time - began, 0)
        waiting[4] = UInt8(min(length, 65535) & 0xFF)
        waiting[5] = UInt8(min(length, 65535) >> 8)
        try write(waiting)
        waiting = []
        // A frame can be shown for eleven minutes at most. Longer than that is made up with frames
        // that change nothing: a single see-through dot.
        length -= 65535
        while length > 0 {
            let part = min(length, 65535)
            try write([0x21, 0xF9, 0x04, 0x05] + GIFWriter.pair(part) + [0x00, 0x00, 0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 0, 0x02, 0x02, 0x44, 0x01, 0x00])
            length -= part
        }
    }

    private func write(_ bytes: [UInt8]) throws {
        do { try handle.write(contentsOf: Data(bytes)) } catch { throw GIFWriter.problem(error) }
    }

    private static func problem(_ error: Error) -> Problem {
        let full = (error as NSError).domain == NSCocoaErrorDomain && (error as NSError).code == NSFileWriteOutOfSpaceError
        return Problem(full ? "There is not enough room on the disk." : unsaved)
    }

    /// A number as GIF stores it: two bytes, the small end first.
    private static func pair(_ number: Int) -> [UInt8] {
        [UInt8(number & 0xFF), UInt8((number >> 8) & 0xFF)]
    }

    /// How many bits it takes to number `count` colours.
    private static func bits(for count: Int) -> Int {
        var bits = 1
        while 1 << bits < count { bits += 1 }
        return bits
    }

    /// A list of colours as GIF stores it, filled out to the length its bits allow.
    private static func table(_ colours: [UInt32], bits: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 3 << bits)
        for (index, colour) in colours.enumerated() {
            bytes[index * 3] = UInt8((colour >> 16) & 255)
            bytes[index * 3 + 1] = UInt8((colour >> 8) & 255)
            bytes[index * 3 + 2] = UInt8(colour & 255)
        }
        return bytes
    }
}

/// Packs a frame's colour numbers the way GIF does (LZW). A run of numbers that has been seen before
/// is written as one code, in as few bits as the count of runs so far allows; the list of runs is
/// started afresh each time it fills.
final class GIFPacker {
    /// For each run (the code of all but its last number, and that number) the run's own code, or 0
    /// while it has none. Looking a run up is a single step, which matters most on grainy pictures,
    /// where nearly every run is new.
    private let known = UnsafeMutablePointer<UInt16>.allocate(capacity: 4096 * 256)
    /// Which runs have codes, so that only those are wiped when the list is started afresh.
    private let places = UnsafeMutablePointer<UInt32>.allocate(capacity: 4096)
    /// The codes strung together, and then the same cut into the counted pieces GIF keeps them in.
    private let strung: UnsafeMutablePointer<UInt8>, out: UnsafeMutablePointer<UInt8>

    /// `room` is the most dots a frame can have.
    init(room: Int) {
        // Each dot is one code of twelve bits at the very worst, and a piece holds 255 bytes.
        strung = .allocate(capacity: room * 2 + 64)
        out = .allocate(capacity: room * 2 + 64)
        known.initialize(repeating: 0, count: 4096 * 256)
    }

    deinit {
        known.deallocate()
        places.deallocate()
        strung.deallocate()
        out.deallocate()
    }

    /// Packs a rectangle of `marks`, each line `across` after the last, after turning every mark into
    /// the number `names` gives it. `bits` is how many bits number the colours, from 2 to 8. What
    /// comes back is good until the next call.
    func pack(_ marks: UnsafePointer<UInt8>, across: Int, wide: Int, tall: Int, names: UnsafePointer<UInt8>, bits: Int) -> UnsafeBufferPointer<UInt8> {
        let known = known, places = places, strung = UnsafeMutableRawPointer(strung)
        let clear = 1 << bits, end = clear + 1
        var next = end + 1, size = bits + 1, placed = 0
        var string = Bits(to: strung)
        string.put(clear, size)
        var prefix = Int(names[Int(marks[0])])
        for y in 0..<tall {
            let line = marks + y * across
            for x in (y == 0 ? 1 : 0)..<wide {
                let number = Int(names[Int(line[x])])
                let run = prefix &<< 8 | number
                let code = Int(known[run])
                if code != 0 {
                    prefix = code
                    continue
                }
                // A run not seen before: write the code of all but its last number, and give the
                // run the next code.
                string.put(prefix, size)
                if next < 4096 {
                    known[run] = UInt16(truncatingIfNeeded: next)
                    places[placed] = UInt32(truncatingIfNeeded: run)
                    placed &+= 1
                    // The reader learns of each run one code later than this does, so the codes
                    // grow a bit wider just as this one stops fitting.
                    if next == 1 &<< size { size &+= 1 }
                    next &+= 1
                } else {
                    string.put(clear, size)
                    for index in 0..<placed { known[Int(places[index])] = 0 }
                    placed = 0
                    next = end + 1
                    size = bits + 1
                }
                prefix = number
            }
        }
        for index in 0..<placed { known[Int(places[index])] = 0 }
        string.put(prefix, size)
        // The reader counts one more run after the last code, which can be the one that makes its
        // codes a bit wider, and it reads the end mark at that width.
        if next < 4096, next == 1 << size { size += 1 }
        string.put(end, size)
        let at = string.close()

        // How many bits number the colours, then the codes in pieces of up to 255 bytes, each with
        // its length before it, then an empty piece.
        out[0] = UInt8(bits)
        var to = 1, from = 0
        while from < at {
            let length = min(255, at - from)
            out[to] = UInt8(length)
            (out + to + 1).update(from: strung.assumingMemoryBound(to: UInt8.self) + from, count: length)
            to += length + 1
            from += length
        }
        out[to] = 0
        return UnsafeBufferPointer(start: out, count: to + 1)
    }

    /// Strings codes of any width together, the low bits of each first.
    private struct Bits {
        let to: UnsafeMutableRawPointer
        var at = 0, hold: UInt64 = 0, held = 0

        init(to: UnsafeMutableRawPointer) { self.to = to }

        @inline(__always) mutating func put(_ code: Int, _ size: Int) {
            hold |= UInt64(truncatingIfNeeded: code) &<< UInt64(truncatingIfNeeded: held)
            held &+= size
            if held >= 32 {
                to.storeBytes(of: UInt32(truncatingIfNeeded: hold).littleEndian, toByteOffset: at, as: UInt32.self)
                at &+= 4
                hold &>>= 32
                held &-= 32
            }
        }

        /// Writes what is left and says how many bytes there are.
        mutating func close() -> Int {
            while held > 0 {
                to.storeBytes(of: UInt8(truncatingIfNeeded: hold), toByteOffset: at, as: UInt8.self)
                at += 1
                hold >>= 8
                held -= 8
            }
            return at
        }
    }
}

/// One small box of all the colours there are (64 to a side): the two colours of the set that stand
/// for the colours in it, and the sum that says which of the two a colour gets. Red, green and blue
/// times their parts here, plus `base`, is how far the colour lies from the first towards the
/// second, in 64ths; the dot gets the second when that is more than the pattern's level for it.
/// Where the two are not to be mixed the sum is made so steep that the nearer always wins.
struct GIFCell {
    /// The first colour's number, then the second's, then `known`. 0 until it is worked out.
    var pair: UInt32 = 0
    var red: Float = 0, green: Float = 0, blue: Float = 0, base: Float = 0

    static let known: UInt32 = 0x1_0000
}

/// A set of up to 255 colours, and the quick way from any colour to the one or two of the set that
/// stand for it.
final class GIFColours {
    /// Each colour as 0xRRGGBB, and the same where the busiest loops can reach it quickest.
    let packed: [UInt32]
    let list = UnsafeMutablePointer<UInt32>.allocate(capacity: 256)
    let cells = UnsafeMutablePointer<GIFCell>.allocate(capacity: 64 * 64 * 64)
    private let red: [Float], green: [Float], blue: [Float]
    /// For each colour, the others from nearest to furthest, and how far each is.
    private let near: [UInt8], gap: [Float]
    private let speckle: Float
    /// The colour the last box worked out was nearest to, where the search for the next one starts.
    private var guess = 0
    /// Colours are mixed only when no single colour is this close, and only with one this near:
    /// 2 and 32 out of 255. A mix of colours far apart is speckle, not a blend.
    private static let close: Float = 9 * 2 * 2, reach: Float = 9 * 32 * 32

    init(_ colours: [UInt32], speckle: Double) {
        packed = colours
        self.speckle = Float(speckle)
        red = colours.map { Float(($0 >> 16) & 255) }
        green = colours.map { Float(($0 >> 8) & 255) }
        blue = colours.map { Float($0 & 255) }
        (near, gap) = GIFColours.neighbours(red, green, blue)
        cells.initialize(repeating: GIFCell(), count: 64 * 64 * 64)
        list.initialize(repeating: 0, count: 256)
        for (index, colour) in colours.enumerated() { list[index] = colour }
    }

    deinit {
        list.deallocate()
        cells.deallocate()
    }

    /// How far apart two colours look, squared. The eye tells greens apart best and blues worst.
    @inline(__always) static func apart(_ r: Float, _ g: Float, _ b: Float) -> Float {
        3 * r * r + 4 * g * g + 2 * b * b
    }

    /// How many of a colour's neighbours are listed.
    static let listed = 24

    /// For each colour, its nearest neighbours in order, with how far each is: `listed` of them, or
    /// all the others if there are fewer.
    static func neighbours(_ red: [Float], _ green: [Float], _ blue: [Float]) -> (near: [UInt8], gap: [Float]) {
        let count = red.count, each = min(listed, count - 1)
        guard count > 1 else { return ([], []) }
        var near = [UInt8](repeating: 0, count: count * each), gap = [Float](repeating: .infinity, count: count * each)
        near.withUnsafeMutableBufferPointer { near in
            gap.withUnsafeMutableBufferPointer { gap in
                for one in 0..<count {
                    let row = one * each
                    for two in 0..<count where two != one {
                        let far = apart(red[two] - red[one], green[two] - green[one], blue[two] - blue[one])
                        guard far < gap[row + each - 1] else { continue }
                        // It belongs on the list: the further ones move down to make room.
                        var place = each - 1
                        while place > 0, gap[row + place - 1] > far {
                            gap[row + place] = gap[row + place - 1]
                            near[row + place] = near[row + place - 1]
                            place -= 1
                        }
                        gap[row + place] = far
                        near[row + place] = UInt8(two)
                    }
                }
            }
        }
        return (near, gap)
    }

    /// The colour of the set nearest to a colour, starting the search from one that is likely to be
    /// close. Colours further from that one than twice as far as it is from the colour sought cannot
    /// be nearer, so the search stops when it reaches them. If the list of that one's neighbours
    /// runs out first, every colour is tried.
    static func nearest(
        _ r: Float, _ g: Float, _ b: Float, from guess: Int, _ red: UnsafePointer<Float>, _ green: UnsafePointer<Float>,
        _ blue: UnsafePointer<Float>, count: Int, near: UnsafePointer<UInt8>, gap: UnsafePointer<Float>
    ) -> Int {
        var best = guess
        var least = apart(r - red[guess], g - green[guess], b - blue[guess])
        let reach = 4 * least, each = min(listed, count - 1), row = guess * each
        for index in 0..<each {
            if gap[row + index] >= reach { return best }
            let other = Int(near[row + index])
            let far = apart(r - red[other], g - green[other], b - blue[other])
            if far < least {
                least = far
                best = other
            }
        }
        guard each < count - 1 else { return best }
        for other in 0..<count {
            let far = apart(r - red[other], g - green[other], b - blue[other])
            if far < least {
                least = far
                best = other
            }
        }
        return best
    }

    /// Works out a box of colours the first time a colour in it is met.
    func fill(_ key: Int) -> GIFCell {
        let count = packed.count
        var cell = GIFCell(pair: GIFCell.known)
        guard count > 1 else {
            cells[key] = cell
            return cell
        }
        // The middle of the box.
        let r = Float((key >> 12) & 63) * 4 + 1.5, g = Float((key >> 6) & 63) * 4 + 1.5, b = Float(key & 63) * 4 + 1.5
        func far(_ index: Int) -> Float {
            GIFColours.apart(r - red[index], g - green[index], b - blue[index])
        }
        let one = GIFColours.nearest(r, g, b, from: guess, red, green, blue, count: count, near: near, gap: gap), least = far(one)
        guess = one

        // The second colour: the one that, mixed with the first, comes closest to the colour wanted,
        // counting the speckle of the mix against it. Failing that, the next nearest.
        let each = min(GIFColours.listed, count - 1), row = one * each
        let er = r - red[one], eg = g - green[one], eb = b - blue[one]
        var two = Int(near[row]), next = Float.infinity, cost = least, mixed = false
        for index in 0..<each {
            let other = Int(near[row + index]), away = far(other)
            if !mixed, away < next {
                next = away
                two = other
            }
            let length = gap[row + index]
            guard speckle > 0, least > GIFColours.close, length <= GIFColours.reach else { continue }
            let dot = 3 * er * (red[other] - red[one]) + 4 * eg * (green[other] - green[one]) + 2 * eb * (blue[other] - blue[one])
            guard dot > 0 else { continue }
            let share = min(dot / length, 1)
            let worth = least - 2 * share * dot + share * share * length + speckle * share * (1 - share) * length
            if worth < cost {
                cost = worth
                two = other
                mixed = true
            }
        }
        let length = GIFColours.apart(red[two] - red[one], green[two] - green[one], blue[two] - blue[one])
        if length > 0 {
            let steep: Float = mixed ? 1 : 4096
            cell.red = steep * 64 * 3 * (red[two] - red[one]) / length
            cell.green = steep * 64 * 4 * (green[two] - green[one]) / length
            cell.blue = steep * 64 * 2 * (blue[two] - blue[one]) / length
            cell.base = -(red[one] * cell.red + green[one] * cell.green + blue[one] * cell.blue) - (mixed ? 0 : 32 * 4095)
        }
        cell.pair = UInt32(one) | UInt32(two) << 8 | GIFCell.known
        cells[key] = cell
        return cell
    }
}

/// The pattern that decides, dot by dot, which of two colours a mix shows. It is the same in every
/// frame, so a mix stays put instead of shimmering, and its dots are scattered evenly, with no
/// clumps or rows to catch the eye.
enum GIFPattern {
    static let side = 32

    /// For each dot of the pattern, how far towards the second colour (in 64ths) a colour must lie
    /// before that dot shows the second. Mixes too thin to be worth their speckle are left out.
    static func levels(speckle: Double) -> [Float] {
        let edge = Float(64 * speckle / (1 + speckle))
        return order.map { min(max((Float($0) + 0.5) * 64 / Float(side * side), edge), 64 - edge) }
    }

    /// The order in which the dots of the pattern come on, each new one in the emptiest place left
    /// (Ulichney's void and cluster).
    static let order: [Int] = {
        let count = side * side
        // How much a dot crowds each other dot, wrapping round the edges.
        var spread = [Float](repeating: 0, count: count)
        for y in 0..<side {
            for x in 0..<side {
                let dx = Float(min(x, side - x)), dy = Float(min(y, side - y))
                spread[y * side + x] = exp(-(dx * dx + dy * dy) / 4.5)
            }
        }
        var crowd = [Float](repeating: 0, count: count), on = [Bool](repeating: false, count: count)
        func turn(_ dot: Int, _ lit: Bool) {
            on[dot] = lit
            let x = dot % side, y = dot / side
            for other in 0..<count {
                let shift = ((other / side - y + side) % side) * side + (other % side - x + side) % side
                crowd[other] += lit ? spread[shift] : -spread[shift]
            }
        }
        /// The most crowded dot that is on, or the least crowded that is off.
        func find(lit: Bool) -> Int {
            var best = -1
            for dot in 0..<count where on[dot] == lit {
                if best < 0 || (lit ? crowd[dot] > crowd[best] : crowd[dot] < crowd[best]) { best = dot }
            }
            return best
        }

        // A tenth of the dots to begin with, moved about until they are evenly spread.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        let some = count / 10
        var lit = 0
        while lit < some {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            let dot = Int(seed % UInt64(count))
            if !on[dot] {
                turn(dot, true)
                lit += 1
            }
        }
        while true {
            let tight = find(lit: true)
            turn(tight, false)
            let empty = find(lit: false)
            turn(empty, true)
            if empty == tight { break }
        }

        var order = [Int](repeating: 0, count: count)
        let begun = on, crowded = crowd
        // Those first dots are ranked by taking away the most crowded each time.
        for rank in stride(from: some - 1, through: 0, by: -1) {
            let tight = find(lit: true)
            turn(tight, false)
            order[tight] = rank
        }
        on = begun
        crowd = crowded
        // The rest come on one at a time, each in the emptiest place.
        for rank in some..<count {
            let empty = find(lit: false)
            turn(empty, true)
            order[empty] = rank
        }
        return order
    }()
}

/// A count of the colours in one or more pictures, from which a set that suits them is chosen.
final class GIFTally {
    private static let boxes = 64 * 64 * 64
    /// For each small box of colours, how many dots fell in it, and the sum of how far into the box
    /// each lay, for red, green and blue.
    private let counts = UnsafeMutablePointer<UInt32>.allocate(capacity: boxes * 4)
    /// For each box, the colour most likely to be the commonest in it, and by how many dots it leads
    /// the rest (a running vote: a dot of that colour adds one, any other takes one away, and at
    /// nought the next colour takes its place).
    private let lead = UnsafeMutablePointer<UInt32>.allocate(capacity: boxes * 2)
    /// The colours themselves, for as long as there are few enough to use just as they are.
    private var exact: [UInt32] = [], seen = Set<UInt32>(), few = true

    init() {
        counts.initialize(repeating: 0, count: GIFTally.boxes * 4)
        lead.initialize(repeating: 0, count: GIFTally.boxes * 2)
    }

    deinit {
        counts.deallocate()
        lead.deallocate()
    }

    /// Counts `count` dots, each 0xRRGGBB.
    func add(_ dots: UnsafePointer<UInt32>, count: Int) {
        var last: UInt32 = 0xFFFF_FFFF
        for index in 0..<count {
            let colour = dots[index] & 0xFF_FFFF
            let box = Int(((colour >> 6) & 0x3F000) | ((colour >> 4) & 0xFC0) | ((colour >> 2) & 0x3F)) * 4
            if lead[box / 2] == colour {
                lead[box / 2 + 1] += 1
            } else if lead[box / 2 + 1] == 0 {
                lead[box / 2] = colour
                lead[box / 2 + 1] = 1
            } else {
                lead[box / 2 + 1] -= 1
            }
            counts[box] += 1
            counts[box + 1] += (colour >> 16) & 3
            counts[box + 2] += (colour >> 8) & 3
            counts[box + 3] += colour & 3
            if few, colour != last {
                last = colour
                if seen.insert(colour).inserted {
                    exact.append(colour)
                    few = exact.count <= 255
                }
            }
        }
    }

    /// Chooses up to `most` colours. A colour that fills a good part of the picture by itself, as
    /// the plain parts of a screen do, is kept exactly as it is. For the rest, the boxes of colour
    /// are split, each time where it most reduces how far colours lie from the middle of their group
    /// (a median cut that goes by spread), and then each chosen colour is moved to the middle of the
    /// colours nearest it, `rounds` times over (k-means).
    func choose(most: Int = 255, rounds: Int = 3) -> [UInt32] {
        let most = min(max(most, 2), 255)
        if few, exact.count <= most { return exact.isEmpty ? [0] : exact }

        // The colours to keep exactly: those that are nine tenths of their box and have at least a
        // four hundredth of all the dots, the most common first, and no more than a quarter of the
        // set.
        var all = 0
        for box in 0..<GIFTally.boxes { all += Int(counts[box * 4]) }
        var plain: [(count: UInt32, box: Int)] = []
        for box in 0..<GIFTally.boxes where Int(counts[box * 4]) * 400 >= max(all, 1) && lead[box * 2 + 1] * 10 >= counts[box * 4] * 8 {
            plain.append((counts[box * 4], box))
        }
        plain.sort { $0.count > $1.count }
        plain = Array(plain.prefix(most / 4))
        let kept = Set(plain.map(\.box)), fixed = plain.count
        var middles: (red: [Float], green: [Float], blue: [Float]) = (
            plain.map { Float((lead[$0.box * 2] >> 16) & 255) }, plain.map { Float((lead[$0.box * 2] >> 8) & 255) },
            plain.map { Float(lead[$0.box * 2] & 255) }
        )

        // The other boxes that have anything in them, each as the average of its dots.
        var red: [Float] = [], green: [Float] = [], blue: [Float] = [], weight: [Float] = []
        for box in 0..<GIFTally.boxes where counts[box * 4] > 0 && !kept.contains(box) {
            let count = Float(counts[box * 4])
            red.append(Float((box >> 12) & 63) * 4 + Float(counts[box * 4 + 1]) / count)
            green.append(Float((box >> 6) & 63) * 4 + Float(counts[box * 4 + 2]) / count)
            blue.append(Float(box & 63) * 4 + Float(counts[box * 4 + 3]) / count)
            weight.append(count)
        }
        let count = red.count, room = most - fixed
        var group = [Int](repeating: 0, count: count)
        if count <= room {
            middles.red += red
            middles.green += green
            middles.blue += blue
        } else {
            // Groups are stretches of `order`. Each knows the best place to cut it in two, the
            // colour to cut along and the level to cut at, and how much closer that brings its
            // colours to the middles of their groups.
            struct Group {
                var from: Int, to: Int, gain: Float = 0, along = 0, level = 0
            }
            var order = Array(0..<count)
            let parts = [red, green, blue], scales: [Float] = [3, 4, 2]
            // The weight and the sum at each of the 256 levels of the colour a group is cut along.
            var heap = [Float](repeating: 0, count: 256), lift = [Float](repeating: 0, count: 256)
            func weigh(_ group: inout Group) {
                group.gain = 0
                guard group.to - group.from > 1 else { return }
                var total: Float = 0, sums = (Float(0), Float(0), Float(0)), squares = (Float(0), Float(0), Float(0))
                for index in group.from..<group.to {
                    let entry = order[index], w = weight[entry], r = red[entry], g = green[entry], b = blue[entry]
                    total += w
                    sums.0 += w * r; sums.1 += w * g; sums.2 += w * b
                    squares.0 += w * r * r; squares.1 += w * g * g; squares.2 += w * b * b
                }
                let spread = [3 * (squares.0 - sums.0 * sums.0 / total), 4 * (squares.1 - sums.1 * sums.1 / total), 2 * (squares.2 - sums.2 * sums.2 / total)]
                let along = spread[0] >= spread[1] && spread[0] >= spread[2] ? 0 : spread[1] >= spread[2] ? 1 : 2
                let sum = [sums.0, sums.1, sums.2][along]
                for level in 0..<256 {
                    heap[level] = 0
                    lift[level] = 0
                }
                parts[along].withUnsafeBufferPointer { values in
                    for index in group.from..<group.to {
                        let entry = order[index], level = min(Int(values[entry]), 255)
                        heap[level] += weight[entry]
                        lift[level] += weight[entry] * values[entry]
                    }
                }
                var below: Float = 0, lower: Float = 0
                for level in 0..<255 where heap[level] > 0 {
                    below += heap[level]
                    lower += lift[level]
                    let above = total - below
                    guard above > 0 else { break }
                    let step = lower / below - (sum - lower) / above
                    let gain = scales[along] * below * above / total * step * step
                    if gain > group.gain {
                        group.gain = gain
                        group.along = along
                        group.level = level
                    }
                }
            }
            var groups = [Group(from: 0, to: count)]
            weigh(&groups[0])
            while groups.count < room {
                guard let widest = groups.indices.max(by: { groups[$0].gain < groups[$1].gain }), groups[widest].gain > 0 else { break }
                // The colours at or below the level go to the front of the stretch.
                let values = parts[groups[widest].along], level = groups[widest].level
                var low = groups[widest].from, high = groups[widest].to - 1
                while low <= high {
                    if min(Int(values[order[low]]), 255) <= level {
                        low += 1
                    } else {
                        order.swapAt(low, high)
                        high -= 1
                    }
                }
                var upper = Group(from: low, to: groups[widest].to)
                groups[widest].to = low
                weigh(&groups[widest])
                weigh(&upper)
                groups.append(upper)
            }
            for (number, each) in groups.enumerated() {
                var total: Float = 0, sums = (Float(0), Float(0), Float(0))
                for index in each.from..<each.to {
                    let entry = order[index], w = weight[entry]
                    group[entry] = fixed + number
                    total += w
                    sums.0 += w * red[entry]; sums.1 += w * green[entry]; sums.2 += w * blue[entry]
                }
                middles.red.append(sums.0 / total); middles.green.append(sums.1 / total); middles.blue.append(sums.2 / total)
            }

            for _ in 0..<rounds {
                let size = middles.red.count
                let (near, gap) = GIFColours.neighbours(middles.red, middles.green, middles.blue)
                var totals = [Float](repeating: 0, count: size * 4)
                for entry in 0..<count {
                    let home = GIFColours.nearest(
                        red[entry], green[entry], blue[entry], from: group[entry], middles.red, middles.green, middles.blue,
                        count: size, near: near, gap: gap
                    )
                    group[entry] = home
                    let w = weight[entry]
                    totals[home * 4] += w
                    totals[home * 4 + 1] += w * red[entry]
                    totals[home * 4 + 2] += w * green[entry]
                    totals[home * 4 + 3] += w * blue[entry]
                }
                for index in fixed..<size where totals[index * 4] > 0 {
                    middles.red[index] = totals[index * 4 + 1] / totals[index * 4]
                    middles.green[index] = totals[index * 4 + 2] / totals[index * 4]
                    middles.blue[index] = totals[index * 4 + 3] / totals[index * 4]
                }
            }
        }

        var chosen: [UInt32] = [], taken = Set<UInt32>()
        for index in middles.red.indices {
            let part = { (value: Float) in UInt32(min(max(value.rounded(), 0), 255)) }
            let colour = part(middles.red[index]) << 16 | part(middles.green[index]) << 8 | part(middles.blue[index])
            if taken.insert(colour).inserted { chosen.append(colour) }
        }
        return chosen
    }
}
