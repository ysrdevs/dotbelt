import SwiftUI
import UniformTypeIdentifiers

/// Which page is showing, and the work in progress in every tool that has been opened. A tool keeps its
/// files, settings and text while another one is used.
final class AppState: ObservableObject {
    /// The id of the tool on screen. Nil is the home page.
    @Published var open: String?
    /// True while the Settings page is on screen instead.
    @Published private(set) var settings = false
    /// Goes up by one each time the search box should take the typing again.
    @Published private(set) var focus = 0

    func showSettings(_ on: Bool) {
        withAnimation(.easeOut(duration: 0.2)) { settings = on }
    }

    /// Brings the first page up ready for a tool's name to be typed, as the shortcut does. A tool
    /// that is in the middle of a job is left on screen.
    func summon() {
        if let id = open, let tool = Catalog.tool(id) as? FileTool, case .working = files(tool).phase { return }
        if settings { settings = false }
        if open != nil { show(nil) }
        if held.isEmpty { query = "" }
        focus += 1
    }
    @Published var query = "" {
        didSet { settle(wasLooking: !held.isEmpty || !AppState.blank(oldValue)) }
    }

    /// The shelf picked on the home page. Nil shows every shelf. It is remembered between launches,
    /// except while tools are being looked for, when it only narrows what was found.
    @Published var shelf: ToolGroup? = AppState.trial ? nil : ToolGroup(rawValue: UserDefaults.standard.string(forKey: "shelf") ?? "") {
        didSet { if !looking, !AppState.trial { UserDefaults.standard.set(shelf?.rawValue ?? "", forKey: "shelf") } }
    }
    /// The shelf to go back to when the looking is over.
    private var resting: ToolGroup?

    /// True while tools are being looked for, by typing or by the files in hand.
    var looking: Bool { !held.isEmpty || !AppState.blank(query) }

    /// Looking starts with every shelf in view, and the shelf picked before comes back afterwards.
    private func settle(wasLooking: Bool) {
        if looking, !wasLooking {
            resting = shelf
            shelf = nil
        } else if !looking, wasLooking {
            shelf = resting
        }
    }

    /// Moves along the tabs: every shelf, then each one in turn.
    func step(shelves by: Int) {
        let all: [ToolGroup?] = [nil] + ToolGroup.allCases
        let index = all.firstIndex(of: shelf) ?? 0
        shelf = all[(index + by + all.count) % all.count]
    }

    private static func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }
    /// A trial run keeps nothing and starts from nothing kept.
    private static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil
    /// The tool under the pointer on the home page.
    @Published var pointed: String?

    private var fileSessions: [String: FileSession] = [:]
    private var textSessions: [String: TextSession] = [:]

    func files(_ tool: FileTool) -> FileSession {
        if let session = fileSessions[tool.info.id] { return session }
        let session = FileSession(tool: tool)
        fileSessions[tool.info.id] = session
        return session
    }

    /// A file tool that is in the middle of a job, if one is.
    var working: FileTool? {
        fileSessions.values.first { $0.fraction != nil }?.tool
    }

    func text(_ tool: TextTool) -> TextSession {
        if let session = textSessions[tool.info.id] { return session }
        let session = TextSession(tool: tool)
        textSessions[tool.info.id] = session
        return session
    }

    /// Files dropped on the home page, or on the app's icon, before a tool was chosen.
    @Published private(set) var held: [URL] = [] {
        didSet { settle(wasLooking: !oldValue.isEmpty || !AppState.blank(query)) }
    }

    func hold(_ urls: [URL]) {
        held = urls
        if !urls.isEmpty, settings { settings = false }
        if !urls.isEmpty, open != nil { show(nil) }
    }

    /// Whether a tool could do something with these files.
    static func fits(_ tool: Tool, _ urls: [URL]) -> Bool {
        if let tool = tool as? FileTool {
            // A tool that takes things as they are fits when it takes anything, or one of these is its kind.
            if tool.takesFolders { return tool.accepts.contains(.item) || urls.contains { $0.isOne(of: tool.accepts) } }
            // What is inside a folder is not looked at here; it might fit. An app is a folder too, but
            // one that is never opened up.
            return urls.contains { ($0.isFolder && !$0.isPackage) || $0.isOne(of: tool.accepts) }
        }
        switch tool.info.id {
        case "batch-rename": return true
        case "find-duplicates", "large-files": return urls.contains { $0.isFolder && !$0.isPackage }
        case "qr-code": return urls.contains { $0.isOne(of: [.image]) }
        case "uninstall-apps": return urls.contains { $0.pathExtension.lowercased() == "app" }
        case "organise-pages", "sign-pdf": return urls.contains { $0.isOne(of: [.pdf]) }
        case "ask-document": return urls.contains { $0.isOne(of: Asking.kinds) }
        default: return false
        }
    }

    /// The tools used last, newest first.
    @Published private(set) var recent: [String] = AppState.trial ? [] : UserDefaults.standard.stringArray(forKey: "recentTools") ?? []

    func show(_ id: String?) {
        if let id {
            recent.removeAll { $0 == id }
            recent.insert(id, at: 0)
            recent = Array(recent.prefix(5))
            if !AppState.trial { UserDefaults.standard.set(recent, forKey: "recentTools") }
            // Files that were waiting for a tool go to the one just picked.
            if !held.isEmpty, let tool = Catalog.tool(id) {
                if let tool = tool as? FileTool {
                    files(tool).add(held)
                } else if id == "batch-rename" {
                    RenameModel.shared.add(held)
                } else if id == "find-duplicates" {
                    DuplicatesModel.shared.add(held)
                } else if id == "qr-code", let picture = held.first(where: { $0.isOne(of: [.image]) }) {
                    QRModel.shared.read(picture)
                } else if id == "uninstall-apps" {
                    UninstallModel.shared.add(held)
                } else if id == "large-files" {
                    LargeFilesModel.shared.add(held)
                } else if id == "organise-pages", let pdf = held.first(where: { $0.isOne(of: [.pdf]) }) {
                    PagesModel.shared.open(pdf)
                } else if id == "sign-pdf", let pdf = held.first(where: { $0.isOne(of: [.pdf]) }) {
                    SignModel.shared.open(pdf)
                } else if id == "ask-document", let file = held.first(where: { $0.isOne(of: Asking.kinds) }) {
                    AskModel.shared.open(file)
                }
                held = []
            }
        }
        pointed = nil
        if settings { settings = false }
        withAnimation(.easeOut(duration: 0.2)) { open = id }
    }
}

/// Where new files go.
enum Destination {
    private static let key = "outputFolder"

    static var folder: URL {
        if let path = ProcessInfo.processInfo.environment["DOTBELT_OUTPUT"] { return URL(fileURLWithPath: path) }
        if let path = UserDefaults.standard.string(forKey: key) { return URL(fileURLWithPath: path) }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Look.name, isDirectory: true)
    }

    static func choose(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: key)
    }

    /// The folder in a few words: its own name and the one it is in.
    static var label: String {
        folder.pathComponents.suffix(2).joined(separator: "/")
    }
}

/// What to call the files a tool takes.
enum Noun {
    static func of(_ tool: FileTool, count: Int) -> String {
        let kinds = tool.accepts
        func all(_ kind: UTType) -> Bool { !kinds.isEmpty && kinds.allSatisfy { $0.conforms(to: kind) } }
        let one = count == 1
        if all(.gif) { return one ? "GIF" : "GIFs" }
        if all(.image) { return one ? "image" : "images" }
        if all(.pdf) { return one ? "PDF" : "PDFs" }
        if all(.movie) { return one ? "video" : "videos" }
        if all(.audio) { return one ? "audio file" : "audio files" }
        if all(.applicationBundle) { return one ? "app" : "apps" }
        if tool.takesFolders, kinds.isEmpty || kinds == [.folder] { return one ? "folder" : "folders" }
        // Folders are taken as they are, among other things: neither "file" nor "folder" is right.
        if tool.takesFolders { return one ? "item" : "items" }
        return one ? "file" : "files"
    }
}

/// Lets a job be stopped from another thread.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

/// The files given to a file tool, its settings, and what it made of them.
final class FileSession: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let bytes: Int64
    }

    struct Made: Identifiable {
        let id = UUID()
        let output: Output
        let bytes: Int64
    }

    enum Phase: Equatable {
        case idle
        case working(Double, String)
        case finished
    }

    let tool: FileTool
    @Published var items: [Item] = [] {
        didSet { foresee() }
    }
    @Published var settings: Settings {
        didSet { foresee() }
    }
    /// About how large the results will be, for the tools that can tell before they run.
    @Published private(set) var forecast: String?
    private var foreseeing = StopFlag()
    @Published private(set) var phase = Phase.idle
    /// What has been made so far. It fills up while the job runs, a file at a time.
    @Published private(set) var made: [Made] = [] {
        didSet {
            bySource = [:]
            for one in made {
                if let source = one.output.source, bySource[source] == nil { bySource[source] = one }
            }
        }
    }
    private var bySource: [URL: Made] = [:]
    /// The files being worked on at this moment.
    @Published private(set) var busy: Set<URL> = []
    /// True when the job was stopped with some of the files already done.
    @Published private(set) var cutShort = false
    @Published var problem: String?
    private var flag = StopFlag()
    private var lastReport = Date.distantPast

    init(tool: FileTool) {
        self.tool = tool
        settings = Settings(for: tool.options)
    }

    func add(_ urls: [URL]) {
        if phase == .finished { reset() }
        guard phase == .idle else { return }
        let found = tool.takesFolders ? urls : FileList.gather(urls, kinds: tool.accepts)
        for url in found where !items.contains(where: { $0.url == url }) {
            items.append(Item(url: url, bytes: url.bytes))
        }
        problem = found.isEmpty && !urls.isEmpty ? "This tool does not take that kind of file." : nil
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
    }

    /// Works out the forecast again, a moment after the files or the settings last changed. Only the
    /// latest answer is shown, and one that is no longer wanted is told to stop.
    private func foresee() {
        foreseeing.set()
        let flag = StopFlag()
        foreseeing = flag
        forecast = nil
        guard let teller = tool as? Forecasting, !items.isEmpty else { return }
        let inputs = items.map(\.url), settings = self.settings
        Trial.busy = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) { [weak self] in
            let words = flag.isSet ? nil : teller.forecast(inputs, settings, stopped: { flag.isSet })
            DispatchQueue.main.async {
                guard let self, self.foreseeing === flag else { return }
                Trial.busy = false
                self.forecast = words
            }
        }
    }

    func move(_ item: Item, by step: Int) {
        guard let index = items.firstIndex(of: item), items.indices.contains(index + step) else { return }
        items.swapAt(index, index + step)
    }

    func reset() {
        items = []
        made = []
        busy = []
        cutShort = false
        phase = .idle
        problem = nil
    }

    var ready: Bool {
        phase == .idle && items.count >= tool.least
    }

    /// What was made from `item`, as soon as that file is done.
    func result(for item: Item) -> Made? {
        bySource[item.url]
    }

    /// Whether `item` is being worked on at this moment.
    func isBusy(_ item: Item) -> Bool {
        busy.contains(item.url)
    }

    /// Results that did not come from one file alone, such as a merged PDF.
    var joined: [Made] {
        made.filter { $0.output.source == nil }
    }

    func run() {
        guard ready else { return }
        let tool = self.tool, inputs = items.map(\.url), settings = self.settings, folder = Destination.folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            problem = "The folder for new files could not be made."
            return
        }
        let flag = StopFlag()
        self.flag = flag
        made = []
        busy = []
        cutShort = false
        problem = nil
        phase = .working(0, "")
        // Each file's result is shown as soon as it is ready, a handful of times a second at most.
        let post = Post { [weak self] steps in
            guard let self, self.flag === flag, case .working = self.phase else { return }
            self.take(steps)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let job = Job(inputs: inputs, settings: settings, folder: folder, report: { fraction, label in
                DispatchQueue.main.async {
                    guard let self, self.flag === flag, case .working = self.phase else { return }
                    // The screen need not hear about every step.
                    let now = Date()
                    guard now.timeIntervalSince(self.lastReport) > 0.03 || fraction >= 1 else { return }
                    self.lastReport = now
                    self.phase = .working(fraction, label)
                }
            }, stopped: { flag.isSet }, news: { news in
                switch news {
                case .began(let url): post.add(.began(url))
                case .made(let output): post.add(.made(Made(output: output, bytes: output.file?.bytes ?? 0)))
                }
            })
            let result = Result { try tool.run(job) }
            let made = ((try? result.get()) ?? []).map { Made(output: $0, bytes: $0.file?.bytes ?? 0) }
            DispatchQueue.main.async {
                guard let self, self.flag === flag else { return }
                let late = post.drain()
                self.busy = []
                switch result {
                case .success:
                    self.made = made
                    self.phase = .finished
                case .failure(let error):
                    // Stopped part of the way: what was finished is on the disk, and is shown as done.
                    self.take(late)
                    self.busy = []
                    if error is Stopped, !self.made.isEmpty {
                        self.cutShort = true
                        self.phase = .finished
                    } else {
                        self.made = []
                        self.phase = .idle
                        if !(error is Stopped) { self.problem = error.localizedDescription }
                    }
                }
            }
        }
    }

    /// Takes in what a running job has said about its files.
    private func take(_ steps: [Post.Step]) {
        var made = self.made, busy = self.busy
        for step in steps {
            switch step {
            case .began(let url):
                busy.insert(url)
            case .made(let one):
                if let source = one.output.source { busy.remove(source) }
                made.append(one)
            }
        }
        if made.count != self.made.count { self.made = made }
        if busy != self.busy { self.busy = busy }
    }

    func stop() {
        flag.set()
    }

    /// How far along the job is, while it runs.
    var fraction: Double? {
        if case .working(let fraction, _) = phase { return fraction }
        return nil
    }

    /// The words for the display.
    var headline: String {
        switch phase {
        case .working(_, let label):
            return label.isEmpty ? tool.doing : "\(tool.doing) \(label)"
        case .idle:
            if items.isEmpty { return "Drop \(Noun.of(tool, count: 2)) here" }
            let total = items.reduce(Int64(0)) { $0 + $1.bytes }
            return "\(items.count) \(Noun.of(tool, count: items.count)) · \(Bytes.text(total))"
        case .finished:
            let failed = made.filter { $0.output.failed }.count, good = made.count - failed
            if cutShort { return "Stopped · \(good) of \(items.count) done" }
            if good == 0 { return failed == 1 ? "That did not work" : "None of them worked" }
            if failed > 0 { return "\(good) done · \(failed) failed" }
            let after = made.reduce(Int64(0)) { $0 + $1.bytes }
            let before = items.filter { result(for: $0) != nil }.reduce(Int64(0)) { $0 + $1.bytes }
            // How much was saved is said only where saving is what the tool is for.
            if tool.aboutSize, before > 0, after > 0, after < before, joined.isEmpty {
                let share = Int((Double(before - after) / Double(before) * 100).rounded())
                if share > 0 { return "Saved \(Bytes.text(before - after)) · \(share)% smaller" }
            }
            return after > 0 ? "Done · \(Bytes.text(after))" : "Done"
        }
    }
}

/// Gathers what a job says about its files, from any thread, and hands it to the screen in batches:
/// a thousand small files finishing must not mean a thousand redraws.
final class Post {
    enum Step {
        case began(URL)
        case made(FileSession.Made)
    }

    private let lock = NSLock()
    private var waiting: [Step] = []
    private var due = false
    private let deliver: ([Step]) -> Void

    /// `deliver` is called on the main thread.
    init(deliver: @escaping ([Step]) -> Void) {
        self.deliver = deliver
    }

    func add(_ step: Step) {
        lock.lock()
        waiting.append(step)
        let first = !due
        due = true
        lock.unlock()
        guard first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [self] in
            let steps = drain()
            if !steps.isEmpty { deliver(steps) }
        }
    }

    /// What has been said and not yet handed over.
    func drain() -> [Step] {
        lock.lock()
        defer { lock.unlock() }
        let steps = waiting
        waiting = []
        due = false
        return steps
    }
}

/// The text typed into a text tool, its settings, and the result.
final class TextSession: ObservableObject {
    let tool: TextTool
    @Published var input: [String: String] {
        didSet { if tool.button == nil { refresh() } }
    }
    @Published var settings: Settings {
        didSet { refresh() }
    }
    @Published private(set) var result = TextResult()
    /// True once an answer has been awaited for a moment: the page then says it is working.
    @Published private(set) var working = false
    /// True from when an answer is asked for until it comes.
    private(set) var pending = false
    private var ticket = 0

    init(tool: TextTool) {
        self.tool = tool
        input = Dictionary(uniqueKeysWithValues: tool.slots.map { ($0.key, $0.start) })
        settings = Settings(for: tool.options)
        refresh()
    }

    /// Works the result out again, off the main thread. Only the latest answer is shown.
    func refresh() {
        ticket += 1
        let mine = ticket, tool = self.tool, input = self.input, settings = self.settings
        pending = true
        // Most tools answer at once. One that has not answered after a moment is shown to be working.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.ticket == mine, self.pending else { return }
            self.working = true
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = tool.run(input, settings)
            DispatchQueue.main.async {
                guard let self, self.ticket == mine else { return }
                self.result = result
                self.pending = false
                self.working = false
            }
        }
    }
}
