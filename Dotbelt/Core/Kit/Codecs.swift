import Accelerate
import CoreGraphics
import Foundation
import ImageIO

/// The two encoders macOS does not have: LAME, which writes MP3, and libwebp, which writes WebP. Their
/// sources are in `Vendor`, unchanged, and are built as two libraries that sit inside the app and are
/// loaded the first time one is needed. They are kept apart from the app's own code on purpose: LAME's
/// licence asks that anyone can swap in their own build of it. Without them everything else still
/// works; those two kinds are simply not offered.
enum Codecs {
    /// More folders to look in, for programs that are not the app. The checks name the folder they
    /// built the libraries into. Set it before anything asks for a library.
    static var folders: [URL] = []

    private static let lock = NSLock()
    private static var opened: [String: UnsafeMutableRawPointer?] = [:]

    /// The library of that name ("webp", "mp3lame"), opened once. Nil when it is not there.
    static func library(_ name: String) -> UnsafeMutableRawPointer? {
        lock.lock()
        defer { lock.unlock() }
        if let known = opened[name] { return known }
        var places = folders
        if let inside = Bundle.main.privateFrameworksURL { places.append(inside) }
        var found: UnsafeMutableRawPointer?
        for folder in places {
            let path = folder.appendingPathComponent("lib\(name).dylib").path
            if FileManager.default.fileExists(atPath: path), let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) {
                found = handle
                break
            }
        }
        opened[name] = found
        return found
    }

    /// One of a library's functions, by its name there.
    static func function<Call>(_ library: UnsafeMutableRawPointer, _ name: String, as kind: Call.Type) -> Call? {
        dlsym(library, name).map { unsafeBitCast($0, to: kind) }
    }
}

/// Writing WebP pictures, with libwebp.
enum WebP {
    private typealias Encode = @convention(c) (
        UnsafePointer<UInt8>?, Int32, Int32, Int32, Float, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?
    ) -> Int
    private typealias Exact = @convention(c) (
        UnsafePointer<UInt8>?, Int32, Int32, Int32, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?
    ) -> Int
    private typealias Free = @convention(c) (UnsafeMutableRawPointer?) -> Void

    private static let calls: (encode: Encode, exact: Exact, free: Free)? = {
        guard let library = Codecs.library("webp"),
              let encode = Codecs.function(library, "WebPEncodeRGBA", as: Encode.self),
              let exact = Codecs.function(library, "WebPEncodeLosslessRGBA", as: Exact.self),
              let free = Codecs.function(library, "WebPFree", as: Free.self)
        else { return nil }
        return (encode, exact, free)
    }()

    /// Whether this copy of Dotbelt can write WebP.
    static var available: Bool { calls != nil }

    /// The most pixels a WebP picture can have on a side.
    static let limit = 16383

    /// A picture as the bytes of a WebP file. `quality` is from 0 to 1; `lossless` keeps every pixel
    /// exactly instead, and makes a larger file. Parts that can be seen through stay so. `details`
    /// are the camera's (the date, the lens, the place and the rest), and go into the file too.
    /// Colours wider than an everyday screen's, such as an iPhone photo's, are kept, with the note
    /// that says what they are.
    static func data(_ image: CGImage, quality: Double, lossless: Bool = false, details: CGImageMetadata? = nil) throws -> Data {
        guard let calls else { throw Problem("This copy of \(Look.name) cannot save WebP.") }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { throw Problem("The picture could not be saved.") }
        guard width <= limit, height <= limit else {
            throw Problem("A WebP picture can be at most 16,383 pixels on a side, and this one is \(width) × \(height).")
        }
        let colours = colours(of: image)
        guard let canvas = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colours.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let pixels = canvas.data else { throw Problem("This picture is too large to work on.") }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // A canvas keeps each colour already dimmed by how solid it is; WebP wants it undimmed.
        var buffer = vImage_Buffer(data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
        vImageUnpremultiplyData_RGBA8888(&buffer, &buffer, vImage_Flags(kvImageNoFlags))

        var made: UnsafeMutablePointer<UInt8>?
        let from = pixels.assumingMemoryBound(to: UInt8.self)
        let count = lossless
            ? calls.exact(from, Int32(width), Int32(height), Int32(width * 4), &made)
            : calls.encode(from, Int32(width), Int32(height), Int32(width * 4), Float(min(max(quality, 0), 1) * 100), &made)
        defer { calls.free(made) }
        guard count > 0, let made else { throw Problem("The picture could not be saved as WebP.") }
        let coded = Data(bytes: made, count: count)

        let notes = details.flatMap { saysSomething($0) ? pieces(of: $0, width: width, height: height) : nil }
        guard colours.profile != nil || notes?.exif != nil || notes?.xmp != nil else { return coded }
        return wrap(coded, width: width, height: height, profile: colours.profile, exif: notes?.exif, xmp: notes?.xmp) ?? coded
    }

    static func save(_ image: CGImage, to url: URL, quality: Double, lossless: Bool = false, details: CGImageMetadata? = nil) throws {
        do {
            try data(image, quality: quality, lossless: lossless, details: details).write(to: url)
        } catch let problem as Problem {
            throw problem
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw Problem("The picture could not be saved.")
        }
    }

    /// The colours to draw the picture in: its own when they are a wider kind that eight bits can
    /// hold (Display P3, Adobe RGB), whose description then goes into the file; otherwise an everyday
    /// screen's (sRGB), which needs none.
    private static func colours(of image: CGImage) -> (space: CGColorSpace, profile: Data?) {
        let plain = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let own = image.colorSpace, own.model == .rgb, own.name != CGColorSpace.sRGB, own.supportsOutput,
              !CGColorSpaceUsesExtendedRange(own), !CGColorSpaceUsesITUR_2100TF(own),
              (own.name as String?)?.contains("Linear") != true, let profile = own.copyICCData() as Data?, !profile.isEmpty,
              profile != plain.copyICCData() as Data?
        else { return (plain, nil) }
        return (own, profile)
    }

    /// Details that only describe the file itself: its size, which way up it is, how it is stored.
    private static let bookkeeping: Set<String> = [
        "tiff:Orientation", "tiff:XResolution", "tiff:YResolution", "tiff:ResolutionUnit", "exif:ColorSpace", "exif:PixelXDimension",
        "exif:PixelYDimension", "exif:ExifVersion", "exif:FlashPixVersion", "exif:ComponentsConfiguration",
    ]

    /// Whether a picture's details hold anything a camera or a person put there. A WebP made here is
    /// always the right way up and knows its own size, so details that say only that are left out.
    private static func saysSomething(_ details: CGImageMetadata) -> Bool {
        var found = false
        CGImageMetadataEnumerateTagsUsingBlock(details, nil, nil) { name, _ in
            found = !bookkeeping.contains(name as String)
            return !found
        }
        return found
    }

    /// The camera's details as the two pieces a WebP holds them in. macOS knows how to write them
    /// into a JPEG, so a blank one is made in memory and they are lifted out of it.
    private static func pieces(of details: CGImageMetadata, width: Int, height: Int) -> (exif: Data?, xmp: Data?) {
        let bytes = NSMutableData()
        guard let blank = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )?.makeImage(), let target = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)
        else { return (nil, nil) }
        CGImageDestinationAddImageAndMetadata(target, blank, details, nil)
        guard CGImageDestinationFinalize(target) else { return (nil, nil) }

        // A JPEG is a run of labelled pieces before its picture. The details are in the ones labelled E1.
        let file = [UInt8](bytes as Data)
        var exif: [UInt8]?, xmp: [UInt8]?
        let camera = Array("Exif\0\0".utf8), words = Array("http://ns.adobe.com/xap/1.0/\0".utf8)
        var at = 2
        while at + 4 <= file.count, file[at] == 0xFF, file[at + 1] != 0xDA {
            let length = Int(file[at + 2]) << 8 | Int(file[at + 3])
            guard length >= 2, at + 2 + length <= file.count else { break }
            let body = Array(file[(at + 4)..<(at + 2 + length)])
            if file[at + 1] == 0xE1 {
                if exif == nil, body.starts(with: camera) { exif = Array(body.dropFirst(camera.count)) }
                if xmp == nil, body.starts(with: words) { xmp = Array(body.dropFirst(words.count)) }
            }
            at += 2 + length
        }
        if var found = exif {
            stamp(&found, width: width, height: height)
            exif = found
        }
        return (exif.map { Data($0) }, xmp.map { Data($0) })
    }

    /// Writes the picture's real size into camera details that were made for a blank one.
    private static func stamp(_ exif: inout [UInt8], width: Int, height: Int) {
        guard exif.count > 8 else { return }
        let little = exif[0] == 0x49
        func number(_ at: Int, _ size: Int) -> Int {
            guard at >= 0, at + size <= exif.count else { return 0 }
            let bytes = little ? Array(exif[at..<(at + size)].reversed()) : Array(exif[at..<(at + size)])
            return bytes.reduce(0) { $0 << 8 | Int($1) }
        }
        func put(_ value: Int, at: Int, size: Int) {
            guard at >= 0, at + size <= exif.count else { return }
            for index in 0..<size {
                let shift = little ? index * 8 : (size - 1 - index) * 8
                exif[at + index] = UInt8((value >> shift) & 0xFF)
            }
        }
        /// Goes through a list of details: each one's label, its kind, and where its value is.
        func entries(_ list: Int, _ visit: (Int, Int, Int) -> Void) {
            guard list > 0, list + 2 <= exif.count else { return }
            for index in 0..<number(list, 2) {
                let entry = list + 2 + index * 12
                guard entry + 12 <= exif.count else { return }
                visit(number(entry, 2), number(entry + 2, 2), entry + 8)
            }
        }
        var inner = 0
        entries(number(4, 4)) { label, _, value in
            if label == 0x8769 { inner = number(value, 4) }
        }
        entries(inner) { label, kind, value in
            guard label == 0xA002 || label == 0xA003 else { return }
            let size = kind == 3 ? 2 : 4
            if size == 4 { put(0, at: value, size: 4) }
            put(label == 0xA002 ? width : height, at: value, size: size)
        }
    }

    /// Puts a coded picture into the fuller kind of WebP file, which has room for a note of its
    /// colours, the camera's details and words about it. Nil if the picture is not laid out as expected.
    static func wrap(_ coded: Data, width: Int, height: Int, profile: Data?, exif: Data?, xmp: Data?) -> Data? {
        let file = [UInt8](coded)
        guard file.count > 12, Array(file[0..<4]) == Array("RIFF".utf8), Array(file[8..<12]) == Array("WEBP".utf8) else { return nil }
        var parts: [(name: [UInt8], body: [UInt8])] = []
        var at = 12
        while at + 8 <= file.count {
            let size = Int(file[at + 4]) | Int(file[at + 5]) << 8 | Int(file[at + 6]) << 16 | Int(file[at + 7]) << 24
            guard at + 8 + size <= file.count else { return nil }
            parts.append((Array(file[at..<(at + 4)]), Array(file[(at + 8)..<(at + 8 + size)])))
            at += 8 + size + (size & 1)
        }
        func named(_ name: String) -> [UInt8] { Array(name.utf8) }
        // Whether any of it can be seen through is said in the first piece of the fuller kind.
        var flags: UInt8 = 0
        if let first = parts.first, first.name == named("VP8X"), first.body.count >= 10 {
            flags = first.body[0] & 0x10
            parts.removeFirst()
        } else if let exact = parts.first(where: { $0.name == named("VP8L") }), exact.body.count >= 5, exact.body[4] & 0x10 != 0 {
            flags = 0x10
        }
        if parts.contains(where: { $0.name == named("ALPH") }) { flags |= 0x10 }
        if profile != nil { flags |= 0x20 }
        if exif != nil { flags |= 0x08 }
        if xmp != nil { flags |= 0x04 }

        var out: [UInt8] = []
        func four(_ value: Int) -> [UInt8] { (0..<4).map { UInt8((value >> ($0 * 8)) & 0xFF) } }
        func add(_ name: String, _ body: [UInt8]) {
            out += named(name) + four(body.count) + body
            if body.count & 1 == 1 { out.append(0) }
        }
        add("VP8X", [flags, 0, 0, 0] + Array(four(width - 1).prefix(3)) + Array(four(height - 1).prefix(3)))
        if let profile { add("ICCP", [UInt8](profile)) }
        for part in parts where ![named("ICCP"), named("EXIF"), named("XMP ")].contains(part.name) {
            out += part.name + four(part.body.count) + part.body
            if part.body.count & 1 == 1 { out.append(0) }
        }
        if let exif { add("EXIF", [UInt8](exif)) }
        if let xmp { add("XMP ", [UInt8](xmp)) }
        return Data(named("RIFF") + four(out.count + 4) + named("WEBP") + out)
    }
}

/// An MP3 file being written with LAME, from sound handed over a piece at a time.
final class MP3File {
    private typealias Start = @convention(c) () -> OpaquePointer?
    private typealias Set = @convention(c) (OpaquePointer?, Int32) -> Int32
    private typealias Ready = @convention(c) (OpaquePointer?) -> Int32
    private typealias Pair = @convention(c) (OpaquePointer?, UnsafeMutablePointer<Int16>?, Int32, UnsafeMutablePointer<UInt8>?, Int32) -> Int32
    private typealias Single = @convention(c) (
        OpaquePointer?, UnsafePointer<Int16>?, UnsafePointer<Int16>?, Int32, UnsafeMutablePointer<UInt8>?, Int32
    ) -> Int32
    private typealias Flush = @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt8>?, Int32) -> Int32
    private typealias Tag = @convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt8>?, Int) -> Int

    private struct Calls {
        let start: Start, rate: Set, channels: Set, bits: Set, care: Set, steady: Set
        let ready: Ready, pair: Pair, single: Single, flush: Flush, tag: Tag, end: Ready
    }

    private static let calls: Calls? = {
        guard let library = Codecs.library("mp3lame") else { return nil }
        func find<Call>(_ name: String, _ kind: Call.Type) -> Call? { Codecs.function(library, name, as: kind) }
        guard let start = find("lame_init", Start.self), let rate = find("lame_set_in_samplerate", Set.self),
              let channels = find("lame_set_num_channels", Set.self), let bits = find("lame_set_brate", Set.self),
              let care = find("lame_set_quality", Set.self), let steady = find("lame_set_VBR", Set.self),
              let ready = find("lame_init_params", Ready.self), let pair = find("lame_encode_buffer_interleaved", Pair.self),
              let single = find("lame_encode_buffer", Single.self), let flush = find("lame_encode_flush", Flush.self),
              let tag = find("lame_get_lametag_frame", Tag.self), let end = find("lame_close", Ready.self)
        else { return nil }
        return Calls(
            start: start, rate: rate, channels: channels, bits: bits, care: care, steady: steady, ready: ready, pair: pair,
            single: single, flush: flush, tag: tag, end: end
        )
    }()

    /// Whether this copy of Dotbelt can write MP3.
    static var available: Bool { calls != nil }

    /// The bitrates on offer, in thousands of bits a second.
    static let rates = [96, 128, 192, 256, 320]

    /// LAME fills in tables the first time it is made ready, and two at once would trip over each other.
    private static let gate = NSLock()

    private let calls: Calls
    private var lame: OpaquePointer?
    private let file: FileHandle
    private let place: URL
    private let channels: Int
    /// Where the sound begins in the file, after the note that says what it is.
    private let start: UInt64
    private var packed = [UInt8](repeating: 0, count: 16384)

    /// Starts an MP3 at `place` for sound of `rate` samples a second with one or two channels, at
    /// `kbps` thousand bits a second. Rates MP3 cannot hold are brought to the nearest it can.
    /// `opening` is the note of the title, the artist and so on, which goes before the sound.
    init(at place: URL, rate: Double, channels: Int, kbps: Int, opening: Data = Data()) throws {
        guard let calls = MP3File.calls, let lame = calls.start() else { throw Problem("This copy of \(Look.name) cannot save MP3.") }
        self.calls = calls
        self.lame = lame
        self.place = place
        self.channels = min(max(channels, 1), 2)
        start = UInt64(opening.count)
        _ = calls.rate(lame, Int32(rate.rounded()))
        _ = calls.channels(lame, Int32(self.channels))
        _ = calls.bits(lame, Int32(kbps))
        // A steady bitrate, and LAME's careful setting: slower, and better for it.
        _ = calls.steady(lame, 0)
        _ = calls.care(lame, 2)
        MP3File.gate.lock()
        let ready = calls.ready(lame)
        MP3File.gate.unlock()
        guard ready >= 0, FileManager.default.createFile(atPath: place.path, contents: opening), let file = try? FileHandle(forWritingTo: place),
              (try? file.seekToEnd()) != nil
        else {
            _ = calls.end(lame)
            self.lame = nil
            try? FileManager.default.removeItem(at: place)
            throw Problem("The MP3 could not be started.")
        }
        self.file = file
    }

    /// Adds sound: whole numbers of 16 bits, the channels side by side, `frames` of them for each channel.
    func add(_ samples: UnsafeRawPointer, frames: Int) throws {
        guard frames > 0, let lame else { return }
        // LAME's rule for the most room a piece can need.
        let room = frames * 5 / 4 + 7200
        if packed.count < room { packed = [UInt8](repeating: 0, count: room) }
        let sound = samples.assumingMemoryBound(to: Int16.self)
        let count = packed.withUnsafeMutableBufferPointer { out -> Int32 in
            channels == 2
                ? calls.pair(lame, UnsafeMutablePointer(mutating: sound), Int32(frames), out.baseAddress, Int32(out.count))
                : calls.single(lame, sound, sound, Int32(frames), out.baseAddress, Int32(out.count))
        }
        guard count >= 0 else { throw Problem("The MP3 could not be made.") }
        try write(Int(count))
    }

    /// Writes what is still held back, fills in the first piece of the sound, which says how long it
    /// is, and closes the file.
    func finish() throws {
        guard let lame else { return }
        let last = packed.withUnsafeMutableBufferPointer { calls.flush(lame, $0.baseAddress, Int32($0.count)) }
        if last > 0 { try write(Int(last)) }
        let size = packed.withUnsafeMutableBufferPointer { calls.tag(lame, $0.baseAddress, $0.count) }
        if size > 0, size <= packed.count {
            do {
                try file.seek(toOffset: start)
                try file.write(contentsOf: Data(packed[0..<size]))
            } catch {
                throw Problem("The MP3 could not be saved.")
            }
        }
        try? file.close()
        _ = calls.end(lame)
        self.lame = nil
    }

    /// Gives up, leaving no file.
    func abandon() {
        try? file.close()
        if let lame { _ = calls.end(lame) }
        lame = nil
        try? FileManager.default.removeItem(at: place)
    }

    private func write(_ count: Int) throws {
        guard count > 0 else { return }
        do {
            try file.write(contentsOf: Data(packed[0..<count]))
        } catch {
            throw Problem("The MP3 could not be saved.")
        }
    }

    deinit {
        if let lame { _ = calls.end(lame) }
    }
}
