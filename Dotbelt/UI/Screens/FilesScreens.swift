import SwiftUI

/// The files being renamed, the rule, and the last rename, kept so it can be undone.
final class RenameModel: ObservableObject {
    static let shared = RenameModel()

    @Published var files: [URL] = []
    @Published var rule = RenameRule()
    @Published private(set) var undoable: [(from: URL, to: URL)] = []
    @Published private(set) var message: String?
    @Published private(set) var failed = false

    init() {
        if !Trial.files.isEmpty { add(Trial.files) }
    }

    var names: [String] { Renamer.names(for: files, rule: rule) }

    func add(_ urls: [URL]) {
        for url in urls where !files.contains(url) { files.append(url) }
        undoable = []
        message = nil
    }

    func clear() {
        files = []
        undoable = []
        message = nil
    }

    func apply() {
        do {
            let moves = try Renamer.apply(files, names: names)
            // The list now shows the files under their new names.
            let moved = Dictionary(uniqueKeysWithValues: moves.map { ($0.from, $0.to) })
            files = files.map { moved[$0] ?? $0 }
            undoable = moves
            failed = false
            message = "Renamed \(moves.count) \(moves.count == 1 ? "file" : "files")"
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }

    func undo() {
        do {
            try Renamer.undo(undoable)
            let back = Dictionary(uniqueKeysWithValues: undoable.map { ($0.to, $0.from) })
            files = files.map { back[$0] ?? $0 }
            undoable = []
            failed = false
            message = "Put the old names back"
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }
}

struct RenameScreen: View {
    @ObservedObject private var model = RenameModel.shared
    @State private var targeted = false
    private let color = ToolGroup.files.color

    var body: some View {
        let names = model.names
        let problems = Renamer.problems(for: model.files, names: names)
        let changing = zip(model.files, names).filter { $0.lastPathComponent != $1 }.count
        VStack(spacing: 14) {
            DotDisplay(text: headline(changing, problems.count), color: problems.isEmpty && !model.failed ? color : Look.bad)
            HStack(alignment: .top, spacing: 14) {
                Group {
                    if model.files.isEmpty {
                        DropHint(
                            symbol: "character.cursor.ibeam", color: color, title: "Drop the files to rename", lit: targeted,
                            note: "This tool changes the names of your files.\nEvery rename can be undone."
                        ) { model.add(Dropped.choose()) }
                    } else {
                        list(names, problems)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
                rules
                    .padding(18)
                    .frame(width: 300)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .panel()
            }
            HStack(spacing: 10) {
                if let message = model.message, model.failed {
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Ink.bad)
                        .lineLimit(2)
                } else {
                    Text("Names change where the files are. Nothing is copied or moved.")
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.secondary)
                }
                Spacer()
                if !model.undoable.isEmpty { QuietButton(title: "Undo") { model.undo() } }
                MainButton(
                    title: changing == 0 ? "Rename" : "Rename \(changing) \(changing == 1 ? "file" : "files")",
                    enabled: changing > 0 && problems.isEmpty
                ) { model.apply() }
                .keyboardShortcut(.defaultAction)
            }
            .frame(height: 40)
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { model.add($0) }
            return true
        }
    }

    private func headline(_ changing: Int, _ clashes: Int) -> String {
        if model.files.isEmpty { return "Drop files here" }
        if clashes > 0 { return "\(clashes) \(clashes == 1 ? "name" : "names") cannot be used" }
        if let message = model.message, !model.failed, changing == 0 { return message }
        return "\(model.files.count) files · \(changing) will change"
    }

    private func list(_ names: [String], _ problems: [Int: String]) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.files.enumerated()), id: \.element) { index, file in
                        let changed = file.lastPathComponent != names[index]
                        HStack(spacing: 10) {
                            Text(file.lastPathComponent)
                                .foregroundStyle(changed ? Ink.secondary : Ink.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(changed ? Color(hex: color) : Ink.faint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(names[index])
                                    .foregroundStyle(problems[index] != nil ? Ink.bad : (changed ? Ink.primary : Ink.faint))
                                if let problem = problems[index] {
                                    Text(problem).font(.system(size: 10.5)).foregroundStyle(Ink.bad)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.system(size: 12.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                    }
                }
                .padding(.vertical, 8)
            }
            Rectangle().fill(Ink.line).frame(height: 1)
            HStack {
                QuietButton(title: "Add more…", symbol: "plus", height: 30) { model.add(Dropped.choose()) }
                Spacer()
                QuietButton(title: "Clear", height: 30) { model.clear() }
            }
            .padding(10)
        }
    }

    @ViewBuilder private var rules: some View {
        let tint = Color(hex: color)
        VStack(alignment: .leading, spacing: 12) {
            Heading(text: "What to do")
            MenuPick(
                choices: [("replace", "Replace text"), ("add", "Add text"), ("number", "Number them"), ("capitals", "Change capitals")],
                value: Binding(get: { model.rule.kind.rawValue }, set: { model.rule.kind = RenameRule.Kind(rawValue: $0) ?? .replace })
            )
            .padding(.bottom, 6)
            switch model.rule.kind {
            case .replace:
                ControlLabel(text: "Find")
                Field(prompt: "IMG_", text: $model.rule.find, mono: true)
                ControlLabel(text: "Replace with")
                Field(prompt: "Nothing", text: $model.rule.with, mono: true)
                Switch(label: "Ignore capitals", isOn: $model.rule.ignoreCase, tint: tint)
            case .add:
                ControlLabel(text: "Text to add")
                Field(prompt: "2026 ", text: $model.rule.text, mono: true)
                Segmented(
                    choices: [("start", "At the start"), ("end", "At the end")],
                    value: Binding(get: { model.rule.atEnd ? "end" : "start" }, set: { model.rule.atEnd = $0 == "end" })
                )
            case .number:
                ControlLabel(text: "Name")
                Field(prompt: "Keep each file's own name", text: $model.rule.base, mono: true)
                // The label and its short box share a row: with a row each, this rule is too tall
                // for the smallest window.
                HStack {
                    ControlLabel(text: "First number")
                    Spacer()
                    Field(prompt: "1", text: Binding(get: { String(model.rule.start) }, set: { model.rule.start = Int($0) ?? 1 }), mono: true)
                        .frame(width: 96)
                }
                ControlLabel(text: "Digits")
                Segmented(
                    choices: [("1", "1"), ("2", "01"), ("3", "001"), ("4", "0001")],
                    value: Binding(get: { String(model.rule.digits) }, set: { model.rule.digits = Int($0) ?? 2 })
                )
            case .capitals:
                Segmented(choices: [("lower", "lower"), ("upper", "UPPER"), ("title", "Title")], value: $model.rule.capitals)
            }
            Spacer(minLength: 0)
            Text("Endings such as .jpg are never changed.")
                .font(.system(size: 11))
                .foregroundStyle(Ink.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The folders being searched for copies, what was found, and which copies are marked to go.
final class DuplicatesModel: ObservableObject {
    static let shared = DuplicatesModel()

    enum Phase: Equatable {
        case idle
        case looking(Double, String)
        case found
        case binned(Int, Int64)
    }

    @Published var folders: [URL] = []
    @Published private(set) var phase = Phase.idle
    @Published private(set) var matches: [Duplicates.Match] = []
    @Published var marked: Set<URL> = []
    @Published private(set) var problem: String?
    private var flag = StopFlag()

    init() {
        if !Trial.files.isEmpty {
            add(Trial.files)
            if Trial.presses { look() }
        }
    }

    func add(_ urls: [URL]) {
        guard phase == .idle else { return }
        for url in urls where url.isFolder && !folders.contains(url) { folders.append(url) }
    }

    func reset() {
        flag.set()
        folders = []
        matches = []
        marked = []
        phase = .idle
        problem = nil
    }

    /// The space the marked copies take up.
    var spare: Int64 {
        matches.reduce(0) { total, match in total + match.bytes * Int64(match.files.filter { marked.contains($0) }.count) }
    }

    func look() {
        guard !folders.isEmpty else { return }
        let flag = StopFlag(), folders = self.folders
        self.flag = flag
        phase = .looking(0, "")
        problem = nil
        Trial.busy = true
        var last = Date.distantPast
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try Duplicates.find(in: folders, progress: { fraction, label in
                    let now = Date()
                    guard now.timeIntervalSince(last) > 0.05 else { return }
                    last = now
                    DispatchQueue.main.async {
                        if self.flag === flag, case .looking = self.phase { self.phase = .looking(fraction, label) }
                    }
                }, stopped: { flag.isSet })
            }
            DispatchQueue.main.async {
                Trial.busy = false
                guard self.flag === flag else { return }
                switch result {
                case .success(let matches):
                    self.matches = matches
                    // Every copy but the first of each set is marked to go.
                    self.marked = Set(matches.flatMap { $0.files.dropFirst() })
                    self.phase = .found
                case .failure(let error):
                    self.phase = .idle
                    if !(error is Stopped) { self.problem = error.localizedDescription }
                }
            }
        }
    }

    func stop() {
        flag.set()
    }

    /// Moves the marked copies to the Trash. A set never loses its last copy.
    func bin() {
        var going: [URL] = []
        for match in matches {
            let chosen = match.files.filter { marked.contains($0) }
            going += chosen.count == match.files.count ? Array(chosen.dropFirst()) : chosen
        }
        let freed = spare
        let failed = Duplicates.trash(going)
        problem = failed > 0 ? "\(failed) files could not be moved to the Trash." : nil
        matches = []
        marked = []
        phase = .binned(going.count - failed, freed)
    }
}

struct DuplicatesScreen: View {
    @ObservedObject private var model = DuplicatesModel.shared
    @State private var targeted = false
    @State private var sure = false
    private let color = ToolGroup.files.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: model.problem == nil ? color : Look.bad, progress: fraction)
            Group {
                switch model.phase {
                case .found where !model.matches.isEmpty:
                    results
                case .idle where !model.folders.isEmpty:
                    chosen
                default:
                    DropHint(
                        symbol: "square.on.square", color: color, title: title, lit: targeted,
                        note: "Copies are matched by what is in them, not by name.\nNothing is removed until you say so."
                    ) { model.add(Dropped.choose(files: false)) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
            HStack(spacing: 10) {
                Text(model.problem ?? "Copies go to the Trash, where you can put them back from.")
                    .font(.system(size: 12, weight: model.problem == nil ? .regular : .medium))
                    .foregroundStyle(model.problem == nil ? Ink.secondary : Ink.bad)
                Spacer()
                switch model.phase {
                case .idle:
                    MainButton(title: "Look for copies", enabled: !model.folders.isEmpty) { model.look() }
                        .keyboardShortcut(.defaultAction)
                case .looking:
                    QuietButton(title: "Stop") { model.stop() }
                case .found, .binned:
                    QuietButton(title: "Start over") { model.reset() }
                    if case .found = model.phase, !model.marked.isEmpty {
                        MainButton(title: sure ? "Click again to move \(model.marked.count)" : "Move \(model.marked.count) to Trash") {
                            if sure { model.bin() } else { sure = true }
                            if sure {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { sure = false }
                            }
                        }
                    }
                }
            }
            .frame(height: 40)
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { model.add($0) }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: model.phase)
    }

    private var fraction: Double? {
        if case .looking(let fraction, _) = model.phase { return fraction }
        return nil
    }

    private var title: String {
        switch model.phase {
        case .binned: return "Done. Drop folders to look again"
        case .found: return "No copies were found"
        case .looking: return "Looking…"
        case .idle: return "Drop the folders to look through"
        }
    }

    private var headline: String {
        switch model.phase {
        case .idle:
            return model.folders.isEmpty ? "Drop folders here" : "\(model.folders.count) \(model.folders.count == 1 ? "folder" : "folders") to look through"
        case .looking(_, let label):
            return label.isEmpty ? "Looking" : "Looking · \(label)"
        case .found:
            if model.matches.isEmpty { return "No copies found" }
            return "\(model.matches.count) \(model.matches.count == 1 ? "set" : "sets") · \(Bytes.text(model.spare)) to free"
        case .binned(let count, let bytes):
            return "Moved \(count) to Trash · \(Bytes.text(bytes))"
        }
    }

    private var chosen: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.folders, id: \.self) { folder in
                        HStack(spacing: 12) {
                            Thumbnail(url: folder)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.lastPathComponent)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Ink.primary)
                                Text((folder.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Ink.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            Spacer()
                            SmallIcon(symbol: "xmark") { model.folders.removeAll { $0 == folder } }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 52)
                    }
                }
                .padding(8)
            }
            Rectangle().fill(Ink.line).frame(height: 1)
            HStack {
                QuietButton(title: "Add a folder…", symbol: "plus", height: 30) { model.add(Dropped.choose(files: false)) }
                Spacer()
            }
            .padding(10)
        }
    }

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(model.matches) { match in
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Heading(text: "\(match.files.count) the same · \(Bytes.text(match.bytes)) each")
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                        ForEach(match.files, id: \.self) { file in
                            let going = model.marked.contains(file)
                            HStack(spacing: 10) {
                                Button {
                                    if going { model.marked.remove(file) } else { model.marked.insert(file) }
                                } label: {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(going ? Color(hex: color) : Color.white.opacity(0.08))
                                        .frame(width: 18, height: 18)
                                        .overlay {
                                            if going {
                                                Image(systemName: "trash.fill")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(Color.black)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(going ? "Will go to the Trash" : "Will be kept")
                                Text(file.lastPathComponent)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(going ? Ink.secondary : Ink.primary)
                                    .strikethrough(going, color: Ink.faint)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text((file.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Ink.faint)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                Spacer(minLength: 0)
                                if !going {
                                    Text("Keep")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(Color(hex: color))
                                }
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        }
                        .padding(.bottom, 2)
                    }
                    .padding(.bottom, 6)
                    .panel(radius: 14, fill: Color.black.opacity(0.35))
                }
            }
            .padding(10)
        }
    }
}
