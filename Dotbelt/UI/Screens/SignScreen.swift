import PDFKit
import SwiftUI

/// Signing a PDF: the page on show, a signature that was drawn, typed or lifted from a photo, and
/// where copies of it have been put. The result is saved as a new PDF; the original is never changed.
final class SignModel: ObservableObject {
    static let shared = SignModel()

    /// One copy of the signature on a page. Its place is kept as shares of the page, so it stays put
    /// however large the page is drawn.
    struct Placed: Identifiable, Equatable {
        let id = UUID()
        var page: Int
        /// The middle of it, across and down, from 0 to 1.
        var x: Double
        var y: Double
        /// Its width as a share of the page's.
        var width: Double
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
    @Published private(set) var count = 0
    @Published private(set) var page = 0
    /// The page on show, as a picture.
    @Published private(set) var picture: CGImage?
    @Published var password = ""
    @Published private(set) var wrongPassword = false

    @Published var way = "draw" { didSet { if way != oldValue { remake() } } }
    @Published var strokes: [[CGPoint]] = []
    @Published var name = "" { didSet { if way == "type" { remake() } } }
    @Published var style = "0" { didSet { if way == "type" { remake() } } }
    @Published var ink = "black" { didSet { if ink != oldValue { remake() } } }
    /// The signature as it will go on the page.
    @Published private(set) var signature: CGImage?
    /// True when the signature on show is the one kept from last time.
    @Published private(set) var kept = false
    @Published var placed: [Placed] = []
    @Published var chosen: UUID?

    private(set) var source: URL?
    private var document: PDFDocument?
    private var photo: CGImage?
    private var showing = 0
    /// The size of the pad the signature is drawn on.
    static let pad = CGSize(width: 228, height: 104)
    private static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil

    private var inkColor: UInt32 { ink == "blue" ? 0x1F3FA8 : 0x111111 }

    init() {
        if !SignModel.trial, let data = try? Data(contentsOf: SignModel.store), let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            signature = image
            kept = true
        }
        if let first = Trial.files.first(where: { $0.isOne(of: [.pdf]) }) ?? Trial.files.first(where: { !$0.isOne(of: [.image]) }) { open(first) }
    }

    // MARK: The PDF

    func open(_ url: URL) {
        guard url.isOne(of: [.pdf]), let opened = PDFDocument(url: url) else {
            phase = .failed("\(url.lastPathComponent) is not a PDF that can be opened.")
            return
        }
        source = url
        document = opened
        password = ""
        wrongPassword = false
        placed = []
        chosen = nil
        picture = nil
        if opened.isLocked {
            phase = .locked
        } else {
            start()
        }
    }

    func unlock() {
        guard phase == .locked, let document else { return }
        if document.unlock(withPassword: password) {
            wrongPassword = false
            start()
        } else {
            wrongPassword = true
        }
    }

    private func start() {
        count = document?.pageCount ?? 0
        phase = .ready
        let wanted = Int(ProcessInfo.processInfo.environment["DOTBELT_PAGE"] ?? "") ?? 0
        show(min(max(wanted, 0), max(count - 1, 0)))
        if let name = ProcessInfo.processInfo.environment["DOTBELT_SIGN"] { pretend(name) }
    }

    func show(_ index: Int) {
        guard let document, index >= 0, index < count, let leaf = document.page(at: index) else { return }
        page = index
        chosen = nil
        showing += 1
        let mine = showing
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // A page does not keep its PDF alive, so the PDF is held until the picture is made.
            let drawn = withExtendedLifetime(document) { PageOrder.thumbnail(leaf, side: 760, scale: 2) }
            DispatchQueue.main.async {
                guard let self, self.showing == mine else { return }
                self.picture = drawn
                Trial.busy = false
            }
        }
    }

    func close() {
        showing += 1
        document = nil
        source = nil
        picture = nil
        placed = []
        chosen = nil
        count = 0
        phase = .empty
    }

    // MARK: The signature

    /// Makes the signature again from what was drawn or typed.
    func remake() {
        switch way {
        case "draw":
            signature = strokes.contains { $0.count > 1 } ? Signature.drawn(strokes, in: SignModel.pad, ink: inkColor, scale: 3) : nil
        case "type":
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            signature = trimmed.isEmpty ? nil : Signature.typed(trimmed, style: Int(style) ?? 0, ink: inkColor, scale: 3)
        default:
            signature = photo.flatMap { Signature.lifted(from: $0) }
        }
        kept = false
    }

    func clearPad() {
        strokes = []
        remake()
    }

    /// Takes the signature from a photo of one on paper.
    func lift(_ url: URL) {
        guard let image = try? Picture.load(url, longest: 2400) else { return }
        photo = image
        way = "picture"
        remake()
    }

    /// Where the signature is kept between uses: only ever on this Mac.
    private static var store: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Look.name, isDirectory: true)
        return folder.appendingPathComponent("signature.png")
    }

    private func keep() {
        guard !SignModel.trial, let signature else { return }
        try? FileManager.default.createDirectory(at: SignModel.store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Picture.save(signature, to: SignModel.store, as: .png)
    }

    /// Throws away the signature kept on this Mac.
    func forget() {
        try? FileManager.default.removeItem(at: SignModel.store)
        if kept {
            signature = nil
            kept = false
        }
    }

    var hasKept: Bool { FileManager.default.fileExists(atPath: SignModel.store.path) }

    // MARK: Placing it

    /// Puts a copy of the signature on the page on show, low and to the right, where most are wanted.
    func place() {
        guard phase.canEdit, signature != nil else { return }
        let new = Placed(page: page, x: 0.7, y: 0.84, width: 0.3)
        placed.append(new)
        chosen = new.id
        keep()
        settle()
    }

    func move(_ id: UUID, to x: Double, _ y: Double) {
        guard let index = placed.firstIndex(where: { $0.id == id }) else { return }
        placed[index].x = min(max(x, 0.02), 0.98)
        placed[index].y = min(max(y, 0.02), 0.98)
        settle()
    }

    func resize(_ id: UUID, to width: Double) {
        guard let index = placed.firstIndex(where: { $0.id == id }) else { return }
        placed[index].width = min(max(width, 0.08), 0.8)
        settle()
    }

    func remove(_ id: UUID) {
        placed.removeAll { $0.id == id }
        if chosen == id { chosen = nil }
        settle()
    }

    private func settle() {
        if case .saved = phase { phase = .ready }
        if case .failed = phase { phase = .ready }
    }

    /// How tall the signature is for its width.
    var shape: CGFloat {
        guard let signature, signature.width > 0 else { return 0.4 }
        return CGFloat(signature.height) / CGFloat(signature.width)
    }

    func save() {
        guard phase == .ready, let source, let document, let signature, !placed.isEmpty else { return }
        let folder = Destination.folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            phase = .failed("The folder for new files could not be made.")
            return
        }
        let stem = source.deletingPathExtension().lastPathComponent + " signed"
        var place = folder.appendingPathComponent(stem + ".pdf"), number = 2
        while FileManager.default.fileExists(atPath: place.path) {
            place = folder.appendingPathComponent("\(stem) \(number).pdf")
            number += 1
        }
        // Each copy's box in points, measured from the bottom left of the page as it is seen.
        let marks = placed.compactMap { copy -> Signature.Mark? in
            guard let leaf = document.page(at: copy.page) else { return nil }
            let seen = SignModel.seen(leaf)
            let width = seen.width * copy.width, height = width * shape
            let box = CGRect(x: seen.width * copy.x - width / 2, y: seen.height * (1 - copy.y) - height / 2, width: width, height: height)
            return Signature.Mark(page: copy.page, box: box, picture: signature)
        }
        let password = self.password
        phase = .saving
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Signature.stamp(marks, on: source, password: password, to: place) }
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

    /// The size of a page as it is seen, with its turn and its crop taken into account.
    static func seen(_ page: PDFPage) -> CGSize {
        PDFLayer.Shape(page).size
    }

    /// A typed signature put on the page, for a picture of the screen.
    private func pretend(_ name: String) {
        way = "type"
        self.name = name
        remake()
        place()
        if Trial.presses { save() }
    }
}

private extension SignModel.Phase {
    var canEdit: Bool {
        switch self {
        case .ready, .saved, .failed: return true
        default: return false
        }
    }
}

/// Sign PDF: the page on the left, the signature and its controls on the right.
struct SignScreen: View {
    @ObservedObject private var model = SignModel.shared
    @State private var targeted = false
    private let color = ToolGroup.pdf.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: failed ? Look.bad : color)
            HStack(alignment: .top, spacing: 14) {
                Group {
                    switch model.phase {
                    case .empty:
                        DropHint(symbol: "pencil.line", color: color, title: "Drop a PDF to sign", lit: targeted) { choose() }
                    case .locked:
                        locked
                    case .failed where model.picture == nil:
                        DropHint(symbol: "pencil.line", color: color, title: "Drop another PDF", lit: targeted) { choose() }
                    default:
                        sheet
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
                side
            }
            bar
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { urls in
                if let pdf = urls.first(where: { $0.isOne(of: [.pdf]) }) {
                    model.open(pdf)
                } else if let photo = urls.first(where: { $0.isOne(of: [.image]) }) {
                    model.lift(photo)
                } else if model.picture == nil, model.phase != .locked, let other = urls.first {
                    // With nothing open, a file that is neither is opened too, so that it is said not to be a PDF.
                    model.open(other)
                }
            }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: model.phase)
    }

    private func choose() {
        if let first = Dropped.choose(folders: false, kinds: [.pdf]).first { model.open(first) }
    }

    private var failed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    private var headline: String {
        switch model.phase {
        case .empty: return "Drop a PDF here"
        case .locked: return "This PDF is locked"
        case .saving: return "Saving"
        case .saved: return "Saved · signed"
        case .failed: return "That did not work"
        case .ready:
            let pages = Set(model.placed.map(\.page)).count
            if pages == 0 { return "Page \(model.page + 1) of \(model.count)" }
            return "Signed on \(pages) \(pages == 1 ? "page" : "pages")"
        }
    }

    // MARK: The page

    /// The page on show with the signatures on it, and the buttons to turn to another page.
    private var sheet: some View {
        VStack(spacing: 10) {
            GeometryReader { area in
                let fit = fitted(in: area.size)
                ZStack(alignment: .topLeading) {
                    if let picture = model.picture {
                        Image(decorative: picture, scale: 1)
                            .resizable()
                            .frame(width: fit.width, height: fit.height)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .onTapGesture { model.chosen = nil }
                    }
                    ForEach(model.placed.filter { $0.page == model.page }) { copy in
                        SignatureOnPage(copy: copy, sheet: fit, tint: color, model: model)
                    }
                }
                .frame(width: fit.width, height: fit.height)
                .position(x: area.size.width / 2, y: area.size.height / 2)
            }
            if model.count > 1 {
                HStack(spacing: 14) {
                    turner("chevron.left", model.page > 0) { model.show(model.page - 1) }
                    Text("\(model.page + 1) of \(model.count)")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Ink.secondary)
                        .frame(minWidth: 64)
                    turner("chevron.right", model.page < model.count - 1) { model.show(model.page + 1) }
                }
            }
        }
        .padding(16)
    }

    /// The largest size the page can be drawn at in the room there is.
    private func fitted(in room: CGSize) -> CGSize {
        guard let picture = model.picture, picture.height > 0, room.width > 0, room.height > 0 else { return .zero }
        let shape = CGFloat(picture.width) / CGFloat(picture.height)
        return room.width / room.height > shape
            ? CGSize(width: room.height * shape, height: room.height)
            : CGSize(width: room.width, height: room.width / shape)
    }

    private func turner(_ symbol: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(enabled ? Ink.primary : Ink.faint)
                .frame(width: 30, height: 26)
                .panel(radius: 9, fill: Ink.raised)
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .disabled(!enabled)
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

    // MARK: The signature

    private var side: some View {
        // In a scroller only so that a short window can never be pushed out of shape; it all fits.
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Heading(text: "Signature")
                Segmented(choices: [("draw", "Draw"), ("type", "Type"), ("picture", "Photo")], value: $model.way)
                switch model.way {
                case "draw":
                    SignaturePad(model: model)
                case "type":
                    Field(prompt: "Your name", text: $model.name)
                    MenuPick(choices: Signature.styles.enumerated().map { (String($0.offset), $0.element) }, value: $model.style)
                default:
                    QuietButton(title: "Choose a photo…", height: 34) {
                        if let first = Dropped.choose(folders: false, kinds: [.image]).first { model.lift(first) }
                    }
                    Text("A photo of your signature on white paper. The paper is taken away.")
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.way != "picture" {
                    Segmented(choices: [("black", "Black"), ("blue", "Blue")], value: $model.ink)
                }
                if model.way != "draw" || model.kept {
                    preview
                }
                MainButton(title: "Put it on this page", enabled: model.signature != nil && model.picture != nil) { model.place() }
                    .frame(maxWidth: .infinity)
            }
            .padding(18)
        }
        .scrollIndicators(.never)
        .frame(width: 264)
        .frame(maxHeight: .infinity, alignment: .top)
        .panel()
        .animation(.easeOut(duration: 0.16), value: model.way)
    }

    /// The signature as it will look, on paper.
    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.94))
            if let signature = model.signature {
                Image(decorative: signature, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(12)
            }
        }
        .frame(height: 64)
        .overlay(alignment: .topTrailing) {
            // The signature kept from last time can be thrown away.
            if model.kept, model.hasKept {
                Button { model.forget() } label: {
                    Text("Forget")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.55))
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Capsule().fill(Color.black.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .padding(6)
                .help("Stop keeping this signature on this Mac")
            }
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Text(note)
                .font(.system(size: 12, weight: failed ? .medium : .regular))
                .foregroundStyle(failed ? Ink.bad : Ink.secondary)
                .lineLimit(2)
            Spacer()
            if let id = model.chosen, let copy = model.placed.first(where: { $0.id == id }) {
                ControlLabel(text: "Size")
                Slider(value: Binding(get: { copy.width }, set: { model.resize(id, to: $0) }), in: 0.08...0.8)
                    .tint(Color(hex: color))
                    .controlSize(.small)
                    .frame(width: 130)
                QuietButton(title: "Take it off") { model.remove(id) }
            }
            if model.picture != nil {
                QuietButton(title: "Close") { model.close() }
                if case .saved(let file) = model.phase {
                    MainButton(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                } else {
                    MainButton(title: "Save signed PDF", enabled: model.phase == .ready && !model.placed.isEmpty && model.signature != nil) { model.save() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(height: 40)
        .animation(.easeOut(duration: 0.16), value: model.chosen)
    }

    private var note: String {
        switch model.phase {
        case .failed(let why): return why
        case .saved(let file): return "\(file.lastPathComponent) is in \(Destination.label)."
        case .empty, .locked: return "The PDF you drop is not changed. A new one is made."
        default: return model.placed.isEmpty ? "Make your signature on the right, then put it on the page." : "Drag it to where it belongs."
        }
    }
}

/// A copy of the signature on the page: it can be picked, dragged about and taken off.
private struct SignatureOnPage: View {
    let copy: SignModel.Placed
    let sheet: CGSize
    let tint: UInt32
    @ObservedObject var model: SignModel
    /// Where it was when the drag began.
    @State private var from: CGPoint?

    var body: some View {
        let width = sheet.width * copy.width, height = width * model.shape
        let picked = model.chosen == copy.id
        ZStack {
            if let signature = model.signature {
                Image(decorative: signature, scale: 1)
                    .resizable()
                    .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height)
        .padding(4)
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Color(hex: tint, opacity: picked ? 0.95 : 0), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        )
        .contentShape(Rectangle())
        .position(x: sheet.width * copy.x, y: sheet.height * copy.y)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if from == nil {
                        from = CGPoint(x: copy.x, y: copy.y)
                        model.chosen = copy.id
                    }
                    guard let from, sheet.width > 0, sheet.height > 0 else { return }
                    model.move(copy.id, to: from.x + drag.translation.width / sheet.width, from.y + drag.translation.height / sheet.height)
                }
                .onEnded { _ in from = nil }
        )
    }
}

/// The pad a signature is drawn on with the pointer.
private struct SignaturePad: View {
    @ObservedObject var model: SignModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.94))
            if model.strokes.isEmpty {
                Text("Sign here")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.black.opacity(0.3))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Lines(strokes: model.strokes)
                .stroke(Color(hex: model.ink == "blue" ? 0x1F3FA8 : 0x111111), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            if !model.strokes.isEmpty {
                Button { model.clearPad() } label: {
                    Text("Clear")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.55))
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Capsule().fill(Color.black.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .padding(6)
            }
        }
        .frame(width: SignModel.pad.width, height: SignModel.pad.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let point = CGPoint(x: min(max(drag.location.x, 0), SignModel.pad.width), y: min(max(drag.location.y, 0), SignModel.pad.height))
                    if drag.translation == .zero || model.strokes.isEmpty {
                        model.strokes.append([point])
                    } else {
                        model.strokes[model.strokes.count - 1].append(point)
                    }
                }
                .onEnded { _ in model.remake() }
        )
    }

    /// The pen lines, as one shape.
    private struct Lines: Shape {
        let strokes: [[CGPoint]]

        func path(in rect: CGRect) -> Path {
            var path = Path()
            for stroke in strokes {
                guard let first = stroke.first else { continue }
                path.move(to: first)
                if stroke.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y)) }
                for point in stroke.dropFirst() { path.addLine(to: point) }
            }
            return path
        }
    }
}
