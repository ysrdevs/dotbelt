import AVFoundation
import Foundation

/// The parts of a sound recording that need no microphone: what its file is called, how its length
/// is counted, how its loudness is drawn, and the writing of the sound handed over into an M4A.
enum Recorder {
    static let info = ToolInfo(
        id: "record-audio", name: "Record Audio", summary: "Record your microphone as a sound file.",
        group: .media, symbol: "mic.fill",
        words: ["voice", "memo", "microphone", "dictate", "dictaphone", "sound", "recording", "m4a", "note", "interview", "transcribe"]
    )

    /// The name a recording begun at `date` is given: "Audio 2026-11-15 21.40.12".
    static func name(at date: Date, in zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Audio " + format.string(from: date)
    }

    /// A free place in `folder` for a recording begun at `date`: its name, or its name with a number
    /// after it when that is taken.
    static func place(in folder: URL, at date: Date, in zone: TimeZone = .current) -> URL {
        let name = name(at: date, in: zone)
        var file = folder.appendingPathComponent(name + ".m4a"), count = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent("\(name) \(count).m4a")
            count += 1
        }
        return file
    }

    /// How sound with so many samples a second and so many channels is saved: as AAC, in one channel
    /// or two, at a rate AAC is at home with.
    static func form(rate: Double, channels: Int) -> [String: Any] {
        let two = channels >= 2
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate >= 48000 ? 48000 : 44100, AVNumberOfChannelsKey: two ? 2 : 1,
            AVEncoderBitRateKey: two ? 192_000 : 96_000,
        ]
    }

    /// How far up a meter a loudness in decibels comes, from 0 at the quietest shown to 1 at the loudest.
    static func share(_ decibels: Double) -> Double {
        min(max((decibels - Levels.floor) / -Levels.floor, 0), 1)
    }

    /// A take's loudness from start to end, as `count` bars: each the usual loudness of its stretch,
    /// with the loudest bar as tall as the loudest moment of the take, so that a long take keeps its
    /// shape instead of filling up. A take with fewer moments than bars is spread out.
    static func bars(_ levels: [Double], _ count: Int) -> [Double] {
        guard count > 0, !levels.isEmpty else { return Array(repeating: 0, count: max(count, 0)) }
        let usual = (0..<count).map { index -> Double in
            let from = index * levels.count / count, to = min(max((index + 1) * levels.count / count, from + 1), levels.count)
            return levels[from..<to].reduce(0, +) / Double(to - from)
        }
        let top = usual.max() ?? 0, loudest = levels.max() ?? 0
        return top > 0 ? usual.map { $0 * loudest / top } : usual
    }

    /// A recording as it is made: takes the sound handed over, a piece at a time, writes it into an
    /// M4A, and keeps count of how much has gone in. Pieces may come from any one thread; the count
    /// may be read from any other.
    final class Tape {
        let file: URL
        private var writer: AVAssetWriter?
        private var line: AVAssetWriterInput?
        private let lock = NSLock()
        private var first = CMTime.invalid, last = CMTime.invalid
        private var spoiled = false, closed = false

        init(to file: URL) {
            self.file = file
        }

        /// How much sound has gone in so far, in seconds: the length the file will play for.
        var seconds: Double {
            lock.lock()
            defer { lock.unlock() }
            return first.isValid && last.isValid ? max((last - first).seconds, 0) : 0
        }

        /// True once something has gone wrong with the file, after which nothing more is taken.
        var failed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return spoiled
        }

        /// Takes a piece of sound: plain samples, timed, as a microphone hands them over. The first
        /// piece says how the sound is laid out, and the file is begun to suit it.
        @discardableResult
        func add(_ piece: CMSampleBuffer) -> Bool {
            guard !failed, !closed, CMSampleBufferGetNumSamples(piece) > 0, CMSampleBufferDataIsReady(piece) else { return false }
            let time = CMSampleBufferGetPresentationTimeStamp(piece)
            if writer == nil, !begin(with: piece, at: time) { return spoil() }
            guard let writer, let line else { return false }
            // The writer is nearly always ready. When it is not, it is given a moment before the
            // piece is let go: sound must never wait long, or the microphone's own queue backs up.
            var waited = 0
            while !line.isReadyForMoreMediaData, writer.status == .writing, waited < 250 {
                usleep(2000)
                waited += 1
            }
            guard writer.status == .writing else { return spoil() }
            guard line.isReadyForMoreMediaData else { return false }
            guard line.append(piece) else { return spoil() }
            let end = time + CMSampleBufferGetDuration(piece)
            lock.lock()
            last = end
            lock.unlock()
            return true
        }

        private func begin(with piece: CMSampleBuffer, at time: CMTime) -> Bool {
            guard let format = CMSampleBufferGetFormatDescription(piece), let about = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  about.mFormatID == kAudioFormatLinearPCM, about.mSampleRate > 0
            else { return false }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let form = Recorder.form(rate: about.mSampleRate, channels: Int(about.mChannelsPerFrame))
            guard let writer = try? AVAssetWriter(outputURL: file, fileType: .m4a), writer.canApply(outputSettings: form, forMediaType: .audio) else {
                return false
            }
            let line = AVAssetWriterInput(mediaType: .audio, outputSettings: form, sourceFormatHint: format)
            line.expectsMediaDataInRealTime = true
            guard writer.canAdd(line) else { return false }
            writer.add(line)
            guard writer.startWriting() else { return false }
            writer.startSession(atSourceTime: time)
            self.writer = writer
            self.line = line
            lock.lock()
            first = time
            last = time
            lock.unlock()
            return true
        }

        private func spoil() -> Bool {
            lock.lock()
            spoiled = true
            lock.unlock()
            return false
        }

        /// Ends the recording and calls back, on a thread of its own choosing, with how long the
        /// file plays, once the file is whole. Nil when nothing was saved, and then no file is left.
        /// Call it from the thread the pieces came from, after the last of them.
        func finish(then done: @escaping (Double?) -> Void) {
            let length = seconds
            // With nothing handed over, no file was ever begun, and nothing on the disk is touched.
            guard !closed, let writer, let line else {
                closed = true
                return done(nil)
            }
            guard writer.status == .writing, length > 0, !failed else {
                closed = true
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: file)
                return done(nil)
            }
            closed = true
            line.markAsFinished()
            lock.lock()
            let end = last
            lock.unlock()
            writer.endSession(atSourceTime: end)
            let file = self.file
            writer.finishWriting {
                if writer.status == .completed, file.bytes > 0 {
                    done(length)
                } else {
                    try? FileManager.default.removeItem(at: file)
                    done(nil)
                }
            }
        }

        /// The same, waiting for the answer. Never on the main thread of an app.
        func finish() -> Double? {
            let finished = DispatchSemaphore(value: 0)
            var length: Double?
            finish { length = $0; finished.signal() }
            finished.wait()
            return length
        }
    }
}
