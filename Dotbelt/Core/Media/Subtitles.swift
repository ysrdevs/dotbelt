import CoreGraphics
import CoreText
import Foundation

/// Reads subtitle files, .srt and .vtt alike, into lines that say what is on screen and when.
enum Subtitles {
    /// The lines of a subtitle file, in the order they go up. `skipped` counts the entries whose
    /// times could not be read.
    static func read(_ url: URL) throws -> (lines: [Script.Line], skipped: Int) {
        let name = url.lastPathComponent
        guard let data = try? Data(contentsOf: url) else { throw Problem("\(name) could not be opened.") }
        // Subtitle files are nearly always UTF-8. Older ones are in the Windows letters of western Europe.
        let text = String(data: data, encoding: .utf8) ?? (data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            ? String(data: data, encoding: .utf16) : nil) ?? String(data: data, encoding: .windowsCP1252) ?? ""
        let found = parse(text)
        guard !found.lines.isEmpty else {
            throw Problem("\(name) has no subtitles in it that can be read. Each needs a line of times, such as 00:00:01,000 --> 00:00:04,000.")
        }
        return found
    }

    /// One side of a line of times: hours if given, minutes, seconds, and a fraction after a comma or a point.
    private static let time = #"(?:(\d+):)?(\d{1,2}):(\d{1,2})(?:[.,](\d{1,3}))?"#
    private static let times = try! NSRegularExpression(pattern: "^\\s*" + time + "\\s*-->\\s*" + time + "(?:\\s.*)?$")
    private static let marks = try! NSRegularExpression(pattern: #"<[^>]*>|\{\\[^}]*\}"#)

    /// The entries of an .srt or a .vtt file. Each is a line of times followed by its rows of words;
    /// whatever else the file holds (numbers, notes, styles, a heading) is passed over. Lines come
    /// back in the order they go up, and none stays up once the next has gone up.
    static func parse(_ text: String) -> (lines: [Script.Line], skipped: Int) {
        var lines: [Script.Line] = [], skipped = 0
        let rows = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: "\n")
        var index = 0
        while index < rows.count {
            let row = rows[index]
            index += 1
            guard row.contains("-->") else { continue }
            // The words run on until an empty row, or the next line of times.
            var words: [String] = []
            while index < rows.count, !rows[index].trimmingCharacters(in: .whitespaces).isEmpty, !rows[index].contains("-->") {
                words.append(rows[index])
                index += 1
            }
            // A number on the row just before a line of times belongs to that entry, not to this one.
            if index < rows.count, rows[index].contains("-->"), let last = words.last, Int(last.trimmingCharacters(in: .whitespaces)) != nil, words.count > 1 {
                words.removeLast()
            }
            let range = NSRange(row.startIndex..., in: row)
            guard let match = times.firstMatch(in: row, range: range) else {
                skipped += 1
                continue
            }
            func seconds(_ first: Int) -> Double {
                func part(_ at: Int) -> String { Range(match.range(at: at), in: row).map { String(row[$0]) } ?? "" }
                let fraction = part(first + 3)
                return (Double(part(first)) ?? 0) * 3600 + (Double(part(first + 1)) ?? 0) * 60 + (Double(part(first + 2)) ?? 0)
                    + (fraction.isEmpty ? 0 : (Double(fraction) ?? 0) / pow(10, Double(fraction.count)))
            }
            let start = seconds(1), end = seconds(5)
            let said = words.map(clean).filter { !$0.isEmpty }.joined(separator: "\n")
            guard end > start else {
                skipped += 1
                continue
            }
            if !said.isEmpty { lines.append(Script.Line(start: start, end: end, text: said)) }
        }
        lines.sort { $0.start < $1.start }
        for index in lines.indices.dropLast() where lines[index].end > lines[index + 1].start {
            lines[index].end = lines[index + 1].start
        }
        return (lines.filter { $0.end > $0.start }, skipped)
    }

    /// A row of words without the marks some files carry for slanted letters, colours and places.
    private static func clean(_ row: String) -> String {
        var text = marks.stringByReplacingMatches(in: row, range: NSRange(row.startIndex..., in: row), withTemplate: "")
        for (code, letter) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&lrm;", ""), ("&rlm;", ""), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: code, with: letter)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// The lines that fall inside something `length` seconds long. One that starts at or after the
    /// end is left out, and one that runs past it comes down at the end.
    static func within(_ lines: [Script.Line], _ length: Double) -> [Script.Line] {
        lines.filter { $0.start < length - 0.001 }.map { Script.Line(start: max($0.start, 0), end: min($0.end, length), text: $0.text) }
    }
}

/// How the words of a subtitle look when they are drawn into a picture: white with a dark edge, in
/// one row or two, in the middle, near the bottom or the top.
struct SubtitleLook: Equatable {
    enum Size: String {
        case small, medium, large
    }

    var size = Size.medium
    /// At the top of the picture instead of the bottom.
    var top = false
    /// A dark band behind the words.
    var box = false

    /// The words of one subtitle laid out for one size of picture.
    struct Sheet {
        let rows: [String]
        /// The height of the letters, in dots of the picture.
        let letters: CGFloat
        /// The room the words take, counted from the top left of the picture.
        let frame: CGRect
        /// The same with the band and the dark edge around it: everything that is drawn.
        let reach: CGRect
    }

    /// The height of the letters for a picture of this size, before any shrinking to fit: a share of
    /// the picture's shorter side, so that a tall video and a wide one read alike.
    func height(in picture: CGSize) -> CGFloat {
        let share: CGFloat
        switch size {
        case .small: share = 0.038
        case .medium: share = 0.05
        case .large: share = 0.066
        }
        return max((min(picture.width, picture.height) * share).rounded(), 8)
    }

    private static func font(_ size: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }

    private static func line(_ text: String, _ size: CGFloat, _ more: [CFString: Any] = [:]) -> CTLine {
        var how: [CFString: Any] = [kCTFontAttributeName: font(size)]
        for (key, value) in more { how[key] = value }
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, how as CFDictionary))
    }

    private static func width(_ text: String, _ size: CGFloat) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(text, size), nil, nil, nil))
    }

    /// Lays a subtitle out: in the rows it came in when there are no more than two and they fit, and
    /// otherwise wrapped into two rows of much the same width. Words that still do not fit are made
    /// smaller until they do, so nothing ever runs off the picture.
    func sheet(_ text: String, in picture: CGSize) -> Sheet {
        let given = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let room = picture.width * 0.9
        var letters = height(in: picture)
        var rows = given
        for _ in 0..<24 {
            if given.count <= 2, given.allSatisfy({ SubtitleLook.width($0, letters) <= room }) {
                rows = given
                break
            }
            let whole = given.joined(separator: " ")
            if SubtitleLook.width(whole, letters) <= room {
                rows = [whole]
                break
            }
            let two = SubtitleLook.halves(whole, letters)
            rows = two
            if two.allSatisfy({ SubtitleLook.width($0, letters) <= room }) { break }
            letters = max((letters * 0.92).rounded(.down), 6)
        }
        // Still too wide at the smallest size tried: one word longer than the picture is wide. It is
        // brought down to fit exactly.
        let widest = rows.map { SubtitleLook.width($0, letters) }.max() ?? 0
        if widest > room { letters = max((letters * room / widest).rounded(.down), 2) }

        let tall = (letters * 1.28).rounded(), edge = (min(picture.width, picture.height) * 0.05).rounded()
        let wide = rows.map { SubtitleLook.width($0, letters) }.max() ?? 0
        let high = tall * CGFloat(rows.count)
        let frame = CGRect(
            x: ((picture.width - wide) / 2).rounded(.down), y: top ? edge : picture.height - edge - high, width: wide.rounded(.up), height: high
        )
        let pad = box ? letters * 0.45 : letters * 0.12
        let reach = frame.insetBy(dx: -pad, dy: box ? -letters * 0.22 : -pad).integral
            .intersection(CGRect(origin: .zero, size: picture))
        return Sheet(rows: rows, letters: letters, frame: frame, reach: reach)
    }

    /// Words split into two rows of much the same width: after a comma or the like where that is
    /// nearly as even, and anywhere at all when there are no spaces to split at.
    private static func halves(_ text: String, _ size: CGFloat) -> [String] {
        let letters = Array(text)
        guard letters.count > 1 else { return [text] }
        let spaces = letters.indices.filter { letters[$0] == " " && $0 > 0 && $0 < letters.count - 1 }
        let whole = width(text, size)
        var best: (rows: [String], cost: CGFloat)?
        for at in spaces.isEmpty ? Array(1..<letters.count) : spaces {
            let first = String(letters[..<at]), second = String(letters[(spaces.isEmpty ? at : at + 1)...])
            var cost = abs(width(first, size) - width(second, size))
            if !spaces.isEmpty, ",;:.?!，、。".contains(letters[at - 1]) { cost -= whole * 0.08 }
            if best == nil || cost < best!.cost { best = ([first, second], cost) }
        }
        return best?.rows ?? [text]
    }

    /// The words drawn on a clear sheet as large as `sheet.reach`: the band if there is one, a dark
    /// edge round every letter, and the letters in white on top.
    func picture(of sheet: Sheet) -> CGImage? {
        let wide = Int(sheet.reach.width), high = Int(sheet.reach.height)
        guard wide > 0, high > 0, let context = CGContext(
            data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        if box {
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.62))
            let band = CGRect(origin: .zero, size: sheet.reach.size)
            context.addPath(CGPath(roundedRect: band, cornerWidth: sheet.letters * 0.3, cornerHeight: sheet.letters * 0.3, transform: nil))
            context.fillPath()
        }
        context.setLineJoin(.round)
        // Letters are otherwise nudged onto whole dots and their edges are not, which leaves the edge
        // thicker on one side.
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelQuantization(false)
        context.setShouldSubpixelQuantizeFonts(false)
        let tall = sheet.frame.height / CGFloat(max(sheet.rows.count, 1))
        let font = SubtitleLook.font(sheet.letters)
        // Each row sits in the middle of its share of the height, going by the height of its capitals.
        let lift = (tall - CTFontGetCapHeight(font)) / 2
        for (index, row) in sheet.rows.enumerated() {
            let plain = SubtitleLook.line(row, sheet.letters, [kCTForegroundColorAttributeName: white])
            let rowWide = CGFloat(CTLineGetTypographicBounds(plain, nil, nil, nil))
            // The sheet's first row is the top one, and drawing counts up from the bottom.
            let x = (sheet.frame.minX - sheet.reach.minX + (sheet.frame.width - rowWide) / 2).rounded()
            let y = (sheet.reach.maxY - sheet.frame.minY - tall * CGFloat(index + 1) + lift).rounded()
            // A stroke is given as a share of the letters' height, in hundredths. Half of it falls
            // outside the letter, which is the part that shows.
            let edged = SubtitleLook.line(row, sheet.letters, [kCTStrokeColorAttributeName: black, kCTStrokeWidthAttributeName: box ? 10 : 18])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(edged, context)
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(plain, context)
        }
        return context.makeImage()
    }
}
