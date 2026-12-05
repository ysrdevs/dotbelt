import Foundation

/// Turns Markdown into HTML with a reader of its own. It follows the CommonMark rules, and GitHub's for
/// tables, task lists, strike-through and bare links. HTML written inside the Markdown is kept as it is,
/// as those rules say, so the result is only as safe as the Markdown it came from.
struct Markdown: TextTool {
    let info = ToolInfo(
        id: "markdown", name: "Markdown", summary: "Turn Markdown into HTML.",
        group: .text, symbol: "m.square.fill", words: ["html", "md", "commonmark", "github", "readme", "web page", "convert", "render"]
    )
    let slots = [TextSlot(key: "text", label: "Markdown", prompt: "Type or paste Markdown here")]
    let options = [
        Option(
            key: "as", label: "Make", kind: .pick([("html", "HTML"), ("page", "Page")]), start: "html",
            hint: "A page is the HTML inside a whole page with a small stylesheet. HTML written in the Markdown is kept as it is."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard text.contains(where: { !$0.isWhitespace }) else { return TextResult() }
        let made = Markdown.html(text)
        let page = settings["as"] == "page"
        let written = page ? Markdown.page(made.html, title: made.title) : made.html
        let lines = written.isEmpty ? 0 : written.utf8.reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
        return TextResult(text: written, status: "\(page ? "PAGE" : "HTML") · \(Prose.count(lines, "line").uppercased())")
    }

    /// The HTML for a Markdown text, and the words of its first heading.
    static func html(_ text: String) -> (html: String, title: String) {
        let blocks = Blocks()
        blocks.read(text)
        var writer = Writer(refs: blocks.refs)
        writer.write(blocks.doc)
        if writer.out.last == 10 { writer.out.removeLast() }
        return (String(decoding: writer.out, as: UTF8.self), String(decoding: writer.title ?? [], as: UTF8.self))
    }

    /// A whole page around some HTML: a title, and a small stylesheet that reads well in light and dark.
    static func page(_ body: String, title: String) -> String {
        var name: [UInt8] = []
        escape(Array((title.isEmpty ? "Untitled" : title).utf8), into: &name)
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(String(decoding: name, as: UTF8.self))</title>
        <style>
        body { max-width: 44em; margin: 2em auto; padding: 0 1em; font: 16px/1.6 -apple-system, system-ui, sans-serif; color: #222; background: #fff; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 0.6em; }
        a { color: #0a66c2; }
        img { max-width: 100%; }
        pre, code { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; }
        code { background: #f2f2f2; padding: 0.1em 0.3em; border-radius: 4px; }
        pre { background: #f2f2f2; padding: 1em; overflow: auto; border-radius: 6px; }
        pre code { background: none; padding: 0; }
        blockquote { margin: 1em 0; padding-left: 1em; border-left: 4px solid #ccc; color: #555; }
        table { border-collapse: collapse; }
        th, td { border: 1px solid #ccc; padding: 0.3em 0.7em; }
        hr { border: 0; border-top: 1px solid #ccc; margin: 2em 0; }
        li input { margin-right: 0.4em; }
        @media (prefers-color-scheme: dark) {
        body { color: #ddd; background: #161616; }
        a { color: #6cb2ff; }
        code, pre { background: #262626; }
        blockquote { border-color: #444; color: #aaa; }
        th, td, hr { border-color: #444; }
        }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }
}

// MARK: Bytes

extension Markdown {
    fileprivate typealias Link = (dest: [UInt8], title: [UInt8])

    /// Questions asked of single bytes of the text.
    fileprivate enum Byte {
        static func isGap(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }
        static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (byte >= 9 && byte <= 13) }
        static func isDigit(_ byte: UInt8) -> Bool { byte >= 48 && byte <= 57 }
        static func isLetter(_ byte: UInt8) -> Bool { (byte | 32) >= 97 && (byte | 32) <= 122 }
        static func isWordy(_ byte: UInt8) -> Bool { isDigit(byte) || isLetter(byte) }
        static func isHex(_ byte: UInt8) -> Bool { isDigit(byte) || ((byte | 32) >= 97 && (byte | 32) <= 102) }
        /// The signs a backslash can stand in front of.
        static func isMark(_ byte: UInt8) -> Bool {
            (byte >= 33 && byte <= 47) || (byte >= 58 && byte <= 64) || (byte >= 91 && byte <= 96) || (byte >= 123 && byte <= 126)
        }
    }

    /// Text with spaces, tabs and line breaks taken off both ends.
    fileprivate static func trimmed(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var slice = bytes
        while let first = slice.first, first == 32 || first == 9 || first == 10 || first == 13 { slice.removeFirst() }
        while let last = slice.last, last == 32 || last == 9 || last == 10 || last == 13 { slice.removeLast() }
        return Array(slice)
    }

    /// Whether `word` is found in `text`. With `anyCase`, `word` must be given in small letters.
    fileprivate static func has(_ word: String, in text: ArraySlice<UInt8>, anyCase: Bool = false) -> Bool {
        let wanted = Array(word.utf8)
        guard text.count >= wanted.count else { return false }
        var start = text.startIndex
        while start + wanted.count <= text.endIndex {
            var same = true
            for (index, byte) in wanted.enumerated() {
                var other = text[start + index]
                if anyCase, other >= 65, other <= 90 { other += 32 }
                if other != byte {
                    same = false
                    break
                }
            }
            if same { return true }
            start += 1
        }
        return false
    }

    /// Text made safe to sit inside HTML.
    fileprivate static func escape(_ bytes: some Sequence<UInt8>, into out: inout [UInt8]) {
        for byte in bytes {
            switch byte {
            case 38: out.append(contentsOf: [38, 97, 109, 112, 59])
            case 60: out.append(contentsOf: [38, 108, 116, 59])
            case 62: out.append(contentsOf: [38, 103, 116, 59])
            case 34: out.append(contentsOf: [38, 113, 117, 111, 116, 59])
            default: out.append(byte)
            }
        }
    }

    /// A link's address with everything that cannot stand in one turned into percent codes. Codes
    /// already there are left alone.
    fileprivate static func address(_ bytes: [UInt8]) -> [UInt8] {
        let hex = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        for (index, byte) in bytes.enumerated() {
            if byte == 37, index + 2 < bytes.count, Byte.isHex(bytes[index + 1]), Byte.isHex(bytes[index + 2]) {
                out.append(byte)
            } else if Byte.isWordy(byte) || safe[Int(byte)] {
                out.append(byte)
            } else {
                out.append(contentsOf: [37, hex[Int(byte >> 4)], hex[Int(byte & 15)]])
            }
        }
        return out
    }

    private static let safe: [Bool] = {
        var table = [Bool](repeating: false, count: 256)
        for byte in ";/?:@&=+$,-_.!~*'()#".utf8 { table[Int(byte)] = true }
        return table
    }()

    /// Text with its backslashes and entities read: \* becomes *, &amp; becomes &.
    fileprivate static func unescaped(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        guard bytes.contains(92) || bytes.contains(38) else { return Array(bytes) }
        let text = Array(bytes)
        var out: [UInt8] = [], index = 0
        while index < text.count {
            let byte = text[index]
            if byte == 92, index + 1 < text.count, Byte.isMark(text[index + 1]) {
                out.append(text[index + 1])
                index += 2
            } else if byte == 38, let found = entity(text, index), let stands = found.text {
                out.append(contentsOf: stands)
                index += found.length
            } else {
                out.append(byte)
                index += 1
            }
        }
        return out
    }

    /// The entity that starts at `at`, such as &amp; or &#233;: how long it is and what it stands for.
    /// A name that is not in the list here gives no text; nil means this is not an entity at all.
    fileprivate static func entity(_ text: [UInt8], _ at: Int) -> (length: Int, text: [UInt8]?)? {
        var index = at + 1
        guard index < text.count else { return nil }
        if text[index] == 35 {
            index += 1
            var value: UInt32 = 0, digits = 0
            if index < text.count, text[index] | 32 == 120 {
                index += 1
                while index < text.count, Byte.isHex(text[index]), digits < 7 {
                    let byte = text[index]
                    value = value * 16 + UInt32(Byte.isDigit(byte) ? byte - 48 : (byte | 32) - 87)
                    digits += 1
                    index += 1
                }
                guard digits >= 1, digits <= 6 else { return nil }
            } else {
                while index < text.count, Byte.isDigit(text[index]), digits < 8 {
                    value = value * 10 + UInt32(text[index] - 48)
                    digits += 1
                    index += 1
                }
                guard digits >= 1, digits <= 7 else { return nil }
            }
            guard index < text.count, text[index] == 59 else { return nil }
            let scalar = value == 0 ? nil : Unicode.Scalar(value)
            return (index + 1 - at, Array(String(Character(scalar ?? "\u{FFFD}")).utf8))
        }
        guard Byte.isLetter(text[index]) else { return nil }
        let start = index
        while index < text.count, Byte.isWordy(text[index]), index - start < 33 { index += 1 }
        guard index - start >= 2, index - start <= 32, index < text.count, text[index] == 59 else { return nil }
        let name = String(decoding: text[start..<index], as: UTF8.self)
        return (index + 1 - at, named[name].map { Array($0.utf8) })
    }

    /// The entities of HTML 4, the names of the keyboard's signs, the letters of central Europe and a
    /// few more. A name that is not here is taken as plain text, as a name nobody knows would be.
    private static let named: [String: String] = {
        func character(_ code: Int) -> String { String(Character(Unicode.Scalar(UInt32(code)) ?? " ")) }
        var table: [String: String] = ["quot": "\"", "amp": "&", "apos": "'", "lt": "<", "gt": ">"]
        let latin = "nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 "
            + "acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring "
            + "AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times "
            + "Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave "
            + "eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave "
            + "uacute ucirc uuml yacute thorn yuml"
        for (index, name) in latin.split(separator: " ").enumerated() { table[String(name)] = character(160 + index) }
        let capitals = "Alpha Beta Gamma Delta Epsilon Zeta Eta Theta Iota Kappa Lambda Mu Nu Xi Omicron Pi Rho - Sigma Tau Upsilon Phi Chi Psi Omega"
        for (index, name) in capitals.split(separator: " ").enumerated() where name != "-" { table[String(name)] = character(913 + index) }
        let small = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigmaf sigma tau upsilon phi chi psi omega"
        for (index, name) in small.split(separator: " ").enumerated() { table[String(name)] = character(945 + index) }
        let others: [(String, Int)] = [
            ("OElig", 338), ("oelig", 339), ("Scaron", 352), ("scaron", 353), ("Yuml", 376), ("fnof", 402), ("circ", 710), ("tilde", 732),
            ("thetasym", 977), ("upsih", 978), ("piv", 982), ("ensp", 8194), ("emsp", 8195), ("thinsp", 8201), ("zwnj", 8204),
            ("zwj", 8205), ("lrm", 8206), ("rlm", 8207), ("ndash", 8211), ("mdash", 8212), ("lsquo", 8216), ("rsquo", 8217),
            ("sbquo", 8218), ("ldquo", 8220), ("rdquo", 8221), ("bdquo", 8222), ("dagger", 8224), ("Dagger", 8225), ("bull", 8226),
            ("hellip", 8230), ("permil", 8240), ("prime", 8242), ("Prime", 8243), ("lsaquo", 8249), ("rsaquo", 8250), ("oline", 8254),
            ("frasl", 8260), ("euro", 8364), ("image", 8465), ("weierp", 8472), ("real", 8476), ("trade", 8482), ("alefsym", 8501),
            ("larr", 8592), ("uarr", 8593), ("rarr", 8594), ("darr", 8595), ("harr", 8596), ("crarr", 8629), ("lArr", 8656),
            ("uArr", 8657), ("rArr", 8658), ("dArr", 8659), ("hArr", 8660), ("forall", 8704), ("part", 8706), ("exist", 8707),
            ("empty", 8709), ("nabla", 8711), ("isin", 8712), ("notin", 8713), ("ni", 8715), ("prod", 8719), ("sum", 8721),
            ("minus", 8722), ("lowast", 8727), ("radic", 8730), ("prop", 8733), ("infin", 8734), ("ang", 8736), ("and", 8743),
            ("or", 8744), ("cap", 8745), ("cup", 8746), ("int", 8747), ("there4", 8756), ("sim", 8764), ("cong", 8773),
            ("asymp", 8776), ("ne", 8800), ("equiv", 8801), ("le", 8804), ("ge", 8805), ("sub", 8834), ("sup", 8835),
            ("nsub", 8836), ("sube", 8838), ("supe", 8839), ("oplus", 8853), ("otimes", 8855), ("perp", 8869), ("sdot", 8901),
            ("lceil", 8968), ("rceil", 8969), ("lfloor", 8970), ("rfloor", 8971), ("lang", 9001), ("rang", 9002), ("loz", 9674),
            ("spades", 9824), ("clubs", 9827), ("hearts", 9829), ("diams", 9830), ("check", 10003), ("cross", 10007),
            ("Tab", 9), ("NewLine", 10), ("excl", 33), ("QUOT", 34), ("num", 35), ("dollar", 36), ("percnt", 37), ("AMP", 38),
            ("lpar", 40), ("rpar", 41), ("ast", 42), ("midast", 42), ("plus", 43), ("comma", 44), ("period", 46), ("sol", 47),
            ("colon", 58), ("semi", 59), ("LT", 60), ("equals", 61), ("GT", 62), ("quest", 63), ("commat", 64), ("lsqb", 91),
            ("lbrack", 91), ("bsol", 92), ("rsqb", 93), ("rbrack", 93), ("Hat", 94), ("lowbar", 95), ("UnderBar", 95),
            ("grave", 96), ("lcub", 123), ("lbrace", 123), ("verbar", 124), ("vert", 124), ("VerticalLine", 124), ("rcub", 125),
            ("rbrace", 125), ("NonBreakingSpace", 160), ("COPY", 169), ("REG", 174), ("pm", 177), ("PlusMinus", 177), ("half", 189),
            ("angst", 197), ("div", 247), ("ohm", 937), ("emsp13", 8196), ("emsp14", 8197), ("numsp", 8199), ("puncsp", 8200),
            ("hairsp", 8202), ("ZeroWidthSpace", 8203), ("hyphen", 8208), ("dash", 8208), ("horbar", 8213), ("bullet", 8226),
            ("nldr", 8229), ("mldr", 8230), ("TRADE", 8482), ("leftarrow", 8592), ("uparrow", 8593), ("rightarrow", 8594),
            ("downarrow", 8595), ("leftrightarrow", 8596), ("Leftarrow", 8656), ("Rightarrow", 8658), ("Leftrightarrow", 8660),
            ("approx", 8776), ("starf", 9733), ("bigstar", 9733), ("star", 9734), ("phone", 9742), ("female", 9792), ("male", 9794),
            ("spadesuit", 9824), ("clubsuit", 9827), ("heartsuit", 9829), ("diamondsuit", 9830), ("sung", 9834), ("flat", 9837),
            ("natural", 9838), ("sharp", 9839), ("checkmark", 10003),
            ("Amacr", 256), ("amacr", 257), ("Abreve", 258), ("abreve", 259), ("Aogon", 260), ("aogon", 261), ("Cacute", 262),
            ("cacute", 263), ("Ccirc", 264), ("ccirc", 265), ("Cdot", 266), ("cdot", 267), ("Ccaron", 268), ("ccaron", 269),
            ("Dcaron", 270), ("dcaron", 271), ("Dstrok", 272), ("dstrok", 273), ("Emacr", 274), ("emacr", 275), ("Edot", 278),
            ("edot", 279), ("Eogon", 280), ("eogon", 281), ("Ecaron", 282), ("ecaron", 283), ("Gcirc", 284), ("gcirc", 285),
            ("Gbreve", 286), ("gbreve", 287), ("Gdot", 288), ("gdot", 289), ("Hcirc", 292), ("hcirc", 293), ("Hstrok", 294),
            ("hstrok", 295), ("Itilde", 296), ("itilde", 297), ("Imacr", 298), ("imacr", 299), ("Iogon", 302), ("iogon", 303),
            ("Idot", 304), ("inodot", 305), ("imath", 305), ("IJlig", 306), ("ijlig", 307), ("Jcirc", 308), ("jcirc", 309),
            ("Kcedil", 310), ("kcedil", 311), ("Lacute", 313), ("lacute", 314), ("Lcedil", 315), ("lcedil", 316), ("Lcaron", 317),
            ("lcaron", 318), ("Lmidot", 319), ("lmidot", 320), ("Lstrok", 321), ("lstrok", 322), ("Nacute", 323), ("nacute", 324),
            ("Ncedil", 325), ("ncedil", 326), ("Ncaron", 327), ("ncaron", 328), ("ENG", 330), ("eng", 331), ("Omacr", 332),
            ("omacr", 333), ("Odblac", 336), ("odblac", 337), ("Racute", 340), ("racute", 341), ("Rcedil", 342), ("rcedil", 343),
            ("Rcaron", 344), ("rcaron", 345), ("Sacute", 346), ("sacute", 347), ("Scirc", 348), ("scirc", 349), ("Scedil", 350),
            ("scedil", 351), ("Tcedil", 354), ("tcedil", 355), ("Tcaron", 356), ("tcaron", 357), ("Tstrok", 358), ("tstrok", 359),
            ("Utilde", 360), ("utilde", 361), ("Umacr", 362), ("umacr", 363), ("Ubreve", 364), ("ubreve", 365), ("Uring", 366),
            ("uring", 367), ("Udblac", 368), ("udblac", 369), ("Uogon", 370), ("uogon", 371), ("Wcirc", 372), ("wcirc", 373),
            ("Ycirc", 374), ("ycirc", 375), ("Zacute", 377), ("zacute", 378), ("Zdot", 379), ("zdot", 380), ("Zcaron", 381),
            ("zcaron", 382),
        ]
        for (name, code) in others { table[name] = character(code) }
        return table
    }()

    /// Where the HTML tag that starts at `at` ends: an opening tag with its attributes, or a closing tag.
    fileprivate static func tagEnd(_ text: [UInt8], _ at: Int) -> Int? {
        let count = text.count
        var index = at + 1
        guard index < count else { return nil }
        if text[index] == 47 {
            index += 1
            guard index < count, Byte.isLetter(text[index]) else { return nil }
            while index < count, Byte.isWordy(text[index]) || text[index] == 45 { index += 1 }
            while index < count, Byte.isSpace(text[index]) { index += 1 }
            return index < count && text[index] == 62 ? index + 1 : nil
        }
        guard Byte.isLetter(text[index]) else { return nil }
        while index < count, Byte.isWordy(text[index]) || text[index] == 45 { index += 1 }
        while true {
            let before = index
            while index < count, Byte.isSpace(text[index]) { index += 1 }
            guard index < count else { return nil }
            if text[index] == 62 { return index + 1 }
            if text[index] == 47 { return index + 1 < count && text[index + 1] == 62 ? index + 2 : nil }
            // An attribute: a name, and perhaps = and a value.
            guard index > before, Byte.isLetter(text[index]) || text[index] == 95 || text[index] == 58 else { return nil }
            while index < count, Byte.isWordy(text[index]) || [95, 58, 46, 45].contains(text[index]) { index += 1 }
            var ahead = index
            while ahead < count, Byte.isSpace(text[ahead]) { ahead += 1 }
            guard ahead < count, text[ahead] == 61 else { continue }
            ahead += 1
            while ahead < count, Byte.isSpace(text[ahead]) { ahead += 1 }
            guard ahead < count else { return nil }
            if text[ahead] == 34 || text[ahead] == 39 {
                let quote = text[ahead]
                ahead += 1
                while ahead < count, text[ahead] != quote { ahead += 1 }
                guard ahead < count else { return nil }
                ahead += 1
            } else {
                let start = ahead
                while ahead < count, !Byte.isSpace(text[ahead]), ![34, 39, 61, 60, 62, 96].contains(text[ahead]) { ahead += 1 }
                guard ahead > start else { return nil }
            }
            index = ahead
        }
    }

    /// The cells of one row of a table. A pipe after a backslash is a pipe inside a cell.
    fileprivate static func cells(_ row: ArraySlice<UInt8>) -> [[UInt8]] {
        var text = trimmed(row)[...]
        if text.first == 124 { text.removeFirst() }
        if text.last == 124, !(text.count >= 2 && text[text.endIndex - 2] == 92) { text.removeLast() }
        var cells: [[UInt8]] = [], cell: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let byte = text[index]
            if byte == 92, index + 1 < text.endIndex, text[index + 1] == 124 {
                cell.append(124)
                index += 2
            } else if byte == 124 {
                cells.append(trimmed(cell[...]))
                cell.removeAll(keepingCapacity: true)
                index += 1
            } else {
                cell.append(byte)
                index += 1
            }
        }
        cells.append(trimmed(cell[...]))
        return cells
    }

    /// How each column of a table is lined up, read from the row of dashes under its headings: 0 for
    /// not said, 1 left, 2 right, 3 centre. Nil if this is not such a row.
    fileprivate static func columns(_ row: ArraySlice<UInt8>) -> [UInt8]? {
        guard row.allSatisfy({ $0 == 124 || $0 == 45 || $0 == 58 || $0 == 32 || $0 == 9 }) else { return nil }
        var sides: [UInt8] = []
        for cell in cells(row) {
            var dashes = cell[...]
            let left = dashes.first == 58, right = dashes.last == 58
            if left { dashes.removeFirst() }
            if right, !dashes.isEmpty { dashes.removeLast() }
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == 45 }) else { return nil }
            sides.append(left && right ? 3 : left ? 1 : right ? 2 : 0)
        }
        return sides
    }
}

// MARK: Blocks

extension Markdown {
    /// One block of a Markdown text: a paragraph, a list, a quote and so on.
    fileprivate final class Block {
        enum Kind { case document, quote, list, item, paragraph, heading, code, html, rule, table }

        let kind: Kind
        weak var parent: Block?
        var children: [Block] = []
        var open = true
        /// The lines gathered for it, each ending in a line break.
        var text: [UInt8] = []
        var depth = 0
        var firstLine = 0
        var lastLineBlank = false, lastLineChecked = false
        // A list and its items.
        var ordered = false, bullet: UInt8 = 0, start = 1, delimiter: UInt8 = 0, padding = 0, markerOffset = 0, tight = true
        // Code.
        var fenced = false, fenceMark: UInt8 = 0, fenceLength = 0, fenceOffset = 0, info: [UInt8] = []
        /// How large a heading is, from 1 to 6.
        var level = 0
        /// Which of the seven kinds of HTML block this is; they end in different ways.
        var htmlKind = 0
        // A table.
        var sides: [UInt8] = [], rows: [[[UInt8]]] = []

        init(_ kind: Kind) { self.kind = kind }

        var acceptsLines: Bool { kind == .paragraph || kind == .code || kind == .html }

        func canContain(_ child: Kind) -> Bool {
            switch kind {
            case .document, .quote, .item: return child != .item
            case .list: return child == .item
            default: return false
            }
        }
    }

    /// Reads the blocks of a text, a line at a time, the way the CommonMark specification describes.
    fileprivate final class Blocks {
        let doc = Block(.document)
        /// The links defined on lines of their own, such as [name]: /address, by name.
        var refs: [String: Link] = [:]

        private var tip: Block, oldTip: Block, lastMatched: Block
        private var allClosed = true
        private var line: [UInt8] = []
        private var number = 0
        private var offset = 0, column = 0, next = 0, nextColumn = 0, indent = 0
        private var indented = false, blank = false, halfTab = false

        /// How deep quotes and lists may nest. Beyond this their marks are read as text.
        private static let deepest = 100

        /// The characters a line must start with for a new block to begin on it.
        private static let starter: [Bool] = {
            var table = [Bool](repeating: false, count: 256)
            for byte in "#`~*+_=<>-0123456789|:".utf8 { table[Int(byte)] = true }
            return table
        }()

        private static let blockTags: Set<String> = [
            "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup", "dd",
            "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset",
            "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu",
            "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody",
            "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
        ]

        init() {
            tip = doc
            oldTip = doc
            lastMatched = doc
        }

        func read(_ text: String) {
            var bytes = Array(text.utf8)
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
            var start = 0, index = 0
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 10 || byte == 13 {
                    take(bytes[start..<index])
                    if byte == 13, index + 1 < bytes.count, bytes[index + 1] == 10 { index += 1 }
                    start = index + 1
                }
                index += 1
            }
            if start < bytes.count { take(bytes[start...]) }
            var block: Block? = tip
            while let one = block {
                block = one.parent
                finalize(one)
            }
        }

        private func take(_ raw: ArraySlice<UInt8>) {
            line = Array(raw)
            if line.contains(0) { line = line.flatMap { $0 == 0 ? [0xEF, 0xBF, 0xBD] : [$0] } }
            number += 1
            offset = 0
            column = 0
            blank = false
            halfTab = false
            oldTip = tip

            // Each block still open must find its mark on this line: > for a quote, the indent of a list item.
            var container = doc, matched = true
            while let last = container.children.last, last.open {
                container = last
                findNext()
                switch carries(container) {
                case 0: break
                case 1: matched = false
                default: return
                }
                if !matched {
                    container = container.parent ?? doc
                    break
                }
            }
            allClosed = container === oldTip
            lastMatched = container

            // Then new blocks may begin on what is left of the line.
            var leaf = container.kind != .paragraph && container.acceptsLines
            while !leaf {
                findNext()
                guard indented || (next < line.count && Blocks.starter[Int(line[next])]) else {
                    advanceNext()
                    break
                }
                let began = begin(container)
                if began == 0 {
                    advanceNext()
                    break
                }
                container = tip
                leaf = began == 2
            }

            // What remains is text. A paragraph carries on without its marks ("lazily") if nothing else began.
            if !allClosed, !blank, tip.kind == .paragraph {
                addLine()
                return
            }
            closeUnmatched()
            if blank, let last = container.children.last { last.lastLineBlank = true }
            let kind = container.kind
            // Blank lines in quotes and fenced code, and under an empty list item, do not loosen a list.
            let endsBlank = blank
                && !(kind == .quote || (kind == .code && container.fenced) || (kind == .item && container.children.isEmpty && container.firstLine == number))
            var up: Block? = container
            while let block = up {
                block.lastLineBlank = endsBlank
                up = block.parent
            }

            if container.acceptsLines {
                addLine()
                if kind == .html, (1...5).contains(container.htmlKind), htmlEnds(container.htmlKind) { finalize(container) }
            } else if kind == .table {
                if offset < line.count, !blank { container.rows.append(Markdown.cells(line[offset...])) }
            } else if offset < line.count, !blank {
                addChild(.paragraph)
                advanceNext()
                addLine()
            }
        }

        /// Whether an open block carries on over this line: 0 yes, 1 no, 2 yes and the line is used up.
        private func carries(_ container: Block) -> Int {
            switch container.kind {
            case .document, .list:
                return 0
            case .quote:
                guard !indented, next < line.count, line[next] == 62 else { return 1 }
                advanceNext()
                advance(1, false)
                if offset < line.count, Byte.isGap(line[offset]) { advance(1, true) }
                return 0
            case .item:
                if blank {
                    if container.children.isEmpty { return 1 }
                    advanceNext()
                } else if indent >= container.markerOffset + container.padding {
                    advance(container.markerOffset + container.padding, true)
                } else {
                    return 1
                }
                return 0
            case .heading, .rule:
                return 1
            case .code:
                if container.fenced {
                    if indent <= 3, next < line.count, line[next] == container.fenceMark {
                        var end = next
                        while end < line.count, line[end] == container.fenceMark { end += 1 }
                        var rest = end
                        while rest < line.count, Byte.isGap(line[rest]) { rest += 1 }
                        if end - next >= container.fenceLength, rest == line.count {
                            finalize(container)
                            return 2
                        }
                    }
                    var skip = container.fenceOffset
                    while skip > 0, offset < line.count, Byte.isGap(line[offset]) {
                        advance(1, true)
                        skip -= 1
                    }
                } else if indent >= 4 {
                    advance(4, true)
                } else if blank {
                    advanceNext()
                } else {
                    return 1
                }
                return 0
            case .html:
                return blank && container.htmlKind >= 6 ? 1 : 0
            case .paragraph, .table:
                return blank ? 1 : 0
            }
        }

        /// Tries to begin a new block where the line now stands: 0 none began, 1 one that holds other
        /// blocks began, 2 one that holds only text began.
        private func begin(_ container: Block) -> Int {
            let mark: UInt8 = next < line.count ? line[next] : 0

            // A quote.
            if !indented, mark == 62, container.depth < Blocks.deepest {
                advanceNext()
                advance(1, false)
                if offset < line.count, Byte.isGap(line[offset]) { advance(1, true) }
                closeUnmatched()
                addChild(.quote)
                return 1
            }

            // A heading that starts with #.
            if !indented, mark == 35 {
                var end = next
                while end < line.count, line[end] == 35 { end += 1 }
                if end - next <= 6, end == line.count || Byte.isGap(line[end]) {
                    advanceNext()
                    advance(end - next, false)
                    closeUnmatched()
                    let heading = addChild(.heading)
                    heading.level = end - next
                    heading.text = Blocks.headingText(line[offset...])
                    advance(line.count - offset, false)
                    return 2
                }
            }

            // Code between fences.
            if !indented, mark == 96 || mark == 126 {
                var end = next
                while end < line.count, line[end] == mark { end += 1 }
                if end - next >= 3, mark == 126 || !line[end...].contains(96) {
                    closeUnmatched()
                    let code = addChild(.code)
                    code.fenced = true
                    code.fenceLength = end - next
                    code.fenceMark = mark
                    code.fenceOffset = indent
                    advanceNext()
                    advance(end - next, false)
                    return 2
                }
            }

            // HTML.
            if !indented, mark == 60 {
                let kind = htmlStart()
                // The seventh kind, any whole tag on a line of its own, cannot cut into a paragraph.
                if kind > 0, kind < 7 || (container.kind != .paragraph && !(!allClosed && !blank && tip.kind == .paragraph)) {
                    closeUnmatched()
                    addChild(.html).htmlKind = kind
                    return 2
                }
            }

            // A heading made by underlining a paragraph with = or -.
            if !indented, container.kind == .paragraph, mark == 61 || mark == 45 {
                var end = next
                while end < line.count, line[end] == mark { end += 1 }
                while end < line.count, Byte.isGap(line[end]) { end += 1 }
                if end == line.count {
                    closeUnmatched()
                    takeDefinitions(from: container)
                    if !container.text.isEmpty, let parent = container.parent {
                        let heading = Block(.heading)
                        heading.level = mark == 61 ? 1 : 2
                        heading.text = container.text
                        heading.parent = parent
                        heading.depth = container.depth
                        heading.firstLine = container.firstLine
                        container.open = false
                        if let place = parent.children.lastIndex(where: { $0 === container }) { parent.children[place] = heading }
                        tip = heading
                        advance(line.count - offset, false)
                        return 2
                    }
                }
            }

            // A table: a row of dashes and pipes under a row of headings.
            if !indented, container.kind == .paragraph, mark == 124 || mark == 45 || mark == 58,
               let sides = Markdown.columns(line[next...]), let parent = container.parent {
                var text = container.text[...]
                if text.last == 10 { text.removeLast() }
                let start = text.lastIndex(of: 10).map { $0 + 1 } ?? text.startIndex
                let header = text[start...], headings = Markdown.cells(header)
                if headings.count == sides.count, header.contains(124) || line[next...].contains(124) {
                    closeUnmatched()
                    // Lines above the headings stay a paragraph.
                    container.text = Array(text[..<start])
                    if container.text.isEmpty {
                        container.open = false
                        parent.children.removeAll { $0 === container }
                        tip = parent
                    } else {
                        finalize(container)
                    }
                    let table = addChild(.table)
                    table.sides = sides
                    table.rows = [headings]
                    advance(line.count - offset, false)
                    return 2
                }
            }

            // A rule across the page.
            if !indented, mark == 42 || mark == 95 || mark == 45 {
                var marks = 0, plain = true
                for byte in line[next...] {
                    if byte == mark { marks += 1 } else if !Byte.isGap(byte) { plain = false; break }
                }
                if plain, marks >= 3 {
                    closeUnmatched()
                    addChild(.rule)
                    advance(line.count - offset, false)
                    return 2
                }
            }

            // An item of a list.
            if !indented || container.kind == .list, container.depth < Blocks.deepest, let item = listItem(container) {
                closeUnmatched()
                if tip.kind != .list || tip.ordered != item.ordered || tip.delimiter != item.delimiter || tip.bullet != item.bullet {
                    Blocks.copy(item, to: addChild(.list))
                }
                Blocks.copy(item, to: addChild(.item))
                return 1
            }

            // Code that is indented by four spaces.
            if indented, tip.kind != .paragraph, !blank {
                advance(4, true)
                closeUnmatched()
                addChild(.code)
                return 2
            }
            return 0
        }

        /// The words of a heading that starts with #, without any closing run of #.
        private static func headingText(_ rest: ArraySlice<UInt8>) -> [UInt8] {
            var text = rest
            while let last = text.last, Byte.isGap(last) { text.removeLast() }
            var front = text
            while front.last == 35 { front.removeLast() }
            guard front.count < text.count else { return Array(text) }
            if front.allSatisfy(Byte.isGap) { return [] }
            guard let last = front.last, Byte.isGap(last) else { return Array(text) }
            return Array(front)
        }

        /// Reads the mark of a list item, such as "- " or "12. ", and steps past it. The block given
        /// back only carries what was read.
        private func listItem(_ container: Block) -> Block? {
            guard indent < 4, next < line.count else { return nil }
            let mark = line[next], item = Block(.item)
            var length = 1
            if mark == 42 || mark == 43 || mark == 45 {
                item.bullet = mark
            } else if Byte.isDigit(mark) {
                var end = next, value = 0
                while end < line.count, Byte.isDigit(line[end]), end - next < 9 {
                    value = value * 10 + Int(line[end] - 48)
                    end += 1
                }
                guard end < line.count, line[end] == 46 || line[end] == 41 else { return nil }
                // Only a list that starts at 1 can cut into a paragraph.
                if container.kind == .paragraph, value != 1 { return nil }
                item.ordered = true
                item.start = value
                item.delimiter = line[end]
                length = end - next + 1
            } else {
                return nil
            }
            let after = next + length
            if after < line.count, !Byte.isGap(line[after]) { return nil }
            // An empty item cannot cut into a paragraph either.
            if container.kind == .paragraph, line[after...].allSatisfy(Byte.isGap) { return nil }

            item.markerOffset = indent
            advanceNext()
            advance(length, true)
            let startColumn = column, startOffset = offset
            repeat {
                advance(1, true)
            } while column - startColumn < 5 && offset < line.count && Byte.isGap(line[offset])
            let spaces = column - startColumn
            if spaces >= 5 || spaces < 1 || offset >= line.count {
                item.padding = length + 1
                column = startColumn
                offset = startOffset
                if offset < line.count, Byte.isGap(line[offset]) { advance(1, true) }
            } else {
                item.padding = length + spaces
            }
            return item
        }

        private static func copy(_ item: Block, to block: Block) {
            block.ordered = item.ordered
            block.bullet = item.bullet
            block.start = item.start
            block.delimiter = item.delimiter
            block.padding = item.padding
            block.markerOffset = item.markerOffset
        }

        /// Which of the seven kinds of HTML block starts here, or 0.
        private func htmlStart() -> Int {
            var index = next + 1
            guard index < line.count else { return 0 }
            let rest = line[next...]
            if line[index] == 33 {
                if rest.starts(with: Array("<!--".utf8)) { return 2 }
                if rest.starts(with: Array("<![CDATA[".utf8)) { return 5 }
                return index + 1 < line.count && Byte.isLetter(line[index + 1]) ? 4 : 0
            }
            if line[index] == 63 { return 3 }
            let closing = line[index] == 47
            if closing { index += 1 }
            let start = index
            while index < line.count, Byte.isWordy(line[index]) || line[index] == 45 { index += 1 }
            if index > start, Byte.isLetter(line[start]) {
                let name = String(decoding: line[start..<index], as: UTF8.self).lowercased()
                let ends = index == line.count || Byte.isGap(line[index]) || line[index] == 62
                if !closing, ends, ["script", "pre", "style", "textarea"].contains(name) { return 1 }
                if Blocks.blockTags.contains(name), ends || (line[index] == 47 && index + 1 < line.count && line[index + 1] == 62) { return 6 }
            }
            if let end = Markdown.tagEnd(line, next), line[end...].allSatisfy(Byte.isSpace) { return 7 }
            return 0
        }

        /// Whether an HTML block of one of the first five kinds ends on this line.
        private func htmlEnds(_ kind: Int) -> Bool {
            let rest = line[min(offset, line.count)...]
            switch kind {
            case 1: return ["</script>", "</pre>", "</style>", "</textarea>"].contains { Markdown.has($0, in: rest, anyCase: true) }
            case 2: return Markdown.has("-->", in: rest)
            case 3: return Markdown.has("?>", in: rest)
            case 4: return rest.contains(62)
            default: return Markdown.has("]]>", in: rest)
            }
        }

        private func findNext() {
            var index = offset, columns = column
            while index < line.count {
                if line[index] == 32 {
                    columns += 1
                } else if line[index] == 9 {
                    columns += 4 - (columns % 4)
                } else {
                    break
                }
                index += 1
            }
            blank = index >= line.count
            next = index
            nextColumn = columns
            indent = nextColumn - column
            indented = indent >= 4
        }

        private func advanceNext() {
            offset = next
            column = nextColumn
            halfTab = false
        }

        /// Steps along the line, by characters or by columns. A tab reaches to the next multiple of
        /// four columns, and may be stepped into part of the way.
        private func advance(_ count: Int, _ columns: Bool) {
            var count = count
            while count > 0, offset < line.count {
                if line[offset] == 9 {
                    let toTab = 4 - (column % 4)
                    if columns {
                        halfTab = toTab > count
                        let step = min(toTab, count)
                        column += step
                        offset += halfTab ? 0 : 1
                        count -= step
                    } else {
                        halfTab = false
                        column += toTab
                        offset += 1
                        count -= 1
                    }
                } else {
                    halfTab = false
                    offset += 1
                    column += 1
                    count -= 1
                }
            }
        }

        private func addLine() {
            if halfTab {
                offset += 1
                tip.text.append(contentsOf: repeatElement(32, count: 4 - (column % 4)))
            }
            if offset < line.count { tip.text.append(contentsOf: line[offset...]) }
            tip.text.append(10)
        }

        @discardableResult private func addChild(_ kind: Block.Kind) -> Block {
            while !tip.canContain(kind), tip !== doc { finalize(tip) }
            let block = Block(kind)
            block.parent = tip
            block.depth = tip.depth + 1
            block.firstLine = number
            tip.children.append(block)
            tip = block
            return block
        }

        /// Closes the blocks that did not carry on over this line.
        private func closeUnmatched() {
            guard !allClosed else { return }
            while oldTip !== lastMatched, let parent = oldTip.parent {
                finalize(oldTip)
                oldTip = parent
            }
            allClosed = true
        }

        private func finalize(_ block: Block) {
            let above = block.parent
            block.open = false
            switch block.kind {
            case .list:
                // A list is loose if a blank line parts two of its items, or two blocks inside one.
                outer: for (index, item) in block.children.enumerated() {
                    let lastItem = index == block.children.count - 1
                    if !lastItem, endsBlank(item) {
                        block.tight = false
                        break
                    }
                    for (place, inner) in item.children.enumerated() where !(lastItem && place == item.children.count - 1) {
                        if endsBlank(inner) {
                            block.tight = false
                            break outer
                        }
                    }
                }
            case .code:
                if block.fenced {
                    // The first line is what followed the opening fence.
                    let end = block.text.firstIndex(of: 10) ?? block.text.count
                    block.info = Markdown.unescaped(Markdown.trimmed(block.text[..<end])[...])
                    block.text = Array(block.text[min(end + 1, block.text.count)...])
                } else {
                    Blocks.dropBlankEnd(&block.text)
                    block.text.append(10)
                }
            case .html:
                Blocks.dropBlankEnd(&block.text)
            case .paragraph:
                takeDefinitions(from: block)
                if block.text.allSatisfy(Byte.isSpace) { above?.children.removeAll { $0 === block } }
            default:
                break
            }
            tip = above ?? doc
        }

        /// Takes the line breaks, and lines of nothing but spaces, off the end.
        private static func dropBlankEnd(_ text: inout [UInt8]) {
            var end = text.count
            while true {
                var index = end
                while index > 0, text[index - 1] == 32 { index -= 1 }
                guard index > 0, text[index - 1] == 10 else { break }
                end = index - 1
            }
            text.removeSubrange(end...)
        }

        /// Takes the link definitions off the front of a paragraph and notes them.
        private func takeDefinitions(from block: Block) {
            guard block.text.first == 91 else { return }
            let reader = Inlines(scanning: block.text)
            var used = 0
            while used < block.text.count, block.text[used] == 91, let found = reader.definition() {
                if refs[found.name] == nil { refs[found.name] = (found.dest, found.title) }
                used = reader.place
            }
            if used > 0 { block.text.removeFirst(used) }
        }

        private func endsBlank(_ block: Block) -> Bool {
            var block: Block? = block
            while let one = block {
                if one.lastLineBlank { return true }
                if !one.lastLineChecked, one.kind == .list || one.kind == .item {
                    one.lastLineChecked = true
                    block = one.children.last
                } else {
                    one.lastLineChecked = true
                    break
                }
            }
            return false
        }
    }
}

// MARK: Text inside blocks

extension Markdown {
    /// Reads the text of one block: emphasis, code, links, images and line breaks.
    fileprivate final class Inlines {
        struct Piece {
            enum Kind { case text, soft, hard, code, raw, emph, strong, strike, link, image }

            var kind: Kind
            var bytes: [UInt8] = []
            var dest: [UInt8] = [], title: [UInt8] = []
            var parent = -1, first = -1, last = -1, prev = -1, next = -1
        }

        /// A run of *, _ or ~ that may open or close emphasis.
        private struct Delim {
            var mark: UInt8
            var count: Int
            let whole: Int
            let node: Int
            var prev = -1, next = -1
            let canOpen: Bool, canClose: Bool
        }

        /// A [ or ![ that may open a link or an image.
        private struct Bracket {
            let node: Int
            let index: Int
            let image: Bool
            var active = true
            var bracketAfter = false
            let delimBefore: Int
        }

        private var s: [UInt8] = []
        private var pos = 0
        /// Every piece made, in a flat list; they point at each other by number. The first is the root.
        private var pieces: [Piece] = [Piece(kind: .text)]
        private var delims: [Delim] = []
        private var top = -1
        private var brackets: [Bracket] = []
        private let refs: [String: Link]
        // Searches that have already failed once need not be made again further along.
        private var deadTicks: Set<Int> = []
        private var noComment = false, noInstruction = false, noDeclaration = false, noCData = false

        private static let special: [Bool] = {
            var table = [Bool](repeating: false, count: 256)
            for byte in "\n`\\*_~[]!<&".utf8 { table[Int(byte)] = true }
            return table
        }()

        init(_ refs: [String: Link]) { self.refs = refs }

        /// For reading link definitions straight from the lines of a paragraph.
        init(scanning text: [UInt8]) {
            refs = [:]
            s = text
        }

        var place: Int { pos }

        // MARK: Reading

        func read(_ content: [UInt8]) {
            s = Markdown.trimmed(content[...])
            pos = 0
            while pos < s.count { step() }
            processEmphasis(-1)
        }

        private func step() {
            let byte = s[pos]
            switch byte {
            case 10: newline()
            case 92: backslash()
            case 96: backticks()
            case 42, 95, 126: delimiter(byte)
            case 91:
                let node = add(.text, [91])
                addBracket(node, pos, image: false)
                pos += 1
            case 33:
                if pos + 1 < s.count, s[pos + 1] == 91 {
                    let node = add(.text, [33, 91])
                    addBracket(node, pos + 1, image: true)
                    pos += 2
                } else {
                    add(.text, [33])
                    pos += 1
                }
            case 93: closeBracket()
            case 60:
                if !autolink(), !htmlTag() {
                    add(.text, [60])
                    pos += 1
                }
            case 38:
                if let found = Markdown.entity(s, pos), let stands = found.text {
                    add(.text, stands)
                    pos += found.length
                } else {
                    add(.text, [38])
                    pos += 1
                }
            default:
                let start = pos
                while pos < s.count, !Inlines.special[Int(s[pos])] { pos += 1 }
                add(.text, Array(s[start..<pos]))
            }
        }

        private func newline() {
            pos += 1
            let last = pieces[0].last
            if last != -1, pieces[last].kind == .text, pieces[last].bytes.last == 32 {
                let count = pieces[last].bytes.count
                let hard = count >= 2 && pieces[last].bytes[count - 2] == 32
                while pieces[last].bytes.last == 32 { pieces[last].bytes.removeLast() }
                add(hard ? .hard : .soft)
            } else {
                add(.soft)
            }
            while pos < s.count, s[pos] == 32 { pos += 1 }
        }

        private func backslash() {
            pos += 1
            if pos < s.count, s[pos] == 10 {
                pos += 1
                add(.hard)
                while pos < s.count, s[pos] == 32 { pos += 1 }
            } else if pos < s.count, Byte.isMark(s[pos]) {
                add(.text, [s[pos]])
                pos += 1
            } else {
                add(.text, [92])
            }
        }

        private func backticks() {
            let start = pos
            while pos < s.count, s[pos] == 96 { pos += 1 }
            let length = pos - start, after = pos
            if !deadTicks.contains(length) {
                var index = pos
                while index < s.count {
                    guard s[index] == 96 else {
                        index += 1
                        continue
                    }
                    let run = index
                    while index < s.count, s[index] == 96 { index += 1 }
                    guard index - run == length else { continue }
                    var code = s[after..<run].map { $0 == 10 ? 32 : $0 }
                    if code.count >= 2, code.first == 32, code.last == 32, code.contains(where: { $0 != 32 }) {
                        code.removeFirst()
                        code.removeLast()
                    }
                    add(.code, code)
                    pos = index
                    return
                }
                deadTicks.insert(length)
            }
            add(.text, Array(s[start..<after]))
        }

        /// A run of *, _ or ~. Whether it can open or close emphasis depends on what stands on each side.
        private func delimiter(_ mark: UInt8) {
            let start = pos
            while pos < s.count, s[pos] == mark { pos += 1 }
            let count = pos - start
            let node = add(.text, Array(s[start..<pos]))
            if mark == 126, count > 2 { return }

            let before = start == 0 ? "\n" : scalar(before: start), after = pos == s.count ? "\n" : scalar(at: pos)
            let spaceBefore = Inlines.isSpace(before), spaceAfter = Inlines.isSpace(after)
            let markBefore = Inlines.isMark(before), markAfter = Inlines.isMark(after)
            let left = !spaceAfter && (!markAfter || spaceBefore || markBefore)
            let right = !spaceBefore && (!markBefore || spaceAfter || markAfter)
            var canOpen = left, canClose = right
            if mark == 95 {
                canOpen = left && (!right || markBefore)
                canClose = right && (!left || markAfter)
            }
            guard canOpen || canClose else { return }
            delims.append(Delim(mark: mark, count: count, whole: count, node: node, prev: top, canOpen: canOpen, canClose: canClose))
            if top != -1 { delims[top].next = delims.count - 1 }
            top = delims.count - 1
        }

        private func scalar(before index: Int) -> Unicode.Scalar {
            var start = index - 1
            while start > 0, s[start] & 0xC0 == 0x80, index - start < 4 { start -= 1 }
            return String(decoding: s[start..<index], as: UTF8.self).unicodeScalars.first ?? " "
        }

        private func scalar(at index: Int) -> Unicode.Scalar {
            var end = index + 1
            while end < s.count, s[end] & 0xC0 == 0x80 { end += 1 }
            return String(decoding: s[index..<end], as: UTF8.self).unicodeScalars.first ?? " "
        }

        private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            if scalar.isASCII { return Byte.isSpace(UInt8(scalar.value)) }
            return scalar.properties.generalCategory == .spaceSeparator
        }

        private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
            if scalar.isASCII { return Byte.isMark(UInt8(scalar.value)) }
            switch scalar.properties.generalCategory {
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
                 .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
                return true
            default:
                return false
            }
        }

        private func addBracket(_ node: Int, _ index: Int, image: Bool) {
            if !brackets.isEmpty { brackets[brackets.count - 1].bracketAfter = true }
            brackets.append(Bracket(node: node, index: index, image: image, delimBefore: top))
        }

        /// A ] closes a link or an image if a [ is waiting and an address follows, in brackets or by name.
        private func closeBracket() {
            pos += 1
            let start = pos
            guard let opener = brackets.last else {
                add(.text, [93])
                return
            }
            guard opener.active else {
                brackets.removeLast()
                add(.text, [93])
                return
            }

            var matched = false, dest: [UInt8] = [], title: [UInt8] = []
            if pos < s.count, s[pos] == 40 {
                pos += 1
                skipGap()
                if let found = destination() {
                    skipGap()
                    if pos > 0, Byte.isSpace(s[pos - 1]), let words = self.title() { title = words }
                    skipGap()
                    if pos < s.count, s[pos] == 41 {
                        pos += 1
                        matched = true
                        dest = found
                    }
                }
                if !matched {
                    pos = start
                    title = []
                }
            }
            if !matched {
                let before = pos
                let length = label()
                var name: ArraySlice<UInt8>?
                if length > 2 {
                    name = s[before..<(before + length)]
                } else if !opener.bracketAfter {
                    // No second label, or an empty one: the text in the first brackets is the name.
                    name = s[opener.index..<start]
                }
                if length == 0 { pos = start }
                if let name, let link = refs[Markdown.name(name)] {
                    dest = link.dest
                    title = link.title
                    matched = true
                }
            }
            guard matched else {
                brackets.removeLast()
                pos = start
                add(.text, [93])
                return
            }

            pieces.append(Piece(kind: opener.image ? .image : .link, dest: dest, title: title))
            let link = pieces.count - 1
            var inside = pieces[opener.node].next
            while inside != -1 {
                let following = pieces[inside].next
                unlink(inside)
                append(inside, to: link)
                inside = following
            }
            append(link, to: 0)
            processEmphasis(opener.delimBefore)
            brackets.removeLast()
            unlink(opener.node)
            // No links inside links: the brackets waiting before this one can no longer open one.
            if !opener.image {
                for index in brackets.indices where !brackets[index].image { brackets[index].active = false }
            }
        }

        /// Skips spaces and tabs, and one line break among them.
        private func skipGap() {
            while pos < s.count, Byte.isGap(s[pos]) { pos += 1 }
            if pos < s.count, s[pos] == 10 {
                pos += 1
                while pos < s.count, Byte.isGap(s[pos]) { pos += 1 }
            }
        }

        /// The length of the link label that starts here, with its brackets, or 0. Steps past it.
        private func label() -> Int {
            guard pos < s.count, s[pos] == 91 else { return 0 }
            var index = pos + 1
            while index < s.count, index - pos <= 1000 {
                let byte = s[index]
                if byte == 93 {
                    let length = index + 1 - pos
                    pos = index + 1
                    return length
                }
                if byte == 91 { return 0 }
                index += byte == 92 && index + 1 < s.count ? 2 : 1
            }
            return 0
        }

        /// The address of a link, in <pointed brackets> or bare. Steps past it.
        private func destination() -> [UInt8]? {
            if pos < s.count, s[pos] == 60 {
                var index = pos + 1
                while index < s.count {
                    let byte = s[index]
                    if byte == 62 {
                        let inner = s[(pos + 1)..<index]
                        pos = index + 1
                        return Markdown.address(Markdown.unescaped(inner))
                    }
                    if byte == 60 || byte == 10 { return nil }
                    if byte == 92, index + 1 < s.count, s[index + 1] != 10 { index += 2 } else { index += 1 }
                }
                return nil
            }
            let start = pos
            var index = pos, open = 0
            while index < s.count {
                let byte = s[index]
                if byte == 92, index + 1 < s.count, Byte.isMark(s[index + 1]) {
                    index += 2
                } else if byte == 40 {
                    open += 1
                    index += 1
                    if open > 32 { return nil }
                } else if byte == 41 {
                    if open < 1 { break }
                    open -= 1
                    index += 1
                } else if byte <= 32 || byte == 127 {
                    break
                } else {
                    index += 1
                }
            }
            if index == start, !(index < s.count && s[index] == 41) { return nil }
            guard open == 0 else { return nil }
            pos = index
            return Markdown.address(Markdown.unescaped(s[start..<index]))
        }

        /// The title of a link, in quotes or round brackets. Steps past it.
        private func title() -> [UInt8]? {
            guard pos < s.count else { return nil }
            let open = s[pos]
            guard open == 34 || open == 39 || open == 40 else { return nil }
            let close: UInt8 = open == 40 ? 41 : open
            var index = pos + 1
            while index < s.count {
                let byte = s[index]
                if byte == close {
                    let inner = s[(pos + 1)..<index]
                    pos = index + 1
                    return Markdown.unescaped(inner)
                }
                if open == 40, byte == 40 { return nil }
                index += byte == 92 && index + 1 < s.count ? 2 : 1
            }
            return nil
        }

        /// A link definition on lines of its own, such as [name]: /address "Title". Steps past it.
        func definition() -> (name: String, dest: [UInt8], title: [UInt8])? {
            let start = pos
            func none() -> (name: String, dest: [UInt8], title: [UInt8])? {
                pos = start
                return nil
            }
            let length = label()
            guard length > 0, pos < s.count, s[pos] == 58 else { return none() }
            pos += 1
            skipGap()
            guard let dest = destination() else { return none() }
            let afterDest = pos
            skipGap()
            var words: [UInt8]?
            if pos != afterDest { words = title() }
            if words == nil { pos = afterDest }
            var ended = lineEnds()
            if !ended, words != nil {
                // What looked like a title was not one; the definition may still end after the address.
                words = nil
                pos = afterDest
                ended = lineEnds()
            }
            let name = Markdown.name(s[start..<(start + length)])
            guard ended, !name.isEmpty else { return none() }
            return (name, dest, words ?? [])
        }

        /// Steps over spaces to the end of the line and past it; false if something else is in the way.
        private func lineEnds() -> Bool {
            var index = pos
            while index < s.count, Byte.isGap(s[index]) { index += 1 }
            guard index == s.count || s[index] == 10 else { return false }
            pos = min(index + 1, s.count)
            return true
        }

        /// A link in pointed brackets: <https://example.com> or <me@example.com>.
        private func autolink() -> Bool {
            let count = s.count
            var index = pos + 1
            guard index < count else { return false }
            if Byte.isLetter(s[index]) {
                var end = index + 1
                while end < count, Byte.isWordy(s[end]) || s[end] == 43 || s[end] == 46 || s[end] == 45 { end += 1 }
                if (2...32).contains(end - index), end < count, s[end] == 58 {
                    end += 1
                    while end < count, s[end] > 32, s[end] != 60, s[end] != 62, s[end] != 127 { end += 1 }
                    if end < count, s[end] == 62 {
                        addLink(to: Array(s[index..<end]), showing: Array(s[index..<end]))
                        pos = end + 1
                        return true
                    }
                }
            }
            // An email address.
            let start = index
            while index < count, Byte.isWordy(s[index]) || Array(".!#$%&'*+/=?^_`{|}~-".utf8).contains(s[index]) { index += 1 }
            guard index > start, index < count, s[index] == 64 else { return false }
            index += 1
            while true {
                let part = index
                while index < count, Byte.isWordy(s[index]) || s[index] == 45 { index += 1 }
                guard index > part, index - part <= 63, s[part] != 45, s[index - 1] != 45, index < count else { return false }
                if s[index] == 62 { break }
                guard s[index] == 46 else { return false }
                index += 1
            }
            let mail = Array(s[start..<index])
            addLink(to: Array("mailto:".utf8) + mail, showing: mail)
            pos = index + 1
            return true
        }

        private func addLink(to dest: [UInt8], showing words: [UInt8]) {
            pieces.append(Piece(kind: .link, dest: Markdown.address(dest)))
            let link = pieces.count - 1
            append(link, to: 0)
            add(.text, words, to: link)
        }

        /// HTML written in the text: a tag, a comment, an instruction, a declaration or CDATA.
        private func htmlTag() -> Bool {
            var end: Int?
            let rest = s[pos...]
            func find(_ closer: String, from: Int) -> Int? {
                let wanted = Array(closer.utf8)
                var index = from
                while index + wanted.count <= s.count {
                    if s[index] == wanted[0], s[index..<(index + wanted.count)].elementsEqual(wanted) { return index + wanted.count }
                    index += 1
                }
                return nil
            }
            if rest.starts(with: Array("<!--".utf8)) {
                if rest.starts(with: Array("<!-->".utf8)) {
                    end = pos + 5
                } else if rest.starts(with: Array("<!--->".utf8)) {
                    end = pos + 6
                } else if !noComment {
                    end = find("-->", from: pos + 4)
                    noComment = end == nil
                }
            } else if rest.starts(with: Array("<![CDATA[".utf8)) {
                if !noCData {
                    end = find("]]>", from: pos + 9)
                    noCData = end == nil
                }
            } else if rest.starts(with: [60, 63]) {
                if !noInstruction {
                    end = find("?>", from: pos + 2)
                    noInstruction = end == nil
                }
            } else if rest.starts(with: [60, 33]) {
                if pos + 2 < s.count, Byte.isLetter(s[pos + 2]), !noDeclaration {
                    end = find(">", from: pos + 3)
                    noDeclaration = end == nil
                }
            } else {
                end = Markdown.tagEnd(s, pos)
            }
            guard let end else { return false }
            add(.raw, Array(s[pos..<end]))
            pos = end
            return true
        }

        // MARK: Emphasis

        /// Pairs up the runs of *, _ and ~ above `bottom`, innermost first, and wraps what lies between
        /// each pair.
        private func processEmphasis(_ bottom: Int) {
            var floors = [Int](repeating: bottom, count: 16)
            var closer = top
            while closer != -1, delims[closer].prev != bottom { closer = delims[closer].prev }
            while closer != -1 {
                let mark = delims[closer].mark, whole = delims[closer].whole
                guard delims[closer].canClose else {
                    closer = delims[closer].next
                    continue
                }
                let kind: Int
                switch mark {
                case 95: kind = 2 + (delims[closer].canOpen ? 3 : 0) + whole % 3
                case 42: kind = 8 + (delims[closer].canOpen ? 3 : 0) + whole % 3
                default: kind = 13 + whole
                }
                var opener = delims[closer].prev, found = false
                while opener != -1, opener != bottom, opener != floors[kind] {
                    let one = delims[opener]
                    if one.mark == mark, one.canOpen {
                        if mark == 126 {
                            found = one.whole == whole
                        } else {
                            // A run that can both open and close does not pair with one whose length makes
                            // the two add up to a multiple of three, unless both are multiples of three.
                            let odd = (delims[closer].canOpen || one.canClose) && whole % 3 != 0 && (one.whole + whole) % 3 == 0
                            found = !odd
                        }
                        if found { break }
                    }
                    opener = delims[opener].prev
                }
                let old = closer
                if found {
                    let use = mark == 126 ? delims[closer].count : (delims[closer].count >= 2 && delims[opener].count >= 2 ? 2 : 1)
                    let openerNode = delims[opener].node, closerNode = delims[closer].node
                    delims[opener].count -= use
                    delims[closer].count -= use
                    pieces[openerNode].bytes.removeLast(use)
                    pieces[closerNode].bytes.removeLast(use)
                    pieces.append(Piece(kind: mark == 126 ? .strike : use == 1 ? .emph : .strong))
                    let wrap = pieces.count - 1
                    var between = pieces[openerNode].next
                    while between != -1, between != closerNode {
                        let following = pieces[between].next
                        unlink(between)
                        append(between, to: wrap)
                        between = following
                    }
                    insert(wrap, after: openerNode)
                    if delims[opener].next != closer {
                        delims[opener].next = closer
                        delims[closer].prev = opener
                    }
                    if delims[opener].count == 0 {
                        unlink(openerNode)
                        remove(opener)
                    }
                    if delims[closer].count == 0 {
                        unlink(closerNode)
                        let following = delims[closer].next
                        remove(closer)
                        closer = following
                    }
                } else {
                    closer = delims[closer].next
                    // Nothing below here can open for a closer of this kind; later searches stop here.
                    floors[kind] = delims[old].prev
                    if !delims[old].canOpen { remove(old) }
                }
            }
            while top != -1, top != bottom { remove(top) }
        }

        private func remove(_ delim: Int) {
            let one = delims[delim]
            if one.prev != -1 { delims[one.prev].next = one.next }
            if one.next == -1 { top = one.prev } else { delims[one.next].prev = one.prev }
        }

        // MARK: The tree of pieces

        @discardableResult private func add(_ kind: Piece.Kind, _ bytes: [UInt8] = [], to parent: Int = 0) -> Int {
            pieces.append(Piece(kind: kind, bytes: bytes))
            append(pieces.count - 1, to: parent)
            return pieces.count - 1
        }

        private func append(_ index: Int, to parent: Int) {
            let last = pieces[parent].last
            pieces[index].parent = parent
            pieces[index].prev = last
            pieces[index].next = -1
            if last != -1 { pieces[last].next = index } else { pieces[parent].first = index }
            pieces[parent].last = index
        }

        private func unlink(_ index: Int) {
            let piece = pieces[index]
            if piece.prev != -1 { pieces[piece.prev].next = piece.next } else if piece.parent != -1 { pieces[piece.parent].first = piece.next }
            if piece.next != -1 { pieces[piece.next].prev = piece.prev } else if piece.parent != -1 { pieces[piece.parent].last = piece.prev }
            pieces[index].parent = -1
            pieces[index].prev = -1
            pieces[index].next = -1
        }

        private func insert(_ index: Int, after sibling: Int) {
            let parent = pieces[sibling].parent, following = pieces[sibling].next
            pieces[index].parent = parent
            pieces[index].prev = sibling
            pieces[index].next = following
            pieces[sibling].next = index
            if following != -1 { pieces[following].prev = index } else if parent != -1 { pieces[parent].last = index }
        }

        // MARK: Writing

        /// Writes what was read as HTML. Nothing here calls itself, however deep the emphasis goes.
        func write(into out: inout [UInt8]) {
            var index = pieces[0].first, links = 0
            while index != -1 {
                let piece = pieces[index]
                var inside = false
                switch piece.kind {
                case .text:
                    // Neighbouring pieces of plain text are written as one, so a bare link can be seen whole.
                    var run = piece.bytes
                    while pieces[index].next != -1, pieces[pieces[index].next].kind == .text {
                        index = pieces[index].next
                        run.append(contentsOf: pieces[index].bytes)
                    }
                    Inlines.write(run, linking: links == 0, into: &out)
                case .soft: out.append(10)
                case .hard: out.append(contentsOf: Array("<br />\n".utf8))
                case .code:
                    out.append(contentsOf: Array("<code>".utf8))
                    Markdown.escape(piece.bytes, into: &out)
                    out.append(contentsOf: Array("</code>".utf8))
                case .raw: out.append(contentsOf: piece.bytes)
                case .image:
                    out.append(contentsOf: Array("<img src=\"".utf8))
                    Markdown.escape(piece.dest, into: &out)
                    out.append(contentsOf: Array("\" alt=\"".utf8))
                    Markdown.escape(plain(index), into: &out)
                    out.append(34)
                    if !piece.title.isEmpty {
                        out.append(contentsOf: Array(" title=\"".utf8))
                        Markdown.escape(piece.title, into: &out)
                        out.append(34)
                    }
                    out.append(contentsOf: Array(" />".utf8))
                case .link:
                    out.append(contentsOf: Array("<a href=\"".utf8))
                    Markdown.escape(piece.dest, into: &out)
                    out.append(34)
                    if !piece.title.isEmpty {
                        out.append(contentsOf: Array(" title=\"".utf8))
                        Markdown.escape(piece.title, into: &out)
                        out.append(34)
                    }
                    out.append(62)
                    links += 1
                    inside = true
                case .emph, .strong, .strike:
                    out.append(contentsOf: Array("<\(Inlines.tag(piece.kind))>".utf8))
                    inside = true
                }
                if inside, pieces[index].first != -1 {
                    index = pieces[index].first
                    continue
                }
                if inside { close(index, &links, into: &out) }
                // On to the next piece, closing what has been written to its end on the way.
                while pieces[index].next == -1 {
                    index = pieces[index].parent
                    if index <= 0 { return }
                    close(index, &links, into: &out)
                }
                index = pieces[index].next
            }
        }

        private func close(_ index: Int, _ links: inout Int, into out: inout [UInt8]) {
            if pieces[index].kind == .link { links -= 1 }
            out.append(contentsOf: Array("</\(Inlines.tag(pieces[index].kind))>".utf8))
        }

        private static func tag(_ kind: Piece.Kind) -> String {
            switch kind {
            case .emph: return "em"
            case .strong: return "strong"
            case .strike: return "del"
            default: return "a"
            }
        }

        /// The plain words under a piece, with no marks: what an image is called, or a page.
        func plain(_ root: Int = 0) -> [UInt8] {
            var out: [UInt8] = []
            var index = pieces[root].first
            while index != -1 {
                switch pieces[index].kind {
                case .text, .code: out.append(contentsOf: pieces[index].bytes)
                case .soft, .hard: out.append(32)
                default: break
                }
                if pieces[index].first != -1 {
                    index = pieces[index].first
                    continue
                }
                while pieces[index].next == -1 {
                    index = pieces[index].parent
                    if index == root || index == -1 { return out }
                }
                index = pieces[index].next
            }
            return out
        }

        /// Writes plain text. With `linking`, a bare address such as https://example.com or
        /// www.example.com becomes a link, as on GitHub.
        private static func write(_ text: [UInt8], linking: Bool, into out: inout [UInt8]) {
            guard linking, text.count > 6, text.contains(46) else {
                Markdown.escape(text, into: &out)
                return
            }
            var index = 0, done = 0
            while index < text.count {
                let byte = text[index] | 32
                if byte == 104 || byte == 119, index == 0 || Byte.isSpace(text[index - 1]) || [42, 95, 126, 40].contains(text[index - 1]),
                   let end = bareLink(text, at: index) {
                    Markdown.escape(text[done..<index], into: &out)
                    let shown = Array(text[index..<end])
                    out.append(contentsOf: Array("<a href=\"".utf8))
                    Markdown.escape(Markdown.address(byte == 119 ? Array("http://".utf8) + shown : shown), into: &out)
                    out.append(contentsOf: [34, 62])
                    Markdown.escape(shown, into: &out)
                    out.append(contentsOf: Array("</a>".utf8))
                    done = end
                    index = end
                } else {
                    index += 1
                }
            }
            Markdown.escape(text[done...], into: &out)
        }

        /// Where the bare address that starts at `at` ends, if one does: http://, https:// or www., a
        /// domain, and what follows up to a space, less any punctuation that closes the sentence.
        private static func bareLink(_ text: [UInt8], at: Int) -> Int? {
            func starts(_ word: String) -> Bool {
                let wanted = Array(word.utf8)
                guard at + wanted.count <= text.count else { return false }
                return !wanted.indices.contains { text[at + $0] | 32 != wanted[$0] | 32 }
            }
            var index = at
            let www = starts("www.")
            if starts("http://") { index += 7 } else if starts("https://") { index += 8 } else if !www { return nil }
            let domain = index
            while index < text.count, Byte.isWordy(text[index]) || [45, 95, 46].contains(text[index]) || text[index] >= 128 { index += 1 }
            var end = index
            while end < text.count, text[end] > 32, text[end] != 60 { end += 1 }
            // Punctuation at the very end belongs to the sentence, not the address.
            while end > domain {
                let last = text[end - 1]
                if [63, 33, 46, 44, 58, 42, 95, 126, 39, 34].contains(last) {
                    end -= 1
                } else if last == 41 {
                    let inside = text[at..<end]
                    guard inside.filter({ $0 == 41 }).count > inside.filter({ $0 == 40 }).count else { break }
                    end -= 1
                } else if last == 59 {
                    // An entity such as &amp; at the end is not part of the address either.
                    var start = end - 2
                    while start > domain, Byte.isWordy(text[start]) { start -= 1 }
                    guard start < end - 2, text[start] == 38 else { break }
                    end = start
                } else {
                    break
                }
            }
            // The domain is words joined by full stops, with no underscore in its last two words.
            let parts = text[domain..<min(index, end)].split(separator: 46, omittingEmptySubsequences: false)
            guard !parts.isEmpty, !parts.contains(where: \.isEmpty), !parts.suffix(2).contains(where: { $0.contains(95) }),
                  !www || parts.count >= 2
            else { return nil }
            return end
        }
    }

    /// A link's name as it is looked up: without its brackets, with spaces evened out, whatever the capitals.
    fileprivate static func name(_ label: ArraySlice<UInt8>) -> String {
        var out: [UInt8] = [], gap = false
        for byte in label.dropFirst().dropLast() {
            if byte == 32 || byte == 9 || byte == 10 || byte == 13 {
                gap = !out.isEmpty
                continue
            }
            if gap { out.append(32) }
            gap = false
            out.append(byte)
        }
        return String(decoding: out, as: UTF8.self).lowercased().uppercased()
    }
}

// MARK: Writing

extension Markdown {
    /// Writes the blocks of a text as HTML.
    fileprivate struct Writer {
        let refs: [String: Link]
        var out: [UInt8] = []
        /// The words of the first heading.
        var title: [UInt8]?

        init(refs: [String: Link]) { self.refs = refs }

        /// Starts a new line, unless one has just been started.
        private mutating func line() {
            if let last = out.last, last != 10 { out.append(10) }
        }

        private mutating func put(_ text: String) {
            out.append(contentsOf: text.utf8)
        }

        private mutating func inlines(_ text: [UInt8]) {
            let reader = Inlines(refs)
            reader.read(text)
            reader.write(into: &out)
        }

        mutating func write(_ block: Block) {
            switch block.kind {
            case .document:
                for child in block.children { write(child) }
            case .quote:
                line()
                put("<blockquote>")
                line()
                for child in block.children { write(child) }
                line()
                put("</blockquote>")
                line()
            case .list:
                line()
                put(block.ordered ? (block.start == 1 ? "<ol>" : "<ol start=\"\(block.start)\">") : "<ul>")
                line()
                for child in block.children { write(child) }
                line()
                put(block.ordered ? "</ol>" : "</ul>")
                line()
            case .item:
                put("<li>")
                for child in block.children { write(child) }
                put("</li>")
                line()
            case .paragraph:
                let item = block.parent?.kind == .item ? block.parent : nil
                // In a list with no blank lines between its items, the items are not wrapped in paragraphs.
                let bare = item?.parent?.tight == true
                if !bare {
                    line()
                    put("<p>")
                }
                var text = block.text
                if let item, item.children.first === block, let box = Writer.box(text) {
                    put(box ? "<input checked=\"\" disabled=\"\" type=\"checkbox\"> " : "<input disabled=\"\" type=\"checkbox\"> ")
                    text.removeFirst(3)
                }
                inlines(text)
                if !bare {
                    put("</p>")
                    line()
                }
            case .heading:
                line()
                put("<h\(block.level)>")
                let reader = Inlines(refs)
                reader.read(block.text)
                reader.write(into: &out)
                if title == nil { title = reader.plain() }
                put("</h\(block.level)>")
                line()
            case .code:
                line()
                put("<pre><code")
                let word = block.info.prefix { !Byte.isSpace($0) }
                if !word.isEmpty {
                    put(" class=\"")
                    if !word.starts(with: Array("language-".utf8)), !word.starts(with: Array("lang-".utf8)) { put("language-") }
                    Markdown.escape(word, into: &out)
                    put("\"")
                }
                put(">")
                Markdown.escape(block.text, into: &out)
                put("</code></pre>")
                line()
            case .html:
                line()
                out.append(contentsOf: block.text)
                line()
            case .rule:
                line()
                put("<hr />")
                line()
            case .table:
                line()
                put("<table>\n<thead>\n")
                row(block.rows[0], "th", block.sides)
                put("</thead>\n")
                if block.rows.count > 1 {
                    put("<tbody>\n")
                    for cells in block.rows.dropFirst() { row(cells, "td", block.sides) }
                    put("</tbody>\n")
                }
                put("</table>")
                line()
            }
        }

        /// One row of a table. A row with too few cells is filled out, and one with too many is cut.
        private mutating func row(_ cells: [[UInt8]], _ tag: String, _ sides: [UInt8]) {
            put("<tr>\n")
            for (index, side) in sides.enumerated() {
                put("<\(tag)")
                if side > 0 { put(" align=\"\(side == 1 ? "left" : side == 2 ? "right" : "center")\"") }
                put(">")
                if index < cells.count { inlines(cells[index]) }
                put("</\(tag)>\n")
            }
            put("</tr>\n")
        }

        /// Whether a list item starts with a task box, [ ] or [x], and if so whether it is ticked.
        private static func box(_ text: [UInt8]) -> Bool? {
            guard text.count > 4, text[0] == 91, text[2] == 93, Byte.isSpace(text[3]), text[1] == 32 || text[1] | 32 == 120,
                  text[4...].contains(where: { !Byte.isSpace($0) })
            else { return nil }
            return text[1] != 32
        }
    }
}
