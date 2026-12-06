import Combine
import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac from going to sleep: for a while, until told to stop, or for as long as a chosen app
/// is running. Nothing in System Settings is changed: the Mac is asked to stay awake, and the request
/// ends when the app quits.
final class Awake: ObservableObject {
    static let shared = Awake()
    static let reason = "\(Look.name) Keep Awake"

    /// An app that is running, to stay awake for.
    struct Guest: Equatable {
        let pid: pid_t
        let name: String
    }

    /// Why it last ended by itself.
    enum End: Equatable {
        /// The time asked for was up.
        case time
        /// The app it was waiting for has quit.
        case quit(String)
    }

    @Published private(set) var on = false
    /// When it will let the Mac sleep again. Nil while on means until it is turned off, or until the app quits.
    @Published private(set) var until: Date?
    @Published private(set) var screen = false
    /// The app it is staying awake for.
    @Published private(set) var guest: Guest?
    /// Set when it ended by itself, and cleared by the next start or stop.
    @Published private(set) var ended: End?

    /// What macOS is told the request is for. It shows in `pmset -g assertions`.
    let reason: String
    private var request: IOPMAssertionID = 0
    private var timer: Timer?
    private var watch: DispatchSourceProcess?
    /// True when the page only shows a state for a picture, and nothing was asked of the Mac.
    private var posed = false

    init(reason: String = Awake.reason) {
        self.reason = reason
    }

    deinit {
        if on, !posed { IOPMAssertionRelease(request) }
    }

    /// Starts keeping the Mac awake. `minutes` nil means until `stop()`. `screen` keeps the display on
    /// as well.
    @discardableResult
    func start(minutes: Int?, screen: Bool) -> Bool {
        start(seconds: minutes.map { Double($0) * 60 }, screen: screen)
    }

    /// The same, to the second. macOS is given the length too, so the request ends on time even if
    /// this app is stuck at that moment. (A length under one second macOS ends at once.)
    @discardableResult
    func start(seconds: Double?, screen: Bool) -> Bool {
        stop()
        guard ask(screen: screen, seconds: seconds) else { return false }
        on = true
        self.screen = screen
        until = seconds.map { Date().addingTimeInterval($0) }
        if let until {
            let timer = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in self?.finish(.time) }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        return true
    }

    /// Keeps the Mac awake for as long as an app is running, and lets it sleep the moment the app
    /// quits. False when the app has already gone.
    @discardableResult
    func start(while guest: Guest, screen: Bool) -> Bool {
        stop()
        guard Awake.runs(guest.pid) else { return false }
        let watch = DispatchSource.makeProcessSource(identifier: guest.pid, eventMask: .exit, queue: .main)
        watch.setEventHandler { [weak self] in
            guard let self, self.guest == guest else { return }
            self.finish(.quit(guest.name))
        }
        watch.resume()
        guard ask(screen: screen, seconds: nil) else {
            watch.cancel()
            return false
        }
        self.watch = watch
        self.guest = guest
        on = true
        self.screen = screen
        // It may have quit between the look and the watch being set.
        if !Awake.runs(guest.pid) { finish(.quit(guest.name)) }
        return on
    }

    func stop() {
        finish(nil)
    }

    private func ask(screen: Bool, seconds: Double?) -> Bool {
        let kind = screen ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        return IOPMAssertionCreateWithDescription(
            kind as CFString, reason as CFString, nil, nil, nil, seconds ?? 0, kIOPMAssertionTimeoutActionRelease as CFString, &request
        ) == kIOReturnSuccess
    }

    private func finish(_ why: End?) {
        timer?.invalidate()
        timer = nil
        watch?.cancel()
        watch = nil
        if on, !posed { IOPMAssertionRelease(request) }
        posed = false
        on = false
        until = nil
        guest = nil
        if ended != why { ended = why }
    }

    /// Whether a process with this number is running.
    static func runs(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// The time left, as "1:02:45" or "43:12".
    func remaining(at now: Date = Date()) -> String? {
        guard on, let until else { return nil }
        return Awake.clock(until.timeIntervalSince(now))
    }

    /// A length of time as a countdown shows it: "1:02:45", "43:12", "0:07".
    static func clock(_ seconds: Double) -> String {
        let left = max(Int(seconds.rounded()), 0)
        return left >= 3600
            ? String(format: "%d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)
            : String(format: "%d:%02d", left / 60, left % 60)
    }

    /// What the display at the top of the page reads.
    func headline(at now: Date = Date()) -> String {
        if on {
            if let guest { return "Awake while \(guest.name) runs" }
            if let left = remaining(at: now) { return "Awake · \(left) left" }
            return "Awake until you stop it"
        }
        switch ended {
        case .time: return "Time is up · sleeping as usual"
        case .quit(let name): return "\(name) quit · sleeping as usual"
        case nil: return "Sleeping as usual"
        }
    }

    /// The apps there are to wait for, as the menu lists them: by name, each once, without this app
    /// itself and without anything nameless.
    static func guests(_ running: [Guest], own: pid_t = getpid()) -> [Guest] {
        var seen = Set<pid_t>()
        return running
            .filter { $0.pid != own && $0.pid > 0 && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && seen.insert($0.pid).inserted }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.pid < $1.pid : order == .orderedAscending
            }
    }

    /// Shows the page as it would be when on, for a picture. The Mac is asked nothing.
    func pose(until: Date? = nil, guest: Guest? = nil, screen: Bool = true, ended: End? = nil) {
        stop()
        self.ended = ended
        guard ended == nil else { return }
        posed = true
        on = true
        self.until = until
        self.guest = guest
        self.screen = screen
    }
}
