import SwiftUI

/// Keep Awake: one big switch, how long for or for which app, and whether the screen stays on too.
///
/// A trial run asks nothing of the Mac and lists made-up apps. DOTBELT_AWAKE shows the page as it is
/// at some moment: "timed" part of the way through an hour, "app" while it waits for an app, "quit"
/// just after that app has gone.
struct AwakeScreen: View {
    @ObservedObject private var awake = Awake.shared
    @State private var length = "60"
    @State private var screen = true
    @State private var apps: [Awake.Guest] = []
    @State private var app = ""
    private let color = ToolGroup.mac.color

    private static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil
    private static let pose = ProcessInfo.processInfo.environment["DOTBELT_AWAKE"] ?? ""
    /// In a trial run the clock stands still, so a picture reads the same each time.
    private static let still = Date()

    private let lengths = [
        ("15", "For 15 minutes"), ("30", "For 30 minutes"), ("60", "For 1 hour"), ("120", "For 2 hours"), ("240", "For 4 hours"),
        ("0", "Until I stop it"), ("app", "While an app is running"),
    ]

    var body: some View {
        VStack(spacing: 14) {
            if awake.on, awake.until != nil {
                TimelineView(.periodic(from: .now, by: 1)) { moment in
                    DotDisplay(text: awake.headline(at: Self.trial ? Self.still : moment.date), color: color)
                }
            } else {
                DotDisplay(text: awake.headline(), color: awake.on ? color : 0xE8E9EE)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ZStack {
                    DotIcon(symbol: "cup.and.saucer.fill", color: color, pitch: 6, glow: 0.3)
                        .opacity(awake.on ? 0 : 0.45)
                    DotIcon(symbol: "cup.and.saucer.fill", color: color, pitch: 6, glow: 1, rest: false)
                        .opacity(awake.on ? 1 : 0)
                }
                .padding(.bottom, 26)
                VStack(alignment: .leading, spacing: 12) {
                    ControlLabel(text: "Keep this Mac awake")
                    MenuPick(choices: lengths, value: $length)
                    if length == "app" {
                        if apps.isEmpty {
                            Text("No other app is open")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Ink.faint)
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .frame(height: 34)
                                .panel(radius: 11, fill: Color.black.opacity(0.4))
                        } else {
                            MenuPick(choices: apps.map { (String($0.pid), $0.name) }, value: $app)
                        }
                    }
                    Switch(label: "Keep the screen on too", isOn: $screen, tint: Color(hex: color))
                        .padding(.top, 2)
                }
                .frame(width: 320)
                .disabled(awake.on)
                .opacity(awake.on ? 0.5 : 1)
                .padding(.bottom, 20)
                if awake.on {
                    QuietButton(title: "Let it sleep") { awake.stop() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    MainButton(title: "Keep awake", enabled: length != "app" || chosen != nil) { start() }
                        .keyboardShortcut(.defaultAction)
                }
                Text(length == "app" ? "It lets the Mac sleep again when the app quits, or when \(Look.name) does." : "Nothing in System Settings is changed, and it ends when \(Look.name) quits.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
                    .padding(.top, 20)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel()
        }
        .animation(.easeOut(duration: 0.25), value: awake.on)
        .animation(.easeOut(duration: 0.18), value: length == "app")
        .onAppear { arrive() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in look() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in look() }
    }

    /// The app picked in the menu, if it is still open.
    private var chosen: Awake.Guest? {
        apps.first { String($0.pid) == app }
    }

    private func start() {
        guard !Self.trial else { return }
        if length == "app" {
            if let chosen { awake.start(while: chosen, screen: screen) }
        } else {
            awake.start(minutes: Int(length).flatMap { $0 > 0 ? $0 : nil }, screen: screen)
        }
    }

    /// The page has come up: it shows what is already going on, if anything is.
    private func arrive() {
        look()
        if Self.trial {
            let made = apps.first { $0.name == "Kilnframe" }
            switch Self.pose {
            case "timed": awake.pose(until: Self.still.addingTimeInterval(47 * 60 + 12))
            case "app": awake.pose(guest: made)
            case "quit": awake.pose(ended: .quit(made?.name ?? ""))
            default: break
            }
            if Self.pose == "app" || Self.pose == "quit" { app = made.map { String($0.pid) } ?? app }
        }
        if let guest = awake.guest {
            length = "app"
            app = String(guest.pid)
        } else if awake.on, awake.until == nil {
            length = "0"
        } else if case .quit = awake.ended {
            length = "app"
        }
        if awake.on { screen = awake.screen }
    }

    /// Lists the apps that are open, to choose one from. In a trial run they are made up.
    private func look() {
        if Self.trial {
            apps = Awake.guests(["Brightdock", "Fernmail", "Kilnframe", "Pixelbarn", "Podlark", "Tallygrid"].enumerated().map { Awake.Guest(pid: pid_t(900 + $0.offset), name: $0.element) })
        } else {
            apps = Awake.guests(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map {
                Awake.Guest(pid: $0.processIdentifier, name: $0.localizedName ?? "")
            })
        }
        if chosen == nil { app = apps.first.map { String($0.pid) } ?? "" }
    }
}

/// One run of the speed test and what it found.
final class SpeedModel: ObservableObject {
    static let shared = SpeedModel()

    enum Phase: Equatable {
        case idle
        case running(Date)
        case done(SpeedTest.Reading)
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle
    private var flag = StopFlag()

    func start() {
        let flag = StopFlag()
        self.flag = flag
        phase = .running(Date())
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try SpeedTest.run(stopped: { flag.isSet }) }
            DispatchQueue.main.async {
                Trial.busy = false
                guard self.flag === flag else { return }
                switch result {
                case .success(let reading): self.phase = .done(reading)
                case .failure(let error): self.phase = error is Stopped ? .idle : .failed(error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        flag.set()
    }
}

struct SpeedScreen: View {
    @ObservedObject private var model = SpeedModel.shared
    private let color = ToolGroup.mac.color

    var body: some View {
        VStack(spacing: 14) {
            switch model.phase {
            case .running(let began):
                TimelineView(.periodic(from: .now, by: 0.1)) { moment in
                    DotDisplay(
                        text: "Measuring", color: color,
                        progress: min(moment.date.timeIntervalSince(began) / SpeedTest.usual, 0.97)
                    )
                }
            case .done(let reading):
                DotDisplay(text: "↓ \(SpeedTest.short(reading.down)) · ↑ \(SpeedTest.short(reading.up)) Mbps", color: color)
            case .failed:
                DotDisplay(text: "The test did not finish", color: Look.bad)
            case .idle:
                DotDisplay(text: "Press start", color: 0xE8E9EE)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    let reading: SpeedTest.Reading? = { if case .done(let reading) = model.phase { return reading } else { return nil } }()
                    Gauge(title: "Download", value: reading.map { SpeedTest.short($0.down) }, unit: "Mbps", color: color)
                    Gauge(title: "Upload", value: reading.map { SpeedTest.short($0.up) }, unit: "Mbps", color: color)
                    Gauge(title: "Delay", value: reading?.delay.map { String(Int($0.rounded())) }, unit: "ms", color: color)
                    Gauge(title: "Under load", value: reading?.responsiveness.map { String($0) }, unit: "round trips a minute", color: color)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 30)
                if case .running = model.phase {
                    QuietButton(title: "Stop") { model.stop() }
                } else {
                    MainButton(title: model.phase == .idle ? "Start" : "Measure again") { model.start() }
                        .keyboardShortcut(.defaultAction)
                }
                Group {
                    if case .failed(let reason) = model.phase {
                        Text(reason).foregroundStyle(Ink.bad)
                    } else {
                        Text("This is Apple's own test, built into macOS. It sends and receives real data for about twenty seconds.")
                            .foregroundStyle(Ink.faint)
                    }
                }
                .font(.system(size: 11.5))
                .padding(.top, 22)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel()
        }
        .animation(.easeOut(duration: 0.2), value: model.phase)
    }
}

/// One reading in large dot numbers.
struct Gauge: View {
    let title: String
    let value: String?
    let unit: String
    let color: UInt32

    var body: some View {
        VStack(spacing: 12) {
            Heading(text: title)
            DotLine(text: value ?? "--", color: value == nil ? 0x55575E : color, pitch: 5, glow: value == nil ? 0 : 0.62)
                .frame(height: 36)
            Text(unit)
                .font(.system(size: 11.5))
                .foregroundStyle(Ink.secondary)
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .panel(radius: 16, fill: Color.black.opacity(0.4))
    }
}
