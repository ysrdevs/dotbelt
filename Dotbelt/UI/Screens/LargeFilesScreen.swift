import SwiftUI

/// The folder being measured, what was found in it, and the one thing picked from the list.
///
/// For a picture of the screen: DOTBELT_FILES names the folder to measure, DOTBELT_INSIDE a folder
/// in it to look inside next, DOTBELT_PICK the name of the row to pick after that, and
/// DOTBELT_VIEW=files shows the largest files instead of what is in the folder. DOTBELT_MOVE=1 then
/// bins the picked row, but only when DOTBELT_BIN names a folder to bin into instead of the Trash,
/// so a picture never reaches the real one.
final class LargeFilesModel: ObservableObject {
    static let shared = LargeFilesModel()

    enum Phase: Equatable {
        case idle
        case looking(Double, String)
        case found
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var found: LargeFiles.Found?
    /// Which list is shown: what is "inside" the folder, or the largest "files" anywhere in it.
    @Published var view = "inside" {
        didSet { if view != oldValue { picked = nil } }
    }
    @Published var picked: LargeFiles.Item?
    @Published private(set) var problem: String?
    /// What was last moved to the Trash, for the display.
    @Published private(set) var moved: String?
    /// The folders looked into on the way to this one, for going back.
    @Published private(set) var trail: [LargeFiles.Found] = []
    private var flag = StopFlag()
    private var kinds: [URL: String] = [:]
    /// What a picture has asked for and has not yet been done.
    private var staged: [String: String] = [:]

    /// How many rows of a list are shown. The rest are too small to matter.
    static let shown = 200

    init() {
        let asked = ProcessInfo.processInfo.environment
        guard let folder = Trial.files.first(where: \.isFolder) else { return }
        if asked["DOTBELT_VIEW"] == "files" { view = "files" }
        staged = asked.filter { ["DOTBELT_INSIDE", "DOTBELT_PICK"].contains($0.key) }
        if asked["DOTBELT_MOVE"] != nil, let stand = asked["DOTBELT_BIN"] {
            staged["DOTBELT_MOVE"] = "1"
            LargeFiles.bin = { url in
                let place = URL(fileURLWithPath: stand, isDirectory: true).appendingPathComponent(url.lastPathComponent)
                try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: place)
                return place
            }
        }
        look(in: folder)
    }

    /// Does the next thing a picture asked for, once a folder has been measured.
    private func stage() {
        if let inside = staged.removeValue(forKey: "DOTBELT_INSIDE"), let item = found?.items.first(where: { $0.url.lastPathComponent == inside }) {
            return open(item)
        }
        if let name = staged.removeValue(forKey: "DOTBELT_PICK") { picked = rows.first { $0.url.lastPathComponent == name } }
        if staged.removeValue(forKey: "DOTBELT_MOVE") != nil, picked != nil { bin() }
    }

    /// The rows of the list on screen, biggest first.
    var rows: [LargeFiles.Item] {
        guard let found else { return [] }
        return Array((view == "files" ? found.largest : found.items).prefix(Self.shown))
    }

    /// Takes what was dropped or chosen. The first folder among them is measured.
    func add(_ urls: [URL]) {
        guard let folder = urls.first(where: \.isFolder) else {
            if !urls.isEmpty { problem = "That is a file. Drop the folder it is in." }
            return
        }
        trail = []
        look(in: folder)
    }

    /// Looks inside one of the folders in the list.
    func open(_ item: LargeFiles.Item) {
        guard item.kind == .folder, let found, phase == .found else { return }
        trail.append(found)
        look(in: item.url)
    }

    /// Goes back to the folder this one was reached from.
    func back() {
        guard let before = trail.popLast() else { return }
        quit()
        found = before
        phase = .found
        picked = nil
        problem = nil
    }

    func reset() {
        quit()
        found = nil
        trail = []
        phase = .idle
        picked = nil
        problem = nil
        moved = nil
    }

    func stop() {
        flag.set()
    }

    /// Stops any measuring, and sees that its answer is not waited for.
    private func quit() {
        flag.set()
        flag = StopFlag()
        Trial.busy = false
    }

    private func look(in folder: URL) {
        quit()
        let flag = self.flag
        phase = .looking(0, "")
        problem = nil
        moved = nil
        picked = nil
        Trial.busy = true
        var last = Date.distantPast
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try LargeFiles.find(in: folder, progress: { fraction, label in
                    let now = Date()
                    guard now.timeIntervalSince(last) > 0.05 else { return }
                    last = now
                    DispatchQueue.main.async {
                        if self.flag === flag, case .looking = self.phase { self.phase = .looking(fraction, label) }
                    }
                }, stopped: { flag.isSet })
            }
            DispatchQueue.main.async {
                guard self.flag === flag else { return }
                Trial.busy = false
                switch result {
                case .success(let found):
                    self.found = found
                    self.phase = .found
                    if !self.staged.isEmpty { self.stage() }
                case .failure(let error):
                    // Stopped or failed on the way into a folder, the list it was reached from comes back.
                    if let before = self.trail.popLast() {
                        self.found = before
                        self.phase = .found
                    } else {
                        self.found = nil
                        self.phase = .idle
                    }
                    if !(error is Stopped) { self.problem = error.localizedDescription }
                }
            }
        }
    }

    /// Moves the picked thing to the Trash, and takes it out of every list it was in.
    func bin() {
        guard let item = picked, let found else { return }
        do {
            self.found = try LargeFiles.remove(item, from: found)
        } catch {
            problem = error.localizedDescription
            return
        }
        trail = trail.map { $0.without(item) }
        picked = nil
        problem = nil
        moved = "Moved to Trash · \(Bytes.text(item.bytes))"
    }

    /// What kind of thing a row is, in the words the Finder uses: "Folder", "Application".
    func kind(of item: LargeFiles.Item) -> String {
        if let known = kinds[item.url] { return known }
        let found = (try? item.url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription)
            ?? (item.kind == .folder ? "Folder" : "File")
        kinds[item.url] = found
        return found
    }

    /// When something was last changed, in words: "Last changed 2 November 2026".
    func age(of item: LargeFiles.Item) -> String {
        guard let changed = try? item.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return "" }
        return "Last changed " + changed.formatted(date: .long, time: .omitted)
    }

    /// The biggest files inside a folder in the list, or in the whole folder when nothing is picked.
    func biggest(in item: LargeFiles.Item?) -> [LargeFiles.Item] {
        guard let found else { return [] }
        guard let item else { return Array(found.largest.prefix(4)) }
        let inside = item.url.path + "/"
        return Array(found.largest.lazy.filter { $0.url.path.hasPrefix(inside) }.prefix(4))
    }
}

struct LargeFilesScreen: View {
    @ObservedObject private var model = LargeFilesModel.shared
    @State private var targeted = false
    @State private var sure = false
    private let color = ToolGroup.files.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: model.problem == nil ? color : Look.bad, progress: fraction)
            if model.phase == .found, let found = model.found {
                HStack(alignment: .top, spacing: 14) {
                    list(found)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
                    side(found)
                        .padding(18)
                        .frame(width: 300)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .panel()
                }
            } else {
                DropHint(
                    symbol: "align.horizontal.left.fill", color: color, title: model.phase == .idle ? "Drop a folder to measure" : "Measuring…",
                    lit: targeted, note: "Looking changes nothing.\nNothing is removed until you say so."
                ) { choose() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
            }
            footer
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { model.add($0) }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: model.phase)
        .onChange(of: model.picked) { _, _ in sure = false }
    }

    private var fraction: Double? {
        if case .looking(let fraction, _) = model.phase { return fraction }
        return nil
    }

    private var headline: String {
        switch model.phase {
        case .idle:
            return model.problem == nil ? "Drop a folder here" : "That is not a folder"
        case .looking(_, let label):
            return label.isEmpty ? "Measuring" : "Measuring · \(label)"
        case .found:
            if let moved = model.moved { return moved }
            guard let found = model.found else { return "" }
            return "\(Bytes.text(found.total)) · \(LargeFiles.grouped(found.files)) \(found.files == 1 ? "file" : "files")"
        }
    }

    private func choose() {
        model.add(Dropped.choose(files: false))
    }

    // MARK: The list

    private func list(_ found: LargeFiles.Found) -> some View {
        let rows = model.rows
        let hidden = (model.view == "files" ? found.largest.count : found.items.count) - rows.count
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                if !model.trail.isEmpty {
                    SmallIcon(symbol: "chevron.left") { model.back() }
                        .help("Back to \(model.trail.last?.folder.lastPathComponent ?? "the folder before")")
                }
                Text(found.folder.lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Text((found.folder.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: 190, alignment: .leading)
                Spacer(minLength: 8)
                Segmented(choices: [("inside", "In this folder"), ("files", "Largest files")], value: $model.view)
                    .frame(width: 226)
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .frame(height: 50)
            Rectangle().fill(Ink.line).frame(height: 1)
            if rows.isEmpty {
                Text("There is nothing in this folder.")
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { item in
                            LargeRow(
                                item: item, detail: detail(item, in: found), share: share(item, of: found), color: color,
                                picked: model.picked == item, pick: { model.picked = model.picked == item ? nil : item },
                                reveal: {
                                    // The second click of the two has just let go of the row.
                                    DispatchQueue.main.async { model.picked = item }
                                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                                },
                                open: item.kind == .folder ? { model.open(item) } : nil
                            )
                        }
                        if hidden > 0 {
                            Text("and \(LargeFiles.grouped(hidden)) smaller ones")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Ink.faint)
                                .padding(.vertical, 8)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private func share(_ item: LargeFiles.Item, of found: LargeFiles.Found) -> Double {
        found.total > 0 ? Double(item.bytes) / Double(found.total) : 0
    }

    /// The small line under a name: what it is, or where it is.
    private func detail(_ item: LargeFiles.Item, in found: LargeFiles.Found) -> String {
        let count = item.kind == .file ? "" : " · \(LargeFiles.grouped(item.files)) \(item.files == 1 ? "file" : "files")"
        if model.view == "files" {
            let parent = item.url.deletingLastPathComponent().path
            let inside = parent.count > found.folder.path.count ? String(parent.dropFirst(found.folder.path.count + 1)) : ""
            return (inside.isEmpty ? "In this folder" : inside) + count
        }
        return model.kind(of: item) + count
    }

    private static func percent(_ share: Double) -> String {
        if share <= 0 { return "0%" }
        return share < 0.01 ? "under 1%" : "\(Int((share * 100).rounded()))%"
    }

    // MARK: The side

    private func side(_ found: LargeFiles.Found) -> some View {
        let picked = model.picked
        let map = Self.map(model.rows, total: found.total, picked: picked)
        return VStack(alignment: .leading, spacing: 0) {
            Heading(text: picked.map { model.kind(of: $0) } ?? "This folder")
                .lineLimit(1)
                .padding(.bottom, 12)
            // Two pictures: the whole folder, and the picked thing's part of it. Picking dims the
            // first and lights the second on top.
            ZStack(alignment: .topLeading) {
                DotPicture(spec: DotSpec(
                    columns: Self.across, rows: Self.down, pitch: Self.pitch, cells: map.all, color: color, glow: 0.35, rest: true
                ))
                .opacity(picked == nil ? 1 : 0.34)
                if picked != nil {
                    DotPicture(spec: DotSpec(
                        columns: Self.across, rows: Self.down, pitch: Self.pitch, cells: map.picked, color: color, glow: 0.8
                    ))
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: picked)
            .padding(.bottom, 16)
            Text(picked?.url.lastPathComponent ?? found.folder.lastPathComponent)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Ink.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.bottom, 12)
            DotLine(text: Bytes.text(picked?.bytes ?? found.total).uppercased(), color: color)
                .padding(.bottom, 12)
            Text(picked.map { "\(Self.percent(share($0, of: found))) of \(found.folder.lastPathComponent)" }
                ?? "\(LargeFiles.grouped(found.files)) \(found.files == 1 ? "file" : "files") in \(LargeFiles.grouped(found.items.count)) \(found.items.count == 1 ? "item" : "items")")
                .font(.system(size: 12))
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            // As much more as there is room for.
            let biggest = model.biggest(in: picked)
            ViewThatFits(in: .vertical) {
                more(picked, biggest, in: found)
                more(picked, Array(biggest.prefix(2)), in: found)
                if let first = biggest.first {
                    Text("Biggest inside: \(first.url.lastPathComponent), \(Bytes.text(first.bytes))")
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Color.clear.frame(height: 0)
            }
            .padding(.top, 14)
            Spacer(minLength: 10)
            HStack(spacing: 8) {
                QuietButton(title: "Show in Finder", height: 30) {
                    NSWorkspace.shared.activateFileViewerSelecting([picked?.url ?? found.folder])
                }
                if let picked, picked.kind == .folder {
                    QuietButton(title: "Look inside", height: 30) { model.open(picked) }
                }
            }
        }
    }

    /// What else there is to say about the picked thing: the biggest files in it, or for a file,
    /// when it was last changed.
    @ViewBuilder private func more(_ picked: LargeFiles.Item?, _ biggest: [LargeFiles.Item], in found: LargeFiles.Found) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let picked, biggest.isEmpty {
                Text(model.age(of: picked))
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.secondary)
            } else if !biggest.isEmpty {
                Heading(text: "Biggest inside")
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                ForEach(biggest) { item in
                    HStack(spacing: 8) {
                        Text(item.url.lastPathComponent)
                            .foregroundStyle(Ink.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(Bytes.text(item.bytes))
                            .foregroundStyle(Ink.secondary)
                            .layoutPriority(1)
                    }
                    .font(.system(size: 12).monospacedDigit())
                }
            }
        }
    }

    private static let across = 44, down = 20, pitch = 6.0

    /// The dots of the map. Every row of the list gets its share of them, filled a column at a
    /// time from the left, each a little brighter or dimmer than the one before so that they can be
    /// told apart; what the list leaves out is the dimmest. The picked row's dots are given apart,
    /// to be lit at full strength on top.
    private static func map(_ rows: [LargeFiles.Item], total: Int64, picked: LargeFiles.Item?) -> (all: [UInt8], picked: [UInt8]) {
        let dots = across * down
        var order = [UInt8](repeating: 0, count: dots), chosen = [UInt8](repeating: 0, count: dots)
        guard total > 0 else { return (order, chosen) }
        let levels: [UInt8] = [255, 150, 215, 125, 185, 108, 160, 96]
        var before: Int64 = 0, filled = 0
        for (index, item) in rows.enumerated() {
            let start = Int((Double(before) / Double(total) * Double(dots)).rounded())
            before += item.bytes
            let end = min(Int((Double(before) / Double(total) * Double(dots)).rounded()), dots)
            if start < end {
                let level = index < levels.count ? levels[index] : (index % 2 == 0 ? 120 : 82)
                for dot in start..<end { order[dot] = level }
                filled = end
            }
            // Something too small for a dot of its own still shows where it would be.
            if item == picked, start < dots {
                for dot in start..<max(end, start + 1) { chosen[dot] = 255 }
            }
        }
        if filled < dots, before < total {
            for dot in filled..<dots { order[dot] = 46 }
        }
        // The dots were filled in the order they are lit: down each column. The picture wants rows.
        func turned(_ cells: [UInt8]) -> [UInt8] {
            var grid = [UInt8](repeating: 0, count: dots)
            for dot in 0..<dots { grid[(dot % down) * across + dot / down] = cells[dot] }
            return grid
        }
        return (turned(order), turned(chosen))
    }

    // MARK: The foot

    private var footer: some View {
        HStack(spacing: 10) {
            Text(remark)
                .font(.system(size: 12, weight: model.problem == nil ? .regular : .medium))
                .foregroundStyle(model.problem == nil ? Ink.secondary : Ink.bad)
                .lineLimit(2)
            Spacer()
            switch model.phase {
            case .idle:
                MainButton(title: "Choose a folder…") { choose() }
                    .keyboardShortcut(.defaultAction)
            case .looking:
                QuietButton(title: "Stop") { model.stop() }
            case .found:
                QuietButton(title: "Start over") { model.reset() }
                MainButton(title: sure ? "Click again to move it" : "Move to Trash", enabled: model.picked != nil) {
                    if sure {
                        sure = false
                        model.bin()
                    } else {
                        sure = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { sure = false }
                    }
                }
            }
        }
        .frame(height: 40)
    }

    private var remark: String {
        if let problem = model.problem { return problem }
        if let skipped = model.found?.skipped, skipped > 0, model.phase == .found {
            return "\(LargeFiles.grouped(skipped)) \(skipped == 1 ? "folder" : "folders") could not be opened, and \(skipped == 1 ? "is" : "are") not counted."
        }
        return model.phase == .found ? "What you move goes to the Trash, where you can put it back from." : ""
    }
}

/// One row of the list: what it is, a bar of dots for its share of the folder, and its size.
private struct LargeRow: View {
    let item: LargeFiles.Item
    let detail: String
    let share: Double
    let color: UInt32
    let picked: Bool
    /// Picks the row, or lets go of it if it is the one picked.
    let pick: () -> Void
    let reveal: () -> Void
    let open: (() -> Void)?
    @State private var hovering = false

    private static let dots = 24

    var body: some View {
        // Anything that takes room at all lights at least one column of the bar.
        let lit = item.bytes > 0 ? min(max(Int((share * Double(Self.dots)).rounded()), 1), Self.dots) : 0
        HStack(spacing: 12) {
            Thumbnail(url: item.url)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 8)
            DotPicture(spec: DotSpec(
                columns: Self.dots, rows: 2, pitch: 5, cells: (0..<Self.dots * 2).map { $0 % Self.dots < lit ? 255 : 0 }, color: color, glow: 0.5, rest: true
            ))
            Text(Bytes.text(item.bytes))
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Ink.primary)
                .frame(width: 72, alignment: .trailing)
            if let open {
                SmallIcon(symbol: "chevron.right", action: open)
                    .help("Look inside")
            } else {
                Color.clear.frame(width: 24, height: 24)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(picked ? Color(hex: color, opacity: 0.16) : hovering ? Color.white.opacity(0.045) : .clear)
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(hex: color, opacity: picked ? 0.55 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: pick)
        .simultaneousGesture(TapGesture(count: 2).onEnded { reveal() })
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
    }
}
