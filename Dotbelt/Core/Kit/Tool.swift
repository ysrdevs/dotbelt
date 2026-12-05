import Foundation
import UniformTypeIdentifiers

/// The shelves the tools sit on. Each has its own colour.
enum ToolGroup: String, CaseIterable {
    case images, pdf, media, text, files, mac, developer

    var name: String {
        switch self {
        case .images: return "Images"
        case .pdf: return "PDF"
        case .media: return "Video & Audio"
        case .text: return "Text"
        case .files: return "Files"
        case .mac: return "Mac"
        case .developer: return "Developer"
        }
    }

    var color: UInt32 {
        switch self {
        case .images: return 0xE2569C
        case .pdf: return 0xE7813A
        case .media: return 0x9268E3
        case .text: return 0xE9C63F
        case .files: return 0x4C8FE8
        case .mac: return 0x4FCB7A
        case .developer: return 0x36C2DA
        }
    }
}

/// What every tool says about itself.
struct ToolInfo {
    /// Lower case with hyphens, such as "compress-images". Also the tool's name on the command line.
    let id: String
    let name: String
    /// One plain sentence.
    let summary: String
    let group: ToolGroup
    /// The SF Symbol its dot icon is made from.
    let symbol: String
    /// Other words people might search by.
    var words: [String] = []
}

protocol Tool {
    var info: ToolInfo { get }
}

/// One setting a tool offers. Values are kept as text so they can also come from a command line.
struct Option {
    enum Kind {
        /// A few named choices: (value, label).
        case pick([(String, String)])
        case slider(ClosedRange<Double>, step: Double, unit: String)
        case toggle
        case text(prompt: String)
        case secret(prompt: String)
    }

    let key: String
    let label: String
    let kind: Kind
    /// The value it starts with. Toggles use "yes" and "no".
    let start: String
    /// A line of help under the control.
    var hint: String? = nil
    /// Shown only while this is true, for settings that depend on another.
    var when: ((Settings) -> Bool)? = nil
}

/// The values chosen for a tool's options.
struct Settings {
    var values: [String: String] = [:]

    init(_ values: [String: String] = [:]) { self.values = values }

    /// Every option at its starting value, with `changes` on top.
    init(for options: [Option], _ changes: [String: String] = [:]) {
        for option in options { values[option.key] = option.start }
        for (key, value) in changes { values[key] = value }
    }

    subscript(key: String) -> String {
        get { values[key] ?? "" }
        set { values[key] = newValue }
    }

    func number(_ key: String) -> Double { Double(values[key] ?? "") ?? 0 }
    func whole(_ key: String) -> Int { Int(number(key).rounded()) }
    func flag(_ key: String) -> Bool { values[key] == "yes" }
}

/// Something a tool could not do, in words the person can read.
struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Thrown when the person stops a job.
struct Stopped: Error {}

/// What a tool made from one file, or from all of them.
struct Output {
    /// The file it came from, when there is one.
    var source: URL?
    /// The new file or folder. Nil when it failed, or when the result is only text.
    var file: URL?
    /// A short remark, such as "12 pages", or what went wrong.
    var note = ""
    /// Text worth copying, such as a checksum.
    var text: String?
    var failed = false
}

/// One run of a file tool: what to work on, how, and where the new files go.
final class Job {
    let inputs: [URL]
    let settings: Settings
    /// Where new files go. Originals are never changed.
    let folder: URL

    /// What a job says about its files as it goes, for whoever is showing it.
    enum News {
        /// Work on this file has begun.
        case began(URL)
        /// This file is done, and this is what was made of it.
        case made(Output)
    }

    private let report: (Double, String) -> Void
    private let stopped: () -> Bool
    private let news: (News) -> Void
    private let lock = NSLock()
    private var taken: Set<String> = []
    private var base = 0.0, span = 1.0
    /// The whole job, when this is the share of it handed to one file by `each`.
    private var whole: Job?

    init(
        inputs: [URL], settings: Settings, folder: URL,
        report: @escaping (Double, String) -> Void = { _, _ in }, stopped: @escaping () -> Bool = { false },
        news: @escaping (News) -> Void = { _ in }
    ) {
        self.inputs = inputs
        self.settings = settings
        self.folder = folder
        self.report = report
        self.stopped = stopped
        self.news = news
    }

    /// Says how far along the job is, from 0 to 1. Inside `part`, it is how far along that part is.
    func progress(_ fraction: Double, _ label: String = "") {
        report(base + span * min(max(fraction, 0), 1), label)
    }

    /// Throws if the person has stopped the job. Call it between files and inside long loops.
    func check() throws {
        if stopped() { throw Stopped() }
    }

    /// Runs one of `count` equal parts of the job, so progress reported inside it lands in the right place.
    func part<T>(_ index: Int, of count: Int, _ work: () throws -> T) rethrows -> T {
        let before = (base, span)
        base = Double(index) / Double(max(count, 1))
        span = 1 / Double(max(count, 1))
        defer { (base, span) = before }
        report(base, "\(index + 1) of \(count)")
        return try work()
    }

    /// A free place for a new file: "name.ext", or "name 2.ext" when that is taken. `inside` names a
    /// folder within the output folder, made if needed, for tools that make many files from one.
    func place(_ name: String, _ ext: String, inside: String? = nil) -> URL {
        // Names are given out by the whole job, so two files worked on at once never get the same one.
        if let whole { return whole.place(name, ext, inside: inside) }
        lock.lock()
        defer { lock.unlock() }
        var home = folder
        if let inside { home = folder.appendingPathComponent(Job.clean(inside), isDirectory: true) }
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let stem = Job.clean(name)
        var count = 1
        while true {
            let file = (count == 1 ? stem : "\(stem) \(count)") + (ext.isEmpty ? "" : "." + ext)
            let url = home.appendingPathComponent(file)
            if !taken.contains(url.path), !FileManager.default.fileExists(atPath: url.path) {
                taken.insert(url.path)
                return url
            }
            count += 1
        }
    }

    /// Gives back a place that was not used after all, so that its name is free again.
    func release(_ place: URL) {
        if let whole { return whole.release(place) }
        lock.lock()
        taken.remove(place.path)
        lock.unlock()
    }

    /// A place for the new version of `input`: the same name, with `ext` if given and `adding` on the end.
    func place(like input: URL, _ ext: String? = nil, adding: String = "") -> URL {
        place(input.deletingPathExtension().lastPathComponent + adding, ext ?? input.pathExtension)
    }

    /// A new folder inside the output folder.
    func newFolder(_ name: String) -> URL {
        let url = place(name, "")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Works through the files, up to `lanes` of them at once (0 is one for each core this Mac can
    /// spare), and gives the results back in the order of the files. A file that fails does not stop
    /// the others. `work` gets a job of its own for each file, whose progress is that file's alone.
    /// Each result is also told as news the moment it is ready, from whichever thread made it.
    func each(lanes: Int = 0, _ work: (URL, Job) throws -> Output) throws -> [Output] {
        let count = inputs.count
        let width = max(1, min(count, lanes > 0 ? lanes : Job.spare))
        let tally = Tally(count: count, report: report)
        var outputs = [Output?](repeating: nil, count: count)
        var next = 0, halted = false
        let turn = NSLock()

        func lane() {
            while true {
                turn.lock()
                let index = next
                next += 1
                let stop = halted
                turn.unlock()
                guard index < count, !stop, !stopped() else { return }
                let input = inputs[index]
                let mine = Job(inputs: inputs, settings: settings, folder: folder, report: { fraction, _ in
                    tally.set(index, fraction)
                }, stopped: stopped)
                mine.whole = self
                tally.begin()
                news(.began(input))
                var output: Output?
                autoreleasepool {
                    do {
                        output = try work(input, mine)
                    } catch is Stopped {
                        turn.lock()
                        halted = true
                        turn.unlock()
                    } catch {
                        output = Output(source: input, note: error.localizedDescription, failed: true)
                    }
                }
                guard let output else { return }
                turn.lock()
                outputs[index] = output
                turn.unlock()
                tally.set(index, 1)
                news(.made(output))
            }
        }

        if width == 1 {
            lane()
        } else {
            DispatchQueue.concurrentPerform(iterations: width) { _ in lane() }
        }
        if halted || stopped() { throw Stopped() }
        progress(1)
        return outputs.compactMap { $0 }
    }

    /// How many files to work on at once when a tool does not say: one for each core, but no more than
    /// one for every two gigabytes of memory, so a small Mac is not filled up.
    static let spare: Int = {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let room = Int(ProcessInfo.processInfo.physicalMemory / 2_147_483_648)
        return max(2, min(cores, room))
    }()

    private static func clean(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return cleaned.isEmpty ? "Untitled" : cleaned
    }
}

/// Adds up how far along each file of a job is, when several are worked on at once.
private final class Tally {
    private let lock = NSLock()
    private var parts: [Double]
    private var begun = 0
    private let report: (Double, String) -> Void

    init(count: Int, report: @escaping (Double, String) -> Void) {
        parts = Array(repeating: 0, count: count)
        self.report = report
    }

    /// Counts one more file as started.
    func begin() {
        lock.lock()
        begun += 1
        tell()
        lock.unlock()
    }

    func set(_ index: Int, _ fraction: Double) {
        lock.lock()
        parts[index] = max(parts[index], min(max(fraction, 0), 1))
        tell()
        lock.unlock()
    }

    private func tell() {
        guard !parts.isEmpty else { return }
        // Just short of the end until the job itself says it is done.
        let sum = parts.reduce(0, +) / Double(parts.count)
        report(min(sum, 0.999), "\(begun) of \(parts.count)")
    }
}

/// A tool that takes files and makes new files.
protocol FileTool: Tool {
    /// The kinds of file it takes.
    var accepts: [UTType] { get }
    /// True when folders are taken as they are. Otherwise a dropped folder is opened up and its files used.
    var takesFolders: Bool { get }
    var options: [Option] { get }
    /// The word on the button, such as "Compress".
    var verb: String { get }
    /// The word shown while it works, such as "Compressing".
    var doing: String { get }
    /// A word between the verb and the count on the button, for a tool that takes something out of its
    /// files instead of changing them: "from" gives "Extract from 4 videos".
    var link: String { get }
    /// True when making files smaller is what the tool is for, so the page says how much was saved.
    var aboutSize: Bool { get }
    /// False for a tool that only reads its files and writes nothing.
    var saves: Bool { get }
    /// True when all the files make one result, in the order given.
    var together: Bool { get }
    /// The fewest files it needs.
    var least: Int { get }
    /// True when the order of the files matters to what is made, as it does when they are joined.
    var inOrder: Bool { get }
    func run(_ job: Job) throws -> [Output]
}

extension FileTool {
    var takesFolders: Bool { false }
    var options: [Option] { [] }
    var doing: String { "Working" }
    var link: String { "" }
    var aboutSize: Bool { false }
    var saves: Bool { true }
    var together: Bool { false }
    var least: Int { 1 }
    var inOrder: Bool { together }
}

/// A file tool that can say, before it runs, about how large what it makes will be.
protocol Forecasting {
    /// A few words for the page, such as "About 12 MB", for these files with these settings. It is
    /// called on a background thread, again whenever the files or the settings change, and `stopped`
    /// says when the answer is no longer wanted. Nil when it cannot tell.
    func forecast(_ inputs: [URL], _ settings: Settings, stopped: @escaping () -> Bool) -> String?
}

/// A file tool that turns each file into a result of its own. A file that fails does not stop the
/// others. Several files are worked on at once, so `make` runs on many threads at the same time: it
/// must keep nothing between calls but what it reads from the job.
protocol EachFileTool: FileTool {
    /// How many files to work on at once. 0, the usual, is one for each core. Give a small number for
    /// work that fills memory or keeps every core busy by itself, and 1 for work that must go in turn.
    var lanes: Int { get }
    /// The same, for a tool where it depends on the files or the settings of the job.
    func lanes(for job: Job) -> Int
    func make(_ input: URL, _ job: Job) throws -> Output
}

extension EachFileTool {
    var lanes: Int { 0 }
    func lanes(for job: Job) -> Int { lanes }

    func run(_ job: Job) throws -> [Output] {
        try job.each(lanes: lanes(for: job)) { input, part in try make(input, part) }
    }
}

/// A box to type into.
struct TextSlot {
    let key: String
    let label: String
    let prompt: String
    /// False for a single line.
    var tall = true
    var start = ""
}

/// A stretch of the result to colour.
struct Mark {
    enum Kind { case added, removed, found, quiet }
    let range: NSRange
    let kind: Kind
}

struct TextResult {
    var text = ""
    /// A few words for the display, such as "VALID · 214 LINES".
    var status = ""
    var failed = false
    var marks: [Mark] = []
}

/// A tool that works on text typed or pasted in.
protocol TextTool: Tool {
    var slots: [TextSlot] { get }
    var options: [Option] { get }
    /// Nil when it runs as you type. Otherwise the word on its button, such as "Generate".
    var button: String? { get }
    /// True when the result is a table: its rows are never broken, and it gets most of the room.
    var table: Bool { get }
    func run(_ input: [String: String], _ settings: Settings) -> TextResult
}

extension TextTool {
    var options: [Option] { [] }
    var button: String? { nil }
    var table: Bool { false }
}

/// A tool with a screen of its own, found by its id.
struct ScreenTool: Tool {
    let info: ToolInfo
}
