import AVFoundation
import SwiftUI

/// One sound recording: choosing the microphone, recording it straight into an M4A, stopping, and,
/// when asked, writing out the words that were spoken. The recording carries on while other tools
/// are used.
///
/// Nothing is asked of macOS and the microphone is left alone until Start is pressed. A trial run
/// never touches the microphone at all: DOTBELT_AUDIO shows the page as it is at some moment instead.
/// "ready" is the page as it opens, "recording" part of the way through a take with a lively level,
/// "saved" a finished take, "written" a finished take with its words written out beside it, and
/// "refused" the page once macOS has been told no. With "written" and a sound file in DOTBELT_FILES,
/// the speech in that file really is written out, just as it is after a recording.
final class RecordAudioModel: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    static let shared = RecordAudioModel()
    static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil
    private static let pose = ProcessInfo.processInfo.environment["DOTBELT_AUDIO"] ?? "ready"
    /// How many times a second the loudness is noted for the picture of the take.
    static let beat = 15.0

    enum Phase: Equatable {
        case idle
        case asking
        case recording
        case saving
        case saved(URL, Int64, Double)
        case failed(String)
    }

    /// What has become of the words of the last take.
    enum Words: Equatable {
        case none
        case working(Double)
        case saved(URL, String)
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle
    /// The microphones there are to choose from: (what macOS calls it, its name).
    @Published private(set) var microphones: [(String, String)] = []
    @Published var microphone = ""
    /// True once the person has said no to the microphone.
    @Published private(set) var refused = false
    /// The meter's bar and its hanging peak, in whole decibels.
    @Published private(set) var level = Levels.floor
    @Published private(set) var peak = Levels.floor
    /// Whole seconds recorded so far.
    @Published private(set) var seconds = 0
    /// The loudness of the last few seconds, oldest first, each from 0 to 1.
    @Published private(set) var recent: [Double] = []
    /// The loudness of the whole take, once it has ended.
    @Published private(set) var take: [Double] = []
    @Published private(set) var words = Words.none
    @Published var writesWords: Bool {
        didSet { if !Self.trial { UserDefaults.standard.set(writesWords, forKey: "recordAudioWords") } }
    }
    @Published var language: String {
        didSet { if !Self.trial { UserDefaults.standard.set(language, forKey: "recordAudioLanguage") } }
    }

    let languages = Transcribe.languages()
    /// As many of the latest moments as the widest page can show.
    private static let kept = 240

    /// Made on first use, which never comes in a trial run.
    private lazy var session = AVCaptureSession()
    /// Changes to the session happen here, one after another.
    private let work = DispatchQueue(label: "sound recording")
    /// The microphone's sound arrives here. The tape, the meter and the notes of loudness belong to it.
    private let sound = DispatchQueue(label: "sound recording samples")
    private var tape: Recorder.Tape?
    private var meter = Meter()
    private var noted: [Double] = []
    private var lastNote = 0.0
    /// Goes up with every start and stop, so an answer that arrives late is known to be stale.
    private var turn = 0
    private var whenDone: (() -> Void)?
    private var watchers: [NSObjectProtocol] = []

    override init() {
        let offered = Transcribe.languages()
        let stored = Self.trial ? nil : UserDefaults.standard.string(forKey: "recordAudioLanguage")
        language = offered.first { $0.0 == stored }?.0 ?? offered[0].0
        writesWords = Self.trial ? Self.pose == "written" : UserDefaults.standard.bool(forKey: "recordAudioWords")
        super.init()
    }

    var isRecording: Bool { phase == .recording }

    private var busy: Bool { phase == .recording || phase == .saving || phase == .asking }

    /// The page has come up. Nothing is switched on and nothing is asked: that waits for Start.
    func open() {
        if Self.trial { return standIn() }
        refresh()
        guard watchers.isEmpty else { return }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            watchers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                // The microphone in use was unplugged: what there is of the take is saved.
                if name == AVCaptureDevice.wasDisconnectedNotification, self.isRecording, (note.object as? AVCaptureDevice)?.uniqueID == self.microphone { self.stop() }
                self.refresh()
            })
        }
    }

    /// Lists the microphones. Listing does not switch anything on, and macOS does not ask about it.
    private func refresh() {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
        microphones = found.map { ($0.uniqueID, $0.localizedName) }
        if !microphones.contains(where: { $0.0 == microphone }), !isRecording {
            microphone = AVCaptureDevice.default(for: .audio)?.uniqueID ?? microphones.first?.0 ?? ""
        }
    }

    /// Start was pressed: ask, if macOS has not been told yet, and then record.
    func start() {
        guard !busy, !Self.trial, !microphones.isEmpty else { return }
        turn += 1
        let mine = turn
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            begin()
        case .notDetermined:
            phase = .asking
            AVCaptureDevice.requestAccess(for: .audio) { allowed in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.turn == mine else { return }
                    self.phase = .idle
                    self.refused = !allowed
                    if allowed { self.begin() }
                }
            }
        default:
            refused = true
        }
    }

    /// Switches the chosen microphone on and starts a new file for what it hears.
    private func begin() {
        turn += 1
        let mine = turn, session = self.session, id = microphone
        let tape = Recorder.Tape(to: Recorder.place(in: Destination.folder, at: Date()))
        refused = false
        words = .none
        take = []
        recent = []
        seconds = 0
        level = Levels.floor
        peak = Levels.floor
        phase = .recording
        sound.async {
            self.tape = tape
            self.meter = Meter()
            self.noted = []
            self.lastNote = 0
        }
        work.async {
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            var hearing = false
            if let device = AVCaptureDevice(uniqueID: id) ?? AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: device),
               session.canAddInput(input) {
                session.addInput(input)
                let output = AVCaptureAudioDataOutput()
                // Plain decimal samples in one channel or two, whatever form the microphone's own are in.
                let channels = CMAudioFormatDescriptionGetStreamBasicDescription(device.activeFormat.formatDescription)?.pointee.mChannelsPerFrame ?? 1
                output.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: min(max(Int(channels), 1), 2),
                ]
                output.setSampleBufferDelegate(self, queue: self.sound)
                if session.canAddOutput(output) {
                    session.addOutput(output)
                    hearing = true
                }
            }
            session.commitConfiguration()
            if hearing { session.startRunning() }
            DispatchQueue.main.async {
                guard self.turn == mine, !hearing else { return }
                self.fail("The microphone could not be switched on.")
            }
        }
    }

    /// Switches the microphone off at once, and lets go of it.
    private func silence() {
        guard !Self.trial else { return }
        let session = self.session
        work.async {
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            session.commitConfiguration()
        }
    }

    /// Stops recording. The microphone goes off first, then the file is finished.
    func stop() {
        guard isRecording else { return }
        turn += 1
        let mine = turn
        phase = .saving
        Trial.busy = true
        level = Levels.floor
        peak = Levels.floor
        silence()
        // Behind the switching off, and behind the last sound to arrive.
        work.async {
            self.sound.async {
                let tape = self.tape, noted = self.noted
                self.tape = nil
                guard let tape else { return DispatchQueue.main.async { self.ended(mine, nil, nil, noted) } }
                tape.finish { length in
                    DispatchQueue.main.async { self.ended(mine, tape.file, length, noted) }
                }
            }
        }
    }

    private func ended(_ mine: Int, _ file: URL?, _ length: Double?, _ noted: [Double]) {
        guard turn == mine else { return }
        Trial.busy = false
        if let file, let length {
            take = noted
            phase = .saved(file, file.bytes, length)
            if writesWords { writeOut(file) }
        } else {
            phase = .failed("Nothing was heard, so nothing was saved.")
        }
        answer()
    }

    private func fail(_ why: String) {
        turn += 1
        silence()
        sound.async {
            let tape = self.tape
            self.tape = nil
            tape?.finish { _ in }
        }
        Trial.busy = false
        phase = .failed(why)
        answer()
    }

    /// Stops a recording that is under way and calls back when its file is whole, so that quitting
    /// does not leave a file that will not play. Calls back at once when nothing is being recorded.
    func finish(then done: @escaping () -> Void) {
        guard !Self.trial, isRecording || phase == .saving else { return done() }
        whenDone = done
        stop()
        // Should the file never be finished, the app must still be able to quit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.answer() }
    }

    private func answer() {
        let done = whenDone
        whenDone = nil
        done?()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let tape else { return }
        tape.add(buffer)
        if tape.failed {
            return DispatchQueue.main.async { if self.isRecording { self.fail("The recording could not be saved.") } }
        }
        let now = CACurrentMediaTime(), length = tape.seconds
        if let heard = Levels.measure(buffer) { meter.take(loud: heard.loud, top: heard.top, at: now) }
        // Whole decibels and whole seconds: the page is only told when something on it would change.
        let level = meter.level.rounded(), peak = meter.peak.rounded(), whole = Int(length)
        var note: Double?
        if now - lastNote >= 1 / Self.beat {
            lastNote = now
            note = Recorder.share(meter.level)
            noted.append(note ?? 0)
        }
        DispatchQueue.main.async {
            guard self.isRecording else { return }
            if self.level != level { self.level = level }
            if self.peak != peak { self.peak = peak }
            if self.seconds != whole { self.seconds = whole }
            if let note {
                self.recent.append(note)
                if self.recent.count > Self.kept { self.recent.removeFirst(self.recent.count - Self.kept) }
            }
        }
    }

    /// Writes out the speech in a recording with what Transcribe uses, and saves the words beside it.
    private func writeOut(_ file: URL) {
        let tool = Transcribe(), language = self.language, mine = turn
        words = .working(0)
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let job = Job(
                inputs: [file], settings: Settings(for: tool.options, ["as": "text", "language": language]), folder: file.deletingLastPathComponent(),
                report: { fraction, _ in
                    DispatchQueue.main.async { if self.turn == mine, case .working = self.words { self.words = .working(fraction) } }
                }, stopped: { self.turn != mine }
            )
            let result = Result { try tool.make(file, job) }
            DispatchQueue.main.async {
                guard self.turn == mine else { return }
                Trial.busy = false
                switch result {
                case .success(let made):
                    self.words = made.file.map { .saved($0, made.note) } ?? .failed("The words could not be saved.")
                case .failure(let error):
                    self.words = error is Stopped ? .none : .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Opens the page of System Settings where the microphone is allowed again.
    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
    }

    /// What the page shows in a trial run. The microphone is never touched.
    private func standIn() {
        guard microphones.isEmpty else { return }
        microphones = [("1", "MacBook Pro Microphone"), ("2", "Studio Display Microphone"), ("3", "AirPods Pro")]
        microphone = "1"
        // A made-up voice: words of all lengths, some loud and some soft, with breaths between them.
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func chance() -> Double {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed % 10_000) / 10_000
        }
        var voice: [Double] = []
        while voice.count < Self.kept * 3 {
            let long = 3 + Int(chance() * 7), top = 0.4 + chance() * 0.6
            for step in 0..<long {
                let along = (Double(step) + 0.5) / Double(long)
                voice.append(min(max(top * sin(along * .pi).squareRoot() * (0.7 + chance() * 0.3), 0.05), 1))
            }
            voice += Array(repeating: 0.03, count: chance() < 0.2 ? 6 + Int(chance() * 8) : 1 + Int(chance() * 3))
        }
        switch Self.pose {
        case "recording":
            recent = Array(voice.prefix(Self.kept))
            seconds = 84
            // The level, through the real sums: a word, and the moment after it.
            var meter = Meter()
            let word = (0..<480).map { Float(0.3 * sin(Double($0) * 0.2)) }
            let said = Levels.measure(word), after = Levels.measure(word.map { $0 / 6 })
            meter.take(loud: said.loud, top: said.top, at: 0)
            meter.take(loud: after.loud, top: after.top, at: 0.1)
            level = meter.level.rounded()
            peak = meter.peak.rounded()
            phase = .recording
        case "saved", "written":
            if Self.pose == "written", let file = Trial.files.first, let length = try? AVAudioFile(forReading: file).duration {
                take = voice
                phase = .saved(file, file.bytes, length)
                writeOut(file)
            } else {
                let file = Destination.folder.appendingPathComponent("Audio 2026-11-15 21.40.12.m4a")
                take = voice
                phase = .saved(file, 1_480_000, 147)
                if Self.pose == "written" { words = .saved(file.deletingPathExtension().appendingPathExtension("txt"), "312 words") }
            }
        case "refused":
            refused = true
        default:
            break
        }
    }
}

private extension AVAudioFile {
    /// How long the file plays, in seconds.
    var duration: Double { Double(length) / fileFormat.sampleRate }
}

/// Record Audio: a clock in lights, the take drawn as it is made, a level meter, and one button.
struct RecordAudioScreen: View {
    @ObservedObject private var model = RecordAudioModel.shared
    private let color = ToolGroup.media.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: tone, progress: progress)
            HStack(alignment: .top, spacing: 14) {
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .panel()
                VStack(alignment: .leading, spacing: 12) {
                    Heading(text: "Microphone")
                    pick
                    Heading(text: "Words")
                        .padding(.top, 10)
                    Switch(label: "Write it out too", isOn: $model.writesWords, tint: Color(hex: color))
                    if model.writesWords {
                        MenuPick(choices: model.languages, value: $model.language)
                        Text("The speech is worked out on this Mac and saved as text beside the recording.")
                            .font(.system(size: 11))
                            .foregroundStyle(Ink.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if model.refused {
                        Text("\(Look.name) was not allowed to use the microphone. Allow it in System Settings, under Privacy & Security.")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Ink.bad)
                            .fixedSize(horizontal: false, vertical: true)
                        QuietButton(title: "Open Settings", height: 34) { model.openSettings() }
                    }
                    Text("Saved as M4A in \(Destination.label).")
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(width: 280)
                .frame(maxHeight: .infinity, alignment: .top)
                .panel()
                .disabled(busy)
                .opacity(busy ? 0.5 : 1)
            }
        }
        .onAppear { model.open() }
        .animation(.easeOut(duration: 0.2), value: model.phase)
        .animation(.easeOut(duration: 0.2), value: model.writesWords)
    }

    private var busy: Bool { model.phase == .recording || model.phase == .saving || model.phase == .asking }

    private var headline: String {
        switch model.phase {
        case .idle: return model.refused ? "The microphone is off" : model.microphones.isEmpty ? "No microphone found" : "Ready to record"
        case .asking: return "Waiting for your answer"
        case .recording: return "Recording · " + Recording.clock(Double(model.seconds))
        case .saving: return "Saving"
        case .saved(_, let bytes, let length):
            if case .working = model.words { return "Writing out the words" }
            return "Saved · \(Recording.clock(length)) · \(Bytes.text(bytes))"
        case .failed: return "That did not work"
        }
    }

    private var tone: UInt32 {
        switch model.phase {
        case .recording, .failed: return Look.bad
        case .idle: return model.refused ? Look.bad : color
        default: return color
        }
    }

    private var progress: Double? {
        if case .saved = model.phase, case .working(let fraction) = model.words { return fraction }
        return nil
    }

    private var stage: some View {
        GeometryReader { area in
            // With room to spare, everything in lights is drawn larger.
            parts(roomy: area.size.height >= 500)
                .frame(width: area.size.width, height: area.size.height)
        }
    }

    private func parts(roomy: Bool) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            clock(pitch: roomy ? 13 : 10)
                .padding(.bottom, roomy ? 36 : 28)
            TakeWave(bars: bars, live: model.phase == .recording, color: color, rows: roomy ? 21 : 15)
                .padding(.bottom, 16)
            TakeMeter(level: model.level, peak: model.peak, live: model.phase == .recording, color: color)
                .opacity(metered ? 1 : 0)
                .padding(.bottom, 26)
            switch model.phase {
            case .recording:
                let verdict = Levels.verdict(model.peak)
                detail(verdict.prefix(1) + verdict.dropFirst().lowercased(), bad: verdict == "TOO LOUD")
                QuietButton(title: "Stop", symbol: "stop.fill") { model.stop() }
                    .keyboardShortcut(.defaultAction)
            case .saving:
                detail("Finishing the file")
                QuietButton(title: "Stop", symbol: "stop.fill") {}
                    .opacity(0.4)
                    .disabled(true)
            case .saved(let file, _, _):
                detail(file.lastPathComponent)
                HStack(spacing: 10) {
                    QuietButton(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    MainButton(title: "Record again") { model.start() }
                }
                remark
                    .padding(.top, 14)
            case .failed(let why):
                detail(why, bad: true)
                MainButton(title: "Try again", enabled: !model.microphones.isEmpty) { model.start() }
            case .idle, .asking:
                detail(model.microphones.isEmpty ? "Plug in a microphone to record." : model.refused ? "Allow the microphone in System Settings, then press Start."
                    : "macOS asks the first time whether \(Look.name) may use the microphone.")
                MainButton(title: "Start", enabled: model.phase == .idle && !model.microphones.isEmpty) { model.start() }
                    .keyboardShortcut(.defaultAction)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
    }

    /// A menu when there is more than one microphone to choose from, and otherwise just its name.
    @ViewBuilder private var pick: some View {
        if model.microphones.count > 1 {
            MenuPick(choices: model.microphones, value: $model.microphone)
        } else {
            Text(model.microphones.first?.1 ?? "No microphone found")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(model.microphones.isEmpty ? Ink.faint : Ink.primary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 34)
                .panel(radius: 11, fill: Color.black.opacity(0.4))
        }
    }

    /// The meter has its place before and during a take. After one it has nothing to show.
    private var metered: Bool {
        switch model.phase {
        case .saved, .failed: return false
        default: return true
        }
    }

    /// The take as columns of loudness: the last few seconds while recording, and all of it afterwards.
    private var bars: [Double]? {
        switch model.phase {
        case .recording: return model.recent
        case .saved: return model.take
        default: return nil
        }
    }

    /// The clock, with a light beside it that beats while recording.
    @ViewBuilder private func clock(pitch: Double) -> some View {
        switch model.phase {
        case .recording:
            HStack(spacing: pitch * 3) {
                TakeLight(lit: model.seconds % 2 == 0, pitch: pitch)
                DotLine(text: Recording.clock(Double(model.seconds)), color: Look.bad, pitch: pitch, glow: 0.8)
            }
        case .saved(_, _, let length):
            DotLine(text: Recording.clock(length), color: color, pitch: pitch, glow: 0.8)
        default:
            DotLine(text: "0:00", color: color, pitch: pitch, glow: 0.3)
                .opacity(0.5)
        }
    }

    /// What has become of the words of the take, under the buttons.
    @ViewBuilder private var remark: some View {
        switch model.words {
        case .none:
            EmptyView()
        case .working:
            note("Writing out what was said…")
        case .saved(let file, let count):
            HStack(spacing: 8) {
                note("\(count) saved beside it as \(file.lastPathComponent)")
                PaneButton(title: "Show") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
        case .failed(let why):
            note(why)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Ink.secondary)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func detail<Words: StringProtocol>(_ text: Words, bad: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(bad ? Ink.bad : Ink.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .truncationMode(.middle)
            .frame(maxWidth: 420)
            .padding(.bottom, 18)
    }
}

/// A round red light made of dots, bright on one beat and dim on the next.
private struct TakeLight: View {
    let lit: Bool
    let pitch: Double

    /// A disc seven dots across.
    private static let cells: [UInt8] = (0..<49).map { index in
        let x = Double(index % 7) - 3, y = Double(index / 7) - 3
        return x * x + y * y <= 10.5 ? 255 : 0
    }

    var body: some View {
        DotPicture(spec: DotSpec(columns: 7, rows: 7, pitch: pitch, cells: TakeLight.cells, color: Look.bad, glow: 0.9))
            .opacity(lit ? 1 : 0.25)
            .animation(.easeInOut(duration: 0.6), value: lit)
    }
}

/// The loudness of a take as columns of dots, each lit from the middle outwards as far as it was
/// loud. While recording the newest moment is at the right and the rest slides away to the left.
/// Every column is one of a handful of ready-made pictures, so sound moving through costs next to nothing.
private struct TakeWave: View {
    /// Each moment's loudness from 0 to 1. Nil shows the dots at rest.
    let bars: [Double]?
    /// True while recording: only the latest moments are shown, as many as fit.
    let live: Bool
    let color: UInt32
    /// How many dots tall: an odd number, so that there is a middle row.
    let rows: Int

    private static let pitch = 6.0

    var body: some View {
        GeometryReader { area in
            let count = max(Int(area.size.width / Self.pitch), 8)
            let reaches = reaches(count)
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    DotPicture(spec: Self.column(reaches[index], rows, color))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: CGFloat(rows) * Self.pitch)
    }

    /// How many dots each column lights either side of its middle one. -1 lights none at all.
    private func reaches(_ count: Int) -> [Int] {
        guard let bars else { return Array(repeating: -1, count: count) }
        let half = rows / 2
        let shown = live ? Array(bars.suffix(count)) : Recorder.bars(bars, count)
        let empty = Array(repeating: -1, count: max(count - shown.count, 0))
        return empty + shown.map { Int(($0 * Double(half)).rounded()) }
    }

    private static func column(_ reach: Int, _ rows: Int, _ color: UInt32) -> DotSpec {
        var cells = [UInt8](repeating: 0, count: rows)
        let middle = rows / 2
        if reach >= 0 {
            for row in (middle - min(reach, middle))...(middle + min(reach, middle)) { cells[row] = 255 }
        }
        return DotSpec(columns: 1, rows: rows, pitch: pitch, cells: cells, color: color, glow: 0.5, rest: true)
    }
}

/// The microphone's level: a row of lights that fills with the sound, the last few in red for too
/// loud, and one light left hanging where the loudest moment reached.
private struct TakeMeter: View {
    let level: Double
    let peak: Double
    let live: Bool
    let color: UInt32

    private static let pitch = 6.0, rows = 3

    var body: some View {
        GeometryReader { area in
            // A light is two dots wide, with one dot of room before the next.
            let count = max(Int((area.size.width + Self.pitch) / (3 * Self.pitch)), 4)
            let lit = live ? Levels.lit(level, of: count) : 0
            let mark = live ? Levels.lit(peak, of: count) - 1 : -1
            // The top tenth is too loud.
            let hot = count - max(count / 10, 1)
            HStack(spacing: Self.pitch) {
                ForEach(0..<count, id: \.self) { index in
                    let on = index < lit || index == mark
                    DotPicture(spec: DotSpec(
                        columns: 2, rows: Self.rows, pitch: Self.pitch, cells: on ? [UInt8](repeating: 255, count: 2 * Self.rows) : [],
                        color: index >= hot ? Look.bad : color, glow: 0.45, rest: true
                    ))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: CGFloat(Self.rows) * Self.pitch)
    }
}
