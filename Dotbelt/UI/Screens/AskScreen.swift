import SwiftUI

/// The document being asked about, the questions asked of it, and what it said.
///
/// For a picture of the screen: DOTBELT_FILES gives the document, and DOTBELT_ASK the questions, one to
/// a line, which are asked one after another. The picture waits until the last is answered. With
/// DOTBELT_ASKING=1 the last is left as it looks while its answer is still awaited.
final class AskModel: ObservableObject {
    static let shared = AskModel()

    /// A question, and what came of it.
    struct Turn: Identifiable {
        let id = UUID()
        let question: String
        /// The answer as far as it has been written.
        var text = ""
        var answer: Asking.Answer?
        var problem: String?
    }

    /// A page of one answer, picked to be shown.
    struct Pick: Equatable {
        let turn: UUID
        let place: Int
    }

    enum Phase: Equatable {
        case empty
        case reading(String)
        case ready
        case failed(String)
    }

    @Published private(set) var phase = Phase.empty
    @Published private(set) var document: Asking.Document?
    @Published private(set) var turns: [Turn] = []
    @Published var question = ""
    /// The turn being answered, while it is.
    @Published private(set) var asking: UUID?
    /// The page whose passage is shown beside the answers.
    @Published var pick: Pick?

    /// Raised to give up whatever is being read or answered. Each piece of work has its own, so
    /// that what comes back late from work given up is known and dropped.
    private var flag = StopFlag()
    /// Questions still to be asked, for a picture.
    private var lined: [String] = []

    init() {
        lined = (ProcessInfo.processInfo.environment["DOTBELT_ASK"] ?? "").split(separator: "\n").map(String.init)
        if let first = Trial.files.first { open(first) }
    }

    /// The page shown, and the turn it belongs to: the one picked, or else the last answer's first.
    var showing: (turn: Turn, place: Int)? {
        if let pick, let turn = turns.first(where: { $0.id == pick.turn }) { return (turn, pick.place) }
        guard let turn = turns.last(where: { $0.answer?.sources.isEmpty == false }), let place = turn.answer?.sources.first?.place else { return nil }
        return (turn, place)
    }

    func open(_ url: URL) {
        flag.set()
        let flag = StopFlag()
        self.flag = flag
        document = nil
        turns = []
        pick = nil
        asking = nil
        phase = .reading(url.lastPathComponent)
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Asking.open(url, stopped: { flag.isSet }) }
            DispatchQueue.main.async {
                guard self.flag === flag else { return }
                switch result {
                case .success(let document):
                    self.document = document
                    self.phase = .ready
                    self.next()
                case .failure(let error):
                    self.phase = .failed(error.localizedDescription)
                    Trial.busy = false
                }
            }
        }
    }

    func close() {
        flag.set()
        flag = StopFlag()
        document = nil
        turns = []
        pick = nil
        asking = nil
        question = ""
        phase = .empty
    }

    /// Asks what is in the box. A question still being answered is given up for it, so that two
    /// answers are never worked out at once.
    func ask() {
        let question = self.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document, !question.isEmpty else { return }
        stop()
        let flag = StopFlag()
        self.flag = flag
        let turn = Turn(question: question)
        turns.append(turn)
        asking = turn.id
        pick = nil
        self.question = ""
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try Asking.answer(question, about: document, stopped: { flag.isSet }) { written in
                    DispatchQueue.main.async {
                        guard self.flag === flag, let index = self.turns.firstIndex(where: { $0.id == turn.id }) else { return }
                        self.turns[index].text = written
                    }
                }
            }
            DispatchQueue.main.async {
                guard self.flag === flag, let index = self.turns.firstIndex(where: { $0.id == turn.id }) else { return }
                switch result {
                case .success(let answer):
                    self.turns[index].text = answer.text
                    self.turns[index].answer = answer
                case .failure(let error):
                    self.turns[index].problem = error.localizedDescription
                }
                self.asking = nil
                self.next()
            }
        }
    }

    /// Gives up the answer being written. The question it was for goes with it.
    func stop() {
        guard let asking else { return }
        flag.set()
        flag = StopFlag()
        turns.removeAll { $0.id == asking }
        self.asking = nil
        Trial.busy = false
    }

    /// For a picture: asks the next of the questions lined up, or says the screen has settled.
    private func next() {
        guard !lined.isEmpty, Asking.missing == nil else {
            Trial.busy = false
            return
        }
        question = lined.removeFirst()
        if lined.isEmpty, ProcessInfo.processInfo.environment["DOTBELT_ASKING"] != nil {
            let turn = Turn(question: question)
            turns.append(turn)
            asking = turn.id
            question = ""
            Trial.busy = false
            return
        }
        ask()
    }
}

/// Ask a Document: the document's name on the display, the questions and answers under it with the
/// pages each answer came from, the passage of the page picked beside them, and a box to ask in.
struct AskScreen: View {
    @ObservedObject private var model = AskModel.shared
    @State private var targeted = false
    private let color = ToolGroup.text.color

    var body: some View {
        VStack(spacing: 14) {
            display
            if let document = model.document {
                HStack(alignment: .top, spacing: 14) {
                    talk
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
                    side(document)
                        .padding(16)
                        .frame(width: 296)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .panel()
                }
            } else {
                DropHint(
                    symbol: Asking.info.symbol, color: color, title: failure == nil ? "Drop a PDF or a text file to ask about" : "Drop another document",
                    lit: targeted, note: "The document stays on this Mac. Nothing is sent anywhere."
                ) { choose() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
            }
            bar
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { urls in
                if let first = urls.first { model.open(first) }
            }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: model.phase)
    }

    private func choose() {
        if let first = Dropped.choose(folders: false, kinds: Asking.kinds).first { model.open(first) }
    }

    private var failure: String? {
        if case .failed(let why) = model.phase { return why }
        return Asking.missing
    }

    // MARK: The display

    /// While a document is read or an answer written, a bar of light runs along under the words.
    @ViewBuilder private var display: some View {
        if let working {
            TimelineView(.periodic(from: .now, by: 1.0 / 30)) { moment in
                let turn = moment.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                DotDisplay(text: working, color: color, progress: turn)
            }
        } else {
            DotDisplay(text: headline, color: failure == nil ? color : Look.bad)
        }
    }

    private var working: String? {
        if case .reading(let name) = model.phase { return "Reading \(AskScreen.short(name, room: 24))" }
        guard let asking = model.asking, let turn = model.turns.first(where: { $0.id == asking }), let document = model.document else { return nil }
        return turn.text.isEmpty ? "Looking in \(document.size)" : "Answering"
    }

    private var headline: String {
        if case .failed = model.phase { return "That did not work" }
        guard let document = model.document else { return Asking.missing == nil ? "Drop a document here" : "Not on this Mac" }
        return "\(AskScreen.short(document.name, room: 29 - document.size.count)) · \(document.size)"
    }

    /// A file's name for the display, which shows capitals only and has little room: without its
    /// ending, and cut to fit.
    static func short(_ name: String, room: Int) -> String {
        let stem = (name as NSString).deletingPathExtension
        return String((stem.isEmpty ? name : stem).prefix(max(room, 6))).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Questions and answers

    private var talk: some View {
        Group {
            if model.turns.isEmpty {
                VStack(spacing: 0) {
                    DotIcon(symbol: Asking.info.symbol, color: color, pitch: 5, glow: 0.5)
                        .padding(.bottom, 22)
                    Text("Ask it a question")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Ink.primary)
                        .padding(.bottom, 10)
                    Text("The answer comes from the document alone, with the pages it was found on.")
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.faint)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            ForEach(model.turns) { turn in
                                turnView(turn)
                                    .id(turn.id)
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.never)
                    .onAppear { reader.scrollTo(model.turns.last?.id, anchor: .bottom) }
                    .onChange(of: model.turns.last?.text) { _, _ in reader.scrollTo(model.turns.last?.id, anchor: .bottom) }
                    .onChange(of: model.turns.count) { _, _ in reader.scrollTo(model.turns.last?.id, anchor: .bottom) }
                }
            }
        }
    }

    private func turnView(_ turn: AskModel.Turn) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color(hex: color))
                    .frame(width: 7, height: 7)
                    .offset(y: -1)
                Text(turn.question)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if let problem = turn.problem {
                    Text(problem)
                        .foregroundStyle(Ink.bad)
                } else if turn.text.isEmpty {
                    Waiting(color: color)
                        .frame(height: 20)
                } else {
                    Text(turn.text)
                        .foregroundStyle(turn.answer?.found == false ? Ink.secondary : Color.white.opacity(0.82))
                        .textSelection(.enabled)
                }
            }
            .font(.system(size: 13.5))
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 16)
            if let answer = turn.answer, !answer.sources.isEmpty, let document = model.document {
                HStack(spacing: 7) {
                    // One button for each page the answer came from.
                    ForEach(Array(Set(answer.sources.map(\.place))).sorted(), id: \.self) { place in
                        let shown = model.showing.map { $0.turn.id == turn.id && $0.place == place } ?? false
                        PageButton(label: document.label(Asking.Passage(text: "", place: place)), picked: shown, color: color) {
                            model.pick = AskModel.Pick(turn: turn.id, place: place)
                        }
                    }
                }
                .padding(.leading, 16)
                .padding(.top, 2)
            }
        }
    }

    // MARK: Where the answer was found

    private func side(_ document: Asking.Document) -> some View {
        let showing = model.showing
        let answer = showing?.turn.answer
        /// Where a passage sits among the document's pages, or among the passages of a text file.
        func spot(_ passage: Asking.Passage) -> Int {
            document.paged ? passage.place - 1 : document.passages.firstIndex(of: passage) ?? 0
        }
        let passages = answer?.read.filter { $0.place == showing?.place } ?? []
        return VStack(alignment: .leading, spacing: 0) {
            Heading(text: document.paged ? "Pages" : "Passages")
                .padding(.bottom, 12)
            PageMap(
                count: document.paged ? document.length : document.passages.count, read: Set(answer?.read.map(spot) ?? []),
                used: Set(answer?.sources.map(spot) ?? []), shown: Set(passages.map(spot)), color: color
            )
            .padding(.bottom, 10)
            Text(answer == nil ? "The pages an answer comes from light up here." : "\(answer?.read.count ?? 0) passages read · \(Set(answer?.sources.map(\.place) ?? []).count) used")
                .font(.system(size: 11))
                .foregroundStyle(Ink.faint)
                .padding(.bottom, 18)
            if let showing, !passages.isEmpty {
                Heading(text: document.label(Asking.Passage(text: "", place: showing.place)))
                    .padding(.bottom, 10)
                ScrollView {
                    Text(passages.map(\.text).joined(separator: "\n\n"))
                        .font(.system(size: 12.5))
                        .lineSpacing(4)
                        .foregroundStyle(Ink.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: .infinity)
                .panel(radius: 11, fill: Color.black.opacity(0.4))
            }
        }
    }

    // MARK: The foot

    private var bar: some View {
        HStack(spacing: 10) {
            if model.document != nil {
                QuietButton(title: "Close") { model.close() }
                TextField("", text: $model.question, prompt: Text("Ask about this document").foregroundColor(Color.white.opacity(0.26)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Ink.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .panel(radius: 12, fill: Color.black.opacity(0.4))
                    .onSubmit { model.ask() }
                    .disabled(Asking.missing != nil)
                if model.asking != nil {
                    MainButton(title: "Stop") { model.stop() }
                } else {
                    MainButton(title: "Ask", enabled: Asking.missing == nil && model.question.contains { !$0.isWhitespace }) { model.ask() }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Text(failure ?? "Answers are worked out on this Mac, from the document alone.")
                    .font(.system(size: 12, weight: failure == nil ? .regular : .medium))
                    .foregroundStyle(failure == nil ? Ink.secondary : Ink.bad)
                    .lineLimit(2)
                Spacer()
            }
        }
        .frame(height: 40)
    }
}

/// A small button for one page an answer came from. The one whose passage is shown is lit.
private struct PageButton: View {
    let label: String
    let picked: Bool
    let color: UInt32
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            DotLine(text: label, color: picked ? color : 0xFFFFFF, pitch: 2, glow: picked ? 0.6 : 0)
                .opacity(picked ? 1 : hovering ? 0.8 : 0.55)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .panel(radius: 9, fill: picked ? Color(hex: color, opacity: 0.14) : Ink.raised, edge: picked ? Color(hex: color, opacity: 0.55) : Ink.line)
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .onHover { hovering = $0 }
        .help("Show the passage")
    }
}

/// The document as a sheet of dots for every page. The pages that were read for the answer glow
/// faintly, the ones the answer came from brightly, and the one whose passage is shown brightest.
/// A long document has small sheets, and a very long one a single dot for a page or for several.
private struct PageMap: View {
    let count: Int
    let read: Set<Int>
    let used: Set<Int>
    let shown: Set<Int>
    let color: UInt32

    private static let columns = 88, pitch = 3.0

    var body: some View {
        let sheet: (wide: Int, tall: Int, gap: Int) = count <= 33 ? (7, 9, 1) : count <= 102 ? (4, 5, 1) : count <= 348 ? (2, 2, 1) : (1, 1, 0)
        let across = Self.columns / (sheet.wide + sheet.gap)
        // More pages than there is room for sheets: each stands for several.
        let each = max((count + across * 36 - 1) / (across * 36), 1)
        let sheets = max((count + each - 1) / each, 1), rows = (sheets + across - 1) / across
        let height = rows * (sheet.tall + sheet.gap) - sheet.gap
        var cells = [UInt8](repeating: 0, count: Self.columns * height)
        let _ = {
            for index in 0..<sheets {
                let pages = (index * each)..<min((index + 1) * each, count)
                let level: Double = pages.contains(where: shown.contains) ? 255 : pages.contains(where: used.contains) ? 170 : pages.contains(where: read.contains) ? 84 : 36
                let left = index % across * (sheet.wide + sheet.gap), top = index / across * (sheet.tall + sheet.gap)
                for row in 0..<sheet.tall {
                    for column in 0..<sheet.wide {
                        // A sheet large enough is ruled like a page of writing.
                        let ruled = sheet.tall >= 9 && (row % 2 == 0 || column == 0 || column == sheet.wide - 1 || (row == sheet.tall - 2 && column > sheet.wide / 2))
                        cells[(top + row) * Self.columns + left + column] = UInt8(ruled ? level * 0.5 : level)
                    }
                }
            }
        }()
        DotPicture(spec: DotSpec(columns: Self.columns, rows: height, pitch: Self.pitch, cells: cells, color: color, glow: 0.7))
            .frame(height: CGFloat(height) * Self.pitch)
    }
}

/// A row of dots with a light running along it, shown where an answer is about to be.
private struct Waiting: View {
    let color: UInt32
    private static let columns = 22, pitch = 4.0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 12)) { moment in
            let step = Int(moment.date.timeIntervalSinceReferenceDate * 12) % (Self.columns + 6)
            let cells = (0..<Self.columns).map { column -> UInt8 in
                let behind = step - column
                return behind >= 0 && behind < 5 ? UInt8(255 - behind * 48) : 0
            }
            DotPicture(spec: DotSpec(columns: Self.columns, rows: 1, pitch: Self.pitch, cells: cells, color: color, glow: 0.5, rest: true))
                .frame(maxHeight: .infinity, alignment: .center)
        }
    }
}
