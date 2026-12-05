// Checks for new versions: comparing versions, reading GitHub's answer, cutting and reading the notes, what
// is sent when the app asks, the daily look, what the card says, the signature rule, and whole installs.
//
// The installs are run on made-up copies of the app in the scratch folder: an app is put together there from
// this program and the two libraries, signed by nobody, and made into a disk image, which is then fetched,
// checked and put in place of another made-up copy. Such an image has to be refused under the real rule, and
// is; the steps after the check are then tried under a stand-in rule that only asks for the app's identifier.
// DOTBELT_UPDATE_TEST_IMAGE=<a Dotbelt disk image> uses that image instead, and one that Apple has notarized
// goes through under the real rule.
//
// Nothing outside the scratch folder is written, no disk image is opened anywhere but in it, nothing is
// started, and the only network use is this program talking to itself on 127.0.0.1.

import AppKit
import Foundation
import Security

func checkUpdate() {
    let home = scratch.appendingPathComponent("update", isDirectory: true)
    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let before = UpdateInstaller.scratchHome
    UpdateInstaller.scratchHome = home
    defer { UpdateInstaller.scratchHome = before }

    checkVersions()
    checkFeed()
    checkNotes()
    checkAsking(home)
    checkLooking(home)
    checkCard(home)
    let libraries = ["libmp3lame.dylib", "libwebp.dylib"].compactMap { name in
        Codecs.folders.map { $0.appendingPathComponent(name) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    if libraries.count < 2 {
        print("     the MP3 and WebP libraries were not found, so the made-up app has none inside it: the checks of nested code are left out")
    }
    checkSignatures(home, libraries.count == 2 ? libraries : [])
    checkInstalls(home, libraries.count == 2 ? libraries : [])
}

// MARK: - Helpers

private func version(_ text: String) -> AppVersion { AppVersion(text)! }

/// Lets the main thread carry on with its own work, as it does in the app, until `done` or the time is up.
@discardableResult
private func settle(_ seconds: Double = 5, until done: () -> Bool) -> Bool {
    let limit = Date().addingTimeInterval(seconds)
    while !done(), Date() < limit { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
    return done()
}

private func pause(_ seconds: Double) {
    settle(seconds) { false }
}

@discardableResult
private func tool(_ path: String, _ arguments: [String]) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
}

private func said(_ path: String, _ arguments: [String]) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// GitHub's answer for one release, as it really comes: other assets beside the image, and the text with its
/// Install and Checksum parts.
private func canned(
    tag: String = "v1.1", asset: String = "https://github.com/ysrdevs/dotbelt/releases/download/v1.1/Dotbelt-1.1.dmg",
    name: String = "Dotbelt-1.1.dmg", size: String = "13212672", page: String = "https://github.com/ysrdevs/dotbelt/releases/tag/v1.1"
) -> Data {
    Data("""
    {"tag_name":"\(tag)","name":"Dotbelt 1.1","draft":false,"prerelease":false,"html_url":"\(page)",
     "body":"Lighter.\\r\\n\\r\\n## Fixed\\r\\n\\r\\n- One thing.\\r\\n\\r\\n## Install\\r\\n\\r\\nDownload the image below.\\r\\n\\r\\n## Checksum\\r\\n\\r\\nabc",
     "assets":[{"name":"notes.txt","browser_download_url":"https://example.com/notes.txt","size":3},{"name":"\(name)","browser_download_url":"\(asset)","size":\(size)}]}
    """.utf8)
}

private func refusal(_ body: () throws -> Void) -> UpdateError? {
    do { try body() } catch { return error as? UpdateError }
    return nil
}

/// Changes one bit in the middle of a file. False when it could not.
private func flipBit(in file: URL) -> Bool {
    guard var data = try? Data(contentsOf: file), !data.isEmpty else { return false }
    data[data.count / 2] ^= 0x01
    return (try? data.write(to: file)) != nil
}

private func word(_ phase: UpdateModel.Phase) -> String {
    switch phase {
    case .idle: return "idle"
    case .checking: return "checking"
    case .current: return "current"
    case .available: return "available"
    case .downloading: return "downloading"
    case .verifying: return "verifying"
    case .ready: return "ready"
    case .restarting: return "restarting"
    case .byHand: return "by hand"
    case .failed: return "failed"
    }
}

private func failure(_ model: UpdateModel) -> String {
    if case .failed(let why) = model.phase { return why }
    return ""
}

/// A model for the checks: it remembers nothing past the check, reads no switch of a trial run, and is
/// pointed at a feed in the scratch folder.
private func newModel(_ source: URL?, store: UpdateStore = .passing()) -> UpdateModel {
    let model = UpdateModel(store: store, demo: nil)
    model.source = source
    model.offline = false
    model.auto = false
    model.firstLook = 0.05
    model.workPause = 0.1
    return model
}

/// This program answering on 127.0.0.1 as GitHub would, and noting what it was asked. It listens on this Mac
/// alone: nothing outside it can reach it.
private final class Loopback {
    struct Reply {
        var status = 200
        var body = Data()
        /// Send only this much of the body, then wait for `resume` before going on.
        var holdAfter: Int?
        /// Send only this much of the body, then hang up.
        var cutAfter: Int?
    }

    let port: Int
    var reply: (String) -> Reply = { _ in Reply(status: 404) }
    let resume = DispatchSemaphore(value: 0)
    private let listener: Int32
    private let lock = NSLock()
    private var heard: [String] = []

    init?() {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        port = Loopback.listen(on: listener)
        guard listener >= 0, port > 0 else { return nil }
        Thread.detachNewThread { [self] in serve() }
    }

    private static func listen(on listener: Int32) -> Int {
        guard listener >= 0 else { return 0 }
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) } }
        guard bound == 0, Darwin.listen(listener, 8) == 0 else { return 0 }
        var named = sockaddr_in()
        var length = size
        let found = withUnsafeMutablePointer(to: &named) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) } }
        return found == 0 ? Int(UInt16(bigEndian: named.sin_port)) : 0
    }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    /// What was asked so far: each request's first line and headers, as they arrived.
    var requests: [String] {
        lock.lock()
        defer { lock.unlock() }
        return heard
    }

    func stop() {
        shutdown(listener, SHUT_RDWR)
        close(listener)
    }

    private func serve() {
        while true {
            let caller = accept(listener, nil, nil)
            guard caller >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(caller, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { [self] in answer(caller) }
        }
    }

    private func answer(_ caller: Int32) {
        defer { close(caller) }
        var head = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while head.range(of: Data("\r\n\r\n".utf8)) == nil {
            let count = read(caller, &buffer, buffer.count)
            guard count > 0 else { return }
            head.append(contentsOf: buffer[0..<count])
        }
        let text = String(decoding: head, as: UTF8.self)
        lock.lock()
        heard.append(text)
        lock.unlock()
        let path = text.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let reply = reply(path)
        let words = [200: "OK", 403: "Forbidden", 404: "Not Found", 429: "Too Many Requests", 500: "Server Error"][reply.status] ?? "OK"
        send(caller, Data("HTTP/1.1 \(reply.status) \(words)\r\nContent-Length: \(reply.body.count)\r\nContent-Type: application/octet-stream\r\nConnection: close\r\n\r\n".utf8))
        if let part = reply.cutAfter {
            send(caller, reply.body.prefix(part))
        } else if let part = reply.holdAfter {
            send(caller, reply.body.prefix(part))
            resume.wait()
            send(caller, reply.body.dropFirst(part))
        } else {
            send(caller, reply.body)
        }
    }

    private func send(_ caller: Int32, _ data: Data) {
        var sent = 0
        let bytes = [UInt8](data)
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { write(caller, $0.baseAddress, $0.count) }
            guard count > 0 else { return }
            sent += count
        }
    }
}

// MARK: - Versions

private func checkVersions() {
    section("Updates: versions")
    check(version("2.10") > version("2.9"), "2.10 comes after 2.9")
    check(version("1.0.1") > version("1.0"), "1.0.1 comes after 1.0")
    check(version("2.0.10") > version("2.0.9"), "2.0.10 comes after 2.0.9")
    check(version("1.1") > version("1.0.9") && version("1.0.9") < version("1.1"), "1.1 comes after 1.0.9")
    check(version("10.0") > version("9.9.9"), "10.0 comes after 9.9.9")
    check(version("v2.1") == version("2.1.0") && version("V2.1") == version("2.1"), "v2.1 is 2.1.0, with a small v or a large one")
    check(version(" 1.2\n") == version("1.2"), "space around a version does not matter")
    check(!(version("1.0") > version("1.0")) && !(version("1.0") > version("1.0.0")) && !(version("1.0.0") > version("1.0")), "1.0 is not newer than itself, however it is written")
    check(version("1.2.3.4") > version("1.2.3") && version("1.2.3.4").description == "1.2.3.4", "four numbers are a version")
    check(version("v1.1").description == "1.1" && version("01.02").description == "1.2", "a version is written back plainly")
    let refused = ["latest", "2.0-beta", "", "1..2", "1.2.3.4.5", ".1", "1.", "v", "1.2b", "1,2", "-1.0", "1.0 beta", "١.٢", "1234567.0", "vv1.0"]
    let taken = refused.filter { AppVersion($0) != nil }
    check(taken.isEmpty, "a tag that is not a version is refused: \(refused.count) kinds tried\(taken.isEmpty ? "" : ", taken: \(taken)")")
    let sorted = ["1.10", "1.2", "1.0", "0.9.9", "1.2.1", "2.0"].map(version).sorted().map(\.description)
    check(sorted == ["0.9.9", "1.0", "1.2", "1.2.1", "1.10", "2.0"], "versions sort by their numbers, not as words")
}

// MARK: - GitHub's answer

private func checkFeed() {
    section("Updates: GitHub's answer")
    let parsed = UpdateFeed.parse(canned(), localFiles: false)
    check(parsed?.version == "1.1" && parsed?.image.absoluteString == "https://github.com/ysrdevs/dotbelt/releases/download/v1.1/Dotbelt-1.1.dmg" && parsed?.size == 13_212_672,
          "GitHub's answer gives the version, the image and its size")
    check(parsed?.notes == "Lighter.\n\n## Fixed\n\n- One thing.", "the notes stop before Install")
    check(parsed?.page.absoluteString == "https://github.com/ysrdevs/dotbelt/releases/tag/v1.1", "and the release's page")
    check(UpdateFeed.parse(canned(page: "http://example.com/x"), localFiles: false)?.page == UpdateFeed.releasesPage
        && UpdateFeed.parse(canned(page: "javascript:alert(1)"), localFiles: false)?.page == UpdateFeed.releasesPage,
          "a page that is not an https one gives way to the list of releases")
    check(UpdateFeed.parse(canned(asset: "http://github.com/ysrdevs/dotbelt/releases/download/v1.1/Dotbelt-1.1.dmg"), localFiles: false) == nil,
          "an image that does not come over HTTPS is refused")
    check(UpdateFeed.parse(canned(asset: "ftp://example.com/Dotbelt-1.1.dmg"), localFiles: false) == nil
        && UpdateFeed.parse(canned(asset: "ftp://example.com/Dotbelt-1.1.dmg"), localFiles: true) == nil, "so is one from any other kind of address")
    check(UpdateFeed.parse(canned(asset: "file:///tmp/Dotbelt-1.1.dmg"), localFiles: false) == nil
        && UpdateFeed.parse(canned(asset: "file:///tmp/Dotbelt-1.1.dmg"), localFiles: true) != nil, "an image in a file is refused unless the feed is a made-up one")
    check(UpdateFeed.parse(canned(asset: "http://127.0.0.1:8000/Dotbelt-1.1.dmg"), localFiles: false) == nil
        && UpdateFeed.parse(canned(asset: "http://127.0.0.1:8000/Dotbelt-1.1.dmg"), localFiles: true) != nil
        && UpdateFeed.parse(canned(asset: "http://192.168.1.5:8000/Dotbelt-1.1.dmg"), localFiles: true) == nil,
          "an image served from this Mac is refused unless the feed is a made-up one, and one from another machine always")
    check(UpdateFeed.parse(canned(name: "Dotbelt-1.1.zip"), localFiles: false) == nil, "a release with no disk image is refused")
    check(UpdateFeed.parse(canned(name: "Dotbelt-1.1.DMG"), localFiles: false) != nil, "a disk image is known by its ending, in capitals too")
    check(UpdateFeed.parse(canned(tag: "nightly"), localFiles: false) == nil && UpdateFeed.parse(canned(tag: "v1.1-rc1"), localFiles: false) == nil,
          "a release whose tag is not a version is refused")
    let text = String(decoding: canned(), as: UTF8.self)
    let draft = Data(text.replacingOccurrences(of: "\"draft\":false", with: "\"draft\":true").utf8)
    let early = Data(text.replacingOccurrences(of: "\"prerelease\":false", with: "\"prerelease\":true").utf8)
    check(UpdateFeed.parse(draft, localFiles: false) == nil && UpdateFeed.parse(early, localFiles: false) == nil, "a draft or a pre-release is refused")

    let bad: [(String, String)] = [
        ("GitHub's own \"Not Found\"", "{\"message\":\"Not Found\"}"), ("a web page", "<html><body>Sign in</body></html>"), ("nothing at all", ""),
        ("a list", "[1,2,3]"), ("JSON cut short", String(text.prefix(text.count / 2))), ("a tag that is a number", text.replacingOccurrences(of: "\"v1.1\"", with: "1.1")),
        ("assets that are not a list", "{\"tag_name\":\"v1.1\",\"assets\":{\"name\":\"Dotbelt-1.1.dmg\"}}"), ("no assets", "{\"tag_name\":\"v1.1\"}"),
        ("an empty list of assets", "{\"tag_name\":\"v1.1\",\"assets\":[]}"), ("an asset with no address", "{\"tag_name\":\"v1.1\",\"assets\":[{\"name\":\"Dotbelt-1.1.dmg\",\"size\":5}]}"),
        ("an asset whose address is not text", "{\"tag_name\":\"v1.1\",\"assets\":[{\"name\":\"Dotbelt-1.1.dmg\",\"browser_download_url\":17}]}"),
    ]
    let passed = bad.filter { UpdateFeed.parse(Data($0.1.utf8), localFiles: false) != nil }.map(\.0)
    check(passed.isEmpty, "an answer that is not a release is refused: \(bad.count) kinds tried\(passed.isEmpty ? "" : ", taken: \(passed)")")

    let two = Data("""
    {"tag_name":"v2.0","assets":[{"name":"Dotbelt-2.0.dmg.sha256","browser_download_url":"https://example.com/sum","size":64},
     {"name":"Dotbelt-2.0.dmg","browser_download_url":"https://example.com/first.dmg","size":10},{"name":"Other.dmg","browser_download_url":"https://example.com/second.dmg","size":20}]}
    """.utf8)
    let first = UpdateFeed.parse(two, localFiles: false)
    check(first?.image.lastPathComponent == "first.dmg" && first?.size == 10 && first?.notes == "" && first?.page == UpdateFeed.releasesPage,
          "the first disk image of several is the one, and a release with no text or page still reads")
    let mixed = Data("""
    {"tag_name":"v2.0","assets":[{"name":"Dotbelt-2.0.dmg","browser_download_url":"http://example.com/plain.dmg","size":10},{"name":"Dotbelt-2.0.dmg","browser_download_url":"https://example.com/safe.dmg","size":10}]}
    """.utf8)
    check(UpdateFeed.parse(mixed, localFiles: false)?.image.lastPathComponent == "safe.dmg", "an image over plain HTTP is passed over for one over HTTPS")
    check(UpdateFeed.parse(canned(size: "null"), localFiles: false).map { $0.size == nil } == true
        && UpdateFeed.parse(canned(size: "\"big\""), localFiles: false).map { $0.size == nil } == true
        && UpdateFeed.parse(canned(size: "0"), localFiles: false).map { $0.size == nil } == true
        && UpdateFeed.parse(canned(size: "-5"), localFiles: false).map { $0.size == nil } == true,
          "a size that is missing, not a number, nought or less is no size")
    check(UpdateFeed.source.absoluteString == "https://api.github.com/repos/ysrdevs/dotbelt/releases/latest" || UpdateFeed.override != nil,
          "the question goes to GitHub's latest release of \(UpdateFeed.repository)")
    check(UpdateFeed.releasesPage.absoluteString == "https://github.com/ysrdevs/dotbelt/releases", "and the list of releases is on GitHub too")
}

// MARK: - Notes

private func checkNotes() {
    section("Updates: the notes")
    check(UpdateFeed.notes("New things.\n\n## Install\n\nDrag it.") == "New things.", "the notes stop at an Install heading")
    check(UpdateFeed.notes("New things.\n\n## Checksum\n\nabc") == "New things.", "and at a Checksum heading")
    check(UpdateFeed.notes("New things.\n\n### installing\nDrag it.") == "New things." && UpdateFeed.notes("New.\n# INSTALL\nx") == "New."
        && UpdateFeed.notes("New.\n  ## Checksums (SHA-256)\nabc") == "New.", "whatever the size of the heading, its capitals or its ending")
    check(UpdateFeed.notes("Install it by dragging.\n\n- Install: easier now.\n\n## Fixed\n\n- The checksum tool.") == "Install it by dragging.\n\n- Install: easier now.\n\n## Fixed\n\n- The checksum tool.",
          "a line that only speaks of installing, or of a checksum, is kept")
    check(UpdateFeed.notes("## New\r\n\r\n- One\r\n\r\n## Install\r\n\r\nx") == "## New\n\n- One", "line endings from Windows are read as line endings")
    check(UpdateFeed.notes("## Install\n\nDrag it.") == "" && UpdateFeed.notes("") == "" && UpdateFeed.notes("\n\n  \n") == "", "a release that says nothing new has no notes")
    check(UpdateFeed.notes(String(repeating: "word ", count: 5000)).count == 6000, "very long notes are cut to a length that can be shown")

    typealias Block = UpdateNotes.Block
    let blocks = UpdateNotes.blocks("Lighter.\n\n## New\n\n- **One** thing\n  that runs on.\n- Another, with `code`.\n  - Inside it.\n\n1. First\n2. Second\n\n```\nDotbelt list\n```\n<!-- a note to self -->\n---\n> Said")
    let wanted: [Block] = [
        .paragraph("Lighter."), .heading(2, "New"),
        .entry(level: 0, marker: nil, text: "**One** thing that runs on."), .entry(level: 0, marker: nil, text: "Another, with `code`."), .entry(level: 1, marker: nil, text: "Inside it."),
        .entry(level: 0, marker: "1.", text: "First"), .entry(level: 0, marker: "2.", text: "Second"),
        .code("Dotbelt list"), .rule, .quote("Said"),
    ]
    check(blocks == wanted, "release notes are read as headings, lists, code, rules and quotations")
    if blocks != wanted { print("     got \(blocks)") }
    check(UpdateNotes.blocks("- [ ] To do\n- [x] Done\n* Star\n+ Plus") == [
        .entry(level: 0, marker: "○", text: "To do"), .entry(level: 0, marker: "✓", text: "Done"), .entry(level: 0, marker: nil, text: "Star"), .entry(level: 0, marker: nil, text: "Plus"),
    ], "boxes to tick and the other bullets are read as entries")
    check(UpdateNotes.blocks("#NoSpace\n####### Seven\n## Closed ##") == [.paragraph("#NoSpace ####### Seven"), .heading(2, "Closed")],
          "a heading needs its space, has six marks at most, and may be closed")
    check(UpdateNotes.blocks("One\ntwo\n\nThree") == [.paragraph("One two"), .paragraph("Three")] && UpdateNotes.blocks("").isEmpty && UpdateNotes.blocks("<!-- only this -->").isEmpty,
          "lines run on into a paragraph until an empty one, and nothing gives nothing")
    check(UpdateNotes.blocks("```\n  a\n    b\n```") == [.code("a\n  b")] && UpdateNotes.blocks("~~~\nnever closed") == [.code("never closed")],
          "code keeps its lines and its own indent, closed or not")

    typealias Span = UpdateNotes.Span
    let spans = UpdateNotes.spans("**Bold**, *slanted*, `code_here`, snake_case, 2 * 3, a [link](https://example.com/a) and ~~gone~~.")
    check(spans.map(\.text).joined() == "Bold, slanted, code_here, snake_case, 2 * 3, a link and gone.", "the marks of Markdown are taken out of the words")
    if spans.map(\.text).joined() != "Bold, slanted, code_here, snake_case, 2 * 3, a link and gone." { print("     got \(spans.map(\.text).joined())") }
    check(spans.first == Span(text: "Bold", bold: true) && spans.contains(Span(text: "slanted", italic: true)) && spans.contains(Span(text: "code_here", code: true)) && spans.contains(Span(text: "gone", struck: true)),
          "and what was bold, slanted, code or struck out is still known to be")
    check(spans.first { $0.text == "link" }?.link?.absoluteString == "https://example.com/a", "a link keeps where it leads")
    let unsafe = UpdateNotes.spans("[a](javascript:alert(1)) [b](file:///etc/hosts) [c](http://example.com) [d](dotbelt://x) <a href=\"https://example.com\">e</a> [f](https://)")
    check(unsafe.allSatisfy { $0.link == nil } && unsafe.map(\.text).joined().contains("a") && !unsafe.map(\.text).joined().contains("href"),
          "only links to https pages can be followed, and a web page's own tags are dropped")
    let bare = UpdateNotes.spans("See https://github.com/ysrdevs/dotbelt/releases. Or <https://dotbelt.app>!")
    check(bare.compactMap(\.link).map(\.absoluteString) == ["https://github.com/ysrdevs/dotbelt/releases", "https://dotbelt.app"], "a bare https address is a link, without the full stop after it")
    check(UpdateNotes.plain("a \\* b \\_c\\_ ![shot](https://example.com/p.png) ***both*** x<br>y") == "a * b _c_ shot both x\ny",
          "marks with a backslash stay, a picture gives its words, and a line break is kept")
    check(UpdateNotes.spans("***both***") == [Span(text: "both", bold: true, italic: true)] && UpdateNotes.spans("**never closed") == [Span(text: "**never closed")],
          "three marks are bold and slanted, and marks that never close are left as written")
    for (name, notes) in [("the made-up notes", UpdateModel.demoNotes), ("the long made-up notes", UpdateModel.demoLongNotes)] {
        let read = UpdateNotes.blocks(notes)
        let words = read.map { block -> String in
            switch block {
            case .heading(_, let text), .paragraph(let text), .quote(let text), .entry(_, _, let text): return UpdateNotes.plain(text)
            case .code(let text): return text
            case .rule: return ""
            }
        }.joined(separator: "\n")
        check(read.count >= 6 && !words.contains("**") && !words.contains("##") && !words.contains("```") && !words.contains("]("), "\(name) are set without a mark left in them (\(read.count) pieces)")
    }
}

// MARK: - What is sent

private func checkAsking(_ home: URL) {
    section("Updates: what is asked, and what is sent")
    guard let server = Loopback() else {
        check(false, "this program can answer itself on 127.0.0.1")
        return
    }
    defer { server.stop() }
    let image = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    server.reply = { path in
        switch path {
        case "/repos/ysrdevs/dotbelt/releases/latest": return .init(body: canned(asset: server.url("/Dotbelt-1.1.dmg").absoluteString, size: "\(image.count)"))
        case "/none": return .init(status: 404, body: Data("{\"message\":\"Not Found\"}".utf8))
        case "/limit": return .init(status: 403, body: Data("{\"message\":\"API rate limit exceeded\"}".utf8))
        case "/slow": return .init(status: 429)
        case "/broken": return .init(status: 500)
        case "/page": return .init(body: Data("<html>".utf8))
        case "/Dotbelt-1.1.dmg": return .init(body: image)
        case "/held.dmg": return .init(body: image, holdAfter: 60_000)
        case "/cut.dmg": return .init(body: image, cutAfter: 60_000)
        default: return .init(status: 404)
        }
    }

    let found = try? UpdateFeed.latest(from: server.url("/repos/ysrdevs/dotbelt/releases/latest"))
    check(found?.version == "1.1" && found?.size == Int64(image.count) && found?.image.host == "127.0.0.1", "asked over the wire, the newest release is read")
    let asked = server.requests.first ?? ""
    let lines = asked.components(separatedBy: "\r\n").filter { !$0.isEmpty }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
        let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2 { headers[parts[0].lowercased()] = parts[1] }
    }
    print("     sent: \(lines.joined(separator: " | "))")
    check(server.requests.count == 1 && lines.first == "GET /repos/ysrdevs/dotbelt/releases/latest HTTP/1.1", "it is one request, for the latest release")
    check(headers["user-agent"] == "\(Look.name)/\(AppVersion.running)" && headers["accept"] == "application/vnd.github+json" && headers["accept-language"] == "en",
          "it says only the app's name and version, what kind of answer it wants, and a plain language")
    let known: Set<String> = ["host", "accept", "user-agent", "accept-language", "accept-encoding", "connection"]
    let extra = Set(headers.keys).subtracting(known)
    check(extra.isEmpty && headers["cookie"] == nil && headers["authorization"] == nil, "and nothing else: no cookie, no login, no other header\(extra.isEmpty ? "" : " (\(extra.sorted()))")")
    let os = ProcessInfo.processInfo.operatingSystemVersion
    var telling = ["Darwin", "CFNetwork", "Mac", "arm64", "x86", "\(os.majorVersion).\(os.minorVersion)", NSUserName(), ProcessInfo.processInfo.hostName, Host.current().localizedName ?? "", Locale.current.identifier]
    telling += Locale.preferredLanguages
    // The repository's own name is in the address asked for, and is no news about this Mac.
    let beyond = asked.replacingOccurrences(of: UpdateFeed.repository, with: "")
    let told = telling.filter { $0.count > 1 && beyond.range(of: $0, options: .caseInsensitive) != nil && $0.lowercased() != "en" }
    check(told.isEmpty, "nothing about this Mac is in it: not its macOS, its chip, its name, its user or its languages\(told.isEmpty ? "" : " (\(told))")")

    var nothing = false
    do { nothing = try UpdateFeed.latest(from: server.url("/none")) == nil } catch {}
    check(nothing, "with no release yet, or no repository yet, there is nothing to offer and nothing wrong")
    check(refusal { _ = try UpdateFeed.latest(from: server.url("/limit")) } == .busy && refusal { _ = try UpdateFeed.latest(from: server.url("/slow")) } == .busy,
          "when GitHub says to ask less often, that is what is said")
    check(refusal { _ = try UpdateFeed.latest(from: server.url("/broken")) } == .unreachable, "a failure at GitHub's end is said as not reaching it")
    check(refusal { _ = try UpdateFeed.latest(from: server.url("/page")) } == .unreadable, "an answer that is not a release is said to be unreadable")
    var gone: URL?
    if let other = Loopback() {
        gone = other.url("/x")
        other.stop()
    }
    check(gone.map { url in refusal { _ = try UpdateFeed.latest(from: url) } == .unreachable } ?? false, "with nothing answering, GitHub is said to be out of reach")
    check(refusal { _ = try UpdateFeed.latest(from: home.appendingPathComponent("missing.json")) } == .unreachable, "a made-up feed that is not there is out of reach too")
    let junk = home.appendingPathComponent("junk.json")
    try? Data("{]".utf8).write(to: junk)
    check(refusal { _ = try UpdateFeed.latest(from: junk) } == .unreadable, "and one that is not JSON is unreadable")

    // The download, as far as the check of the image: these bytes are no disk image, so that is where it ends.
    final class Fractions: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [Double] = []
        private var checked = false
        func take(_ step: UpdateInstaller.Step) {
            lock.lock()
            switch step {
            case .downloading(let fraction): seen.append(fraction)
            case .checking: checked = true
            }
            lock.unlock()
        }
        var all: [Double] { lock.lock(); defer { lock.unlock() }; return seen }
        var reachedCheck: Bool { lock.lock(); defer { lock.unlock() }; return checked }
    }
    func left() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: UpdateInstaller.workRoot.path)) ?? []).filter { $0.hasPrefix("\(Look.name)-") }
    }
    let app = home.appendingPathComponent("Nowhere/\(Look.name).app")
    func release(_ path: String, size: Int64?) -> UpdateRelease {
        UpdateRelease(version: "1.1", notes: "", page: UpdateFeed.releasesPage, image: server.url(path), size: size)
    }
    let before = server.requests.count
    let steps = Fractions()
    let whole = refusal { _ = try UpdateInstaller.prepare(release("/Dotbelt-1.1.dmg", size: Int64(image.count)), destination: app, running: version("1.0"), report: steps.take) }
    check(whole == .image && steps.reachedCheck, "a download arrives whole and goes on to be checked, where bytes that are no disk image are refused")
    check(steps.all.last == 1 && steps.all == steps.all.sorted() && steps.all.allSatisfy { $0 >= 0 && $0 <= 1 }, "how far along it is only ever goes up, and ends at the end (\(steps.all.count) reports)")
    let download = server.requests.dropFirst(before).first ?? ""
    check(download.hasPrefix("GET /Dotbelt-1.1.dmg HTTP/1.1") && download.contains("User-Agent: \(Look.name)/\(AppVersion.running)\r\n") && download.range(of: "Darwin|CFNetwork|Cookie", options: .regularExpression) == nil,
          "the download says no more about this Mac than the question did")
    check(refusal { _ = try UpdateInstaller.prepare(release("/Dotbelt-1.1.dmg", size: Int64(image.count) + 1), destination: app, running: version("1.0"), report: { _ in }) } == .tooBig,
          "a download that is not the size the feed gave is refused")
    check(refusal { _ = try UpdateInstaller.prepare(release("/Dotbelt-1.1.dmg", size: Int64(image.count) - 1), destination: app, running: version("1.0"), report: { _ in }) } == .tooBig,
          "one byte more than was promised is refused as well")
    check(refusal { _ = try UpdateInstaller.prepare(release("/gone.dmg", size: nil), destination: app, running: version("1.0"), report: { _ in }) } == .download,
          "a download GitHub does not have is said not to have finished")
    check(refusal { _ = try UpdateInstaller.prepare(release("/cut.dmg", size: Int64(image.count)), destination: app, running: version("1.0"), report: { _ in }) } == .download,
          "so is one that breaks off part of the way")
    let stop = UpdateStop()
    var stopped = false
    let reached = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        do {
            _ = try UpdateInstaller.prepare(release("/held.dmg", size: Int64(image.count)), destination: app, running: version("1.0"), stop: stop) { step in
                if case .downloading(let fraction) = step, fraction > 0 { reached.signal() }
            }
        } catch {
            stopped = error is Stopped
        }
        finished.signal()
    }
    let began = reached.wait(timeout: .now() + 10) == .success
    stop.set()
    let ended = finished.wait(timeout: .now() + 10) == .success
    server.resume.signal()
    check(began && ended && stopped, "a download stopped part of the way ends at once, as stopped and not as failed")
    check(left().isEmpty, "none of these left a download behind\(left().isEmpty ? "" : " (\(left()))")")
}

// MARK: - The daily look

private func checkLooking(_ home: URL) {
    section("Updates: the daily look")
    let newer = home.appendingPathComponent("newer.json")
    let same = home.appendingPathComponent("same.json")
    try? canned(tag: "v99.0").write(to: newer)
    try? canned(tag: "v\(AppVersion.running)").write(to: same)

    // The rules of a trial run, and of what is written down.
    check(UpdateStore.usual(feed: nil, demo: nil, trial: true).read("x") == nil, "a store reads nothing where nothing was kept")
    for (what, store) in [("a trial run", UpdateStore.usual(feed: nil, demo: nil, trial: true)), ("a run on a made-up feed", UpdateStore.usual(feed: newer, demo: nil, trial: false)), ("a made-up state", UpdateStore.usual(feed: nil, demo: "available", trial: false))] {
        let key = "dotbeltUpdateCheck-\(UUID().uuidString)"
        store.write(key, "kept")
        check(store.read(key) as? String == "kept" && UserDefaults.standard.object(forKey: key) == nil, "\(what) remembers while it runs and writes nothing down")
    }
    let trial = UpdateModel(store: .passing(), demo: nil)
    trial.offline = true
    trial.firstLook = 0.05
    var trialShown: [Bool] = []
    trial.present = { trialShown.append($0) }
    trial.start()
    pause(0.4)
    check(trial.phase == .idle && trialShown.isEmpty && trial.checkedAt == nil, "a trial run does not look by itself")
    trial.lookQuietly()
    pause(0.2)
    check(trial.phase == .idle && trial.checkedAt == nil, "nor when the app would have looked quietly")
    trial.check()
    check(trialShown == [false] && failure(trial).contains("trial run") && !trial.waiting && !trial.busy && trial.release == nil,
          "asked by hand in a trial run, it says that a trial run does not ask GitHub, and asks nothing")
    trial.stopLooking()

    // What is remembered.
    let store = UpdateStore.passing()
    let moment = Date(timeIntervalSince1970: 1_800_000_000)
    store.write("updateCheckedAt", moment)
    store.write("updateDaily", false)
    let again = UpdateModel(store: store, demo: nil)
    check(again.checkedAt == moment && !again.daily, "when it last looked, and that looking is switched off, are remembered")
    again.daily = true
    check(store.read("updateDaily") as? Bool == true, "switching it on again is written down at once")
    check(UpdateModel(store: .passing(), demo: nil).daily, "looking once a day is on until somebody switches it off")

    // A newer release, found by the look nobody asked for.
    let kept = UpdateStore.passing()
    let model = newModel(newer, store: kept)
    var shown: [Bool] = []
    model.present = { shown.append($0) }
    let began = Date()
    model.start()
    check(model.phase == .idle, "nothing is asked the moment the app starts")
    settle(4) { model.phase == .available }
    check(model.phase == .available && model.release?.version == "99.0" && shown == [true], "the daily look finds a newer release by itself and brings the card up quietly (\(Int(Date().timeIntervalSince(began) * 1000)) ms after the start)")
    check(model.checkedAt.map { Date().timeIntervalSince($0) < 10 } ?? false && kept.read("updateCheckedAt") as? Date == model.checkedAt, "it notes when it looked")
    check(model.waiting && !model.busy && !model.holding && model.found().hasPrefix("\(Look.name) 99.0 is out."), "and Settings says which version is out")
    model.press(.skip)
    model.lookQuietly()
    pause(0.3)
    check(shown == [true] && model.phase == .available && kept.read("updateSkipped") as? String == "99.0", "a skipped version is not brought up again by a look nobody asked for")
    let later = UpdateModel(store: kept, demo: nil)
    later.source = newer
    later.offline = false
    var laterShown: [Bool] = []
    later.present = { laterShown.append($0) }
    later.lookQuietly()
    settle(3) { later.phase == .available }
    check(later.phase == .available && laterShown.isEmpty, "nor after the app has been opened again")
    model.check()
    settle(3) { shown.count >= 3 }
    check(shown == [true, false, false] && model.phase == .available, "asking by hand still finds it")
    model.stopLooking()

    // The newest is the one that is running.
    let level = newModel(same)
    var levelShown: [Bool] = []
    level.present = { levelShown.append($0) }
    level.lookQuietly()
    settle(3) { level.phase == .current }
    check(level.phase == .current && levelShown.isEmpty && !level.waiting && level.release == nil, "a release of the version that is running is nothing to offer, and nothing comes up")
    check(level.found() == "\(Look.name) \(AppVersion.running) is the newest version. Looked just now.", "Settings says it is the newest version, and when it looked (\(level.found()))")
    let older = home.appendingPathComponent("older.json")
    try? canned(tag: "v0.0.1").write(to: older)
    let behind = newModel(older)
    behind.running = version("1.0")
    behind.lookQuietly()
    settle(3) { behind.phase == .current }
    check(behind.phase == .current && behind.release == nil, "neither is a release older than the one running")

    // A look that fails.
    let broken = newModel(home.appendingPathComponent("missing.json"))
    var brokenShown: [Bool] = []
    broken.present = { brokenShown.append($0) }
    broken.lookQuietly()
    pause(0.3)
    check(broken.phase == .idle && brokenShown.isEmpty && broken.checkedAt == nil, "a look nobody asked for that fails says nothing, and is not counted as a look")
    broken.check()
    settle(3) { !failure(broken).isEmpty }
    check(broken.phase == .failed(UpdateError.unreachable.localizedDescription) && brokenShown == [false] && broken.found() == "GitHub could not be reached.", "the same failure by hand is said plainly, on the card and in Settings")
    let known = newModel(newer)
    known.lookQuietly()
    settle(3) { known.phase == .available }
    known.source = home.appendingPathComponent("missing.json")
    known.check()
    pause(0.4)
    check(known.phase == .available && known.release?.version == "99.0", "with a newer version already known, a look that fails leaves it on offer")

    // Switched off.
    let off = newModel(newer)
    off.daily = false
    var offShown: [Bool] = []
    off.present = { offShown.append($0) }
    off.start()
    pause(0.6)
    check(off.phase == .idle && offShown.isEmpty && off.checkedAt == nil, "with the setting off, nothing is looked for")
    check(off.found() == "\(Look.name) only looks when you press Check Now.", "and Settings says so")
    off.check()
    settle(3) { off.phase == .available }
    check(off.phase == .available && offShown == [false, false], "asking by hand works all the same")
    off.stopLooking()

    // Looked lately: not again until a day has gone by.
    let recent = UpdateStore.passing()
    recent.write("updateCheckedAt", Date().addingTimeInterval(-3600))
    let rested = newModel(newer, store: recent)
    rested.start()
    pause(0.6)
    check(rested.phase == .idle && rested.found() == "This is \(Look.name) \(AppVersion.running). Looked an hour ago.", "having looked an hour ago, it does not look again at the next start")
    rested.stopLooking()
    let stale = UpdateStore.passing()
    stale.write("updateCheckedAt", Date().addingTimeInterval(-90_000))
    let due = newModel(newer, store: stale)
    due.start()
    settle(3) { due.phase == .available }
    check(due.phase == .available, "having last looked more than a day ago, it does")
    due.stopLooking()

    // How long ago, in words.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let spoken: [(Double, String)] = [(5.0, "just now"), (60, "a minute ago"), (200, "3 minutes ago"), (2400, "40 minutes ago"), (3600, "an hour ago"), (3 * 3600, "3 hours ago"), (23 * 3600, "23 hours ago"), (30 * 3600, "yesterday"), (3 * 86_400 + 5, "3 days ago")]
    let wrong = spoken.filter { UpdateModel.ago(now.addingTimeInterval(-$0.0), now: now) != $0.1 }.map { "\($0.0): \(UpdateModel.ago(now.addingTimeInterval(-$0.0), now: now))" }
    check(wrong.isEmpty, "how long ago it looked is said in a few plain words\(wrong.isEmpty ? "" : " (\(wrong))")")
    check(newModel(nil).found() == "Once a day, \(Look.name) asks GitHub which version is the newest.", "before the first look, Settings says what the look is")
}

// MARK: - The card

private func checkCard(_ home: URL) {
    section("Updates: what the card says")
    typealias Button = UpdateFace.Button
    let mine = AppVersion.running.description
    func demo(_ state: String) -> UpdateFace { UpdateModel(store: .passing(), demo: state).face }

    let available = demo("available")
    check(available.title == "\(Look.name) 9.9 is out" && available.sub == "You have \(mine) · 13.2 MB", "a newer release is named, with the version that is running and the size of the download (\(available.sub))")
    check(available.buttons == [.install, .later, .skip] && available.main == .install && available.aside == .skip, "it offers Install and Relaunch, Later and Skip This Version")
    check(Button.install.rawValue == "Install and Relaunch" && Button.skip.rawValue == "Skip This Version" && Button.later.rawValue == "Later", "in those words")
    check(available.notes.contains("## New") && available.bar == nil && available.message.isEmpty && !available.failed, "and shows what is new, with no bar and nothing wrong")
    let downloading = demo("downloading")
    check(downloading.title == "Downloading \(Look.name) 9.9" && downloading.bar == 0.43 && downloading.percent == "43%" && downloading.buttons == [.cancel] && !downloading.notes.isEmpty, "while it downloads there is a bar, how far along it is, and Cancel")
    let checking = demo("checking")
    check(checking.title == "Checking \(Look.name) 9.9" && checking.bar == 1 && checking.percent == "100%" && checking.buttons == [.cancel] && checking.sub.contains("signed by its developer") && checking.sub.contains("Apple"),
          "while the download is checked it says what is being made sure of")
    let ready = demo("ready")
    check(ready.title == "\(Look.name) 9.9 is ready" && ready.sub == "Compress Video is still working." && ready.message.contains("quit") && ready.buttons == [.restart, .later] && !ready.failed,
          "a checked copy that waits says what is in the way, when it goes in, and offers Restart Now")
    let restarting = demo("restarting")
    check(restarting.title == "Restarting" && restarting.sub == "\(Look.name) 9.9 is in place." && restarting.buttons.isEmpty, "while it restarts there is nothing to press")
    let failed = demo("failed")
    check(failed.title == "\(Look.name) 9.9 was not installed" && failed.failed && failed.message == UpdateError.signature.localizedDescription && failed.buttons == [.again, .close, .page],
          "a download that is refused says so in a plain sentence with the reason, and offers to try again or to open the release's page")
    let byHand = demo("byhand")
    check(byHand.title == "\(Look.name) 9.9 is downloaded" && byHand.sub.contains("cannot replace itself") && byHand.message.contains("Applications") && byHand.buttons == [.openImage, .close],
          "a copy that cannot replace itself offers the checked disk image")
    let newest = demo("newest")
    check(newest.title == "\(Look.name) is up to date" && newest.sub == "\(Look.name) \(mine) is the newest version." && newest.buttons == [.done] && newest.notes.isEmpty, "with nothing newer it says the app is up to date")
    let looking = demo("looking")
    check(looking.title == "Looking for a new version…" && looking.buttons == [.close] && looking.notes.isEmpty, "while it asks, the card says it is looking")
    let unreachable = demo("unreachable")
    check(unreachable.title == "Could not look for a new version" && unreachable.failed && unreachable.message == "GitHub could not be reached." && unreachable.buttons == [.again, .close],
          "when GitHub cannot be reached it says so and offers to try again")
    let errors: [UpdateError] = [.unreachable, .busy, .unreadable, .download, .tooBig, .image, .noApp, .signature, .notNewer("1.0")]
    let sentences = errors.compactMap(\.errorDescription)
    check(sentences.count == errors.count && Set(sentences).count == errors.count && sentences.allSatisfy { $0.hasSuffix(".") && !$0.contains("Error") && !$0.contains("nil") },
          "every way it can fail has a sentence of its own")
    let symbols = Set([available, downloading, ready, failed, newest, looking].map(\.symbol))
    check(symbols.allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }, "the symbols drawn beside the words exist (\(symbols.sorted().joined(separator: ", ")))")
    let long = UpdateModel(store: .passing(), demo: "long")
    check(UpdateNotes.blocks(long.release?.notes ?? "").count > 12, "the long made-up release has enough in it to need folding")

    // A made-up state can be looked at and nothing else.
    let fixed = UpdateModel(store: .passing(), demo: "available")
    var asked: [Bool] = []
    fixed.present = { asked.append($0) }
    fixed.press(.install)
    fixed.start()
    fixed.lookQuietly()
    pause(0.3)
    check(fixed.phase == .available && asked.isEmpty, "in a made-up state nothing is asked and nothing can be installed")
    fixed.check()
    pause(0.2)
    check(fixed.phase == .available && asked == [false], "and Check for Updates only shows it")
    check(fixed.found() == "\(Look.name) 9.9 is out. Looked a minute ago.", "Settings says what the made-up look found, and when (\(fixed.found()))")
    check(UpdateModel(store: .passing(), demo: "newest").found() == "\(Look.name) \(mine) is the newest version. Looked a minute ago.", "and the same for the newest version")

    // Buttons a card does not show do nothing.
    let quiet = newModel(home.appendingPathComponent("same.json"))
    quiet.press(.install)
    quiet.press(.restart)
    quiet.press(.skip)
    check(quiet.phase == .idle, "a button the card is not showing does nothing")
}

// MARK: - A made-up app

/// An app put together in the scratch folder: this program as its program, the two libraries in its Frameworks
/// folder as they are in the real one, and signed by nobody, the way Xcode signs a build from the sources.
private func makeApp(_ app: URL, version: String, libraries: [URL], identifier: String = UpdateInstaller.identifier) -> Bool {
    let fm = FileManager.default
    try? fm.removeItem(at: app)
    let contents = app.appendingPathComponent("Contents")
    let name = app.deletingPathExtension().lastPathComponent
    do {
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath(), to: contents.appendingPathComponent("MacOS/\(name)"))
        try Data("Made up for the checks.\n".utf8).write(to: contents.appendingPathComponent("Resources/Credits.txt"))
        let info: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": name, "CFBundleName": name, "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version, "CFBundleVersion": "1", "CFBundleInfoDictionaryVersion": "6.0",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        if !libraries.isEmpty {
            try fm.createDirectory(at: contents.appendingPathComponent("Frameworks"), withIntermediateDirectories: true)
            for library in libraries {
                let place = contents.appendingPathComponent("Frameworks/\(library.lastPathComponent)")
                try fm.copyItem(at: library, to: place)
                guard tool("/usr/bin/codesign", ["--force", "--sign", "-", place.path]) == 0 else { return false }
            }
        }
    } catch {
        return false
    }
    return tool("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) == 0
}

/// The name of the disk in every image made here: one no real disk has, so that it is plain whether one of them
/// was ever opened where disks usually are.
private let volume = "\(Look.name) check \(ProcessInfo.processInfo.processIdentifier)"
private var openedInTheOpen = false

/// A disk image holding what is in `folder`, made the way the real one is: an empty image, opened, filled and
/// squeezed. It is only ever opened inside the scratch folder, out of sight.
private func makeImage(_ image: URL, of folder: URL, in work: URL) -> Bool {
    let fm = FileManager.default
    let blank = work.appendingPathComponent("blank-\(UUID().uuidString).dmg")
    let mount = work.appendingPathComponent("making-\(UUID().uuidString)", isDirectory: true)
    defer {
        try? fm.removeItem(at: blank)
        try? fm.removeItem(at: mount)
    }
    let megabytes = max(Int(folder.bytes / 1_000_000) + 12, 16)
    guard tool("/usr/bin/hdiutil", ["create", "-size", "\(megabytes)m", "-fs", "HFS+", "-volname", volume, "-type", "UDIF", "-layout", "NONE", "-ov", "-quiet", blank.path]) == 0 else { return false }
    try? fm.createDirectory(at: mount, withIntermediateDirectories: true)
    guard tool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, blank.path]) == 0 else { return false }
    if fm.fileExists(atPath: "/Volumes/\(volume)") { openedInTheOpen = true }
    var copied = true
    for item in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
        if (try? fm.copyItem(at: item, to: mount.appendingPathComponent(item.lastPathComponent))) == nil { copied = false }
    }
    guard UpdateInstaller.detach(mount), copied else { return false }
    try? fm.removeItem(at: image)
    return tool("/usr/bin/hdiutil", ["convert", blank.path, "-format", "UDZO", "-o", image.path, "-quiet"]) == 0 && fm.fileExists(atPath: image.path)
}

private func program(_ app: URL) -> Data {
    (try? Data(contentsOf: app.appendingPathComponent("Contents/MacOS/\(Look.name)"))) ?? Data()
}

private func shortVersion(_ app: URL) -> String {
    (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String) ?? "?"
}

/// A rule for the checks alone: Dotbelt by its identifier, whoever signed it. It is the real rule with the
/// developer and Apple left out, so it still asks macOS to check every file and every library in the copy.
private let standIn = "identifier \"\(UpdateInstaller.identifier)\""

// MARK: - The signature rule

private func checkSignatures(_ home: URL, _ libraries: [URL]) {
    section("Updates: the signature rule")
    let fm = FileManager.default
    check(UpdateInstaller.identifier == "com.ysr.dotbelt" && UpdateInstaller.team == "9RCV543M32", "the rule is for \(UpdateInstaller.identifier), signed by team \(UpdateInstaller.team)")
    check(UpdateInstaller.requirement.contains("identifier \"com.ysr.dotbelt\"") && UpdateInstaller.requirement.contains("subject.OU] = \"9RCV543M32\"")
        && UpdateInstaller.requirement.hasPrefix("anchor apple generic") && UpdateInstaller.requirement.contains("certificate leaf[field.1.2.840.113635.100.6.1.13] exists")
        && UpdateInstaller.requirement.hasSuffix("and notarized"), "it names the app, Apple's Developer ID, the developer's team and Apple's notarization")
    var parsed: SecRequirement?
    check(SecRequirementCreateWithString(UpdateInstaller.requirement as CFString, [], &parsed) == errSecSuccess && parsed != nil, "macOS reads the rule as a rule")
    check(!UpdateInstaller.satisfies(URL(fileURLWithPath: "/System/Applications/Calculator.app"), "this is not a rule"), "a rule macOS cannot read lets nothing through")
    check(UpdateInstaller.whyNotInPlace(URL(fileURLWithPath: "/System/Applications/Calculator.app")) != nil, "a folder that cannot be changed is noticed")
    check(UpdateInstaller.whyNotInPlace(URL(fileURLWithPath: "/private/var/folders/xx/T/AppTranslocation/1234/d/\(Look.name).app")) != nil, "so is a copy macOS runs from a temporary place")
    check(UpdateInstaller.whyNotInPlace(URL(fileURLWithPath: CommandLine.arguments[0])) != nil, "and a bare program that is no app")

    // Another developer's app must not pass for Dotbelt, whatever else is true of it.
    let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
    check(UpdateInstaller.satisfies(calculator, "anchor apple"), "macOS finds its own Calculator whole and signed, so the refusals below are the rule's doing")
    check(refusal { try UpdateInstaller.verify(calculator, newerThan: version("0")) } == .signature, "another app is refused")
    check(refusal { try UpdateInstaller.verify(calculator, newerThan: version("0"), rule: standIn) } == .signature, "and refused by its identifier alone")
    check(refusal { try UpdateInstaller.verify(home.appendingPathComponent("No Such.app"), newerThan: version("0")) } == .signature, "an app that is not there is refused")

    let copy = home.appendingPathComponent("Signed/\(Look.name).app")
    try? fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
    func fresh(_ version: String = "5.0") -> Bool { makeApp(copy, version: version, libraries: libraries) }
    guard fresh() else {
        check(false, "a made-up copy of the app could be put together and signed")
        return
    }
    check(UpdateInstaller.satisfies(copy, standIn), "a made-up copy, whole, passes macOS's check of its files")
    let adhoc = refusal { try UpdateInstaller.verify(copy, newerThan: version("0")) }
    check(adhoc == .signature, "a copy signed by nobody is refused by the real rule, though it is whole and calls itself \(UpdateInstaller.identifier)")
    check(refusal { try UpdateInstaller.verify(copy, newerThan: version("99")) } == .signature, "the signature is judged before the version")
    check((try? UpdateInstaller.verify(copy, newerThan: version("4.9"), rule: standIn))?.description == "5.0", "under the stand-in rule a newer copy passes, and its version is read")
    check(refusal { try UpdateInstaller.verify(copy, newerThan: version("5.0"), rule: standIn) } == .notNewer("5.0"), "a copy of the same version is not newer")
    check(refusal { try UpdateInstaller.verify(copy, newerThan: version("5.0.1"), rule: standIn) } == .notNewer("5.0") && refusal { try UpdateInstaller.verify(copy, newerThan: version("10")) } == .signature,
          "an older version is refused")
    check(fresh("soon") && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature, "a copy whose version is not a version is refused")

    check(fresh() && flipBit(in: copy.appendingPathComponent("Contents/MacOS/\(Look.name)")) && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature,
          "a copy with one bit of its program changed is refused")
    check(fresh() && flipBit(in: copy.appendingPathComponent("Contents/Info.plist")) && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature,
          "a copy with one bit of its Info.plist changed is refused")
    check(fresh() && flipBit(in: copy.appendingPathComponent("Contents/Resources/Credits.txt")) && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature,
          "a copy with one bit of a file beside the program changed is refused")
    let stowaway = copy.appendingPathComponent("Contents/MacOS/extra")
    check(fresh() && (try? Data("#!/bin/sh\n".utf8).write(to: stowaway)) != nil && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature,
          "a copy with a file added to it is refused")
    check(fresh() && (try? fm.removeItem(at: copy.appendingPathComponent("Contents/Resources/Credits.txt"))) != nil && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature,
          "a copy with a file taken out of it is refused")
    let other = home.appendingPathComponent("Signed/Other.app")
    check(makeApp(other, version: "5.0", libraries: [], identifier: "com.example.other") && fm.fileExists(atPath: other.path)
        && UpdateInstaller.satisfies(other, "identifier \"com.example.other\"") && refusal { try UpdateInstaller.verify(other, newerThan: version("0"), rule: standIn) } == .signature,
          "a whole app that calls itself something else is refused")

    guard libraries.count == 2 else { return }
    let lame = copy.appendingPathComponent("Contents/Frameworks/libmp3lame.dylib"), webp = copy.appendingPathComponent("Contents/Frameworks/libwebp.dylib")
    check(fresh() && fm.fileExists(atPath: lame.path) && fm.fileExists(atPath: webp.path) && UpdateInstaller.satisfies(copy, standIn), "the made-up copy carries the MP3 and WebP libraries, and passes with them")
    check(fresh() && flipBit(in: webp) && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature, "a copy with one bit of its WebP library changed is refused")
    check(fresh() && flipBit(in: lame) && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature, "a copy with one bit of its MP3 library changed is refused")
    check(fresh() && (try? fm.removeItem(at: lame)) != nil && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature, "a copy with a library taken out is refused")
    let swapped = fresh() && (try? fm.removeItem(at: webp)) != nil && (try? fm.copyItem(at: lame, to: webp)) != nil
    check(swapped && UpdateInstaller.satisfies(webp, "identifier \"libmp3lame\" or anchor apple or !anchor apple") && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature,
          "a copy with one library put in place of the other, itself whole and signed, is refused")
    let third = copy.appendingPathComponent("Contents/Frameworks/libextra.dylib")
    check(fresh() && (try? fm.copyItem(at: lame, to: third)) != nil && refusal { try UpdateInstaller.verify(copy, newerThan: version("0"), rule: standIn) } == .signature, "a copy with a third library slipped in is refused")
    try? fm.removeItem(at: copy.deletingLastPathComponent())
}

// MARK: - Whole installs

private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    func add(_ step: String) { lock.lock(); seen.append(step); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return seen }
}

/// What is in the folder downloads are checked in: nothing, when every one was cleared away.
private func leftBehind() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: UpdateInstaller.workRoot.path)) ?? []).filter { $0.hasPrefix("\(Look.name)-update-") || $0.hasPrefix("\(Look.name)-staged-") }
}

/// A made-up copy of the app in a folder of its own, as the installed one, marked so that it is plain
/// afterwards whether it is still the one there.
private func installedCopy(_ home: URL, _ name: String, libraries: [URL]) -> (app: URL, mark: URL)? {
    let app = home.appendingPathComponent("\(name)/\(Look.name).app")
    try? FileManager.default.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard makeApp(app, version: "1.0", libraries: libraries) else { return nil }
    let mark = app.appendingPathComponent("Contents/Resources/old-copy")
    try? Data("old".utf8).write(to: mark)
    return (app, mark)
}

private func librariesAreWhole(_ app: URL, like libraries: [URL]) -> Bool {
    libraries.allSatisfy { library in
        let inside = app.appendingPathComponent("Contents/Frameworks/\(library.lastPathComponent)")
        return FileManager.default.fileExists(atPath: inside.path) && UpdateInstaller.satisfies(inside, "anchor apple or !anchor apple")
    }
}

/// The version of the app inside the image the installs use: the made-up one, or what a given image holds.
private var imageVersion = "99.0"

private func checkInstalls(_ home: URL, _ libraries: [URL]) {
    section("Updates: whole installs, on made-up copies")
    let fm = FileManager.default
    let work = home.appendingPathComponent("Images", isDirectory: true)
    try? fm.createDirectory(at: work, withIntermediateDirectories: true)

    // The image: the one given, or one made here from a made-up copy at version 99.0.
    var imagePath = ProcessInfo.processInfo.environment["DOTBELT_UPDATE_TEST_IMAGE"]
    let given = imagePath != nil
    if !given {
        let source = work.appendingPathComponent("new", isDirectory: true)
        try? fm.createDirectory(at: source, withIntermediateDirectories: true)
        let image = work.appendingPathComponent("\(Look.name)-99.0.dmg")
        if makeApp(source.appendingPathComponent("\(Look.name).app"), version: "99.0", libraries: libraries), makeImage(image, of: source, in: work) {
            imagePath = image.path
            print("     the disk image for the installs below was made here, from a made-up copy signed by nobody")
        }
    } else {
        print("     the installs below use the image given: \(imagePath ?? "")")
    }
    guard let imagePath else {
        check(false, "a disk image of a made-up copy could be made")
        return
    }
    guard let (installed, mark) = installedCopy(home, "Applications", libraries: libraries) else {
        check(false, "the made-up installed copy could be put together")
        return
    }
    let folder = installed.deletingLastPathComponent()
    defer { chmod(folder.path, 0o755) }
    let oldProgram = program(installed)

    let size = ((try? fm.attributesOfItem(atPath: imagePath))?[.size] as? NSNumber)?.int64Value ?? 0
    let feedFile = home.appendingPathComponent("latest.json")
    try? canned(tag: "v99.0", asset: URL(fileURLWithPath: imagePath).absoluteString, name: "Dotbelt-99.0.dmg", size: "\(size)").write(to: feedFile)
    let read = try? UpdateFeed.latest(from: feedFile)
    check(read?.version == "99.0" && read?.image.isFileURL == true && read?.size == size && size > 0, "a made-up feed in a file is read, and may name an image in a file")
    guard let release = read, size > 0 else { return }

    // Images that are not what they should be.
    let junk = work.appendingPathComponent("junk.dmg")
    try? Data((0..<4096).map { _ in UInt8.random(in: 0...255) }).write(to: junk)
    check(refusal { _ = try UpdateInstaller.prepare(UpdateRelease(version: "99.0", notes: "", page: release.page, image: junk, size: 4096), destination: installed, running: version("0.1"), report: { _ in }) } == .image,
          "a file that is not a disk image is refused")
    let empty = work.appendingPathComponent("empty.dmg")
    try? Data().write(to: empty)
    check(refusal { _ = try UpdateInstaller.prepare(UpdateRelease(version: "99.0", notes: "", page: release.page, image: empty, size: nil), destination: installed, running: version("0.1"), report: { _ in }) } == .tooBig,
          "an empty file is refused before anything tries to open it")
    check(refusal { _ = try UpdateInstaller.prepare(UpdateRelease(version: "99.0", notes: "", page: release.page, image: work.appendingPathComponent("no-such.dmg"), size: nil), destination: installed, running: version("0.1"), report: { _ in }) } == .download,
          "an image that is not there is said not to have arrived")
    var wrongSize = release
    wrongSize.size = size + 1
    check(refusal { _ = try UpdateInstaller.prepare(wrongSize, destination: installed, running: version("0.1"), report: { _ in }) } == .tooBig, "an image that is not the size the feed gave is refused")
    if !given {
        let bare = work.appendingPathComponent("bare", isDirectory: true)
        try? fm.createDirectory(at: bare, withIntermediateDirectories: true)
        try? Data("Nothing here.\n".utf8).write(to: bare.appendingPathComponent("Read Me.txt"))
        let bareImage = work.appendingPathComponent("bare.dmg")
        check(makeImage(bareImage, of: bare, in: work) && refusal { _ = try UpdateInstaller.prepare(UpdateRelease(version: "99.0", notes: "", page: release.page, image: bareImage, size: nil), destination: installed, running: version("0.1"), rule: standIn, report: { _ in }) } == .noApp,
              "an image with no \(Look.name) at its top is refused")
        // A link at the top that only points at an app: what would be checked is not what is in the image.
        let linked = work.appendingPathComponent("linked", isDirectory: true)
        try? fm.createDirectory(at: linked.appendingPathComponent("Hidden"), withIntermediateDirectories: true)
        let hidden = makeApp(linked.appendingPathComponent("Hidden/\(Look.name).app"), version: "99.0", libraries: [])
        try? fm.createSymbolicLink(atPath: linked.appendingPathComponent("\(Look.name).app").path, withDestinationPath: "Hidden/\(Look.name).app")
        let linkedImage = work.appendingPathComponent("linked.dmg")
        check(hidden && makeImage(linkedImage, of: linked, in: work) && refusal { _ = try UpdateInstaller.prepare(UpdateRelease(version: "99.0", notes: "", page: release.page, image: linkedImage, size: nil), destination: installed, running: version("0.1"), rule: standIn, report: { _ in }) } == .noApp,
              "an image whose \(Look.name) is a link to something else is refused")
        // An image of an older version than the one installed.
        let old = work.appendingPathComponent("old", isDirectory: true)
        try? fm.createDirectory(at: old, withIntermediateDirectories: true)
        let oldImage = work.appendingPathComponent("old.dmg")
        check(makeApp(old.appendingPathComponent("\(Look.name).app"), version: "0.9", libraries: libraries) && makeImage(oldImage, of: old, in: work)
            && refusal { _ = try UpdateInstaller.prepare(UpdateRelease(version: "99.0", notes: "", page: release.page, image: oldImage, size: nil), destination: installed, running: version("1.0"), rule: standIn, report: { _ in }) } == .notNewer("0.9"),
              "an image that holds an older version than the one installed is refused, whatever the feed called it")
        // The image opened by the other program of macOS that opens images.
        let mount = work.appendingPathComponent("other-opener", isDirectory: true)
        let opened = UpdateInstaller.attach(URL(fileURLWithPath: imagePath), at: mount, with: [.diskutil])
        let there = opened && fm.fileExists(atPath: mount.appendingPathComponent("\(Look.name).app/Contents/Info.plist").path)
        let unwritable = opened && (try? Data("x".utf8).write(to: mount.appendingPathComponent("written"))) == nil
        if fm.fileExists(atPath: "/Volumes/\(volume)") { openedInTheOpen = true }
        let closed = opened && UpdateInstaller.detach(mount, with: [.diskutil]) && !fm.fileExists(atPath: mount.appendingPathComponent("\(Look.name).app").path)
        if opened {
            check(there && unwritable && closed, "macOS's newer way of opening an image opens it too, read-only, and closes it")
        } else {
            print("     this macOS has no \"diskutil image attach\": only hdiutil was tried")
        }
        try? fm.removeItem(at: mount)
    }
    check(fm.fileExists(atPath: mark.path) && program(installed) == oldProgram && leftBehind().isEmpty, "after all those refusals the installed copy is as it was, and nothing is left of the downloads")

    // The real rule first. An image Apple has notarized goes on from here under it.
    var rule = UpdateInstaller.requirement
    var first: UpdateInstaller.Prepared?
    var firstError: UpdateError?
    do { first = try UpdateInstaller.prepare(release, destination: installed, running: version("0.1"), report: { _ in }) } catch { firstError = error as? UpdateError }
    if case .staged(_, let staging)? = first {
        print("     the image is a release: the installs below run under the real rule")
        try? fm.removeItem(at: staging)
    } else {
        check(firstError == .signature, "an image Apple has not notarized is refused under the real rule (\(firstError.map { "\($0)" } ?? "no error"))")
        check(fm.fileExists(atPath: mark.path) && program(installed) == oldProgram, "and the installed copy is left as it was")
        check(leftBehind().isEmpty, "and nothing of the download is left behind")
        print("     the steps after the check are tried under the stand-in rule")
        rule = standIn
    }

    // An old release must not be put back over a newer copy.
    var notNewer = false
    do { _ = try UpdateInstaller.prepare(release, destination: installed, running: version("99.0"), rule: rule, report: { _ in }) } catch { if case .notNewer = error as? UpdateError { notNewer = true } }
    check(notNewer && fm.fileExists(atPath: mark.path), "a version that is not newer than the one running is refused, and the copy is left as it was")

    // A folder the app may not change: the checked image is kept for the person to open.
    chmod(folder.path, 0o555)
    if case .byHand(let image, let why)? = try? UpdateInstaller.prepare(release, destination: installed, running: version("0.1"), rule: rule, report: { _ in }) {
        check(fm.fileExists(atPath: image.path) && fm.fileExists(atPath: mark.path), "where it cannot replace itself, the checked image is kept for the person to open (\(why))")
        try? fm.removeItem(at: image.deletingLastPathComponent())
    } else {
        check(false, "where it cannot replace itself, the checked image is kept")
    }
    chmod(folder.path, 0o755)

    // The whole way.
    let steps = Steps()
    do {
        let prepared = try UpdateInstaller.prepare(release, destination: installed, running: version("0.1"), rule: rule) { step in
            if case .checking = step { steps.add("checking") }
        }
        guard case .staged(let staged, let staging) = prepared else {
            check(false, "the image is checked and a copy made ready")
            return
        }
        check(fm.fileExists(atPath: staged.path) && steps.all == ["checking"] && staged.lastPathComponent == installed.lastPathComponent, "the image is checked and a copy made ready beside the installed one")
        check(staged.path.hasPrefix(home.path + "/") && fm.fileExists(atPath: mark.path), "the copy waits inside the scratch folder, and the installed one is not yet touched")
        check(said("/usr/bin/hdiutil", ["info"]).contains(home.path) == false, "the image is closed again by then")
        let newVersion = shortVersion(staged)
        imageVersion = newVersion
        let newProgram = program(staged)
        try UpdateInstaller.swap(staged: staged, work: staging, destination: installed)
        check(!fm.fileExists(atPath: mark.path) && program(installed) == newProgram && !newProgram.isEmpty && shortVersion(installed) == newVersion, "the new copy takes the old one's place (version \(newVersion))")
        check(!fm.fileExists(atPath: staging.path), "the old copy and the working folder are gone")
        check(UpdateInstaller.satisfies(installed, rule), "what was installed still passes the rule it was checked by")
        if !libraries.isEmpty || given {
            let names = ["libmp3lame.dylib", "libwebp.dylib"].map { URL(fileURLWithPath: $0) }
            check(librariesAreWhole(installed, like: names), "the MP3 and WebP libraries came over with it, in its Frameworks folder, whole")
        }
    } catch {
        check(false, "the install goes through (\(error))")
    }

    // The installed copy came out of the image: change one bit of it, in each place that holds code.
    var places = [("its program", "Contents/MacOS/\(Look.name)"), ("its Info.plist", "Contents/Info.plist")]
    if !libraries.isEmpty || given { places += [("its MP3 library", "Contents/Frameworks/libmp3lame.dylib"), ("its WebP library", "Contents/Frameworks/libwebp.dylib")] }
    for (what, path) in places {
        let copy = home.appendingPathComponent("changed.app")
        try? fm.removeItem(at: copy)
        try? fm.copyItem(at: installed, to: copy)
        let changed = flipBit(in: copy.appendingPathComponent(path))
        check(changed && refusal { try UpdateInstaller.verify(copy, newerThan: version("0.1"), rule: rule) } == .signature, "an installed copy with one bit of \(what) changed is refused")
        try? fm.removeItem(at: copy)
    }

    // The fallback of the swap, for a disk that cannot trade two folders in one step: the old copy is moved
    // aside, the new one moved in.
    if let (target, targetMark) = installedCopy(home, "Applications aside", libraries: libraries) {
        let staging = home.appendingPathComponent("Updates/aside-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let fresh = staging.appendingPathComponent(target.lastPathComponent)
        let made = makeApp(fresh, version: "2.0", libraries: libraries)
        // With nothing at the destination there is nothing to trade with, and nothing to move aside either.
        let nowhere = home.appendingPathComponent("Applications aside/Missing.app")
        var threw = false
        do { try UpdateInstaller.swap(staged: fresh, work: staging, destination: nowhere) } catch { threw = true }
        check(made && threw && fm.fileExists(atPath: fresh.path) && fm.fileExists(atPath: targetMark.path), "a swap that cannot be done says so, and leaves both copies where they were")
        do {
            try UpdateInstaller.swap(staged: fresh, work: staging, destination: target)
            check(shortVersion(target) == "2.0" && !fm.fileExists(atPath: targetMark.path) && !fm.fileExists(atPath: staging.path), "and one that can be done after it goes through")
        } catch {
            check(false, "the swap goes through (\(error))")
        }
    }

    throughTheModel(feedFile, home: home, libraries: libraries)
    waitingForWork(feedFile, home: home, rule: rule, libraries: libraries)
    overTheWire(imagePath, home: home, rule: rule, libraries: libraries)
    check(leftBehind().isEmpty, "no download, opened image or waiting copy is left behind\(leftBehind().isEmpty ? "" : " (\(leftBehind()))")")
    check(!said("/usr/bin/hdiutil", ["info"]).contains(home.path), "and no disk image is still open in the scratch folder")
    if !given { check(!openedInTheOpen && !fm.fileExists(atPath: "/Volumes/\(volume)"), "and none of the images made here was ever opened under /Volumes") }
}

/// The same install as a person would start it: a look by hand, the card following along, Install pressed. The
/// model is pointed at the scratch feed and a made-up copy, and told not to start anything when it is done. It
/// runs under the real rule, so an image Apple has not seen ends in a refusal.
private func throughTheModel(_ feedFile: URL, home: URL, libraries: [URL]) {
    let fm = FileManager.default
    guard let (installed, mark) = installedCopy(home, "Applications 2", libraries: libraries) else {
        check(false, "a second made-up copy could be put together")
        return
    }
    let before = program(installed)
    let model = newModel(feedFile)
    model.destination = installed
    model.running = version("0.1")
    var restarted: URL?
    model.restart = { restarted = $0 }
    var shown: [Bool] = []
    model.present = { shown.append($0) }
    var phases: [String] = []
    var titles: [String: String] = [:]
    var barShown = false
    let watching = model.objectWillChange.sink { _ in
        DispatchQueue.main.async {
            let now = word(model.phase)
            if phases.last != now { phases.append(now) }
            titles[now] = model.face.title
            if now == "downloading" || now == "verifying" { barShown = barShown || model.face.bar != nil }
        }
    }
    defer { watching.cancel() }
    model.check()
    settle(5) { model.phase == .available }
    pause(0.05)
    check(model.phase == .available && model.release?.version == "99.0" && shown == [false, false], "asked by hand, the model finds the release in the feed and shows it")
    check(model.face.buttons == [.install, .later, .skip] && model.face.notes == "Lighter.\n\n## Fixed\n\n- One thing.", "the card offers it, with what is new and without the Install part")
    model.press(.install)
    check(model.busy && model.face.bar == 0, "pressing Install starts the download at once")
    settle(90) { !model.busy || restarted != nil }
    pause(0.05)
    if let restarted {
        check(phases == ["checking", "available", "downloading", "verifying", "restarting"], "pressing Install goes through download, check and restart (\(phases.joined(separator: ", ")))")
        check(restarted == installed && !fm.fileExists(atPath: mark.path), "and the new copy is where the old one was, with nothing started")
        check(titles["restarting"] == "Restarting" && barShown, "the card shows the bar while it fetches and says when it restarts")
    } else {
        let why = failure(model)
        check(phases == ["checking", "available", "downloading", "verifying", "failed"], "pressing Install goes through download and check, and stops there (\(phases.joined(separator: ", ")))")
        check(why == UpdateError.signature.localizedDescription, "the card says why: \(why)")
        check(model.face.title == "\(Look.name) 99.0 was not installed" && model.face.message == why && model.face.failed && model.face.buttons == [.again, .close, .page] && barShown, "and offers to try again or to open the release's page")
        check(model.waiting && fm.fileExists(atPath: mark.path) && program(installed) == before, "the copy is left as it was and the release is still on offer")
        check(model.found() == "\(Look.name) 99.0 was not installed.", "Settings says it was not installed")
        var opened: [URL] = []
        model.open = { opened.append($0) }
        model.press(.page)
        check(opened.map(\.absoluteString) == ["https://github.com/ysrdevs/dotbelt/releases/tag/v1.1"], "Release Page opens the release's page")
        model.press(.again)
        check(model.busy, "Try Again fetches it again")
        settle(90) { !model.busy }
        check(failure(model) == why && fm.fileExists(atPath: mark.path), "and it is refused again, for the same reason")
    }
}

/// With something in the way of a restart, the checked copy waits: for the work to end, for Restart Now, or for
/// the next quit.
private func waitingForWork(_ feedFile: URL, home: URL, rule: String, libraries: [URL]) {
    let fm = FileManager.default
    for ending in ["restart", "work ends", "quit", "changed"] {
        guard let (installed, mark) = installedCopy(home, "Applications \(ending)", libraries: libraries) else {
            check(false, "a made-up copy could be put together")
            continue
        }
        let before = program(installed)
        let model = newModel(feedFile)
        model.destination = installed
        model.running = version("0.1")
        model.rule = rule
        var restarted: URL?
        model.restart = { restarted = $0 }
        var asked = 0
        var proceed: (() -> Void)?
        var inTheWay: String? = "Compress Video is still working."
        model.blocker = { inTheWay }
        model.settle = { asked += 1; proceed = $0 }
        model.check()
        settle(5) { model.phase == .available }
        model.press(.install)
        settle(90) { !model.busy && model.phase != .available }
        guard model.phase == .ready("Compress Video is still working.") else {
            check(false, "with a tool working, the checked copy waits (\(word(model.phase)) \(failure(model)))")
            continue
        }
        switch ending {
        case "restart":
            check(restarted == nil && fm.fileExists(atPath: mark.path) && program(installed) == before, "with a tool working, the checked copy waits and the old one stays where it is")
            check(model.face.title == "\(Look.name) 99.0 is ready" && model.face.sub == "Compress Video is still working." && model.face.buttons == [.restart, .later], "the card says it is ready, what is in the way, and offers Restart Now")
            check(model.found().hasPrefix("\(Look.name) 99.0 is ready."), "and Settings says it is ready")
            model.lookQuietly()
            model.install()
            model.check()
            pause(0.4)
            check(model.phase == .ready("Compress Video is still working.") && restarted == nil, "nothing is fetched a second time while it waits, and waiting does not put it in")
            inTheWay = "The screen is being recorded."
            settle(2) { model.phase == .ready("The screen is being recorded.") }
            check(model.phase == .ready("The screen is being recorded.") && restarted == nil, "when something else comes to be in the way, the card says that instead")
            model.press(.restart)
            check(asked == 1 && restarted == nil && fm.fileExists(atPath: mark.path), "Restart Now first ends what is in the way, as quitting would")
            proceed?()
            settle(5) { restarted != nil }
            check(restarted == installed && !fm.fileExists(atPath: mark.path) && model.phase == .restarting && shortVersion(installed) == imageVersion && UpdateInstaller.satisfies(installed, rule),
                  "and then the new copy goes in and the app is started again")
            pause(0.3)
            check(asked == 1 && leftBehind().isEmpty, "once, and with nothing left waiting")
        case "work ends":
            pause(0.4)
            check(restarted == nil && fm.fileExists(atPath: mark.path), "while the tool works on, the copy keeps waiting")
            inTheWay = nil
            settle(5) { restarted != nil }
            check(restarted == installed && !fm.fileExists(atPath: mark.path) && model.phase == .restarting && asked == 0 && shortVersion(installed) == imageVersion,
                  "when the work ends the new copy goes in by itself and the app is started again, with no question asked")
            check(librariesAreWhole(installed, like: libraries), "with its libraries")
        case "quit":
            model.finishOnQuit()
            check(restarted == nil && !fm.fileExists(atPath: mark.path) && UpdateInstaller.satisfies(installed, rule) && shortVersion(installed) == imageVersion, "quitting with a checked copy waiting puts it in place, with nothing started")
            model.finishOnQuit()
            inTheWay = nil
            pause(0.4)
            check(UpdateInstaller.satisfies(installed, rule) && restarted == nil && leftBehind().isEmpty, "and a second quit, or the work ending after it, changes nothing")
        default:
            // The copy that waits is changed behind the app's back: it must not go in.
            let waiting = (try? fm.contentsOfDirectory(at: UpdateInstaller.workRoot, includingPropertiesForKeys: nil))?.first { $0.lastPathComponent.hasPrefix("\(Look.name)-staged-") }
            let changed = waiting.map { flipBit(in: $0.appendingPathComponent("\(Look.name).app/Contents/MacOS/\(Look.name)")) } ?? false
            inTheWay = nil
            settle(5) { !failure(model).isEmpty || restarted != nil }
            check(changed && restarted == nil && failure(model) == UpdateError.signature.localizedDescription && fm.fileExists(atPath: mark.path) && program(installed) == before,
                  "a waiting copy that was changed while it waited is checked again, refused, and the old copy stays")
            check(leftBehind().isEmpty, "and the changed copy is thrown away")
        }
    }

    // Cancel, while the download is being checked.
    guard let (installed, mark) = installedCopy(home, "Applications cancel", libraries: libraries) else { return }
    let model = newModel(feedFile)
    model.destination = installed
    model.running = version("0.1")
    model.rule = rule
    var restarted: URL?
    model.restart = { restarted = $0 }
    model.check()
    settle(5) { model.phase == .available }
    model.press(.install)
    model.press(.cancel)
    settle(90) { !model.busy }
    pause(0.1)
    check(model.phase == .available && restarted == nil && fm.fileExists(atPath: mark.path) && leftBehind().isEmpty, "Cancel stops an install: the release is on offer again, the old copy stays, and nothing is left behind")
}

/// The whole way once more, with the feed and the image fetched from this program on 127.0.0.1: the question,
/// the download and its progress, the check, the swap.
private func overTheWire(_ imagePath: String, home: URL, rule: String, libraries: [URL]) {
    let fm = FileManager.default
    guard let server = Loopback(), let image = try? Data(contentsOf: URL(fileURLWithPath: imagePath)), let (installed, mark) = installedCopy(home, "Applications wire", libraries: libraries) else {
        check(false, "the image could be served from this program")
        return
    }
    defer { server.stop() }
    server.reply = { path in
        switch path {
        case "/latest": return .init(body: canned(tag: "v99.0", asset: server.url("/Dotbelt-99.0.dmg").absoluteString, name: "Dotbelt-99.0.dmg", size: "\(image.count)"))
        case "/Dotbelt-99.0.dmg": return .init(body: image)
        default: return .init(status: 404)
        }
    }
    let model = newModel(server.url("/latest"))
    model.destination = installed
    model.running = version("0.1")
    model.rule = rule
    var restarted: URL?
    model.restart = { restarted = $0 }
    var furthest = 0.0
    let watching = model.objectWillChange.sink { _ in
        DispatchQueue.main.async { if case .downloading(let fraction) = model.phase { furthest = max(furthest, fraction) } }
    }
    defer { watching.cancel() }
    model.check()
    settle(10) { model.phase == .available }
    check(model.phase == .available && model.release?.size == Int64(image.count), "asked over the wire, the model finds the release")
    model.press(.install)
    settle(120) { restarted != nil || !model.busy }
    check(restarted == installed && !fm.fileExists(atPath: mark.path) && shortVersion(installed) == imageVersion && UpdateInstaller.satisfies(installed, rule),
          "downloaded over the wire, checked and put in place: the whole way (\(Bytes.text(Int64(image.count))), \(word(model.phase)) \(failure(model)))")
    check(furthest > 0, "with the download's progress shown on the way (as far as \(Int(furthest * 100))%)")
    check(server.requests.count == 2 && server.requests.allSatisfy { $0.contains("User-Agent: \(Look.name)/\(AppVersion.running)\r\n") }, "in two requests: the question and the download")
}
