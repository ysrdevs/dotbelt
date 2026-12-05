import Foundation

/// One value in a PDF file, kept as it is written there so that it can be written out again unchanged.
indirect enum PDFValue {
    case null
    case bool(Bool)
    /// A number, as written.
    case number(String)
    /// A name, as written, without its slash.
    case name(String)
    /// A string, as written, brackets and all.
    case text(Data)
    case array([PDFValue])
    case table(PDFTable)
    /// A pointer to a numbered object: its number and generation.
    case ref(Int, Int)

    var whole: Int? {
        if case .number(let digits) = self { return Int(digits) ?? Double(digits).map { Int($0) } }
        return nil
    }

    var table: PDFTable? {
        if case .table(let table) = self { return table }
        return nil
    }

    var items: [PDFValue]? {
        if case .array(let items) = self { return items }
        return nil
    }

    var isName: String? {
        if case .name(let name) = self { return name }
        return nil
    }

    /// The value as it goes into a file.
    var written: Data {
        var out = Data()
        write(to: &out)
        return out
    }

    fileprivate func write(to out: inout Data) {
        switch self {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let yes): out.append(contentsOf: (yes ? "true" : "false").utf8)
        case .number(let digits): out.append(contentsOf: digits.utf8)
        case .name(let name): out.append(contentsOf: "/\(name)".utf8)
        case .text(let raw): out.append(raw)
        case .ref(let number, let generation): out.append(contentsOf: "\(number) \(generation) R".utf8)
        case .array(let items):
            out.append(contentsOf: "[".utf8)
            for item in items {
                out.append(contentsOf: " ".utf8)
                item.write(to: &out)
            }
            out.append(contentsOf: " ]".utf8)
        case .table(let table):
            out.append(contentsOf: "<<".utf8)
            for key in table.keys {
                out.append(contentsOf: " /\(key) ".utf8)
                table.values[key]?.write(to: &out)
            }
            out.append(contentsOf: " >>".utf8)
        }
    }
}

/// A PDF dictionary. It keeps its entries in the order they were written.
struct PDFTable {
    private(set) var keys: [String] = []
    private(set) var values: [String: PDFValue] = [:]

    subscript(key: String) -> PDFValue? {
        get { values[key] }
        set {
            if let newValue {
                if values[key] == nil { keys.append(key) }
                values[key] = newValue
            } else if values[key] != nil {
                values[key] = nil
                keys.removeAll { $0 == key }
            }
        }
    }
}

/// Reads the numbered objects of a PDF file straight from its bytes: where each one is, what it holds,
/// and which of them are the pages. It reads; it never changes anything. It does not open locked PDFs.
final class PDFParts {
    struct Unreadable: Error {}

    /// Where a numbered object is kept.
    private enum Place {
        case at(Int, generation: Int)
        /// Packed with others inside the object stream of that number, at that position in it.
        case packed(inside: Int, index: Int)
    }

    /// A page: the number of its object, what the object says, and the resources it draws with.
    struct Page {
        let number: Int
        let generation: Int
        let facts: PDFTable
        /// Its resources as written (its own, or handed down from the pages above it), and a name for
        /// where they are written, which pages that share them have in common.
        let resources: PDFValue?
        let shared: String
        /// What the page is handed down from the pages above it when it does not say so itself: its
        /// resources, its sheet (MediaBox), its crop box and its turn (Rotate).
        let handed: PDFTable
    }

    let bytes: Data
    /// The newest trailer: the dictionary that says where the file starts.
    private(set) var trailer = PDFTable()
    /// Where the newest table of objects is in the file.
    private(set) var tableStart = 0
    /// True when the newest table of objects is kept as a stream, as files since PDF 1.5 may.
    private(set) var tableIsStream = false
    private var places: [Int: Place] = [:]
    private var packs: [Int: (data: Data, starts: [Int])] = [:]

    var isLocked: Bool { trailer["Encrypt"] != nil }

    /// The first number free for a new object.
    var free: Int { max(trailer["Size"]?.whole ?? 0, (places.keys.max() ?? 0) + 1) }

    init(_ bytes: Data) throws {
        // Places in the file are counted from 0, which a piece cut from other data is not.
        self.bytes = bytes.startIndex == 0 ? bytes : Data(bytes)
        guard let start = lastStart() else { throw Unreadable() }
        tableStart = start
        var next: Int? = start, seen: Set<Int> = [], first = true
        while let at = next {
            guard seen.insert(at).inserted, seen.count < 10_000 else { throw Unreadable() }
            let found = try table(at: at)
            if first {
                trailer = found.trailer
                tableIsStream = found.stream
                first = false
            }
            if let extra = found.trailer["XRefStm"]?.whole, seen.insert(extra).inserted { _ = try table(at: extra) }
            next = found.trailer["Prev"]?.whole
        }
        guard trailer["Root"] != nil else { throw Unreadable() }
    }

    // MARK: Objects

    /// What a pointer points at; any other value is given back as it is.
    func resolved(_ value: PDFValue?) -> PDFValue? {
        var value = value, hops = 0
        while case .ref(let number, _)? = value, hops < 32 {
            value = try? object(number).value
            hops += 1
        }
        return value
    }

    /// The object with that number: its value, and for a stream the bytes it holds, still packed.
    func object(_ number: Int) throws -> (value: PDFValue, data: Data?) {
        guard let place = places[number] else { return (.null, nil) }
        switch place {
        case .at(let offset, _):
            // An object that has been removed has no place.
            guard offset > 0, offset < bytes.count else { return (.null, nil) }
            var scanner = PDFScanner(bytes, at: offset)
            guard scanner.whole() == number, scanner.whole() != nil, scanner.word("obj") else { throw Unreadable() }
            let value = try scanner.value()
            guard case .table(let facts) = value, scanner.word("stream") else { return (value, nil) }
            scanner.lineEnd()
            let start = scanner.at
            if let length = resolved(facts["Length"])?.whole, length >= 0, start + length <= bytes.count {
                var after = PDFScanner(bytes, at: start + length)
                if after.word("endstream") { return (value, bytes.subdata(in: start..<(start + length))) }
            }
            // The length is missing or wrong: the stream runs to the word that ends it.
            guard let end = bytes.range(of: Data("endstream".utf8), in: start..<bytes.count)?.lowerBound else { throw Unreadable() }
            var stop = end
            if stop > start, bytes[stop - 1] == 0x0A { stop -= 1 }
            if stop > start, bytes[stop - 1] == 0x0D { stop -= 1 }
            return (value, bytes.subdata(in: start..<stop))
        case .packed(let inside, let index):
            let pack = try pack(inside)
            guard index < pack.starts.count else { throw Unreadable() }
            var scanner = PDFScanner(pack.data, at: pack.starts[index])
            return (try scanner.value(), nil)
        }
    }

    /// The generation of an object: 0 unless it has been replaced in an old-style file.
    func generation(of number: Int) -> Int {
        if case .at(_, let generation)? = places[number] { return generation }
        return 0
    }

    /// The bytes of a stream, unpacked. Only the packing used for a file's own tables is understood.
    func unpacked(_ facts: PDFTable, _ data: Data) throws -> Data {
        var filters: [String] = [], settings: [PDFTable?] = []
        switch resolved(facts["Filter"]) {
        case .name(let name)?: filters = [name]
        case .array(let items)?: filters = items.compactMap { resolved($0)?.isName }
        default: break
        }
        switch resolved(facts["DecodeParms"]) {
        case .table(let table)?: settings = [table]
        case .array(let items)?: settings = items.map { resolved($0)?.table }
        default: break
        }
        var data = data
        for (index, filter) in filters.enumerated() {
            guard filter == "FlateDecode" || filter == "Fl" else { throw Unreadable() }
            data = try PDFParts.inflated(data)
            if let how = index < settings.count ? settings[index] : nil { data = try PDFParts.unpredicted(data, how) }
        }
        return data
    }

    // MARK: Pages

    /// Every page, in the order a reader shows them.
    func pages() throws -> [Page] {
        guard let catalog = resolved(trailer["Root"])?.table, case .ref(let top, _)? = catalog["Pages"] else { throw Unreadable() }
        var found: [Page] = [], seen: Set<Int> = []
        func walk(_ number: Int, _ resources: PDFValue?, _ shared: String, _ above: PDFTable, _ depth: Int) throws {
            guard seen.insert(number).inserted, depth < 64, let facts = try object(number).value.table else { throw Unreadable() }
            var resources = resources, shared = shared, handed = above
            for key in ["Resources", "MediaBox", "CropBox", "Rotate"] where facts[key] != nil { handed[key] = facts[key] }
            if let own = facts["Resources"] {
                resources = own
                if case .ref(let target, _) = own { shared = "object \(target)" } else { shared = "inside \(number)" }
            }
            if let kids = resolved(facts["Kids"])?.items {
                for kid in kids {
                    guard case .ref(let child, _) = kid else { throw Unreadable() }
                    try walk(child, resources, shared, handed, depth + 1)
                }
            } else {
                if resources == nil { shared = "inside \(number)" }
                found.append(Page(number: number, generation: generation(of: number), facts: facts, resources: resources, shared: shared, handed: handed))
            }
        }
        try walk(top, nil, "", PDFTable(), 0)
        return found
    }

    // MARK: Tables of objects

    /// The number after the last "startxref" in the file.
    private func lastStart() -> Int? {
        let tail = max(bytes.count - 4096, 0)..<bytes.count
        guard let word = bytes.range(of: Data("startxref".utf8), options: .backwards, in: tail) else { return nil }
        var scanner = PDFScanner(bytes, at: word.upperBound)
        guard let start = scanner.whole(), start > 0, start < bytes.count else { return nil }
        return start
    }

    /// Reads one table of objects, old style or stream, and keeps the places of objects not yet known
    /// (the newest table is read first, and it is the one that counts).
    private func table(at offset: Int) throws -> (trailer: PDFTable, stream: Bool) {
        guard offset >= 0, offset < bytes.count else { throw Unreadable() }
        var scanner = PDFScanner(bytes, at: offset)
        if scanner.word("xref") {
            while true {
                let before = scanner.at
                guard let first = scanner.whole(), let count = scanner.whole() else {
                    scanner.at = before
                    break
                }
                for index in 0..<count {
                    guard let offset = scanner.whole(), let generation = scanner.whole() else { throw Unreadable() }
                    let used = scanner.word("n")
                    if !used, !scanner.word("f") { throw Unreadable() }
                    if used, places[first + index] == nil { places[first + index] = .at(offset, generation: generation) }
                    else if !used, places[first + index] == nil { places[first + index] = .at(-1, generation: generation) }
                }
            }
            guard scanner.word("trailer"), let trailer = try scanner.value().table else { throw Unreadable() }
            return (trailer, false)
        }
        guard scanner.whole() != nil, scanner.whole() != nil, scanner.word("obj"), let facts = try scanner.value().table,
              facts["Type"]?.isName == "XRef", scanner.word("stream")
        else { throw Unreadable() }
        scanner.lineEnd()
        guard let length = facts["Length"]?.whole, length >= 0, scanner.at + length <= bytes.count else { throw Unreadable() }
        let data = try unpacked(facts, bytes.subdata(in: scanner.at..<(scanner.at + length)))
        guard let widths = facts["W"]?.items?.compactMap(\.whole), widths.count == 3, widths.allSatisfy({ $0 >= 0 && $0 <= 8 }) else { throw Unreadable() }
        let size = facts["Size"]?.whole ?? 0
        let runs = facts["Index"]?.items?.compactMap(\.whole) ?? [0, size]
        let row = widths.reduce(0, +)
        guard row > 0, runs.count % 2 == 0 else { throw Unreadable() }
        var at = data.startIndex
        func field(_ width: Int, _ usual: Int) -> Int {
            if width == 0 { return usual }
            var value = 0
            for _ in 0..<width {
                value = value << 8 | Int(data[at])
                at += 1
            }
            return value
        }
        for run in stride(from: 0, to: runs.count, by: 2) {
            for index in 0..<runs[run + 1] {
                guard at + row <= data.endIndex else { throw Unreadable() }
                let kind = field(widths[0], 1), second = field(widths[1], 0), third = field(widths[2], 0)
                let number = runs[run] + index
                guard places[number] == nil else { continue }
                switch kind {
                case 1: places[number] = .at(second, generation: third)
                case 2: places[number] = .packed(inside: second, index: third)
                default: places[number] = .at(-1, generation: third)
                }
            }
        }
        return (facts, true)
    }

    /// An object stream, unpacked, with where each object in it starts.
    private func pack(_ number: Int) throws -> (data: Data, starts: [Int]) {
        if let pack = packs[number] { return pack }
        let object = try object(number)
        guard let facts = object.value.table, let packed = object.data, let count = facts["N"]?.whole, let first = facts["First"]?.whole,
              count >= 0, count < 1_000_000
        else { throw Unreadable() }
        let data = try unpacked(facts, packed)
        var scanner = PDFScanner(data, at: data.startIndex), starts: [Int] = []
        for _ in 0..<count {
            guard scanner.whole() != nil, let offset = scanner.whole() else { throw Unreadable() }
            starts.append(data.startIndex + first + offset)
        }
        packs[number] = (data, starts)
        return (data, starts)
    }

    // MARK: Unpacking

    /// Unpacks data squeezed the zlib way, as most streams in a PDF are.
    static func inflated(_ data: Data) throws -> Data {
        // The first two bytes are zlib's own heading, which the system's unpacker does not want.
        guard data.count > 2, let out = try? (data.dropFirst(2) as NSData).decompressed(using: .zlib) else { throw Unreadable() }
        return out as Data
    }

    /// Undoes the row-by-row guessing PNG uses, which the tables of objects in a PDF are often packed with.
    private static func unpredicted(_ data: Data, _ how: PDFTable) throws -> Data {
        let predictor = how["Predictor"]?.whole ?? 1
        if predictor < 10 {
            if predictor == 1 { return data }
            throw Unreadable()
        }
        let width = (how["Columns"]?.whole ?? 1) * (how["Colors"]?.whole ?? 1) * (how["BitsPerComponent"]?.whole ?? 8) / 8
        let step = max((how["Colors"]?.whole ?? 1) * (how["BitsPerComponent"]?.whole ?? 8) / 8, 1)
        guard width > 0 else { throw Unreadable() }
        let source = [UInt8](data)
        var out = [UInt8](), last = [UInt8](repeating: 0, count: width)
        out.reserveCapacity(source.count)
        var at = 0
        while at + 1 + width <= source.count {
            let kind = source[at]
            var row = Array(source[(at + 1)..<(at + 1 + width)])
            for index in 0..<width {
                let left = index >= step ? Int(row[index - step]) : 0, up = Int(last[index])
                let corner = index >= step ? Int(last[index - step]) : 0
                var guess = 0
                switch kind {
                case 1: guess = left
                case 2: guess = up
                case 3: guess = (left + up) / 2
                case 4:
                    let estimate = left + up - corner
                    let a = abs(estimate - left), b = abs(estimate - up), c = abs(estimate - corner)
                    guess = a <= b && a <= c ? left : (b <= c ? up : corner)
                default: break
                }
                row[index] = UInt8((Int(row[index]) + guess) & 0xFF)
            }
            out += row
            last = row
            at += 1 + width
        }
        return Data(out)
    }
}

/// Reads PDF values from bytes, one after another.
struct PDFScanner {
    private let bytes: Data
    var at: Int

    init(_ bytes: Data, at: Int) {
        self.bytes = bytes
        self.at = at
    }

    private static let spaces: Set<UInt8> = [0x00, 0x09, 0x0A, 0x0C, 0x0D, 0x20]
    private static let breaks: Set<UInt8> = [0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25]

    private var byte: UInt8? { at < bytes.endIndex ? bytes[at] : nil }

    /// Steps over spaces and comments.
    private mutating func skip() {
        while let next = byte {
            if PDFScanner.spaces.contains(next) {
                at += 1
            } else if next == 0x25 {
                while let inside = byte, inside != 0x0A, inside != 0x0D { at += 1 }
            } else {
                return
            }
        }
    }

    /// Steps over the end of the line after the word "stream".
    mutating func lineEnd() {
        if byte == 0x0D { at += 1 }
        if byte == 0x0A { at += 1 }
    }

    /// The run of plain characters here: a number or a word.
    private mutating func run() -> String {
        let start = at
        while let next = byte, !PDFScanner.spaces.contains(next), !PDFScanner.breaks.contains(next) { at += 1 }
        return String(decoding: bytes[start..<at], as: UTF8.self)
    }

    /// A whole number, if one is next.
    mutating func whole() -> Int? {
        skip()
        let start = at
        guard let number = Int(run()) else {
            at = start
            return nil
        }
        return number
    }

    /// Steps over `word` if it is next, and says whether it was.
    mutating func word(_ word: String) -> Bool {
        skip()
        let start = at
        if run() == word { return true }
        at = start
        return false
    }

    /// The value that is next.
    mutating func value(depth: Int = 0) throws -> PDFValue {
        skip()
        guard let first = byte, depth < 200 else { throw PDFParts.Unreadable() }
        switch first {
        case 0x2F:
            at += 1
            return .name(run())
        case 0x28:
            let start = at
            var open = 0
            while let next = byte {
                at += 1
                if next == 0x5C { at += 1 } else if next == 0x28 { open += 1 } else if next == 0x29 {
                    open -= 1
                    if open == 0 { return .text(bytes.subdata(in: start..<min(at, bytes.endIndex))) }
                }
            }
            throw PDFParts.Unreadable()
        case 0x3C:
            if at + 1 < bytes.endIndex, bytes[at + 1] == 0x3C {
                at += 2
                var table = PDFTable()
                while true {
                    skip()
                    if byte == 0x3E, at + 1 < bytes.endIndex, bytes[at + 1] == 0x3E {
                        at += 2
                        return .table(table)
                    }
                    guard case .name(let key) = try value(depth: depth + 1) else { throw PDFParts.Unreadable() }
                    table[key] = try value(depth: depth + 1)
                }
            }
            let start = at
            while let next = byte {
                at += 1
                if next == 0x3E { return .text(bytes.subdata(in: start..<at)) }
            }
            throw PDFParts.Unreadable()
        case 0x5B:
            at += 1
            var items: [PDFValue] = []
            while true {
                skip()
                if byte == 0x5D {
                    at += 1
                    return .array(items)
                }
                items.append(try value(depth: depth + 1))
            }
        default:
            let start = at
            let word = run()
            switch word {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default: break
            }
            guard !word.isEmpty, Double(word) != nil else {
                at = start
                throw PDFParts.Unreadable()
            }
            // Two whole numbers and an R make a pointer to another object.
            if let number = Int(word), number >= 0 {
                let after = at
                if let generation = whole(), generation >= 0, self.word("R") { return .ref(number, generation) }
                at = after
            }
            return .number(word)
        }
    }
}
