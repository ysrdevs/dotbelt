import Combine
import Foundation

/// The little the daily look remembers: whether it is on, when it last asked, and a version to say no more about.
struct UpdateStore {
    var read: (String) -> Any?
    var write: (String, Any?) -> Void

    /// The app's own settings.
    static let standard = UpdateStore(
        read: { UserDefaults.standard.object(forKey: $0) },
        write: { key, value in
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    )

    /// Remembers for as long as the app is open, and writes nothing down.
    static func passing() -> UpdateStore {
        final class Kept { var values: [String: Any] = [:] }
        let kept = Kept()
        return UpdateStore(read: { kept.values[$0] }, write: { kept.values[$0] = $1 })
    }

    /// A run on a made-up feed, a made-up state or a trial run writes nothing down: not when it last asked,
    /// not what was skipped.
    static func usual(feed: URL?, demo: String?, trial: Bool) -> UpdateStore {
        feed == nil && demo == nil && !trial ? .standard : .passing()
    }
}

/// Whether a newer version is out, and installing it when the person says so.
///
/// Once a day, unless that is switched off in Settings, the app asks GitHub for the newest release. A newer one
/// puts a card on the first page that says what is new; nothing is downloaded until Install is pressed there.
///
/// Everything here happens on the main thread, except the asking, the download and the check of it, which
/// report back to it.
final class UpdateModel: ObservableObject {
    enum Phase: Equatable {
        /// Nothing has been asked yet.
        case idle
        case checking
        case current
        /// `release` is newer than this copy.
        case available
        case downloading(Double)
        case verifying
        /// The new copy is checked and waiting beside the app; something stands in the way of restarting now.
        case ready(String)
        /// The new copy is in place and the app is about to start again.
        case restarting
        /// The new version is checked and waiting as a disk image: this copy cannot replace itself.
        case byHand(String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var release: UpdateRelease?
    @Published private(set) var checkedAt: Date?
    /// Whether the app looks by itself, once a day.
    @Published var daily: Bool {
        didSet { if daily != oldValue { store.write("updateDaily", daily) } }
    }

    /// Shows the update card. `quietly` when nobody asked.
    var present: (_ quietly: Bool) -> Void = { _ in }
    /// Why the app should not restart this moment (a tool is working, a recording is going), or nil.
    var blocker: () -> String? = { nil }
    /// Ends whatever stands in the way of a restart, as quitting would, and calls `proceed` once nothing does.
    var settle: (_ proceed: @escaping () -> Void) -> Void = { $0() }
    /// Starts the app again once the new copy is in its place.
    var restart: (URL) -> Void = { _ in }
    /// Opens a disk image or a web page.
    var open: (URL) -> Void = { _ in }

    /// For the checks, which point a model at a feed, an app and an ending of their own, all in a scratch
    /// folder: where the newest release is read from (nil is the usual place), which app is replaced, what the
    /// app inside the image has to satisfy, and how long the waits are.
    var source: URL?
    var destination = Bundle.main.bundleURL
    var rule = UpdateInstaller.requirement
    var running = AppVersion.running
    /// A trial run asks GitHub nothing: it reads a made-up feed from a file, or none at all.
    var offline = UpdateModel.trial && UpdateFeed.override?.isFileURL != true
    /// Trial: with a made-up feed, DOTBELT_UPDATE_AUTO=1 presses Install as well, to try the whole way.
    var auto = UpdateFeed.override != nil && ProcessInfo.processInfo.environment["DOTBELT_UPDATE_AUTO"] == "1"
    /// How long after launch the first look is.
    var firstLook: TimeInterval = 20
    /// How often a checked copy that waits asks whether the work has ended.
    var workPause: TimeInterval = 2

    static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil
    /// Trial: DOTBELT_UPDATE_DEMO=<state> shows that state with a made-up release, for pictures. Nothing is
    /// asked and nothing can be installed. The states are listed on `showDemo`.
    static let demo = ProcessInfo.processInfo.environment["DOTBELT_UPDATE_DEMO"]
    static let every: TimeInterval = 86_400

    private let store: UpdateStore
    private let demo: String?
    private var clock: DispatchWorkItem?
    private var watch: DispatchWorkItem?
    private var stop: UpdateStop?
    private var image: URL?
    private var skipped: String?
    private var staged: (app: URL, folder: URL)?
    /// Goes up with every look, so that only the answer to the latest one is taken.
    private var ticket = 0
    private var looking = false

    init(store: UpdateStore? = nil, demo: String? = UpdateModel.demo) {
        let store = store ?? .usual(feed: UpdateFeed.override, demo: demo, trial: UpdateModel.trial)
        self.store = store
        self.demo = demo
        daily = store.read("updateDaily") as? Bool ?? true
        checkedAt = store.read("updateCheckedAt") as? Date
        skipped = store.read("updateSkipped") as? String
        if let demo { showDemo(demo) }
    }

    /// A newer version is known and has not been installed.
    var waiting: Bool {
        guard release != nil else { return false }
        switch phase {
        case .idle, .checking, .current: return false
        default: return true
        }
    }

    /// Downloading, checking or restarting: not the moment to ask again.
    var busy: Bool {
        switch phase {
        case .downloading, .verifying, .restarting: return true
        default: return false
        }
    }

    /// A checked copy is waiting for a restart.
    var holding: Bool {
        if case .ready = phase { return true }
        return false
    }

    /// A checked disk image is waiting to be opened.
    private var inHand: Bool {
        if case .byHand = phase { return true }
        return false
    }

    // MARK: Looking

    /// Starts the daily look. The first is a little after launch, so that a Mac that has just woken has its
    /// connection back; one that fails is tried again within the hour. In between there is one piece of work
    /// waiting for its time and nothing else: no timer that repeats.
    func start() {
        guard clock == nil, demo == nil else { return }
        guard !offline || (source ?? UpdateFeed.source).isFileURL else { return }
        let madeUp = source != nil || UpdateFeed.override != nil
        wake(after: madeUp ? min(firstLook, 1) : firstLook)
    }

    /// Ends the daily look.
    func stopLooking() {
        clock?.cancel()
        clock = nil
    }

    private func wake(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in self?.tick() }
        clock = item
        // By the clock on the wall, so that a night asleep counts as a night.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: item)
    }

    private func tick() {
        guard clock != nil else { return }
        let again = { [weak self] in
            guard let self, self.clock != nil else { return }
            let wait = self.checkedAt.map { Self.every - Date().timeIntervalSince($0) } ?? 0
            self.wake(after: min(max(wait, 3600), Self.every))
        }
        if daily, due, quiet {
            look(asked: false, then: again)
        } else {
            again()
        }
    }

    private var due: Bool {
        checkedAt.map { Date().timeIntervalSince($0) >= Self.every } ?? true
    }

    /// Nothing is going on that a look nobody asked for would get in the way of.
    private var quiet: Bool {
        !busy && !holding && !inHand && !looking && phase != .checking && demo == nil
    }

    /// Asks now, because somebody pressed the button, and shows the answer whatever it is. A version already
    /// fetched and waiting is shown as it stands.
    func check() {
        present(false)
        guard !busy, !holding, !inHand, phase != .checking, demo == nil else { return }
        look(asked: true)
    }

    /// Asks now without anybody having asked: a newer version brings up the card, anything else is silent.
    func lookQuietly() {
        guard quiet else { return }
        look(asked: false)
    }

    private func look(asked: Bool, then: @escaping () -> Void = {}) {
        let source = self.source ?? UpdateFeed.source
        if offline, !source.isFileURL {
            if asked { phase = .failed("This is a trial run, which does not ask GitHub.") }
            return then()
        }
        let before = phase
        if asked || !waiting { phase = .checking }
        ticket += 1
        let mine = ticket
        looking = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let answer = Result { try UpdateFeed.latest(from: source) }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { then() }
                // A later look has taken this one's place, or an install has begun meanwhile.
                guard mine == self.ticket else { return }
                self.looking = false
                guard !self.busy, !self.holding, !self.inHand else { return }
                self.take(answer, asked: asked, before: before)
            }
        }
    }

    private func take(_ answer: Result<UpdateRelease?, Error>, asked: Bool, before: Phase) {
        switch answer {
        case .success(let found):
            let now = Date()
            checkedAt = now
            store.write("updateCheckedAt", now)
            if let found, let version = AppVersion(found.version), version > running {
                release = found
                phase = .available
                if asked || found.version != skipped { present(!asked) }
                if auto { install() }
            } else {
                release = nil
                phase = .current
            }
        case .failure(let error):
            // With a newer version already known, a look that fails changes nothing: it is still on offer.
            // Otherwise a look nobody asked for fails quietly and is tried again later.
            let known: Bool
            switch before {
            case .idle, .checking, .current: known = false
            default: known = release != nil
            }
            phase = known ? before : (asked ? .failed(error.localizedDescription) : .idle)
        }
    }

    // MARK: Installing

    /// Downloads the waiting version and checks it. Where the app can replace itself and nothing is in the
    /// way, it then does so and starts again; with a tool working or a recording going, the checked copy waits.
    func install() {
        guard let release, stop == nil, !holding, !busy, demo == nil else { return }
        phase = .downloading(0)
        let stop = UpdateStop()
        self.stop = stop
        let destination = destination, rule = rule, running = running
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result {
                try UpdateInstaller.prepare(release, destination: destination, running: running, rule: rule, stop: stop) { step in
                    DispatchQueue.main.async { self?.report(step, from: stop) }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.stop === stop else {
                    // Nobody is waiting for it any more.
                    if case .success(.staged(_, let folder)) = result { try? FileManager.default.removeItem(at: folder) }
                    return
                }
                self.stop = nil
                switch result {
                case .success(.byHand(let image, let why)):
                    self.image = image
                    self.phase = .byHand(why)
                case .success(.staged(let app, let folder)):
                    guard !stop.isSet else {
                        try? FileManager.default.removeItem(at: folder)
                        self.phase = .available
                        return
                    }
                    self.staged = (app, folder)
                    if let why = self.blocker() {
                        self.phase = .ready(why)
                        self.watchWork()
                    } else {
                        self.finish(waited: false)
                    }
                case .failure(let error):
                    self.phase = error is Stopped ? .available : .failed(error.localizedDescription)
                }
            }
        }
    }

    /// While a checked copy waits, asks now and then whether the work in its way has ended, and puts the copy
    /// in when it has. This only goes on while something is working.
    private func watchWork() {
        watch?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.holding, self.staged != nil else { return }
            if let why = self.blocker() {
                if self.phase != .ready(why) { self.phase = .ready(why) }
                self.watchWork()
            } else {
                self.finish(waited: true)
            }
        }
        watch = item
        DispatchQueue.main.asyncAfter(deadline: .now() + workPause, execute: item)
    }

    /// Restart Now on a copy that waits: ends what is in the way as quitting would, then goes on.
    func restartNow() {
        guard holding, staged != nil else { return }
        settle { [weak self] in self?.finish(waited: true) }
    }

    /// Puts the checked copy in place and starts the app again. A copy that has waited is checked once more
    /// first: what goes in is what was checked.
    private func finish(waited: Bool) {
        guard let staged else { return }
        self.staged = nil
        watch?.cancel()
        watch = nil
        phase = .restarting
        do {
            if waited { try UpdateInstaller.verify(staged.app, newerThan: running, rule: rule) }
            try UpdateInstaller.swap(staged: staged.app, work: staged.folder, destination: destination)
        } catch {
            try? FileManager.default.removeItem(at: staged.folder)
            phase = .failed((error as? UpdateError)?.localizedDescription ?? "The new copy could not be put in place: \(error.localizedDescription)")
            return
        }
        restart(destination)
    }

    /// The app is quitting with a checked copy waiting: it goes in now, and the next start is the new version.
    func finishOnQuit() {
        guard holding, let staged else { return }
        self.staged = nil
        watch?.cancel()
        watch = nil
        guard (try? UpdateInstaller.verify(staged.app, newerThan: running, rule: rule)) != nil else {
            try? FileManager.default.removeItem(at: staged.folder)
            return
        }
        try? UpdateInstaller.swap(staged: staged.app, work: staged.folder, destination: destination)
    }

    private func report(_ step: UpdateInstaller.Step, from stop: UpdateStop) {
        guard self.stop === stop else { return }
        switch step {
        case .downloading(let fraction):
            if case .downloading(let shown) = phase, fraction - shown < 0.01, fraction < 1 { return }
            if case .downloading = phase { phase = .downloading(fraction) }
        case .checking:
            if case .downloading = phase { phase = .verifying }
        }
    }

    /// Stops a download or a check of one.
    func cancel() {
        stop?.set()
    }

    /// Not this version: the daily look stops bringing it up. Asking by hand still finds it.
    func skip() {
        guard let release, !busy, !holding else { return }
        skipped = release.version
        store.write("updateSkipped", release.version)
    }

    /// Opens the checked disk image, for a copy that cannot replace itself.
    func openImage() {
        if let image { open(image) }
    }

    func openPage() {
        open(release?.page ?? UpdateFeed.releasesPage)
    }

    // MARK: Words

    /// What Settings says the last look found, and when that was.
    func found(now: Date = Date()) -> String {
        let name = Look.name
        let version = release?.version ?? ""
        let looked = checkedAt.map { " Looked \(UpdateModel.ago($0, now: now))." } ?? ""
        switch phase {
        case .checking: return "Looking for a new version…"
        case .current: return "\(name) \(running) is the newest version.\(looked)"
        case .available: return "\(name) \(version) is out.\(looked)"
        case .downloading, .verifying: return "Fetching \(name) \(version)…"
        case .ready: return "\(name) \(version) is ready. It goes in when the work ends, or when you quit."
        case .restarting: return "Restarting with \(name) \(version)…"
        case .byHand: return "\(name) \(version) is downloaded, for you to put in place."
        case .failed(let why): return release == nil ? why : "\(name) \(version) was not installed."
        case .idle:
            if !looked.isEmpty { return "This is \(name) \(running).\(looked)" }
            return daily ? "Once a day, \(name) asks GitHub which version is the newest." : "\(name) only looks when you press Check Now."
        }
    }

    /// How long ago, in a few words: "just now", "a minute ago", "3 hours ago", "yesterday".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        let minutes = Int((seconds / 60).rounded()), hours = Int((seconds / 3600).rounded()), days = Int((seconds / 86_400).rounded(.down))
        if seconds < 45 { return "just now" }
        if seconds < 90 { return "a minute ago" }
        if minutes < 45 { return "\(minutes) minutes ago" }
        if minutes < 90 { return "an hour ago" }
        if hours < 24 { return "\(hours) hours ago" }
        if days < 2 { return "yesterday" }
        return "\(days) days ago"
    }

    // MARK: Made-up states

    static let demoNotes = """
    Quicker with long PDFs, and two things put right.

    ## New

    - **Compress PDF** shows the size it will come to before you press the button.
    - Type a size such as `25 MB` in Compress Video and it works out the rest.

    ## Fixed

    - Merge PDFs keeps the bookmarks of every file.
    - A dropped folder is read once, not twice.
    """

    static let demoLongNotes = """
    The biggest update yet: quicker tools, a better first page, and a good deal of polish.

    ## New

    - **Compress PDF** shows the size it will come to before you press the button.
    - Type a size such as `25 MB` in Compress Video and it works out the rest.
    - Batch Rename can number from any start, and count in *steps*.
    - The menu bar icon lists the tools you used last.

    ## Better

    - Long PDFs open about twice as fast.
    - Convert Images keeps the date a picture was taken.
        - This holds for HEIC and for AVIF.
    - Search finds a tool by what it does, not only by its name.

    ## Fixed

    1. Merge PDFs keeps the bookmarks of every file.
    2. A dropped folder is read once, not twice.
    3. Trim Video no longer leaves a black frame at the start.

    ### From Terminal

    ```
    Dotbelt compress-pdf --quality=small report.pdf
    ```

    Thanks to everybody who wrote in. More on [the release page](https://example.com/releases).
    """

    /// The made-up states: available, long, downloading, checking, ready, restarting, failed, byhand, newest,
    /// looking, unreachable.
    private func showDemo(_ state: String) {
        release = UpdateRelease(version: "9.9", notes: state == "long" ? Self.demoLongNotes : Self.demoNotes, page: UpdateFeed.releasesPage, image: UpdateFeed.releasesPage, size: 13_212_672)
        checkedAt = Date().addingTimeInterval(-60)
        switch state {
        case "downloading": phase = .downloading(0.43)
        case "checking": phase = .verifying
        case "ready": phase = .ready("Compress Video is still working.")
        case "restarting": phase = .restarting
        case "failed": phase = .failed(UpdateError.signature.localizedDescription)
        case "byhand": phase = .byHand("it may not change the folder it is in")
        case "newest": release = nil; phase = .current
        case "looking": release = nil; phase = .checking
        case "unreachable": release = nil; checkedAt = nil; phase = .failed(UpdateError.unreachable.localizedDescription)
        default: phase = .available
        }
    }
}
