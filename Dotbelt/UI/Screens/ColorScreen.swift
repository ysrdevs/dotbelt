import SwiftUI

/// The colour in hand and the ones picked before it.
final class ColorModel: ObservableObject {
    static let shared = ColorModel()
    private static let key = "recentColours"

    @Published var shade: Shade?
    @Published private(set) var recent: [String] = UserDefaults.standard.stringArray(forKey: key) ?? []

    init() {
        if let text = Trial.text, let shade = Shade(hex: text) { take(shade, remember: false) }
    }

    func take(_ shade: Shade, remember: Bool = true) {
        self.shade = shade
        guard remember else { return }
        recent.removeAll { $0 == shade.hex }
        recent.insert(shade.hex, at: 0)
        recent = Array(recent.prefix(16))
        UserDefaults.standard.set(recent, forKey: Self.key)
    }

    /// Lets the person point at any colour on screen with the system's magnifier.
    func pick() {
        NSColorSampler().show { [weak self] color in
            guard let color = color?.usingColorSpace(.sRGB) else { return }
            self?.take(Shade(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent))
        }
    }
}

struct ColorScreen: View {
    @ObservedObject private var model = ColorModel.shared
    @State private var typed = ""
    @State private var copied: String?
    private let color = ToolGroup.images.color

    var body: some View {
        let shade = model.shade
        VStack(spacing: 14) {
            DotDisplay(text: shade?.hex ?? "Pick a colour", color: lit(shade))
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 16) {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(shade.map { Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue) } ?? Color.white.opacity(0.04))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Ink.line))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    HStack(spacing: 10) {
                        Field(prompt: "Or type a hex, like #4C8FE8", text: $typed, mono: true)
                            .onSubmit { enter(done: true) }
                            .onChange(of: typed) { _, _ in enter(done: false) }
                        MainButton(title: "Pick from screen") { model.pick() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel()
                VStack(alignment: .leading, spacing: 10) {
                    Heading(text: "Copy as")
                    if let shade {
                        ForEach(shade.forms, id: \.0) { form in
                            CopyRow(label: form.0, value: form.1, copied: copied == form.0) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(form.1, forType: .string)
                                copied = form.0
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { if copied == form.0 { copied = nil } }
                            }
                        }
                    } else {
                        Text("Pick a colour to see it written as HEX, RGB, HSL and SwiftUI code.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Ink.secondary)
                    }
                    Spacer(minLength: 0)
                    if !model.recent.isEmpty {
                        Heading(text: "Picked before")
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 8), count: 8), alignment: .leading, spacing: 8) {
                            ForEach(model.recent, id: \.self) { hex in
                                Button { if let shade = Shade(hex: hex) { model.take(shade, remember: false) } } label: {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color(hex: UInt32(hex.dropFirst(), radix: 16) ?? 0))
                                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.14)))
                                        .frame(width: 30, height: 30)
                                }
                                .buttonStyle(Press())
                                .help(hex)
                            }
                        }
                    }
                }
                .padding(18)
                .frame(width: 344)
                .frame(maxHeight: .infinity, alignment: .top)
                .panel()
            }
        }
    }

    /// The display is lit in the colour itself, unless that would be too dark to read.
    private func lit(_ shade: Shade?) -> UInt32 {
        guard let shade, 0.2126 * shade.red + 0.7152 * shade.green + 0.0722 * shade.blue > 0.16 else { return shade == nil ? color : 0xE8E9EE }
        return UInt32(shade.hex.dropFirst(), radix: 16) ?? color
    }

    /// Shows what has been typed. Three digits are a colour too, and every six-digit one passes through
    /// three on the way, so a short one is kept among those picked before only when Return is pressed.
    private func enter(done: Bool) {
        guard let shade = Shade(hex: typed) else { return }
        let whole = typed.filter(\.isHexDigit).count == 6
        if done || whole {
            if model.recent.first != shade.hex || shade != model.shade { model.take(shade) }
        } else if shade != model.shade {
            model.take(shade, remember: false)
        }
    }
}

/// A value that is copied when clicked.
struct CopyRow: View {
    let label: String
    let value: String
    let copied: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(label)
                        .font(.system(size: 10.5, weight: .bold))
                        .kerning(0.8)
                        .foregroundStyle(Ink.faint)
                    Spacer()
                    Text(copied ? "Copied" : "Copy")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(copied ? Ink.primary : Ink.faint)
                        .opacity(hovering || copied ? 1 : 0)
                }
                Text(value)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panel(radius: 12, fill: hovering ? Ink.raised : Color.black.opacity(0.4))
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .onHover { hovering = $0 }
    }
}
