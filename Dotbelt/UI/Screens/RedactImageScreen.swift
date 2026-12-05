import SwiftUI

/// Hiding parts of a picture: the picture on show, the boxes laid over it, and how they are hidden.
/// What is shown is the picture as the saved copy will be, so nothing is covered on screen that is
/// not also gone from the copy. The original is never changed.
///
/// For a picture of the screen: DOTBELT_FILES names the picture; DOTBELT_BOXES places boxes as a person
/// would by dragging, each "x,y,width,height" in shares of the picture from its top left, with ";"
/// between them; DOTBELT_FIND=text or faces presses that button; DOTBELT_STYLE and DOTBELT_AMOUNT choose
/// how they are hidden; and DOTBELT_RUN=1 presses Save.
final class RedactImageModel: ObservableObject {
    static let shared = RedactImageModel()

    /// A part to hide. Its place is kept as shares of the picture, from the top left, so that it
    /// stays put however large the picture is drawn.
    struct Box: Identifiable, Equatable {
        let id = UUID()
        var x: Double, y: Double, width: Double, height: Double
        /// True when it was proposed by "find text" or "find faces".
        var found = false

        var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    enum Phase: Equatable {
        case empty
        case ready
        case saving
        case saved(URL)
        case failed(String)
    }

    @Published private(set) var phase = Phase.empty
    /// The picture as it was opened, no larger than a screen needs, and the same with its boxes hidden.
    @Published private(set) var picture: CGImage?
    @Published private(set) var hidden: CGImage?
    @Published private(set) var boxes: [Box] = []
    @Published var style = "blur" { didSet { if style != oldValue { changed() } } }
    @Published var amount = 100.0 { didSet { if amount != oldValue { changed() } } }
    /// What is being looked for, while it is: "text" or "faces".
    @Published private(set) var looking: String?
    /// What the last look found, in a few words.
    @Published private(set) var remark = ""

    private(set) var source: URL?
    /// The size of the picture itself, in its own pixels.
    private(set) var size = CGSize.zero
    private var opened: Rework.Opened?
    /// Which picture is open, and which drawing of it is the latest, counted so that work that comes
    /// back late for an earlier one is dropped.
    private var round = 0, draft = 0
    private var busy = 0
    private let work = DispatchQueue(label: "redact.image", qos: .userInitiated)
    /// What a picture of the screen still has to do once the picture is open.
    private var script = ProcessInfo.processInfo.environment.filter { ["DOTBELT_BOXES", "DOTBELT_FIND"].contains($0.key) }
    private var pressed = false

    init() {
        let asked = ProcessInfo.processInfo.environment
        if let style = asked["DOTBELT_STYLE"], Redaction.styles.contains(where: { $0.0 == style }) { self.style = style }
        if let amount = asked["DOTBELT_AMOUNT"].flatMap({ Double($0) }) { self.amount = min(max(amount, 10), 100) }
        if let first = Trial.files.first(where: { $0.isOne(of: [.image]) }) ?? Trial.files.first { open(first) }
    }

    /// Counts work under way, so that a picture of the screen waits for it.
    private func began() {
        busy += 1
        Trial.busy = true
    }

    private func ended() {
        busy -= 1
        if busy <= 0 { Trial.busy = false }
    }

    // MARK: The picture

    func open(_ url: URL) {
        guard url.isOne(of: [.image]) else {
            phase = .failed("\(url.lastPathComponent) is not a picture.")
            return
        }
        round += 1
        let mine = round
        began()
        work.async { [weak self] in
            // The whole picture is kept for finding and saving; the one on show need be no sharper than a screen.
            let result = Result { () -> (Rework.Opened, CGImage) in
                let opened = try Rework.open(url)
                return (opened, try Picture.load(url, longest: 2400))
            }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.ended() }
                guard self.round == mine else { return }
                switch result {
                case .success(let (opened, shown)):
                    self.source = url
                    self.opened = opened
                    self.size = CGSize(width: opened.image.width, height: opened.image.height)
                    self.picture = shown
                    self.hidden = nil
                    self.boxes = []
                    self.remark = ""
                    self.phase = .ready
                    self.act()
                case .failure(let error):
                    self.close()
                    self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    func close() {
        round += 1
        source = nil
        opened = nil
        picture = nil
        hidden = nil
        boxes = []
        remark = ""
        looking = nil
        phase = .empty
    }

    // MARK: The boxes

    /// Adds a box dragged over the picture, in shares of it. One too small to be meant is left out.
    func add(_ frame: CGRect) {
        let inside = frame.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard picture != nil, !inside.isNull, inside.width * size.width >= 3, inside.height * size.height >= 3 else { return }
        boxes.append(Box(x: inside.minX, y: inside.minY, width: inside.width, height: inside.height))
        changed()
    }

    func remove(_ id: UUID) {
        boxes.removeAll { $0.id == id }
        changed()
    }

    func clear() {
        boxes = []
        remark = ""
        changed()
    }

    /// Looks for writing or for faces, and proposes a box round each one found.
    func find(_ what: String) {
        guard let image = opened?.image, looking == nil else { return }
        looking = what
        let mine = round, size = self.size
        began()
        work.async { [weak self] in
            let result = Result { what == "faces" ? try Redaction.faces(in: image) : try Redaction.lines(in: image).map(\.box) }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.ended() }
                guard self.round == mine else { return }
                self.looking = nil
                switch result {
                case .success(let found):
                    let new = found.map { Box(x: $0.minX / size.width, y: $0.minY / size.height, width: $0.width / size.width, height: $0.height / size.height, found: true) }
                        .filter { box in !self.boxes.contains { $0.frame.insetBy(dx: -0.002, dy: -0.002).contains(box.frame) } }
                    self.boxes += new
                    let noun = what == "faces" ? (found.count == 1 ? "face" : "faces") : (found.count == 1 ? "line" : "lines")
                    self.remark = found.isEmpty ? (what == "faces" ? "No faces found." : "No writing found.") : "\(found.count) \(noun) found."
                    self.changed()
                case .failure(let error):
                    self.remark = error.localizedDescription
                }
                self.act()
            }
        }
    }

    /// Draws the picture on show again with its boxes hidden, away from the main thread.
    private func changed() {
        if case .saved = phase { phase = .ready }
        if case .failed = phase, picture != nil { phase = .ready }
        guard let picture else { return }
        draft += 1
        let mine = draft, style = self.style, amount = self.amount
        let wide = CGFloat(picture.width), tall = CGFloat(picture.height)
        let frames = boxes.map { CGRect(x: $0.x * wide, y: $0.y * tall, width: $0.width * wide, height: $0.height * tall) }
        began()
        work.async { [weak self] in
            let made = try? Redaction.hidden(frames, in: picture, style: style, amount: amount)
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.ended() }
                guard self.draft == mine, self.picture === picture else { return }
                self.hidden = frames.isEmpty ? nil : made
                self.act()
            }
        }
    }

    // MARK: Saving

    func save() {
        guard phase == .ready, let source, let opened, !boxes.isEmpty else { return }
        let folder = Destination.folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            phase = .failed("The folder for new files could not be made.")
            return
        }
        let stem = source.deletingPathExtension().lastPathComponent + " redacted", ending = ImageKinds.ending(opened.kindToKeep, like: source)
        var place = folder.appendingPathComponent("\(stem).\(ending)"), number = 2
        while FileManager.default.fileExists(atPath: place.path) {
            place = folder.appendingPathComponent("\(stem) \(number).\(ending)")
            number += 1
        }
        let frames = boxes.map { CGRect(x: $0.x * size.width, y: $0.y * size.height, width: $0.width * size.width, height: $0.height * size.height) }
        let style = self.style, amount = self.amount
        phase = .saving
        began()
        work.async { [weak self] in
            let result = Result { try Redaction.save(frames, of: source, to: place, style: style, amount: amount) }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.ended() }
                guard self.phase == .saving else { return }
                switch result {
                case .success: self.phase = .saved(place)
                case .failure(let error): self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    // MARK: For a picture of the screen

    /// Does the next thing a picture of the screen asked for: boxes as if dragged, then a press of
    /// a find button, then a press of Save.
    private func act() {
        guard picture != nil else { return }
        if let placed = script.removeValue(forKey: "DOTBELT_BOXES") {
            for box in placed.split(separator: ";") {
                let parts = box.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if parts.count == 4 { add(CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])) }
            }
            // The rest follows once the picture has been drawn again with them.
            if !boxes.isEmpty { return }
        }
        if let what = script.removeValue(forKey: "DOTBELT_FIND") {
            find(what == "faces" ? "faces" : "text")
            return
        }
        if Trial.presses, !pressed, phase == .ready, looking == nil, !boxes.isEmpty {
            pressed = true
            save()
        }
    }
}

/// Redact Image: the picture on the left, with the boxes over it, and how they are hidden on the right.
struct RedactImageScreen: View {
    @ObservedObject private var model = RedactImageModel.shared
    @State private var targeted = false
    /// The box being dragged out, in the picture's own room on screen.
    @State private var drawing: CGRect?
    private let color = ToolGroup.images.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: failed ? Look.bad : color)
            HStack(alignment: .top, spacing: 14) {
                Group {
                    if model.picture == nil {
                        DropHint(
                            symbol: "square.dashed.inset.filled", color: color, title: failed ? "Drop another picture" : "Drop a picture to redact",
                            lit: targeted, note: "Drag over what should not be seen.\nIt is taken out of the copy for good."
                        ) { choose() }
                    } else {
                        stage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
                if model.picture != nil { side }
            }
            bar
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { urls in
                // With nothing open, a file of the wrong kind is opened too, so that it is said not to be a picture.
                if let first = urls.first(where: { $0.isOne(of: [.image]) }) ?? (model.picture == nil ? urls.first : nil) { model.open(first) }
            }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: model.phase)
    }

    private func choose() {
        if let first = Dropped.choose(folders: false, kinds: [.image]).first { model.open(first) }
    }

    private var failed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    private var parts: String {
        "\(model.boxes.count) \(model.boxes.count == 1 ? "part" : "parts") hidden"
    }

    private var headline: String {
        if let looking = model.looking { return looking == "faces" ? "Looking for faces" : "Looking for writing" }
        switch model.phase {
        case .empty: return "Drop a picture here"
        case .saving: return "Saving"
        case .saved: return "Saved · \(parts)"
        case .failed: return "That did not work"
        case .ready:
            if model.boxes.isEmpty { return "\(Int(model.size.width)) × \(Int(model.size.height)) · nothing hidden" }
            return "\(parts) · \(Redaction.styles.first { $0.0 == model.style }?.1 ?? "")"
        }
    }

    // MARK: The picture

    /// The picture as the copy will be, with an outline round each hidden part. Dragging over it
    /// adds a part; a click on a part takes it away.
    private var stage: some View {
        GeometryReader { area in
            let fit = fitted(in: area.size)
            ZStack(alignment: .topLeading) {
                if let picture = model.hidden ?? model.picture {
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fit.width, height: fit.height)
                }
                ForEach(model.boxes) { box in
                    HiddenPart(box: box, sheet: fit, tint: color) { model.remove(box.id) }
                }
                if let drawing {
                    Rectangle()
                        .fill(Color(hex: color, opacity: 0.22))
                        .overlay(Rectangle().strokeBorder(Color(hex: color), lineWidth: 1.5))
                        .frame(width: drawing.width, height: drawing.height)
                        .offset(x: drawing.minX, y: drawing.minY)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: fit.width, height: fit.height, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { drag in
                        let whole = CGRect(origin: .zero, size: fit)
                        let from = CGPoint(x: min(max(drag.startLocation.x, 0), fit.width), y: min(max(drag.startLocation.y, 0), fit.height))
                        let to = CGPoint(x: min(max(drag.location.x, 0), fit.width), y: min(max(drag.location.y, 0), fit.height))
                        drawing = CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y)).intersection(whole)
                    }
                    .onEnded { _ in
                        if let drawn = drawing, fit.width > 0, fit.height > 0, drawn.width >= 4, drawn.height >= 4 {
                            model.add(CGRect(x: drawn.minX / fit.width, y: drawn.minY / fit.height, width: drawn.width / fit.width, height: drawn.height / fit.height))
                        }
                        drawing = nil
                    }
            )
            .position(x: area.size.width / 2, y: area.size.height / 2)
        }
        .padding(16)
    }

    /// The largest size the picture can be drawn at in the room there is, and no larger than it is.
    private func fitted(in room: CGSize) -> CGSize {
        guard model.size.width > 0, model.size.height > 0, room.width > 0, room.height > 0 else { return .zero }
        let shape = model.size.width / model.size.height
        return room.width / room.height > shape
            ? CGSize(width: (room.height * shape).rounded(), height: room.height.rounded())
            : CGSize(width: room.width.rounded(), height: (room.width / shape).rounded())
    }

    // MARK: The side

    private var side: some View {
        // In a scroller only so that a short window can never be pushed out of shape; it all fits.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Heading(text: "Hide with")
                    .padding(.bottom, 10)
                Segmented(choices: Redaction.styles, value: $model.style)
                    .padding(.bottom, 16)
                HStack {
                    ControlLabel(text: "Amount")
                    Spacer()
                    Text(model.style == "block" ? "All of it" : "\(Int(model.amount))%")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Ink.primary)
                }
                .padding(.bottom, 8)
                AmountTrack(value: $model.amount, color: color)
                    .disabled(model.style == "block")
                    .opacity(model.style == "block" ? 0.35 : 1)
                    .padding(.bottom, 20)
                Heading(text: "Find for me")
                    .padding(.bottom, 10)
                HStack(spacing: 8) {
                    QuietButton(title: "Text", symbol: "text.viewfinder", height: 34) { model.find("text") }
                    QuietButton(title: "Faces", symbol: "face.dashed", height: 34) { model.find("faces") }
                }
                .disabled(model.looking != nil)
                Text(model.remark.isEmpty ? "A box is put round each one." : model.remark)
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.faint)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 9)
                    .padding(.bottom, 20)
                Heading(text: "Hidden")
                    .padding(.bottom, 12)
                HStack(alignment: .bottom, spacing: 0) {
                    HiddenMap(boxes: model.boxes, shape: model.size, color: color)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 8) {
                        DotLine(text: String(model.boxes.count), color: model.boxes.isEmpty ? 0x55575E : color, pitch: 5, glow: model.boxes.isEmpty ? 0 : 0.62)
                        Text(model.boxes.count == 1 ? "part" : "parts")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Ink.secondary)
                    }
                }
            }
            .padding(18)
        }
        .scrollIndicators(.never)
        .frame(width: 264)
        .frame(maxHeight: .infinity, alignment: .top)
        .panel()
        .animation(.easeOut(duration: 0.16), value: model.style)
    }

    // MARK: The foot

    private var bar: some View {
        HStack(spacing: 10) {
            Text(note)
                .font(.system(size: 12, weight: failed ? .medium : .regular))
                .foregroundStyle(failed ? Ink.bad : Ink.secondary)
                .lineLimit(2)
            Spacer()
            if model.picture != nil {
                if !model.boxes.isEmpty { QuietButton(title: "Clear") { model.clear() } }
                QuietButton(title: "Close") { model.close() }
                if case .saved(let file) = model.phase {
                    MainButton(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                } else {
                    MainButton(title: "Save a copy", enabled: model.phase == .ready && !model.boxes.isEmpty) { model.save() }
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
        case .empty: return "The picture you drop is not changed. A copy is made."
        default: return model.boxes.isEmpty ? "Drag over a part of the picture to hide it." : "Drag to hide more. Click a box to take it away."
        }
    }
}

/// The outline round a hidden part of the picture. A click takes the part away. One that was found
/// for the person, not dragged by them, is drawn dashed.
private struct HiddenPart: View {
    let box: RedactImageModel.Box
    let sheet: CGSize
    let tint: UInt32
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        let width = max(sheet.width * box.width, 6), height = max(sheet.height * box.height, 6)
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(Color(hex: tint, opacity: hovering ? 0.3 : 0.001))
            .overlay(
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(Color(hex: tint, opacity: hovering ? 1 : 0.9), style: StrokeStyle(lineWidth: 1.5, dash: box.found ? [5, 3] : []))
            )
            .overlay {
                if hovering, width > 18, height > 14 {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Color.white)
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: remove)
            .help("Click to take this box away")
            .offset(x: sheet.width * box.x - (width - sheet.width * box.width) / 2, y: sheet.height * box.y - (height - sheet.height * box.height) / 2)
    }
}

/// The picture as a small field of dots, lit where a part of it is hidden.
private struct HiddenMap: View {
    let boxes: [RedactImageModel.Box]
    let shape: CGSize
    let color: UInt32

    private static let pitch = 5.0, widest = 30, tallest = 15

    var body: some View {
        // As many dots as fit the room, in the picture's own shape.
        let ratio = shape.height > 0 ? Double(shape.width / shape.height) : 1.5
        let columns = min(Self.widest, max(Int((Double(Self.tallest) * ratio).rounded()), 4))
        let rows = min(Self.tallest, max(Int((Double(columns) / ratio).rounded()), 3))
        var cells = [UInt8](repeating: 0, count: columns * rows)
        let _ = {
            for row in 0..<rows {
                for column in 0..<columns {
                    let dot = CGRect(x: Double(column) / Double(columns), y: Double(row) / Double(rows), width: 1 / Double(columns), height: 1 / Double(rows))
                    // A dot is as bright as the share of it that is hidden.
                    var share = 0.0
                    for box in boxes {
                        let common = box.frame.intersection(dot)
                        if !common.isNull { share = max(share, Double(common.width * common.height / (dot.width * dot.height))) }
                    }
                    cells[row * columns + column] = share > 0.04 ? UInt8(90 + min(share * 2.2, 1) * 165) : 0
                }
            }
        }()
        DotPicture(spec: DotSpec(columns: columns, rows: rows, pitch: Self.pitch, cells: cells, color: color, glow: 0.5, rest: true))
    }
}

/// A row of dots to drag along, lit up to the amount chosen: from 10 to 100 in tens.
private struct AmountTrack: View {
    @Binding var value: Double
    let color: UInt32

    private static let columns = 38, pitch = 6.0

    var body: some View {
        let at = min(max(Int(((value - 10) / 90 * Double(Self.columns - 1)).rounded()), 0), Self.columns - 1)
        var cells = [UInt8](repeating: 0, count: Self.columns * 3)
        let _ = {
            for column in 0...at { cells[Self.columns + column] = 255 }
            // The knob stands a dot taller than the row, above and below.
            cells[at] = 255
            cells[Self.columns * 2 + at] = 255
        }()
        DotPicture(spec: DotSpec(columns: Self.columns, rows: 3, pitch: Self.pitch, cells: cells, color: color, glow: 0.5, rest: true))
            .frame(height: 22)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let along = min(max(Double(drag.location.x) / (Double(Self.columns) * Self.pitch), 0), 1)
                value = min(max(((10 + along * 90) / 10).rounded() * 10, 10), 100)
            })
            .help("Drag to change")
    }
}
