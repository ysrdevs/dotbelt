import Foundation
import ImageIO
import UniformTypeIdentifiers

func checkScreens() {
    section("Tools with their own screens")
    for group in ToolGroup.allCases { checkShelf(ScreensShelf.tools.filter { $0.info.group == group }, group) }

    // QR Code
    do {
        let link = "https://example.com/a?b=c&d=é"
        let image = QRCode.image(link, correction: "Q")
        let file = Fixture.folder.appendingPathComponent("qr.png")
        if let image, let target = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(target, image, nil)
            CGImageDestinationFinalize(target)
        }
        check((try? QRCode.read(file)) == [link], "a QR code made for a link reads back as the same link")
        let small = QRCode.squares("A", correction: "L"), large = QRCode.squares(String(repeating: "A", count: 300), correction: "H")
        check(small?.side == 21 && (large?.side ?? 0) > 60, "a short text makes the smallest code (21 squares) and a long one a bigger code")
        check(QRCode.squares("") == nil && QRCode.squares(String(repeating: "x", count: 8000)) == nil, "empty text and text too long to fit make no code")
        let wifi = QRCode.wifi(name: "Cafe; Net", password: "pa:ss")
        check(wifi == #"WIFI:T:WPA;S:Cafe\; Net;P:pa\:ss;;"#, "the Wi-Fi text escapes the marks that have a meaning")
        check((try? QRCode.read(Fixture.photo("no-code.jpg", width: 400, height: 300))) == [], "a picture with no code reads as nothing")
    }

    // Colour Picker
    do {
        let blue = Shade(hex: "#4C8FE8")!
        check(blue.hex == "#4C8FE8" && blue.rgb == "rgb(76, 143, 232)" && blue.hsl == "hsl(214, 77%, 60%)", "a colour is written correctly as HEX, RGB and HSL")
        check(Shade(hex: "fff")?.hex == "#FFFFFF" && Shade(hex: "#12345") == nil && Shade(hex: "zzzzzz") == nil, "short hex is read and bad hex refused")
        check(Shade(red: 1, green: 0, blue: 0).hsl == "hsl(0, 100%, 50%)" && Shade(red: 0.5, green: 0.5, blue: 0.5).hsl == "hsl(0, 0%, 50%)" && Shade(red: 1, green: 0, blue: 1).hsl == "hsl(300, 100%, 50%)", "red, grey and magenta have the right HSL")
        check(Shade(red: 1, green: 1, blue: 0.8).isLight && !blue.isLight, "it knows a light colour from a dark one")
    }

    // Keep Awake
    do {
        func asked() -> Bool {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["-g", "assertions"]
            process.standardOutput = pipe
            try? process.run()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return text.contains(Awake.reason)
        }
        let awake = Awake()
        check(!asked(), "nothing is keeping the Mac awake to begin with")
        check(awake.start(minutes: 90, screen: true) && asked() && awake.on, "Keep Awake asks macOS to stay awake")
        check(awake.remaining(at: Date()) == "1:30:00", "it counts down from an hour and a half")
        awake.stop()
        check(!asked() && !awake.on && awake.remaining() == nil, "stopping it withdraws the request")
    }

    // Speed Test (what the test prints is read; the test itself is not run here)
    do {
        let printed = #"{"base_rtt":14.5,"dl_throughput":412345678,"ul_throughput":38400000,"responsiveness":1234.6,"other":1}"#
        let reading = try? SpeedTest.read(Data(printed.utf8))
        check(reading == SpeedTest.Reading(down: 412.345678, up: 38.4, responsiveness: 1235, delay: 14.5), "the speed test's answer is read correctly")
        check((try? SpeedTest.read(Data("{}".utf8))) == nil, "an unfinished test is a plain failure")
        check(SpeedTest.short(412.3) == "412" && SpeedTest.short(38.44) == "38.4" && SpeedTest.short(0.823) == "0.82", "speeds are written short")
    }

    // Batch Rename
    do {
        let folder = scratch.appendingPathComponent("rename", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func make(_ names: [String]) -> [URL] {
            names.map { name in
                let url = folder.appendingPathComponent(name)
                try? name.write(to: url, atomically: true, encoding: .utf8)
                return url
            }
        }
        func here() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        let files = make(["IMG_1.jpg", "IMG_2.jpg", "notes"])
        var rule = RenameRule(kind: .replace, find: "img_", with: "Lisbon ", ignoreCase: true)
        check(Renamer.names(for: files, rule: rule) == ["Lisbon 1.jpg", "Lisbon 2.jpg", "notes"], "find and replace changes names and leaves endings alone")
        rule = RenameRule(kind: .number, base: "Trip", start: 9, digits: 3)
        let numbered = Renamer.names(for: files, rule: rule)
        check(numbered == ["Trip 009.jpg", "Trip 010.jpg", "Trip 011"], "numbering pads the numbers and keeps the order")
        check(Renamer.names(for: files, rule: RenameRule(kind: .add, text: "x-")) == ["x-IMG_1.jpg", "x-IMG_2.jpg", "x-notes"] && Renamer.names(for: files, rule: RenameRule(kind: .capitals, capitals: "lower"))[0] == "img_1.jpg", "adding text and changing capitals work")
        let clash = Renamer.problems(for: files, names: ["same.jpg", "same.jpg", "a/b"])
        check(clash.count == 3 && clash[2]?.contains("/") == true, "two files given one name, and a name with a slash, are caught")
        let moves = (try? Renamer.apply(files, names: numbered)) ?? []
        check(here() == ["Trip 009.jpg", "Trip 010.jpg", "Trip 011"] && moves.count == 3, "the files are renamed on disk")
        check((try? String(contentsOf: folder.appendingPathComponent("Trip 010.jpg"), encoding: .utf8)) == "IMG_2.jpg", "each file keeps its own contents")
        try? Renamer.undo(moves)
        check(here() == ["IMG_1.jpg", "IMG_2.jpg", "notes"], "undo gives every file its old name back")
        let swapped = (try? Renamer.apply([files[0], files[1]], names: ["IMG_2.jpg", "IMG_1.jpg"])) ?? []
        check(swapped.count == 2 && (try? String(contentsOf: files[0], encoding: .utf8)) == "IMG_2.jpg", "two files can swap names")
        let other = make(["taken.jpg"])
        check(Renamer.problems(for: [files[0]], names: ["taken.jpg"])[0] != nil && (try? Renamer.apply([files[0]], names: ["taken.jpg"])) == nil && FileManager.default.fileExists(atPath: other[0].path), "a name that is already taken is refused and nothing is overwritten")
    }

    // Find Duplicates
    do {
        let folder = scratch.appendingPathComponent("duplicates", isDirectory: true)
        let deep = folder.appendingPathComponent("deep/deeper", isDirectory: true)
        try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        func put(_ path: String, _ data: Data) -> URL {
            let url = folder.appendingPathComponent(path)
            try? data.write(to: url)
            return url
        }
        let big = Data((0..<300_000).map { UInt8($0 % 251) })
        var nearly = big
        nearly[299_999] ^= 1
        let first = put("a.bin", big), second = put("deep/deeper/a copy.bin", big)
        _ = put("b.bin", nearly)
        _ = put("small 1.txt", Data("hello".utf8)); _ = put("deep/small 2.txt", Data("hello".utf8)); _ = put("deep/other.txt", Data("world".utf8))
        _ = put("empty 1", Data()); _ = put("empty 2", Data()); _ = put(".hidden", big)
        try? FileManager.default.linkItem(at: first, to: folder.appendingPathComponent("a hard link.bin"))
        let matches = (try? Duplicates.find(in: [folder])) ?? []
        check(matches.count == 2, "two sets of copies are found among look-alikes (\(matches.count))")
        check(matches.first?.files == [first, second] && matches.first?.spare == 300_000, "the big pair comes first, the one nearest the top is the one to keep, and a hard link is not counted")
        check(matches.last?.files.map(\.lastPathComponent) == ["small 1.txt", "small 2.txt"], "files that differ only in the last byte, empty files and hidden files are not matched")
        check(((try? Duplicates.find(in: [folder, folder])) ?? []).count == 2, "giving the same folder twice changes nothing")
    }
}
