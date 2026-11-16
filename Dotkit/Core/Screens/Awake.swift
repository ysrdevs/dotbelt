import Combine
import Foundation
import IOKit.pwr_mgt

/// Keeps the Mac from going to sleep, for a while or until told to stop. Nothing in System Settings is
/// changed: the Mac is asked to stay awake, and the request ends when the app quits.
final class Awake: ObservableObject {
    static let shared = Awake()
    static let reason = "\(Look.name) Keep Awake"

    @Published private(set) var on = false
    /// When it will let the Mac sleep again. Nil while on means until it is turned off.
    @Published private(set) var until: Date?
    @Published private(set) var screen = false

    private var request: IOPMAssertionID = 0
    private var timer: Timer?

    /// Starts keeping the Mac awake. `minutes` nil means until `stop()`. `screen` keeps the display on
    /// as well.
    @discardableResult
    func start(minutes: Int?, screen: Bool) -> Bool {
        stop()
        let kind = screen ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        guard IOPMAssertionCreateWithName(
            kind as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), Awake.reason as CFString, &request
        ) == kIOReturnSuccess else { return false }
        on = true
        self.screen = screen
        until = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        if let until {
            let timer = Timer(fire: until, interval: 0, repeats: false) { [weak self] _ in self?.stop() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        return true
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if on { IOPMAssertionRelease(request) }
        on = false
        until = nil
    }

    /// The time left, as "1:02:45" or "43:12".
    func remaining(at now: Date = Date()) -> String? {
        guard on, let until else { return nil }
        let left = max(Int(until.timeIntervalSince(now).rounded()), 0)
        return left >= 3600
            ? String(format: "%d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)
            : String(format: "%d:%02d", left / 60, left % 60)
    }
}
