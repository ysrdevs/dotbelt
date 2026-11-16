import CommonCrypto
import Foundation

/// The strong lock for PDFs, written here because macOS only makes the old weak one. It is AES-256 as
/// ISO 32000-2 describes it (V 5, R 6): `lock` reads a plain PDF and writes it again with every string
/// and every stream encrypted. `File` reads a PDF part by part, and can open one locked this way, which
/// is how the checks prove the lock.
enum PDFLock {
    /// Why a PDF could not be read or locked, in a few words for whoever looks into it. The tool that
    /// meets one says something plainer.
    struct Trouble: Error, CustomStringConvertible {
        let why: String
        init(_ why: String) { self.why = why }
        var description: String { why }
    }

    // MARK: - Locking

    /// Writes the plain PDF at `plain` again at `place`, locked. `user` opens it within the limits
    /// given; `owner` opens it free of them. Both are passwords as `prepared` makes them. Nothing is left
    /// at `place` when it fails or is stopped. `watch` is told how far along it is, and may throw to stop.
    static func lock<Source: RandomNumberGenerator>(
        _ plain: URL, to place: URL, user: [UInt8], owner: [UInt8], printing: Bool = true, copying: Bool = true,
        using source: inout Source, watch: (Double) throws -> Void = { _ in }
    ) throws {
        let file = try File(plain)
        guard !file.isLocked else { throw Trouble("the file is locked already") }
        guard case .pointer(let catalog, _)? = file.trailer["Root"] else { throw Trouble("the file names no catalog") }

        func random(_ count: Int) -> [UInt8] {
            var made: [UInt8] = []
            made.reserveCapacity(count + 8)
            while made.count < count { withUnsafeBytes(of: source.next()) { made += $0 } }
            return Array(made.prefix(count))
        }
        let key = random(32)
        let seal = Seal(key: key, user: user, owner: owner, allowed: Seal.rights(printing: printing, copying: copying), random: random)
        // Told often enough for a bar and for Stop, but not once for each of a great many small parts.
        var told = -1.0
        func tell(_ read: Int) throws {
            let done = Double(read) / Double(file.bytes.count)
            guard done - told >= 0.002 else { return }
            told = done
            try watch(done)
        }

        let sink = try Sink(place)
        do {
            // This lock came after PDF 1.7, so an older file is marked as 1.7 with Adobe's eighth extension.
            let newer = file.version.major >= 2
            try sink.add(Array("%PDF-\(newer ? "\(file.version.major).\(file.version.minor)" : "1.7")\n%".utf8) + [0xE2, 0xE3, 0xCF, 0xD3, 10])
            var spots: [Int: (offset: Int, generation: Int)] = [:]
            for number in file.numbers {
                let part = try file.part(number)
                try tell(file.spots[number]?.offset ?? 0)
                var value = number == catalog && !newer ? extended(part.value) : part.value
                value = value.changing { Cipher.sealed($0, key, iv: random(16)) }
                spots[number] = (sink.count, part.generation)
                var text = Array("\(number) \(part.generation) obj\n".utf8)
                guard let stream = part.stream else {
                    value.spell(into: &text)
                    try sink.add(text + Array("\nendobj\n".utf8))
                    continue
                }
                value = value.setting("Length", .number(String(Cipher.sealedSize(stream.count))))
                value.spell(into: &text)
                try sink.add(text + Array("\nstream\n".utf8))
                try Cipher.seal(file.bytes, stream, key, iv: random(16), into: sink) { done in
                    try tell(stream.lowerBound + done)
                }
                try sink.add(Array("\nendstream\nendobj\n".utf8))
            }

            // The lock itself is one more part, which is not encrypted. Neither is the trailer.
            let size = max((file.numbers.max() ?? 0) + 1, min(file.trailer["Size"]?.whole ?? 0, File.most))
            spots[size] = (sink.count, 0)
            var text = Array("\(size) 0 obj\n".utf8)
            seal.table.spell(into: &text)
            try sink.add(text + Array("\nendobj\n".utf8))

            // The table gives each place in ten digits, which is as large as a PDF of this build can be.
            let table = sink.count
            guard table < 10_000_000_000 else { throw Trouble("the file is too large for its table") }
            // Each line of it is 20 bytes: ten digits of where, five of the generation, and n for in use
            // or f for free. Unused numbers are chained together, each naming the next, the last naming 0.
            var lines = [UInt8](repeating: UInt8(ascii: " "), count: 20 * (size + 1))
            func put(_ number: Int, digits: Int, at start: Int) {
                var left = number
                for index in stride(from: start + digits - 1, through: start, by: -1) {
                    lines[index] = UInt8(ascii: "0") + UInt8(left % 10)
                    left /= 10
                }
            }
            var unused = 0
            for number in stride(from: size, through: 0, by: -1) {
                let spot = spots[number], line = number * 20
                put(spot?.offset ?? unused, digits: 10, at: line)
                put(spot?.generation ?? 65535, digits: 5, at: line + 11)
                lines[line + 17] = UInt8(ascii: spot == nil ? "f" : "n")
                lines[line + 19] = 10
                if spot == nil { unused = number }
            }
            text = Array("xref\n0 \(size + 1)\n".utf8) + lines
            var trailer = Value.table(file.trailer.pairs.filter { !["Size", "Prev", "XRefStm", "Encrypt"].contains($0.key) })
            trailer = trailer.setting("Size", .number(String(size + 1))).setting("Encrypt", .pointer(size, 0))
            if case .list(let names)? = trailer["ID"], names.count == 2 {} else {
                let name = Value.string(random(16))
                trailer = trailer.setting("ID", .list([name, name]))
            }
            text += "trailer\n".utf8
            trailer.spell(into: &text)
            try sink.add(text + Array("\nstartxref\n\(table)\n%%EOF\n".utf8))
            try watch(1)
            try sink.close()
        } catch {
            sink.abandon()
            try? FileManager.default.removeItem(at: place)
            throw error
        }
    }

    /// Adds to a PDF's catalog the note that the file uses Adobe's eighth extension to PDF 1.7, which
    /// is where this lock was first written down.
    private static func extended(_ catalog: Value) -> Value {
        let level = Value.table([Pair(key: "BaseVersion", value: .name("1.7")), Pair(key: "ExtensionLevel", value: .number("8"))])
        guard let notes = catalog["Extensions"] else {
            return catalog.setting("Extensions", .table([Pair(key: "ADBE", value: level)]))
        }
        guard case .table = notes, notes["ADBE"] == nil else { return catalog }
        return catalog.setting("Extensions", notes.setting("ADBE", level))
    }

    // MARK: - Passwords

    /// A password as the standard wants it before it is hashed: tidied by the SASLprep rules (RFC 4013),
    /// then as UTF-8, and no more than 127 bytes. Odd spaces become plain ones, unseen characters go,
    /// and letters are joined to their accents, so that a password typed in two ways comes out as one.
    /// Characters newer than those rules, such as emoji, are let through. Throws for a password that
    /// the rules forbid.
    static func prepared(_ password: String) throws -> [UInt8] {
        var kept = String.UnicodeScalarView()
        for scalar in password.unicodeScalars where !Letters.unseen(scalar.value) {
            kept.append(Letters.space(scalar.value) ? " " : scalar)
        }
        let text = String(kept).precomposedStringWithCompatibilityMapping
        if text.unicodeScalars.contains(where: { Letters.banned($0.value) }) {
            throw Problem("That password has a character in it that a PDF password cannot hold, such as a tab. Use letters, digits, signs and spaces.")
        }
        // Writing that runs from right to left may not be mixed with writing that runs the other way.
        let scalars = Array(text.unicodeScalars)
        if scalars.contains(where: Letters.leftward) {
            let mixed = scalars.contains(where: Letters.rightward)
            if mixed || !Letters.leftward(scalars[0]) || !Letters.leftward(scalars[scalars.count - 1]) {
                throw Problem("A PDF password with Hebrew or Arabic letters in it must begin and end with one, and hold no letters of another kind.")
            }
        }
        guard !text.isEmpty else { throw Problem("That password has nothing in it that a PDF can use.") }
        return Array(text.utf8.prefix(127))
    }

    /// The bytes the Mac's own PDF reader makes of a password as it is typed, which is not always what
    /// the standard says. Measured on macOS 27.2: PDFKit goes through the password one unit of text at a
    /// time, takes the whole character that unit belongs to, and splits letters from their accents
    /// rather than joining them. So "ä" becomes "a" and two dots, and a character that takes several
    /// units, such as an emoji, is taken once for each of them.
    static func macSpelling(_ password: String) -> [UInt8] {
        let text = password as NSString
        var made = ""
        for index in 0..<text.length {
            let piece = text.substring(with: text.rangeOfComposedCharacterSequence(at: index))
            if piece.unicodeScalars.count == 1, let only = piece.unicodeScalars.first?.value {
                if Letters.unseen(only) { continue }
                if Letters.space(only) { made += " "; continue }
            }
            made += piece.decomposedStringWithCompatibilityMapping
        }
        return Array(made.utf8.prefix(127))
    }

    /// The kinds of character the password rules treat specially (RFC 3454, tables B.1, C and D).
    private enum Letters {
        /// Characters that are left out: soft hyphens, joiners and the like.
        static func unseen(_ code: UInt32) -> Bool {
            switch code {
            case 0xAD, 0x34F, 0x1806, 0x180B...0x180D, 0x200B...0x200D, 0x2060, 0xFE00...0xFE0F, 0xFEFF: return true
            default: return false
            }
        }

        /// Spaces that are not the plain one.
        static func space(_ code: UInt32) -> Bool {
            switch code {
            case 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: return true
            default: return false
            }
        }

        /// Characters no password may hold: controls, private and unused codes, marks that change the
        /// direction of writing, and tags.
        static func banned(_ code: UInt32) -> Bool {
            switch code {
            case 0...0x1F, 0x7F...0x9F, 0x6DD, 0x70F, 0x180E, 0x2028, 0x2029, 0x2061...0x2063, 0x206A...0x206F,
                 0xFFF9...0xFFFD, 0x1D173...0x1D17A, 0xE000...0xF8FF, 0xF0000...0xFFFFD, 0x100000...0x10FFFD,
                 0xFDD0...0xFDEF, 0x2FF0...0x2FFB, 0x340, 0x341, 0x200E, 0x200F, 0x202A...0x202E, 0xE0001, 0xE0020...0xE007F:
                return true
            default: return code & 0xFFFE == 0xFFFE
            }
        }

        /// Letters written from right to left: Hebrew, Arabic and their neighbours. Near enough to the
        /// rules' own table, which was drawn up before some of these alphabets were added.
        static func leftward(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x5BE, 0x5C0, 0x5C3, 0x61B, 0x61F, 0x66D: return true
            case 0x590...0x8FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFC, 0x10800...0x10FFF, 0x1E800...0x1EFFF: return letter(scalar)
            default: return false
            }
        }

        /// Letters written from left to right, which is every other letter.
        static func rightward(_ scalar: Unicode.Scalar) -> Bool {
            letter(scalar) && !leftward(scalar)
        }

        private static func letter(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .letterNumber, .spacingMark: return true
            default: return false
            }
        }
    }

    // MARK: - What a PDF is made of

    /// One thing in a PDF: nothing, yes or no, a number, a name, a string, a list, a dictionary, or a
    /// pointer to a numbered part of the file.
    indirect enum Value: Equatable {
        case null
        case flag(Bool)
        /// As it is written in the file, so that it goes back exactly as it was.
        case number(String)
        /// With any `#41` in it already read as the byte it stands for.
        case name(String)
        /// The bytes it holds, whichever way it was written.
        case string([UInt8])
        case list([Value])
        case table([Pair])
        case pointer(Int, Int)

        var pairs: [Pair] {
            if case .table(let pairs) = self { return pairs }
            return []
        }

        /// What a dictionary holds under `key`.
        subscript(key: String) -> Value? {
            pairs.last { $0.key == key }?.value
        }

        var whole: Int? {
            if case .number(let text) = self { return Int(text) }
            return nil
        }

        /// A dictionary with `key` set to `value`.
        func setting(_ key: String, _ value: Value) -> Value {
            var pairs = self.pairs.filter { $0.key != key }
            pairs.append(Pair(key: key, value: value))
            return .table(pairs)
        }

        /// The same thing with every string in it changed by `change`, however deep. The one string the
        /// standard leaves alone is the signature held in a signature's own dictionary.
        func changing(_ change: ([UInt8]) throws -> [UInt8]) rethrows -> Value {
            switch self {
            case .string(let bytes): return .string(try change(bytes))
            case .list(let items): return .list(try items.map { try $0.changing(change) })
            case .table(let pairs):
                let signed = self["Type"] == .name("Sig") && self["ByteRange"] != nil
                return .table(try pairs.map { pair in
                    signed && pair.key == "Contents" ? pair : Pair(key: pair.key, value: try pair.value.changing(change))
                })
            default: return self
            }
        }

        /// Writes it out as PDF, with strings in hex, starting a new line now and then.
        func spell(into text: inout [UInt8]) {
            var line = text.count
            spell(into: &text, &line)
        }

        private func spell(into text: inout [UInt8], _ line: inout Int) {
            func gap() {
                if text.count - line > 72 {
                    text.append(10)
                    line = text.count
                } else {
                    text.append(32)
                }
            }
            switch self {
            case .null: text += "null".utf8
            case .flag(let on): text += (on ? "true" : "false").utf8
            case .number(let digits): text += digits.utf8
            case .name(let name):
                text.append(UInt8(ascii: "/"))
                for scalar in name.unicodeScalars {
                    let byte = UInt8(truncatingIfNeeded: scalar.value)
                    if Scan.isPlain(byte), byte < 127, byte != UInt8(ascii: "#") {
                        text.append(byte)
                    } else {
                        text += [UInt8(ascii: "#"), Value.hex[Int(byte >> 4)], Value.hex[Int(byte & 15)]]
                    }
                }
            case .string(let bytes):
                text.append(UInt8(ascii: "<"))
                for byte in bytes { text += [Value.hex[Int(byte >> 4)], Value.hex[Int(byte & 15)]] }
                text.append(UInt8(ascii: ">"))
            case .list(let items):
                text.append(UInt8(ascii: "["))
                for item in items {
                    gap()
                    item.spell(into: &text, &line)
                }
                gap()
                text.append(UInt8(ascii: "]"))
            case .table(let pairs):
                text += "<<".utf8
                for pair in pairs {
                    gap()
                    Value.name(pair.key).spell(into: &text, &line)
                    text.append(32)
                    pair.value.spell(into: &text, &line)
                }
                gap()
                text += ">>".utf8
            case .pointer(let number, let generation): text += "\(number) \(generation) R".utf8
            }
        }

        private static let hex = Array("0123456789abcdef".utf8)
    }

    /// One entry of a dictionary.
    struct Pair: Equatable {
        var key: String
        var value: Value
    }

    /// One numbered part of a PDF: what it holds and, if it is a stream, where in the file its bytes are.
    struct Part {
        let number: Int
        let generation: Int
        let value: Value
        let stream: Range<Int>?
    }

    // MARK: - Reading

    /// A PDF opened for reading. It is read the way the format means it to be: from the table at its
    /// end that says where each part is, then part by part. It takes files with a plain table (what
    /// PDFKit writes) and says so when it meets the packed kind, rather than guess.
    final class File {
        let bytes: UnsafeRawBufferPointer
        private(set) var version = (major: 1, minor: 0)
        /// The dictionary at the end of the file.
        private(set) var trailer = Value.table([])
        /// Where each part in use begins, and its generation.
        private(set) var spots: [Int: (offset: Int, generation: Int)] = [:]
        /// How many tables the file has: more than one when it was added to after it was first saved.
        private(set) var tables = 0
        /// Every place where a part or a table begins, in order, to tell where the one before it ends.
        private var starts: [Int] = []
        private var seal: Seal?
        private var key: [UInt8]?
        /// The highest number a part of a PDF may have.
        static let most = 8_388_607

        init(_ url: URL) throws {
            let descriptor = Darwin.open(url.path, O_RDONLY)
            guard descriptor >= 0 else { throw Trouble("the file cannot be opened") }
            defer { close(descriptor) }
            var facts = stat()
            guard fstat(descriptor, &facts) == 0, facts.st_size > 0 else { throw Trouble("the file is empty") }
            let length = Int(facts.st_size)
            guard let start = mmap(nil, length, PROT_READ, MAP_PRIVATE, descriptor, 0), start != MAP_FAILED else {
                throw Trouble("the file cannot be read")
            }
            bytes = UnsafeRawBufferPointer(start: start, count: length)
            try readHeader()
            try readTables()
            if let lock = trailer["Encrypt"] {
                var facts = lock
                if case .pointer(let number, _) = lock { facts = try part(number).value }
                seal = try? Seal(facts)
            }
        }

        deinit {
            munmap(UnsafeMutableRawPointer(mutating: bytes.baseAddress), bytes.count)
        }

        var isLocked: Bool { trailer["Encrypt"] != nil }

        /// The numbers of the parts in use, in the order they lie in the file.
        var numbers: [Int] {
            spots.keys.sorted { spots[$0]!.offset < spots[$1]!.offset }
        }

        /// Tries a password, as `prepared` makes it, on a PDF locked the strong way. Gives true when it
        /// is the owner's, false when it is the user's, and nil when it is neither or the lock is of
        /// another kind. Once one has fitted, `part` and `data` give everything decrypted.
        func open(with password: [UInt8]) -> Bool? {
            guard let seal, let found = seal.key(for: password) else { return nil }
            key = found.key
            return found.owner
        }

        /// Reads one part. In a locked PDF that has been opened, its strings come back decrypted.
        func part(_ number: Int) throws -> Part {
            guard let spot = spots[number] else { throw Trouble("part \(number) is missing") }
            var scan = Scan(bytes: bytes, at: spot.offset)
            let found = (try? scan.whole(), try? scan.whole())
            scan.skipSpace()
            guard found.0 == number, found.1 == spot.generation, scan.word("obj") else {
                throw Trouble("part \(number) is not where the file says it is")
            }
            var value = try scan.value()
            var stream: Range<Int>?
            scan.skipSpace()
            if scan.word("stream") {
                guard case .table = value else { throw Trouble("part \(number) is a stream with no dictionary") }
                // The stream's bytes begin on the next line.
                let after = scan.at
                if scan.at < bytes.count, bytes[scan.at] == 13 { scan.at += 1 }
                if scan.at < bytes.count, bytes[scan.at] == 10 { scan.at += 1 }
                guard scan.at > after else { throw Trouble("part \(number) has a stream that does not begin on a new line") }
                let end = try streamEnd(from: scan.at, said: value["Length"], inPartAt: spot.offset)
                stream = scan.at..<end
                scan.at = end
                scan.skipBlank()
                guard scan.word("endstream") else { throw Trouble("part \(number) has a stream with no end") }
            }
            scan.skipSpace()
            guard scan.word("endobj") else { throw Trouble("part \(number) has no end") }
            // The lock's own dictionary is the one part that is never encrypted.
            if let key, trailer["Encrypt"] != .pointer(number, spot.generation) {
                value = try value.changing { try Cipher.opened($0, key) }
            }
            return Part(number: number, generation: spot.generation, value: value, stream: stream)
        }

        /// The bytes of a stream, decrypted when the PDF is locked and has been opened.
        func data(of part: Part) throws -> [UInt8] {
            guard let stream = part.stream else { return [] }
            let held = Array(UnsafeRawBufferPointer(rebasing: bytes[stream]))
            guard let key else { return held }
            return try Cipher.opened(held, key)
        }

        private func readHeader() throws {
            let mark = Array("%PDF-".utf8)
            guard bytes.count > 8, bytes.prefix(5).elementsEqual(mark),
                  let major = Scan.digit(bytes[5]), bytes[6] == UInt8(ascii: "."), let minor = Scan.digit(bytes[7])
            else { throw Trouble("the file does not begin as a PDF does") }
            version = (major, minor)
        }

        /// Reads the table at the end of the file, and any older ones it names, the newest winning.
        private func readTables() throws {
            // The last lines of a PDF say where its table begins.
            let word = Array("startxref".utf8)
            var at = bytes.count - word.count
            let floor = max(0, bytes.count - 2048)
            while at >= floor, !bytes[at..<at + word.count].elementsEqual(word) { at -= 1 }
            guard at >= floor else { throw Trouble("the file does not say where its table is") }
            var scan = Scan(bytes: bytes, at: at + word.count)
            var next: Int? = try scan.whole()

            var seen: Set<Int> = [], unused: Set<Int> = []
            while let spot = next {
                guard spot < bytes.count, seen.insert(spot).inserted else { throw Trouble("the file's table leads nowhere") }
                scan = Scan(bytes: bytes, at: spot)
                scan.skipSpace()
                guard scan.word("xref") else {
                    // A numbered part here is a table of the newer kind, packed in a stream.
                    let packed = scan.at < bytes.count && Scan.digit(bytes[scan.at]) != nil
                    throw Trouble(packed ? "the file keeps its table packed in a stream, which is not read here" : "the file's table is not where the file says it is")
                }
                starts.append(spot)
                tables += 1
                while true {
                    scan.skipSpace()
                    if scan.word("trailer") { break }
                    let first = try scan.whole(), count = try scan.whole()
                    guard count <= bytes.count / 16, first <= File.most, count <= File.most + 1 - first else {
                        throw Trouble("the file's table is longer than the file, or than any PDF may be")
                    }
                    for number in first..<first + count {
                        let offset = try scan.whole(), generation = try scan.whole()
                        scan.skipSpace()
                        guard scan.at < bytes.count, [UInt8(ascii: "n"), UInt8(ascii: "f")].contains(bytes[scan.at]), generation <= 65535 else {
                            throw Trouble("the file's table has a line that is not one")
                        }
                        let used = bytes[scan.at] == UInt8(ascii: "n")
                        scan.at += 1
                        guard spots[number] == nil, !unused.contains(number) else { continue }
                        if used {
                            guard offset < bytes.count else { throw Trouble("part \(number) lies past the end of the file") }
                            spots[number] = (offset, generation)
                        } else {
                            unused.insert(number)
                        }
                    }
                }
                let found = try scan.value()
                guard case .table = found else { throw Trouble("the file's last lines are not a dictionary") }
                guard found["XRefStm"] == nil else { throw Trouble("the file keeps part of its table packed in a stream, which is not read here") }
                if tables == 1 { trailer = found }
                next = nil
                if let older = found["Prev"] {
                    guard let offset = older.whole else { throw Trouble("the file's older table cannot be found") }
                    next = offset
                }
            }
            starts = (starts + spots.values.map(\.offset) + [bytes.count]).sorted()
        }

        /// Where a stream's bytes end. Its dictionary should say how long it is, in a number of its own
        /// or one kept in another part. PDFKit sometimes leaves that out (for the font of a form field),
        /// and then the stream ends where its part does: just before the next part begins.
        private func streamEnd(from start: Int, said: Value?, inPartAt offset: Int) throws -> Int {
            var length = said?.whole
            if case .pointer(let number, _)? = said, let spot = spots[number], spot.offset != offset {
                var scan = Scan(bytes: bytes, at: spot.offset)
                let found = (try? scan.whole(), try? scan.whole())
                scan.skipSpace()
                if found.0 == number, found.1 != nil, scan.word("obj") { length = (try? scan.value())?.whole }
            }
            if let length, length >= 0, length <= bytes.count - start {
                var scan = Scan(bytes: bytes, at: start + length)
                scan.skipBlank()
                if scan.word("endstream") { return start + length }
            }

            // The next place where something begins, found by halving the list of them.
            var low = 0, high = starts.count
            while low < high {
                let middle = (low + high) / 2
                if starts[middle] > offset { high = middle } else { low = middle + 1 }
            }
            let word = Array("endobj".utf8), close = Array("endstream".utf8)
            var end = low < starts.count ? starts[low] : bytes.count
            func back(over text: [UInt8]) -> Bool {
                while end > start, Scan.isSpace(bytes[end - 1]) { end -= 1 }
                guard end - text.count >= start, bytes[end - text.count..<end].elementsEqual(text) else { return false }
                end -= text.count
                return true
            }
            guard back(over: word), back(over: close) else { throw Trouble("a stream does not say how long it is, and its end cannot be told") }
            // The line end before the closing word is not part of the stream.
            if end > start, bytes[end - 1] == 10 { end -= 1 }
            if end > start, bytes[end - 1] == 13 { end -= 1 }
            return end
        }
    }

    /// Reads PDF's way of writing things from a file's bytes, one thing at a time.
    private struct Scan {
        let bytes: UnsafeRawBufferPointer
        var at: Int
        private var depth = 0

        init(bytes: UnsafeRawBufferPointer, at: Int) {
            self.bytes = bytes
            self.at = at
        }

        static func isSpace(_ byte: UInt8) -> Bool {
            byte == 32 || byte == 10 || byte == 13 || byte == 9 || byte == 12 || byte == 0
        }

        /// True for a byte that can be part of a name, a number or a word.
        static func isPlain(_ byte: UInt8) -> Bool {
            switch byte {
            case 0, 9, 10, 12, 13, 32, 0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25: return false
            default: return true
            }
        }

        static func digit(_ byte: UInt8) -> Int? {
            byte >= 48 && byte <= 57 ? Int(byte) - 48 : nil
        }

        private static func hexDigit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: return nil
            }
        }

        /// Steps over spaces and line ends.
        mutating func skipBlank() {
            while at < bytes.count, Scan.isSpace(bytes[at]) { at += 1 }
        }

        /// Steps over spaces, line ends and comments, which run from a % to the end of their line.
        mutating func skipSpace() {
            while at < bytes.count {
                if Scan.isSpace(bytes[at]) {
                    at += 1
                } else if bytes[at] == UInt8(ascii: "%") {
                    while at < bytes.count, bytes[at] != 10, bytes[at] != 13 { at += 1 }
                } else {
                    return
                }
            }
        }

        /// Steps over `text` if it is the next word, and says whether it was.
        mutating func word(_ text: String) -> Bool {
            let wanted = Array(text.utf8)
            guard at + wanted.count <= bytes.count, bytes[at..<at + wanted.count].elementsEqual(wanted) else { return false }
            if at + wanted.count < bytes.count, Scan.isPlain(bytes[at + wanted.count]) { return false }
            at += wanted.count
            return true
        }

        /// A whole number with no sign, after any space.
        mutating func whole() throws -> Int {
            skipSpace()
            var number = 0, digits = 0
            while at < bytes.count, let digit = Scan.digit(bytes[at]) {
                guard number < Int.max / 16 else { throw Trouble("a number too long to hold") }
                number = number * 10 + digit
                digits += 1
                at += 1
            }
            guard digits > 0 else { throw Trouble("a number is missing at byte \(at)") }
            return number
        }

        mutating func value() throws -> Value {
            skipSpace()
            guard at < bytes.count else { throw Trouble("the file ends in the middle of something") }
            switch bytes[at] {
            case UInt8(ascii: "/"):
                at += 1
                return .name(name())
            case UInt8(ascii: "("):
                at += 1
                return .string(try literal())
            case UInt8(ascii: "<"):
                if at + 1 < bytes.count, bytes[at + 1] == UInt8(ascii: "<") {
                    at += 2
                    return .table(try table())
                }
                at += 1
                return .string(try hex())
            case UInt8(ascii: "["):
                at += 1
                return .list(try list())
            case 48...57, UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."):
                return try number()
            default:
                if word("true") { return .flag(true) }
                if word("false") { return .flag(false) }
                if word("null") { return .null }
                throw Trouble("something that is not PDF at byte \(at)")
            }
        }

        /// A number, or a pointer to a part, which is written as two whole numbers and an R.
        private mutating func number() throws -> Value {
            let start = at
            while at < bytes.count, Scan.digit(bytes[at]) != nil || [UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: ".")].contains(bytes[at]) { at += 1 }
            let text = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<at]), as: UTF8.self)
            guard Double(text) != nil else { throw Trouble("a number that is not one at byte \(start)") }
            if let part = Int(text), text.utf8.allSatisfy({ Scan.digit($0) != nil }) {
                let after = at
                if let generation = try? whole() {
                    skipSpace()
                    if word("R") { return .pointer(part, generation) }
                }
                at = after
            }
            return .number(text)
        }

        /// A name, after its slash. `#41` stands for the byte 41 in hex.
        private mutating func name() -> String {
            var made = String.UnicodeScalarView()
            while at < bytes.count, Scan.isPlain(bytes[at]) {
                var byte = bytes[at]
                at += 1
                if byte == UInt8(ascii: "#"), at + 1 < bytes.count, let high = Scan.hexDigit(bytes[at]), let low = Scan.hexDigit(bytes[at + 1]) {
                    byte = high << 4 | low
                    at += 2
                }
                made.append(Unicode.Scalar(byte))
            }
            return String(made)
        }

        /// A string in round brackets, after the first of them. Brackets inside it are counted, and a
        /// backslash gives the next character another meaning.
        private mutating func literal() throws -> [UInt8] {
            var made: [UInt8] = [], open = 1
            while at < bytes.count {
                let byte = bytes[at]
                at += 1
                switch byte {
                case UInt8(ascii: "("):
                    open += 1
                    made.append(byte)
                case UInt8(ascii: ")"):
                    open -= 1
                    if open == 0 { return made }
                    made.append(byte)
                case UInt8(ascii: "\\"):
                    guard at < bytes.count else { break }
                    let next = bytes[at]
                    at += 1
                    switch next {
                    case UInt8(ascii: "n"): made.append(10)
                    case UInt8(ascii: "r"): made.append(13)
                    case UInt8(ascii: "t"): made.append(9)
                    case UInt8(ascii: "b"): made.append(8)
                    case UInt8(ascii: "f"): made.append(12)
                    case 48...55:
                        // Up to three digits, counting in eights.
                        var code = Int(next) - 48, digits = 1
                        while digits < 3, at < bytes.count, bytes[at] >= 48, bytes[at] <= 55 {
                            code = code * 8 + Int(bytes[at]) - 48
                            digits += 1
                            at += 1
                        }
                        made.append(UInt8(truncatingIfNeeded: code))
                    case 13:
                        // A backslash at the end of a line carries the string on with no line end in it.
                        if at < bytes.count, bytes[at] == 10 { at += 1 }
                    case 10: break
                    default: made.append(next)
                    }
                case 13:
                    // A line end inside a string counts as one newline, however it was written.
                    if at < bytes.count, bytes[at] == 10 { at += 1 }
                    made.append(10)
                default: made.append(byte)
                }
            }
            throw Trouble("a string with no end")
        }

        /// A string in hex, after its opening bracket. Spaces in it count for nothing, and a missing
        /// last digit is a nought.
        private mutating func hex() throws -> [UInt8] {
            var made: [UInt8] = [], half: UInt8?
            while at < bytes.count {
                let byte = bytes[at]
                at += 1
                if byte == UInt8(ascii: ">") {
                    if let half { made.append(half << 4) }
                    return made
                }
                if Scan.isSpace(byte) { continue }
                guard let digit = Scan.hexDigit(byte) else { throw Trouble("a hex string with something else in it at byte \(at - 1)") }
                if let first = half {
                    made.append(first << 4 | digit)
                    half = nil
                } else {
                    half = digit
                }
            }
            throw Trouble("a hex string with no end")
        }

        private mutating func list() throws -> [Value] {
            depth += 1
            defer { depth -= 1 }
            guard depth < 200 else { throw Trouble("lists inside lists, too deep to follow") }
            var items: [Value] = []
            while true {
                skipSpace()
                guard at < bytes.count else { throw Trouble("a list with no end") }
                if bytes[at] == UInt8(ascii: "]") {
                    at += 1
                    return items
                }
                items.append(try value())
            }
        }

        private mutating func table() throws -> [Pair] {
            depth += 1
            defer { depth -= 1 }
            guard depth < 200 else { throw Trouble("dictionaries inside dictionaries, too deep to follow") }
            var pairs: [Pair] = []
            while true {
                skipSpace()
                guard at + 1 < bytes.count else { throw Trouble("a dictionary with no end") }
                if bytes[at] == UInt8(ascii: ">"), bytes[at + 1] == UInt8(ascii: ">") {
                    at += 2
                    return pairs
                }
                guard bytes[at] == UInt8(ascii: "/") else { throw Trouble("a dictionary entry with no name at byte \(at)") }
                at += 1
                let key = name()
                pairs.append(Pair(key: key, value: try value()))
            }
        }
    }

    // MARK: - The lock's own arithmetic

    /// What a locked PDF says about its lock: a hash to try each of its two passwords against, the
    /// file's key wrapped once in each password, and what the user's password allows.
    struct Seal {
        /// The standard's O and U: a hash of the password, then the two salts that went into it.
        let owner: [UInt8], user: [UInt8]
        /// OE and UE: the file's key, encrypted with a key made from the password.
        let ownerKey: [UInt8], userKey: [UInt8]
        /// Perms: the limits again, encrypted with the file's key, so that they cannot be quietly changed.
        let limits: [UInt8]
        /// P: the limits as a row of 32 switches.
        let allowed: Int32

        /// The switches for a PDF that may or may not be printed and copied from, with everything else
        /// allowed: changing it, adding notes, filling in forms, and reading it aloud.
        static func rights(printing: Bool, copying: Bool) -> Int32 {
            var bits: UInt32 = 0xFFFF_FFFC
            if !printing { bits &= ~(1 << 2 | 1 << 11) }
            if !copying { bits &= ~(1 << 4) }
            return Int32(bitPattern: bits)
        }

        /// Makes the lock for a file encrypted with `key` (the standard's algorithms 8, 9 and 10).
        init(key: [UInt8], user password: [UInt8], owner: [UInt8], allowed: Int32, random: (Int) -> [UInt8]) {
            var salts = random(16)
            user = Cipher.hash(password, Array(salts[0..<8])) + salts
            userKey = Cipher.aes(key, with: Cipher.hash(password, Array(salts[8..<16])))
            salts = random(16)
            self.owner = Cipher.hash(owner, Array(salts[0..<8]), user) + salts
            ownerKey = Cipher.aes(key, with: Cipher.hash(owner, Array(salts[8..<16]), user))
            self.allowed = allowed
            let switches = withUnsafeBytes(of: UInt32(bitPattern: allowed).littleEndian) { Array($0) }
            let plain = switches + [255, 255, 255, 255, UInt8(ascii: "T"), UInt8(ascii: "a"), UInt8(ascii: "d"), UInt8(ascii: "b")] + random(4)
            limits = Cipher.aes(plain, with: key, chained: false)
        }

        /// Reads the lock back from a PDF's Encrypt dictionary. Only the strong kind is taken.
        init(_ table: Value) throws {
            func bytes(_ key: String, _ count: Int) throws -> [UInt8] {
                guard case .string(let held)? = table[key], held.count >= count else { throw Trouble("the lock has no \(key)") }
                return Array(held.prefix(count))
            }
            guard table["Filter"] == .name("Standard"), table["V"]?.whole == 5, table["R"]?.whole == 6,
                  table["CF"]?["StdCF"]?["CFM"] == .name("AESV3"), table["StmF"] == .name("StdCF"), table["StrF"] == .name("StdCF"),
                  let switches = table["P"]?.whole
            else { throw Trouble("the file is locked, but not in the way this reads") }
            owner = try bytes("O", 48)
            user = try bytes("U", 48)
            ownerKey = try bytes("OE", 32)
            userKey = try bytes("UE", 32)
            limits = try bytes("Perms", 16)
            allowed = Int32(truncatingIfNeeded: switches)
        }

        /// The lock as the Encrypt dictionary of a PDF.
        var table: Value {
            func pair(_ key: String, _ value: Value) -> Pair { Pair(key: key, value: value) }
            let filter = Value.table([pair("AuthEvent", .name("DocOpen")), pair("CFM", .name("AESV3")), pair("Length", .number("32"))])
            return .table([
                pair("Filter", .name("Standard")), pair("V", .number("5")), pair("R", .number("6")), pair("Length", .number("256")),
                pair("CF", .table([pair("StdCF", filter)])), pair("StmF", .name("StdCF")), pair("StrF", .name("StdCF")),
                pair("O", .string(owner)), pair("U", .string(user)), pair("OE", .string(ownerKey)), pair("UE", .string(userKey)),
                pair("Perms", .string(limits)), pair("P", .number(String(allowed))), pair("EncryptMetadata", .flag(true)),
            ])
        }

        /// The file's key, if `password` is one of the two (the standard's algorithm 2.A). The owner's
        /// is tried first. The key is only given when the limits, decrypted with it, read as they should.
        func key(for password: [UInt8]) -> (key: [UInt8], owner: Bool)? {
            var found: (key: [UInt8], owner: Bool)?
            if Cipher.hash(password, Array(owner[32..<40]), user) == Array(owner[0..<32]) {
                found = (Cipher.aes(ownerKey, with: Cipher.hash(password, Array(owner[40..<48]), user), encrypting: false), true)
            } else if Cipher.hash(password, Array(user[32..<40])) == Array(user[0..<32]) {
                found = (Cipher.aes(userKey, with: Cipher.hash(password, Array(user[40..<48])), encrypting: false), false)
            }
            guard let found else { return nil }
            let plain = Cipher.aes(limits, with: found.key, encrypting: false, chained: false)
            let switches = withUnsafeBytes(of: UInt32(bitPattern: allowed).littleEndian) { Array($0) }
            guard Array(plain[0..<4]) == switches, Array(plain[9..<12]) == Array("adb".utf8) else { return nil }
            return found
        }
    }

    /// The arithmetic of the lock, done by the Mac's own CommonCrypto: AES and the SHA-2 hashes.
    private enum Cipher {
        /// Hashes a password with a salt, and with the user's hash when the password is the owner's
        /// (the standard's algorithm 2.B). It goes round at least 64 times, which is what makes
        /// guessing passwords slow.
        static func hash(_ password: [UInt8], _ salt: [UInt8], _ user: [UInt8] = []) -> [UInt8] {
            var block = sha(256, password + salt + user)
            var round = 0
            while true {
                let once = password + block + user
                var long: [UInt8] = []
                long.reserveCapacity(once.count * 64)
                for _ in 0..<64 { long += once }
                let mixed = aes(long, with: Array(block[0..<16]), iv: Array(block[16..<32]))
                // The first 16 bytes, read as one number, pick the hash for this round by what is left
                // over when it is divided by three. Adding the bytes up leaves the same.
                let pick = mixed[0..<16].reduce(0) { $0 + Int($1) } % 3
                block = sha([256, 384, 512][pick], mixed)
                round += 1
                if round >= 64, Int(mixed[mixed.count - 1]) <= round - 32 { break }
            }
            return Array(block[0..<32])
        }

        static func sha(_ bits: Int, _ data: [UInt8]) -> [UInt8] {
            var made = [UInt8](repeating: 0, count: bits / 8)
            switch bits {
            case 256: CC_SHA256(data, CC_LONG(data.count), &made)
            case 384: CC_SHA384(data, CC_LONG(data.count), &made)
            default: CC_SHA512(data, CC_LONG(data.count), &made)
            }
            return made
        }

        /// AES on whole blocks, with nothing added to fill the last one. `chained` is the usual way,
        /// each block mixed into the next (CBC); without it every block stands alone (ECB).
        static func aes(_ data: [UInt8], with key: [UInt8], iv: [UInt8]? = nil, encrypting: Bool = true, chained: Bool = true) -> [UInt8] {
            var made = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
            var count = 0
            let start = iv ?? [UInt8](repeating: 0, count: kCCBlockSizeAES128)
            let status = CCCrypt(
                CCOperation(encrypting ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(chained ? 0 : kCCOptionECBMode),
                key, key.count, start, data, data.count, &made, made.count, &count
            )
            precondition(status == kCCSuccess, "AES was given something it cannot take")
            return Array(made.prefix(count))
        }

        /// How long `count` bytes become when encrypted: 16 for the start, then filled up to a whole block.
        static func sealedSize(_ count: Int) -> Int {
            16 + (count / 16 + 1) * 16
        }

        /// Encrypts a string with the file's key, the way every string and stream in the file is: AES-256,
        /// chained, behind 16 bytes of chance that start the chain.
        static func sealed(_ bytes: [UInt8], _ key: [UInt8], iv: [UInt8]) -> [UInt8] {
            var made = [UInt8](repeating: 0, count: bytes.count + 2 * kCCBlockSizeAES128)
            var count = 0
            let status = CCCrypt(
                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                key, key.count, iv, bytes, bytes.count, &made, made.count, &count
            )
            precondition(status == kCCSuccess, "AES was given something it cannot take")
            return iv + made.prefix(count)
        }

        /// Decrypts a string or a stream.
        static func opened(_ bytes: [UInt8], _ key: [UInt8]) throws -> [UInt8] {
            if bytes.isEmpty { return [] }
            guard bytes.count >= 32, bytes.count % 16 == 0 else { throw Trouble("something encrypted is the wrong length") }
            var made = [UInt8](repeating: 0, count: bytes.count)
            var count = 0
            let status = bytes.withUnsafeBufferPointer { held in
                CCCrypt(
                    CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    key, key.count, held.baseAddress, held.baseAddress! + 16, bytes.count - 16, &made, made.count, &count
                )
            }
            guard status == kCCSuccess else { throw Trouble("something encrypted does not decrypt") }
            return Array(made.prefix(count))
        }

        /// Encrypts a stream straight from the file it is read from into the file being written, a
        /// piece at a time, so that a large one never has to be held whole.
        static func seal(
            _ bytes: UnsafeRawBufferPointer, _ range: Range<Int>, _ key: [UInt8], iv: [UInt8], into sink: Sink, watch: (Int) throws -> Void
        ) throws {
            var engine: CCCryptorRef?
            let status = CCCryptorCreate(
                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key, key.count, iv, &engine
            )
            guard status == kCCSuccess, let engine else { throw Trouble("AES could not be started") }
            defer { CCCryptorRelease(engine) }
            try sink.add(iv)
            let piece = 1 << 20
            var made = [UInt8](repeating: 0, count: piece + kCCBlockSizeAES128)
            var at = range.lowerBound
            while at < range.upperBound {
                let size = min(piece, range.upperBound - at)
                var count = 0
                guard CCCryptorUpdate(engine, bytes.baseAddress! + at, size, &made, made.count, &count) == kCCSuccess else {
                    throw Trouble("AES stopped part of the way")
                }
                try sink.add(made[0..<count])
                at += size
                try watch(at - range.lowerBound)
            }
            var count = 0
            guard CCCryptorFinal(engine, &made, made.count, &count) == kCCSuccess else { throw Trouble("AES could not finish") }
            try sink.add(made[0..<count])
        }
    }

    /// Writes a new file a good piece at a time, counting how far it has got.
    private final class Sink {
        private let handle: FileHandle
        private var waiting: [UInt8] = []
        /// How many bytes have been added so far, which is where the next will lie in the file.
        private(set) var count = 0

        init(_ place: URL) throws {
            guard FileManager.default.createFile(atPath: place.path, contents: nil) else { throw Problem("The new PDF could not be saved.") }
            guard let handle = try? FileHandle(forWritingTo: place) else {
                try? FileManager.default.removeItem(at: place)
                throw Problem("The new PDF could not be saved.")
            }
            self.handle = handle
            waiting.reserveCapacity(1 << 21)
        }

        func add<Bytes: Collection>(_ bytes: Bytes) throws where Bytes.Element == UInt8 {
            waiting += bytes
            count += bytes.count
            if waiting.count >= 1 << 20 { try flush() }
        }

        private func flush() throws {
            try handle.write(contentsOf: Data(waiting))
            waiting.removeAll(keepingCapacity: true)
        }

        func close() throws {
            try flush()
            try handle.close()
        }

        /// Lets go of a file that is not going to be finished.
        func abandon() {
            try? handle.close()
        }
    }
}
