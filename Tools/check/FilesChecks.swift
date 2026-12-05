import CoreServices
import Foundation
import UniformTypeIdentifiers
import zlib

func checkFiles() {
    section("Files")
    checkShelf(FilesShelf.tools, .files)
    checkZip()
    checkUnzip()
    checkChecksum()
    checkLockFolder()
}

private func checkZip() {
    section("Zip")
    let tool = Zip(), files = FileManager.default
    // A folder as the Finder leaves one: its own hidden notes, the spare parts of an old archive, an
    // empty folder, a link, and a name with accents in it.
    let home = Fixture.folder.appendingPathComponent("zip", isDirectory: true)
    let notes = home.appendingPathComponent("first/Notes", isDirectory: true)
    Fixture.text("zip/first/Notes/one.txt", "one\n")
    Fixture.text("zip/first/Notes/sub/two.txt", "two\n")
    Fixture.text("zip/first/Notes/naïve 日本.txt", "accents\n")
    Fixture.text("zip/first/Notes/.DS_Store", "finder")
    Fixture.text("zip/first/Notes/sub/.DS_Store", "finder")
    Fixture.text("zip/first/Notes/sub/__MACOSX/._two.txt", "spare")
    Fixture.text("zip/first/Notes/my.DS_Store", "not hidden\n")
    try? files.createDirectory(at: notes.appendingPathComponent("empty"), withIntermediateDirectories: true)
    try? files.createSymbolicLink(atPath: notes.appendingPathComponent("link").path, withDestinationPath: "one.txt")
    let blob = home.appendingPathComponent("second/photo.bin")
    try? files.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? noise(300_000).write(to: blob)
    let odd = Fixture.text("zip/second/-dash [1]*.txt", "odd name\n")
    let report = Fixture.text("zip/second/report.txt", "the second report\n"), other = Fixture.text("zip/third/report.txt", "the third report\n")
    let before = tree(home)

    // One folder.
    let single = run(tool, [notes]).first
    if let archive = single?.file, !(single?.failed ?? true) {
        let names = listing(archive)
        print("     \(archive.lastPathComponent), \(single?.note ?? ""), \(Bytes.text(archive.bytes)): \(names.sorted().joined(separator: "  "))")
        check(archive.lastPathComponent == "Notes.zip" && single?.note == "8 items", "Zip names the archive after the one folder it is given")
        check(names.count == 8 && names.contains("Notes/sub/two.txt") && names.contains("Notes/empty/") && names.contains("Notes/my.DS_Store"),
              "the archive lists the folder's eight files and folders, the empty folder included")
        check(!names.contains { $0.contains("__MACOSX") || $0.hasSuffix("/.DS_Store") }, "no __MACOSX and no .DS_Store goes in")
        let opened = unpacked(archive, "zip-single")
        var expected = tree(notes)
        for path in [".DS_Store", "sub/.DS_Store", "sub/__MACOSX", "sub/__MACOSX/._two.txt"] { expected[path] = nil }
        check(tree(opened.appendingPathComponent("Notes")) == expected, "unzipped again, every file has the same name and the same contents")
        check((try? files.destinationOfSymbolicLink(atPath: opened.appendingPathComponent("Notes/link").path)) == "one.txt", "a link is still a link")
    } else {
        print("     \(single?.note ?? "no result")")
        check(false, "Zip packs a folder")
    }

    // One file.
    let lone = run(tool, [blob]).first
    check(lone?.file?.lastPathComponent == "photo.zip" && lone?.note == "1 item", "one file gives an archive named after it")
    check(lone?.file.map { (try? Data(contentsOf: unpacked($0, "zip-lone").appendingPathComponent("photo.bin"))) == (try? Data(contentsOf: blob)) } == true, "and comes back out byte for byte")

    // Things from three folders, two of them with the same name, one given twice.
    let mixed = run(tool, [notes, blob, odd, report, other, blob]).first
    if let archive = mixed?.file, !(mixed?.failed ?? true) {
        let opened = unpacked(archive, "zip-mixed"), found = tree(opened)
        print("     \(archive.lastPathComponent), \(mixed?.note ?? ""): \(found.keys.sorted().joined(separator: "  "))")
        check(archive.lastPathComponent == "Archive.zip", "several things give Archive.zip")
        check(found["Notes/sub/two.txt"] == Data("two\n".utf8) && found["photo.bin"] == (try? Data(contentsOf: blob)) && found["-dash [1]*.txt"] == Data("odd name\n".utf8),
              "things from different folders all go in, odd names and all")
        check(found["report.txt"] == Data("the second report\n".utf8) && found["report 2.txt"] == Data("the third report\n".utf8),
              "two files with one name both go in, the second with a number after it")
        check(found.count == 12 && mixed?.note == "12 items", "nothing goes in twice and nothing else goes in")
        check((try? files.contentsOfDirectory(atPath: archive.deletingLastPathComponent().path)) == ["Archive.zip"], "nothing but the archive is left in the output folder")
    } else {
        print("     \(mixed?.note ?? "no result")")
        check(false, "Zip packs things from different folders")
    }
    check(tree(home) == before, "the originals are unchanged, with nothing added beside them")

    // Failures.
    let gone = run(tool, [home.appendingPathComponent("second/not-there.txt"), blob]).first
    check(gone?.failed == true && gone?.note == "not-there.txt is no longer there.", "a file that has gone is named, and nothing is made")
    let hidden = run(tool, [notes.appendingPathComponent(".DS_Store")]).first
    check(hidden?.failed == true && hidden?.note == "There is nothing to zip.", "a hidden Finder file alone leaves nothing to zip")
    let locked = Fixture.text("zip/fourth/locked.txt", "no entry\n")
    try? files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
    let refused = run(tool, [blob, locked])
    try? files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
    print("     a file that may not be read: \(refused.first?.note ?? "")")
    check(refused.first?.failed == true && refused.first?.note.contains("could not be read") == true, "a file that may not be read stops the archive, in plain words")
    check(refused.first?.file == nil && emptyOutput(of: tool), "and no half-made archive is left behind")

    // Stopping part of the way through 96 MB.
    let large = home.appendingPathComponent("large/large.bin")
    try? files.createDirectory(at: large.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? noise(96_000_000).write(to: large)
    let halted = stopping(tool, [large], after: 3)
    check(halted.stopped && (try? files.contentsOfDirectory(atPath: halted.folder.path)) == [], "stopped part of the way, it leaves nothing behind")
    try? files.removeItem(at: large)
}

private func checkUnzip() {
    section("Unzip")
    let tool = Unzip(), files = FileManager.default
    let home = Fixture.folder.appendingPathComponent("unzip", isDirectory: true)
    Fixture.text("unzip/inside/hello.txt", "hello\n")
    Fixture.text("unzip/inside/sub/world.txt", "world\n")
    Fixture.text("unzip/inside/naïve 日本.txt", "accents\n")
    let inside = home.appendingPathComponent("inside"), expected = tree(inside)

    // One archive of every kind the tool takes, each made by bsdtar itself.
    let recipes: [(ending: String, name: String, how: [String])] = [
        ("zip", "a.zip", ["--format", "zip"]), ("tar", "b.tar", ["--format", "ustar"]), ("gz", "c.tar.gz", ["-z"]), ("tgz", "d.tgz", ["-z"]),
        ("bz2", "e.tar.bz2", ["-j"]), ("tbz", "f.tbz", ["-j"]), ("tbz2", "g.tbz2", ["-j"]), ("xz", "h.tar.xz", ["-J"]), ("txz", "i.txz", ["-J"]),
        ("zst", "j.tar.zst", ["--zstd"]), ("tzst", "k.tzst", ["--zstd"]), ("lz4", "l.tar.lz4", ["--lz4"]), ("lzma", "m.tar.lzma", ["--lzma"]),
        ("lz", "n.tar.lz", ["--lzip"]), ("Z", "o.tar.Z", ["-Z"]), ("7z", "p.7z", ["--format", "7zip"]), ("cpio", "q.cpio", ["--format", "cpio"]),
        ("cpgz", "r.cpgz", ["--format", "cpio", "-z"]), ("xar", "s.xar", ["--format", "xar"]), ("iso", "t.iso", ["--format", "iso9660"]),
    ]
    // RAR is the one kind bsdtar cannot write. Those archives are built by hand further down.
    check(Set(recipes.map(\.ending) + ["rar"]) == Set(Unzip.endings), "there is an archive to try for every ending Unzip takes")
    var opens: [String] = []
    for recipe in recipes {
        let archive = home.appendingPathComponent(recipe.name)
        let written = tar(["-c", "-f", archive.path] + recipe.how + ["-C", inside.path, "."]) == 0
        let made = written ? run(tool, [archive]).first : nil
        let stem = String(recipe.name.prefix(1))
        // A CD image keeps its own record of names, so only the plain ones are looked at there.
        let same = made?.file.map { folder -> Bool in
            let found = tree(folder)
            return recipe.ending == "iso"
                ? found["hello.txt"] == expected["hello.txt"] && found["sub/world.txt"] == expected["sub/world.txt"] && found.count == 4
                : found == expected
        } ?? false
        let good = written && archive.isOne(of: tool.accepts) && made?.failed == false && made?.file?.lastPathComponent == stem && made?.note == "4 items" && same
        if good { opens.append(recipe.name) } else { print("     \(recipe.name): written \(written), \(made?.note ?? "no result")") }
        check(good, "\(recipe.name) is taken and opens into a folder named \(stem), with every file as it was")
    }
    print("     opened: \(opens.joined(separator: " "))")
    check(!["x.dmg", "x.txt", "x.pkg", "x.cab"].contains { URL(fileURLWithPath: $0).isOne(of: tool.accepts) }, "kinds not shown to open are not taken: dmg, pkg, cab")

    let zipped = home.appendingPathComponent("a.zip"), before = try? Data(contentsOf: zipped)
    let pair = run(tool, [zipped, zipped])
    check(pair.count == 2 && pair[1].file?.lastPathComponent == "a 2", "the same archive twice opens into two folders")
    if let folder = run(tool, [home.appendingPathComponent("t.iso")]).first?.file {
        let mode = (try? files.attributesOfItem(atPath: folder.appendingPathComponent("sub").path))?[.posixPermissions] as? Int ?? 0
        print("     a folder out of a CD image: \(String(mode, radix: 8))")
        check(mode & 0o700 == 0o700, "folders that come out read-only are made changeable, so they can be tidied away")
    }

    // A Mac's own zips carry folders of spare parts.
    Fixture.text("unzip/mac/Folder/a.txt", "a\n")
    Fixture.text("unzip/mac/__MACOSX/Folder/._a.txt", "spare")
    let mac = home.appendingPathComponent("mac.zip")
    tar(["-c", "-f", mac.path, "--format", "zip", "-C", home.appendingPathComponent("mac").path, "."])
    let tidy = run(tool, [mac]).first
    check(listing(mac).contains { $0.contains("__MACOSX") } && tidy?.file.map { tree($0).keys.sorted() } == ["Folder", "Folder/a.txt"] && tidy?.note == "2 items", "the __MACOSX folder in a Mac's zip is left out")

    // Archives that try to write outside their folder. Each would plant a file in "outside".
    let outside = home.appendingPathComponent("outside", isDirectory: true)
    try? files.createDirectory(at: outside, withIntermediateDirectories: true)
    let climbing = home.appendingPathComponent("climbing.zip")
    // From out/unzip-N/climbing, three steps up is the folder everything in these checks lives in.
    tar(["-c", "-f", climbing.path, "--format", "zip", "-s", ",^hello.txt,../../../fixtures/unzip/outside/planted.txt,", "-C", inside.path, "hello.txt", "sub"])
    let climbed = run(tool, [climbing]).first
    print("     \(listing(climbing).joined(separator: "  ")): \(climbed?.note ?? "")")
    check(listing(climbing).contains { $0.hasPrefix("../") } && climbed?.failed == true && climbed?.note.contains("outside its own folder") == true, "an archive with ../ in its names is refused in plain words")
    check(climbed?.file == nil && (try? files.contentsOfDirectory(atPath: outside.path)) == [] && everything(named: "planted.txt").isEmpty, "and nothing is written outside the new folder, or left in it")

    let linked = home.appendingPathComponent("linked.tar"), link = home.appendingPathComponent("stage/way-out")
    try? files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? files.createSymbolicLink(atPath: link.path, withDestinationPath: outside.path)
    tar(["-c", "-f", linked.path, "-C", link.deletingLastPathComponent().path, "way-out"])
    tar(["-r", "-f", linked.path, "-s", ",^hello.txt,way-out/planted.txt,", "-C", inside.path, "hello.txt"])
    let followed = run(tool, [linked]).first
    print("     \(listing(linked).joined(separator: "  ")): \(followed?.note ?? "")")
    check(followed?.failed == true && followed?.note.contains("outside its own folder") == true && (try? files.contentsOfDirectory(atPath: outside.path)) == [],
          "an archive that goes out through a link is refused, and nothing is written outside")

    let rooted = home.appendingPathComponent("rooted.tar"), target = Fixture.text("unzip/rooted/target.txt", "as archived\n")
    tar(["-c", "-P", "-f", rooted.path, target.path])
    try? "changed since\n".write(to: target, atomically: true, encoding: .utf8)
    let kept = run(tool, [rooted]).first
    let landed = kept?.file.map { tree($0).filter { $0.key.hasSuffix("target.txt") } } ?? [:]
    check(listing(rooted).first?.hasPrefix("/") == true && kept?.failed == false && landed.count == 1 && landed.values.first == Data("as archived\n".utf8),
          "a file archived with its full path from the top of the disk lands inside the new folder")
    check((try? String(contentsOf: target, encoding: .utf8)) == "changed since\n", "and the file at that path is not written over")

    // Failures.
    let words = run(tool, [Fixture.text("unzip/words.zip", "these are only words\nnot an archive\n")]).first
    check(words?.failed == true && words?.note == "This archive is damaged, or is not a kind that can be opened.", "a text file named .zip is refused in plain words")
    let short = home.appendingPathComponent("short.tar.gz")
    try? (try? Data(contentsOf: home.appendingPathComponent("c.tar.gz")))?.prefix(60).write(to: short)
    check(run(tool, [short]).first?.failed == true, "an archive cut short is refused")
    check(run(tool, [Fixture.text("unzip/empty.zip", "")]).first?.note == "There is nothing inside this archive.", "an empty file is refused: nothing inside")
    let secret = home.appendingPathComponent("secret.zip")
    tar(["-c", "-f", secret.path, "--format", "zip", "--options", "zip:encryption=zipcrypt", "--passphrase", "sesame", "-C", inside.path, "."])
    let shut = run(tool, [secret]).first
    print("     a zip with a password: \(shut?.note ?? "")")
    check(shut?.failed == true && shut?.note.contains("password") == true, "a zip locked with a password is refused, saying so")
    check(emptyOutput(of: tool, last: 4), "none of these leaves a folder behind")
    check(before != nil && (try? Data(contentsOf: zipped)) == before, "the archive itself is unchanged")
    checkUnzipMore()

    // A downloaded archive carries a mark that makes macOS check apps before they first run.
    let marked = home.appendingPathComponent("marked.zip")
    try? files.copyItem(at: zipped, to: marked)
    var mark = URLResourceValues()
    mark.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String, kLSQuarantineAgentNameKey as String: "Dotbelt check"]
    var subject = marked
    try? subject.setResourceValues(mark)
    if isMarked(marked), let folder = run(tool, [marked]).first?.file {
        let unmarked = tree(folder).keys.filter { !isMarked(folder.appendingPathComponent($0)) }
        check(unmarked.isEmpty, "the download mark on an archive is passed on to everything that comes out of it")
        check(run(tool, [zipped]).first?.file.map { folder in tree(folder).keys.allSatisfy { !isMarked(folder.appendingPathComponent($0)) } } == true, "and an archive without the mark gives files without it")
    } else {
        check(false, "the download mark could be put on an archive to try")
    }

    // Stopping.
    let large = home.appendingPathComponent("large/large.bin"), heavy = home.appendingPathComponent("heavy.tar")
    try? files.createDirectory(at: large.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? noise(96_000_000).write(to: large)
    tar(["-c", "-f", heavy.path, "-C", large.deletingLastPathComponent().path, "."])
    let halted = stopping(tool, [heavy], after: 1)
    check(halted.stopped && (try? files.contentsOfDirectory(atPath: halted.folder.path)) == [], "stopped part of the way, it leaves nothing behind")
    try? files.removeItem(at: large)
    try? files.removeItem(at: heavy)
}

private func checkChecksum() {
    section("File Checksum")
    let tool = Checksum()
    let abc = Fixture.text("checksum/abc.txt", "abc"), nothing = Fixture.text("checksum/nothing.txt", "")
    let million = Fixture.text("checksum/million.txt", String(repeating: "a", count: 1_000_000))
    let before = try? Data(contentsOf: abc)
    // The published test answers for these three inputs.
    let known: [(kind: String, name: String, abc: String, million: String)] = [
        ("sha256", "SHA-256", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"),
        ("sha1", "SHA-1", "a9993e364706816aba3e25717850c26c9cd0d89d", "34aa973cd4c4daa4f61eeb2bdbad27316534016f"),
        ("md5", "MD5", "900150983cd24fb0d6963f7d28e17f72", "7707d6ae4e027c70eea2a935c2296f21"),
        ("sha512", "SHA-512",
         "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
         "e718483d0ce769644e2e42c7bc15b4638e1f98b13b2044285632a803afa973ebde0ff244877ea60a4cb0432ce577c31beb009c5c2c49aa2e4eadb217ad8cc09b"),
    ]
    let picks: [String] = { if case .pick(let all) = tool.options[0].kind { return all.map(\.1) } else { return [] } }()
    check(picks == known.map(\.name), "File Checksum offers SHA-256, SHA-1, MD5 and SHA-512")
    for answer in known {
        let made = run(tool, [abc, million], ["kind": answer.kind])
        let good = made.count == 2 && made.allSatisfy { !$0.failed && $0.file == nil && $0.note == answer.name } && made[0].text == answer.abc
            && made[1].text == answer.million && made[0].source == abc
        check(good, "\(answer.name) of \"abc\" and of a million letters match the published answers, as text with no file")
        // Read 4,096 or 1,000 bytes at a time, the pieces fall differently and the answer must not change.
        let pieces = [4096, 1000, 1 << 20].map { try? Checksum.hex(of: million, kind: answer.kind, piece: $0) }
        check(pieces.allSatisfy { $0 == answer.million }, "\(answer.name) is the same whatever size of piece the file is read in")
    }
    check(run(tool, [nothing]).first?.text == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "an empty file has the SHA-256 of nothing")

    let right = run(tool, [abc], ["expected": "  BA7816BF 8F01CFEA 414140DE 5DAE2223 B00361A3 96177A9C B410FF61 F20015AD\n"]).first
    check(right?.failed == false && right?.note == "Matches" && right?.text == known[0].abc, "the right checksum to compare with, in capitals and groups, gives Matches")
    let wrong = run(tool, [abc], ["expected": known[0].million]).first
    check(wrong?.failed == true && wrong?.note == "Does not match" && wrong?.text == known[0].abc, "the wrong one fails with Does not match, and still shows the checksum")
    check(run(tool, [abc], ["kind": "md5", "expected": known[2].abc]).first?.note == "Matches", "comparing works for the other algorithms too")

    // 256 MB of nothing, which takes no room on the disk. Read whole it would take 256 MB of memory.
    let big = Fixture.folder.appendingPathComponent("checksum/big.bin")
    FileManager.default.createFile(atPath: big.path, contents: nil)
    if let handle = try? FileHandle(forWritingTo: big) {
        try? handle.truncate(atOffset: 256 << 20)
        try? handle.close()
    }
    let resting = footprint()
    var peak = resting, steps = 0
    let job = Job(inputs: [big], settings: Settings(for: tool.options), folder: scratch.appendingPathComponent("out/checksum-big"), report: { _, _ in
        peak = max(peak, footprint())
        steps += 1
    })
    let started = Date()
    let large = try? tool.run(job).first
    print("     256 MB in \(String(format: "%.2f", Date().timeIntervalSince(started))) s, progress told \(steps) times, memory rose by at most \(Bytes.text(peak - resting))")
    check(large?.text == "a6d72ac7690f53be6ae46ba88506bd97302a093f7108472bd9efc3cefda06484", "a 256 MB file gets the right SHA-256")
    check(steps > 200 && peak - resting < 32 << 20, "it is read in pieces: memory rises by less than 32 MB")
    check(stopping(tool, [big], after: 20).stopped, "it can be stopped part of the way through")
    try? FileManager.default.removeItem(at: big)

    let bare = Fixture.text("checksum/LICENSE", "abc")
    check(run(tool, [bare]).first?.text == known[0].abc, "a file with no ending to its name is checked like any other")
    check(FileList.gather([abc, bare, million], kinds: tool.accepts) == [abc, bare, million], "and the app's file list hands it any file, with an ending to its name or not")
    let missing = run(tool, [Fixture.folder.appendingPathComponent("checksum/not-there.bin"), abc])
    check(missing.count == 2 && missing[0].failed && missing[0].note == "This file could not be opened." && !missing[1].failed, "a file that has gone fails by itself in plain words")
    check(run(tool, [Fixture.folder.appendingPathComponent("checksum")]).first?.note.contains("folder") == true, "a folder is refused, saying why")
    check(before != nil && (try? Data(contentsOf: abc)) == before, "the original is unchanged")
}

// MARK: RAR, and files squeezed by themselves

/// Builds RAR archives by hand, with the files stored as they are. Nothing that comes with a Mac can
/// make one, so a RAR whose files are packed small cannot be tried here.
private enum Rar {
    private static func sum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(data.count))) }
    }

    private static func little<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    /// A number in the stretchy form RAR 5 uses: seven bits to a byte, the top bit saying more follow.
    private static func stretchy(_ number: Int) -> Data {
        var left = number, bytes = Data()
        repeat {
            let low = UInt8(left & 0x7F)
            left >>= 7
            bytes.append(left > 0 ? low | 0x80 : low)
        } while left > 0
        return bytes
    }

    /// The newer kind, as made by RAR 5 and later.
    static func five(_ files: [(name: String, data: Data)]) -> Data {
        func block(_ body: Data) -> Data {
            let sized = stretchy(body.count) + body
            return little(sum(sized)) + sized
        }
        var archive = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]) + block(stretchy(1) + stretchy(0) + stretchy(0))
        for file in files {
            let name = Data(file.name.utf8)
            var body = stretchy(2) + stretchy(0x0002) + stretchy(file.data.count)
            body += stretchy(0x0004) + stretchy(file.data.count) + stretchy(0o644) + little(sum(file.data))
            body += stretchy(0) + stretchy(1) + stretchy(name.count) + name
            archive += block(body) + file.data
        }
        return archive + block(stretchy(5) + stretchy(0) + stretchy(0))
    }

    /// The older kind, as made up to RAR 4.
    static func four(_ files: [(name: String, data: Data)]) -> Data {
        func block(_ kind: UInt8, _ flags: UInt16, _ rest: Data) -> Data {
            let tail = Data([kind]) + little(flags) + little(UInt16(7 + rest.count)) + rest
            return little(UInt16(truncatingIfNeeded: sum(tail))) + tail
        }
        var archive = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]) + block(0x73, 0, Data(count: 6))
        for file in files {
            let name = Data(file.name.utf8), size = UInt32(file.data.count)
            var rest = little(size) + little(size) + Data([3]) + little(sum(file.data)) + little(UInt32(0x5A6F_8000))
            rest += Data([20, 0x30]) + little(UInt16(name.count)) + little(UInt32(0o100644)) + name
            archive += block(0x74, 0x8000, rest) + file.data
        }
        return archive + block(0x7B, 0x4000, Data())
    }
}

private func checkUnzipMore() {
    let tool = Unzip(), files = FileManager.default
    let home = Fixture.folder.appendingPathComponent("unzip", isDirectory: true)
    let inside = home.appendingPathComponent("inside"), expected = tree(inside)
    func bytes(_ name: String) -> Data { (try? Data(contentsOf: inside.appendingPathComponent(name))) ?? Data() }

    // RAR, both kinds, built by hand.
    let plain: [(name: String, data: Data)] = [("hello.txt", bytes("hello.txt")), ("sub/world.txt", bytes("sub/world.txt"))]
    let five = home.appendingPathComponent("five.rar"), four = home.appendingPathComponent("four.rar")
    try? Rar.five(plain + [("naïve 日本.txt", bytes("naïve 日本.txt"))]).write(to: five)
    try? Rar.four(plain).write(to: four)
    let newer = run(tool, [five]).first
    check(five.isOne(of: tool.accepts) && newer?.failed == false && newer?.file?.lastPathComponent == "five" && newer?.note == "4 items"
        && newer?.file.map { tree($0) == expected } == true, "a RAR of the newer kind opens, with every file as it was")
    let older = run(tool, [four]).first, olderTree = older?.file.map { tree($0) } ?? [:]
    check(older?.failed == false && olderTree["hello.txt"] == expected["hello.txt"] && olderTree["sub/world.txt"] == expected["sub/world.txt"]
        && olderTree.count == 3, "a RAR of the older kind opens, with every file as it was")
    let stub = home.appendingPathComponent("stub.rar")
    try? (try? Data(contentsOf: five))?.prefix(40).write(to: stub)
    let cut = run(tool, [stub]).first
    print("     a RAR cut short: \(cut?.note ?? "")")
    check(cut?.failed == true && emptyOutput(of: tool), "a RAR cut short is refused, and leaves nothing behind")
    print("     not tried: a RAR whose files are packed small, since nothing on a Mac can make one")

    // One file squeezed by itself, each way this Mac can make one.
    let words = String(repeating: "one file, squeezed by itself, comes out as it went in\n", count: 400)
    let notes = Fixture.text("unzip/single/notes.txt", words)
    let makers: [(ending: String, program: String, how: [String])] = [
        ("gz", "/usr/bin/gzip", ["-c", notes.path]), ("bz2", "/usr/bin/bzip2", ["-c", notes.path]), ("Z", "/usr/bin/compress", ["-c", notes.path]),
        ("xz", "/usr/bin/compression_tool", ["-encode", "-a", "lzma", "-i", notes.path]),
    ]
    for maker in makers {
        let squeezed = notes.appendingPathExtension(maker.ending)
        let wrote = (try? Program.run(maker.program, maker.how, into: squeezed, job: quiet).status) == 0 && squeezed.bytes < notes.bytes
        let made = wrote ? run(tool, [squeezed]).first : nil
        let same = made?.file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == words
        print("     notes.txt.\(maker.ending): \(squeezed.bytes) bytes, comes out as \(made?.file?.lastPathComponent ?? "nothing"), \(made?.note ?? "no result")")
        check(wrote && squeezed.isOne(of: tool.accepts) && made?.failed == false && made?.file?.lastPathComponent == "notes.txt" && same && made?.note == Bytes.text(Int64(words.utf8.count)),
              "notes.txt.\(maker.ending), one file squeezed by itself, comes out as notes.txt with its words as they were")
    }
    let gz = notes.appendingPathExtension("gz"), bare = home.appendingPathComponent("single/data.gz")
    try? files.copyItem(at: gz, to: bare)
    check(run(tool, [bare]).first?.file?.lastPathComponent == "data", "data.gz comes out as data")
    let twice = run(tool, [gz, gz])
    check(Set(twice.compactMap { $0.file?.lastPathComponent }) == ["notes.txt", "notes 2.txt"], "the same one twice comes out under two names")
    let short = home.appendingPathComponent("single/short.txt.gz")
    try? (try? Data(contentsOf: gz))?.prefix(30).write(to: short)
    let stopped = run(tool, [short]).first
    let nonsense = run(tool, [Fixture.text("unzip/single/nonsense.txt.gz", "only words, squeezed by nobody\n")]).first
    print("     cut short: \(stopped?.note ?? "")   not squeezed at all: \(nonsense?.note ?? "")")
    check(stopped?.failed == true && nonsense?.failed == true && nonsense?.note.contains("damaged") == true, "one cut short, and one that is only words, are refused in plain words")
    check(emptyOutput(of: tool, last: 2), "and neither leaves anything behind")
    check((try? String(contentsOf: notes, encoding: .utf8)) == words && (try? Data(contentsOf: five)) == Rar.five(plain + [("naïve 日本.txt", bytes("naïve 日本.txt"))]), "the originals are unchanged")
}

// MARK: Reading results back

private let quiet = Job(inputs: [], settings: Settings(), folder: scratch)

/// Runs bsdtar, the program Unzip itself uses, to make archives to try and to look inside them.
@discardableResult
private func tar(_ arguments: [String]) -> Int32 {
    (try? Program.run("/usr/bin/bsdtar", arguments, job: quiet).status) ?? -1
}

/// The names inside an archive, as bsdtar lists them.
private func listing(_ archive: URL) -> [String] {
    (try? Program.run("/usr/bin/bsdtar", ["-t", "-f", archive.path], job: quiet).lines) ?? []
}

/// Opens an archive with bsdtar alone, leaving nothing out, into a folder in scratch.
private func unpacked(_ archive: URL, _ name: String) -> URL {
    let folder = scratch.appendingPathComponent("unpacked/\(name)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    tar(["-x", "-f", archive.path, "-C", folder.path])
    return folder
}

/// Everything under a folder by its path from there: a file's contents, and for a folder or a link
/// a word saying which.
private func tree(_ folder: URL) -> [String: Data] {
    var found: [String: Data] = [:]
    guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return found }
    while let path = walker.nextObject() as? String {
        let url = folder.appendingPathComponent(path)
        switch (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType {
        case .typeDirectory: found[path] = Data("a folder".utf8)
        case .typeSymbolicLink: found[path] = Data("a link to \((try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? "?")".utf8)
        default: found[path] = (try? Data(contentsOf: url)) ?? Data("unreadable".utf8)
        }
    }
    return found
}

/// Every file of this name anywhere in scratch.
private func everything(named name: String) -> [String] {
    guard let walker = FileManager.default.enumerator(atPath: scratch.path) else { return [] }
    var found: [String] = []
    while let path = walker.nextObject() as? String {
        if (path as NSString).lastPathComponent == name { found.append(path) }
    }
    return found
}

/// Whether the last few runs of a tool left their output folders empty.
private func emptyOutput(of tool: FileTool, last count: Int = 1) -> Bool {
    let out = scratch.appendingPathComponent("out")
    let folders = ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).filter { $0.hasPrefix(tool.info.id + "-") }
        .sorted { (Int($0.dropFirst(tool.info.id.count + 1)) ?? 0) < (Int($1.dropFirst(tool.info.id.count + 1)) ?? 0) }
    return folders.suffix(count).allSatisfy { (try? FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent($0).path)) == [] }
}

private var halts = 0

/// Runs a tool and stops it once it has asked `after` times whether to carry on. Says whether it
/// stopped, and where it was writing.
private func stopping(_ tool: FileTool, _ inputs: [URL], after: Int) -> (stopped: Bool, folder: URL) {
    halts += 1
    let folder = scratch.appendingPathComponent("out/stopped-\(tool.info.id)-\(halts)", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var asked = 0
    let job = Job(inputs: inputs, settings: Settings(for: tool.options), folder: folder, stopped: {
        asked += 1
        return asked > after
    })
    do {
        _ = try tool.run(job)
        return (false, folder)
    } catch {
        return (error is Stopped, folder)
    }
}

/// Bytes that will not squeeze down, the same every time.
private func noise(_ count: Int) -> Data {
    var seed: UInt64 = 0x9E3779B97F4A7C15
    var words = [UInt64](repeating: 0, count: (count + 7) / 8)
    for index in words.indices {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        words[index] = seed
    }
    return words.withUnsafeBytes { Data($0.prefix(count)) }
}

private func isMarked(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties) != nil
}

/// How much memory this program is using.
private func footprint() -> Int64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
}

// MARK: Lock Folder
//
// Everything below is Lock Folder's own, helpers included, so that it stands apart from the checks above.

private func checkLockFolder() {
    section("Lock Folder")
    let tool = LockFolder(), files = FileManager.default
    lockCloseLeftovers()

    // A folder as people keep one: files at several depths, a name with accents, a hidden file, an
    // empty folder, a link, and something that will not squeeze. Then things for the failures.
    let home = Fixture.folder.appendingPathComponent("lock", isDirectory: true)
    let papers = home.appendingPathComponent("Papers", isDirectory: true)
    Fixture.text("lock/Papers/letter.txt", "dear all\n")
    Fixture.text("lock/Papers/sub/deep/notes.txt", "notes\n")
    Fixture.text("lock/Papers/naïve 日本.txt", "accents\n")
    Fixture.text("lock/Papers/.hidden", "kept as well\n")
    try? files.createDirectory(at: papers.appendingPathComponent("empty"), withIntermediateDirectories: true)
    try? files.createSymbolicLink(atPath: papers.appendingPathComponent("link").path, withDestinationPath: "letter.txt")
    try? lockNoise(300_000).write(to: papers.appendingPathComponent("scan.bin"))
    let lone = Fixture.text("lock/elsewhere/passport.txt", "number 12345\n"), twin = Fixture.text("lock/other/Passport.txt", "another\n")
    let hollow = home.appendingPathComponent("Hollow", isDirectory: true)
    try? files.createDirectory(at: hollow, withIntermediateDirectories: true)
    let secret = Fixture.text("lock/Shut/inner/secret.txt", "no entry\n"), shut = home.appendingPathComponent("Shut", isDirectory: true)
    Fixture.text("lock/Shut/open.txt", "fine\n")
    let before = lockTree(home)

    // One folder.
    let single = run(tool, [papers], ["password": "open sesame"]).first
    if let image = single?.file, single?.failed == false {
        print("     \(image.lastPathComponent), \(single?.note ?? ""), \(Bytes.text(image.bytes))")
        check(image.lastPathComponent == "Papers.dmg" && single?.note == "9 items, locked", "Lock Folder names the image after the folder, and says how much went in")
        let right = lockInfo(image, "open sesame"), wrong = lockInfo(image, "open sesam")
        check(right.status == 0 && right.printed.contains("Encryption: AES-256") && right.printed.contains("Format: UDZO"),
              "hdiutil reads it with the right password, and says it is scrambled with AES-256")
        print("     the wrong password: \(wrong.complaint.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last ?? "")")
        check(wrong.status != 0 && wrong.complaint.contains("Authentication error"), "and refuses it with the wrong one")
        check(lockInfo(image, "").status != 0, "and with none at all")
        let data = (try? Data(contentsOf: image)) ?? Data()
        check(data.count > 300_000 && data.range(of: lockNoise(300_000).prefix(48)) == nil && data.range(of: Data("dear all".utf8)) == nil,
              "nothing of the files can be read in the image as it lies on the disk")
        lockOpened(image, "open sesame") { disk in
            let inside = lockTree(disk)
            print("     inside: \(inside.keys.sorted().joined(separator: "  "))")
            check(inside == lockTree(papers) && inside.count == 9, "opened, every file inside is the same byte for byte: hidden ones, the link and the empty folder too")
            check((try? Data("new".utf8).write(to: disk.appendingPathComponent("new.txt"))) == nil, "and it was opened read-only")
        }
    } else {
        print("     \(single?.note ?? "no result")")
        check(false, "Lock Folder locks a folder")
    }

    // Things from two folders, one of them given twice. Each lands at the top of the image.
    let several = run(tool, [papers, lone, papers], ["password": "open sesame"]).first
    if let image = several?.file, several?.failed == false {
        check(image.lastPathComponent == "Papers.dmg" && several?.note == "11 items, locked", "several things make one image, named after the first of them")
        lockOpened(image, "open sesame") { disk in
            var expected = Dictionary(uniqueKeysWithValues: lockTree(papers).map { ("Papers/" + $0.key, $0.value) })
            expected["Papers"] = Data("a folder".utf8)
            expected["passport.txt"] = Data("number 12345\n".utf8)
            check(lockTree(disk) == expected, "a folder and a file from elsewhere are both inside whole, and nothing went in twice")
        }
    } else {
        print("     \(several?.note ?? "no result")")
        check(false, "Lock Folder locks several things")
    }

    // One file, and a password with accents. Pasted, an accented letter can be a plain letter and
    // its accent; typed, it is one character. The image has to open with the typed kind.
    let typed = "pässwörd ñ 日本", pasted = typed.decomposedStringWithCanonicalMapping
    let accented = run(tool, [lone], ["password": pasted]).first
    if let image = accented?.file, accented?.failed == false {
        check(image.lastPathComponent == "passport.dmg" && accented?.note == "1 item, locked", "one file alone is locked under its own name")
        print("     \(typed.utf8.count) bytes as typed, \(pasted.utf8.count) as pasted; hdiutil takes the pasted bytes: \(lockInfo(image, pasted).status == 0 ? "yes" : "no")")
        check(typed.utf8.count != pasted.utf8.count && lockInfo(image, typed).status == 0,
              "a password with accents works: given with letters and accents apart, the image opens with it as a keyboard types it")
        check(lockInfo(image, "passwoerd n 日本").status != 0, "and not with the accents left off")
        lockOpened(image, typed) { disk in
            check(lockTree(disk) == ["passport.txt": Data("number 12345\n".utf8)], "the file inside is the same byte for byte")
        }
    } else {
        print("     \(accented?.note ?? "no result")")
        check(false, "Lock Folder takes a password with accents")
    }

    // Failures. Each is refused before any image is begun.
    let none = run(tool, [papers], ["password": ""]).first
    check(none?.failed == true && none?.file == nil && none?.note == "Type a password to lock these with.", "an empty password is refused in plain words")
    check(run(tool, [papers], ["password": "two\nlines"]).first?.note == "A password cannot have a line break or a tab in it.", "so is one with a line break in it")
    let gone = run(tool, [home.appendingPathComponent("not-there"), papers], ["password": "x"]).first
    check(gone?.failed == true && gone?.note == "not-there is no longer there.", "a folder that has gone is named")
    let twins = run(tool, [lone, twin], ["password": "x"]).first
    check(twins?.failed == true && twins?.note.contains("Two of these are called Passport.txt") == true, "two things with one name are refused, since one would bury the other")
    check(run(tool, [hollow], ["password": "x"]).first?.note == "Hollow is empty, so there is nothing to lock.", "an empty folder alone is refused")
    // hdiutil would ask for an administrator's password here, or leave the file out without a word.
    try? files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret.path)
    let barred = run(tool, [shut], ["password": "x"]).first
    try? files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret.path)
    print("     a file that may not be read: \(barred?.note ?? "")")
    check(barred?.failed == true && barred?.note.hasPrefix("secret.txt may not be read, so nothing was locked.") == true, "a file that may not be read stops the lot, and is named")
    try? files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret.deletingLastPathComponent().path)
    let closed = run(tool, [papers, shut], ["password": "x"]).first
    try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: secret.deletingLastPathComponent().path)
    check(closed?.failed == true && closed?.note.hasPrefix("inner may not be read") == true, "so does a folder that may not be opened")
    check(lockEmptyOutput(last: 7), "none of these leaves an image behind")
    check(lockTree(home) == before, "the originals are unchanged, with nothing added beside them")

    // Stopping part of the way through 192 MB.
    let heavy = home.appendingPathComponent("Heavy", isDirectory: true)
    try? files.createDirectory(at: heavy, withIntermediateDirectories: true)
    for index in 1...3 { try? lockNoise(64_000_000).write(to: heavy.appendingPathComponent("part \(index).bin")) }
    let folder = scratch.appendingPathComponent("out/stopped-lock-folder", isDirectory: true)
    try? files.createDirectory(at: folder, withIntermediateDirectories: true)
    var asked = 0
    let job = Job(inputs: [heavy], settings: Settings(for: tool.options, ["password": "open sesame"]), folder: folder, stopped: {
        asked += 1
        return asked > 60
    })
    var halted = false
    do { _ = try tool.run(job) } catch { halted = error is Stopped }
    check(halted && (try? files.contentsOfDirectory(atPath: folder.path)) == [], "stopped part of the way, it leaves no half-made image")
    try? files.removeItem(at: heavy)
    let listed = (try? LockFolder.hdiutil(["info"], password: "", job: lockQuiet))?.printed ?? ""
    check(!listed.contains(folder.path), "nor its half-made disk left showing in the Finder")
    check(lockOpenImages().isEmpty, "and no image is left open: every one looked into was closed again")
}

private let lockQuiet = Job(inputs: [], settings: Settings(), folder: scratch)

/// What hdiutil says about an image when it is given a password.
private func lockInfo(_ image: URL, _ password: String) -> (status: Int32, printed: String, complaint: String) {
    (try? LockFolder.hdiutil(["imageinfo", "-stdinpass", image.path], password: password, job: lockQuiet)) ?? (-1, "", "hdiutil did not start")
}

private var lockOpenings = 0

/// Opens an image read-only at a folder inside scratch, where the Finder does not show it, hands
/// that folder to `look`, and closes the image again whatever `look` found.
private func lockOpened(_ image: URL, _ password: String, _ look: (URL) -> Void) {
    lockOpenings += 1
    let point = scratch.appendingPathComponent("lock-opened/\(lockOpenings)", isDirectory: true)
    try? FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
    let attached = try? LockFolder.hdiutil(
        ["attach", "-stdinpass", "-readonly", "-nobrowse", "-mountpoint", point.path, image.path], password: password, job: lockQuiet
    )
    guard attached?.status == 0 else {
        print("     \(attached?.complaint ?? "hdiutil did not start")")
        check(false, "\(image.lastPathComponent) opens with its password")
        return
    }
    defer { lockClose(point.path) }
    look(point)
}

/// Closes an image by the folder it is open at. Asked again more firmly if the first time fails.
private func lockClose(_ point: String) {
    for more in [[], ["-force"]] {
        if (try? LockFolder.hdiutil(["detach", point] + more, password: "", job: lockQuiet))?.status == 0 { return }
    }
}

/// The folders inside scratch that images are open at now.
private func lockOpenImages() -> [String] {
    let info = (try? LockFolder.hdiutil(["info"], password: "", job: lockQuiet))?.printed ?? ""
    return info.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: "\t").map(String.init)
        guard let last = parts.last, parts.count > 1, last.hasPrefix(scratch.path + "/") else { return nil }
        return last
    }
}

/// Closes any image an earlier run of these checks left open, if it was cut short.
private func lockCloseLeftovers() {
    for point in lockOpenImages() { lockClose(point) }
}

/// Everything under a folder by its path from there: a file's contents, and for a folder or a link
/// a word saying which.
private func lockTree(_ folder: URL) -> [String: Data] {
    var found: [String: Data] = [:]
    guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return found }
    while let path = walker.nextObject() as? String {
        let url = folder.appendingPathComponent(path)
        switch (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType {
        case .typeDirectory: found[path] = Data("a folder".utf8)
        case .typeSymbolicLink: found[path] = Data("a link to \((try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? "?")".utf8)
        default: found[path] = (try? Data(contentsOf: url)) ?? Data("unreadable".utf8)
        }
    }
    return found
}

/// Whether the last few runs of Lock Folder left their output folders empty.
private func lockEmptyOutput(last count: Int) -> Bool {
    let out = scratch.appendingPathComponent("out"), start = "lock-folder-"
    let folders = ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).filter { $0.hasPrefix(start) }
        .sorted { (Int($0.dropFirst(start.count)) ?? 0) < (Int($1.dropFirst(start.count)) ?? 0) }
    return folders.count >= count && folders.suffix(count).allSatisfy { (try? FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent($0).path)) == [] }
}

/// Bytes that will not squeeze down, the same every time.
private func lockNoise(_ count: Int) -> Data {
    var seed: UInt64 = 0xD1B54A32D192ED03
    var words = [UInt64](repeating: 0, count: (count + 7) / 8)
    for index in words.indices {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        words[index] = seed
    }
    return words.withUnsafeBytes { Data($0.prefix(count)) }
}
