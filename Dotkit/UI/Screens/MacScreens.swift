import SwiftUI

/// Keep Awake: one big switch, how long for, and whether the screen stays on too.
struct AwakeScreen: View {
    @ObservedObject private var awake = Awake.shared
    @State private var minutes = "60"
    @State private var screen = true
    private let color = ToolGroup.mac.color

    private let lengths = [("15", "15 minutes"), ("30", "30 minutes"), ("60", "1 hour"), ("120", "2 hours"), ("240", "4 hours"), ("0", "Until I stop it")]

    var body: some View {
        VStack(spacing: 14) {
            if awake.on, awake.until != nil {
                TimelineView(.periodic(from: .now, by: 1)) { moment in
                    DotDisplay(text: "Awake · \(awake.remaining(at: moment.date) ?? "") left", color: color)
                }
            } else {
                DotDisplay(text: awake.on ? "Awake until you stop it" : "Sleeping as usual", color: awake.on ? color : 0xE8E9EE)
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ZStack {
                    DotIcon(symbol: "cup.and.saucer.fill", color: color, pitch: 6, glow: 0.3)
                        .opacity(awake.on ? 0 : 0.45)
                    DotIcon(symbol: "cup.and.saucer.fill", color: color, pitch: 6, glow: 1, rest: false)
                        .opacity(awake.on ? 1 : 0)
                }
                .padding(.bottom, 30)
                VStack(alignment: .leading, spacing: 14) {
                    ControlLabel(text: "Keep this Mac awake for")
                    MenuPick(choices: lengths, value: $minutes)
                    Switch(label: "Keep the screen on too", isOn: $screen, tint: Color(hex: color))
                }
                .frame(width: 320)
                .disabled(awake.on)
                .opacity(awake.on ? 0.5 : 1)
                .padding(.bottom, 22)
                if awake.on {
                    QuietButton(title: "Let it sleep") { awake.stop() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    MainButton(title: "Keep awake") { awake.start(minutes: Int(minutes).flatMap { $0 > 0 ? $0 : nil }, screen: screen) }
                        .keyboardShortcut(.defaultAction)
                }
                Text("Nothing in System Settings is changed, and it ends when \(Look.name) quits.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
                    .padding(.top, 22)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel()
        }
        .animation(.easeOut(duration: 0.25), value: awake.on)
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
