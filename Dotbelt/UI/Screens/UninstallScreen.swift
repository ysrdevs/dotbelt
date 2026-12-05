import SwiftUI
import UniformTypeIdentifiers

/// The apps on this Mac, the one chosen, and which of its things are ticked to go.
final class UninstallModel: ObservableObject {
    static let shared = UninstallModel()
    /// With DOTBELT_DEMO=1 everything shown is made up: nothing real is read and nothing can be moved.
    static let demo = ProcessInfo.processInfo.environment["DOTBELT_DEMO"] == "1"

    enum Phase: Equatable {
        case idle
        case looking
        case found
        case moved(Int, Int64)
    }

    @Published private(set) var apps: [Uninstall.App] = []
    /// The size of each app, as it is measured.
    @Published private(set) var sizes: [URL: Int64] = [:]
    @Published private(set) var chosen: Uninstall.App?
    @Published private(set) var plan: Uninstall.Plan?
    @Published var ticked: Set<URL> = []
    @Published private(set) var phase = Phase.idle
    @Published private(set) var problem: String?
    /// Why each thing that would not move is still there.
    @Published private(set) var stuck: [URL: String] = [:]

    private var ticket = 0
    private var listed = false
    private var listing = false
    private var moving = false
    /// The apps whose sizes are being worked out at this moment.
    private var measuring: Set<URL> = []
    /// The app to choose once the list is in. DOTBELT_PICK names it, for taking a picture.
    private var wanted = ProcessInfo.processInfo.environment["DOTBELT_PICK"]
    /// How many things are being read or measured. A picture waits until there are none.
    private var working = 0 {
        didSet { Trial.busy = working > 0 }
    }

    init() {
        if !Self.demo, !Trial.files.isEmpty { add(Trial.files) }
    }

    /// Reads the list of apps, every time the page is shown: apps come and go.
    func load() {
        if Self.demo {
            guard !listed else { return }
            listed = true
            apps = UninstallDemo.apps.map(\.app)
            sizes = Dictionary(uniqueKeysWithValues: UninstallDemo.apps.map { ($0.app.url, $0.bytes) })
            pick()
            return
        }
        guard !listing else { return }
        listing = true
        working += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let apps = Uninstall.apps(.real)
            DispatchQueue.main.async {
                self.working -= 1
                self.listing = false
                self.apps = apps
                self.sizes = self.sizes.filter { size in apps.contains { $0.url == size.key } }
                self.pick()
                self.measure(apps.filter { self.sizes[$0.url] == nil && !self.measuring.contains($0.url) })
            }
        }
    }

    private func pick() {
        guard let name = wanted, let app = apps.first(where: { $0.name == name }) else { return }
        wanted = nil
        choose(app)
        // In the demo the button can be pressed for a picture too, since nothing is real.
        if Self.demo, Trial.presses { bin() }
    }

    /// Measures the apps a few at a time, filling in the list as the sizes come.
    private func measure(_ apps: [Uninstall.App]) {
        guard !apps.isEmpty else { return }
        working += 1
        measuring.formUnion(apps.map(\.url))
        DispatchQueue.global(qos: .utility).async {
            let lock = NSLock(), lanes = 6
            var fresh: [URL: Int64] = [:], last = Date()
            DispatchQueue.concurrentPerform(iterations: lanes) { lane in
                for index in stride(from: lane, to: apps.count, by: lanes) {
                    let bytes = apps[index].url.bytes
                    lock.lock()
                    fresh[apps[index].url] = bytes
                    let batch = Date().timeIntervalSince(last) > 0.2 ? fresh : [:]
                    if !batch.isEmpty {
                        fresh = [:]
                        last = Date()
                    }
                    lock.unlock()
                    if !batch.isEmpty { DispatchQueue.main.async { self.sizes.merge(batch) { $1 } } }
                }
            }
            DispatchQueue.main.async {
                self.sizes.merge(fresh) { $1 }
                self.measuring.subtract(apps.map(\.url))
                self.working -= 1
            }
        }
    }

    /// Takes an app dropped on the page, or chosen with the usual panel.
    func add(_ urls: [URL]) {
        guard !Self.demo, !urls.isEmpty else { return }
        guard let app = urls.lazy.compactMap({ Uninstall.app(at: $0) }).first else {
            problem = "That is not an app."
            return
        }
        choose(app)
    }

    /// Looks for everything that belongs to an app, and ticks what this account can move.
    func choose(_ app: Uninstall.App) {
        ticket += 1
        let mine = ticket
        problem = nil
        stuck = [:]
        chosen = app
        if Self.demo {
            show(UninstallDemo.plan(for: app))
            return
        }
        guard app.url.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else {
            clear()
            problem = "\(Look.name) cannot remove itself."
            return
        }
        plan = nil
        phase = .looking
        working += 1
        let known = sizes[app.url]
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Uninstall.plan(for: app.url, in: .real, bytes: known) }
            DispatchQueue.main.async {
                self.working -= 1
                guard self.ticket == mine else { return }
                switch result {
                case .success(let plan):
                    self.show(plan)
                case .failure(let error):
                    self.clear()
                    self.problem = error.localizedDescription
                }
            }
        }
    }

    private func show(_ plan: Uninstall.Plan) {
        self.plan = plan
        ticked = Set(plan.items.filter(\.movable).map(\.url))
        phase = .found
    }

    func clear() {
        ticket += 1
        chosen = nil
        plan = nil
        ticked = []
        stuck = [:]
        problem = nil
        phase = .idle
    }

    func toggle(_ item: Uninstall.Item) {
        guard item.movable else { return }
        if ticked.contains(item.url) { ticked.remove(item.url) } else { ticked.insert(item.url) }
    }

    /// The space the ticked things take up.
    var bytes: Int64 {
        (plan?.items ?? []).filter { ticked.contains($0.url) }.reduce(0) { $0 + ($1.bytes ?? 0) }
    }

    func reveal(_ url: URL) {
        guard !Self.demo else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Moves what is ticked to the Trash.
    func bin() {
        guard let plan, !ticked.isEmpty, !moving else { return }
        let going = ticked
        if Self.demo {
            // Nothing here is real, so nothing is moved.
            finish(plan, moved: plan.items.filter { going.contains($0.url) }, stuck: [])
            return
        }
        let path = plan.app.url.standardizedFileURL.path
        if going.contains(plan.app.url), NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.standardizedFileURL.path == path }) {
            problem = "Quit \(plan.app.name) first."
            return
        }
        moving = true
        working += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Uninstall.trash(plan, going)
            // Anything that went by itself in the meantime is not listed as still there.
            let stuck = Set(result.stuck.map(\.item.url))
            let vanished = plan.items.filter {
                !stuck.contains($0.url) && (try? FileManager.default.attributesOfItem(atPath: $0.url.path)) == nil
            }
            DispatchQueue.main.async {
                self.working -= 1
                self.moving = false
                self.finish(plan, moved: result.moved, stuck: result.stuck, vanished: vanished)
            }
        }
    }

    private func finish(
        _ plan: Uninstall.Plan, moved: [Uninstall.Item], stuck: [(item: Uninstall.Item, why: String)], vanished: [Uninstall.Item] = []
    ) {
        let gone = Set(moved.map(\.url))
        let away = gone.union(vanished.map(\.url))
        var left = plan
        left.items.removeAll { away.contains($0.url) }
        ticked.subtract(away)
        self.stuck = Dictionary(stuck.map { ($0.item.url, $0.why) }) { first, _ in first }
        problem = stuck.isEmpty ? nil : (stuck.count == 1 ? "One thing could not be moved." : "\(stuck.count) things could not be moved.")
        // What is left stays on show, so that it can be found in Finder.
        self.plan = left.items.isEmpty ? nil : left
        if left.items.isEmpty { chosen = nil }
        if !gone.isEmpty {
            phase = .moved(gone.count, moved.reduce(0) { $0 + ($1.bytes ?? 0) })
        } else if left.items.isEmpty {
            phase = .idle
        }
        if away.contains(plan.app.url) {
            apps.removeAll { $0.url == plan.app.url }
            sizes[plan.app.url] = nil
        }
    }
}

struct UninstallScreen: View {
    @ObservedObject private var model = UninstallModel.shared
    @State private var query = ""
    @State private var targeted = false
    @State private var sure = false
    private let color = ToolGroup.mac.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: model.problem == nil ? color : Look.bad)
            HStack(alignment: .top, spacing: 14) {
                list
                    .frame(width: 280)
                    .frame(maxHeight: .infinity)
                    .panel()
                Group {
                    if let plan = model.plan {
                        found(plan)
                    } else if let app = model.chosen, model.phase == .looking {
                        looking(app)
                    } else {
                        DropHint(
                            symbol: "xmark.app", color: color, title: title, lit: targeted,
                            note: "The app and what it left behind go to the Trash.\nNothing is moved until you say so."
                        ) { if !UninstallModel.demo { model.add(Dropped.choose(folders: false, kinds: [.applicationBundle])) } }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
            }
            footer
        }
        .onAppear { model.load() }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { model.add($0) }
            return true
        }
        .onChange(of: model.ticked) { _, _ in sure = false }
        .animation(.easeOut(duration: 0.18), value: model.phase)
    }

    private var title: String {
        if case .moved = model.phase { return "Moved to the Trash" }
        return "Choose an app, or drop one here"
    }

    private var headline: String {
        if let problem = model.problem {
            let short = problem.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return short.count <= 32 ? short : "That cannot be removed"
        }
        switch model.phase {
        case .looking:
            return "Looking for leftovers"
        case .moved(let count, let bytes):
            return "Moved \(count) to Trash · \(Bytes.text(bytes))"
        case .found:
            let count = model.ticked.count
            let things = "\(count) \(count == 1 ? "thing" : "things") · \(Bytes.text(model.bytes))"
            let named = "\(model.plan?.app.name ?? "") · \(things)"
            return named.count <= 32 ? named : things + " to Trash"
        case .idle:
            return model.apps.isEmpty ? "Reading the apps" : "\(model.apps.count) apps · choose or drop one"
        }
    }

    /// Every app on offer, with a box to search them by.
    private var list: some View {
        let words = query.lowercased().split(separator: " ")
        let shown = model.apps.filter { app in
            words.allSatisfy { app.name.lowercased().contains($0) || (app.identifier ?? "").lowercased().contains($0) }
        }
        return VStack(spacing: 0) {
            Field(prompt: "Search \(model.apps.count) apps", text: $query)
                .padding(10)
            Rectangle().fill(Ink.line).frame(height: 1)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shown) { app in
                            AppRow(app: app, bytes: model.sizes[app.url], picked: model.chosen?.url == app.url, color: color) {
                                model.choose(app)
                            }
                        }
                        if shown.isEmpty, !model.apps.isEmpty {
                            Text("No app matches.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Ink.secondary)
                                .padding(.top, 24)
                        }
                    }
                    .padding(8)
                }
                .scrollIndicators(.never)
                // An app that was dropped on the page is brought into view in the list.
                .onChange(of: model.chosen?.url) { _, url in
                    if let url { withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo(url) } }
                }
            }
        }
    }

    private func looking(_ app: Uninstall.App) -> some View {
        VStack(spacing: 14) {
            AppFace(url: app.url, size: 64)
            Text("Looking for what \(app.name) left behind…")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Ink.secondary)
        }
    }

    /// The chosen app, how much would go, and everything of its that was found.
    private func found(_ plan: Uninstall.Plan) -> some View {
        let going = plan.items.filter { model.ticked.contains($0.url) }
        let app = going.filter { $0.kind == .app }.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let rest = going.filter { $0.kind != .app }.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let all = max(plan.items.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }, 1)
        // After a move, what is shown is what stayed behind, and the number is what went.
        let moved: Int64? = { if case .moved(_, let bytes) = model.phase { return bytes } else { return nil } }()
        return VStack(spacing: 0) {
            HStack(spacing: 13) {
                AppFace(url: plan.app.url, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(plan.app.name)
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(Ink.primary)
                        .lineLimit(1)
                    Text(plan.app.identifier ?? "No identifier, so only the app was looked for")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Ink.faint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 10)
                VStack(alignment: .trailing, spacing: 8) {
                    DotLine(text: Bytes.text(moved ?? app + rest), color: color)
                    Heading(text: moved == nil ? "To the Trash" : "Moved to the Trash")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            ShareBar(
                first: moved == nil ? Double(app) / Double(all) : 1, second: moved == nil ? Double(rest) / Double(all) : 0, color: color
            )
            .padding(.horizontal, 18)
            .padding(.top, 12)
            HStack(spacing: 18) {
                if moved == nil {
                    BarKey(text: "The app", value: Bytes.text(app), color: Color(hex: color))
                    BarKey(text: "Left behind", value: Bytes.text(rest), color: Color(hex: color, opacity: 0.45))
                } else {
                    Text(plan.items.count == 1 ? "One thing is still on this Mac" : "\(plan.items.count) things are still on this Mac")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Ink.secondary)
                }
                Spacer()
                Text(plan.shares ? "Another copy is installed, so shared files stay" : "\(going.count) of \(plan.items.count) ticked")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
            }
            .padding(.horizontal, 18)
            .padding(.top, 9)
            .padding(.bottom, 12)
            Rectangle().fill(Ink.line).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(plan.items) { item in
                        ThingRow(
                            item: item, ticked: model.ticked.contains(item.url), why: model.stuck[item.url], color: color,
                            toggle: { model.toggle(item) }, reveal: { model.reveal(item.url) }
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
        }
    }

    private var footer: some View {
        let count = model.ticked.count
        return HStack(spacing: 10) {
            Text(model.problem ?? "Everything goes to the Trash, where you can put it back from.")
                .font(.system(size: 12, weight: model.problem == nil ? .regular : .medium))
                .foregroundStyle(model.problem == nil ? Ink.secondary : Ink.bad)
                .lineLimit(2)
            Spacer()
            if model.plan != nil { QuietButton(title: "Choose another") { model.clear() } }
            MainButton(
                title: count == 0 ? "Move to Trash" : (sure ? "Click again to move \(count)" : "Move \(count) to Trash"),
                enabled: count > 0 && model.phase != .looking
            ) {
                if sure {
                    sure = false
                    model.bin()
                } else {
                    sure = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { sure = false }
                }
            }
        }
        .frame(height: 40)
    }
}

/// One app in the list: its icon, its name and its size.
private struct AppRow: View {
    let app: Uninstall.App
    let bytes: Int64?
    let picked: Bool
    let color: UInt32
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 10) {
                AppFace(url: app.url, size: 30)
                Text(app.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text(bytes.map { Bytes.text($0) } ?? "")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(picked ? Ink.primary : Ink.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(picked ? Color(hex: color, opacity: 0.13) : (hovering ? Color.white.opacity(0.045) : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(hex: color, opacity: picked ? 0.45 : 0), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// One thing that would go: a tick, what it is, where it is and how big.
private struct ThingRow: View {
    let item: Uninstall.Item
    let ticked: Bool
    /// Why it would not move, after a try.
    let why: String?
    let color: UInt32
    let toggle: () -> Void
    let reveal: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            box
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.kind.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(item.movable ? Ink.primary : Ink.secondary)
                    if let remark {
                        Text("· " + remark)
                            .font(.system(size: 11.5))
                            .foregroundStyle(why == nil ? Ink.faint : Ink.bad)
                    }
                }
                .lineLimit(1)
                Text((item.url.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if !item.movable || why != nil || hovering {
                QuietButton(title: "Reveal", height: 26, action: reveal)
                    .help("Show it in Finder")
            }
            Text(item.bytes.map { Bytes.text($0) } ?? "Not measured")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(ticked ? Ink.primary : Ink.faint)
                .lineLimit(1)
                .frame(width: 84, alignment: .trailing)
                .help(item.bytes == nil ? "macOS keeps what is inside a container private." : "")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? Color.white.opacity(0.045) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: toggle)
    }

    private var remark: String? {
        if let why { return why.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        return item.movable ? nil : "needs an administrator"
    }

    @ViewBuilder private var box: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        if item.movable {
            shape.fill(ticked ? Color(hex: color) : Color.white.opacity(0.08))
                .frame(width: 18, height: 18)
                .overlay {
                    if ticked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .heavy))
                            .foregroundStyle(Color.black)
                    }
                }
                .help(ticked ? "Will go to the Trash" : "Will stay")
        } else {
            shape.fill(Color.white.opacity(0.04))
                .frame(width: 18, height: 18)
                .overlay {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Ink.faint)
                }
                .help("This account cannot move it")
        }
    }
}

/// A bar of dots split in two: how much of everything found is the app, and how much it left behind.
/// What is not ticked stays dark.
private struct ShareBar: View {
    let first: Double
    let second: Double
    let color: UInt32

    var body: some View {
        GeometryReader { area in
            let pitch = 4.0, rows = 3
            let columns = max(Int(area.size.width / pitch), 2)
            let bright = first > 0 ? min(max(Int((first * Double(columns)).rounded()), 1), columns) : 0
            let dim = second > 0 ? min(max(Int((second * Double(columns)).rounded()), 1), columns - bright) : 0
            let row = (0..<columns).map { UInt8($0 < bright ? 255 : ($0 < bright + dim ? 105 : 0)) }
            DotPicture(spec: DotSpec(
                columns: columns, rows: rows, pitch: pitch, cells: Array(repeating: row, count: rows).flatMap { $0 }, color: color,
                glow: 0.5, rest: true
            ))
        }
        .frame(height: 12)
    }
}

/// What a part of the bar stands for.
private struct BarKey: View {
    let text: String
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).foregroundStyle(Ink.secondary)
            Text(value).foregroundStyle(Ink.primary).monospacedDigit()
        }
        .font(.system(size: 11.5, weight: .medium))
    }
}

/// An app's icon. In the demo it is a made-up one, and nothing is read.
struct AppFace: View {
    let url: URL
    var size: CGFloat = 30

    private static var kept: [URL: NSImage] = [:]

    var body: some View {
        if UninstallModel.demo {
            let made = UninstallDemo.apps.first { $0.app.url == url }
            RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                .fill(LinearGradient(
                    colors: [
                        Color(hue: made?.hue ?? 0, saturation: made == nil ? 0 : 0.5, brightness: 0.98),
                        Color(hue: made?.hue ?? 0, saturation: made == nil ? 0 : 0.78, brightness: 0.62),
                    ],
                    startPoint: .top, endPoint: .bottom
                ))
                .overlay {
                    Image(systemName: made?.symbol ?? "app.fill")
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(Color.white)
                }
                .padding(size * 0.07)
                .frame(width: size, height: size)
        } else {
            Image(nsImage: Self.icon(url))
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        }
    }

    private static func icon(_ url: URL) -> NSImage {
        if let image = kept[url] { return image }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        kept[url] = image
        return image
    }
}

/// Made-up apps and leftovers for DOTBELT_DEMO, so that the screens can be shown without reading
/// anything from a real Mac. None of these places exist.
enum UninstallDemo {
    struct Made {
        let app: Uninstall.App
        let bytes: Int64
        let symbol: String
        let hue: Double
    }

    static let apps: [Made] = [
        made("Brightdock", 48.2, "square.grid.3x3.fill", 0.11),
        made("Fernmail", 184, "envelope.fill", 0.39),
        made("Fontloft", 22.6, "textformat", 0.86),
        made("Kilnframe", 3860, "play.rectangle.fill", 0.97),
        made("Pagelantern", 73.4, "book.fill", 0.03),
        made("Pixelbarn", 1380, "camera.aperture", 0.61),
        made("Podlark", 127, "dot.radiowaves.left.and.right", 0.77),
        made("Quillstack", 58.9, "pencil.line", 0.14),
        made("Slatejot", 41.3, "note.text", 0.08),
        made("Syncwillow", 312, "arrow.triangle.2.circlepath", 0.47),
        made("Tallygrid", 268, "tablecells.fill", 0.33),
        made("Tonewell", 4820, "waveform", 0.54),
        made("Tunnelfinch", 96.7, "lock.shield.fill", 0.68),
        made("Voxelyard", 2140, "cube.fill", 0.58),
    ]

    private static func made(_ name: String, _ megabytes: Double, _ symbol: String, _ hue: Double) -> Made {
        Made(
            app: Uninstall.App(
                url: place("/Applications/\(name).app"), name: name, identifier: "com.example." + name.lowercased(),
                names: [name.lowercased()]
            ),
            bytes: Int64(megabytes * 1_000_000), symbol: symbol, hue: hue
        )
    }

    /// A place that is only a name: the disk is not asked about it.
    static func place(_ path: String) -> URL {
        URL(fileURLWithPath: path, isDirectory: false)
    }

    /// What an app like this would leave behind. The sizes follow from the app's own, so every app
    /// has its own believable set.
    static func plan(for app: Uninstall.App) -> Uninstall.Plan {
        let id = app.identifier ?? "com.example.app"
        let size = Double(apps.first { $0.app.url == app.url }?.bytes ?? 100_000_000)
        let home = NSHomeDirectory() + "/Library/"
        func thing(_ path: String, _ kind: Uninstall.Item.Kind, _ bytes: Double, movable: Bool = true) -> Uninstall.Item {
            Uninstall.Item(url: place(path), kind: kind, bytes: Int64(bytes), movable: movable)
        }
        var items = [
            thing(app.url.path, .app, size),
            thing(home + "Application Support/" + app.name, .support, size * 0.2986),
            thing(home + "Caches/" + id, .caches, size * 0.0699),
            thing(home + "Preferences/" + id + ".plist", .settings, 20_480),
            thing(home + "Saved Application State/" + id + ".savedState", .state, 1_310_000),
            thing(home + "Logs/" + app.name, .logs, size * 0.0019),
        ]
        // The bigger apps bring something that starts by itself, and a helper only an administrator can move.
        if size > 200_000_000 {
            items.append(thing(home + "LaunchAgents/" + id + ".updater.plist", .background, 1_024))
            items.append(thing("/Library/LaunchDaemons/" + id + ".helper.plist", .background, 1_024, movable: false))
            items.append(thing("/Library/PrivilegedHelperTools/" + id + ".helper", .helper, 2_800_000, movable: false))
        }
        return Uninstall.Plan(app: app, items: items)
    }
}
