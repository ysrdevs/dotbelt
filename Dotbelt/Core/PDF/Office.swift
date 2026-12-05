import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Word, PowerPoint and Excel files as PDFs, with no program but macOS's own. The reader behind Quick
/// Look turns each file into a web page with its pictures beside it, and `WebPDF` prints that page:
/// a Word file on the paper asked for, a PowerPoint file one slide to a page in the slides' own
/// shape, and an Excel file a sheet at a time, shrunk or turned on its side or split into several
/// pages across when it is too wide.
///
/// What a Word file says and Quick Look leaves out is read from the file itself and put back: where
/// its links lead, and where it starts a new page. Everything is made in a temporary folder that is
/// removed again, and nothing is ever asked of the internet.
enum Office {
    enum Kind {
        case word, slides, sheets
    }

    private static let known: [(kind: Kind, endings: [String], names: [String])] = [
        (.word, ["docx", "doc"], ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc"]),
        (.slides, ["pptx", "ppt"], ["org.openxmlformats.presentationml.presentation", "com.microsoft.powerpoint.ppt"]),
        (.sheets, ["xlsx", "xls"], ["org.openxmlformats.spreadsheetml.sheet", "com.microsoft.excel.xls"]),
    ]

    /// The kinds of file read here.
    static let types: [UTType] = known.flatMap(\.names).compactMap { UTType($0) }

    /// Which of the three a file is, going by its name. Nil when it is none of them.
    static func kind(of url: URL) -> Kind? {
        let ending = url.pathExtension.lowercased(), type = url.kind
        return known.first { entry in
            entry.endings.contains(ending) || entry.names.contains { UTType($0).map { type?.conforms(to: $0) == true } ?? false }
        }?.kind
    }

    /// Thrown when macOS's reader makes nothing of a file.
    struct Unread: Error {}

    /// Saves an Office file as a PDF at `place` and gives back how many pages it took. `title` is
    /// what the PDF is called inside. When it fails or is stopped, nothing is left at `place`.
    static func save(
        _ input: URL, as kind: Kind, to place: URL, paper: CGSize, margin: CGFloat, title: String, for job: Job? = nil
    ) throws -> Int {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Dotbelt-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stopped = { () -> Bool in
            do { try job?.check() } catch { return true }
            return false
        }
        let page = try preview(input, in: folder, stopped: stopped)
        job?.progress(0.15)
        let room = CGSize(width: paper.width - 2 * margin, height: paper.height - 2 * margin)
        var plan: [String: Any] = ["title": title, "zoom": 1 / WebPDF.shrink, "room": [Double(room.width), Double(room.height)], "paper": [Double(paper.width), Double(paper.height), Double(margin)]]

        func put(_ page: URL, _ script: String, to place: URL, from start: Double, to end: Double) throws -> Int {
            let facts = (try? JSONSerialization.data(withJSONObject: plan)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let request = WebPDF.Request(
                source: page, reach: .folder(page.deletingLastPathComponent()), paper: paper, margin: margin,
                script: "const plan = \(facts);\n" + tidying + script
            )
            return try WebPDF.save(request, to: place, progress: { job?.progress(start + (end - start) * $0) }, stopped: stopped).pages
        }

        switch kind {
        case .word:
            if let notes = WordNotes(input, stopped: stopped) {
                plan["links"] = notes.links.map { ["address": $0.address, "words": $0.words] }
                plan["pictures"] = notes.pictures.map { ["address": $0.address, "number": $0.number] as [String: Any] }
                plan["drawings"] = notes.drawings
                plan["breaks"] = notes.breaks
            }
            return try put(page, wordScript, to: place, from: 0.15, to: 1)
        case .slides:
            return try put(page, slidesScript, to: place, from: 0.15, to: 1)
        case .sheets:
            let sheets = Office.sheets(page)
            guard !sheets.isEmpty else { throw Problem("\(input.lastPathComponent) has nothing on its sheets.") }
            if sheets.count == 1 { return try put(sheets[0].page, sheetScript, to: place, from: 0.15, to: 1) }
            // Each sheet is printed by itself, so that a wide one can lie on its side beside an upright
            // one, and then they are bound into one PDF with a contents entry for each.
            var parts: [(name: String, pages: PDFDocument)] = []
            for (index, sheet) in sheets.enumerated() {
                let part = folder.appendingPathComponent("sheet-\(index).pdf")
                let share = 0.8 / Double(sheets.count)
                _ = try put(sheet.page, sheetScript, to: part, from: 0.15 + share * Double(index), to: 0.15 + share * Double(index + 1))
                guard let pages = PDFDocument(url: part) else { throw Problem("The PDF could not be saved.") }
                parts.append((sheet.name, pages))
            }
            return try bind(parts, to: place, title: title)
        }
    }

    // MARK: Quick Look

    /// Has macOS's Office reader turn a file into a web page inside `folder`, and gives back the page.
    private static func preview(_ input: URL, in folder: URL, stopped: () -> Bool) throws -> URL {
        try run("/usr/bin/qlmanage", ["-p", "-o", folder.path, input.path], stopped: stopped)
        let made = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .first { $0.pathExtension == "qlpreview" }?.appendingPathComponent("Preview.html")
        guard let made, FileManager.default.fileExists(atPath: made.path) else { throw Unread() }
        return made
    }

    /// Runs one of macOS's own programs and waits for it to end. A program that takes too long, or
    /// is no longer wanted, is ended.
    private static func run(_ path: String, _ arguments: [String], limit: TimeInterval = 120, stopped: () -> Bool) throws {
        let program = Process(), done = DispatchSemaphore(value: 0)
        program.executableURL = URL(fileURLWithPath: path)
        program.arguments = arguments
        program.standardInput = FileHandle.nullDevice
        program.standardOutput = FileHandle.nullDevice
        program.standardError = FileHandle.nullDevice
        program.terminationHandler = { _ in done.signal() }
        do { try program.run() } catch { return }
        let deadline = Date().addingTimeInterval(limit)
        while done.wait(timeout: .now() + 0.05) == .timedOut {
            let halted = stopped()
            guard halted || Date() > deadline else { continue }
            program.terminate()
            done.wait()
            if halted { throw Stopped() }
            return
        }
    }

    // MARK: Excel

    /// The sheets of a workbook as Quick Look made them, in order: each one's name and its own page.
    /// A workbook of one sheet is a single page; one of several is a page of tabs with a page for
    /// each sheet beside it. Sheets with nothing on them are left out.
    private static func sheets(_ page: URL) -> [(name: String, page: URL)] {
        guard let text = (try? Data(contentsOf: page)).map({ String(decoding: $0, as: UTF8.self) }) else { return [] }
        func filled(_ sheet: URL) -> Bool {
            (try? Data(contentsOf: sheet)).map { String(decoding: $0, as: UTF8.self).range(of: "<td", options: .caseInsensitive) != nil } ?? false
        }
        var found: [(name: String, page: URL)] = []
        let tab = try? NSRegularExpression(pattern: #"class="TabHeader">([^<]*)</div>\s*<a href="([^"]+)""#)
        for match in tab?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            guard let name = Range(match.range(at: 1), in: text), let file = Range(match.range(at: 2), in: text) else { continue }
            let sheet = page.deletingLastPathComponent().appendingPathComponent(String(text[file]))
            // Only a page beside this one: a name that climbs out of the folder is not followed.
            guard sheet.deletingLastPathComponent().standardizedFileURL == page.deletingLastPathComponent().standardizedFileURL, filled(sheet) else { continue }
            found.append((plain(String(text[name])), sheet))
        }
        if found.isEmpty, tab?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil, filled(page) { found = [("", page)] }
        return found
    }

    /// The words of a scrap of a web page, with its few written-out signs made plain again.
    private static func plain(_ text: String) -> String {
        var out = text
        for (written, sign) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: written, with: sign)
        }
        return out
    }

    /// Binds the PDFs of a workbook's sheets into one, with an entry for each sheet in its contents.
    private static func bind(_ parts: [(name: String, pages: PDFDocument)], to place: URL, title: String) throws -> Int {
        let whole = PDFDocument(), contents = PDFOutline()
        for part in parts {
            let first = whole.pageCount
            for index in 0..<part.pages.pageCount {
                guard let page = part.pages.page(at: index)?.copy() as? PDFPage else { continue }
                whole.insert(page, at: whole.pageCount)
            }
            guard let page = whole.page(at: first), first < whole.pageCount else { continue }
            let entry = PDFOutline()
            entry.label = part.name
            entry.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .mediaBox).maxY))
            contents.insertChild(entry, at: contents.numberOfChildren)
        }
        if contents.numberOfChildren > 0 { whole.outlineRoot = contents }
        whole.documentAttributes = [PDFDocumentAttribute.titleAttribute: title, PDFDocumentAttribute.creatorAttribute: Look.name]
        // The sheets' own PDFs are kept in hand until the whole is written: a page does not keep its PDF alive.
        let saved = withExtendedLifetime(parts) { whole.pageCount > 0 && whole.write(to: place) }
        guard saved else {
            try? FileManager.default.removeItem(at: place)
            throw Problem("The PDF could not be saved.")
        }
        return whole.pageCount
    }

    // MARK: What is done to the page before it is printed

    /// For every kind: the PDF is called after the file, and each link's address is trimmed of the
    /// spaces and the instructions to Word that Quick Look leaves on the end of it.
    private static let tidying = #"""
    const style = text => {
        const made = document.createElement('style');
        made.textContent = text;
        (document.head || document.documentElement).appendChild(made);
    };
    if (plan.title) document.title = plan.title;
    for (const link of document.querySelectorAll('a[href]')) {
        let address = link.getAttribute('href').trim();
        const extra = address.indexOf(' \\');
        if (extra > 0) address = address.slice(0, extra).trim();
        link.setAttribute('href', address);
    }

    """#

    /// Word. Quick Look draws a sheet of paper of its own round the words; that is taken away, so
    /// that the words fill the paper asked for, a pixel to a point. A picture too large for the page
    /// is made to fit it. Then what the file itself said is put back: each place a page ends, the
    /// right address on every link, a link on any run of words or picture that lost its own.
    private static let wordScript = #"""
    for (const picture of document.images) {
        const wide = picture.offsetWidth, tall = picture.offsetHeight;
        const fit = Math.min(plan.room[0] / wide, plan.room[1] / tall);
        if (wide > 0 && tall > 0 && fit < 1) {
            picture.style.setProperty('width', Math.floor(wide * fit) + 'px', 'important');
            picture.style.setProperty('height', Math.floor(tall * fit) + 'px', 'important');
        }
    }
    style('html { zoom: ' + plan.zoom + '; } body { margin: 0 !important; } body > div { width: auto !important; min-height: 0 !important; padding: 0 !important; overflow: visible !important; }');

    // A page break or the end of a section comes through as the old sign for a new page, which a
    // web page takes for a space. Each is taken out and a real new page started in its place. When
    // there are exactly as many as the file itself has breaks, the file is believed about which of
    // its sections carry straight on without one.
    const breaks = plan.breaks || [], feeds = [], gaps = [];
    const reader = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    for (let node = reader.nextNode(); node; node = reader.nextNode()) if (node.nodeValue.includes('\f')) feeds.push(node);
    for (let node of feeds) {
        for (let at = node.nodeValue.indexOf('\f'); at >= 0; at = node.nodeValue.indexOf('\f')) {
            node = node.splitText(at);
            node.nodeValue = node.nodeValue.slice(1);
            const gap = document.createElement('span');
            node.parentNode.insertBefore(gap, node);
            gaps.push(gap);
        }
    }
    gaps.forEach((gap, index) => {
        const kind = gaps.length === breaks.length ? breaks[index] : 'before';
        if (!kind) return;
        gap.style.display = 'block';
        if (kind === 'before') gap.style.breakBefore = 'page'; else gap.style.breakAfter = 'page';
    });

    const squeezed = text => text.replace(/[\s ​]+/g, ' ').trim();
    const linked = Array.from(document.querySelectorAll('a[href]')), taken = new Set(), lost = [];
    for (const link of plan.links || []) {
        const wanted = squeezed(link.words);
        if (!wanted) continue;
        const found = linked.find(anchor => !taken.has(anchor) && squeezed(anchor.textContent) === wanted);
        if (found) {
            taken.add(found);
            found.setAttribute('href', link.address);
        } else {
            lost.push(link);
        }
    }
    if (lost.length) {
        // The words of the page, end to end, with where each piece of them is.
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        const pieces = [];
        let all = '';
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
            if (node.parentElement.closest('a[href], style, script')) continue;
            pieces.push({ node: node, start: all.length, length: node.nodeValue.length });
            all += node.nodeValue;
        }
        const spans = [];
        let from = 0;
        for (const link of lost) {
            let at = all.indexOf(link.words, from);
            if (at < 0) at = all.indexOf(link.words);
            if (at < 0 || spans.some(span => at < span.end && span.start < at + link.words.length)) continue;
            spans.push({ start: at, end: at + link.words.length, address: link.address });
            from = at + link.words.length;
        }
        // From the last backwards, so that cutting a piece in two does not move what is still to do.
        spans.sort((a, b) => b.start - a.start);
        for (const span of spans) {
            for (let index = pieces.length - 1; index >= 0; index--) {
                const piece = pieces[index];
                const start = Math.max(span.start, piece.start) - piece.start, end = Math.min(span.end, piece.start + piece.length) - piece.start;
                if (start >= end) continue;
                if (end < piece.node.nodeValue.length) piece.node.splitText(end);
                const words = start > 0 ? piece.node.splitText(start) : piece.node;
                const anchor = document.createElement('a');
                anchor.setAttribute('href', span.address);
                words.parentNode.insertBefore(anchor, words);
                anchor.appendChild(words);
            }
        }
    }
    const pictures = Array.from(document.images);
    if (pictures.length === plan.drawings) {
        for (const link of plan.pictures || []) {
            const picture = pictures[link.number];
            if (!picture || picture.closest('a[href]')) continue;
            const anchor = document.createElement('a');
            anchor.setAttribute('href', link.address);
            picture.parentNode.insertBefore(anchor, picture);
            anchor.appendChild(picture);
        }
    }
    """#

    /// PowerPoint. Every slide gets a page of its own, and the paper is the size of a slide.
    private static let slidesScript = #"""
    const slide = document.querySelector('div.slide');
    const size = slide ? [slide.offsetWidth, slide.offsetHeight] : [0, 0];
    style('html { zoom: ' + plan.zoom + '; } body { margin: 0 !important; background: none !important; } div.slide { margin: 0 !important; -webkit-box-shadow: none !important; break-after: page; break-inside: avoid; }');
    if (size[0] > 20 && size[1] > 20) return [size[0], size[1], 0];
    """#

    /// Excel. A sheet that fits across the paper is printed at its own size. A wider one is shrunk
    /// to fit, to seven tenths at the least; wider still, the paper is turned on its side and the
    /// sheet shrunk to fit that, to half size at the least. A sheet too wide even for that is cut
    /// into pages across, as few as keep it at about six tenths of its size or more, each with an
    /// even share of the columns and all of the rows. The grid between the cells is printed, as it
    /// is shown.
    private static let sheetScript = #"""
    style('body { margin: 0 !important; } .showGridlines, .showGridlines td, .showGridlines th { border: thin solid #d2d2df; } tr { break-inside: avoid; }');
    const table = document.querySelector('table.worksheet') || document.querySelector('table');
    const width = table ? table.offsetWidth : document.documentElement.scrollWidth;
    const upright = plan.room[0], turned = plan.paper[1] - 2 * plan.paper[2];

    // Cuts the table into `count` tables of about the same width, each with its share of the
    // columns, and says how wide the widest came out.
    const cut = count => {
        const columns = Array.from(table.querySelectorAll('col'));
        const widths = columns.map(column => parseFloat(column.style.width) || column.offsetWidth || 64);
        const fill = most => {
            const bands = [];
            let first = 0, sum = 0;
            widths.forEach((wide, index) => {
                if (index > first && sum + wide > most) {
                    bands.push([first, index, sum]);
                    first = index;
                    sum = 0;
                }
                sum += wide;
            });
            bands.push([first, widths.length, sum]);
            return bands;
        };
        // Columns do not divide evenly, so each share is given a little more room until they all fit.
        let most = widths.reduce((sum, wide) => sum + wide, 0) / count, bands = fill(most), widest = 0;
        for (let tries = 0; tries < 20 && bands.length > count; tries++) {
            most *= 1.03;
            bands = fill(most);
        }
        if (bands.length < 2) return width;
        // Which column every cell starts in, counting those that cells joined from the rows above cover.
        const rows = Array.from(table.rows), covered = [];
        const placed = rows.map(row => {
            const cells = [];
            let column = 0;
            for (const cell of Array.from(row.cells)) {
                while (covered[column] > 0) column++;
                cells.push({ cell: cell, column: column, across: cell.colSpan });
                for (let step = 0; step < cell.colSpan; step++) covered[column + step] = cell.rowSpan;
                column += cell.colSpan;
            }
            for (let index = 0; index < covered.length; index++) if (covered[index] > 0) covered[index]--;
            return cells;
        });
        bands.forEach((band, number) => {
            const part = table.cloneNode(false);
            part.style.width = band[2] + 'px';
            if (number > 0) part.style.breakBefore = 'page';
            for (const column of columns.slice(band[0], band[1])) part.appendChild(column.cloneNode(true));
            const body = document.createElement('tbody');
            rows.forEach((row, index) => {
                const line = row.cloneNode(false);
                for (const item of placed[index]) {
                    if (item.column < band[0] || item.column >= band[1]) continue;
                    item.cell.colSpan = Math.min(item.across, band[1] - item.column);
                    line.appendChild(item.cell);
                }
                body.appendChild(line);
            });
            part.appendChild(body);
            table.parentNode.insertBefore(part, table);
            widest = Math.max(widest, band[2]);
        });
        table.remove();
        return widest;
    };

    let scale = 1, sideways = false;
    if (width > upright) {
        if (upright / width >= 0.7) {
            scale = upright / width;
        } else if (turned / width >= 0.5) {
            sideways = true;
            scale = Math.min(1, turned / width);
        } else {
            sideways = true;
            scale = Math.min(1, turned / (table ? cut(Math.ceil(width * 0.6 / turned)) : width));
        }
    }
    // A hair under, so that a sheet exactly as wide as the paper is not taken for one too wide.
    document.documentElement.style.zoom = plan.zoom * scale * 0.995;
    if (sideways) return [plan.paper[1], plan.paper[0], plan.paper[2]];
    """#
}

/// What a Word file says that the page Quick Look makes of it may not: where its links lead, and where
/// its pages end. Read from the file itself, which is a zip of XML parts. Only the newer kind of Word
/// file (.docx) can be read this way.
struct WordNotes {
    struct Link: Equatable {
        var address: String
        var words: String
    }

    /// The links on words, in the order they come.
    var links: [Link] = []
    /// The links on pictures: where each leads, and which picture it is on, counting from 0.
    var pictures: [(address: String, number: Int)] = []
    /// How many pictures the file has.
    var drawings = 0
    /// For each place a page break or the end of a section is written, in order: "before" where a new
    /// page starts at that spot, "after" where one starts after the paragraph, "" where none does.
    var breaks: [String] = []

    /// Nil when the file is not a Word file of the newer kind, or cannot be opened.
    init?(_ file: URL, stopped: () -> Bool = { false }) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        let start = (try? handle.read(upToCount: 4)) ?? Data()
        try? handle.close()
        // A zip starts with these four bytes; the older kind of Word file does not.
        guard start == Data([0x50, 0x4B, 0x03, 0x04]) else { return nil }
        func part(_ name: String) -> Data? {
            guard let data = try? WordNotes.unzip(file, name, stopped: stopped), !data.isEmpty else { return nil }
            return data
        }
        guard let words = part("word/document.xml") else { return nil }
        let ties = TieReader()
        if let data = part("word/_rels/document.xml.rels") {
            let parser = XMLParser(data: data)
            parser.delegate = ties
            parser.parse()
        }
        let reader = Reader(ties.targets)
        let parser = XMLParser(data: words)
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        guard parser.parse() else { return nil }
        self = reader.finished()
    }

    private init() {}

    /// One part of a zip, as bytes. macOS's own unzip writes it out, and nothing is put on the disk.
    private static func unzip(_ file: URL, _ name: String, stopped: () -> Bool) throws -> Data? {
        let program = Process(), pipe = Pipe()
        program.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        program.arguments = ["-p", file.path, name]
        program.standardInput = FileHandle.nullDevice
        program.standardError = FileHandle.nullDevice
        program.standardOutput = pipe
        do { try program.run() } catch { return nil }
        var data = Data()
        // No part of a Word file that is worth reading is larger than this.
        let most = 256 << 20
        while let piece = try? pipe.fileHandleForReading.read(upToCount: 1 << 16), !piece.isEmpty {
            data.append(piece)
            if data.count > most || stopped() {
                program.terminate()
                program.waitUntilExit()
                if stopped() { throw Stopped() }
                return nil
            }
        }
        program.waitUntilExit()
        return program.terminationStatus == 0 ? data : nil
    }

    /// Where a link written as a field leads: `HYPERLINK "address" \l "place" \o "tip"`. Nil when
    /// the field is not a link.
    static func address(field: String) -> String? {
        var words: [String] = [], word = "", quoted = false, any = false
        for letter in field {
            if letter == "\"" {
                quoted.toggle()
                any = true
            } else if letter.isWhitespace, !quoted {
                if any || !word.isEmpty { words.append(word) }
                word = ""
                any = false
            } else {
                word.append(letter)
            }
        }
        if any || !word.isEmpty { words.append(word) }
        guard words.first?.uppercased() == "HYPERLINK" else { return nil }
        var address = "", spot = "", index = 1
        while index < words.count {
            let word = words[index]
            if word.hasPrefix("\\") {
                // \l names a place in the page; \o, \t and \m come with something that is not the address.
                if word.lowercased() == "\\l", index + 1 < words.count { spot = words[index + 1] }
                if ["\\l", "\\o", "\\t", "\\m"].contains(word.lowercased()) { index += 1 }
            } else if address.isEmpty {
                address = word
            }
            index += 1
        }
        if !spot.isEmpty { address += "#" + spot }
        return address.isEmpty ? nil : address
    }

    /// Reads which address each numbered tie of a Word file leads to.
    private final class TieReader: NSObject, XMLParserDelegate {
        var targets: [String: String] = [:]

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            guard name == "Relationship", let id = attributes["Id"], let target = attributes["Target"], attributes["Type"]?.hasSuffix("/hyperlink") == true else { return }
            targets[id] = target
        }
    }

    /// Reads the words of a Word file for its links and page breaks.
    private final class Reader: NSObject, XMLParserDelegate {
        private let targets: [String: String]
        private var notes = WordNotes()
        /// The parts being read, outermost first.
        private var path: [String] = []
        /// The links being read: where each leads, its words so far, and how deep it began (0 for one
        /// written as a field).
        private var open: [(address: String?, words: String, depth: Int)] = []
        /// The fields being read: the instruction so far, and whether it turned out to be a link.
        private var fields: [(instruction: String, linked: Bool)] = []
        private var inWords = false, inInstruction = false
        /// How deep the stand-in for something newer began, while inside one: it says again what was
        /// already said.
        private var standIn: Int?
        private var drawing: Int?
        private var sections: [String] = [], ends: [Int] = [], section: String?

        init(_ targets: [String: String]) { self.targets = targets }

        func finished() -> WordNotes {
            // How a section ends is said by the one after it: on a new page, or straight on.
            for (index, at) in ends.enumerated() {
                let next = index + 1 < sections.count ? sections[index + 1] : "nextPage"
                notes.breaks[at] = ["continuous", "nextColumn"].contains(next) ? "" : "after"
            }
            return notes
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            path.append(name)
            guard standIn == nil else { return }
            func value(_ key: String) -> String? { attributes.first { $0.key == key || $0.key.hasSuffix(":" + key) }?.value }
            switch name {
            case "Fallback":
                standIn = path.count
            case "hyperlink":
                var address = value("id").flatMap { targets[$0] }
                if let spot = value("anchor"), !spot.isEmpty, let whole = address { address = whole + "#" + spot }
                open.append((address, "", path.count))
            case "fldSimple":
                open.append((WordNotes.address(field: value("instr") ?? ""), "", path.count))
            case "fldChar":
                switch value("fldCharType") {
                case "begin":
                    fields.append(("", false))
                case "separate":
                    guard let last = fields.indices.last, let address = WordNotes.address(field: fields[last].instruction) else { break }
                    fields[last].linked = true
                    open.append((address, "", 0))
                case "end":
                    guard let field = fields.popLast(), field.linked, let at = open.lastIndex(where: { $0.depth == 0 }) else { break }
                    keep(open.remove(at: at))
                default:
                    break
                }
            case "instrText":
                inInstruction = true
            case "t":
                inWords = true
            case "drawing":
                drawing = notes.drawings
                notes.drawings += 1
                if let address = open.last?.address, !address.isEmpty { notes.pictures.append((address, notes.drawings - 1)) }
            case "hlinkClick":
                guard let drawing, let address = value("id").flatMap({ targets[$0] }), !notes.pictures.contains(where: { $0.number == drawing }) else { break }
                notes.pictures.append((address, drawing))
            case "br":
                if value("type") == "page" { notes.breaks.append("before") }
            case "sectPr":
                let parent = path.dropLast().last
                guard parent == "pPr" || parent == "body" else { break }
                section = "nextPage"
                if parent == "pPr" {
                    ends.append(notes.breaks.count)
                    notes.breaks.append("")
                }
            case "type":
                if section != nil, path.dropLast().last == "sectPr", let kind = value("val") { section = kind }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { path.removeLast() }
            if let depth = standIn {
                if depth == path.count { standIn = nil }
                return
            }
            switch name {
            case "hyperlink", "fldSimple":
                if let at = open.lastIndex(where: { $0.depth == path.count }) { keep(open.remove(at: at)) }
            case "t":
                inWords = false
            case "instrText":
                inInstruction = false
            case "drawing":
                drawing = nil
            case "sectPr":
                if let kind = section, ["pPr", "body"].contains(path.dropLast().last ?? "") {
                    sections.append(kind)
                    section = nil
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard standIn == nil else { return }
            if inWords { for index in open.indices { open[index].words += string } }
            if inInstruction, let last = fields.indices.last { fields[last].instruction += string }
        }

        private func keep(_ link: (address: String?, words: String, depth: Int)) {
            guard let address = link.address, !address.isEmpty, !link.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            notes.links.append(Link(address: address, words: link.words))
        }
    }
}
