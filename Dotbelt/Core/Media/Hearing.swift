import AVFoundation
import Speech

/// Works out the words spoken in a sound, and when each is said, on this Mac alone.
///
/// From macOS 26 the system's own speech models do it (SpeechAnalyzer). They never send sound
/// anywhere and need no permission, but each language's model has to be on the Mac already. Before
/// that the older recogniser does it, told to stay on the Mac; that one needs the person's leave,
/// and a sentence in the app's Info.plist (NSSpeechRecognitionUsageDescription) to ask for it with.
enum Hearing {
    private static let unheard = "The speech in this file could not be worked out."

    /// The words in `sound`, spoken in the language with this code, such as "en-GB".
    static func words(in sound: Soundtrack, language: String, _ job: Job) throws -> [Spoken] {
        let name = Transcribe.name(of: language)
        do {
            if #available(macOS 26, *) {
                return try Wait.on { try await newer(sound, Locale(identifier: language), name, job) }
            }
            return try older(sound, Locale(identifier: language), name, job)
        } catch {
            throw Movie.problem(error, or: unheard)
        }
    }

    /// Reads the sound as plain samples, one channel, so many each second, a piece at a time.
    private static func samples(of sound: Soundtrack, rate: Double, float: Bool) throws -> (AVAssetReader, AVAssetReaderOutput) {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: sound.asset)
        } catch {
            throw Movie.problem(error, or: "The sound could not be read.")
        }
        let from = AVAssetReaderAudioMixOutput(audioTracks: [sound.track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: float ? 32 : 16,
            AVLinearPCMIsFloatKey: float, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        from.alwaysCopiesSampleData = false
        guard reader.canAdd(from) else { throw Problem("The sound could not be read.") }
        reader.add(from)
        guard reader.startReading() else { throw Movie.problem(reader.error, or: "The sound could not be read.") }
        return (reader, from)
    }

    // MARK: macOS 26 and later

    /// The sound of a file handed to the speech models a piece at a time, as they ask for it, in the
    /// form they ask for.
    @available(macOS 26, *)
    private final class Feed: AsyncSequence, AsyncIteratorProtocol, @unchecked Sendable {
        typealias Element = AnalyzerInput
        private let reader: AVAssetReader
        private let from: AVAssetReaderOutput
        private let form: AVAudioFormat
        private let job: Job

        init(_ sound: Soundtrack, _ form: AVAudioFormat, _ job: Job) throws {
            (reader, from) = try Hearing.samples(of: sound, rate: form.sampleRate, float: form.commonFormat == .pcmFormatFloat32)
            self.form = form
            self.job = job
        }

        func makeAsyncIterator() -> Feed { self }

        func next() async throws -> AnalyzerInput? {
            try job.check()
            guard let piece = from.copyNextSampleBuffer() else {
                if reader.status == .failed { throw Movie.problem(reader.error, or: "The sound could not be read all the way through.") }
                return nil
            }
            let count = CMSampleBufferGetNumSamples(piece)
            guard let samples = AVAudioPCMBuffer(pcmFormat: form, frameCapacity: AVAudioFrameCount(count)) else { throw Problem(unheard) }
            samples.frameLength = AVAudioFrameCount(count)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(piece, at: 0, frameCount: Int32(count), into: samples.mutableAudioBufferList) == noErr else {
                throw Problem(unheard)
            }
            return AnalyzerInput(buffer: samples)
        }

        func stop() { reader.cancelReading() }
    }

    @available(macOS 26, *)
    private static func newer(_ sound: Soundtrack, _ wanted: Locale, _ name: String, _ job: Job) async throws -> [Spoken] {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw Problem("This Mac cannot write out speech in \(name).")
        }
        // A language's model is fetched from Apple the first time something on the Mac asks for it.
        // That is not done here: this tool works with what the Mac already has, and says so otherwise.
        let code = locale.identifier(.bcp47)
        guard await SpeechTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == code }) else {
            throw Problem("This Mac has not yet got what it needs to understand \(name), so its speech cannot be written out here.")
        }
        let listener = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        guard let form = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [listener]), form.channelCount == 1,
              form.commonFormat == .pcmFormatInt16 || form.commonFormat == .pcmFormatFloat32
        else { throw Problem("This Mac cannot write out speech in \(name).") }

        let feed = try Feed(sound, form, job)
        let analyzer = SpeechAnalyzer(modules: [listener])
        let length = max(sound.range.duration.seconds, 0.001)

        // The words come back on their own, a sentence or so at a time, while the sound goes in.
        let hearing = Task { () -> [Spoken] in
            var words: [Spoken] = [], open = false
            for try await result in listener.results {
                for run in result.text.runs {
                    let said = String(result.text[run.range].characters)
                    let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let time = run.audioTimeRange, !text.isEmpty {
                        let spaced = open || said.first?.isWhitespace == true
                        words.append(Spoken(text: text, start: time.start.seconds, end: time.end.seconds, spaced: spaced))
                    }
                    open = said.last?.isWhitespace == true
                }
                job.progress(min(result.range.end.seconds / length, 1) * 0.97)
            }
            return words
        }
        // The models take the whole sound in at once and then work through it, so Stop is looked for
        // on the side, and ends their work when it comes.
        let watching = Task {
            while !Task.isCancelled {
                if (try? job.check()) == nil {
                    await analyzer.cancelAndFinishNow()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        defer { watching.cancel() }
        do {
            if let end = try await analyzer.analyzeSequence(feed) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let words = try await hearing.value
            try job.check()
            return words
        } catch {
            feed.stop()
            await analyzer.cancelAndFinishNow()
            hearing.cancel()
            // Stopped, the models report a failure of their own. It is the stop that matters.
            try job.check()
            throw error
        }
    }

    // MARK: macOS 14 and 15

    private static func older(_ sound: Soundtrack, _ wanted: Locale, _ name: String, _ job: Job) throws -> [Spoken] {
        guard let listener = SFSpeechRecognizer(locale: wanted) else { throw Problem("This Mac cannot write out speech in \(name).") }
        guard listener.supportsOnDeviceRecognition else {
            throw Problem("\(name) cannot be understood on this Mac alone, and nothing is sent anywhere, so its speech cannot be written out here.")
        }
        let refused = "\(Look.name) is not allowed to recognise speech. Allow it in System Settings, under Privacy & Security, Speech Recognition."
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            break
        case .notDetermined:
            // Asking with no sentence in Info.plist to ask with ends the app there and then.
            guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
                throw Problem("Writing out speech needs macOS 26 or later.")
            }
            let asked = DispatchSemaphore(value: 0)
            var allowed = false
            SFSpeechRecognizer.requestAuthorization { status in
                allowed = status == .authorized
                asked.signal()
            }
            asked.wait()
            guard allowed else { throw Problem(refused) }
        default:
            throw Problem(refused)
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        let (reader, from) = try samples(of: sound, rate: 16000, float: false)
        defer { reader.cancelReading() }

        // Speech comes back a stretch at a time, each once it is settled, with its words timed from
        // the start of the sound. A stretch can come twice, so words from before the last one kept
        // are passed over.
        let lock = NSLock(), finished = DispatchSemaphore(value: 0)
        var words: [Spoken] = [], failure: Error?
        let task = listener.recognitionTask(with: request) { result, error in
            lock.lock()
            defer { lock.unlock() }
            if let result, result.isFinal || result.speechRecognitionMetadata != nil {
                let reached = words.last?.end ?? -1
                for part in result.bestTranscription.segments where part.timestamp >= reached - 0.01 && !part.substring.isEmpty {
                    words.append(Spoken(text: part.substring, start: part.timestamp, end: part.timestamp + part.duration))
                }
            }
            if let error { failure = error }
            if error != nil || result?.isFinal == true { finished.signal() }
        }
        let length = max(sound.range.duration.seconds, 0.001)
        do {
            while let piece = from.copyNextSampleBuffer() {
                try job.check()
                request.appendAudioSampleBuffer(piece)
                job.progress(min(CMSampleBufferGetPresentationTimeStamp(piece).seconds / length, 1) * 0.5)
            }
            request.endAudio()
            while finished.wait(timeout: .now() + 0.1) == .timedOut { try job.check() }
        } catch {
            task.cancel()
            throw error
        }
        lock.lock()
        defer { lock.unlock() }
        // Sound with no speech in it is reported as a failure. It is not one.
        if words.isEmpty, let failure, (failure as NSError).code != 1110 { throw Problem(unheard) }
        return words
    }
}
