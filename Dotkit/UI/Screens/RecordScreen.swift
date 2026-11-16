import ScreenCaptureKit
import SwiftUI

/// One screen recording: choosing what to record with macOS's own picker, recording it straight into a
/// video file, and stopping. The recording carries on while other tools are used.
final class RecordModel: NSObject, ObservableObject {
    static let shared = RecordModel()

    enum Phase: Equatable {
        case idle
        case choosing
        case recording(Date)
        case saving
        case saved(URL, Int64, Double)
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle
    /// The width and height being recorded, in pixels.
    @Published private(set) var size = ""
    /// How large the file has grown.
    @Published private(set) var bytes: Int64 = 0

    @Published var pointer = true
    @Published var clicks = false
    @Published var sound = true
    @Published var voice = false
    @Published var rate = "60"

    private var stream: SCStream?
    /// The part of macOS that writes the video file. Kept as a plain object because its type is newer
    /// than the oldest macOS the app runs on.
    private var writer: AnyObject?
    private var place: URL?
    private var began = Date()
    private var ticker: Timer?
    private var whenDone: (() -> Void)?
    private let unused = Unused()

    /// Recording straight to a file came with macOS 15.
    static var possible: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    /// The name a recording begun at `date` is given: "Recording 2026-11-15 21.40.12".
    static func name(at date: Date, in zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "Recording " + format.string(from: date)
    }

    /// A length of time as a clock shows it: "0:07", "12:40", "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let whole = max(Int(seconds), 0), hours = whole / 3600, minutes = whole % 3600 / 60, rest = whole % 60
        let tail = (rest < 10 ? "0" : "") + String(rest)
        return hours > 0 ? "\(hours):" + (minutes < 10 ? "0" : "") + "\(minutes):" + tail : "\(minutes):" + tail
    }

    /// Opens macOS's picker of screens, windows and apps. Nothing is recorded until one is chosen there.
    func choose() {
        guard RecordModel.possible, phase != .choosing, !isRecording, phase != .saving else { return }
        phase = .choosing
        let picker = SCContentSharingPicker.shared
        var how = SCContentSharingPickerConfiguration()
        how.allowedPickerModes = [.singleDisplay, .singleWindow, .singleApplication]
        // Recording this window would only show the clock counting.
        how.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap { $0 }
        picker.defaultConfiguration = how
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    func stop() {
        guard isRecording, let stream else { return }
        phase = .saving
        stream.stopCapture { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                // The writer says when the file is whole. If it never began, there is no file to wait for.
                if let error, self.phase == .saving, self.writer == nil { self.fail(error) }
            }
        }
    }

    /// Stops a recording that is under way and calls back when its file is whole, so that quitting
    /// does not leave a video that will not play. Calls back at once when nothing is being recorded.
    func finish(then done: @escaping () -> Void) {
        guard isRecording else { return done() }
        whenDone = done
        stop()
        // Should macOS never answer, the app must still be able to quit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.answer() }
    }

    func reset() {
        guard !isRecording, phase != .saving, phase != .choosing else { return }
        phase = .idle
    }

    private func answer() {
        let done = whenDone
        whenDone = nil
        done?()
    }

    private func begin(_ filter: SCContentFilter) {
        guard #available(macOS 15.0, *), phase == .choosing else { return }
        let scale = CGFloat(filter.pointPixelScale)
        // Video sizes have to be even.
        let width = max(Int(filter.contentRect.width * scale) / 2 * 2, 2), height = max(Int(filter.contentRect.height * scale) / 2 * 2, 2)
        let how = SCStreamConfiguration()
        how.width = width
        how.height = height
        how.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Int(rate) ?? 60))
        how.showsCursor = pointer
        how.showMouseClicks = pointer && clicks
        how.capturesAudio = sound
        how.excludesCurrentProcessAudio = true
        how.captureMicrophone = voice
        how.queueDepth = 6

        let folder = Destination.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date()
        var file = folder.appendingPathComponent(RecordModel.name(at: now) + ".mp4")
        var count = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent(RecordModel.name(at: now) + " \(count).mp4")
            count += 1
        }

        let stream = SCStream(filter: filter, configuration: how, delegate: self)
        let target = SCRecordingOutputConfiguration()
        target.outputURL = file
        target.outputFileType = .mp4
        target.videoCodecType = .h264
        let writer = SCRecordingOutput(configuration: target, delegate: self)
        do {
            try stream.addRecordingOutput(writer)
            // The frames are also handed to something that takes them and lets them go, so that the
            // stream always has a taker.
            try stream.addStreamOutput(unused, type: .screen, sampleHandlerQueue: unused.queue)
        } catch {
            return fail(error)
        }
        self.stream = stream
        self.writer = writer
        place = file
        size = "\(width) × \(height)"
        bytes = 0
        stream.startCapture { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error { return self.fail(error) }
                self.began = Date()
                self.phase = .recording(self.began)
                self.ticker?.invalidate()
                self.ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.measure() }
            }
        }
    }

    private func measure() {
        guard #available(macOS 15.0, *), isRecording, let writer = writer as? SCRecordingOutput else { return }
        bytes = Int64(writer.recordedFileSize)
    }

    private func close() {
        ticker?.invalidate()
        ticker = nil
        stream = nil
        writer = nil
        SCContentSharingPicker.shared.isActive = false
        SCContentSharingPicker.shared.remove(self)
    }

    private func fail(_ error: Error) {
        close()
        if let place { try? FileManager.default.removeItem(at: place) }
        place = nil
        let denied = (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == SCStreamError.userDeclined.rawValue
        phase = .failed(denied ? "macOS did not allow the recording. Allow \(Look.name) under Screen & System Audio Recording in System Settings." : "The recording could not be made.")
        answer()
    }

    fileprivate func saved() {
        let length = Date().timeIntervalSince(began)
        close()
        if let place, place.bytes > 0 {
            phase = .saved(place, place.bytes, length)
        } else {
            phase = .failed("The recording could not be saved.")
        }
        place = nil
        answer()
    }

    /// Shows the page as it looks part of the way through, for a picture. Nothing is recorded.
    func pretend(_ what: String) {
        size = "2560 × 1440"
        switch what {
        case "recording":
            began = Date().addingTimeInterval(-83)
            bytes = 18_400_000
            phase = .recording(began)
        case "saved":
            phase = .saved(Destination.folder.appendingPathComponent("Recording 2026-11-15 21.40.12.mp4"), 31_900_000, 147)
        default:
            break
        }
    }
}

/// Takes the frames of a recording and lets them go.
private final class Unused: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label: "recording.unused", qos: .utility)

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}
}

extension RecordModel: SCContentSharingPickerObserver {
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async {
            guard self.phase == .choosing else { return }
            self.close()
            self.phase = .idle
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        DispatchQueue.main.async { self.begin(filter) }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async { self.fail(error) }
    }
}

extension RecordModel: SCStreamDelegate {
    /// The recording was ended from outside the app, such as from the menu bar.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            guard self.isRecording else { return }
            self.phase = .saving
            // The writer normally says when the file is whole. If it does not, what is there is kept.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if self.phase == .saving { self.saved() }
            }
        }
    }
}

@available(macOS 15.0, *)
extension RecordModel: SCRecordingOutputDelegate {
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async {
            if self.phase == .saving || self.isRecording { self.saved() }
        }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        DispatchQueue.main.async { self.fail(error) }
    }
}

/// Record Screen: a clock in lights, what to include, and one button.
struct RecordScreen: View {
    @ObservedObject private var model = RecordModel.shared
    private let color = ToolGroup.media.color

    var body: some View {
        VStack(spacing: 14) {
            if case .recording(let began) = model.phase {
                TimelineView(.periodic(from: began, by: 1)) { moment in
                    DotDisplay(text: "Recording · " + RecordModel.clock(moment.date.timeIntervalSince(began)), color: Look.bad)
                }
            } else {
                DotDisplay(text: headline, color: failed ? Look.bad : color)
            }
            HStack(alignment: .top, spacing: 14) {
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .panel()
                VStack(alignment: .leading, spacing: 16) {
                    Heading(text: "Include")
                    Switch(label: "The pointer", isOn: $model.pointer, tint: Color(hex: color))
                    Switch(label: "Clicks, as rings", isOn: $model.clicks, tint: Color(hex: color))
                        .disabled(!model.pointer)
                        .opacity(model.pointer ? 1 : 0.4)
                    Switch(label: "The Mac's sound", isOn: $model.sound, tint: Color(hex: color))
                    Switch(label: "Your microphone", isOn: $model.voice, tint: Color(hex: color))
                    VStack(alignment: .leading, spacing: 8) {
                        ControlLabel(text: "Frames a second")
                        Segmented(choices: [("30", "30"), ("60", "60")], value: $model.rate)
                    }
                    .padding(.top, 4)
                    Spacer(minLength: 0)
                    Text("Saved as MP4 in \(Destination.label).")
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(width: 264)
                .frame(maxHeight: .infinity, alignment: .top)
                .panel()
                .disabled(busy)
                .opacity(busy ? 0.5 : 1)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.phase)
        .onAppear {
            if let what = ProcessInfo.processInfo.environment["DOTKIT_RECORD"] { model.pretend(what) }
        }
    }

    private var busy: Bool { model.isRecording || model.phase == .saving || model.phase == .choosing }

    private var failed: Bool {
        if case .failed = model.phase { return true }
        return !RecordModel.possible
    }

    private var headline: String {
        guard RecordModel.possible else { return "Needs macOS 15" }
        switch model.phase {
        case .idle: return "Ready to record"
        case .choosing: return "Choose what to record"
        case .recording: return "Recording"
        case .saving: return "Saving"
        case .saved(_, let bytes, let length): return "Saved · \(RecordModel.clock(length)) · \(Bytes.text(bytes))"
        case .failed: return "That did not work"
        }
    }

    @ViewBuilder private var stage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            clock
                .padding(.bottom, 26)
            switch model.phase {
            case .recording:
                detail("\(model.size) · \(Bytes.text(model.bytes))")
                QuietButton(title: "Stop", symbol: "stop.fill") { model.stop() }
                    .keyboardShortcut(.defaultAction)
            case .saving:
                detail("Finishing the file")
            case .saved(let file, _, _):
                detail(file.lastPathComponent)
                HStack(spacing: 10) {
                    QuietButton(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    MainButton(title: "Record again") { model.choose() }
                }
            case .failed(let why):
                detail(why)
                MainButton(title: "Try again") { model.choose() }
            case .idle, .choosing:
                detail(RecordModel.possible ? "macOS asks which screen, window or app. Nothing is recorded until you choose." : "Recording needs macOS 15 or later.")
                MainButton(title: "Choose what to record…", enabled: RecordModel.possible && model.phase == .idle) { model.choose() }
                    .keyboardShortcut(.defaultAction)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 30)
    }

    /// The clock, with a light beside it that beats while recording.
    @ViewBuilder private var clock: some View {
        if case .recording(let began) = model.phase {
            TimelineView(.periodic(from: began, by: 1)) { moment in
                let seconds = moment.date.timeIntervalSince(began)
                HStack(spacing: 26) {
                    RecordLight(lit: Int(seconds) % 2 == 0)
                    DotLine(text: RecordModel.clock(seconds), color: Look.bad, pitch: 9, glow: 0.8)
                }
            }
        } else if case .saved(_, _, let length) = model.phase {
            DotLine(text: RecordModel.clock(length), color: color, pitch: 9, glow: 0.8)
        } else {
            DotLine(text: "0:00", color: color, pitch: 9, glow: 0.3)
                .opacity(0.5)
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(Ink.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 380)
            .padding(.bottom, 20)
    }
}

/// A round red light made of dots, bright on one beat and dim on the next.
private struct RecordLight: View {
    let lit: Bool

    /// A disc seven dots across.
    private static let cells: [UInt8] = (0..<49).map { index in
        let x = Double(index % 7) - 3, y = Double(index / 7) - 3
        return x * x + y * y <= 10.5 ? 255 : 0
    }

    var body: some View {
        DotPicture(spec: DotSpec(columns: 7, rows: 7, pitch: 9, cells: RecordLight.cells, color: Look.bad, glow: 0.9))
            .opacity(lit ? 1 : 0.25)
            .animation(.easeInOut(duration: 0.6), value: lit)
    }
}
