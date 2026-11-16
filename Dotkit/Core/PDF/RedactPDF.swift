import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Takes words out of a PDF for good. Every place a word is found is covered with a black box, and what
/// was under the box is gone from the file, not merely hidden.
///
/// A page with something to remove is drawn again as a picture with the boxes on it, so that nothing of
/// what the page was made from is left, and the words that remain are laid over the picture unseen, where
/// they stood, so that they can still be searched and copied; a block stands in that text wherever
/// something was taken out. Pages with nothing to remove are carried over exactly as they were. Notes,
/// links and form fields that hold a removed word are taken out, and the word is struck from the
/// outline, the title and the other details a PDF keeps out of sight. Anything the PDF no longer
/// uses, such as an earlier draft of a page, is left behind too.
///
/// A PDF that still spells a removed word out somewhere no page shows it (in a part a page keeps but
/// never draws, or in a file kept inside the PDF) is not saved at all: that is said instead.
///
/// Only words that are text can be found. Words inside a picture, such as a scan, are not seen.
struct RedactPDF: EachFileTool {
    let info = ToolInfo(
        id: "redact-pdf", name: "Redact PDF", summary: "Black out words in a PDF and remove them for good.",
        group: .pdf, symbol: "text.redaction",
        words: ["censor", "black out", "hide", "remove", "names", "privacy", "confidential", "sanitize", "sensitive", "email", "phone", "blank"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Redact"
    let doing = "Redacting"
    // A PDF is held whole in memory while it is written again, and its pages are drawn large.
    let lanes = 4
    let options = [
        Option(
            key: "words", label: "Words to remove", kind: .text(prompt: "Words or phrases, with commas between"), start: "",
            hint: "Pages with something removed become pictures."
        ),
        Option(key: "emails", label: "Every email address", kind: .toggle, start: "no"),
        Option(key: "phones", label: "Every phone number", kind: .toggle, start: "no"),
        Option(key: "case", label: "Match capitals", kind: .toggle, start: "no"),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let wanted = try Wanted(job.settings)
        let name = input.lastPathComponent
        var document = try PDFFile.open(input)
        guard document.pageCount > 0 else { throw Problem("\(name) has no pages.") }
        guard !document.isEncrypted else { throw Problem("\(name) is protected by its owner, so nothing can be taken out of it.") }
        var bytes = try Data(contentsOf: input, options: .mappedIfSafe)
        var parts = try? PDFParts(bytes), spots = try? parts?.pages()
        if parts == nil || spots?.count != document.pageCount {
            // A PDF that cannot be read part by part is first written again by macOS, which can.
            guard let plain = document.dataRepresentation(), let again = PDFDocument(data: plain), again.pageCount == document.pageCount,
                  let read = try? PDFParts(plain), let found = try? read.pages(), found.count == again.pageCount, !read.isLocked
            else { throw Problem("\(name) could not be read well enough to take anything out of it.") }
            (bytes, document, parts, spots) = (plain, again, read, found)
        }
        guard let parts, let spots else { throw Problem("\(name) could not be read well enough to take anything out of it.") }
        let count = document.pageCount

        // What is to go from each page. An address or a number found once goes wherever else it is written.
        let texts = (0..<count).map { document.page(at: $0)?.string ?? "" }
        wanted.learn(from: texts)
        var found: [Int: [NSRange]] = [:], places = 0
        for (index, text) in texts.enumerated() {
            let ranges = wanted.ranges(in: text)
            guard !ranges.isEmpty else { continue }
            found[index] = ranges
            places += ranges.count
            wanted.took(ranges, from: text)
        }
        job.progress(0.05)

        // Each of those pages as a picture with its boxes on it and its other words over it, unseen.
        let drawn = NSMutableData()
        guard let consumer = CGDataConsumer(data: drawn), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw Problem("\(name) could not be redacted.")
        }
        let pages = found.keys.sorted()
        var covered: [Int: [CGRect]] = [:], shapes: [Int: PDFLayer.Shape] = [:]
        do {
            for (step, index) in pages.enumerated() {
                try job.check()
                try autoreleasepool {
                    guard let page = document.page(at: index), let ranges = found[index] else { return }
                    let shape = PDFLayer.Shape(page), text = texts[index] as NSString
                    let covers = try RedactPDF.boxes(for: ranges, on: page, number: index + 1)
                    let boxes = covers.flatMap { $0 }
                    let words = RedactPDF.words(on: page, text: text, without: ranges, under: covers, shape: shape)
                    let picture = try RedactPDF.picture(of: page, covering: boxes, shape: shape, number: index + 1)
                    var sheet = CGRect(origin: .zero, size: shape.size)
                    context.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &sheet, count: MemoryLayout<CGRect>.size)] as CFDictionary)
                    context.draw(picture, in: sheet)
                    context.saveGState()
                    MakeSearchable.lay(words, on: shape.size, in: context)
                    context.restoreGState()
                    context.endPDFPage()
                    covered[index] = boxes
                    shapes[index] = shape
                }
                job.progress(0.05 + 0.8 * Double(step + 1) / Double(pages.count))
            }
        } catch {
            context.closePDF()
            throw error
        }
        context.closePDF()

        // The file written again: those pages replaced, the rest as they were, and nothing left behind.
        let rebuild = Rebuild(parts, spots, wanted)
        let made: Data
        do {
            rebuild.sweep(covered)
            if !pages.isEmpty {
                let layer = try PDFParts(drawn as Data), sheets = try layer.pages()
                guard sheets.count == pages.count else { throw PDFParts.Unreadable() }
                for (sheet, index) in zip(sheets, pages) {
                    guard let shape = shapes[index] else { throw PDFParts.Unreadable() }
                    try rebuild.redraw(index, shape: shape, as: sheet, from: layer)
                }
                try rebuild.bring(from: layer)
            }
            try job.check()
            made = try rebuild.written(startingLike: bytes)
            try RedactPDF.prove(made, has: count, without: wanted)
        } catch let left as Left {
            throw Problem("\(name) still holds “\(left.words)” somewhere it cannot be taken out of, so no copy was made.")
        } catch is PDFParts.Unreadable {
            throw Problem("\(name) could not be read well enough to take anything out of it.")
        }
        job.progress(0.98)

        let place = job.place(like: input)
        let hidden = rebuild.cleared == 1 ? "1 hidden detail" : "\(rebuild.cleared) hidden details"
        if pages.isEmpty, rebuild.cleared == 0 {
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Nothing found")
        }
        do { try made.write(to: place) } catch { throw Problem("The new PDF could not be saved.") }
        job.progress(1)
        if pages.isEmpty { return Output(source: input, file: place, note: "Nothing on the pages, \(hidden) cleared") }
        let note = "\(places == 1 ? "1 place" : "\(places) places") covered on \(PDFPages.count(pages.count, "page", "pages"))"
        return Output(source: input, file: place, note: rebuild.cleared == 0 ? note : note + ", \(hidden) cleared")
    }

    /// Something that was to be removed and is still there.
    struct Left: Error {
        let words: String
    }

    // MARK: What to remove

    /// The words, addresses and numbers to take out, and a record of everything taken out so far.
    final class Wanted {
        private var patterns: [NSRegularExpression] = []
        private var learned: Set<String> = []
        private let emails: NSRegularExpression?
        private let phones: NSDataDetector?
        private let exact: Bool
        /// Every stretch of text taken out so far, with its spaces evened out, in small letters unless
        /// capitals matter.
        private(set) var taken: Set<String> = []

        init(_ settings: Settings) throws {
            exact = settings.flag("case")
            emails = settings.flag("emails") ? try? NSRegularExpression(pattern: "[A-Z0-9._%+-]+@[A-Z0-9-]+(\\.[A-Z0-9-]+)*\\.[A-Z]{2,}", options: [.caseInsensitive]) : nil
            phones = settings.flag("phones") ? try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue) : nil
            let typed = settings["words"].split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
            for words in typed where !words.isEmpty { add(words) }
            guard !patterns.isEmpty || emails != nil || phones != nil else {
                throw Problem("Type the words to remove, or switch on email addresses or phone numbers.")
            }
        }

        /// Adds words to look for as they are written, with spaces, a line's end or nothing at all
        /// between them: a PDF does not always say where one word ends and the next begins.
        private func add(_ words: String) {
            let pieces = words.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard !pieces.isEmpty, learned.insert(even(words)).inserted,
                  let made = try? NSRegularExpression(pattern: pieces.joined(separator: "\\s*"), options: exact ? [] : [.caseInsensitive])
            else { return }
            patterns.append(made)
        }

        /// Text with its spaces evened out, in small letters unless capitals matter.
        private func even(_ text: String) -> String {
            let joined = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return exact ? joined : joined.lowercased()
        }

        /// Takes every email address and phone number in the texts as words to look for from now on,
        /// so that one found in one place is also removed where it stands less plainly.
        func learn(from texts: [String]) {
            for text in texts {
                let whole = NSRange(location: 0, length: (text as NSString).length)
                var found = emails?.matches(in: text, range: whole).map(\.range) ?? []
                found += phones?.matches(in: text, range: whole).map(\.range) ?? []
                for range in found where range.length > 0 { add((text as NSString).substring(with: range)) }
            }
        }

        /// The stretches of a text to take out, in order, none running into the next.
        func ranges(in text: String) -> [NSRange] {
            let whole = NSRange(location: 0, length: (text as NSString).length)
            var found: [NSRange] = []
            for pattern in patterns { found += pattern.matches(in: text, range: whole).map(\.range) }
            found += emails?.matches(in: text, range: whole).map(\.range) ?? []
            found += phones?.matches(in: text, range: whole).map(\.range) ?? []
            var merged: [NSRange] = []
            for range in found.filter({ $0.length > 0 }).sorted(by: { $0.location < $1.location }) {
                if let last = merged.last, range.location <= last.location + last.length {
                    merged[merged.count - 1] = NSUnionRange(last, range)
                } else {
                    merged.append(range)
                }
            }
            return merged
        }

        func finds(in text: String) -> Bool { !ranges(in: text).isEmpty }

        /// Remembers what was taken out of a text.
        func took(_ ranges: [NSRange], from text: String) {
            for range in ranges { taken.insert(even((text as NSString).substring(with: range))) }
        }

        /// A text with everything to take out struck from it, or nil when there is nothing to strike.
        func struck(_ text: String) -> String? {
            let ranges = ranges(in: text)
            guard !ranges.isEmpty else { return nil }
            took(ranges, from: text)
            let changed = NSMutableString(string: text)
            for range in ranges.reversed() { changed.replaceCharacters(in: range, with: "\u{2588}\u{2588}\u{2588}\u{2588}") }
            return changed as String
        }

        /// Something taken out that this text still holds, if anything. Words of fewer than `least`
        /// letters are not looked for where a chance run of letters could be mistaken for them.
        func left(in text: String, least: Int = 1) -> String? {
            let here = even(text)
            return taken.first { $0.count >= least && here.contains($0) }
        }
    }

    // MARK: A page drawn again

    /// The boxes that cover what is to go from a page, on the page's own sheet: for each stretch of
    /// text, one for each line it runs over, a little larger than the letters.
    static func boxes(for ranges: [NSRange], on page: PDFPage, number: Int) throws -> [[CGRect]] {
        try ranges.map { range in
            let whole = page.selection(for: range)
            var lines = (whole?.selectionsByLine() ?? []).map { $0.bounds(for: page) }.filter { $0.width > 0.1 && $0.height > 0.1 }
            if lines.isEmpty, let all = whole?.bounds(for: page), all.width > 0.1, all.height > 0.1 { lines = [all] }
            guard !lines.isEmpty else {
                throw Problem("Something to remove on page \(number) could not be found on the page itself, so no copy was made.")
            }
            return lines.map { $0.insetBy(dx: -0.5, dy: -0.5) }
        }
    }

    /// What stands in the text where something was taken out.
    static let block = "\u{2588}"

    /// The words of a page that stay, each with where it stands as `MakeSearchable` lays words out:
    /// in shares of the page as it is seen. Letters that are taken out are left out, and what remains
    /// of a word on either side is kept as words of its own. A word that lies under a box is not kept
    /// either, whatever it says. Where something was taken out, a block the size of its box stands
    /// in the text, so that the line still reads on across the gap, and a copy of the text shows that
    /// something is missing there. `covers` are the boxes of each stretch in `ranges`.
    ///
    /// Places are asked for a stretch of the text at a time. (PDFKit's place for a single letter by
    /// its number does not count the ends of lines that the text itself has, so it goes wrong after
    /// the first line.)
    static func words(on page: PDFPage, text: NSString, without ranges: [NSRange], under covers: [[CGRect]], shape: PDFLayer.Shape) -> [MakeSearchable.Word] {
        let gone = NSMutableIndexSet()
        for range in ranges { gone.add(in: range) }
        let boxes = covers.flatMap { $0 }, starts = Dictionary(zip(ranges.map(\.location), covers), uniquingKeysWith: { first, _ in first })
        let back = shape.onto.inverted(), size = shape.size
        var words: [MakeSearchable.Word] = [], start: Int?
        func place(_ range: NSRange) -> CGRect? {
            guard let box = page.selection(for: range)?.bounds(for: page), box.width > 0.1, box.height > 0.1 else { return nil }
            return box
        }
        func share(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x / size.width, y: y / size.height) }
        func level(_ seen: CGRect) -> (CGPoint, CGPoint, CGPoint) { (share(seen.minX, seen.minY), share(seen.maxX, seen.minY), share(seen.minX, seen.maxY)) }

        func end(_ stop: Int) {
            guard let first = start else { return }
            start = nil
            let range = NSRange(location: first, length: stop - first)
            guard let box = place(range) else { return }
            let hidden = boxes.contains { cover in
                let shared = cover.intersection(box)
                return cover.contains(CGPoint(x: box.midX, y: box.midY)) || (!shared.isNull && shared.width * shared.height > 0.5 * box.width * box.height)
            }
            if hidden { return }
            let seen = box.applying(back)
            var corners = level(seen)
            // Writing that runs up or down the page is laid along its own line.
            if range.length > 1, seen.height > 2 * seen.width,
               let from = place(NSRange(location: first, length: 1))?.applying(back), let to = place(NSRange(location: stop - 1, length: 1))?.applying(back) {
                corners = to.midY > from.midY
                    ? (share(seen.maxX, seen.minY), share(seen.maxX, seen.maxY), share(seen.minX, seen.minY))
                    : (share(seen.minX, seen.maxY), share(seen.minX, seen.minY), share(seen.maxX, seen.maxY))
            }
            words.append(MakeSearchable.Word(text: text.substring(with: range), bottomLeft: corners.0, bottomRight: corners.1, topLeft: corners.2))
        }

        for index in 0..<text.length {
            let blank = Unicode.Scalar(text.character(at: index)).map { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) } ?? false
            if blank || gone.contains(index) {
                end(index)
                for cover in starts[index] ?? [] {
                    let corners = level(cover.applying(back))
                    words.append(MakeSearchable.Word(text: block, bottomLeft: corners.0, bottomRight: corners.1, topLeft: corners.2))
                }
            } else if start == nil {
                start = index
            }
        }
        end(text.length)
        return words
    }

    /// A page as a picture, as it is seen but without its notes and form fields, with black boxes
    /// drawn into it. What was under a box is not in the picture at all.
    static func picture(of page: PDFPage, covering boxes: [CGRect], shape: PDFLayer.Shape, number: Int) throws -> CGImage {
        // Sharp enough to read and to print, but no more than 4000 dots along the longer side.
        let dots = min(200, 4000 * 72 / max(shape.size.width, shape.size.height, 1))
        page.displaysAnnotations = false
        guard let plain = PDFToImages.picture(of: page, dots: Double(dots)), let canvas = CGContext(
            data: nil, width: plain.width, height: plain.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw Problem("Page \(number) is too large to draw again.") }
        canvas.interpolationQuality = .none
        canvas.draw(plain, in: CGRect(x: 0, y: 0, width: plain.width, height: plain.height))
        let back = shape.onto.inverted()
        let across = CGFloat(plain.width) / shape.size.width, up = CGFloat(plain.height) / shape.size.height
        canvas.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        for box in boxes {
            let seen = box.applying(back)
            // Whole dots only, so that no dot at a box's edge is left half covered.
            canvas.fill(CGRect(x: seen.minX * across, y: seen.minY * up, width: seen.width * across, height: seen.height * up).integral)
        }
        guard let exact = canvas.makeImage() else { throw Problem("Page \(number) is too large to draw again.") }

        // A page of writing is kept dot for dot. A page that is mostly photograph would take many times
        // the room that way, so it is kept as a JPEG instead.
        guard let data = canvas.data else { return exact }
        let raw = NSData(bytesNoCopy: data, length: canvas.bytesPerRow * canvas.height, freeWhenDone: false)
        let packed = NSMutableData()
        guard let squeezed = try? raw.compressed(using: .zlib), let target = CGImageDestinationCreateWithData(packed, UTType.jpeg.identifier as CFString, 1, nil)
        else { return exact }
        CGImageDestinationAddImage(target, exact, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(target), squeezed.length > 2 * packed.length, let provider = CGDataProvider(data: packed),
              let photo = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return exact }
        return photo
    }

    // MARK: Strings as a PDF writes them

    /// The bytes a string in a PDF stands for, from how it is written: in brackets with its escapes, or
    /// as pairs of hex digits.
    static func bytes(of raw: Data) -> [UInt8] {
        let written = [UInt8](raw)
        guard let first = written.first else { return [] }
        var out: [UInt8] = []
        if first == 0x3C {
            var high: UInt8?
            for byte in written.dropFirst() {
                guard let digit = UInt8(String(UnicodeScalar(byte)), radix: 16) else { continue }
                if let top = high {
                    out.append(top << 4 | digit)
                    high = nil
                } else {
                    high = digit
                }
            }
            if let top = high { out.append(top << 4) }
            return out
        }
        var at = 1
        let end = written.last == 0x29 ? written.count - 1 : written.count
        while at < end {
            let byte = written[at]
            at += 1
            guard byte == 0x5C, at < end else {
                out.append(byte)
                continue
            }
            let next = written[at]
            at += 1
            switch next {
            case 0x6E: out.append(0x0A)
            case 0x72: out.append(0x0D)
            case 0x74: out.append(0x09)
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0C)
            case 0x0D:
                if at < end, written[at] == 0x0A { at += 1 }
            case 0x0A: break
            case 0x30...0x37:
                var value = Int(next - 0x30), digits = 1
                while digits < 3, at < end, (0x30...0x37).contains(written[at]) {
                    value = value * 8 + Int(written[at] - 0x30)
                    at += 1
                    digits += 1
                }
                out.append(UInt8(value & 0xFF))
            default: out.append(next)
            }
        }
        return out
    }

    /// What a string in a PDF says, when it is one a person could read: nil for a date and for bytes
    /// that are no writing at all, such as a checksum or a table of colours.
    static func text(of raw: Data) -> String? {
        let bytes = bytes(of: raw)
        if bytes.starts(with: [0xFE, 0xFF]) { return String(bytes: bytes.dropFirst(2), encoding: .utf16BigEndian) }
        if bytes.starts(with: [0xFF, 0xFE]) { return String(bytes: bytes.dropFirst(2), encoding: .utf16LittleEndian) }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(bytes: bytes.dropFirst(3), encoding: .utf8) }
        guard !bytes.isEmpty, !bytes.contains(where: { $0 < 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }) else { return nil }
        if bytes.starts(with: [0x44, 0x3A]), bytes.dropFirst(2).prefix(4).allSatisfy({ (0x30...0x39).contains($0) }) { return nil }
        return String(bytes: bytes, encoding: .isoLatin1)
    }

    /// A text as a PDF writes it when it may hold any letter at all.
    static func string(_ text: String) -> Data {
        var hex = "<FEFF"
        for unit in text.utf16 { hex += String(format: "%04X", unit) }
        return Data((hex + ">").utf8)
    }

    /// The writing in the drawing instructions of a page, a form or a note, with and without spaces
    /// between its pieces: what a simple search of the instructions would turn up.
    static func shown(in data: Data) -> (joined: String, spaced: String) {
        let bytes = [UInt8](data)
        var pieces: [[UInt8]] = [], at = 0
        while at < bytes.count {
            switch bytes[at] {
            case 0x25:
                while at < bytes.count, bytes[at] != 0x0A, bytes[at] != 0x0D { at += 1 }
            case 0x28:
                let start = at
                var open = 0
                while at < bytes.count {
                    let byte = bytes[at]
                    at += 1
                    if byte == 0x5C { at += 1 } else if byte == 0x28 { open += 1 } else if byte == 0x29 {
                        open -= 1
                        if open == 0 { break }
                    }
                }
                pieces.append(RedactPDF.bytes(of: Data(bytes[start..<min(at, bytes.count)])))
            case 0x3C where at + 1 < bytes.count && bytes[at + 1] != 0x3C:
                let start = at
                while at < bytes.count, bytes[at] != 0x3E { at += 1 }
                pieces.append(RedactPDF.bytes(of: Data(bytes[start..<at])))
            case 0x3C:
                at += 2
            default:
                at += 1
            }
        }
        let texts = pieces.map { String(bytes: $0, encoding: .isoLatin1) ?? "" }
        return (texts.joined(), texts.joined(separator: " "))
    }

    // MARK: Proving it

    /// Opens the new PDF afresh and throws if anything that was taken out can still be read in it: on a
    /// page, in a note or a form field, in the outline or in its details.
    static func prove(_ made: Data, has count: Int, without wanted: Wanted) throws {
        guard let check = PDFDocument(data: made), check.pageCount == count, !check.isLocked else { throw PDFParts.Unreadable() }
        func look(_ text: String?) throws {
            if let text, let left = wanted.left(in: text) { throw Left(words: left) }
        }
        for index in 0..<count {
            guard let page = check.page(at: index) else { throw PDFParts.Unreadable() }
            try look(page.string)
            for note in page.annotations {
                for text in [note.contents, note.widgetStringValue, note.fieldName, note.userName, note.url?.absoluteString] { try look(text) }
            }
        }
        func walk(_ entry: PDFOutline?, _ depth: Int) throws {
            guard let entry, depth < 32 else { return }
            try look(entry.label)
            for index in 0..<entry.numberOfChildren { try walk(entry.child(at: index), depth + 1) }
        }
        try walk(check.outlineRoot, 0)
        for value in (check.documentAttributes ?? [:]).values {
            if let text = value as? String { try look(text) }
            for text in value as? [String] ?? [] { try look(text) }
        }
    }

    // MARK: The file written again

    /// Writes a PDF again part by part: the pages that were drawn again in place of the old ones, every
    /// other part that is still in use exactly as it was, and nothing that is no longer in use. So the
    /// instructions, letters and pictures of a replaced page are not in the new file at all.
    final class Rebuild {
        private let parts: PDFParts
        private let spots: [PDFParts.Page]
        private let wanted: Wanted
        /// The numbers of parts that are not carried over; whatever points at one stops pointing.
        private var dropped: Set<Int> = []
        /// Parts whose entry is written differently, and parts that are new.
        private var replaced: [Int: PDFValue] = [:]
        private var added: [Int: (value: PDFValue, data: Data?)] = [:]
        /// The notes that stay on a page that lost some.
        private var notes: [Int: [PDFValue]] = [:]
        private var next: Int
        private var moved: [Int: Int] = [:], waiting: [Int] = []
        private var visiting: Set<Int> = []
        private var redrawn = false
        /// How many notes, form fields and other things out of sight had a word taken out of them.
        private(set) var cleared = 0

        init(_ parts: PDFParts, _ spots: [PDFParts.Page], _ wanted: Wanted) {
            self.parts = parts
            self.spots = spots
            self.wanted = wanted
            next = parts.free
        }

        // MARK: Notes, form fields and details

        /// Decides which notes, links and form fields go: any that hold a word to remove, and any that
        /// lie over a box on a page that is drawn again (`covered`: the boxes of each such page).
        func sweep(_ covered: [Int: [CGRect]]) {
            // The details kept as a sheet of XML, which say again what the title and author are.
            for number in 1..<parts.free {
                guard let part = try? parts.object(number), let facts = part.value.table, let data = part.data,
                      facts["Type"]?.isName == "Metadata" || facts["Subtype"]?.isName == "XML",
                      let plain = try? parts.unpacked(facts, data)
                else { continue }
                let sheet = String(decoding: plain, as: UTF8.self), ranges = wanted.ranges(in: sheet)
                guard !ranges.isEmpty else { continue }
                wanted.took(ranges, from: sheet)
                dropped.insert(number)
                cleared += 1
            }
            // Form fields, from the top: one that holds a word goes, with everything under it.
            if let catalog = parts.resolved(parts.trailer["Root"])?.table, let form = parts.resolved(catalog["AcroForm"])?.table {
                var walked: Set<Int> = []
                for field in parts.resolved(form["Fields"])?.items ?? [] { walk(field, gone: false, &walked) }
            }
            // Notes, links and fields, page by page.
            for (index, spot) in spots.enumerated() {
                guard let items = parts.resolved(spot.facts["Annots"])?.items else { continue }
                var kept: [PDFValue] = []
                for item in items {
                    var number: Int?
                    if case .ref(let pointed, _) = item { number = pointed }
                    if let number, dropped.contains(number) { continue }
                    guard let facts = parts.resolved(item)?.table else { continue }
                    visiting = number.map { [$0] } ?? []
                    var gone = holds(.table(facts), 0)
                    if gone { cleared += 1 }
                    if !gone, let boxes = covered[index], let place = Rebuild.box(parts.resolved(facts["Rect"])) {
                        gone = boxes.contains { $0.intersects(place) }
                    }
                    if gone, let number { dropped.insert(number) }
                    if !gone { kept.append(item) }
                }
                if kept.count != items.count || covered[index] != nil { notes[index] = kept }
            }
            // What answers a note that is gone, or opens from it, goes with it.
            var grew = true
            while grew {
                grew = false
                for (index, spot) in spots.enumerated() {
                    let items = notes[index] ?? parts.resolved(spot.facts["Annots"])?.items ?? []
                    let kept = items.filter { item in
                        guard let facts = parts.resolved(item)?.table else { return true }
                        for key in ["IRT", "Parent"] {
                            guard case .ref(let pointed, _)? = facts[key], dropped.contains(pointed) else { continue }
                            if case .ref(let number, _) = item { dropped.insert(number) }
                            return false
                        }
                        return true
                    }
                    if kept.count != items.count {
                        notes[index] = kept
                        grew = true
                    }
                }
            }
            for (index, kept) in notes where replaced[spots[index].number] == nil {
                var page = spots[index].facts
                page["Annots"] = kept.isEmpty ? nil : .array(kept)
                replaced[spots[index].number] = .table(page)
            }
        }

        /// Marks a form field as gone if it holds a word to remove, and everything under a field that is gone.
        private func walk(_ field: PDFValue, gone above: Bool, _ walked: inout Set<Int>) {
            guard case .ref(let number, _) = field, walked.insert(number).inserted, let facts = parts.resolved(field)?.table else { return }
            var gone = above
            if !gone {
                gone = ["V", "DV", "RV", "T", "TU", "TM"].contains { key in
                    visiting = [number]
                    return holds(facts[key], 0)
                }
                if gone { cleared += 1 }
            }
            if gone { dropped.insert(number) }
            for kid in parts.resolved(facts["Kids"])?.items ?? [] { walk(kid, gone: gone, &walked) }
        }

        /// The entries of a note that lead away from it, to the page it is on or to another note.
        private static let away: Set<String> = ["P", "Parent", "Popup", "IRT", "Kids", "Dest", "StructParent", "OC"]
        /// Kinds of part that hold no writing of the PDF's own, only how letters and colours are drawn.
        private static let drawing: Set<String> = ["Font", "FontDescriptor", "CMap", "Encoding", "XObject", "Pattern", "Shading", "ExtGState", "Halftone", "Mask"]

        /// Whether anything a note or a field says, or shows, holds a word to remove.
        private func holds(_ value: PDFValue?, _ depth: Int) -> Bool {
            guard let value, depth < 24 else { return false }
            switch value {
            case .text(let raw):
                guard let text = RedactPDF.text(of: raw), wanted.finds(in: text) else { return false }
                wanted.took(wanted.ranges(in: text), from: text)
                return true
            case .array(let items):
                return items.contains { holds($0, depth + 1) }
            case .table(let table):
                return table.keys.contains { !Rebuild.away.contains($0) && holds(table[$0], depth + 1) }
            case .ref(let number, _):
                guard visiting.insert(number).inserted, let part = try? parts.object(number) else { return false }
                let facts = part.value.table, kind = facts?["Type"]?.isName ?? ""
                if ["Page", "Pages", "Catalog", "Font", "FontDescriptor"].contains(kind) { return false }
                // How a note or a field looks is drawn by instructions of its own, which spell out what it says.
                if let facts, let data = part.data, facts["Subtype"]?.isName != "Image", let plain = try? parts.unpacked(facts, data) {
                    let shown = RedactPDF.shown(in: plain)
                    for text in [shown.joined, shown.spaced] where wanted.finds(in: text) {
                        wanted.took(wanted.ranges(in: text), from: text)
                        return true
                    }
                }
                return holds(part.value, depth + 1)
            default:
                return false
            }
        }

        /// A rectangle from the four numbers a PDF writes one as.
        private static func box(_ value: PDFValue?) -> CGRect? {
            guard let sides = value?.items?.compactMap({ item -> Double? in
                if case .number(let digits) = item { return Double(digits) }
                return nil
            }), sides.count == 4 else { return nil }
            return CGRect(x: min(sides[0], sides[2]), y: min(sides[1], sides[3]), width: abs(sides[2] - sides[0]), height: abs(sides[3] - sides[1]))
        }

        // MARK: Pages drawn again

        private func add(_ value: PDFValue, _ data: Data? = nil) -> Int {
            added[next] = (value, data)
            next += 1
            return next - 1
        }

        /// What a drawing points at (letters, pictures) comes along under new numbers, once each.
        private func carried(_ value: PDFValue) -> PDFValue {
            switch value {
            case .ref(let number, _):
                if moved[number] == nil {
                    moved[number] = next
                    next += 1
                    waiting.append(number)
                }
                return .ref(moved[number] ?? 0, 0)
            case .array(let items):
                return .array(items.map(carried))
            case .table(let table):
                var copy = PDFTable()
                for key in table.keys { copy[key] = table[key].map(carried) }
                return .table(copy)
            default:
                return value
            }
        }

        /// Puts the picture of a page, with its unseen words, in place of everything the page drew.
        /// The page keeps its number, its size and its turn, so that links to it still lead to it.
        func redraw(_ index: Int, shape: PDFLayer.Shape, as sheet: PDFParts.Page, from layer: PDFParts) throws {
            guard case .ref(let number, _)? = sheet.facts["Contents"], let content = try? layer.object(number),
                  let facts = content.value.table, let data = content.data
            else { throw PDFParts.Unreadable() }
            var form = PDFTable()
            form["Type"] = .name("XObject")
            form["Subtype"] = .name("Form")
            form["BBox"] = .array([0, 0, shape.size.width, shape.size.height].map { .number(Rebuild.digits($0)) })
            form["Resources"] = carried(layer.resolved(sheet.resources) ?? .table(PDFTable()))
            for key in ["Filter", "DecodeParms"] { form[key] = facts[key].map(carried) }
            let picture = add(.table(form), data)
            let onto = shape.onto
            let words = "q " + [onto.a, onto.b, onto.c, onto.d, onto.tx, onto.ty].map(Rebuild.digits).joined(separator: " ") + " cm /Redacted Do Q"
            let drawing = add(.table(PDFTable()), Data(words.utf8))

            let spot = spots[index]
            var page = spot.facts
            // The page's small picture of itself, and the notes an app may have left about what was on
            // it, would give away what is now covered.
            for key in ["Thumb", "B", "PieceInfo", "Metadata", "StructParents"] { page[key] = nil }
            var pictures = PDFTable(), resources = PDFTable()
            pictures["Redacted"] = .ref(picture, 0)
            resources["XObject"] = .table(pictures)
            page["Contents"] = .ref(drawing, 0)
            page["Resources"] = .table(resources)
            if let kept = notes[index] { page["Annots"] = kept.isEmpty ? nil : .array(kept) }
            replaced[spot.number] = .table(page)
            redrawn = true
        }

        /// Brings over everything the new drawings point at.
        func bring(from layer: PDFParts) throws {
            while let number = waiting.popLast() {
                let part = try layer.object(number)
                added[moved[number] ?? 0] = (carried(part.value), part.data)
            }
        }

        private static func digits(_ value: CGFloat) -> String {
            var text = String(format: "%.4f", Double(value))
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            return text == "-0" ? "0" : text
        }

        // MARK: Writing

        /// A part as it goes into the new file: with nothing pointing at a part that is gone, and with
        /// any word to remove struck from what it says.
        private func cleaned(_ value: PDFValue) -> PDFValue {
            switch value {
            case .text(let raw):
                guard let text = RedactPDF.text(of: raw), let struck = wanted.struck(text) else { return value }
                cleared += 1
                return .text(RedactPDF.string(struck))
            case .array(let items):
                return .array(items.filter { item in
                    if case .ref(let number, _) = item { return !dropped.contains(number) }
                    return true
                }.map(cleaned))
            case .table(let table):
                // How letters are drawn is told in words of its own, which are not the PDF's writing.
                if let kind = table["Type"]?.isName, Rebuild.drawing.contains(kind) { return value }
                if table["Registry"] != nil, table["Ordering"] != nil { return value }
                var copy = PDFTable()
                for key in table.keys {
                    if case .ref(let number, _)? = table[key], dropped.contains(number) { continue }
                    copy[key] = table[key].map(cleaned)
                }
                return .table(copy)
            default:
                return value
            }
        }

        /// The whole new file. `old` gives the line a PDF starts with.
        func written(startingLike old: Data) throws -> Data {
            guard case .ref(let root, _)? = parts.trailer["Root"], var catalog = try parts.object(root).value.table else { throw PDFParts.Unreadable() }
            if redrawn {
                // The list of what each stretch of a page means points into pages as they were written,
                // and a page that is now a picture has no such stretches.
                catalog["StructTreeRoot"] = nil
                catalog["MarkInfo"] = nil
            }
            replaced[root] = .table(catalog)

            var bodies: [Int: Data] = [:], queue = [root]
            if case .ref(let info, _)? = parts.trailer["Info"] { queue.append(info) }
            func gather(_ value: PDFValue) {
                switch value {
                case .ref(let number, _): if bodies[number] == nil, !dropped.contains(number) { queue.append(number) }
                case .array(let items): items.forEach(gather)
                case .table(let table): table.keys.forEach { key in table[key].map(gather) }
                default: break
                }
            }
            while let number = queue.popLast() {
                guard bodies[number] == nil, !dropped.contains(number) else { continue }
                let value: PDFValue, data: Data?
                if let new = added[number] {
                    (value, data) = new
                } else if let changed = replaced[number] {
                    (value, data) = (cleaned(changed), nil)
                } else {
                    let part = try parts.object(number)
                    if case .null = part.value, part.data == nil { continue }
                    (value, data) = (cleaned(part.value), part.data)
                    if let data, let facts = part.value.table { try search(facts, data) }
                }
                if let data, var facts = value.table {
                    facts["Length"] = .number(String(data.count))
                    var body = PDFValue.table(facts).written
                    body.append(Data("\nstream\n".utf8))
                    body.append(data)
                    body.append(Data("\nendstream".utf8))
                    bodies[number] = body
                } else {
                    bodies[number] = value.written
                }
                gather(value)
            }

            // The line a PDF starts with, then every part, then the table that says where each one is.
            var out = Data()
            let first = old.prefix(16).split(whereSeparator: { $0 == 0x0A || $0 == 0x0D }).first.map { Data($0) } ?? Data()
            out.append(first.starts(with: Data("%PDF-".utf8)) ? first : Data("%PDF-1.7".utf8))
            out.append(Data([0x0A, 0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]))
            var places: [(number: Int, generation: Int, offset: Int)] = []
            for number in bodies.keys.sorted() {
                let generation = added[number] == nil ? parts.generation(of: number) : 0
                places.append((number, generation, out.count))
                out.append(Data("\(number) \(generation) obj\n".utf8))
                out.append(bodies[number] ?? Data())
                out.append(Data("\nendobj\n".utf8))
            }
            let start = out.count
            var table = "xref\n0 1\n0000000000 65535 f \n", at = 0
            for run in PDFLayer.runs(places.map(\.number)) {
                table += "\(run.first) \(run.count)\n"
                for place in places[at..<(at + run.count)] { table += String(format: "%010d %05d n \n", place.offset, place.generation) }
                at += run.count
            }
            var trailer = PDFTable()
            trailer["Size"] = .number(String((places.last?.number ?? 0) + 1))
            for key in ["Root", "ID"] { trailer[key] = parts.trailer[key] }
            trailer["Info"] = parts.trailer["Info"].map(cleaned)
            out.append(Data(table.utf8))
            out.append(Data("trailer\n".utf8))
            out.append(PDFValue.table(trailer).written)
            out.append(Data("\nstartxref\n\(start)\n%%EOF\n".utf8))
            return out
        }

        /// Looks through a stream that is carried over for anything that was taken out and is spelled
        /// out in it all the same, and throws if it is there: in the drawing instructions of a page or
        /// a form, where a page's own text did not show it, or in a file or a script kept inside the PDF.
        private func search(_ facts: PDFTable, _ data: Data) throws {
            let kind = facts["Subtype"]?.isName ?? ""
            // Pictures, letter shapes, colour tables and the like are not writing.
            if kind == "Image" || facts["Length1"] != nil || facts["Length2"] != nil || facts["Length3"] != nil || facts["N"] != nil { return }
            if facts["FunctionType"] != nil || facts["ShadingType"] != nil || ["CMap", "XRef", "ObjStm"].contains(facts["Type"]?.isName ?? "") { return }
            if ["Type1C", "CIDFontType0C", "OpenType"].contains(kind) { return }
            guard !wanted.taken.isEmpty, let plain = try? parts.unpacked(facts, data) else { return }
            let shown = RedactPDF.shown(in: plain)
            for text in [shown.joined, shown.spaced] {
                if let left = wanted.left(in: text, least: 4) { throw Left(words: left) }
            }
            // Anything but drawing instructions is read as it stands, in the two ways a PDF spells text.
            if kind == "Form" || facts["PatternType"] != nil || facts.keys.allSatisfy({ ["Length", "Filter", "DecodeParms"].contains($0) }) { return }
            let wide = Data(plain.count % 2 == 0 ? plain : plain.dropLast())
            for text in [String(bytes: plain, encoding: .isoLatin1), String(data: wide, encoding: .utf16BigEndian)] {
                if let text, let left = wanted.left(in: text, least: 4) { throw Left(words: left) }
            }
        }
    }
}
