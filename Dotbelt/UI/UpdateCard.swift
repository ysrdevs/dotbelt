import SwiftUI

/// The card on the first page that offers a new version: what is new in it, the buttons that install it or put
/// it off, how far along the download is, and a plain sentence when something went wrong. It draws what
/// `UpdateModel.face` says and nothing else.
struct UpdateCard: View {
    @ObservedObject var updates: Updates
    @ObservedObject private var model: UpdateModel

    /// Where everything under the first line starts: under the words, clear of the icon.
    private static let indent: CGFloat = 72
    private static let neutral: UInt32 = 0xE8E9EE

    init(updates: Updates) {
        self.updates = updates
        model = updates.model
    }

    var body: some View {
        let face = model.face
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                DotIcon(symbol: face.symbol, color: face.failed ? Look.bad : Self.neutral, pitch: 2, rest: false)
                VStack(alignment: .leading, spacing: 3) {
                    Text(face.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ink.primary)
                        .lineLimit(1)
                    Text(face.sub)
                        .font(.system(size: 12))
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    if let aside = face.aside {
                        WordsButton(title: aside.rawValue) { updates.press(aside) }
                    }
                    ForEach(face.others, id: \.self) { button in
                        QuietButton(title: button.rawValue, height: 30) { updates.press(button) }
                    }
                    if let main = face.main {
                        BrightButton(title: main.rawValue) { updates.press(main) }
                    }
                }
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 68)
            if let bar = face.bar {
                HStack(spacing: 10) {
                    DotBar(fraction: bar, color: Self.neutral)
                    Text(face.percent)
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Ink.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.leading, Self.indent)
                .padding(.trailing, 18)
                .padding(.bottom, 18)
            }
            if !face.message.isEmpty {
                Text(face.message)
                    .font(.system(size: 12, weight: face.failed ? .medium : .regular))
                    .foregroundStyle(face.failed ? Ink.bad : Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Self.indent)
                    .padding(.trailing, 18)
                    .padding(.top, -6)
                    .padding(.bottom, 18)
            }
            if !face.notes.isEmpty {
                Rectangle().fill(Ink.line).frame(height: 1).padding(.horizontal, 18)
                UpdateNotesView(blocks: updates.blocks(face.notes), unfolded: updates.unfolded) { updates.unfolded.toggle() }
                    .equatable()
                    .padding(.leading, Self.indent)
                    .padding(.trailing, 18)
                    .padding(.vertical, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(radius: 20)
    }
}

/// What is new, set in the app's own type: small headings, paragraphs, lists and code. Long notes show their
/// start, with a button for the rest.
struct UpdateNotesView: View, Equatable {
    let blocks: [UpdateNotes.Block]
    let unfolded: Bool
    let toggle: () -> Void

    /// How many pieces are shown before the rest is folded away.
    private static let most = 8

    static func == (a: UpdateNotesView, b: UpdateNotesView) -> Bool {
        a.unfolded == b.unfolded && a.blocks == b.blocks
    }

    var body: some View {
        // Folding is only worth it when it hides more than a line or two.
        let long = blocks.count > Self.most + 2
        let shown = long && !unfolded ? Array(blocks.prefix(Self.most)) : blocks
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, block in
                piece(block)
                    .padding(.top, index == 0 ? 0 : gap(block, after: shown[index - 1]))
            }
            if long {
                WordsButton(title: unfolded ? "Show Less" : "Show All", action: toggle)
                    .padding(.leading, -8)
                    .padding(.top, 6)
                    .padding(.bottom, -6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func gap(_ block: UpdateNotes.Block, after last: UpdateNotes.Block) -> CGFloat {
        switch (block, last) {
        case (.heading, _): return 16
        case (.entry, .entry): return 5
        case (_, .heading): return 8
        case (.code, _), (_, .code), (.rule, _), (_, .rule): return 12
        default: return 9
        }
    }

    @ViewBuilder
    private func piece(_ block: UpdateNotes.Block) -> some View {
        switch block {
        case .heading(let level, let title):
            if level <= 1 {
                Text(UpdateNotes.plain(title))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Ink.primary)
            } else {
                Heading(text: UpdateNotes.plain(title))
            }
        case .paragraph(let text):
            words(text)
        case .entry(let level, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(marker ?? "•")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Ink.faint)
                    .frame(width: (marker?.count ?? 1) > 1 ? 22 : 14, alignment: .leading)
                words(text)
            }
            .padding(.leading, CGFloat(level) * 14)
        case .code(let text):
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Ink.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panel(radius: 11, fill: Color.black.opacity(0.4))
        case .quote(let text):
            words(text)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.25).fill(Color.white.opacity(0.16)).frame(width: 2.5)
                }
        case .rule:
            Rectangle().fill(Ink.line).frame(height: 1)
        }
    }

    private func words(_ text: String) -> some View {
        Text(Self.set(text))
            .font(.system(size: 12.5))
            .foregroundStyle(Ink.secondary)
            .tint(Ink.primary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The words of one block with their bold, slant, code and links.
    static func set(_ text: String) -> AttributedString {
        var out = AttributedString()
        for span in UpdateNotes.spans(text) {
            var piece = AttributedString(span.text)
            if span.code {
                piece.font = .system(size: 11.5, weight: .medium, design: .monospaced)
                piece.foregroundColor = Ink.primary
                piece.backgroundColor = Color.white.opacity(0.08)
            } else if span.bold || span.italic {
                var font = Font.system(size: 12.5, weight: span.bold ? .semibold : .regular)
                if span.italic { font = font.italic() }
                piece.font = font
                if span.bold { piece.foregroundColor = Ink.primary }
            }
            if span.struck { piece.strikethroughStyle = .single }
            if let link = span.link {
                piece.link = link
                piece.underlineStyle = .single
            }
            out.append(piece)
        }
        return out
    }
}

/// How far along something is, as one row of dots across whatever room it is given. Two pictures do for every
/// length: the unlit row, and a lit row that is cut off where the lights end.
struct DotBar: View {
    let fraction: Double
    let color: UInt32
    var pitch = 4.0

    var body: some View {
        GeometryReader { area in
            let columns = max(Int(area.size.width / pitch), 1)
            let lit = min(max(Int((Double(columns) * fraction).rounded()), 0), columns)
            // The glow reaches this far past the dots, and is kept above, below and before them.
            let spill = CGFloat(DotArt.margin) * pitch
            ZStack(alignment: .topLeading) {
                DotField(pitch: pitch)
                    .frame(width: CGFloat(columns) * pitch, height: pitch)
                DotPicture(spec: DotSpec(columns: columns, rows: 1, pitch: pitch, cells: [UInt8](repeating: 255, count: columns), color: color, glow: 0.5))
                    .padding(.vertical, spill)
                    .padding(.leading, spill)
                    .frame(width: CGFloat(lit) * pitch + spill, alignment: .leading)
                    .clipped()
                    .padding(.vertical, -spill)
                    .padding(.leading, -spill)
                    .opacity(lit > 0 ? 1 : 0)
            }
        }
        .frame(height: pitch)
    }
}

/// The bright button of the card: the white of the one bright button on a tool's page, at the size of the
/// plain buttons it sits beside.
struct BrightButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white))
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
    }
}

/// A button that is only its words.
struct WordsButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(hovering ? Ink.primary : Ink.secondary)
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// What the Settings row for updates has on its right: the button that looks now, and the switch for looking
/// every day.
struct UpdateControls: View {
    @ObservedObject var updates: Updates
    @ObservedObject private var model: UpdateModel

    init(updates: Updates) {
        self.updates = updates
        model = updates.model
    }

    var body: some View {
        let looking = model.phase == .checking
        HStack(spacing: 12) {
            // A newer version that is known is on the first page; the button goes there.
            QuietButton(title: model.waiting ? "Show" : "Check Now", height: 30) {
                if model.waiting || model.busy { updates.reveal() } else { updates.checkFromSettings() }
            }
            .disabled(looking)
            .opacity(looking ? 0.5 : 1)
            Flip(isOn: $model.daily, tint: Color(hex: 0x4FCB7A))
        }
    }
}
