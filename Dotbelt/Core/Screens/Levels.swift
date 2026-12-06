import CoreMedia
import Foundation

/// How loud a microphone hears something, and how that becomes lit dots.
enum Levels {
    static let info = ToolInfo(
        id: "camera-mic-check", name: "Camera & Mic", summary: "See your camera and voice level, and who else is using them.",
        group: .mac, symbol: "video.fill", words: ["webcam", "microphone", "meeting", "zoom", "facetime", "preview", "mirror", "audio", "check", "in use", "using", "indicator", "orange dot", "green dot", "privacy"]
    )

    /// The quietest sound the meter shows, in decibels below the loudest a microphone can report.
    static let floor = -60.0

    /// A size of wave as decibels: 0 for the largest there can be, and never under the floor.
    static func decibels(_ size: Double) -> Double {
        size > 0 ? min(max(20 * log10(size), floor), 0) : floor
    }

    /// How loud a run of samples is: `loud` is what the ear makes of it as a whole, `top` its single
    /// largest sample. Both in decibels.
    static func measure(_ samples: UnsafeBufferPointer<Float>) -> (loud: Double, top: Double) {
        guard !samples.isEmpty else { return (floor, floor) }
        var squares = 0.0, largest = 0.0
        for sample in samples {
            let size = Double(abs(sample))
            squares += size * size
            largest = max(largest, size)
        }
        return (decibels((squares / Double(samples.count)).squareRoot()), decibels(largest))
    }

    static func measure(_ samples: [Float]) -> (loud: Double, top: Double) {
        samples.withUnsafeBufferPointer { measure($0) }
    }

    /// How loud a buffer of sound from a microphone is. Nil when it is in a form not read here.
    static func measure(_ buffer: CMSampleBuffer) -> (loud: Double, top: Double)? {
        guard let format = CMSampleBufferGetFormatDescription(buffer),
              let about = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              about.mFormatID == kAudioFormatLinearPCM, about.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              let block = CMSampleBufferGetDataBuffer(buffer)
        else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == kCMBlockBufferNoErr else { return nil }
        let float = about.mFormatFlags & kAudioFormatFlagIsFloat != 0
        // Every channel counts alike, so samples are read straight through.
        var samples: [Float]
        switch (float, about.mBitsPerChannel) {
        case (true, 32):
            samples = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        case (false, 16):
            samples = bytes.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
        case (false, 32):
            samples = bytes.withUnsafeBytes { $0.bindMemory(to: Int32.self).map { Float(Double($0) / 2_147_483_648) } }
        default:
            return nil
        }
        return measure(samples)
    }

    /// How many of `dots` are lit for a loudness: none at the floor, all of them at the top.
    static func lit(_ decibels: Double, of dots: Int) -> Int {
        let share = (decibels - floor) / -floor
        return min(max(Int((share * Double(dots)).rounded()), 0), dots)
    }

    /// What the loudest moment lately says about the microphone, in a word or two.
    static func verdict(_ peak: Double) -> String {
        if peak >= -1.5 { return "TOO LOUD" }
        if peak >= -30 { return "GOOD LEVEL" }
        if peak >= -48 { return "QUIET" }
        return "SAY SOMETHING"
    }
}

/// The moving parts of a level meter: a bar that jumps up with the sound and sinks back, and a peak
/// that hangs for a moment before it falls.
struct Meter: Equatable {
    /// How fast the bar sinks when the sound stops, in decibels a second.
    var sink = 40.0
    /// How long the peak hangs, in seconds.
    var hang = 1.2
    /// How fast the peak falls once it lets go, in decibels a second.
    var fall = 60.0

    private(set) var level = Levels.floor
    private(set) var peak = Levels.floor
    private var peaked = 0.0
    private var last: Double?

    /// Takes the loudness of the latest sound, heard at `time` in seconds.
    mutating func take(loud: Double, top: Double, at time: Double) {
        let passed = max(time - (last ?? time), 0)
        last = time
        level = max(min(loud, 0), level - sink * passed, Levels.floor)
        let top = max(min(top, 0), level)
        if top >= peak {
            peak = top
            peaked = time
        } else if time - peaked > hang {
            peak = max(top, peak - fall * passed)
        }
    }

    /// How many of `dots` the bar lights.
    func lit(of dots: Int) -> Int {
        Levels.lit(level, of: dots)
    }

    /// Which of `dots` the peak sits on, counted from 0. Nil when nothing has been heard.
    func mark(of dots: Int) -> Int? {
        let lit = Levels.lit(peak, of: dots)
        return lit > 0 ? lit - 1 : nil
    }
}
