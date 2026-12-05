import SwiftUI

/// One run of the disk speed test: where, how large, how far along, and what it found.
///
/// For a picture of the screen: with DOTBELT_DEMO=1 the disks and the figures are made up, and
/// nothing is written anywhere. The screen opens on a finished test; DOTBELT_RUN=1 shows one caught
/// part of the way through reading instead.
final class DiskSpeedModel: ObservableObject {
    static let shared = DiskSpeedModel()
    static let demo = UninstallModel.demo
    /// How many bars each graph has.
    static let bars = 48

    enum Phase: Equatable {
        case idle
        case running(DiskSpeed.Step, Double)
        case done
        case failed(String)
    }

    @Published private(set) var phase = Phase.idle
    /// Megabytes a second: as it goes while a step runs, and what it came to once it is over.
    @Published private(set) var write: Double?
    @Published private(set) var read: Double?
    /// The speed over each stretch of the file, from its start to its end. Nil where not yet measured.
    @Published private(set) var writes = [Double?](repeating: nil, count: bars)
    @Published private(set) var reads = [Double?](repeating: nil, count: bars)
    /// The places on offer, and the one chosen: "startup", a disk's path, or "folder".
    @Published private(set) var places: [(String, String)] = []
    @Published private(set) var place = "startup"
    @Published private(set) var folder: URL?
    @Published var size = String(DiskSpeed.sizes[1].bytes)

    private var flag = StopFlag()
    private var disks: [Disks.Disk] = []
    private var loaded = false

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// The name of the place chosen, for the words on the screen.
    var placeName: String {
        places.first { $0.0 == place }?.1 ?? "this disk"
    }

    /// Reads which disks there are to choose from, every time the page is shown.
    func load() {
        if Self.demo {
            guard !loaded else { return }
            loaded = true
            disks = DisksDemo.disks.filter { $0.kind == .drive || $0.kind == .card }
            list()
            showDemo()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Disks.list().filter { $0.kind != .image && $0.kind != .disc }
            DispatchQueue.main.async {
                self.disks = found
                if self.place != "startup", self.place != "folder", !found.contains(where: { $0.url.path == self.place }) { self.place = "startup" }
                self.list()
            }
        }
    }

    private func list() {
        let startup = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "Startup disk"
        var all = [("startup", Self.demo ? "Macintosh HD" : startup)] + disks.map { ($0.url.path, $0.name) }
        if let folder { all.append(("folder", (folder.path as NSString).abbreviatingWithTildeInPath)) }
        places = all + [("choose", "Choose a folder…")]
    }

    /// Takes the choice from the menu. The last entry asks for a folder.
    func pick(_ choice: String) {
        guard !isRunning else { return }
        if choice == "choose" {
            if !Self.demo, let chosen = Dropped.choose(files: false).first { take(chosen) }
        } else {
            place = choice
        }
    }

    /// Takes a folder or a disk that was chosen or dropped.
    func take(_ url: URL) {
        guard !isRunning, url.isFolder else { return }
        if let disk = disks.first(where: { $0.url.path == url.path }) {
            place = disk.url.path
        } else {
            folder = url
            place = "folder"
            list()
        }
    }

    /// Where the file is written: in the chosen folder, at the top of a chosen disk, or for the
    /// startup disk, whose top cannot be written to, in this person's folder for temporary things.
    private var target: URL {
        switch place {
        case "startup": return FileManager.default.temporaryDirectory
        case "folder": return folder ?? FileManager.default.temporaryDirectory
        default: return URL(fileURLWithPath: place, isDirectory: true)
        }
    }

    func start() {
        guard !isRunning else { return }
        if Self.demo { return showDemo() }
        let flag = StopFlag(), target = self.target, bytes = Int64(size) ?? DiskSpeed.sizes[1].bytes
        self.flag = flag
        write = nil
        read = nil
        writes = [Double?](repeating: nil, count: Self.bars)
        reads = writes
        phase = .running(.writing, 0)
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            // Each bar is the mean of the pieces that fall in its stretch of the file. The screen
            // is told twenty times a second at most, however fast the pieces come.
            var sums = [[Double]](repeating: [Double](repeating: 0, count: Self.bars), count: 2)
            var counts = [[Int]](repeating: [Int](repeating: 0, count: Self.bars), count: 2)
            var last = Date.distantPast
            let result = Result {
                try DiskSpeed.run(in: target, bytes: bytes, progress: { moment in
                    let step = moment.step == .writing ? 0 : 1
                    let bar = min(Int((moment.done * Double(Self.bars)).rounded(.up)) - 1, Self.bars - 1)
                    if bar >= 0 {
                        sums[step][bar] += moment.latest
                        counts[step][bar] += 1
                    }
                    let now = Date()
                    guard now.timeIntervalSince(last) > 0.05 || moment.done == 1 else { return }
                    last = now
                    let bars = (0..<Self.bars).map { counts[step][$0] > 0 ? Optional(sums[step][$0] / Double(counts[step][$0])) : nil }
                    DispatchQueue.main.async {
                        guard self.flag === flag, self.isRunning else { return }
                        self.phase = .running(moment.step, moment.done)
                        if moment.step == .writing {
                            self.write = moment.speed
                            self.writes = bars
                        } else {
                            self.read = moment.speed
                            self.reads = bars
                        }
                    }
                }, stopped: { flag.isSet })
            }
            DispatchQueue.main.async {
                Trial.busy = false
                guard self.flag === flag else { return }
                switch result {
                case .success(let reading):
                    self.write = reading.write
                    self.read = reading.read
                    self.phase = .done
                case .failure(let error):
                    self.write = nil
                    self.read = nil
                    self.writes = [Double?](repeating: nil, count: Self.bars)
                    self.reads = self.writes
                    self.phase = error is Stopped ? .idle : .failed(error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        flag.set()
    }

    /// Puts made-up figures on the screen: a finished test, or one caught in the middle of reading.
    private func showDemo() {
        write = DiskSpeedDemo.write
        writes = DiskSpeedDemo.writes
        if Trial.presses {
            let reached = Int(Double(Self.bars) * DiskSpeedDemo.caught)
            read = DiskSpeedDemo.read * 0.985
            reads = DiskSpeedDemo.reads.enumerated().map { $0.offset < reached ? $0.element : nil }
            phase = .running(.reading, DiskSpeedDemo.caught)
        } else {
            read = DiskSpeedDemo.read
            reads = DiskSpeedDemo.reads
            phase = .done
        }
    }
}

struct DiskSpeedScreen: View {
    @ObservedObject private var model = DiskSpeedModel.shared
    @State private var targeted = false
    private let color = ToolGroup.mac.color

    var body: some View {
        // Both graphs are drawn to one scale, so the taller one is the faster one.
        let top = (model.writes + model.reads).compactMap { $0 }.max() ?? 0
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: isFailed ? Look.bad : (model.phase == .idle ? 0xE8E9EE : color), progress: fraction)
            VStack(spacing: 0) {
                HStack(alignment: .bottom, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        ControlLabel(text: "Disk or folder")
                        MenuPick(choices: model.places, value: Binding(get: { model.place }, set: { model.pick($0) }))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ControlLabel(text: "Size of the file")
                        MenuPick(choices: DiskSpeed.sizes.map { (String($0.bytes), $0.name) }, value: $model.size)
                    }
                    .frame(width: 170)
                }
                .disabled(model.isRunning)
                .opacity(model.isRunning ? 0.5 : 1)
                .padding(.horizontal, 22)
                .padding(.top, 20)
                Spacer(minLength: 14)
                HStack(spacing: 14) {
                    DiskGauge(title: "Write", speed: model.write, bars: model.writes, top: top, color: color)
                    DiskGauge(title: "Read", speed: model.read, bars: model.reads, top: top, color: color)
                }
                .padding(.horizontal, 22)
                Spacer(minLength: 14)
                if model.isRunning {
                    QuietButton(title: "Stop") { model.stop() }
                } else {
                    MainButton(title: model.phase == .idle ? "Start" : "Measure again") { model.start() }
                        .keyboardShortcut(.defaultAction)
                }
                Text(remark)
                    .font(.system(size: 11.5, weight: isFailed ? .medium : .regular))
                    .foregroundStyle(isFailed ? Ink.bad : Ink.faint)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 22)
                    .padding(.top, 16)
                    .padding(.bottom, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
        }
        .onAppear { model.load() }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { urls in
                if let first = urls.first { model.take(first) }
            }
            return true
        }
        .animation(.easeOut(duration: 0.2), value: model.isRunning)
    }

    private var isFailed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    /// The bar under the words: writing fills its first half, reading the second.
    private var fraction: Double? {
        guard case .running(let step, let done) = model.phase else { return nil }
        return step == .writing ? done / 2 : 0.5 + done / 2
    }

    private var headline: String {
        switch model.phase {
        case .idle: return "Press start"
        case .running(let step, _):
            let speed = step == .writing ? model.write : model.read
            return (step == .writing ? "Writing" : "Reading") + (speed.map { " · \(DiskSpeed.short($0)) MB/s" } ?? "")
        case .done:
            guard let write = model.write, let read = model.read else { return "Done" }
            return "Write \(DiskSpeed.short(write)) · Read \(DiskSpeed.short(read)) MB/s"
        case .failed(let reason):
            return reason.hasPrefix("There is not enough room") ? "Not enough room" : "The test did not finish"
        }
    }

    private var remark: String {
        switch model.phase {
        case .failed(let reason): return reason
        case .done:
            guard let write = model.write, let read = model.read, write > 0, read > 0 else { return "" }
            return "At these speeds a 10 GB file takes about \(Self.time(10_000 / write)) to write to \(model.placeName) and \(Self.time(10_000 / read)) to read back."
        default:
            let size = DiskSpeed.sizes.first { String($0.bytes) == model.size }?.name ?? ""
            return "A file of \(size) is written to \(model.placeName), read back and removed. Nothing else there is touched."
        }
    }

    /// A length of time in a word or two: "2 seconds", "1 min 45 s".
    static func time(_ seconds: Double) -> String {
        if seconds < 1.5 { return "a second" }
        if seconds < 90 { return "\(Int(seconds.rounded())) seconds" }
        let whole = Int(seconds.rounded())
        return whole % 60 == 0 ? "\(whole / 60) minutes" : "\(whole / 60) min \(whole % 60) s"
    }
}

/// One speed in large dot numbers, over a graph of dots: how fast each stretch of the file went,
/// from its start on the left to its end on the right.
private struct DiskGauge: View {
    let title: String
    let speed: Double?
    let bars: [Double?]
    /// The speed that reaches the top of the graph.
    let top: Double
    let color: UInt32

    private static let rows = 10

    var body: some View {
        VStack(spacing: 0) {
            Heading(text: title)
                .padding(.bottom, 14)
            DotLine(text: speed.map(DiskSpeed.short) ?? "--", color: speed == nil ? 0x55575E : color, pitch: 6, glow: speed == nil ? 0 : 0.62)
                .frame(height: 42)
            Text("megabytes a second")
                .font(.system(size: 11.5))
                .foregroundStyle(Ink.secondary)
                .padding(.top, 12)
                .padding(.bottom, 18)
            DotPicture(spec: DotSpec(columns: bars.count, rows: Self.rows, pitch: 6, cells: cells, color: color, glow: 0.45, rest: true))
                .help("How fast each stretch of the file went, from its start to its end")
        }
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
        .panel(radius: 16, fill: Color.black.opacity(0.4))
    }

    /// The dots of the graph: a bar for each stretch that has been measured, brightest at its tip.
    private var cells: [UInt8] {
        var cells = [UInt8](repeating: 0, count: bars.count * Self.rows)
        guard top > 0 else { return cells }
        for (column, bar) in bars.enumerated() {
            guard let bar else { continue }
            let height = min(max(Int((bar / top * Double(Self.rows)).rounded()), 1), Self.rows)
            for step in 0..<height {
                cells[(Self.rows - 1 - step) * bars.count + column] = step == height - 1 ? 255 : 120
            }
        }
        return cells
    }
}

/// Made-up figures for DOTBELT_DEMO: a fast drive that slows a little once its quick part is full.
enum DiskSpeedDemo {
    static let write = 2847.0
    static let read = 3196.0
    /// How far through reading the test is caught when a picture asks for one in the middle.
    static let caught = 0.6

    static var writes: [Double?] {
        (0..<DiskSpeedModel.bars).map { bar in
            let wobble = sin(Double(bar) * 1.7) * 90 + sin(Double(bar) * 0.45) * 60
            return bar == 0 ? 1900 : (bar < 30 ? 3180 + wobble : 2240 + wobble * 0.8)
        }
    }

    static var reads: [Double?] {
        (0..<DiskSpeedModel.bars).map { bar in bar == 0 ? 2500 : 3210 + sin(Double(bar) * 1.3) * 70 + cos(Double(bar) * 0.37) * 45 }
    }
}
