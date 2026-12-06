import AVFoundation
import SwiftUI

/// The camera and the microphone while the Camera & Mic page is showing.
///
/// A trial run never touches either and never asks to use them: it shows a drawn figure where the
/// picture goes, made-up names in the menus, a made-up level and a made-up app using the microphone.
/// DOTBELT_CAMERA=idle shows the page as it is before Start, and DOTBELT_CAMERA=off as it is when
/// access has been refused.
///
/// While the page is showing it also says who else has a microphone or a camera open. That is read
/// from macOS, which opens nothing and asks nothing.
final class CameraModel: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    static let shared = CameraModel()
    static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil
    private static let pose = ProcessInfo.processInfo.environment["DOTBELT_CAMERA"] ?? "live"

    enum Phase {
        case idle, asking, live
    }

    @Published private(set) var phase = Phase.idle
    /// The cameras and microphones there are to choose from: (what macOS calls it, its name).
    @Published private(set) var cameras: [(String, String)] = []
    @Published private(set) var microphones: [(String, String)] = []
    @Published var camera = "" {
        didSet { if camera != oldValue, phase == .live { begin() } }
    }
    @Published var microphone = "" {
        didSet { if microphone != oldValue, phase == .live { begin() } }
    }
    @Published var mirrored = true
    /// Whether a picture is coming in, and whether sound is.
    @Published private(set) var seeing = false
    @Published private(set) var hearing = false
    /// True once the person has said no to one of them.
    @Published private(set) var cameraRefused = false
    @Published private(set) var microphoneRefused = false
    /// The meter's bar and its hanging peak, in whole decibels.
    @Published private(set) var level = Levels.floor
    @Published private(set) var peak = Levels.floor
    /// The picture's width over its height.
    @Published private(set) var shape = 16.0 / 9
    /// Who else has a microphone or a camera open at this moment.
    @Published private(set) var inUse = InUse.Report()

    /// The window the page is in, so that closing it stops everything.
    weak var window: NSWindow?

    /// Made on first use, which never comes in a trial run.
    private(set) lazy var session = AVCaptureSession()
    /// Changes to the session happen here, one after another.
    private let work = DispatchQueue(label: "camera and microphone")
    private let sound = DispatchQueue(label: "microphone level")
    /// Only ever touched on the sound queue.
    private var meter = Meter()
    /// Goes up with every start and stop, so an answer that arrives late is known to be stale.
    private var turn = 0
    private var allowed = (camera: false, microphone: false)
    /// True when the answer came while another app was in front: it starts when this one is back.
    private var waiting = false
    /// True once the camera or the microphone has been switched on at all.
    private var used = false
    private var watchers: [NSObjectProtocol] = []
    /// Asks who is using what, twice a second while the page can be seen.
    private var looking: Timer?
    private let asking = DispatchQueue(label: "in use", qos: .utility)
    private var askingNow = false

    /// The page has come up. Nothing is switched on and nothing is asked: that waits for Start.
    func open() {
        if Self.trial { return standIn() }
        refresh()
        look()
        if looking == nil {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.look() }
            RunLoop.main.add(timer, forMode: .common)
            looking = timer
        }
        guard watchers.isEmpty else { return }
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, _ then: @escaping (Notification) -> Void) {
            watchers.append(center.addObserver(forName: name, object: nil, queue: .main, using: then))
        }
        // The moment the app goes to the back, the window closes or is put in the Dock, it all stops.
        watch(NSApplication.didResignActiveNotification) { [weak self] _ in
            // But not while macOS is asking whether the camera may be used, which can take the app's place in front.
            if self?.phase != .asking { self?.stop() }
        }
        watch(NSApplication.didBecomeActiveNotification) { [weak self] _ in
            if self?.waiting == true { self?.begin() }
        }
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            watch(name) { [weak self] note in
                if let self, let window = self.window, note.object as? NSWindow === window { self.stop() }
            }
        }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            watch(name) { [weak self] _ in self?.refresh() }
        }
    }

    /// The page has gone.
    func close() {
        stop()
        looking?.invalidate()
        looking = nil
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers = []
    }

    /// Lists what is plugged in. Listing does not switch anything on, and macOS does not ask about it.
    private func refresh() {
        let videos = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified
        ).devices
        let sounds = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
        ).devices
        cameras = videos.map { ($0.uniqueID, $0.localizedName) }
        microphones = sounds.map { ($0.uniqueID, $0.localizedName) }
        if !cameras.contains(where: { $0.0 == camera }) {
            camera = AVCaptureDevice.default(for: .video)?.uniqueID ?? cameras.first?.0 ?? ""
        }
        if !microphones.contains(where: { $0.0 == microphone }) {
            microphone = AVCaptureDevice.default(for: .audio)?.uniqueID ?? microphones.first?.0 ?? ""
        }
    }

    /// Reads who has a microphone or a camera open. Not while the window is out of sight, and never
    /// two readings at once.
    private func look() {
        guard !askingNow, window?.occlusionState.contains(.visible) != false else { return }
        askingNow = true
        let showing = phase == .live && seeing ? camera : nil
        asking.async {
            let report = InUse.report(InUse.read(), showing: showing)
            DispatchQueue.main.async {
                self.askingNow = false
                if self.looking != nil, self.inUse != report { self.inUse = report }
            }
        }
    }

    /// Start was pressed: ask, if macOS has not been told yet, and then switch on what was allowed.
    func start() {
        guard phase == .idle, !Self.trial else { return }
        turn += 1
        let mine = turn, wantsCamera = !cameras.isEmpty, wantsMicrophone = !microphones.isEmpty
        phase = .asking
        Self.ask(.video, wanted: wantsCamera) { [weak self] camera in
            Self.ask(.audio, wanted: wantsMicrophone) { microphone in
                DispatchQueue.main.async {
                    guard let self, self.turn == mine else { return }
                    self.cameraRefused = wantsCamera && !camera
                    self.microphoneRefused = wantsMicrophone && !microphone
                    self.allowed = (camera, microphone)
                    guard camera || microphone else { return self.phase = .idle }
                    if NSApp.isActive { self.begin() } else { self.waiting = true }
                }
            }
        }
    }

    private static func ask(_ kind: AVMediaType, wanted: Bool, then: @escaping (Bool) -> Void) {
        guard wanted else { return then(false) }
        switch AVCaptureDevice.authorizationStatus(for: kind) {
        case .authorized: then(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: kind, completionHandler: then)
        default: then(false)
        }
    }

    /// Switches on the chosen camera and microphone, or switches over to newly chosen ones.
    private func begin() {
        waiting = false
        used = true
        let mine = turn, session = self.session
        let camera = allowed.camera ? self.camera : "", microphone = allowed.microphone ? self.microphone : ""
        sound.async { self.meter = Meter() }
        work.async {
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            var picture: AVCaptureDevice?, hearing = false
            if let device = AVCaptureDevice(uniqueID: camera), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
                picture = device
            }
            if let device = AVCaptureDevice(uniqueID: microphone), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
                let output = AVCaptureAudioDataOutput()
                // Plain decimal samples, whatever form the microphone's own are in.
                output.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                ]
                output.setSampleBufferDelegate(self, queue: self.sound)
                if session.canAddOutput(output) {
                    session.addOutput(output)
                    hearing = true
                }
            }
            session.commitConfiguration()
            var shape: Double?
            if let picture {
                let size = CMVideoFormatDescriptionGetDimensions(picture.activeFormat.formatDescription)
                if size.width > 0, size.height > 0 { shape = Double(size.width) / Double(size.height) }
            }
            if picture != nil || hearing, !session.isRunning { session.startRunning() }
            DispatchQueue.main.async {
                // Stopped in the meantime: the stop is already waiting its turn behind this.
                guard self.turn == mine else { return }
                self.seeing = picture != nil
                self.hearing = hearing
                if let shape { self.shape = shape }
                if picture == nil, !hearing {
                    self.stop()
                } else {
                    self.phase = .live
                }
            }
        }
    }

    /// Switches the camera and the microphone off and lets go of them.
    func stop() {
        turn += 1
        waiting = false
        guard phase != .idle else { return }
        phase = .idle
        seeing = false
        hearing = false
        level = Levels.floor
        peak = Levels.floor
        // Even if it was still being switched on: this waits its turn behind that, and undoes it.
        guard used, !Self.trial else { return }
        let session = self.session
        work.async {
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            session.commitConfiguration()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let heard = Levels.measure(buffer) else { return }
        meter.take(loud: heard.loud, top: heard.top, at: CACurrentMediaTime())
        // Whole decibels: the screen is only told when a dot would change.
        let level = meter.level.rounded(), peak = meter.peak.rounded()
        DispatchQueue.main.async {
            guard self.phase == .live else { return }
            if self.level != level { self.level = level }
            if self.peak != peak { self.peak = peak }
        }
    }

    /// What the page shows in a trial run.
    private func standIn() {
        guard cameras.isEmpty else { return }
        cameras = [("1", "FaceTime HD Camera"), ("2", "Studio Display Camera")]
        microphones = [("1", "MacBook Pro Microphone"), ("2", "Studio Display Microphone")]
        camera = "1"
        microphone = "1"
        inUse = InUse.Report(microphone: ["Podlark"], camera: Self.pose == "live" ? .here : .elsewhere)
        switch Self.pose {
        case "idle":
            break
        case "off":
            cameraRefused = true
            microphoneRefused = true
        default:
            // A made-up voice, through the real sums: a word, and the moment after it.
            var meter = Meter()
            let word = (0..<480).map { Float(0.42 * sin(Double($0) * 0.2)) }
            let said = Levels.measure(word), after = Levels.measure(word.map { $0 / 10 })
            meter.take(loud: said.loud, top: said.top, at: 0)
            meter.take(loud: after.loud, top: after.top, at: 0.12)
            level = meter.level.rounded()
            peak = meter.peak.rounded()
            seeing = true
            hearing = true
            phase = .live
        }
    }

    /// Opens the page of System Settings where access is given back.
    func openSettings() {
        let page = cameraRefused ? "Privacy_Camera" : "Privacy_Microphone"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") { NSWorkspace.shared.open(url) }
    }
}

struct CameraScreen: View {
    @ObservedObject private var model = CameraModel.shared
    private let color = ToolGroup.mac.color

    var body: some View {
        let refused = model.cameraRefused || model.microphoneRefused
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: tone)
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 16) {
                    picture
                    LevelMeter(level: model.level, peak: model.peak, live: model.hearing, color: color)
                    inUse
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel()
                VStack(alignment: .leading, spacing: 12) {
                    Heading(text: "Camera")
                    pick(model.cameras, $model.camera, none: "No camera found")
                    Switch(label: "Mirror", isOn: $model.mirrored, tint: Color(hex: color))
                        .padding(.vertical, 4)
                    Heading(text: "Microphone")
                        .padding(.top, 8)
                    pick(model.microphones, $model.microphone, none: "No microphone found")
                    Spacer(minLength: 0)
                    if refused {
                        Text("\(Look.name) was not allowed to use \(model.cameraRefused ? (model.microphoneRefused ? "the camera or the microphone" : "the camera") : "the microphone"). Allow it in System Settings, under Privacy & Security.")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Ink.bad)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        if model.phase == .idle {
                            MainButton(title: "Start", enabled: !(model.cameras.isEmpty && model.microphones.isEmpty)) { model.start() }
                                .keyboardShortcut(.defaultAction)
                        } else {
                            QuietButton(title: "Stop") { model.stop() }
                                .keyboardShortcut(.defaultAction)
                        }
                        if refused { QuietButton(title: "Open Settings") { model.openSettings() } }
                    }
                    Text("Nothing is recorded or sent anywhere.")
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.faint)
                }
                .padding(18)
                .frame(width: 300)
                .frame(maxHeight: .infinity, alignment: .top)
                .panel()
            }
        }
        .background(WindowFinder { model.window = $0 })
        .onAppear { model.open() }
        .onDisappear { model.close() }
        .animation(.easeOut(duration: 0.2), value: model.phase)
    }

    private var headline: String {
        switch model.phase {
        case .asking:
            return "Waiting for your answer"
        case .live:
            if !model.hearing { return "Live · no microphone" }
            return "\(model.seeing ? "Live" : "Microphone only") · \(Levels.verdict(model.peak))"
        case .idle:
            if model.cameraRefused, model.microphoneRefused { return "Camera and microphone are off" }
            if model.cameraRefused { return "The camera is off" }
            if model.microphoneRefused { return "The microphone is off" }
            return "Press start"
        }
    }

    private var tone: UInt32 {
        switch model.phase {
        case .asking: return 0xE8E9EE
        case .live: return model.hearing && Levels.verdict(model.peak) == "TOO LOUD" ? Look.bad : color
        case .idle: return model.cameraRefused || model.microphoneRefused ? Look.bad : 0xE8E9EE
        }
    }

    /// Where the camera's picture goes: the picture itself when there is one, and otherwise a
    /// figure in dots, lit as a stand-in in a trial run and dim while nothing is on.
    @ViewBuilder private var picture: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.5))
            if model.phase == .live, model.seeing, !CameraModel.trial {
                CameraView(session: model.session, mirrored: model.mirrored)
                    .aspectRatio(model.shape, contentMode: .fit)
            } else {
                Figure(color: color, lit: model.phase == .live && model.seeing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Who else has the microphone or a camera, under the meter: it is there before Start is pressed,
    /// since reading it switches nothing on.
    private var inUse: some View {
        VStack(alignment: .leading, spacing: 9) {
            Heading(text: "In use now")
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                using("Microphone", model.inUse.hearing, on: model.inUse.microphone?.isEmpty == false)
                using("Camera", model.inUse.seeing, on: model.inUse.camera == .elsewhere)
            }
            Text(InUse.limit)
                .font(.system(size: 11))
                .foregroundStyle(Ink.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One answer of who is using what: a light that is on when another app has it, and the answer.
    private func using(_ what: String, _ answer: String, on: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(on ? Color(hex: color) : Color.white.opacity(0.14))
                .frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 0.5 }
            ControlLabel(text: what)
            Text(answer)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(on ? Ink.primary : Ink.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A menu when there is more than one to choose from, and otherwise just the name.
    @ViewBuilder private func pick(_ choices: [(String, String)], _ value: Binding<String>, none: String) -> some View {
        if choices.count > 1 {
            MenuPick(choices: choices, value: value)
        } else {
            Text(choices.first?.1 ?? none)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(choices.isEmpty ? Ink.faint : Ink.primary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 34)
                .panel(radius: 11, fill: Color.black.opacity(0.4))
        }
    }
}

/// A head and shoulders in dots, filling the room it is given: someone in front of a camera, lit
/// from one side. It is what the page shows where the camera's picture goes while there is none.
private struct Figure: View {
    let color: UInt32
    let lit: Bool
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { area in
            // About fifty dots from top to bottom, each a whole number of pixels.
            let pitch = min(max((area.size.height / 50 * scale).rounded(.down) / scale, 3), 9)
            let columns = max(Int(area.size.width / pitch) - 2, 8), rows = max(Int(area.size.height / pitch) - 2, 8)
            DotPicture(spec: DotSpec(
                columns: columns, rows: rows, pitch: pitch, cells: Self.cells(columns, rows), color: color,
                glow: lit ? 0.55 : 0.2, rest: true
            ))
            .opacity(lit ? 1 : 0.4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// How bright each dot is. Distances are in heights of the picture, from the middle of its top edge.
    private static func cells(_ columns: Int, _ rows: Int) -> [UInt8] {
        var cells = [UInt8](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = (Double(column) + 0.5 - Double(columns) / 2) / Double(rows), y = (Double(row) + 0.5) / Double(rows)
                /// Whether the dot is inside an oval, and how far from its middle (0) to its edge (1).
                /// A higher `square` makes the oval boxier, as shoulders are.
                func oval(_ middleY: Double, _ wide: Double, _ high: Double, square: Double = 2) -> Double? {
                    let reach = pow(pow(abs(x / wide), square) + pow(abs((y - middleY) / high), square), 1 / square)
                    return reach <= 1 ? reach : nil
                }
                // The light comes from the upper left, so that side is brighter.
                let side = 0.5 - x * 1.3
                var level = 0.0
                if let reach = oval(1.22, 0.5, 0.57, square: 3) {
                    // Shoulders, running off the bottom, darker towards the edges.
                    level = 0.3 + 0.22 * side + 0.16 * (1 - reach)
                }
                if abs(x) < 0.07, y > 0.5, y < 0.72 { level = max(level, 0.4 + 0.18 * side) }
                if let reach = oval(0.39, 0.158, 0.2) {
                    level = 0.62 + 0.36 * side + 0.14 * (1 - reach)
                }
                cells[row * columns + column] = UInt8((min(max(level, 0), 1) * 255).rounded())
            }
        }
        return cells
    }
}

/// The microphone's level: a row of lights that fills with the sound, the last few in red for too
/// loud, and one light left hanging where the loudest moment reached.
private struct LevelMeter: View {
    let level: Double
    let peak: Double
    let live: Bool
    let color: UInt32

    private static let pitch = 6.0, rows = 4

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

/// The camera's picture, as macOS draws it.
private struct CameraView: NSViewRepresentable {
    let session: AVCaptureSession
    let mirrored: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        // The one place a picture is clipped to rounded corners: it is live video, not a drawing.
        layer.cornerRadius = 12
        layer.masksToBounds = true
        view.layer = layer
        view.wantsLayer = true
        mirror(layer)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let layer = view.layer as? AVCaptureVideoPreviewLayer { mirror(layer) }
    }

    private func mirror(_ layer: AVCaptureVideoPreviewLayer) {
        guard let connection = layer.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }
}
