import Foundation

/// Which keyboard is drawn: the short one or the long one with arrows and a number pad, and whether
/// it is the kind sold in Europe, with a tall return key and one key more.
struct Board: Hashable {
    var full = false
    var european = false
}

/// One key of a keyboard: the code macOS gives it and where it sits, in dots from the top left.
struct Key: Equatable {
    let code: UInt16
    var x: Int
    var y: Int
    var wide: Int
    var tall: Int
    /// Dots missing from the lower left corner: the tall return key is narrower at the bottom.
    var cutWide = 0
    var cutTall = 0
    /// Another code that lands on this key.
    var also: UInt16? = nil

    /// What is printed on it.
    var face: String { Keys.face(code) }
    /// What the display calls it.
    var name: String { Keys.name(code) }

    /// Whether the dot at this column and row of its box belongs to the key. The corners are left
    /// out, so a key looks rounded.
    func has(_ column: Int, _ row: Int) -> Bool {
        guard column >= 0, row >= 0, column < wide, row < tall else { return false }
        let low = tall - cutTall
        if row >= low, column < cutWide { return false }
        let left = row >= low ? cutWide : 0
        if row == 0 || row == tall - 1, column == left || column == wide - 1 { return false }
        if cutTall > 0, row == low - 1, column == 0 { return false }
        return true
    }
}

/// The Mac keyboard by key code: where every key sits, what is printed on it, and what it is called.
enum Keys {
    static let info = ToolInfo(
        id: "keyboard-test", name: "Keyboard Test", summary: "Press every key and see which ones work.",
        group: .mac, symbol: "keyboard", words: ["keys", "typing", "dead", "stuck", "tester", "keycaps"]
    )

    /// Dots from one key to the next, and across an ordinary key.
    static let step = 12
    static let cap = 11
    /// Dots from the top of the keyboard to the bottom: six rows of keys.
    static let rows = 6 * step - 1
    /// How long esc is held to leave the page, in seconds.
    static let leave = 1.0

    /// Dots across the keyboard.
    static func columns(_ board: Board) -> Int {
        board.full ? 18 * step + 6 + 4 * step - 1 : 14 * step + 6 - 1
    }

    /// Every key of a keyboard, row by row.
    static func keys(on board: Board) -> [Key] {
        boards[board] ?? []
    }

    /// The key a code lands on, if that keyboard has one.
    static func key(_ code: UInt16, on board: Board) -> Key? {
        keys(on: board).first { $0.code == code || $0.also == code }
    }

    /// Where the power button sits, top right of the letters. It sends no key code, so it is drawn
    /// as an outline and never counted.
    static let power = (x: 13 * step + 6, y: 0)

    private static let boards: [Board: [Key]] = {
        var all: [Board: [Key]] = [:]
        for full in [false, true] {
            for european in [false, true] {
                let board = Board(full: full, european: european)
                all[board] = build(board)
            }
        }
        return all
    }()

    private static func build(_ board: Board) -> [Key] {
        var keys: [Key] = []
        /// A row of keys side by side, each so many ordinary keys wide.
        func line(_ row: Int, from start: Int = 0, _ parts: [(UInt16, Double)]) {
            var x = start
            for (code, units) in parts {
                let span = Int((units * Double(step)).rounded())
                keys.append(Key(code: code, x: x, y: row * step, wide: span - 1, tall: cap))
                x += span
            }
        }
        func ones(_ codes: [UInt16]) -> [(UInt16, Double)] { codes.map { ($0, 1) } }

        line(0, [(53, 1.5)] + ones([122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]))
        line(1, ones([board.european ? 10 : 50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]) + [(51, 1.5)])
        let top: [UInt16] = [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30]
        let home: [UInt16] = [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39]
        let low: [UInt16] = [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]
        if board.european {
            line(2, [(48, 1.5)] + ones(top))
            // The return key spans two rows: a whole key wide at the top, three quarters below.
            keys.append(Key(code: 36, x: 13 * step + 6, y: 2 * step, wide: cap, tall: 2 * step - 1, cutWide: 3, cutTall: step))
            line(3, [(57, 1.75)] + ones(home + [42]))
            line(4, [(56, 1.25)] + ones([50] + low) + [(60, 2.25)])
        } else {
            line(2, [(48, 1.5)] + ones(top + [42]))
            line(3, [(57, 1.75)] + ones(home) + [(36, 1.75)])
            line(4, [(56, 2.25)] + ones(low) + [(60, 2.25)])
        }

        guard board.full else {
            line(5, [(63, 1), (59, 1), (58, 1), (55, 1.25), (49, 5), (54, 1.25), (61, 1)])
            // The arrows: an upside-down T of half-height keys.
            let x = 11 * step + 6, y = 5 * step, half = (cap - 1) / 2
            keys.append(Key(code: 123, x: x, y: y + half + 1, wide: cap, tall: half))
            keys.append(Key(code: 126, x: x + step, y: y, wide: cap, tall: half))
            keys.append(Key(code: 125, x: x + step, y: y + half + 1, wide: cap, tall: half))
            keys.append(Key(code: 124, x: x + 2 * step, y: y + half + 1, wide: cap, tall: half))
            return keys
        }

        line(5, [(59, 1.5), (58, 1.25), (55, 1.5), (49, 6), (54, 1.5), (61, 1.25), (62, 1.5)])
        // Half a key of room, the arrows and their neighbours, half a key of room, the number pad.
        let middle = 15 * step, pad = 18 * step + 6
        line(0, from: middle, ones([105, 107, 113]))
        line(1, from: middle, ones([63, 115, 116]))
        line(2, from: middle, ones([117, 119, 121]))
        line(4, from: middle + step, ones([126]))
        line(5, from: middle, ones([123, 125, 124]))
        line(0, from: pad, ones([106, 64, 79, 80]))
        line(1, from: pad, ones([71, 81, 75, 67]))
        line(2, from: pad, ones([89, 91, 92, 78]))
        line(3, from: pad, ones([86, 87, 88, 69]))
        line(4, from: pad, ones([83, 84, 85]))
        keys.append(Key(code: 76, x: pad + 3 * step, y: 4 * step, wide: cap, tall: 2 * step - 1))
        line(5, from: pad, [(82, 2), (65, 1)])
        // Where fn sits on a long keyboard, older and PC keyboards have Help or Insert.
        if let index = keys.firstIndex(where: { $0.code == 63 }) { keys[index].also = 114 }
        return keys
    }

    // MARK: Names and legends

    /// What is printed on the key with this code: a character, or the name of a drawing.
    static func face(_ code: UInt16) -> String {
        table[code]?.face ?? ""
    }

    /// What the display calls the key with this code.
    static func name(_ code: UInt16) -> String {
        table[code]?.name ?? "KEY \(code)"
    }

    /// Every key code a Mac keyboard sends.
    static var codes: [UInt16] { table.keys.sorted() }

    private static let table: [UInt16: (face: String, name: String)] = {
        var table: [UInt16: (face: String, name: String)] = [
            10: ("§", "SECTION"), 24: ("=", "EQUALS"), 27: ("-", "MINUS"), 30: ("]", "RIGHT BRACKET"),
            33: ("[", "LEFT BRACKET"), 36: ("return", "RETURN"), 39: ("'", "APOSTROPHE"), 41: (";", "SEMICOLON"),
            42: ("\\", "BACKSLASH"), 43: (",", "COMMA"), 44: ("/", "SLASH"), 47: (".", "FULL STOP"),
            48: ("tab", "TAB"), 49: ("", "SPACE"), 50: ("`", "BACKTICK"), 51: ("delete", "DELETE"),
            53: ("ESC", "ESC"), 54: ("command", "RIGHT COMMAND"), 55: ("command", "LEFT COMMAND"),
            56: ("shift", "LEFT SHIFT"), 57: ("caps", "CAPS LOCK"), 58: ("option", "LEFT OPTION"),
            59: ("control", "LEFT CONTROL"), 60: ("shift", "RIGHT SHIFT"), 61: ("option", "RIGHT OPTION"),
            62: ("control", "RIGHT CONTROL"), 63: ("FN", "FN"),
            65: (".", "KEYPAD ."), 67: ("*", "KEYPAD *"), 69: ("+", "KEYPAD +"), 71: ("clear", "CLEAR"),
            75: ("/", "KEYPAD /"), 76: ("return", "KEYPAD ENTER"), 78: ("-", "KEYPAD -"), 81: ("=", "KEYPAD ="),
            115: ("home", "HOME"), 116: ("pageup", "PAGE UP"), 117: ("forward", "FORWARD DELETE"),
            119: ("end", "END"), 121: ("pagedown", "PAGE DOWN"),
            123: ("left", "LEFT ARROW"), 124: ("right", "RIGHT ARROW"), 125: ("down", "DOWN ARROW"), 126: ("up", "UP ARROW"),
            // Keys no keyboard drawn here has. They are named when heard.
            72: ("", "VOLUME UP"), 73: ("", "VOLUME DOWN"), 74: ("", "MUTE"), 90: ("", "F20"), 93: ("", "YEN"),
            94: ("", "UNDERSCORE"), 95: ("", "KEYPAD COMMA"), 102: ("", "EISU"), 104: ("", "KANA"),
            110: ("", "MENU"), 114: ("", "HELP"),
        ]
        let letters: [(UInt16, String)] = [
            (0, "A"), (1, "S"), (2, "D"), (3, "F"), (4, "H"), (5, "G"), (6, "Z"), (7, "X"), (8, "C"), (9, "V"),
            (11, "B"), (12, "Q"), (13, "W"), (14, "E"), (15, "R"), (16, "Y"), (17, "T"), (18, "1"), (19, "2"),
            (20, "3"), (21, "4"), (22, "6"), (23, "5"), (25, "9"), (26, "7"), (28, "8"), (29, "0"), (31, "O"),
            (32, "U"), (34, "I"), (35, "P"), (37, "L"), (38, "J"), (40, "K"), (45, "N"), (46, "M"),
        ]
        for (code, letter) in letters { table[code] = (letter, letter) }
        let functions: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80]
        for (index, code) in functions.enumerated() { table[code] = ("F\(index + 1)", "F\(index + 1)") }
        let digits: [UInt16] = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
        for (index, code) in digits.enumerated() { table[code] = (String(index), "KEYPAD \(index)") }
        return table
    }()

    /// The dots of what is printed on a key, row by row. `low` is for the half-height arrow keys,
    /// which have room for a smaller arrow only.
    static func glyph(_ face: String, low: Bool = false) -> [[Bool]] {
        if face.isEmpty { return [] }
        if low, let drawing = drawings[face + " low"] { return rows(drawing) }
        if let drawing = drawings[face] { return rows(drawing) }
        if face.count > 1 {
            // Words and function keys are spelled in the small letters, one empty column between them.
            var lines = [[Bool]](repeating: [], count: 5)
            for (index, character) in face.enumerated() {
                let letter = rows(small[character] ?? "... ... ... ... ...")
                for row in 0..<5 { lines[row] += (index > 0 ? [false] : []) + letter[row] }
            }
            return lines
        }
        let character = Character(face)
        if let drawing = extra[character] { return rows(drawing) }
        return DotFont.rows(character).map { bits in
            (0..<DotFont.width).map { bits & (1 << (DotFont.width - 1 - $0)) != 0 }
        }
    }

    private static func rows(_ drawing: String) -> [[Bool]] {
        drawing.split(separator: " ").map { $0.map { $0 == "#" } }
    }

    /// Characters on keys that the display's letters do not have.
    private static let extra: [Character: String] = [
        "`": ".#... ..#.. ...#. ..... ..... ..... .....",
        "[": ".###. .#... .#... .#... .#... .#... .###.",
        "]": ".###. ...#. ...#. ...#. ...#. ...#. .###.",
        "\\": "..... #.... .#... ..#.. ...#. ....# .....",
        ";": "..... .##.. .##.. ..... .##.. ..#.. .#...",
        "§": ".###. #.... .###. #...# .###. ....# ###..",
    ]

    /// The signs Mac keyboards print on keys that have no letter.
    private static let drawings: [String: String] = [
        "shift": "...#... ..#.#.. .#...#. ###.### ..#.#.. ..#.#.. ..###..",
        "caps": "...#... ..#.#.. .#...#. ###.### ..###.. ....... ..###..",
        "tab": "....#..# .....#.# ######.# .....#.# ....#..#",
        "delete": "...###### ..#.....# .#..#.#.# #....#..# .#..#.#.# ..#.....# ...######",
        "forward": "######... #.....#.. #.#.#..#. #..#....# #.#.#..#. #.....#.. ######...",
        "return": "......# ......# ..#...# .#....# ####### .#..... ..#....",
        "command": ".#...#. #.#.#.# .#####. ..#.#.. .#####. #.#.#.# .#...#.",
        "option": "##..### ..#.... ...#... ....#.. .....##",
        "control": "..#.. .#.#. #...#",
        "up": "..#.. .###. #####",
        "down": "##### .###. ..#..",
        "left": "..# .## ### .## ..#",
        "right": "#.. ##. ### ##. #..",
        "up low": ".#. ###",
        "down low": "### .#.",
        "left low": ".# ## .#",
        "right low": "#. ## #.",
        "home": "####.. ##.... #.#... #..#.. ....#. .....#",
        "end": "#..... .#.... ..#..# ...#.# ....## ..####",
        "pageup": "..#.. .###. ##### ..... ..#.. .###. #####",
        "pagedown": "##### .###. ..#.. ..... ##### .###. ..#..",
        "clear": "####### #.....# #.#.#.# #..#..# #.#.#.# #.....# #######",
    ]

    /// Letters three dots wide and five tall, for words that would not fit a key otherwise.
    private static let small: [Character: String] = [
        "0": "### #.# #.# #.# ###", "1": "# # # # #", "2": "### ..# ### #.. ###", "3": "### ..# ### ..# ###",
        "4": "#.# #.# ### ..# ..#", "5": "### #.. ### ..# ###", "6": "### #.. ### #.# ###", "7": "### ..# ..# ..# ..#",
        "8": "### #.# ### #.# ###", "9": "### #.# ### ..# ###",
        "C": ".## #.. #.. #.. .##", "E": "### #.. ##. #.. ###", "F": "### #.. ##. #.. #..",
        "N": "#..# ##.# #.## #..# #..#", "S": ".## #.. .#. ..# ##.",
    ]

    // MARK: Pictures

    /// A key as a block of dots, row by row: `body` where the key is, `mark` where its legend is,
    /// and nothing at its corners.
    static func cells(_ key: Key, body: UInt8, mark: UInt8) -> [UInt8] {
        var cells = [UInt8](repeating: 0, count: key.wide * key.tall)
        for row in 0..<key.tall {
            for column in 0..<key.wide where key.has(column, row) { cells[row * key.wide + column] = body }
        }
        guard let legend = legend(key) else { return cells }
        for (row, line) in legend.dots.enumerated() {
            for (column, on) in line.enumerated() where on && key.has(legend.x + column, legend.y + row) {
                cells[(legend.y + row) * key.wide + legend.x + column] = mark
            }
        }
        return cells
    }

    /// The legend of a key, and where it sits in the key's box: in the middle, or in the middle
    /// of the wide part of the tall return key. Nil for the space bar, which has none.
    static func legend(_ key: Key) -> (x: Int, y: Int, dots: [[Bool]])? {
        let dots = glyph(key.face, low: key.tall < DotFont.height)
        guard let across = dots.first?.count else { return nil }
        return ((key.wide - across) / 2, (key.tall - key.cutTall - dots.count) / 2, dots)
    }

    /// The whole keyboard as one grid of dots, and the outline of the power button with it.
    static func picture(_ board: Board, body: UInt8, mark: UInt8) -> [UInt8] {
        let columns = columns(board)
        var all = [UInt8](repeating: 0, count: columns * rows)
        for key in keys(on: board) {
            let cells = cells(key, body: body, mark: mark)
            for row in 0..<key.tall {
                for column in 0..<key.wide where cells[row * key.wide + column] != 0 {
                    all[(key.y + row) * columns + key.x + column] = cells[row * key.wide + column]
                }
            }
        }
        let button = Key(code: 0, x: power.x, y: power.y, wide: cap, tall: cap)
        for row in 0..<cap {
            for column in 0..<cap where button.has(column, row) && !button.inner(column, row) {
                all[(button.y + row) * columns + button.x + column] = body
            }
        }
        return all
    }

    /// The largest distance between dots at which the keyboard fits a space this wide and this
    /// high. It is a whole number of the screen's pixels, so that every dot is the same.
    static func pitch(_ board: Board, width: Double, height: Double, scale: Double) -> Double {
        let fit = min(width / Double(columns(board)), height / Double(rows))
        return min(max((fit * scale).rounded(.down) / scale, 2), 7)
    }

    // MARK: Hearing keys

    /// The bit a modifier key sets in an event's flags while it is down: one for each side.
    private static let sides: [UInt16: UInt] = [
        59: 0x1, 56: 0x2, 60: 0x4, 55: 0x8, 54: 0x10, 58: 0x20, 61: 0x40, 62: 0x2000, 63: 0x80_0000,
    ]
    /// The bit both sides share.
    private static let kinds: [UInt16: UInt] = [
        56: 0x2_0000, 60: 0x2_0000, 59: 0x4_0000, 62: 0x4_0000, 58: 0x8_0000, 61: 0x8_0000,
        55: 0x10_0000, 54: 0x10_0000, 63: 0x80_0000,
    ]

    /// The flags an event carries while these modifier keys are down.
    static func flags(_ held: Set<UInt16>) -> UInt {
        held.reduce(0) { $0 | (sides[$1] ?? 0) | (kinds[$1] ?? 0) }
    }

    /// What a change of modifier keys says about the key that caused it: true when it went down,
    /// false when it came up. Nil when the event cannot say, as with caps lock, which only reports
    /// that it was pressed.
    static func down(_ code: UInt16, flags: UInt) -> Bool? {
        guard let side = sides[code], let kind = kinds[code] else { return nil }
        // Some keyboards do not say which side: then the shared bit has to do.
        let known = flags & 0x207F != 0 || code == 63
        return flags & (known ? side : kind) != 0
    }

    /// What holding fn turns a key into on a short keyboard, and the key that was really pressed.
    private static let behindFn: [UInt16: UInt16] = [115: 123, 119: 124, 116: 126, 121: 125, 117: 51, 76: 36]

    /// The key that was really pressed when this code was heard: on a short keyboard fn turns the
    /// arrows into Home, End, Page Up and Page Down, delete into forward delete and return into enter.
    static func settle(_ code: UInt16, on board: Board, fn: Bool) -> UInt16 {
        if !board.full, fn, let pressed = behindFn[code] { return pressed }
        return key(code, on: board)?.code ?? code
    }

    /// The keyboard to draw once this key has been heard: the one showing if it has the key, or else
    /// the nearest one that does.
    static func board(for code: UInt16, from board: Board) -> Board {
        let choices = [
            board, Board(full: board.full, european: true), Board(full: true, european: board.european),
            Board(full: true, european: true),
        ]
        return choices.first { key(code, on: $0) != nil } ?? board
    }

    /// The function key behind a brightness, sound or playback key, which macOS reports in its own
    /// way: (the number macOS gives the control, the key code of the function key).
    static let media: [Int: UInt16] = [
        3: 122, 2: 120, 22: 96, 21: 97, 18: 98, 20: 98, 16: 100, 17: 101, 19: 101, 7: 109, 1: 103, 0: 111,
    ]
}

private extension Key {
    /// Whether a dot is inside the key and not on its edge.
    func inner(_ column: Int, _ row: Int) -> Bool {
        column > 0 && row > 0 && column < wide - 1 && row < tall - 1
    }
}

/// The keys that are down, and the keys that have worked since the test began.
struct Typing: Equatable {
    private(set) var held: Set<UInt16> = []
    private(set) var worked: Set<UInt16> = []
    /// The key heard last.
    private(set) var last: UInt16?

    /// A key went down. Returns the key that was really pressed.
    @discardableResult
    mutating func press(_ code: UInt16, on board: Board) -> UInt16 {
        let key = Keys.settle(code, on: board, fn: held.contains(63))
        held.insert(key)
        worked.insert(key)
        last = key
        return key
    }

    /// A key came up.
    mutating func release(_ code: UInt16, on board: Board) {
        // Whatever fn was doing when it went down, it is up now.
        for fn in [false, true] { held.remove(Keys.settle(code, on: board, fn: fn)) }
        held.remove(code)
    }

    /// Every key is up, as far as anyone can tell: the app went to the back.
    mutating func letGo() {
        held = []
    }

    /// How many keys of a keyboard have worked.
    func count(on board: Board) -> Int {
        Keys.keys(on: board).filter { worked.contains($0.code) }.count
    }

    /// Whether a key is lit: 2 while held, 1 once it has worked, 0 until then.
    func light(_ key: Key) -> Int {
        held.contains(key.code) ? 2 : worked.contains(key.code) ? 1 : 0
    }

    /// The words for the display: the last key and how many have worked.
    func status(on board: Board) -> String {
        let total = Keys.keys(on: board).count, done = count(on: board)
        guard let last else { return "PRESS EVERY KEY · 0 OF \(total)" }
        if Keys.key(last, on: board) == nil { return "\(Keys.name(last)) · NOT SHOWN HERE" }
        if done == total { return "✓ ALL \(total) KEYS WORK" }
        return "\(Keys.name(last)) · \(done) OF \(total) KEYS"
    }
}
