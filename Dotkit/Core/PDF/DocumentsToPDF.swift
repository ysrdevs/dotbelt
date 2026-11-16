import AppKit
import Foundation
import UniformTypeIdentifiers
import WebKit

/// Saves written documents as PDF: Word (.docx, .doc), RTF, RTFD, OpenDocument text (.odt), plain text,
/// Markdown and web pages (.html). The words are set on real pages with margins, as many as they need.
/// Fonts, bold and italic, sizes, colours, lists and tables are kept as well as macOS reads them, and
/// so are the pictures and links of RTFD, Markdown and web pages. macOS does not read the pictures or
/// the links in a Word file (the linked words stay, as plain words), nor what a Word or OpenDocument
/// file says about its own paper, headers, footers, footnotes and columns. Nothing is ever fetched
/// from the internet: a picture in a web page that is not on this Mac is left out.
struct DocumentsToPDF: EachFileTool {
    let info = ToolInfo(
        id: "documents-to-pdf", name: "Documents to PDF", summary: "Save Word, text and web documents as PDF.",
        group: .pdf, symbol: "doc.text.fill",
        words: ["word", "docx", "doc", "rtf", "rtfd", "odt", "txt", "markdown", "md", "html", "convert", "export", "print"]
    )
    let accepts: [UTType] = [.rtf, .rtfd, .html, .plainText] + [DocumentsToPDF.word, DocumentsToPDF.oldWord, DocumentsToPDF.open, DocumentsToPDF.markdown].compactMap { UTType($0) }
    let verb = "Convert"
    let doing = "Converting"

    /// macOS reads web pages on the main thread only. A job started on the main thread itself, with web
    /// pages in it, therefore takes its files in turn: side by side, the other lanes would wait for a
    /// main thread that is waiting for them.
    func lanes(for job: Job) -> Int {
        Thread.isMainThread && job.inputs.contains(where: DocumentsToPDF.isWeb) ? 1 : 0
    }

    let options = [
        Option(key: "paper", label: "Paper", kind: .pick([("a4", "A4"), ("letter", "Letter")]), start: "a4"),
        Option(key: "margin", label: "Margins", kind: .pick([("narrow", "Narrow"), ("normal", "Normal"), ("wide", "Wide")]), start: "normal"),
    ]

    private static let word = "org.openxmlformats.wordprocessingml.document", oldWord = "com.microsoft.word.doc"
    private static let open = "org.oasis-open.opendocument.text", markdown = "net.daringfireball.markdown"

    /// The size of a sheet of paper, in points.
    static func paper(_ name: String) -> CGSize {
        name == "letter" ? CGSize(width: 612, height: 792) : CGSize(width: 595, height: 842)
    }

    /// The white left round the words, in points: half an inch, an inch, or an inch and a half.
    static func margin(_ name: String) -> CGFloat {
        name == "narrow" ? 36 : (name == "wide" ? 108 : 72)
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let paper = DocumentsToPDF.paper(job.settings["paper"]), margin = DocumentsToPDF.margin(job.settings["margin"])
        let room = CGSize(width: paper.width - 2 * margin, height: paper.height - 2 * margin)
        // An RTFD document is a folder with its words in a file called TXT.rtf and its pictures beside
        // it. Handed that file from inside one, the whole document is what is meant.
        var document = input
        let home = input.deletingLastPathComponent()
        if input.lastPathComponent == "TXT.rtf", home.pathExtension.lowercased() == "rtfd" { document = home }
        let words = try DocumentsToPDF.read(document, room: room)
        guard words.length > 0 else { throw Problem("\(document.lastPathComponent) is empty.") }
        try job.check()
        job.progress(0.3)
        let place = job.place(like: document, "pdf")
        do {
            let pages = try DocumentsToPDF.write(words, to: place, paper: paper, margin: margin, title: document.deletingPathExtension().lastPathComponent, for: job)
            return Output(source: input, file: place, note: PDFPages.count(pages, "page", "pages"))
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
    }

    // MARK: Reading

    /// The document as words with their fonts, colours and pictures, ready to be set on pages whose
    /// room for words is `room`.
    static func read(_ input: URL, room: CGSize) throws -> NSAttributedString {
        let name = input.lastPathComponent, ending = input.pathExtension.lowercased()
        let kind = input.kind
        func isKind(_ identifier: String) -> Bool { UTType(identifier).map { kind?.conforms(to: $0) == true } ?? false }
        guard FileManager.default.fileExists(atPath: input.path) else { throw Problem("\(name) is not there any more.") }

        let words: NSAttributedString
        if isWeb(input) {
            words = try web(input)
        } else if isKind(markdown) || ending == "md" || ending == "markdown" {
            words = MarkdownWords.words(try text(input), beside: input.deletingLastPathComponent())
        } else {
            var type: NSAttributedString.DocumentType?
            if kind?.conforms(to: .rtfd) == true || ending == "rtfd" { type = .rtfd }
            else if kind?.conforms(to: .rtf) == true { type = .rtf }
            else if isKind(word) || ending == "docx" { type = .officeOpenXML }
            else if isKind(oldWord) || ending == "doc" { type = .docFormat }
            else if isKind(open) || ending == "odt" { type = .openDocument }
            if let type {
                guard let read = try? NSAttributedString(url: input, options: [.documentType: type], documentAttributes: nil) else {
                    throw Problem("\(name) could not be read. It may be damaged, or not the kind of document its name says.")
                }
                words = read
            } else if kind == nil || kind?.conforms(to: .text) == true {
                // Plain text keeps its columns: every letter the same width.
                let font = NSFont(name: "Menlo-Regular", size: 10) ?? .userFixedPitchFont(ofSize: 10) ?? .systemFont(ofSize: 10)
                words = NSAttributedString(string: try text(input), attributes: [.font: font])
            } else {
                throw Problem("\(name) is not a document this can read.")
            }
        }
        return fitted(words, room: room)
    }

    static func isWeb(_ input: URL) -> Bool {
        input.kind?.conforms(to: .html) == true || ["html", "htm"].contains(input.pathExtension.lowercased())
    }

    /// The words of a text file, whichever way its letters are stored.
    private static func text(_ input: URL) throws -> String {
        guard let data = try? Data(contentsOf: input) else { throw Problem("\(input.lastPathComponent) could not be read.") }
        if let text = String(data: data, encoding: .utf8) { return text }
        var guessed: NSString?
        if NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &guessed, usedLossyConversion: nil) != 0, let guessed {
            return guessed as String
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Makes links look like links, gives lists their bullets and numbers, and makes pictures too
    /// large for the page small enough to fit it.
    private static func fitted(_ words: NSAttributedString, room: CGSize) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: words)
        marked(out)
        let all = NSRange(location: 0, length: out.length)
        out.enumerateAttribute(.link, in: all) { value, range, _ in
            guard value != nil, out.attribute(.underlineStyle, at: range.location, effectiveRange: nil) == nil else { return }
            out.addAttributes([.foregroundColor: NSColor(srgbRed: 0.05, green: 0.3, blue: 0.75, alpha: 1), .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        }
        out.enumerateAttribute(.attachment, in: all) { value, _, _ in
            guard let picture = value as? NSTextAttachment else { return }
            var size = picture.bounds.size
            if size.width <= 0 || size.height <= 0 {
                size = picture.image?.size ?? picture.fileWrapper?.regularFileContents.flatMap { NSImage(data: $0)?.size } ?? .zero
            }
            guard size.width > 0, size.height > 0 else { return }
            // A little is kept back, so that a picture as tall as the page still fits on it with its line.
            let scale = min(room.width / size.width, (room.height - 24) / size.height, 1)
            if scale < 1 || picture.bounds.isEmpty { picture.bounds = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale) }
        }
        return out
    }

    /// Writes the bullets and numbers of lists in among the words. macOS no longer keeps them there:
    /// it leaves them to be drawn by the window the words are shown in, and a page has no window.
    private static func marked(_ out: NSMutableAttributedString) {
        let string = out.string as NSString
        var items: [(range: NSRange, marker: String, depth: Int)] = [], counts: [ObjectIdentifier: Int] = [:]
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byParagraphs, .substringNotRequired]) { _, range, whole, _ in
            guard range.length > 0, let style = out.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let list = style.textLists.last
            else { return }
            let number = counts[ObjectIdentifier(list)] ?? list.startingItemNumber
            counts[ObjectIdentifier(list)] = number + 1
            items.append((whole, list.marker(forItemNumber: number), style.textLists.count))
        }
        // From the end backwards, so that what is put in does not move what is still to be done.
        for item in items.reversed() {
            var range = item.range
            // Older documents do hold a marker of their own, between two tabs: it makes way for the new one.
            let start = string.substring(with: NSRange(location: range.location, length: min(range.length, 14)))
            if start.hasPrefix("\t"), let second = start.dropFirst().firstIndex(of: "\t") {
                let length = start.distance(from: start.startIndex, to: second) + 1
                out.deleteCharacters(in: NSRange(location: range.location, length: length))
                range.length -= length
            }
            guard range.length > 0, let old = out.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
                  let style = old.mutableCopy() as? NSMutableParagraphStyle
            else { continue }
            let indent = CGFloat(item.depth) * 22
            style.textLists = []
            style.headIndent = indent
            style.firstLineHeadIndent = indent - 16
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            out.addAttribute(.paragraphStyle, value: style, range: range)
            var look = out.attributes(at: range.location, effectiveRange: nil)
            look[.link] = nil
            look[.attachment] = nil
            out.insert(NSAttributedString(string: item.marker + "\t", attributes: look), at: range.location)
        }
    }

    // MARK: Web pages

    /// Lets a web page have the files beside it and nothing from anywhere else.
    private final class OnlyThisMac: NSObject, WebResourceLoadDelegate {
        func webView(
            _ sender: WebView!, resource identifier: Any!, willSend request: URLRequest!, redirectResponse: URLResponse!,
            from dataSource: WebDataSource!
        ) -> URLRequest! {
            guard let url = request?.url, url.isFileURL || url.scheme == "data" || url.scheme == "about" else { return nil }
            return request
        }
    }

    private static func web(_ input: URL) throws -> NSAttributedString {
        guard var data = try? Data(contentsOf: input) else { throw Problem("\(input.lastPathComponent) could not be read.") }
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.baseURL: input, .timeout: 30.0]
        // A page that does not say how its letters are stored is nearly always UTF-8 today.
        if String(data: data, encoding: .utf8) != nil { options[.textEncodingName] = "utf-8" }
        // A picture that is not on this Mac would show as an empty box, so it is taken out. Bytes are
        // read one letter each, which leaves every other byte of the page as it was.
        if let page = String(data: data, encoding: .isoLatin1) {
            let pattern = #"<img\b[^>]*?\bsrc\s*=\s*["']?\s*(?:[a-z][a-z0-9+.-]*:)?//[^>]*>"#
            let local = #"<img\b[^>]*?\bsrc\s*=\s*["']?\s*file:[^>]*>"#
            var kept = ""
            var rest = Substring(page)
            while let found = rest.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                kept += rest[..<found.lowerBound]
                if rest[found].range(of: local, options: [.regularExpression, .caseInsensitive]) != nil { kept += rest[found] }
                rest = rest[found.upperBound...]
            }
            data = (kept + rest).data(using: .isoLatin1) ?? data
        }
        // macOS reads web pages on the main thread only.
        let guardian = OnlyThisMac()
        options[.webResourceLoadDelegate] = guardian
        let page = data, how = options
        let read = try onMain { () -> NSAttributedString? in
            withExtendedLifetime(guardian) { NSAttributedString(html: page, options: how, documentAttributes: nil) }
        }
        guard let read else { throw Problem("\(input.lastPathComponent) could not be read as a web page.") }
        return read
    }

    private final class Held<Value>: @unchecked Sendable {
        let lock = NSLock()
        var value: Value?
        var left = false
    }

    /// Runs `work` on the main thread and gives back what it made. On the main thread already, it just
    /// runs. From another thread it waits for the main thread, but not for ever: if the main thread is
    /// busy for a minute, it gives up with a plain reason rather than hang.
    static func onMain<Value>(_ work: @escaping () throws -> Value) throws -> Value {
        if Thread.isMainThread { return try work() }
        let held = Held<Result<Value, Error>>(), done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            held.lock.lock()
            let left = held.left
            held.lock.unlock()
            if left { return }
            let result = Result { try work() }
            held.lock.lock()
            held.value = result
            held.lock.unlock()
            done.signal()
        }
        if done.wait(timeout: .now() + 60) == .timedOut {
            held.lock.lock()
            held.left = true
            let late = held.value
            held.lock.unlock()
            guard let late else { throw Problem("The Mac was too busy to read the web page. Try again.") }
            return try late.get()
        }
        held.lock.lock()
        defer { held.lock.unlock() }
        guard let result = held.value else { throw Problem("The web page could not be read.") }
        return try result.get()
    }

    // MARK: Pages

    /// Sets the words on pages and saves them as a PDF. Gives back how many pages it took.
    static func write(
        _ words: NSAttributedString, to place: URL, paper: CGSize, margin: CGFloat, title: String, for job: Job? = nil
    ) throws -> Int {
        let storage = NSTextStorage(attributedString: words), layout = NSLayoutManager()
        layout.backgroundLayoutEnabled = false
        layout.allowsNonContiguousLayout = false
        storage.addLayoutManager(layout)
        let room = CGSize(width: paper.width - 2 * margin, height: paper.height - 2 * margin)
        var sheet = CGRect(origin: .zero, size: paper)
        let facts = [kCGPDFContextTitle: title, kCGPDFContextCreator: Look.name] as CFDictionary
        guard room.width > 20, room.height > 20, let context = CGContext(place as CFURL, mediaBox: &sheet, facts) else {
            throw Problem("The PDF could not be saved.")
        }
        // Links are made to work here, a place to click for each stretch of linked words. The words are
        // told nothing of it, or macOS would make each link a second time as it draws them.
        var links: [(range: NSRange, url: URL)] = []
        let whole = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.link, in: whole) { value, range, _ in
            guard let url = (value as? URL) ?? (value as? String).flatMap({ URL(string: $0) }),
                  let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme)
            else { return }
            links.append((range, url))
        }
        storage.removeAttribute(.link, range: whole)
        var pages = 0, empty = 0
        let total = layout.numberOfGlyphs
        // The layout draws through AppKit, with the page's top left as its starting corner.
        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        do {
            while true {
                try job?.check()
                let container = NSTextContainer(size: room)
                container.lineFragmentPadding = 0
                layout.addTextContainer(container)
                let glyphs = layout.glyphRange(for: container)
                // Something that fits on no page at all would otherwise make empty pages for ever.
                empty = glyphs.length == 0 ? empty + 1 : 0
                if empty > 1 { break }
                context.beginPDFPage(nil)
                if glyphs.length > 0 {
                    context.saveGState()
                    context.translateBy(x: margin, y: paper.height - margin)
                    context.scaleBy(x: 1, y: -1)
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = graphics
                    // Words with no colour of their own are black, whatever the app's own look.
                    let draw = {
                        layout.drawBackground(forGlyphRange: glyphs, at: .zero)
                        layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
                    }
                    if let light = NSAppearance(named: .aqua) { light.performAsCurrentDrawingAppearance(draw) } else { draw() }
                    NSGraphicsContext.restoreGraphicsState()
                    context.restoreGState()
                    let letters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                    for link in links {
                        let part = NSIntersectionRange(link.range, letters)
                        guard part.length > 0 else { continue }
                        let linked = layout.glyphRange(forCharacterRange: part, actualCharacterRange: nil)
                        layout.enumerateEnclosingRects(forGlyphRange: linked, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { box, _ in
                            context.setURL(link.url as CFURL, for: CGRect(x: margin + box.minX, y: paper.height - margin - box.maxY, width: box.width, height: box.height))
                        }
                    }
                }
                context.endPDFPage()
                pages += 1
                job?.progress(0.3 + 0.7 * Double(NSMaxRange(glyphs)) / Double(max(total, 1)))
                if NSMaxRange(glyphs) >= total { break }
            }
        } catch {
            context.closePDF()
            throw error
        }
        context.closePDF()
        guard pages > 0, place.bytes > 0 else { throw Problem("The PDF could not be saved.") }
        return pages
    }
}

/// Turns Markdown into words with fonts: headings, bold and italic, lists, quotes, code, tables, links
/// and pictures that are on this Mac. macOS reads the Markdown; this gives each part its look.
enum MarkdownWords {
    private static let body: CGFloat = 11

    private static func face(_ size: CGFloat, bold: Bool = false, italic: Bool = false, code: Bool = false) -> NSFont {
        let base = (code ? NSFont(name: "Menlo-Regular", size: size) : NSFont(name: "HelveticaNeue", size: size)) ?? .systemFont(ofSize: size)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        return traits.isEmpty ? base : (NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: size) ?? base)
    }

    /// `beside` is the folder the file is in, where its pictures are looked for.
    static func words(_ source: String, beside: URL) -> NSAttributedString {
        let how = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: true, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: source, options: how) else {
            return NSAttributedString(string: source, attributes: [.font: face(body)])
        }
        let out = NSMutableAttributedString()
        let grey = NSColor(white: 0.45, alpha: 1), faint = NSColor(white: 0.93, alpha: 1)
        var block: [Int] = [], begun: Set<Int> = [], tables: [Int: NSTextTable] = [:]
        var style = NSParagraphStyle.default, size = body, strong = false, fixed = false, quoted = false

        for run in parsed.runs {
            let parts = run.presentationIntent?.components ?? []
            let key = parts.map(\.identity)
            var text = String(parsed[run.range].characters)
            if key != block {
                // A new paragraph, heading, list item or table cell.
                if out.length > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: face(size, code: fixed), .paragraphStyle: style])) }
                block = key
                let made = NSMutableParagraphStyle()
                made.paragraphSpacing = 7
                (size, strong, fixed, quoted) = (body, false, false, false)
                var depth = 0, indent: CGFloat = 0, marker: String?
                for (index, part) in parts.enumerated() {
                    switch part.kind {
                    case .header(let level):
                        size = [24, 19, 16, 14, 12, 11][min(max(level, 1), 6) - 1]
                        strong = true
                        made.paragraphSpacingBefore = out.length > 0 ? size * 0.6 : 0
                    case .orderedList, .unorderedList:
                        depth += 1
                    case .listItem(let ordinal):
                        // Only the first paragraph of an item gets its bullet or number.
                        if marker == nil, depth == 0, begun.insert(part.identity).inserted {
                            var numbered = false
                            if index + 1 < parts.count, case .orderedList = parts[index + 1].kind { numbered = true }
                            marker = numbered ? "\(ordinal)." : "\u{2022}"
                        }
                    case .blockQuote:
                        indent += 18
                        quoted = true
                    case .codeBlock:
                        fixed = true
                        made.paragraphSpacing = 0
                    case .table(let columns):
                        let table = tables[part.identity] ?? {
                            let table = NSTextTable()
                            table.numberOfColumns = columns.count
                            table.collapsesBorders = true
                            return table
                        }()
                        tables[part.identity] = table
                        var row = 0, column = 0
                        for inner in parts[..<index] {
                            if case .tableRow(let number) = inner.kind { row = number }
                            if case .tableCell(let number) = inner.kind { column = number }
                            if case .tableHeaderRow = inner.kind { strong = true }
                        }
                        let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                        cell.setBorderColor(NSColor(white: 0.6, alpha: 1))
                        cell.setWidth(0.5, type: .absoluteValueType, for: .border)
                        cell.setWidth(4, type: .absoluteValueType, for: .padding)
                        made.textBlocks = [cell]
                        made.paragraphSpacing = 0
                        if column < columns.count {
                            made.alignment = columns[column].alignment == .right ? .right : (columns[column].alignment == .center ? .center : .left)
                        }
                    default:
                        break
                    }
                }
                if depth > 0 {
                    indent += CGFloat(depth) * 18
                    made.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
                    made.headIndent = indent
                    made.firstLineHeadIndent = marker == nil ? indent : indent - 14
                    made.paragraphSpacing = 3
                } else {
                    made.headIndent = indent
                    made.firstLineHeadIndent = indent
                }
                if case .thematicBreak? = parts.first?.kind {
                    // A line across the page: an empty box as wide as the page, with only its top edge drawn.
                    let rule = NSTextTable()
                    rule.numberOfColumns = 1
                    let box = NSTextTableBlock(table: rule, startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1)
                    box.setValue(100, type: .percentageValueType, for: .width)
                    box.setBorderColor(grey)
                    box.setWidth(0.75, type: .absoluteValueType, for: .border, edge: .minY)
                    made.textBlocks = [box]
                    style = made
                    out.append(NSAttributedString(string: " ", attributes: [.font: face(3), .paragraphStyle: made]))
                    continue
                }
                style = made
                if let marker { out.append(NSAttributedString(string: marker + "\t", attributes: [.font: face(size), .paragraphStyle: style])) }
            }

            let inline = run.inlinePresentationIntent ?? []
            if inline.contains(.softBreak) { text = " " }
            // A line break inside a paragraph, which is not the end of the paragraph.
            if inline.contains(.lineBreak) { text = "\u{2028}" }
            if fixed, text.hasSuffix("\n") { text.removeLast() }
            let code = fixed || inline.contains(.code)
            var look: [NSAttributedString.Key: Any] = [
                .font: face(code ? size - 1 : size, bold: strong || inline.contains(.stronglyEmphasized), italic: inline.contains(.emphasized), code: code),
                .paragraphStyle: style,
            ]
            if quoted { look[.foregroundColor] = grey }
            if code { look[.backgroundColor] = faint }
            if inline.contains(.strikethrough) { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { look[.link] = link }
            if let picture = run.imageURL {
                // A picture beside the file is shown; one on the internet is left out.
                guard picture.scheme == nil || picture.isFileURL else { continue }
                let file = picture.isFileURL ? picture : URL(fileURLWithPath: picture.relativePath, relativeTo: beside)
                guard let wrapper = try? FileWrapper(url: file.absoluteURL), wrapper.isRegularFile else { continue }
                let shown = NSMutableAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper))
                shown.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: shown.length))
                out.append(shown)
                continue
            }
            out.append(NSAttributedString(string: text, attributes: look))
        }
        return out
    }
}
