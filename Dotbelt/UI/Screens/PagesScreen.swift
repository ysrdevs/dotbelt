import PDFKit
import SwiftUI

/// The pages of one PDF laid out to be put in order: each can be moved, turned or taken out, and the
/// result is saved as a new PDF. The original is never changed.
final class PagesModel: ObservableObject {
    static let shared = PagesModel()

    /// One page as it will be in the new PDF.
    struct Leaf: Identifiable {
        let id = UUID()
        /// Which page of the original this is, counting from 0.
        let page: Int
        /// Quarter turns added, in degrees clockwise.
        var turn = 0
        var picture: CGImage?
    }

    enum Phase: Equatable {
        case empty
        case locked
        case ready
        case saving
        case saved(URL)
        case failed(String)
    }

    @Published private(set) var phase = Phase.empty
    @Published private(set) var leaves: [Leaf] = []
    @Published var password = ""
    @Published private(set) var wrongPassword = false
    /// The page being dragged, while it is.
    @Published var dragging: UUID?

    private(set) var source: URL?
    /// How many pages the original has.
    private(set) var count = 0
    private var document: PDFDocument?
    private var loading = 0
    private let drawing = DispatchQueue(label: "pages.drawing", qos: .userInitiated)

    init() {
        if let first = Trial.files.first(where: { $0.isOne(of: [.pdf]) }) ?? Trial.files.first { open(first) }
    }

    func open(_ url: URL) {
        guard url.isOne(of: [.pdf]), let opened = PDFDocument(url: url) else {
            phase = .failed("\(url.lastPathComponent) is not a PDF that can be opened.")
            return
        }
        source = url
        document = opened
        password = ""
        wrongPassword = false
        leaves = []
        if opened.isLocked {
            phase = .locked
        } else {
            lay()
        }
    }

    func unlock() {
        guard phase == .locked, let document else { return }
        if document.unlock(withPassword: password) {
            wrongPassword = false
            lay()
        } else {
            wrongPassword = true
        }
    }

    /// Lays the pages out as they are in the original and draws their pictures, a page at a time, in
    /// the background.
    private func lay() {
        guard let document else { return }
        count = document.pageCount
        leaves = (0..<count).map { Leaf(page: $0) }
        phase = .ready
        loading += 1
        let mine = loading
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        Trial.busy = true
        drawing.async { [weak self] in
            for index in 0..<document.pageCount {
                guard let self, self.loading == mine, let page = document.page(at: index) else { break }
                // A page does not keep its PDF alive, so the PDF is held while its picture is made.
                let picture = withExtendedLifetime(document) { PageOrder.thumbnail(page, side: 150, scale: scale) }
                DispatchQueue.main.async {
                    guard self.loading == mine, let at = self.leaves.firstIndex(where: { $0.page == index && $0.picture == nil }) else { return }
                    self.leaves[at].picture = picture
                    // A page that was copied before its picture came gets it too.
                    for other in self.leaves.indices where self.leaves[other].page == index && self.leaves[other].picture == nil {
                        self.leaves[other].picture = picture
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.loading == mine else { return }
                if ProcessInfo.processInfo.environment["DOTBELT_PAGES"] != nil { self.pretend() }
                Trial.busy = false
            }
        }
    }

    private func touch() {
        if case .saved = phase { phase = .ready }
        if case .failed = phase { phase = .ready }
    }

    func turn(_ id: UUID) {
        guard let index = leaves.firstIndex(where: { $0.id == id }) else { return }
        leaves[index].turn = (leaves[index].turn + 90) % 360
        touch()
    }

    func remove(_ id: UUID) {
        guard leaves.count > 1 else { return }
        leaves.removeAll { $0.id == id }
        touch()
    }

    func move(_ id: UUID, by step: Int) {
        guard let index = leaves.firstIndex(where: { $0.id == id }), leaves.indices.contains(index + step) else { return }
        leaves.swapAt(index, index + step)
        touch()
    }

    /// Puts one page where another is, for dragging.
    func move(_ id: UUID, onto other: UUID) {
        guard id != other, let from = leaves.firstIndex(where: { $0.id == id }), let to = leaves.firstIndex(where: { $0.id == other }) else { return }
        let leaf = leaves.remove(at: from)
        leaves.insert(leaf, at: to)
        touch()
    }

    func turnAll() {
        for index in leaves.indices { leaves[index].turn = (leaves[index].turn + 90) % 360 }
        touch()
    }

    func reverse() {
        leaves.reverse()
        touch()
    }

    /// Back to the pages as they are in the original.
    func restore() {
        let pictures = Dictionary(leaves.compactMap { leaf in leaf.picture.map { (leaf.page, $0) } }, uniquingKeysWith: { first, _ in first })
        leaves = (0..<count).map { Leaf(page: $0, picture: pictures[$0]) }
        touch()
    }

    func close() {
        loading += 1
        document = nil
        source = nil
        leaves = []
        count = 0
        phase = .empty
    }

    var removed: Int { count - Set(leaves.map(\.page)).count }
    var turned: Int { leaves.filter { $0.turn != 0 }.count }
    var moved: Bool { leaves.map(\.page) != leaves.map(\.page).sorted() }
    var changed: Bool { removed > 0 || turned > 0 || moved }

    /// What has been done, in a few words.
    var summary: String {
        var parts = ["\(leaves.count) \(leaves.count == 1 ? "page" : "pages")"]
        if removed > 0 { parts.append("\(removed) removed") }
        if turned > 0 { parts.append("\(turned) turned") }
        if moved, parts.count < 3 { parts.append("reordered") }
        return parts.joined(separator: " · ")
    }

    func save() {
        guard phase == .ready, let source, changed else { return }
        let folder = Destination.folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            phase = .failed("The folder for new files could not be made.")
            return
        }
        let stem = source.deletingPathExtension().lastPathComponent + " organised"
        var place = folder.appendingPathComponent(stem + ".pdf"), number = 2
        while FileManager.default.fileExists(atPath: place.path) {
            place = folder.appendingPathComponent("\(stem) \(number).pdf")
            number += 1
        }
        let steps = leaves.map { PageOrder.Step(page: $0.page, turn: $0.turn) }, password = self.password
        phase = .saving
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try PageOrder.save(source, password: password, steps: steps, to: place) }
            DispatchQueue.main.async {
                Trial.busy = false
                guard let self, self.phase == .saving else { return }
                switch result {
                case .success: self.phase = .saved(place)
                case .failure(let error): self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// A few changes made as a person might, for a picture of the page.
    private func pretend() {
        guard leaves.count > 4 else { return }
        leaves[1].turn = 90
        leaves.remove(at: 3)
        let last = leaves.removeLast()
        leaves.insert(last, at: 2)
        if Trial.presses { save() }
    }
}

/// Organise Pages: a grid of the pages, each with its controls, and a button to save the new PDF.
struct PagesScreen: View {
    @ObservedObject private var model = PagesModel.shared
    @State private var targeted = false
    private let color = ToolGroup.pdf.color
    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 14)]

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: failed ? Look.bad : color)
            Group {
                switch model.phase {
                case .empty:
                    DropHint(symbol: "square.grid.3x3.fill", color: color, title: "Drop a PDF to put in order", lit: targeted) {
                        if let first = Dropped.choose(folders: false, kinds: [.pdf]).first { model.open(first) }
                    }
                case .locked:
                    locked
                case .failed where model.leaves.isEmpty:
                    DropHint(symbol: "square.grid.3x3.fill", color: color, title: "Drop another PDF", lit: targeted) {
                        if let first = Dropped.choose(folders: false, kinds: [.pdf]).first { model.open(first) }
                    }
                default:
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(Array(model.leaves.enumerated()), id: \.element.id) { index, leaf in
                                PageTile(leaf: leaf, number: index + 1, last: index == model.leaves.count - 1, alone: model.leaves.count == 1, tint: color, model: model)
                            }
                        }
                        .padding(16)
                        .animation(.easeOut(duration: 0.2), value: model.leaves.map(\.id))
                    }
                    .scrollIndicators(.never)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
            bar
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { urls in
                // With nothing open, a file of the wrong kind is opened too, so that it is said not to be a PDF.
                let free = model.leaves.isEmpty && model.phase != .locked
                if let first = urls.first(where: { $0.isOne(of: [.pdf]) }) ?? (free ? urls.first : nil) { model.open(first) }
            }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: model.phase)
    }

    private var failed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    private var headline: String {
        switch model.phase {
        case .empty: return "Drop a PDF here"
        case .locked: return "This PDF is locked"
        case .ready: return model.summary
        case .saving: return "Saving"
        case .saved: return "Saved · \(model.leaves.count) \(model.leaves.count == 1 ? "page" : "pages")"
        case .failed: return "That did not work"
        }
    }

    /// The row under the pages: what to do, and the buttons that do it to every page.
    private var bar: some View {
        HStack(spacing: 10) {
            Text(note)
                .font(.system(size: 12, weight: failed ? .medium : .regular))
                .foregroundStyle(failed ? Ink.bad : Ink.secondary)
                .lineLimit(2)
            Spacer()
            if !model.leaves.isEmpty {
                QuietButton(title: "Turn all", symbol: "rotate.right") { model.turnAll() }
                QuietButton(title: "Reverse", symbol: "arrow.left.arrow.right") { model.reverse() }
                if model.changed { QuietButton(title: "Undo all") { model.restore() } }
                QuietButton(title: "Close") { model.close() }
                if case .saved(let file) = model.phase {
                    MainButton(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                } else {
                    MainButton(title: "Save as new PDF", enabled: model.phase == .ready && model.changed) { model.save() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(height: 40)
    }

    private var note: String {
        switch model.phase {
        case .failed(let why): return why
        case .saved(let file): return "\(file.lastPathComponent) is in \(Destination.label)."
        case .empty, .locked: return "The PDF you drop is not changed. A new one is made."
        default: return "Drag a page to move it. Point at one to turn it or take it out."
        }
    }

    private var locked: some View {
        VStack(spacing: 0) {
            DotIcon(symbol: "lock.fill", color: color, pitch: 5, glow: 0.6)
                .padding(.bottom, 22)
            Text(model.source?.lastPathComponent ?? "")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Ink.primary)
                .padding(.bottom, 14)
            HStack(spacing: 10) {
                SecureField("", text: $model.password, prompt: Text("Its password").foregroundColor(Color.white.opacity(0.26)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Ink.primary)
                    .padding(.horizontal, 12)
                    .frame(width: 220, height: 34)
                    .panel(radius: 11, fill: Color.black.opacity(0.4), edge: model.wrongPassword ? Ink.bad.opacity(0.6) : Ink.line)
                    .onSubmit { model.unlock() }
                QuietButton(title: "Open", height: 34) { model.unlock() }
            }
            Text(model.wrongPassword ? "That is not its password." : " ")
                .font(.system(size: 11.5))
                .foregroundStyle(Ink.bad)
                .padding(.top, 12)
        }
    }
}

/// One page in the grid: its picture, its place in the new order, and its controls under the pointer.
private struct PageTile: View {
    let leaf: PagesModel.Leaf
    let number: Int
    let last: Bool
    let alone: Bool
    let tint: UInt32
    @ObservedObject var model: PagesModel
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 9) {
            ZStack {
                if let picture = leaf.picture {
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .rotationEffect(.degrees(Double(leaf.turn)))
                        .animation(.easeOut(duration: 0.22), value: leaf.turn)
                } else {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .aspectRatio(0.72, contentMode: .fit)
                }
            }
            .frame(width: 128, height: 128)
            HStack(spacing: 6) {
                Text("\(number)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(Ink.primary)
                if leaf.page + 1 != number {
                    Text("was \(leaf.page + 1)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Color(hex: tint))
                }
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 11)
        .frame(maxWidth: .infinity)
        .panel(radius: 14, fill: hovering ? Ink.raised : Color.white.opacity(0.03), edge: hovering ? Color(hex: tint, opacity: 0.6) : Ink.line)
        .overlay(alignment: .top) {
            if hovering || forced {
                HStack(spacing: 5) {
                    control("chevron.left", "Move earlier", number > 1) { model.move(leaf.id, by: -1) }
                    control("chevron.right", "Move later", !last) { model.move(leaf.id, by: 1) }
                    control("rotate.right", "Turn", true) { model.turn(leaf.id) }
                    control("xmark", "Take out", !alone) { model.remove(leaf.id) }
                }
                .padding(5)
                .background(Capsule().fill(Color.black.opacity(0.78)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                .padding(.top, 8)
                .transition(.opacity)
            }
        }
        .opacity(model.dragging == leaf.id ? 0.35 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover {
            hovering = $0
            // A page let go of between two others is dropped on none of them, and would stay faded.
            if $0, model.dragging != nil, NSEvent.pressedMouseButtons == 0 { model.dragging = nil }
        }
        .animation(.easeOut(duration: 0.14), value: hovering)
        .onDrag {
            model.dragging = leaf.id
            return NSItemProvider(object: leaf.id.uuidString as NSString)
        }
        .onDrop(of: [.text], delegate: PageMover(target: leaf.id, model: model))
    }

    /// In a picture of the page, the second page shows its controls as if pointed at.
    private var forced: Bool {
        number == 2 && ProcessInfo.processInfo.environment["DOTBELT_PAGES"] != nil
    }

    private func control(_ symbol: String, _ help: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(enabled ? Ink.primary : Ink.faint)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(Press())
        .disabled(!enabled)
        .help(help)
    }
}

/// Moves the page being dragged to wherever it is dragged over.
private struct PageMover: DropDelegate {
    let target: UUID
    let model: PagesModel

    func dropEntered(info: DropInfo) {
        if let dragging = model.dragging { model.move(dragging, onto: target) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        model.dragging = nil
        return true
    }
}
