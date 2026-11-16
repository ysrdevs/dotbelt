import Foundation

/// The pictures Display Test fills a screen with, in the order they are shown.
enum Pattern: String, CaseIterable {
    case black, white, red, green, blue, ramp, checks, grid, bars

    var name: String {
        switch self {
        case .black: return "Black"
        case .white: return "White"
        case .red: return "Red"
        case .green: return "Green"
        case .blue: return "Blue"
        case .ramp: return "Grey ramp"
        case .checks: return "Checkerboard"
        case .grid: return "One-pixel grid"
        case .bars: return "Colour bars"
        }
    }

    /// One word for under its tile.
    var short: String {
        switch self {
        case .ramp: return "Ramp"
        case .checks: return "Checks"
        case .grid: return "Grid"
        case .bars: return "Bars"
        default: return name
        }
    }
}

/// A plain rectangle of one colour, in cells from the top left.
struct Block: Equatable {
    var x: Int
    var y: Int
    var wide: Int
    var high: Int
    /// Red, green and blue, as in 0xFF0000.
    var colour: UInt32
}

/// What each pattern looks like, cell by cell. A cell is one pixel of a screen, or one dot of a tile.
enum Patterns {
    static let info = ToolInfo(
        id: "display-test", name: "Display Test", summary: "Fill the screen with patterns to find dead pixels.",
        group: .mac, symbol: "display", words: ["monitor", "screen", "stuck", "pixel", "backlight", "pattern", "resolution", "refresh", "retina"]
    )

    /// How many shades the grey ramp has, black and white included.
    static let steps = 16
    /// The colour bars, left to right.
    static let bars: [UInt32] = [0xFFFFFF, 0xFFFF00, 0x00FFFF, 0x00FF00, 0xFF00FF, 0xFF0000, 0x0000FF, 0x000000]

    /// How many cells a checkerboard square is across, or how far apart the lines of the grid are,
    /// on a screen with `scale` pixels to a point: the same size to the eye on both kinds of screen.
    static func unit(_ pattern: Pattern, scale: Int) -> Int {
        (pattern == .checks ? 32 : 16) * max(scale, 1)
    }

    /// The shade of one step of the ramp, from black to white.
    static func shade(_ step: Int) -> UInt32 {
        let value = UInt32((Double(step) * 255 / Double(steps - 1)).rounded())
        return value << 16 | value << 8 | value
    }

    /// The colour of one cell of a pattern that is `width` cells by `height`.
    static func colour(_ pattern: Pattern, x: Int, y: Int, width: Int, height: Int, unit: Int) -> UInt32 {
        let unit = max(unit, 1)
        switch pattern {
        case .black: return 0x000000
        case .white: return 0xFFFFFF
        case .red: return 0xFF0000
        case .green: return 0x00FF00
        case .blue: return 0x0000FF
        case .ramp: return shade(min(x * steps / max(width, 1), steps - 1))
        case .checks: return (x / unit + y / unit) % 2 == 0 ? 0xFFFFFF : 0x000000
        case .grid:
            // Lines one cell thick, and the last column and row lit too, so the edges can be seen.
            return x % unit == 0 || y % unit == 0 || x == width - 1 || y == height - 1 ? 0xFFFFFF : 0x000000
        case .bars: return bars[min(x * bars.count / max(width, 1), bars.count - 1)]
        }
    }

    /// Every cell of a pattern, row by row from the top left.
    static func cells(_ pattern: Pattern, width: Int, height: Int, unit: Int) -> [UInt32] {
        var cells = [UInt32](repeating: 0, count: max(width, 0) * max(height, 0))
        for y in 0..<max(height, 0) {
            for x in 0..<max(width, 0) {
                cells[y * width + x] = colour(pattern, x: x, y: y, width: width, height: height, unit: unit)
            }
        }
        return cells
    }

    /// The same picture as a few rectangles, painted in order, which is how a whole screen is
    /// filled quickly.
    static func blocks(_ pattern: Pattern, width: Int, height: Int, unit: Int) -> [Block] {
        guard width > 0, height > 0 else { return [] }
        let unit = max(unit, 1)
        /// Columns side by side, as many as there are colours, each as wide as `colour` says.
        func columns(_ colours: [UInt32]) -> [Block] {
            let count = colours.count
            return colours.enumerated().compactMap { index, colour in
                // The first cell of a column is the first whose share of the width reaches it.
                let from = (index * width + count - 1) / count, to = ((index + 1) * width + count - 1) / count
                return to > from ? Block(x: from, y: 0, wide: to - from, high: height, colour: colour) : nil
            }
        }
        switch pattern {
        case .black, .white, .red, .green, .blue:
            return [Block(x: 0, y: 0, wide: width, high: height, colour: colour(pattern, x: 0, y: 0, width: width, height: height, unit: unit))]
        case .ramp:
            return columns((0..<steps).map(shade))
        case .bars:
            return columns(bars)
        case .checks:
            var blocks = [Block(x: 0, y: 0, wide: width, high: height, colour: 0x000000)]
            for row in 0...((height - 1) / unit) {
                for column in 0...((width - 1) / unit) where (row + column) % 2 == 0 {
                    let x = column * unit, y = row * unit
                    blocks.append(Block(x: x, y: y, wide: min(unit, width - x), high: min(unit, height - y), colour: 0xFFFFFF))
                }
            }
            return blocks
        case .grid:
            var blocks = [Block(x: 0, y: 0, wide: width, high: height, colour: 0x000000)]
            for x in Array(stride(from: 0, to: width, by: unit)) + [width - 1] {
                blocks.append(Block(x: x, y: 0, wide: 1, high: height, colour: 0xFFFFFF))
            }
            for y in Array(stride(from: 0, to: height, by: unit)) + [height - 1] {
                blocks.append(Block(x: 0, y: y, wide: width, high: 1, colour: 0xFFFFFF))
            }
            return blocks
        }
    }

    /// A grid of cells as lights of one colour each, for drawing it in dots: the colour, and how
    /// bright each cell is in it. Greys are white lights turned down, and black is no light at all.
    static func lights(_ cells: [UInt32]) -> [(colour: UInt32, levels: [UInt8])] {
        var lights: [(colour: UInt32, levels: [UInt8])] = []
        for (index, cell) in cells.enumerated() where cell != 0 {
            let red = cell >> 16 & 0xFF, green = cell >> 8 & 0xFF, blue = cell & 0xFF
            let grey = red == green && green == blue
            let colour: UInt32 = grey ? 0xFFFFFF : cell
            let place = lights.firstIndex { $0.colour == colour } ?? {
                lights.append((colour, [UInt8](repeating: 0, count: cells.count)))
                return lights.count - 1
            }()
            lights[place].levels[index] = grey ? UInt8(red) : 255
        }
        return lights
    }

    /// What can be asked for while a pattern fills the screen.
    enum Move {
        case on, back, end
    }

    /// What a key does during the test: space, return and the right and down arrows move on, the
    /// left and up arrows go back, and esc ends it.
    static func move(for code: UInt16) -> Move? {
        switch code {
        case 49, 36, 76, 124, 125: return .on
        case 123, 126: return .back
        case 53: return .end
        default: return nil
        }
    }

    /// The pattern a move leads to. Nil when the test is over: esc, or moving on from the last one.
    static func after(_ pattern: Pattern, _ move: Move) -> Pattern? {
        let all = Pattern.allCases
        guard let index = all.firstIndex(of: pattern) else { return nil }
        switch move {
        case .on: return index + 1 < all.count ? all[index + 1] : nil
        case .back: return all[max(index - 1, 0)]
        case .end: return nil
        }
    }
}

/// What a display says about itself, in the words the page shows.
struct Monitor: Equatable {
    var name: String
    /// Pixels across and down.
    var wide: Int
    var high: Int
    /// Pixels to a point: 1 on a standard screen, 2 on a Retina one.
    var scale: Double
    /// Pictures a second.
    var hertz: Double
    /// The name of its colour space.
    var colour: String
    /// Whether it can show more colours than sRGB.
    var vivid: Bool

    var resolution: String { "\(wide)×\(high)" }

    var sharpness: String {
        scale == scale.rounded() ? "\(Int(scale))×" : String(format: "%.1f×", scale)
    }

    var kind: String { scale > 1 ? "Retina" : "Standard" }

    /// The refresh rate as a whole number: screens report 59.94 or 143.97 for what everyone calls 60 and 144.
    var refresh: String { hertz > 0 ? String(Int(hertz.rounded())) : "--" }

    var gamut: String { vivid ? "P3" : "SRGB" }

    /// The words for the display.
    var headline: String {
        name.isEmpty ? "\(wide) × \(high)" : "\(name) · \(wide) × \(high)"
    }
}
