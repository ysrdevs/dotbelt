import Combine
import Foundation

/// Focus Timer: a countdown of so many minutes. It carries on while other tools are used, and it goes
/// by the clock, so a Mac that slept in the middle still ends it at the right moment.
final class Countdown: ObservableObject {
    static let shared = Countdown()
    static let info = ToolInfo(
        id: "focus-timer", name: "Focus Timer", summary: "Count down a stretch of focus, or a break.",
        group: .mac, symbol: "timer",
        words: ["pomodoro", "countdown", "stopwatch", "alarm", "break", "work", "minutes", "clock", "concentrate", "study", "egg"]
    )

    /// The lengths on offer, in minutes.
    static let lengths = [5, 10, 15, 20, 25, 30, 45, 60, 90]

    /// A length as the menu words it: "25 minutes", "1 hour", "1 hour 30".
    static func name(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) minute\(minutes == 1 ? "" : "s")" }
        let hours = "\(minutes / 60) hour\(minutes / 60 == 1 ? "" : "s")"
        return minutes % 60 == 0 ? hours : "\(hours) \(minutes % 60)"
    }

    enum Phase: Equatable {
        case idle, running, paused, done
    }

    @Published private(set) var phase = Phase.idle
    /// The whole length of the countdown, in seconds.
    @Published private(set) var length = 0.0
    /// The moment it reaches nothing, while it is running.
    @Published private(set) var ends: Date?
    /// How many have run to the end since the app started.
    @Published private(set) var finished = 0
    /// Whether the Mac is kept awake while it counts.
    @Published private(set) var keepsAwake = false

    /// Called when a countdown runs out: the place for a sound.
    var rang: () -> Void = {}

    /// The seconds left while it is paused.
    private var held = 0.0
    private var timer: Timer?
    /// Its own request to the Mac, apart from Keep Awake's.
    private let awake: Awake
    /// True when a state is only being shown for a picture.
    private var posed = false

    init(reason: String = "\(Look.name) Focus Timer") {
        awake = Awake(reason: reason)
    }

    /// True from Start until the end or Reset, paused or not.
    var counting: Bool { phase == .running || phase == .paused }

    func start(minutes: Int, awake: Bool = false) {
        start(seconds: Double(minutes) * 60, awake: awake)
    }

    /// Starts a countdown of this length. `awake` keeps the Mac from sleeping until it ends.
    func start(seconds: Double, awake: Bool = false) {
        reset()
        guard seconds > 0 else { return }
        length = seconds
        keepsAwake = awake
        run(seconds)
    }

    /// Holds the countdown where it is. The Mac may sleep meanwhile.
    func pause() {
        guard phase == .running else { return }
        held = left()
        halt()
        phase = .paused
    }

    func resume() {
        guard phase == .paused else { return }
        run(held)
    }

    /// Back to the start, with nothing counting.
    func reset() {
        halt()
        posed = false
        held = 0
        length = 0
        keepsAwake = false
        if phase != .idle { phase = .idle }
    }

    private func run(_ seconds: Double) {
        let ends = Date().addingTimeInterval(seconds)
        self.ends = ends
        phase = .running
        let timer = Timer(fire: ends, interval: 0, repeats: false) { [weak self] _ in self?.finish() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // The Mac is told the length too, so it is let go on time whatever happens here.
        if keepsAwake { awake.start(seconds: seconds, screen: false) }
    }

    private func halt() {
        timer?.invalidate()
        timer = nil
        ends = nil
        if awake.on { awake.stop() }
    }

    private func finish() {
        guard phase == .running else { return }
        halt()
        held = 0
        finished += 1
        phase = .done
        rang()
    }

    /// The seconds left: the whole length before it starts, and nothing once it is done.
    func left(at now: Date = Date()) -> Double {
        switch phase {
        case .idle: return length
        case .running: return posed ? held : max(ends?.timeIntervalSince(now) ?? 0, 0)
        case .paused: return held
        case .done: return 0
        }
    }

    /// How much of it has gone by, from 0 to 1.
    func share(at now: Date = Date()) -> Double {
        guard length > 0, phase != .idle else { return 0 }
        return min(max(1 - left(at: now) / length, 0), 1)
    }

    /// Seconds as a countdown shows them, "24:59" or "1:30:00". A second is shown until it is wholly
    /// used up, so the clock reads 0:00 only at the end.
    static func clock(_ seconds: Double) -> String {
        Awake.clock(max((seconds - 0.02).rounded(.up), 0))
    }

    /// What the display at the top of the page reads.
    func headline(at now: Date = Date()) -> String {
        switch phase {
        case .idle: return "Press start"
        case .running: return "Focus · \(Countdown.clock(left(at: now))) left"
        case .paused: return "Paused · \(Countdown.clock(held)) left"
        case .done: return "Time is up"
        }
    }

    /// Shows the page as it would be part of the way through, for a picture. Nothing counts and the
    /// Mac is asked nothing.
    func pose(_ phase: Phase, length: Double, left: Double, finished: Int = 0) {
        reset()
        posed = true
        self.length = length
        held = left
        self.finished = finished
        self.phase = phase
    }
}
