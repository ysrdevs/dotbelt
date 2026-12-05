import SwiftUI

/// The words to be spoken, the voice and speed chosen, and what was last saved.
///
/// For a picture of the screen: DOTBELT_TEXT gives the words, DOTBELT_VOICE the name of a voice,
/// DOTBELT_SPEED a speed, and DOTBELT_PLAYING=0.4 shows the screen as it is four tenths of the way
/// through speaking. DOTBELT_RUN=1 presses Save. While a picture is being taken nothing is ever
/// spoken aloud.
final class SpeakModel: ObservableObject {
    static let shared = SpeakModel()

    @Published var text: String {
        didSet { if text != oldValue { changed() } }
    }
    @Published var language: String {
        didSet {
            guard language != oldValue, !voices.contains(where: { $0.id == voice }) else { return }
            voice = (Speak.usual(for: language) ?? voices.first)?.id ?? voice
        }
    }
    @Published var voice: String {
        didSet { if voice != oldValue { changed() } }
    }
    /// How fast to speak, as a multiple of the usual speed.
    @Published var speed: Double {
        didSet { if speed != oldValue { changed() } }
    }
    @Published var kind = Speak.Kind.m4a.rawValue
    /// How loud the speech is from start to end, once that has been worked out.
    @Published private(set) var shape: Speak.Shape?
    /// When speaking began, while it goes on.
    @Published private(set) var began: Date?
    @Published private(set) var saving = false {
        didSet { Trial.busy = saving || measuring }
    }
    @Published private(set) var saved: Speak.Saved?
    @Published private(set) var problem: String?
    /// True while the shape of the speech is being worked out. A picture waits for it.
    private var measuring = false {
        didSet { Trial.busy = saving || measuring }
    }

    let languages = Speak.languages()
    /// For a picture: how far through speaking to show the screen, from 0 to 1.
    let frozen: Double?
    private let player = Speak.Player()
    private var flag = StopFlag()
    private var waiting: DispatchWorkItem?
    private static let silent = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil

    /// Longer than this, the sound is not drawn: working it out would take too long to do on
    /// every change. It can still be played and saved.
    static let longest = 6000

    init() {
        let asked = ProcessInfo.processInfo.environment
        let all = languages.flatMap(\.voices)
        let chosen = asked["DOTBELT_VOICE"].flatMap { name in all.first { $0.name == name } } ?? Speak.usual() ?? all.first
        voice = chosen?.id ?? ""
        language = chosen?.language ?? ""
        speed = min(max(asked["DOTBELT_SPEED"].flatMap { Double($0) } ?? 1, Speak.speeds.lowerBound), Speak.speeds.upperBound)
        text = Trial.text ?? ""
        frozen = asked["DOTBELT_PLAYING"].flatMap { Double($0) }
        player.ended = { [weak self] in self?.began = nil }
        measure(after: 0)
        if Trial.presses { save() }
    }

    /// The voices of the language chosen.
    var voices: [Speak.Voice] {
        languages.first { $0.id == language }?.voices ?? []
    }

    var words: Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    var isSpeaking: Bool { began != nil || frozen != nil }

    /// How far through speaking it is at `moment`, from 0 to 1.
    func progress(at moment: Date) -> Double {
        if let frozen { return frozen }
        guard let began, let seconds = shape?.seconds, seconds > 0 else { return 0 }
        return min(max(moment.timeIntervalSince(began) / seconds, 0), 1)
    }

    /// Something was typed or chosen: what was saved or playing is of the old words.
    private func changed() {
        saved = nil
        problem = nil
        if began != nil { player.stop() }
        measure(after: 0.35)
    }

    /// Works out the shape of the speech a moment from now, unless something changes before then.
    private func measure(after delay: Double) {
        waiting?.cancel()
        flag.set()
        let flag = StopFlag()
        self.flag = flag
        let text = self.text, voice = self.voice, speed = self.speed
        guard !text.allSatisfy(\.isWhitespace), text.count <= Self.longest else {
            shape = nil
            measuring = false
            return
        }
        measuring = true
        let work = DispatchWorkItem {
            DispatchQueue.global(qos: .userInitiated).async {
                let shape = try? Speak.shape(text, voice: voice, speed: speed, stopped: { flag.isSet })
                DispatchQueue.main.async {
                    guard self.flag === flag else { return }
                    self.measuring = false
                    self.shape = shape
                }
            }
        }
        waiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func play() {
        // Never aloud while a picture is being taken.
        guard !Self.silent else { return }
        do {
            try player.play(text, voice: voice, speed: speed)
            began = Date()
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    func stop() {
        player.stop()
    }

    /// Saves the speech as a sound file in the usual folder.
    func save() {
        guard !saving else { return }
        let text = self.text, voice = self.voice, speed = self.speed
        let kind = Speak.Kind(rawValue: self.kind) ?? .m4a, folder = Destination.folder
        saving = true
        saved = nil
        problem = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Speak.save(text, voice: voice, speed: speed, kind: kind, into: folder) }
            DispatchQueue.main.async {
                self.saving = false
                switch result {
                case .success(let saved): self.saved = saved
                case .failure(let error): self.problem = error.localizedDescription
                }
            }
        }
    }
}

struct SpeakScreen: View {
    @ObservedObject private var model = SpeakModel.shared
    @State private var folder = Destination.label
    /// The voice the list is scrolled to.
    @State private var inSight: String?
    private let color = ToolGroup.text.color

    var body: some View {
        VStack(spacing: 14) {
            if model.isSpeaking {
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { moment in
                    let progress = model.progress(at: moment.date), seconds = model.shape?.seconds ?? 0
                    DotDisplay(
                        text: seconds > 0 ? "Speaking · \(Self.clock(seconds * progress)) of \(Self.clock(seconds))" : "Speaking",
                        color: color, progress: seconds > 0 ? progress : nil
                    )
                }
            } else {
                DotDisplay(text: headline, color: model.problem == nil ? color : Look.bad)
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 14) {
                    words
                    sound
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                choices
                    .padding(18)
                    .frame(width: 300)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .panel()
            }
            footer
        }
        .animation(.easeOut(duration: 0.18), value: model.isSpeaking)
    }

    private var headline: String {
        if model.problem != nil { return "That did not work" }
        if model.saving { return "Saving" }
        if let saved = model.saved { return "Saved · \(Self.clock(saved.seconds)) · \(Bytes.text(saved.file.bytes))" }
        if model.words == 0 { return "Type something to say" }
        let count = "\(LargeFiles.grouped(model.words)) \(model.words == 1 ? "word" : "words")"
        guard let shape = model.shape else { return count }
        return "\(Self.clock(shape.seconds)) · \(count)"
    }

    /// A length of time as a clock shows it: 0:07, 12:40, 1:02:05.
    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded()), hours = whole / 3600, minutes = whole % 3600 / 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, whole % 60) : String(format: "%d:%02d", minutes, whole % 60)
    }

    // MARK: The words

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Heading(text: "Text")
                Spacer()
                PaneButton(title: "Paste") {
                    if let pasted = NSPasteboard.general.string(forType: .string) { model.text = pasted }
                }
                if !model.text.isEmpty {
                    PaneButton(title: "Clear") { model.text = "" }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            Editor(text: $model.text, tint: Color(hex: color))
                .overlay(alignment: .topLeading) {
                    if model.text.isEmpty {
                        Text("Type or paste what should be said")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(Ink.faint)
                            .padding(.horizontal, 15)
                            .padding(.top, 12)
                            .allowsHitTesting(false)
                    }
                }
        }
        .frame(maxHeight: .infinity)
        .panel()
    }

    // MARK: The sound

    /// The speech drawn in dots from start to end. While it is spoken, the part already said is lit.
    private var sound: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Heading(text: "Sound")
                Spacer()
                Text(remark)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Ink.faint)
            }
            .frame(height: 30)
            if model.isSpeaking {
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { moment in
                    Wave(shape: model.shape, said: model.progress(at: moment.date), color: color)
                }
            } else {
                Wave(shape: model.shape, said: nil, color: color)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 16)
        .panel()
    }

    private var remark: String {
        if model.words == 0 { return "Nothing to say yet" }
        if model.text.count > SpeakModel.longest { return "Too long to draw. It can still be played and saved." }
        guard let shape = model.shape else { return "Working it out" }
        return "\(Self.clock(shape.seconds)) long"
    }

    // MARK: The choices

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading(text: "Voice")
                .padding(.bottom, 10)
            MenuPick(choices: model.languages.map { ($0.id, $0.name) }, value: $model.language)
                .padding(.bottom, 8)
            // The voices of the language chosen, in whatever room is left over.
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(model.voices) { voice in
                        VoiceRow(voice: voice, picked: voice.id == model.voice, color: color) { model.voice = voice.id }
                            .id(voice.id)
                    }
                }
                .scrollTargetLayout()
                .padding(4)
            }
            // The voice chosen is brought into sight when the list first shows, and when the
            // language changes under it.
            .scrollPosition(id: $inSight, anchor: .center)
            .onAppear { inSight = model.voice }
            .onChange(of: model.language) { _, _ in inSight = model.voice }
            .frame(minHeight: 72, maxHeight: .infinity)
            .panel(radius: 11, fill: Color.black.opacity(0.4))
            .padding(.bottom, 20)
            HStack {
                Heading(text: "Speed")
                Spacer()
                Text(String(format: "%.1f×", model.speed))
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Ink.primary)
            }
            .padding(.bottom, 10)
            DotSlider(value: $model.speed, range: Speak.speeds, step: 0.1, mark: 1, color: color)
                .padding(.bottom, 22)
            Heading(text: "Save as")
                .padding(.bottom, 10)
            Segmented(choices: [("m4a", "M4A"), ("aiff", "AIFF")], value: $model.kind)
            Text(model.kind == "m4a" ? "Small, and plays everywhere." : "Larger, with nothing squeezed out.")
                .font(.system(size: 11))
                .foregroundStyle(Ink.faint)
                .padding(.top, 8)
        }
    }

    // MARK: The foot

    private var footer: some View {
        HStack(spacing: 10) {
            Button { chooseFolder() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                    Text("Saves to \(folder)")
                }
                .font(.system(size: 12))
                .foregroundStyle(Ink.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Choose where new files go")
            if let problem = model.problem {
                Text(problem)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Ink.bad)
                    .lineLimit(2)
            }
            Spacer()
            if let saved = model.saved {
                QuietButton(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved.file]) }
            }
            QuietButton(title: model.saving ? "Saving…" : "Save") { model.save() }
                .disabled(model.words == 0 || model.saving)
                .opacity(model.words == 0 ? 0.5 : 1)
            if model.isSpeaking {
                MainButton(title: "Stop") { model.stop() }
                    .keyboardShortcut(.defaultAction)
            } else {
                MainButton(title: "Play", enabled: model.words > 0) { model.play() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(height: 40)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "New files will go into this folder."
        if panel.runModal() == .OK, let url = panel.url {
            Destination.choose(url)
            folder = Destination.label
        }
    }
}

/// One voice in the list. The one chosen is lit.
private struct VoiceRow: View {
    let voice: Speak.Voice
    let picked: Bool
    let color: UInt32
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 8) {
                Circle()
                    .fill(picked ? Color(hex: color) : Color.white.opacity(0.12))
                    .frame(width: 6, height: 6)
                Text(voice.name)
                    .font(.system(size: 12.5, weight: picked ? .semibold : .regular))
                    .foregroundStyle(picked ? Ink.primary : Ink.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(voice.grade.isEmpty ? (voice.novelty ? "For fun" : "") : voice.grade)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Ink.faint)
            }
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(picked ? Color(hex: color, opacity: 0.16) : hovering ? Color.white.opacity(0.05) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Speech from start to end as columns of dots, taller where it is louder. `said` is how much of
/// it has been spoken, from 0 to 1: that part is lit and the rest dimmed. Nil lights it all.
private struct Wave: View {
    let shape: Speak.Shape?
    let said: Double?
    let color: UInt32

    private static let rows = 17, pitch = 4.0

    var body: some View {
        GeometryReader { area in
            let columns = max(Int(area.size.width / Self.pitch), 8)
            let cells = Self.cells(shape?.bars(columns) ?? [], columns: columns)
            let tall = CGFloat(Self.rows) * Self.pitch, spill = CGFloat(DotArt.margin) * Self.pitch
            // Two pictures, made once: the whole sound dim, and the whole sound lit. Speaking
            // only moves the edge up to which the lit one is shown.
            DotPicture(spec: DotSpec(columns: columns, rows: Self.rows, pitch: Self.pitch, cells: cells, color: color, glow: 0, rest: true))
                .opacity(said == nil ? 0 : 0.42)
                .overlay(alignment: .topLeading) {
                    let lit = CGFloat(Int((said ?? 1) * Double(columns))) * Self.pitch
                    Color.clear
                        .frame(width: lit + spill, height: tall + spill * 2)
                        .overlay(alignment: .topLeading) {
                            DotPicture(spec: DotSpec(columns: columns, rows: Self.rows, pitch: Self.pitch, cells: cells, color: color, glow: 0.5, rest: said == nil))
                                .offset(x: spill, y: spill)
                        }
                        .clipped()
                        .offset(x: -spill, y: -spill)
                }
        }
        .frame(height: CGFloat(Self.rows) * Self.pitch)
    }

    /// The dots of the picture: each column lit from the middle outwards, as far as it is loud.
    /// With no sound, only the line through the middle is lit, faintly.
    private static func cells(_ bars: [Float], columns: Int) -> [UInt8] {
        var cells = [UInt8](repeating: 0, count: columns * rows)
        let middle = rows / 2
        for column in 0..<columns {
            guard column < bars.count else {
                cells[middle * columns + column] = 70
                continue
            }
            // Quiet stretches are lifted a little, so that speech reads as speech and not as spikes.
            let reach = Int((pow(Double(bars[column]), 0.75) * Double(middle)).rounded())
            for row in (middle - reach)...(middle + reach) { cells[row * columns + column] = 255 }
        }
        return cells
    }
}

/// A row of dots to drag along, lit up to the value chosen. `mark` is a value worth a tick above
/// the row: the usual one.
private struct DotSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let mark: Double
    let color: UInt32

    private static let columns = 44, pitch = 6.0

    var body: some View {
        let at = column(for: value), usual = column(for: mark)
        var cells = [UInt8](repeating: 0, count: Self.columns * 3)
        let _ = {
            for column in 0...at { cells[Self.columns + column] = 255 }
            // The knob stands a dot taller than the row, above and below.
            cells[at] = 255
            cells[Self.columns * 2 + at] = 255
            if usual != at { cells[usual] = 110 }
        }()
        DotPicture(spec: DotSpec(columns: Self.columns, rows: 3, pitch: Self.pitch, cells: cells, color: color, glow: 0.5, rest: true))
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let along = min(max(Double(drag.location.x) / (Double(Self.columns) * Self.pitch), 0), 1)
                let raw = range.lowerBound + along * (range.upperBound - range.lowerBound)
                value = min(max((raw / step).rounded() * step, range.lowerBound), range.upperBound)
            })
            .help("Drag to change")
    }

    private func column(for value: Double) -> Int {
        let along = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
        return min(max(Int((along * Double(Self.columns - 1)).rounded()), 0), Self.columns - 1)
    }
}
