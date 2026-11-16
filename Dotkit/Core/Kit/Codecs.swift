import Accelerate
import CoreGraphics
import Foundation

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
    private typealias Free = @convention(c) (UnsafeMutableRawPointer?) -> Void

    private static let calls: (encode: Encode, free: Free)? = {
        guard let library = Codecs.library("webp"),
              let encode = Codecs.function(library, "WebPEncodeRGBA", as: Encode.self),
              let free = Codecs.function(library, "WebPFree", as: Free.self)
        else { return nil }
        return (encode, free)
    }()

    /// Whether this copy of Dotkit can write WebP.
    static var available: Bool { calls != nil }

    /// The most pixels a WebP picture can have on a side.
    static let limit = 16383

    /// A picture as the bytes of a WebP file. `quality` is from 0 to 1. Parts that can be seen through
    /// stay so. Colours are those of an everyday screen (sRGB), and no camera details are written.
    static func data(_ image: CGImage, quality: Double) throws -> Data {
        guard let calls else { throw Problem("This copy of \(Look.name) cannot save WebP.") }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { throw Problem("The picture could not be saved.") }
        guard width <= limit, height <= limit else {
            throw Problem("A WebP picture can be at most 16,383 pixels on a side, and this one is \(width) × \(height).")
        }
        guard let canvas = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let pixels = canvas.data else { throw Problem("This picture is too large to work on.") }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // A canvas keeps each colour already dimmed by how solid it is; WebP wants it undimmed.
        var buffer = vImage_Buffer(data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
        vImageUnpremultiplyData_RGBA8888(&buffer, &buffer, vImage_Flags(kvImageNoFlags))

        var made: UnsafeMutablePointer<UInt8>?
        let count = calls.encode(
            pixels.assumingMemoryBound(to: UInt8.self), Int32(width), Int32(height), Int32(width * 4),
            Float(min(max(quality, 0), 1) * 100), &made
        )
        defer { calls.free(made) }
        guard count > 0, let made else { throw Problem("The picture could not be saved as WebP.") }
        return Data(bytes: made, count: count)
    }

    static func save(_ image: CGImage, to url: URL, quality: Double) throws {
        do {
            try data(image, quality: quality).write(to: url)
        } catch let problem as Problem {
            throw problem
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw Problem("The picture could not be saved.")
        }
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

    /// Whether this copy of Dotkit can write MP3.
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
    private var packed = [UInt8](repeating: 0, count: 16384)

    /// Starts an MP3 at `place` for sound of `rate` samples a second with one or two channels, at
    /// `kbps` thousand bits a second. Rates MP3 cannot hold are brought to the nearest it can.
    init(at place: URL, rate: Double, channels: Int, kbps: Int) throws {
        guard let calls = MP3File.calls, let lame = calls.start() else { throw Problem("This copy of \(Look.name) cannot save MP3.") }
        self.calls = calls
        self.lame = lame
        self.place = place
        self.channels = min(max(channels, 1), 2)
        _ = calls.rate(lame, Int32(rate.rounded()))
        _ = calls.channels(lame, Int32(self.channels))
        _ = calls.bits(lame, Int32(kbps))
        // A steady bitrate, and LAME's careful setting: slower, and better for it.
        _ = calls.steady(lame, 0)
        _ = calls.care(lame, 2)
        MP3File.gate.lock()
        let ready = calls.ready(lame)
        MP3File.gate.unlock()
        guard ready >= 0, FileManager.default.createFile(atPath: place.path, contents: nil), let file = try? FileHandle(forWritingTo: place) else {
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

    /// Writes what is still held back, fills in the note at the start that says how long the sound
    /// is, and closes the file.
    func finish() throws {
        guard let lame else { return }
        let last = packed.withUnsafeMutableBufferPointer { calls.flush(lame, $0.baseAddress, Int32($0.count)) }
        if last > 0 { try write(Int(last)) }
        let size = packed.withUnsafeMutableBufferPointer { calls.tag(lame, $0.baseAddress, $0.count) }
        if size > 0, size <= packed.count {
            do {
                try file.seek(toOffset: 0)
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
