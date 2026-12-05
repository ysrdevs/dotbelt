import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255, opacity: opacity
        )
    }
}

/// The few colours everything is drawn in.
enum Ink {
    static let background = Color(hex: Look.background)
    static let panel = Color(hex: Look.panel)
    static let raised = Color(hex: Look.raised)
    static let primary = Color.white.opacity(0.92)
    static let secondary = Color.white.opacity(0.56)
    static let faint = Color.white.opacity(0.32)
    static let line = Color.white.opacity(0.07)
    static let bad = Color(hex: Look.bad)
}

/// The dark rounded surface things sit on.
struct Panel: ViewModifier {
    var radius: CGFloat = 18
    var fill = Ink.panel
    var edge = Ink.line

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(edge, lineWidth: 1))
    }
}

extension View {
    func panel(radius: CGFloat = 18, fill: Color = Ink.panel, edge: Color = Ink.line) -> some View {
        modifier(Panel(radius: radius, fill: fill, edge: edge))
    }
}

/// Buttons give a little under the pointer.
struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The one bright button on a screen.
struct MainButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(enabled ? Color.black : Ink.faint)
                .padding(.horizontal, 22)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(enabled ? Color.white : Color.white.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .disabled(!enabled)
    }
}

/// A button that does not ask for attention.
struct QuietButton: View {
    let title: String
    var symbol: String? = nil
    var height: CGFloat = 40
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)) }
                Text(title).font(.system(size: height > 34 ? 14 : 12.5, weight: .semibold))
            }
            .foregroundStyle(Ink.primary)
            .padding(.horizontal, height > 34 ? 18 : 12)
            .frame(height: height)
            .panel(radius: height > 34 ? 12 : 10, fill: Ink.raised)
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
    }
}

/// A row of choices, one of them picked.
struct Segmented: View {
    let choices: [(String, String)]
    @Binding var value: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.0) { choice in
                let picked = choice.0 == value
                Button { value = choice.0 } label: {
                    Text(choice.1)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(picked ? Ink.primary : Ink.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 5)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(picked ? Color.white.opacity(0.14) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .panel(radius: 11, fill: Color.black.opacity(0.4))
        .animation(.easeOut(duration: 0.14), value: value)
    }
}

/// A list of choices behind one button, for when there are too many to lay out in a row.
struct MenuPick: View {
    let choices: [(String, String)]
    @Binding var value: String

    var body: some View {
        Menu {
            ForEach(choices, id: \.0) { choice in
                Button(choice.1) { value = choice.0 }
            }
        } label: {
            HStack {
                Text(choices.first { $0.0 == value }?.1 ?? "")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Ink.secondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .panel(radius: 11, fill: Color.black.opacity(0.4))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

/// The small capital heading over a part of a screen.
struct Heading: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .bold))
            .kerning(1.1)
            .foregroundStyle(Ink.faint)
    }
}
