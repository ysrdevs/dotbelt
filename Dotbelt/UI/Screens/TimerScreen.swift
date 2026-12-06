import SwiftUI

/// Focus Timer: a length, a large clock counting down, and a sound at the end.
///
/// A trial run counts nothing and makes no sound. DOTBELT_TIMER shows the page as it is at some
/// moment: "running" part of the way through 25 minutes, "paused" the same but held, "done" at the end.
struct TimerScreen: View {
    @ObservedObject private var timer = Countdown.shared
    @State private var minutes = TimerScreen.kept("focusTimerMinutes", "25")
    @State private var awake = TimerScreen.trial ? true : UserDefaults.standard.bool(forKey: "focusTimerAwake")
    @State private var sound = TimerScreen.trial ? true : UserDefaults.standard.object(forKey: "focusTimerSound") as? Bool ?? true
    private let color = ToolGroup.mac.color

    private static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil
    private static let pose = ProcessInfo.processInfo.environment["DOTBELT_TIMER"] ?? ""
    private static let lengths = Countdown.lengths.map { (String($0), Countdown.name(minutes: $0)) }

    private static func kept(_ key: String, _ start: String) -> String {
        let stored = trial ? nil : UserDefaults.standard.string(forKey: key)
        return stored.flatMap { value in lengths.contains { $0.0 == value } ? value : nil } ?? start
    }

    var body: some View {
        VStack(spacing: 14) {
            if let ends = timer.ends, timer.phase == .running {
                // Ticks fall on whole seconds left, so the clock turns over exactly when it should.
                TimelineView(.periodic(from: ends.addingTimeInterval(-timer.length.rounded(.up)), by: 1)) { moment in
                    DotDisplay(text: timer.headline(at: moment.date), color: color, progress: timer.share(at: moment.date))
                }
            } else {
                DotDisplay(
                    text: timer.headline(), color: timer.phase == .idle ? 0xE8E9EE : color,
                    progress: timer.phase == .idle ? nil : timer.share()
                )
            }
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                clock
                    .frame(height: 70)
                    .padding(.bottom, 30)
                VStack(alignment: .leading, spacing: 12) {
                    ControlLabel(text: "Count down")
                    MenuPick(choices: Self.lengths, value: $minutes)
                    Switch(label: "Play a sound at the end", isOn: $sound, tint: Color(hex: color))
                        .padding(.top, 2)
                    Switch(label: "Keep this Mac awake meanwhile", isOn: $awake, tint: Color(hex: color))
                }
                .frame(width: 320)
                .disabled(timer.counting)
                .opacity(timer.counting ? 0.5 : 1)
                .padding(.bottom, 20)
                HStack(spacing: 10) {
                    switch timer.phase {
                    case .idle, .done:
                        MainButton(title: timer.phase == .done ? "Start again" : "Start") { start() }
                            .keyboardShortcut(.defaultAction)
                    case .running:
                        QuietButton(title: "Pause") { timer.pause() }
                            .keyboardShortcut(.defaultAction)
                        QuietButton(title: "Reset") { timer.reset() }
                    case .paused:
                        MainButton(title: "Resume") { timer.resume() }
                            .keyboardShortcut(.defaultAction)
                        QuietButton(title: "Reset") { timer.reset() }
                    }
                }
                Text(footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
                    .padding(.top, 20)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel()
        }
        .animation(.easeOut(duration: 0.2), value: timer.phase)
        .onAppear { arrive() }
        .onChange(of: minutes) { _, new in
            keep(new, "focusTimerMinutes")
            // A new length after the end clears the 0:00 left standing.
            if timer.phase == .done { timer.reset() }
        }
        .onChange(of: awake) { _, new in keep(new, "focusTimerAwake") }
        .onChange(of: sound) { _, new in keep(new, "focusTimerSound") }
    }

    /// The time left in large dots: dim before it starts, lit while it counts.
    @ViewBuilder private var clock: some View {
        switch timer.phase {
        case .idle:
            DotLine(text: Countdown.clock(Double(Int(minutes) ?? 0) * 60), color: 0x55575E, pitch: 10, glow: 0)
        case .running:
            if let ends = timer.ends {
                TimelineView(.periodic(from: ends.addingTimeInterval(-timer.length.rounded(.up)), by: 1)) { moment in
                    DotLine(text: Countdown.clock(timer.left(at: moment.date)), color: color, pitch: 10)
                }
            } else {
                DotLine(text: Countdown.clock(timer.left()), color: color, pitch: 10)
            }
        case .paused:
            DotLine(text: Countdown.clock(timer.left()), color: color, pitch: 10, glow: 0.25)
                .opacity(0.6)
        case .done:
            DotLine(text: Countdown.clock(0), color: color, pitch: 10)
        }
    }

    private var footnote: String {
        let carries = "It carries on while you use other tools, and ends when \(Look.name) quits."
        return timer.finished > 0 ? "\(timer.finished) finished so far. \(carries)" : carries
    }

    private func start() {
        guard !Self.trial, let minutes = Int(minutes) else { return }
        TimerBell.arm()
        timer.start(minutes: minutes, awake: awake)
    }

    private func arrive() {
        guard Self.trial else { return }
        switch Self.pose {
        case "running": timer.pose(.running, length: 1500, left: 1104, finished: 2)
        case "paused": timer.pose(.paused, length: 1500, left: 1104, finished: 2)
        case "done": timer.pose(.done, length: 1500, left: 0, finished: 3)
        default: break
        }
    }

    private func keep(_ value: Any, _ key: String) {
        if !Self.trial { UserDefaults.standard.set(value, forKey: key) }
    }
}

/// What happens when a countdown runs out: a sound, if it was asked for, and the Dock icon asks to be
/// looked at when another app is in front. Nothing is shown over other apps and macOS asks no question.
enum TimerBell {
    private static var armed = false

    static func arm() {
        guard !armed else { return }
        armed = true
        Countdown.shared.rang = {
            if UserDefaults.standard.object(forKey: "focusTimerSound") as? Bool ?? true {
                NSSound(named: "Glass")?.play()
            }
            NSApp.requestUserAttention(.informationalRequest)
        }
    }
}
