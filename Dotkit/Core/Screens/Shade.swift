import Foundation

/// A colour, and the ways people write it down.
struct Shade: Equatable {
    /// From 0 to 1, in sRGB.
    var red: Double
    var green: Double
    var blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    /// From "#4C8FE8", "4c8fe8" or the short "#48E".
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    private var bytes: (Int, Int, Int) {
        (Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    var hex: String {
        String(format: "#%02X%02X%02X", bytes.0, bytes.1, bytes.2)
    }

    var rgb: String {
        "rgb(\(bytes.0), \(bytes.1), \(bytes.2))"
    }

    /// Hue in degrees, then saturation and lightness in percent.
    var hslParts: (Int, Int, Int) {
        let high = max(red, green, blue), low = min(red, green, blue), spread = high - low
        let light = (high + low) / 2
        guard spread > 0.000_001 else { return (0, 0, Int((light * 100).rounded())) }
        let saturation = spread / (1 - abs(2 * light - 1))
        var hue: Double
        if high == red {
            hue = ((green - blue) / spread).truncatingRemainder(dividingBy: 6)
        } else if high == green {
            hue = (blue - red) / spread + 2
        } else {
            hue = (red - green) / spread + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (Int(hue.rounded()) % 360, Int((saturation * 100).rounded()), Int((light * 100).rounded()))
    }

    var hsl: String {
        let parts = hslParts
        return "hsl(\(parts.0), \(parts.1)%, \(parts.2)%)"
    }

    var swiftUI: String {
        String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", red, green, blue)
    }

    /// Whether black text reads better on it than white.
    var isLight: Bool {
        0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.6
    }

    /// Every way of writing it, with a name for each.
    var forms: [(String, String)] {
        [("HEX", hex), ("RGB", rgb), ("HSL", hsl), ("SwiftUI", swiftUI)]
    }
}
