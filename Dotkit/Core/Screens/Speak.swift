import AVFoundation
import Foundation

/// Reads text aloud in the voices this Mac has, and saves the speech as a sound file.
enum Speak {
    /// One of the voices installed on this Mac.
    struct Voice: Identifiable, Hashable {
        /// The name macOS knows it by.
        let id: String
        let name: String
        /// The language it speaks, such as "en-US".
        let language: String
        /// "Enhanced" or "Premium" for the fuller recordings of a voice, otherwise empty.
        let grade: String
        /// True for the voices that sing, whisper or ring like bells.
        let novelty: Bool

        var title: String { grade.isEmpty ? name : "\(name) (\(grade))" }
    }

    /// The voices that speak one language.
    struct Language: Identifiable {
        /// Such as "en-US".
        let id: String
        /// Such as "English (United States)".
        let name: String
        let voices: [Voice]
    }

    /// The kinds of sound file speech can be saved as.
    enum Kind: String, CaseIterable {
        case m4a, aiff
    }

    /// A saved sound file and how long it plays.
    struct Saved {
        let file: URL
        let seconds: Double
    }

    /// How loud the speech is from start to end, for drawing it.
    struct Shape: Equatable {
        /// How loud each short stretch is, from 0 to 1.
        var levels: [Float] = []
        var seconds = 0.0

        /// The same in `count` steps, each the average of its stretch, with the loudest step at 1.
        func bars(_ count: Int) -> [Float] {
            guard count > 0, !levels.isEmpty else { return Array(repeating: 0, count: max(count, 0)) }
            let steps = (0..<count).map { index -> Float in
                let from = index * levels.count / count, to = min(max((index + 1) * levels.count / count, from + 1), levels.count)
                return levels[from..<to].reduce(0, +) / Float(to - from)
            }
            let top = max(steps.max() ?? 0, 0.0001)
            return steps.map { $0 / top }
        }
    }

    /// Every voice on this Mac, by name.
    static func voices() -> [Voice] {
        AVSpeechSynthesisVoice.speechVoices().map { voice in
            var novelty = false
            if #available(macOS 14.0, *) { novelty = voice.voiceTraits.contains(.isNoveltyVoice) }
            let grade = voice.quality == .enhanced ? "Enhanced" : voice.quality == .premium ? "Premium" : ""
            return Voice(id: voice.identifier, name: voice.name, language: voice.language, grade: grade, novelty: novelty)
        }
        .sorted { a, b in
            // The novelty voices come after the ones that simply speak.
            if a.novelty != b.novelty { return !a.novelty }
            let order = a.name.localizedStandardCompare(b.name)
            return order != .orderedSame ? order == .orderedAscending : a.id < b.id
        }
    }

    /// The voices grouped by the language they speak, the languages by name. In each group the
    /// voice macOS itself would use comes first, then the rest by name.
    static func languages() -> [Language] {
        let groups = Dictionary(grouping: voices(), by: \.language)
        return groups.map { code, voices in
            var voices = voices
            if let usual = AVSpeechSynthesisVoice(language: code)?.identifier, let index = voices.firstIndex(where: { $0.id == usual }) {
                voices.insert(voices.remove(at: index), at: 0)
            }
            return Language(id: code, name: Locale.current.localizedString(forIdentifier: code) ?? code, voices: voices)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The voice macOS itself would use for a language such as "en-GB", or for the one this Mac is
    /// set to when none is given.
    static func usual(for language: String? = nil) -> Voice? {
        let all = voices()
        let code = language ?? AVSpeechSynthesisVoice.currentLanguageCode()
        if let id = AVSpeechSynthesisVoice(language: code)?.identifier, let voice = all.first(where: { $0.id == id && $0.language == code }) { return voice }
        return all.first { $0.language == code } ?? (language == nil ? all.first : nil)
    }

    /// The slowest and fastest speeds offered, as multiples of the usual speed.
    static let speeds = 0.5...2.0

    /// What macOS calls a speed. Its scale runs from 0 to 1 with the usual speed at one half; below
    /// that each tenth is a tenth slower, above it each tenth is more than half as fast again.
    static func rate(for speed: Double) -> Float {
        let speed = min(max(speed, speeds.lowerBound), speeds.upperBound)
        return Float(speed <= 1 ? speed - 0.5 : 0.5 + (speed - 1) / 6)
    }

    /// The words to be spoken, ready for a synthesizer.
    private static func utterance(_ text: String, voice: String, speed: Double) throws -> AVSpeechUtterance {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw Problem("Type something to say first.") }
        guard let chosen = AVSpeechSynthesisVoice(identifier: voice) else { throw Problem("That voice is not on this Mac.") }
        let utterance = AVSpeechUtterance(string: words)
        utterance.voice = chosen
        utterance.rate = rate(for: speed)
        return utterance
    }

    /// Pieces of speech as they are made, handed from the thread macOS makes them on to the one
    /// that asked for them.
    private final class Line: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var pieces: [AVAudioPCMBuffer] = []
        private var ended = false
        private var closed = false
        /// When a piece with nothing in it last came, if nothing has come since.
        private var rested: Date?
        let more = DispatchSemaphore(value: 0)

        func add(_ piece: AVAudioPCMBuffer?) {
            lock.lock()
            if let piece {
                if !closed { pieces.append(piece) }
                rested = nil
            } else {
                rested = Date()
            }
            lock.unlock()
            more.signal()
        }

        /// What has arrived since last asked, whether that is all there will be, and how long it
        /// has been since an empty piece came with nothing after it.
        func take() -> (pieces: [AVAudioPCMBuffer], ended: Bool, rest: Double) {
            lock.lock()
            defer { lock.unlock() }
            let taken = pieces
            pieces = []
            return (taken, ended, rested.map { Date().timeIntervalSince($0) } ?? 0)
        }

        /// Nothing more is wanted.
        func close() {
            lock.lock()
            closed = true
            pieces = []
            lock.unlock()
        }

        private func finish() {
            lock.lock()
            ended = true
            lock.unlock()
            more.signal()
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { finish() }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { finish() }
    }

    /// Makes the speech without playing it, handing over each piece of sound as it is ready. It is
    /// made many times faster than it would be spoken.
    static func render(
        _ text: String, voice: String, speed: Double = 1, stopped: () -> Bool = { false }, each: (AVAudioPCMBuffer) throws -> Void
    ) throws {
        let utterance = try utterance(text, voice: voice, speed: speed)
        let synthesizer = AVSpeechSynthesizer(), line = Line()
        synthesizer.delegate = line
        synthesizer.write(utterance) { buffer in
            // A piece with nothing in it marks a pause between stretches of a long text, not the
            // end; the end is when the synthesizer says it has finished. Each piece is copied,
            // since nothing says it will not be used again once this returns.
            guard let piece = buffer as? AVAudioPCMBuffer, piece.frameLength > 0 else { return line.add(nil) }
            if let copy = Speak.copy(piece) { line.add(copy) }
        }
        // The synthesizer has to outlive the last piece, and nothing more is wanted after that.
        defer {
            line.close()
            withExtendedLifetime(synthesizer) {}
        }
        var quiet = Date()
        while true {
            // macOS hands the pieces over on the main thread. Asked from there, the main thread has
            // to keep turning for them to arrive; asked from anywhere else, it is enough to wait.
            if Thread.isMainThread {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            } else {
                _ = line.more.wait(timeout: .now() + .milliseconds(20))
            }
            if stopped() {
                synthesizer.stopSpeaking(at: .immediate)
                throw Stopped()
            }
            let (pieces, ended, rest) = line.take()
            do {
                for piece in pieces { try each(piece) }
            } catch {
                synthesizer.stopSpeaking(at: .immediate)
                throw error
            }
            // Should the synthesizer never say it has finished, a long silence after a pause is
            // taken for the end.
            if ended || (pieces.isEmpty && rest > 3) { return }
            if !pieces.isEmpty { quiet = Date() }
            if Date().timeIntervalSince(quiet) > 30 {
                synthesizer.stopSpeaking(at: .immediate)
                throw Problem("This voice did not answer. Try another one.")
            }
        }
    }

    private static func copy(_ piece: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: piece.format, frameCapacity: piece.frameLength) else { return nil }
        copy.frameLength = piece.frameLength
        let from = UnsafeMutableAudioBufferListPointer(piece.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (source, target) in zip(from, to) {
            guard let bytes = source.mData, let room = target.mData else { return nil }
            memcpy(room, bytes, Int(min(source.mDataByteSize, target.mDataByteSize)))
        }
        return copy
    }

    /// Saves the speech as a sound file in `folder`, named after its first words, without playing it.
    static func save(
        _ text: String, voice: String, speed: Double = 1, kind: Kind = .m4a, into folder: URL, stopped: () -> Bool = { false }
    ) throws -> Saved {
        // Refused before a place is taken for the file.
        _ = try utterance(text, voice: voice, speed: speed)
        let place = Job(inputs: [], settings: Settings(), folder: folder).place(name(for: text), kind.rawValue)
        var file: AVAudioFile?
        var frames: Int64 = 0, pitch = 0.0
        do {
            try render(text, voice: voice, speed: speed, stopped: stopped) { piece in
                if file == nil {
                    var settings: [String: Any] = [AVSampleRateKey: piece.format.sampleRate, AVNumberOfChannelsKey: piece.format.channelCount]
                    switch kind {
                    case .m4a:
                        settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
                    case .aiff:
                        settings[AVFormatIDKey] = kAudioFormatLinearPCM
                        settings[AVLinearPCMBitDepthKey] = 16
                        settings[AVLinearPCMIsFloatKey] = false
                        settings[AVLinearPCMIsBigEndianKey] = true
                    }
                    file = try AVAudioFile(
                        forWriting: place, settings: settings, commonFormat: piece.format.commonFormat, interleaved: piece.format.isInterleaved
                    )
                    pitch = piece.format.sampleRate
                }
                try file?.write(from: piece)
                frames += Int64(piece.frameLength)
            }
            guard frames > 0, pitch > 0 else { throw Problem("There is nothing in that to say aloud.") }
        } catch {
            file = nil
            try? FileManager.default.removeItem(at: place)
            if error is Stopped || error is Problem { throw error }
            throw Problem("The sound file could not be saved.")
        }
        // Letting go of the file finishes it.
        file = nil
        return Saved(file: place, seconds: Double(frames) / pitch)
    }

    /// How loud the speech would be from start to end, and how long it would last, without playing it.
    static func shape(_ text: String, voice: String, speed: Double = 1, stopped: () -> Bool = { false }) throws -> Shape {
        var shape = Shape()
        var frames = 0, pitch = 0.0
        // One level for about every fiftieth of a second: how strong the sound is on the whole
        // over that stretch, which follows what is heard more closely than its sharpest moment.
        var power: Float = 0, held = 0, stretch = 441
        try render(text, voice: voice, speed: speed, stopped: stopped) { piece in
            if pitch == 0 {
                pitch = piece.format.sampleRate
                stretch = max(Int(pitch / 50), 1)
            }
            frames += Int(piece.frameLength)
            for sample in samples(piece) {
                power += sample * sample
                held += 1
                if held == stretch {
                    shape.levels.append(min((power / Float(held)).squareRoot(), 1))
                    power = 0
                    held = 0
                }
            }
        }
        if held > 0 { shape.levels.append(min((power / Float(held)).squareRoot(), 1)) }
        shape.seconds = pitch > 0 ? Double(frames) / pitch : 0
        return shape
    }

    /// The first channel of a piece of sound as numbers from -1 to 1.
    static func samples(_ piece: AVAudioPCMBuffer) -> [Float] {
        let count = Int(piece.frameLength), step = piece.format.isInterleaved ? Int(piece.format.channelCount) : 1
        if let floats = piece.floatChannelData?[0] {
            return (0..<count).map { floats[$0 * step] }
        }
        if let whole = piece.int16ChannelData?[0] {
            return (0..<count).map { Float(whole[$0 * step]) / 32768 }
        }
        if let whole = piece.int32ChannelData?[0] {
            return (0..<count).map { Float(whole[$0 * step]) / 2_147_483_648 }
        }
        return []
    }

    /// A name for a sound file from the first words of the first line of what it says.
    static func name(for text: String) -> String {
        var name = ""
        let line = text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) } ?? ""
        for word in line.split(whereSeparator: \.isWhitespace) {
            let cleaned = word.filter { !"/:\\\"<>|?*".contains($0) }
            guard !cleaned.isEmpty else { continue }
            if name.count + cleaned.count + 1 > 40 { break }
            name += (name.isEmpty ? "" : " ") + cleaned
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: ".,;!- "))
        return name.isEmpty ? "Speech" : name
    }

    /// Speaks aloud, one thing at a time. Made and used on the main thread.
    final class Player: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        private let synthesizer = AVSpeechSynthesizer()
        private var saying: AVSpeechUtterance?
        /// Called on the main thread when the speech ends, by itself or because it was stopped.
        var ended: () -> Void = {}

        override init() {
            super.init()
            synthesizer.delegate = self
        }

        var isPlaying: Bool { saying != nil }

        /// Starts speaking, stopping anything that was being said.
        func play(_ text: String, voice: String, speed: Double = 1) throws {
            let utterance = try Speak.utterance(text, voice: voice, speed: speed)
            stop()
            saying = utterance
            synthesizer.speak(utterance)
        }

        func stop() {
            guard saying != nil else { return }
            saying = nil
            synthesizer.stopSpeaking(at: .immediate)
            ended()
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            finish(utterance)
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            finish(utterance)
        }

        private func finish(_ utterance: AVSpeechUtterance) {
            DispatchQueue.main.async {
                guard self.saying === utterance else { return }
                self.saying = nil
                self.ended()
            }
        }
    }
}
