import SwiftUI

/// A dot picture on screen. It takes the room of its grid; the glow spills past the edges.
struct DotPicture: View {
    let spec: DotSpec
    @Environment(\.displayScale) private var scale

    var body: some View {
        let pixels = max(Int(scale.rounded()), 1)
        Image(decorative: DotArt.image(spec, scale: pixels), scale: CGFloat(pixels))
            .padding(-CGFloat(DotArt.margin) * spec.pitch)
            .frame(width: CGFloat(spec.columns) * spec.pitch, height: CGFloat(spec.rows) * spec.pitch)
            .allowsHitTesting(false)
    }
}

/// A tool's icon: its symbol as a square of lights.
struct DotIcon: View {
    let symbol: String
    let color: UInt32
    var size = 20
    var pitch = 3.0
    var glow = 0.62
    var rest = true

    var body: some View {
        DotPicture(spec: DotSpec(
            columns: size, rows: size, pitch: pitch, cells: DotArt.symbol(symbol, size: size), color: color,
            glow: glow, rest: rest
        ))
    }
}

/// A line of text in the dot font.
struct DotLine: View {
    let text: String
    let color: UInt32
    var pitch = 4.0
    var glow = 0.62

    var body: some View {
        let dots = DotArt.text(text)
        DotPicture(spec: DotSpec(
            columns: max(dots.columns, 1), rows: DotFont.height, pitch: pitch, cells: dots.cells, color: color, glow: glow
        ))
    }
}

/// Unlit dots filling whatever room they are given.
struct DotField: View {
    let pitch: Double
    @Environment(\.displayScale) private var scale

    var body: some View {
        let pixels = max(Int(scale.rounded()), 1)
        Image(decorative: DotArt.tile(pitch: pitch, scale: pixels), scale: CGFloat(pixels))
            .resizable(resizingMode: .tile)
            .opacity(DotArt.restLevel)
            .allowsHitTesting(false)
    }
}

/// The screen at the top of every page: a strip of dots that spells out what is going on, with a bar
/// under the words while something is being made.
struct DotDisplay: View {
    let text: String
    let color: UInt32
    var progress: Double? = nil
    var pitch = 4.0

    private static let rows = 13

    var body: some View {
        GeometryReader { area in
            let columns = max(Int(area.size.width / pitch), 12)
            // Three dots are kept clear at each end, and a character takes six.
            let shown = String(text.uppercased().prefix(max((columns - 5) / 6, 1)))
            ZStack(alignment: .topLeading) {
                DotField(pitch: pitch)
                    .frame(width: CGFloat(columns) * pitch, height: CGFloat(Self.rows) * pitch)
                DotLine(text: shown, color: color, pitch: pitch)
                    .offset(x: 3 * pitch, y: 3 * pitch)
                    .id(shown + String(color))
                    .transition(.opacity)
                if let progress {
                    let room = columns - 6
                    let lit = min(max(Int((Double(room) * progress).rounded()), 0), room)
                    DotPicture(spec: DotSpec(
                        columns: room, rows: 1, pitch: pitch, cells: (0..<room).map { $0 < lit ? 255 : 0 }, color: color,
                        glow: 0.5
                    ))
                    .offset(x: 3 * pitch, y: 11 * pitch)
                }
            }
            .animation(.easeOut(duration: 0.18), value: shown)
        }
        .frame(height: CGFloat(Self.rows) * pitch)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .panel(radius: 18, fill: Color.black.opacity(0.55))
    }
}
