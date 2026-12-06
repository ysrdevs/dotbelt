import Foundation
import IOKit.pwr_mgt
import ImageIO
import UniformTypeIdentifiers

func checkScreens() {
    section("Tools with their own screens")
    for group in ToolGroup.allCases { checkShelf(ScreensShelf.tools.filter { $0.info.group == group }, group) }

    // Record Screen: only its words can be checked here. Recording itself needs a person to allow it.
    do {
        let zone = TimeZone(identifier: "America/Winnipeg")!
        let moment = Date(timeIntervalSince1970: 1_794_800_412)
        check(Recording.name(at: moment, in: zone) == "Recording 2026-11-15 22.40.12", "a recording is named after the moment it began")
        check([0, 7, 59.9, 60, 760, 3723].map(Recording.clock) == ["0:00", "0:07", "0:59", "1:00", "12:40", "1:02:03"] && Recording.clock(-5) == "0:00",
              "lengths read as a clock does: 0:07, 12:40, 1:02:03")
    }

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

    // Keep Awake. The Mac's own sleep settings are never touched: the checks make their own requests
    // to stay awake, read that macOS has them, and withdraw them.
    do {
        let awake = Awake()
        check(Awake.request(Awake.reason) == nil, "this program is keeping nothing awake to begin with")
        check(awake.start(minutes: 90, screen: true) && awake.on && awake.screen, "Keep Awake asks macOS to stay awake")
        let timed = Awake.request(Awake.reason)
        check(timed?.kind == "PreventUserIdleDisplaySleep" && timed?.seconds == 5400, "macOS has the request, for the screen as well, and is told its length too: \(timed.map { "\($0.kind), \(Int($0.seconds)) s" } ?? "none")")
        check(Awake.printed().contains(Awake.reason), "and pmset lists it by name")
        check(awake.remaining(at: Date()) == "1:30:00" && awake.headline() == "Awake · 1:30:00 left", "it counts down from an hour and a half")
        awake.stop()
        check(Awake.request(Awake.reason) == nil && !awake.on && awake.remaining() == nil && awake.headline() == "Sleeping as usual", "stopping it withdraws the request")

        check(awake.start(minutes: nil, screen: false) && Awake.request(Awake.reason).map { $0.kind == "PreventUserIdleSystemSleep" && $0.seconds == 0 } == true && awake.until == nil && awake.headline() == "Awake until you stop it", "until it is stopped, it asks with no end, and leaves the screen free to sleep")
        check(awake.start(seconds: 1.2, screen: true) && Awake.request(Awake.reason)?.seconds == 1.2 && awake.on, "starting again replaces the request before it")
        let began = Date()
        spin(3) { !awake.on }
        let took = Date().timeIntervalSince(began)
        check(!awake.on && took > 1 && took < 1.8 && Awake.request(Awake.reason) == nil && awake.ended == .time && awake.headline() == "Time is up · sleeping as usual", "a timed one ends by itself when it said it would (after \(String(format: "%.2f", took)) s of 1.2), and says so")

        // While an app runs: the app here is a program started for the purpose, and stopped by its own number.
        let guest = Process()
        guest.executableURL = URL(fileURLWithPath: "/bin/sleep")
        guest.arguments = ["120"]
        try? guest.run()
        let visitor = Awake.Guest(pid: guest.processIdentifier, name: "Kilnframe")
        check(Awake.runs(visitor.pid) && awake.start(while: visitor, screen: false) && awake.on && awake.guest == visitor && awake.ended == nil, "it can stay awake for as long as a chosen app is running")
        check(Awake.request(Awake.reason).map { $0.seconds == 0 && $0.kind == "PreventUserIdleSystemSleep" } == true && awake.headline() == "Awake while Kilnframe runs" && awake.remaining() == nil, "that request has no end of its own, and the display names the app")
        spin(0.4) { false }
        check(awake.on && Awake.request(Awake.reason) != nil, "it holds while the app runs")
        guest.terminate()
        let quit = Date()
        spin(3) { !awake.on }
        check(!awake.on && awake.guest == nil && Awake.request(Awake.reason) == nil && awake.ended == .quit("Kilnframe") && awake.headline() == "Kilnframe quit · sleeping as usual", "the moment the app quits the request is withdrawn (\(Int(Date().timeIntervalSince(quit) * 1000)) ms), and the display says why")
        guest.waitUntilExit()
        check(!Awake.runs(visitor.pid) && !awake.start(while: visitor, screen: true) && !awake.on && Awake.request(Awake.reason) == nil, "an app that has already gone is refused, and nothing is asked")
        check(!Awake.runs(0) && !Awake.runs(-1) && Awake.runs(getpid()), "a program is known to be running by its number")
        awake.stop()
        check(awake.ended == nil && awake.headline() == "Sleeping as usual", "stopping by hand clears the reason it last ended")

        let other = Awake(reason: "\(Look.name) Check")
        check(awake.start(minutes: 5, screen: true) && other.start(minutes: nil, screen: false) && Awake.request(Awake.reason)?.seconds == 300 && Awake.request(other.reason)?.seconds == 0, "two requests under different names stand side by side")
        other.stop()
        check(awake.on && Awake.request(Awake.reason) != nil && Awake.request(other.reason) == nil, "and stopping one leaves the other")
        awake.stop()
        do {
            let passing = Awake(reason: "\(Look.name) Passing")
            passing.start(minutes: nil, screen: false)
            check(Awake.request("\(Look.name) Passing") != nil, "a request held by something that is then let go")
        }
        check(Awake.request("\(Look.name) Passing") == nil, "goes with it")

        // When the program goes, its request goes. The program here is a second copy of this one, started
        // for the purpose and stopped by its own number, as abruptly as a program can be.
        do {
            let reason = "\(Look.name) Check Copy", copy = Process(), pipe = Pipe()
            copy.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
            copy.environment = ProcessInfo.processInfo.environment.merging([holdAwakeKey: reason]) { $1 }
            copy.standardOutput = pipe
            let started = (try? copy.run()) != nil
            let said = started ? String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self) : ""
            check(said.hasPrefix("held") && Awake.printed().contains(reason) && Awake.request(reason) == nil, "a second copy of this program keeps the Mac awake under its own name")
            if started { kill(copy.processIdentifier, SIGKILL) }
            let killed = Date()
            copy.waitUntilExit()
            spin(3) { !Awake.printed().contains(reason) }
            check(started && !Awake.printed().contains(reason), "and when that copy is killed outright, macOS drops its request by itself (\(Int(Date().timeIntervalSince(killed) * 1000)) ms): keeping awake ends when the app does, however it ends")
        }

        awake.pose(guest: visitor)
        check(awake.on && awake.guest == visitor && Awake.request(Awake.reason) == nil, "a state shown for a picture asks nothing of the Mac")
        awake.pose(until: Date().addingTimeInterval(2832))
        check(awake.headline() == "Awake · 47:12 left" && Awake.request(Awake.reason) == nil, "nor does a made-up countdown")
        awake.pose(ended: .quit("Kilnframe"))
        check(!awake.on && awake.headline() == "Kilnframe quit · sleeping as usual", "and the moment after an app has quit can be shown")
        awake.stop()
        check(!awake.on && Awake.request(Awake.reason) == nil, "leaving a made-up state withdraws nothing, as nothing was asked")

        let listed = Awake.guests([
            Awake.Guest(pid: 31, name: "Podlark"), Awake.Guest(pid: 12, name: "fernmail"), Awake.Guest(pid: 77, name: Look.name), Awake.Guest(pid: 40, name: "  "),
            Awake.Guest(pid: 12, name: "fernmail"), Awake.Guest(pid: 9, name: "Brightdock"), Awake.Guest(pid: 55, name: "Podlark"), Awake.Guest(pid: 0, name: "Nobody"),
        ], own: 77)
        check(listed.map(\.name) == ["Brightdock", "fernmail", "Podlark", "Podlark"] && listed.map(\.pid) == [9, 12, 31, 55], "the apps to wait for are listed by name, each once, without \(Look.name) itself and without anything nameless")
        check([0, 7, 59.6, 60, 2832, 3600, 5400, 86_399, -4].map(Awake.clock) == ["0:00", "0:07", "1:00", "1:00", "47:12", "1:00:00", "1:30:00", "23:59:59", "0:00"], "time left reads as a clock does")
    }

    // Focus Timer
    do {
        check([1, 5, 25, 45, 60, 90, 120].map { Countdown.name(minutes: $0) } == ["1 minute", "5 minutes", "25 minutes", "45 minutes", "1 hour", "1 hour 30", "2 hours"] && Countdown.lengths.contains(25) && Countdown.lengths == Countdown.lengths.sorted(), "lengths are worded plainly: 25 minutes, 1 hour, 1 hour 30")
        check([1500, 1499.2, 1499, 59.99, 12.0000001, 11.9999999, 0.4, 0, -3, 5400].map(Countdown.clock) == ["25:00", "25:00", "24:59", "1:00", "0:12", "0:12", "0:01", "0:00", "0:00", "1:30:00"], "the clock shows a second until it is used up, and 0:00 only at the end")

        let name = "\(Look.name) Check Timer"
        let timer = Countdown(reason: name)
        var rings = 0
        timer.rang = { rings += 1 }
        check(timer.phase == .idle && !timer.counting && timer.left() == 0 && timer.share() == 0 && timer.headline() == "Press start", "a timer that has not been started counts nothing")

        timer.start(minutes: 25)
        let now = Date()
        func near(_ one: Double, _ other: Double, within: Double = 0.05) -> Bool { abs(one - other) <= within }
        check(timer.phase == .running && timer.counting && timer.length == 1500 && near(timer.left(at: now), 1500) && near(timer.left(at: now.addingTimeInterval(60)), 1440) && timer.left(at: now.addingTimeInterval(4000)) == 0, "started, it counts down by the clock, and never under nothing")
        check(timer.headline(at: now.addingTimeInterval(60.5)) == "Focus · 24:00 left" && near(timer.share(at: now.addingTimeInterval(750)), 0.5, within: 0.001) && Awake.request(name) == nil, "the display says how long is left, half the time is half the bar, and the Mac is not kept awake unless asked")
        timer.pause()
        let paused = timer.left()
        check(timer.phase == .paused && timer.counting && timer.ends == nil && near(paused, 1500) && timer.left(at: now.addingTimeInterval(900)) == paused && timer.headline() == "Paused · 25:00 left", "paused, the time left stands still")
        timer.pause()
        timer.resume()
        check(timer.phase == .running && timer.ends.map { near($0.timeIntervalSinceNow, paused) } == true && timer.length == 1500, "resumed, it goes on from where it stood")
        timer.resume()
        timer.reset()
        check(timer.phase == .idle && timer.length == 0 && timer.ends == nil && timer.left() == 0 && rings == 0 && timer.finished == 0, "reset, it is back at the start and nothing rang")
        timer.start(seconds: 0)
        check(timer.phase == .idle, "a length of nothing does not start")

        // One run to the end, for real: two and a half seconds, keeping the Mac awake meanwhile.
        timer.start(seconds: 2.5, awake: true)
        let began = Date()
        let held = Awake.request(name)
        check(timer.keepsAwake && held?.kind == "PreventUserIdleSystemSleep" && held.map { near($0.seconds, 2.5) } == true && Awake.request(Awake.reason) == nil, "asked to, it keeps the Mac awake under its own name, for its own length, apart from Keep Awake")
        spin(0.5) { false }
        timer.pause()
        check(Awake.request(name) == nil && near(timer.left(), 2, within: 0.15), "while it is paused the Mac may sleep")
        spin(0.7) { false }
        check(timer.phase == .paused && rings == 0, "a paused timer does not run out")
        timer.resume()
        check(Awake.request(name).map { near($0.seconds, 2, within: 0.15) } == true, "resumed, the Mac is kept awake for what is left")
        spin(4) { timer.phase == .done }
        let took = Date().timeIntervalSince(began)
        check(timer.phase == .done && rings == 1 && timer.finished == 1 && took > 3.1 && took < 3.8, "it runs out when it should, pause and all (\(String(format: "%.2f", took)) s for 2.5 s and a 0.7 s pause), and rings once")
        check(Awake.request(name) == nil && timer.left() == 0 && timer.share() == 1 && timer.headline() == "Time is up" && !timer.counting, "at the end the Mac is let go and the display says time is up")
        timer.start(seconds: 0.3)
        spin(2) { timer.phase == .done }
        check(rings == 2 && timer.finished == 2 && timer.length == 0.3, "started again after the end, it counts and rings again")
        timer.start(seconds: 30, awake: true)
        timer.reset()
        check(Awake.request(name) == nil && timer.phase == .idle && timer.finished == 2, "resetting lets the Mac go at once, and what was finished stays counted")

        timer.pose(.running, length: 1500, left: 1104, finished: 2)
        check(timer.phase == .running && timer.headline() == "Focus · 18:24 left" && timer.left(at: Date().addingTimeInterval(500)) == 1104 && near(timer.share(), 0.264, within: 0.0001) && timer.finished == 2, "a moment shown for a picture stands still")
        spin(0.3) { false }
        check(rings == 2 && Awake.request(name) == nil, "and neither rings nor asks anything of the Mac")
        timer.pose(.done, length: 1500, left: 0, finished: 3)
        check(timer.headline() == "Time is up" && timer.share() == 1 && rings == 2, "the end can be shown without a ring")
        timer.reset()
        func words(_ id: String) -> [String] { ScreensShelf.tools.first { $0.info.id == id }?.info.words ?? [] }
        check(Countdown.info.name == "Focus Timer" && ["pomodoro", "countdown", "break"].allSatisfy(words("focus-timer").contains), "Focus Timer can be looked for as a countdown or a pomodoro")
        check(["caffeine", "sleep", "render"].allSatisfy(words("keep-awake").contains), "and Keep Awake by caffeine, sleep or render")
    }

    // Camera & Mic: who else is using them, on made-up programs and cameras
    do {
        let nothing = InUse.report(InUse.Reading(), own: 1)
        check(nothing.hearing == "Not in use" && nothing.seeing == "Not in use" && !nothing.busy, "with nothing open, both are free")
        let silent = InUse.report(InUse.Reading(listeners: nil, cameras: []), own: 1)
        check(silent.microphone == nil && silent.hearing == "This macOS does not say" && !silent.busy, "where macOS keeps no list of listeners, the page says so instead of saying nobody")

        let places: [pid_t: String] = [
            501: "/Applications/Podlark.app/Contents/MacOS/Podlark",
            502: "/Applications/Fernmail.app/Contents/Frameworks/Fernmail Framework.framework/Helpers/Fernmail Helper.app/Contents/MacOS/Fernmail Helper",
            503: "/Applications/Fernmail.app/Contents/Frameworks/Fernmail Framework.framework/Helpers/Fernmail Helper (Renderer).app/Contents/MacOS/Fernmail Helper (Renderer)",
            504: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU",
            505: "/System/Library/PrivateFrameworks/CoreSpeech.framework/corespeechd",
            506: "/usr/local/libexec/tonewelld",
            900: "/Applications/\(Look.name).app/Contents/MacOS/\(Look.name)",
        ]
        func listener(_ pid: pid_t, _ bundle: String = "") -> InUse.Listener { InUse.Listener(pid: pid, bundle: bundle) }
        let one = InUse.report(InUse.Reading(listeners: [listener(900), listener(501, "com.example.podlark")]), own: 900) { places[$0] }
        check(one.microphone == ["Podlark"] && one.hearing == "Podlark" && one.busy, "an app with the microphone open is named, and \(Look.name) itself is left out")
        let helpers = InUse.names([listener(503), listener(502), listener(501)], own: 900) { places[$0] }
        check(helpers == ["Fernmail", "Podlark"], "a helper deep inside an app is that app, named once however many helpers listen")
        let system = InUse.names([listener(506), listener(505), listener(504, "com.apple.WebKit.GPU")], own: 900) { places[$0] }
        check(system == ["A web page", "Siri", "tonewelld"], "the parts of macOS that listen for others get a plain name, and anything else its own")
        let placeless = InUse.names([listener(610, "com.example.kilnframe"), listener(611), listener(612, "com.apple.WebKit.GPU")], own: 900) { _ in nil }
        check(placeless == ["A web page", "kilnframe"], "a program whose place is unknown is called by the end of its identifier, and one with nothing to call it by is left out")
        let many = InUse.report(InUse.Reading(listeners: [listener(501), listener(502), listener(504), listener(505), listener(506)]), own: 900) { places[$0] }
        check(many.microphone?.count == 5 && many.hearing == "A web page, Fernmail and 3 more" && InUse.report(InUse.Reading(listeners: [listener(501), listener(502), listener(505)]), own: 900) { places[$0] }.hearing == "Fernmail, Podlark, Siri", "up to three are listed, and more are counted")
        check(InUse.report(InUse.Reading(listeners: [listener(900)]), own: 900) { places[$0] }.hearing == "Not in use", "\(Look.name) alone listening is nobody else")

        let desk = InUse.Camera(id: "cam-1", name: "Desk Camera"), lid = InUse.Camera(id: "cam-2", name: "Lid Camera")
        let seen = [
            InUse.report(InUse.Reading(cameras: []), own: 900, showing: "cam-1").camera,
            InUse.report(InUse.Reading(cameras: [desk]), own: 900).camera,
            InUse.report(InUse.Reading(cameras: [desk]), own: 900, showing: "cam-1").camera,
            InUse.report(InUse.Reading(cameras: [desk, lid]), own: 900, showing: "cam-1").camera,
            InUse.report(InUse.Reading(cameras: [lid]), own: 900, showing: "cam-1").camera,
        ]
        check(seen == [.off, .elsewhere, .here, .elsewhere, .elsewhere], "a camera that is on is another app's unless it is the one this check is showing")
        let watched = InUse.report(InUse.Reading(cameras: [desk]), own: 900)
        check(watched.seeing == "In use by another app" && watched.busy && InUse.report(InUse.Reading(cameras: [desk]), own: 900, showing: "cam-1").seeing == "In use by this check" && !InUse.report(InUse.Reading(cameras: [desk]), own: 900, showing: "cam-1").busy, "the page says a camera is in use, by another app or by this check, and never names an app it cannot know")
        check(InUse.limit.contains("not which app"), "and says plainly what macOS does not tell")
        check(InUse.app(inPath: "/Applications/Podlark.app/Contents/MacOS/Podlark") == "Podlark" && InUse.app(inPath: "/Users/x/Apps/Slate Jot.APP/Contents/MacOS/sj") == "Slate Jot" && InUse.app(inPath: "/usr/bin/afplay") == nil && InUse.app(inPath: "/tmp/.app/x") == nil && InUse.app(inPath: "") == nil, "an app is found in a path by its outermost .app folder")

        // The real question, which opens nothing: this program has no microphone open, so it is not listed.
        let real = InUse.read()
        check(real.listeners?.contains { $0.pid == getpid() } != true && InUse.path(getpid())?.isEmpty == false && InUse.path(-5) == nil, "asking the Mac who is listening opens nothing: this program is not among them (\(real.listeners.map { "\($0.count) listening" } ?? "macOS keeps no list"), \(real.cameras.count) cameras on)")
        check(["webcam", "in use", "privacy"].allSatisfy(Levels.info.words.contains), "Camera & Mic can be looked for by webcam, in use or privacy")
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
    checkHardware()
    checkDisks()
    checkDiskSpeed()
    checkAsking()
}

import CoreMedia

/// Keyboard Test, Display Test and Camera & Mic: the parts that need no window.
func checkHardware() {
    // Keyboard Test: the map of keys
    do {
        let short = Board(), long = Board(full: true)
        let shortEuropean = Board(european: true), longEuropean = Board(full: true, european: true)
        let boards = [short, shortEuropean, long, longEuropean]
        let counts = boards.map { Keys.keys(on: $0).count }
        check(counts == [77, 78, 108, 109], "the short keyboard has 77 keys and the long one 108, and one more each with a European layout \(counts)")
        print("     \(Keys.columns(short)) by \(Keys.rows) dots short, \(Keys.columns(long)) by \(Keys.rows) long")

        var once = true, inside = true, apart = true, found = true
        for board in boards {
            let keys = Keys.keys(on: board), columns = Keys.columns(board)
            let codes = keys.map(\.code) + keys.compactMap(\.also)
            if Set(codes).count != codes.count { once = false }
            var taken = [Bool](repeating: false, count: columns * Keys.rows)
            for key in keys {
                if key.x < 0 || key.y < 0 || key.x + key.wide > columns || key.y + key.tall > Keys.rows { inside = false; continue }
                for row in 0..<key.tall {
                    for column in 0..<key.wide where key.has(column, row) {
                        let place = (key.y + row) * columns + key.x + column
                        if taken[place] { apart = false }
                        taken[place] = true
                    }
                }
                if Keys.key(key.code, on: board) != key { found = false }
                if let also = key.also, Keys.key(also, on: board) != key { found = false }
            }
            // The keys and the power button's outline are all that the picture of a keyboard holds.
            let drawn = Keys.picture(board, body: 1, mark: 2).filter { $0 != 0 }.count
            if drawn != taken.filter({ $0 }).count + 36 { inside = false }
        }
        check(once, "no key code is on a keyboard twice")
        check(inside && apart, "every key lies inside its keyboard and no two keys share a dot")
        check(found, "every key of every keyboard is found again by its code")

        let nowhere: Set<UInt16> = [72, 73, 74, 90, 93, 94, 95, 102, 104, 110]
        let placed = Keys.codes.filter { Keys.key($0, on: longEuropean) != nil }
        check(Keys.codes.count == 120 && Set(Keys.codes).subtracting(placed) == nowhere, "every key code maps to a place on the long European keyboard, but for ten that no Mac keyboard drawn here has (\(placed.count) of \(Keys.codes.count))")
        check(Keys.codes.allSatisfy { !Keys.name($0).hasPrefix("KEY ") } && Keys.name(200) == "KEY 200", "every key code has a name, and an unknown one is named by its number")
        check(Keys.key(114, on: long)?.code == 63 && Keys.key(114, on: short) == nil, "Help, where older keyboards have it, lands on fn on the long keyboard")
        let both = Set(Keys.keys(on: short).map(\.code)).subtracting(Keys.keys(on: long).map(\.code))
        check(both.isEmpty && Keys.key(62, on: short) == nil && Keys.key(62, on: long) != nil, "the long keyboard has every key of the short one, and a right control key besides")

        func key(_ code: UInt16, _ board: Board = Board()) -> Key { Keys.key(code, on: board) ?? Key(code: code, x: -1, y: -1, wide: 0, tall: 0) }
        /// How many ordinary keys wide a key is.
        func units(_ code: UInt16, _ board: Board = Board()) -> Double { Double(key(code, board).wide + 1) / Double(Keys.step) }
        check(units(0) == 1 && units(48) == 1.5 && units(51) == 1.5 && units(57) == 1.75 && units(36) == 1.75 && units(56) == 2.25 && units(60) == 2.25 && units(55) == 1.25 && units(49) == 5 && units(53) == 1.5, "keys have the widths of the real thing: tab 1.5, caps lock 1.75, shift 2.25, command 1.25, space 5")
        check(units(59, long) == 1.5 && units(58, long) == 1.25 && units(55, long) == 1.5 && units(49, long) == 6 && units(82, long) == 2, "the long keyboard has its own bottom row and a double zero key")
        var level = true, flush = true
        for board in boards {
            let main = Keys.keys(on: board).filter { $0.x < Keys.columns(short) }
            for row in 0..<6 {
                let line = main.filter { ($0.y / Keys.step...($0.y + $0.tall - 1) / Keys.step).contains(row) }.sorted { $0.x < $1.x }
                if line.first?.x != 0 { flush = false }
                // Every row ends at the same column, the top one a key short for the power button.
                let end = line.map { $0.x + $0.wide }.max() ?? 0
                if end != (row == 0 ? Keys.power.x - 1 : Keys.columns(short)) { flush = false }
                for (one, next) in zip(line, line.dropFirst()) where next.x != one.x + one.wide + 1 && next.y == one.y && one.cutTall == 0 && next.cutTall == 0 { level = false }
            }
            if main.contains(where: { $0.y % Keys.step != 0 && ![123, 124, 125].contains($0.code) }) { level = false }
        }
        check(level && flush, "keys sit in six level rows with one dot between neighbours, and every row starts and ends flush")
        check(key(12).x == 18 && key(0).x == 21 && key(6).x == 27 && key(13).x - key(12).x == 12, "the letter rows step in by a half, three quarters and one and a quarter keys, as on the real thing")
        let arrows = [123, 126, 125, 124].map { key(UInt16($0)) }
        check(arrows.allSatisfy { $0.tall == 5 } && arrows[1].x == arrows[2].x && arrows[1].y + 6 == arrows[2].y && arrows[0].y == arrows[2].y && arrows[3].y == arrows[2].y && arrows[0].x + 12 == arrows[2].x, "the short keyboard's arrows are an upside-down T of half-height keys")
        let enter = key(76, long), tall = key(36, shortEuropean)
        check(enter.tall == 23 && enter.y == key(83, long).y && key(126, long).x == key(125, long).x && key(126, long).y + 12 == key(125, long).y, "the long keyboard has a two-row enter key and full-height arrows")
        check(tall.tall == 23 && tall.has(1, 5) && !tall.has(1, 15) && tall.has(4, 15) && key(42, shortEuropean).y == 36 && key(42, shortEuropean).x + 12 == tall.x + 3, "the European return key spans two rows, narrower below, with the backslash key beside it")
        check(key(10, shortEuropean).x == 0 && key(10, shortEuropean).y == 12 && key(50, shortEuropean).y == 48 && units(56, shortEuropean) == 1.25 && key(6, shortEuropean).x == key(6).x && Keys.key(10, on: short) == nil, "the European layout has its extra key top left and the backtick beside a short left shift")

        var legends = true, shapes = 0
        for board in boards {
            for key in Keys.keys(on: board) {
                let glyph = Keys.legend(key)?.dots ?? []
                if key.code == 49 { if !glyph.isEmpty { legends = false }; continue }
                let across = glyph.first?.count ?? 0, lit = glyph.joined().filter { $0 }.count
                if glyph.isEmpty || lit == 0 || glyph.contains(where: { $0.count != across }) { legends = false }
                // A dot to spare at each side, and at the top and bottom of a full-height key.
                if across > key.wide - 2 || glyph.count > key.tall - 2 { legends = false }
                if Keys.cells(key, body: 1, mark: 2).filter({ $0 == 2 }).count != lit { legends = false }
                shapes += 1
            }
        }
        check(legends, "every key but the space bar has a legend that fits inside it with room to spare (\(shapes) looked at)")
        check(Keys.glyph("F12").first?.count == 9 && Keys.glyph("F12").count == 5 && Keys.glyph("A").count == 7 && Keys.glyph("A") != Keys.glyph("S") && Keys.glyph("\\").joined().filter { $0 }.count == 5, "function keys are spelled in small letters and the rest in the display's own")
        let lit = Keys.cells(key(0), body: 255, mark: 0)
        check(lit.count == 121 && lit[0] == 0 && lit[10] == 0 && lit[120] == 0 && lit[1] == 255 && lit.filter { $0 == 255 }.count == 121 - 4 - 18, "a lit key is a block of dots with rounded corners and its letter left dark")
    }

    // Keyboard Test: hearing keys
    do {
        let short = Board(), long = Board(full: true)
        check(Keys.down(56, flags: 0x20102) == true && Keys.down(60, flags: 0x20102) == false, "left shift going down is told from right shift")
        check(Keys.down(60, flags: 0x20106) == true && Keys.down(56, flags: 0x20104) == false && Keys.down(60, flags: 0x100) == false, "with both shifts down, each is seen to come up by itself")
        check(Keys.down(55, flags: 0x100108) == true && Keys.down(54, flags: 0x100110) == true && Keys.down(58, flags: 0x80120) == true && Keys.down(61, flags: 0x80140) == true && Keys.down(59, flags: 0x40101) == true && Keys.down(62, flags: 0x42100) == true && Keys.down(63, flags: 0x800100) == true, "command, option and control are heard left and right, and fn too")
        check(Keys.down(56, flags: 0x20000) == true && Keys.down(56, flags: 0) == false && Keys.down(57, flags: 0x10100) == nil && Keys.down(0, flags: 0) == nil, "a keyboard that does not say which side still lights a key, and caps lock only says it was pressed")
        check(Keys.flags([56, 54]) == 0x120012 && Keys.down(54, flags: Keys.flags([56, 54])) == true && Keys.flags([]) == 0, "the flags for held modifier keys are put together the way they are read")

        var typing = Typing()
        check(typing.status(on: short) == "PRESS EVERY KEY · 0 OF 77", "before any key the display asks for them")
        typing.press(0, on: short)
        typing.press(56, on: short)
        check(typing.held == [0, 56] && typing.status(on: short) == "LEFT SHIFT · 2 OF 77 KEYS", "two held keys are both down, and the display names the last and counts")
        check(typing.light(Keys.key(56, on: short)!) == 2 && typing.light(Keys.key(60, on: short)!) == 0, "left shift is lit and right shift is not")
        typing.release(0, on: short)
        check(typing.held == [56] && typing.light(Keys.key(0, on: short)!) == 1 && typing.count(on: short) == 2, "a released key stays softly lit and still counts")
        typing.release(56, on: short)

        // On a short keyboard fn turns the arrows into Home and the rest.
        typing.press(63, on: short)
        let pressed = typing.press(115, on: short)
        check(pressed == 123 && typing.held == [63, 123] && typing.worked.contains(123) && !typing.worked.contains(115), "fn with the left arrow lights the left arrow, not Home")
        typing.release(63, on: short)
        typing.release(115, on: short)
        check(typing.held.isEmpty, "and it goes out when let go, whichever of the two came up first")
        check(Keys.settle(115, on: long, fn: true) == 115 && Keys.settle(117, on: short, fn: true) == 51 && Keys.settle(76, on: short, fn: true) == 36 && Keys.settle(114, on: long, fn: false) == 63, "on the long keyboard Home is Home, and fn with delete or return is undone the same way")
        check(Keys.board(for: 115, from: short) == long && Keys.board(for: 89, from: short) == long && Keys.board(for: 10, from: short) == Board(european: true) && Keys.board(for: 10, from: long) == Board(full: true, european: true) && Keys.board(for: 0, from: short) == short && Keys.board(for: 93, from: short) == short, "a key the keyboard on screen lacks brings up the one that has it")

        typing.press(93, on: short)
        check(typing.status(on: short) == "YEN · NOT SHOWN HERE" && typing.count(on: short) == 4, "a key no keyboard here has is named and not counted")
        var all = Typing()
        for key in Keys.keys(on: long) {
            all.press(key.code, on: long)
            all.release(key.code, on: long)
        }
        check(all.status(on: long) == "✓ ALL 108 KEYS WORK" && all.held.isEmpty && all.count(on: short) == 77, "when every key has worked the display says so")
        var longest = ""
        for code in Keys.codes {
            var one = all
            one.press(code, on: Board(full: true, european: true))
            let status = one.status(on: Board(full: true, european: true))
            if status.count > longest.count { longest = status }
        }
        check(longest.count <= 32, "the longest thing the display is asked to say fits it (\(longest))")
        typing.press(0, on: short)
        typing.letGo()
        check(typing.held.isEmpty && typing.worked.contains(0), "when the app goes to the back every key is let go, and what worked is kept")

        check(Keys.pitch(short, width: 808, height: 340, scale: 2) == 4.5 && Keys.pitch(short, width: 808, height: 340, scale: 1) == 4 && Keys.pitch(long, width: 808, height: 340, scale: 1) == 3 && Keys.pitch(short, width: 4000, height: 4000, scale: 2) == 7 && Keys.pitch(short, width: 808, height: 200, scale: 2) == 2.5, "the dots are as large as fits, and always a whole number of pixels")
        check(Keys.media[3] == 122 && Keys.media[2] == 120 && Keys.media[16] == 100 && Keys.media[7] == 109 && Keys.media[1] == 103 && Keys.media[0] == 111 && Keys.media[9] == nil, "brightness, play and sound keys are traced back to their function keys")
    }

    // Display Test
    do {
        /// The blocks of a pattern painted in order, to compare with its cells.
        func painted(_ pattern: Pattern, _ width: Int, _ height: Int, _ unit: Int) -> [UInt32] {
            var cells = [UInt32](repeating: 0xDEAD, count: width * height)
            for block in Patterns.blocks(pattern, width: width, height: height, unit: unit) {
                for y in block.y..<(block.y + block.high) {
                    for x in block.x..<(block.x + block.wide) { cells[y * width + x] = block.colour }
                }
            }
            return cells
        }
        let sizes = [(16, 10, 3), (1, 1, 4), (7, 3, 5), (37, 23, 4), (640, 400, 32), (2560, 1440, 16), (2560, 1440, 32)]
        var same = true, blocks = 0
        for pattern in Pattern.allCases {
            for (width, height, unit) in sizes where painted(pattern, width, height, unit) != Patterns.cells(pattern, width: width, height: height, unit: unit) {
                same = false
                print("     \(pattern.rawValue) differs at \(width) by \(height)")
            }
            blocks += Patterns.blocks(pattern, width: 5120, height: 2880, unit: Patterns.unit(pattern, scale: 2)).count
        }
        check(same, "every pattern painted as rectangles is the same, cell for cell, as the pattern itself, at seven sizes up to a whole screen")
        check(painted(.grid, 5120, 2880, 32) == Patterns.cells(.grid, width: 5120, height: 2880, unit: 32) && painted(.checks, 5120, 2880, 64) == Patterns.cells(.checks, width: 5120, height: 2880, unit: 64), "and so are the grid and the checkerboard on a 5K screen")
        print("     \(blocks) rectangles paint all nine patterns on a 5K screen")

        let plain: [(Pattern, UInt32)] = [(.black, 0), (.white, 0xFFFFFF), (.red, 0xFF0000), (.green, 0x00FF00), (.blue, 0x0000FF)]
        check(plain.allSatisfy { pattern, colour in Patterns.cells(pattern, width: 9, height: 5, unit: 4).allSatisfy { $0 == colour } }, "black, white, red, green and blue are that colour and nothing else in every cell")

        let ramp = Patterns.cells(.ramp, width: 160, height: 2, unit: 1)
        let shades = (0..<16).map { ramp[$0 * 10] }
        check(shades.first == 0 && shades.last == 0xFFFFFF && shades == (0..<16).map { UInt32($0 * 17) * 0x010101 } && (0..<160).allSatisfy { ramp[$0] == shades[$0 / 10] }, "the grey ramp climbs from black to white in sixteen even steps of equal width")
        let narrow = Patterns.cells(.ramp, width: 16, height: 1, unit: 1)
        check(narrow == shades && Set(Patterns.cells(.ramp, width: 100, height: 1, unit: 1)).count == 16, "and has all sixteen at any width, one dot each on a tile")

        let checks = Patterns.cells(.checks, width: 8, height: 6, unit: 2)
        check(checks[0] == 0xFFFFFF && checks[1] == 0xFFFFFF && checks[2] == 0 && checks[2 * 8] == 0 && checks[2 * 8 + 2] == 0xFFFFFF && checks.filter { $0 != 0 }.count == 24, "the checkerboard starts white, turns every square and is half white")

        func lines(_ cells: [UInt32], _ width: Int, _ height: Int) -> (columns: [Int], rows: [Int]) {
            // A column that is lit all the way down is a line; so is a row lit all the way across.
            ((0..<width).filter { x in (0..<height).allSatisfy { cells[$0 * width + x] != 0 } },
             (0..<height).filter { y in (0..<width).allSatisfy { cells[y * width + $0] != 0 } })
        }
        let grid = Patterns.cells(.grid, width: 40, height: 30, unit: 16), found = lines(grid, 40, 30)
        check(found.columns == [0, 16, 32, 39] && found.rows == [0, 16, 29], "the grid's lines are where they should be, with the last column and row lit")
        check(grid.filter { $0 != 0 }.count == 4 * 30 + 3 * 40 - 12 && grid.allSatisfy { $0 == 0 || $0 == 0xFFFFFF }, "every line of the grid is one cell thick and nothing else is lit")
        let tile = lines(Patterns.cells(.grid, width: 16, height: 10, unit: 3), 16, 10)
        check(tile.columns == [0, 3, 6, 9, 12, 15] && tile.rows == [0, 3, 6, 9], "on a tile of 16 by 10 dots the grid closes exactly")

        let bars = Patterns.cells(.bars, width: 80, height: 1, unit: 1)
        check((0..<80).allSatisfy { bars[$0] == Patterns.bars[$0 / 10] } && Patterns.bars == [0xFFFFFF, 0xFFFF00, 0x00FFFF, 0x00FF00, 0xFF00FF, 0xFF0000, 0x0000FF, 0], "the colour bars are white, yellow, cyan, green, magenta, red, blue and black, each as wide as the others")
        check(Patterns.unit(.grid, scale: 1) == 16 && Patterns.unit(.grid, scale: 2) == 32 && Patterns.unit(.checks, scale: 1) == 32 && Patterns.unit(.checks, scale: 2) == 64, "squares and lines are twice as many pixels apart on a Retina screen, so they look the same size")

        let lights = Patterns.lights(Patterns.cells(.bars, width: 16, height: 10, unit: 1))
        check(lights.map(\.colour) == Array(Patterns.bars.dropLast()) && lights.allSatisfy { $0.levels.filter { $0 == 255 }.count == 20 && $0.levels.count == 160 }, "a tile of colour bars is seven lights of twenty dots each, and black is no light")
        let glow = Patterns.lights(narrow)
        check(glow.count == 1 && glow[0].colour == 0xFFFFFF && glow[0].levels == (0..<16).map { UInt8($0 * 17) } && Patterns.lights(Patterns.cells(.black, width: 4, height: 4, unit: 1)).isEmpty, "a tile of the ramp is one white light turned up step by step")

        check(Patterns.move(for: 49) == .on && Patterns.move(for: 124) == .on && Patterns.move(for: 125) == .on && Patterns.move(for: 123) == .back && Patterns.move(for: 126) == .back && Patterns.move(for: 53) == .end && Patterns.move(for: 0) == nil, "space and the arrows move through the patterns and esc ends the test")
        var walk: [Pattern] = [.black]
        while let next = Patterns.after(walk[walk.count - 1], .on), walk.count < 20 { walk.append(next) }
        check(walk == Pattern.allCases && walk.count == 9 && Patterns.after(.bars, .on) == nil, "moving on shows all nine patterns in order and then ends")
        check(Patterns.after(.white, .back) == .black && Patterns.after(.black, .back) == .black && Pattern.allCases.allSatisfy { Patterns.after($0, .end) == nil }, "going back stops at the first, and esc ends it from any pattern")
        check(Pattern.allCases.map(\.name) == ["Black", "White", "Red", "Green", "Blue", "Grey ramp", "Checkerboard", "One-pixel grid", "Colour bars"], "the patterns are named plainly")

        let sharp = Monitor(name: "Studio Display", wide: 5120, high: 2880, scale: 2, hertz: 60, colour: "Display P3", vivid: true)
        check(sharp.resolution == "5120×2880" && sharp.sharpness == "2×" && sharp.kind == "Retina" && sharp.refresh == "60" && sharp.gamut == "P3" && sharp.headline == "Studio Display · 5120 × 2880", "a Retina display's facts are written as the page shows them")
        let plainScreen = Monitor(name: "", wide: 2560, high: 1440, scale: 1, hertz: 143.973, colour: "sRGB", vivid: false)
        check(plainScreen.sharpness == "1×" && plainScreen.kind == "Standard" && plainScreen.refresh == "144" && plainScreen.gamut == "SRGB" && plainScreen.headline == "2560 × 1440" && Monitor(name: "", wide: 1, high: 1, scale: 1, hertz: 59.94, colour: "", vivid: false).refresh == "60" && Monitor(name: "", wide: 1, high: 1, scale: 1, hertz: 0, colour: "", vivid: false).refresh == "--", "a standard display's too, with 143.97 and 59.94 called 144 and 60")
    }

    // Camera & Mic: the level
    do {
        func near(_ one: Double, _ other: Double, within: Double = 0.02) -> Bool { abs(one - other) <= within }
        check(Levels.decibels(1) == 0 && near(Levels.decibels(0.1), -20) && Levels.decibels(0) == -60 && Levels.decibels(0.000001) == -60 && Levels.decibels(4) == 0, "a full wave is 0 decibels, a tenth of it -20, and nothing is the floor of -60")

        let sine = (0..<4800).map { Float(sin(Double($0) * 2 * .pi * 440 / 48_000)) }
        let whole = Levels.measure(sine)
        check(near(whole.loud, -3.01) && near(whole.top, 0), "a full sine wave is 3 decibels under the top, and its largest sample is at the top (\(String(format: "%.2f", whole.loud)))")
        let square = Levels.measure((0..<1000).map { $0 % 2 == 0 ? Float(0.1) : Float(-0.1) })
        check(near(square.loud, -20) && near(square.top, -20), "a square wave a tenth of the way up is -20 on both counts")
        let click = Levels.measure([Float](repeating: 0, count: 999) + [1])
        check(near(click.loud, -30) && click.top == 0, "one loud sample in a thousand is quiet as a whole and still shows as a peak")
        check(Levels.measure([Float](repeating: 0, count: 480)).loud == -60 && Levels.measure([Float]()).top == -60, "silence and no samples at all are the floor")

        /// A buffer of sound as a microphone hands it over.
        func sound(_ samples: [Float], bits: Int, float: Bool, channels: Int = 1, backwards: Bool = false) -> CMSampleBuffer? {
            var about = AudioStreamBasicDescription(
                mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: (float ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) | kAudioFormatFlagIsPacked | (backwards ? kAudioFormatFlagIsBigEndian : 0),
                mBytesPerPacket: UInt32(bits / 8 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(bits / 8 * channels),
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(bits), mReserved: 0
            )
            var data = Data()
            for sample in samples {
                switch (float, bits) {
                case (true, 32): withUnsafeBytes(of: sample) { data.append(contentsOf: $0) }
                case (false, 16): withUnsafeBytes(of: Int16((sample * 32767).rounded())) { data.append(contentsOf: $0) }
                case (false, 32): withUnsafeBytes(of: Int32((Double(sample) * 2_147_483_647).rounded())) { data.append(contentsOf: $0) }
                default: data.append(contentsOf: [UInt8](repeating: 0, count: bits / 8))
                }
            }
            var format: CMAudioFormatDescription?, block: CMBlockBuffer?, buffer: CMSampleBuffer?
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &about, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &format
            )
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count, blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: 0, blockBufferOut: &block
            )
            guard let format, let block else { return nil }
            data.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: samples.count / channels,
                presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &buffer
            )
            return buffer
        }
        let half = sine.map { $0 / 2 }
        let floats = sound(half, bits: 32, float: true).flatMap { Levels.measure($0) }
        let shorts = sound(half, bits: 16, float: false).flatMap { Levels.measure($0) }
        let longs = sound(half, bits: 32, float: false, channels: 2).flatMap { Levels.measure($0) }
        check(floats.map { near($0.loud, -9.03) && near($0.top, -6.02) } == true, "a buffer of sound in decimal samples is measured: half a sine wave is 9 decibels down, peaking 6 down")
        check(shorts.map { near($0.loud, -9.03) && near($0.top, -6.02) } == true && longs.map { near($0.loud, -9.03) && near($0.top, -6.02) } == true, "and so are buffers of 16-bit and 32-bit whole numbers, in one channel or two")
        check(sound(half, bits: 24, float: false).map { Levels.measure($0) == nil } == true && sound(half, bits: 16, float: false, backwards: true).map { Levels.measure($0) == nil } == true, "a buffer in a form that is not read gives no level instead of a wrong one")

        check(Levels.lit(-60, of: 40) == 0 && Levels.lit(0, of: 40) == 40 && Levels.lit(-30, of: 40) == 20 && Levels.lit(-15, of: 40) == 30 && Levels.lit(-90, of: 40) == 0 && Levels.lit(6, of: 40) == 40 && Levels.lit(-59, of: 40) == 1, "loudness lights dots evenly: none at the floor, half at -30, all at the top")

        var meter = Meter()
        check(meter.lit(of: 60) == 0 && meter.mark(of: 60) == nil, "a meter that has heard nothing lights nothing and shows no peak")
        meter.take(loud: -10, top: -6, at: 10)
        check(meter.lit(of: 60) == 50 && meter.mark(of: 60) == 53, "a loud sound lights the bar at once, with the peak a little ahead of it")
        meter.take(loud: -60, top: -60, at: 10.5)
        check(near(meter.level, -30) && meter.lit(of: 60) == 30 && meter.mark(of: 60) == 53, "in the silence after, the bar sinks back smoothly while the peak hangs")
        meter.take(loud: -60, top: -60, at: 11.1)
        check(meter.lit(of: 60) == 6 && meter.mark(of: 60) == 53, "the peak is still hanging a little over a second later")
        meter.take(loud: -60, top: -60, at: 11.4)
        check(near(meter.peak, -24) && meter.mark(of: 60) == 35 && meter.lit(of: 60) == 0, "then it lets go and falls")
        meter.take(loud: -60, top: -60, at: 12.4)
        check(meter.peak == -60 && meter.mark(of: 60) == nil && meter.level == -60, "and comes to rest at the bottom")
        meter.take(loud: -20, top: -12, at: 12.5)
        meter.take(loud: -40, top: -30, at: 12.6)
        check(near(meter.level, -24) && meter.peak == -12 && meter.mark(of: 60) == 47, "a new sound sets a new peak, which a quieter one after it does not move")
        meter.take(loud: -3, top: 3, at: 12.7)
        check(meter.level == -3 && meter.peak == 0 && meter.lit(of: 60) == 57 && meter.mark(of: 60) == 59, "nothing reads louder than the top")
        var steady = Meter()
        steady.take(loud: -18, top: -30, at: 0)
        check(steady.peak == -18, "the peak is never shown under the bar")

        check(Levels.verdict(-60) == "SAY SOMETHING" && Levels.verdict(-40) == "QUIET" && Levels.verdict(-12) == "GOOD LEVEL" && Levels.verdict(-1) == "TOO LOUD" && Levels.verdict(0) == "TOO LOUD", "the display puts the level in a word or two")
    }
    checkLargeFiles()
    checkSpeak()
    checkRecorder()
}

// MARK: Large Files

private func checkLargeFiles() {
    section("Large Files")
    let files = FileManager.default
    // Nothing here ever reaches the real Trash. Before anything else, binning is pointed at a
    // folder inside scratch, and it is left pointing there.
    let bin = scratch.appendingPathComponent("large/Binned", isDirectory: true)
    var binned: [URL] = []
    LargeFiles.bin = { url in
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let place = bin.appendingPathComponent("\(binned.count + 1) \(url.lastPathComponent)")
        try files.moveItem(at: url, to: place)
        binned.append(place)
        return place
    }
    let home = scratch.appendingPathComponent("large/Home", isDirectory: true)
    @discardableResult func put(_ path: String, _ count: Int, in folder: URL = home) -> URL {
        let url = folder.appendingPathComponent(path)
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(repeating: 7, count: count).write(to: url)
        return url
    }
    /// The room a file takes on the disk, as the system itself counts it.
    func room(_ url: URL) -> Int64 {
        var status = stat()
        return lstat(url.path, &status) == 0 ? Int64(status.st_blocks) * 512 : 0
    }

    // A folder with a little of everything that makes sizes hard to add up.
    let holiday = put("Films/holiday.mov", 3_000_000), clip = put("Films/clip.mov", 1_000_000)
    try? files.createDirectory(at: home.appendingPathComponent("Backups"), withIntermediateDirectories: true)
    let again = home.appendingPathComponent("Backups/holiday.mov")
    try? files.linkItem(at: holiday, to: again)
    put("Notes/a.txt", 10)
    put("Notes/deep/deeper/b.txt", 5000)
    let hidden = put("Notes/.hidden.bin", 200_000)
    let program = put("Tool.app/Contents/MacOS/tool", 500_000), parts = put("Tool.app/Contents/Resources/parts.dat", 700_000)
    let photo = put("Summer.photoslibrary/originals/1.jpg", 400_000)
    let disk = put("disk.img", 2_000_000)
    let sparse = home.appendingPathComponent("sparse.bin")
    files.createFile(atPath: sparse.path, contents: nil)
    if let handle = try? FileHandle(forWritingTo: sparse) {
        try? handle.truncate(atOffset: 50 << 20)
        try? handle.close()
    }
    put("empty.txt", 0)
    try? files.createDirectory(at: home.appendingPathComponent("Empty"), withIntermediateDirectories: true)
    let outside = scratch.appendingPathComponent("large/Outside", isDirectory: true)
    put("elsewhere.bin", 2_500_000, in: outside)
    try? files.createSymbolicLink(at: home.appendingPathComponent("Elsewhere"), withDestinationURL: outside)
    let shut = home.appendingPathComponent("Private", isDirectory: true)
    put("Private/secret.bin", 600_000)
    try? files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: shut.path)
    defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shut.path) }

    var told: [Double] = []
    guard let found = try? LargeFiles.find(in: home, progress: { fraction, _ in told.append(fraction) }) else {
        check(false, "Large Files measures a folder")
        return
    }
    for item in found.items { print("     \(item.url.lastPathComponent): \(Bytes.text(item.bytes)), \(item.kind), \(item.files) \(item.files == 1 ? "file" : "files")") }
    let names = found.items.map(\.url.lastPathComponent)
    func item(_ name: String) -> LargeFiles.Item? { found.items.first { $0.url.lastPathComponent == name } }

    let each = [holiday, clip, hidden, program, parts, photo, disk, sparse, home.appendingPathComponent("Notes/a.txt"), home.appendingPathComponent("Notes/deep/deeper/b.txt"),
                home.appendingPathComponent("empty.txt"), home.appendingPathComponent("Elsewhere")]
    let expected = each.reduce(Int64(0)) { $0 + room($1) }
    print("     total \(Bytes.text(found.total)) in \(found.files) files, \(found.skipped) skipped; added up one file at a time: \(Bytes.text(expected))")
    check(found.total == expected && found.files == each.count, "the total is the room taken on the disk by every file, each counted once")
    check(Array(names.prefix(6)) == ["Backups", "disk.img", "Tool.app", "Films", "Summer.photoslibrary", "Notes"] && found.items.dropFirst(6).allSatisfy { $0.bytes <= 4096 },
          "what is in the folder comes biggest first")
    check(item("Backups")?.bytes == room(holiday) && item("Films")?.bytes == room(clip) && item("Films")?.files == 1,
          "a file with two names (a hard link) is counted once, under the first of them")
    check(item("Tool.app")?.kind == .package && item("Tool.app")?.bytes == room(program) + room(parts) && item("Tool.app")?.files == 2 && item("Summer.photoslibrary")?.kind == .package,
          "an app and a photo library are each one item, with everything inside added up")
    check(item("sparse.bin").map { $0.bytes < 1 << 20 } == true && sparse.bytes == 50 << 20, "sizes are as on the disk: a file 50 MB long with nothing written to it takes next to none")
    check(item("Elsewhere")?.kind == .file && item("Elsewhere").map { $0.bytes < 8192 } == true && found.total < 9_000_000, "a link is not followed: the 2.5 MB it leads to is not counted")
    check(found.skipped == 1 && item("Private")?.bytes == 0 && item("Private")?.kind == .folder, "a folder that may not be opened is skipped and counted as skipped")
    check(item("Notes")?.bytes == room(hidden) + 4096 + 8192 && item("Notes")?.files == 3 && item("Empty")?.files == 0, "hidden files count, at any depth")

    let largest = found.largest.map { String($0.url.path.dropFirst(home.path.count + 1)) }
    print("     largest: \(largest.joined(separator: "  "))")
    check(Array(largest.prefix(6)) == ["Backups/holiday.mov", "disk.img", "Tool.app", "Films/clip.mov", "Summer.photoslibrary", "Notes/.hidden.bin"],
          "the biggest files anywhere inside come biggest first, a package among them as one")
    check(!largest.contains { $0.hasPrefix("Tool.app/") || $0.hasPrefix("Summer.photoslibrary/") || $0 == "Films/holiday.mov" || $0.hasPrefix("Private/") } && found.largest.allSatisfy { $0.kind != .folder },
          "nothing inside a package is listed by itself, nor the second name of a file, nor a folder")
    check(told.last == 1 && told == told.sorted(), "it says how far along it is, ending at the end")
    let twice = (0..<3).compactMap { _ in try? LargeFiles.find(in: home) }
    check(twice.count == 3 && twice.allSatisfy { $0.items == found.items && $0.largest == found.largest && $0.total == found.total }, "measured again, the answer is the same")

    // Failures and stopping.
    var halted = false
    do { _ = try LargeFiles.find(in: home, stopped: { true }) } catch { halted = error is Stopped }
    check(halted, "it can be stopped")
    func refusal(_ url: URL) -> String {
        do { _ = try LargeFiles.find(in: url); return "" } catch { return error.localizedDescription }
    }
    check(refusal(disk) == "disk.img is not a folder." && refusal(home.appendingPathComponent("Nowhere")) == "Nowhere is no longer there." && refusal(shut) == "Private could not be opened.",
          "a file, a folder that is not there and one that may not be opened are refused in plain words")

    // Taking something away, as the screen does after moving it to the Trash.
    if let big = item("disk.img"), let deep = found.largest.first(where: { $0.url.path == hidden.path }) {
        let less = found.without(big).without(deep)
        check(less.total == found.total - big.bytes - deep.bytes && less.files == found.files - 2 && !less.items.contains(big) && !less.largest.contains(big) && !less.largest.contains(deep),
              "taken away, a file leaves both lists and the total")
        check(less.items.first { $0.url.lastPathComponent == "Notes" }?.bytes == 4096 + 8192 && less.items.map(\.bytes) == less.items.map(\.bytes).sorted(by: >),
              "and the folder it was in is that much lighter, with the list still biggest first")
        let gone = found.without(item("Tool.app")!)
        check(gone.total == found.total - room(program) - room(parts) && gone.files == found.files - 2 && !gone.largest.contains { $0.url.lastPathComponent == "Tool.app" }, "a package is taken away with all that was in it")
    } else {
        check(false, "the files to take away were found")
    }

    // Binning, through the stand-in set at the top: a file, a file deep inside, and a whole folder.
    let first = put("to bin 1.txt", 12), second = put("Notes/to bin 2.txt", 5000)
    put("Old/a.bin", 20_000)
    put("Old/sub/b.bin", 30_000)
    if let before = try? LargeFiles.find(in: home), let one = before.items.first(where: { $0.url.path == first.path }),
       let two = before.largest.first(where: { $0.url.path == second.path }), let old = before.items.first(where: { $0.url.lastPathComponent == "Old" }) {
        var kept = before, refused = ""
        do {
            for item in [one, two, old] { kept = try LargeFiles.remove(item, from: kept) }
        } catch {
            refused = error.localizedDescription
        }
        print("     binned: \(binned.map { String($0.path.dropFirst(scratch.path.count + 1)) }.joined(separator: "  ")) \(refused)")
        check(refused.isEmpty && binned.count == 3 && ![first, second, old.url].contains { files.fileExists(atPath: $0.path) },
              "a file, a file deep inside and a whole folder are binned, and are gone from the folder")
        check(binned.count == 3 && (try? Data(contentsOf: binned[0])) == Data(repeating: 7, count: 12) && (try? Data(contentsOf: binned[1]))?.count == 5000
            && (try? Data(contentsOf: binned[2].appendingPathComponent("sub/b.bin")))?.count == 30_000 && binned.allSatisfy { $0.path.hasPrefix(bin.path + "/") },
            "each went through the one place all binning goes, and is whole where it landed")
        let after = try? LargeFiles.find(in: home)
        check(after?.total == kept.total && after?.files == kept.files && after?.items == kept.items && after?.largest == kept.largest,
              "the lists kept on screen after that match a fresh look at the folder")
        var again = kept
        do { again = try LargeFiles.remove(one, from: kept) } catch { refused = error.localizedDescription }
        check(refused == "to bin 1.txt could not be moved to the Trash." && again.total == kept.total && again.items == kept.items,
              "what is no longer there cannot be binned: that is said, and the lists are left as they were")
    } else {
        check(false, "the things to bin were found")
    }

    // Speed: 50,000 small files in 500 folders, three deep.
    let many = scratch.appendingPathComponent("large/Many", isDirectory: true)
    let made = Date()
    DispatchQueue.concurrentPerform(iterations: 500) { index in
        let folder = many.appendingPathComponent("part \(index % 10)/group \(index % 50)/folder \(index)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in 0..<100 {
            FileManager.default.createFile(atPath: folder.path + "/file \(file).dat", contents: Data(repeating: UInt8(file), count: 200 + (index * 7 + file * 13) % 9000))
        }
    }
    let making = Date().timeIntervalSince(made)
    var times: [Double] = [], result: LargeFiles.Found?
    for _ in 0..<5 {
        let began = Date()
        result = try? LargeFiles.find(in: many)
        times.append(Date().timeIntervalSince(began))
    }
    let began = Date()
    var plain: Int64 = 0, count = 0
    if let walker = files.enumerator(atPath: many.path) {
        while let path = walker.nextObject() as? String {
            var status = stat()
            guard lstat(many.path + "/" + path, &status) == 0, status.st_mode & S_IFMT != S_IFDIR else { continue }
            plain += Int64(status.st_blocks) * 512
            count += 1
        }
    }
    let walking = Date().timeIntervalSince(began)
    print(String(format: "     50,000 files made in %.1f s. Measured in %.3f s the first time, %.3f s at best; a plain walk asking for each file takes %.3f s", making, times[0], times.min() ?? 0, walking))
    check(result?.files == 50_000 && count == 50_000 && result?.total == plain && result?.items.count == 10 && result?.largest.count == LargeFiles.most, "50,000 small files are all counted, and add up to what a plain walk finds")
    check((times.max() ?? 9) < 1 && (times.min() ?? 9) < walking, "it is quick on a big tree: under a second, and quicker than asking for each file in turn")
    check(LargeFiles.grouped(50_000) == "50,000" && LargeFiles.grouped(999) == "999" && LargeFiles.grouped(1_234_567) == "1,234,567", "numbers are written with commas between the thousands")
}

// MARK: Text to Speech

import AVFoundation

private func checkSpeak() {
    section("Text to Speech")
    let files = FileManager.default
    let folder = scratch.appendingPathComponent("speech", isDirectory: true)
    /// The loudest moment in a sound file, from 0 to 1, and how much of it is louder than a murmur.
    func loudness(_ url: URL) -> (peak: Float, share: Double) {
        guard let file = try? AVAudioFile(forReading: url), let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil
        else { return (0, 0) }
        let samples = Speak.samples(buffer).map { abs($0) }
        return (samples.max() ?? 0, Double(samples.filter { $0 > 0.02 }.count) / Double(max(samples.count, 1)))
    }

    // The voices.
    let voices = Speak.voices(), languages = Speak.languages()
    print("     \(voices.count) voices in \(languages.count) languages; the usual one is \(Speak.usual()?.title ?? "none") (\(Speak.usual()?.language ?? ""))")
    guard let voice = Speak.usual() else {
        check(false, "this Mac has a voice to speak with")
        return
    }
    check(!voices.isEmpty && voices.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty && !$0.language.isEmpty } && Set(voices.map(\.id)).count == voices.count && voices.contains(voice),
          "every installed voice has a name and a language, and the usual one is among them")
    check(languages.flatMap(\.voices).count == voices.count && languages.allSatisfy { group in !group.name.isEmpty && group.voices.allSatisfy { $0.language == group.id } }
        && languages.map(\.name) == languages.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending },
        "the voices are grouped by language, each voice once, the languages in the order of the alphabet")
    check(languages.first { $0.id == voice.language }?.voices.first == voice && languages.allSatisfy { $0.voices.first == Speak.usual(for: $0.id) },
          "in each language the voice macOS itself would use comes first")

    // Saving without playing.
    let short = "Hello there.", long = "Hello there. This is a much longer thing to say, with three sentences in it. It should take several times as long to play."
    let brief = try? Speak.save(short, voice: voice.id, into: folder), full = try? Speak.save(long, voice: voice.id, into: folder)
    if let brief, let full {
        let quiet = loudness(brief.file), loud = loudness(full.file)
        print(String(format: "     %@: %.2f s, %@, loudest %.2f, %.0f%% of it sound. %@: %.2f s, %@, loudest %.2f", brief.file.lastPathComponent, brief.seconds, Bytes.text(brief.file.bytes),
                     quiet.peak, quiet.share * 100, full.file.lastPathComponent, full.seconds, Bytes.text(full.file.bytes), loud.peak))
        check(brief.file.lastPathComponent == "Hello there.m4a" && full.file.lastPathComponent == "Hello there. This is a much longer thing.m4a" && brief.file.deletingLastPathComponent().path == folder.path,
              "speech is saved in the folder given, named after its first words")
        check(quiet.peak > 0.2 && quiet.share > 0.3 && loud.peak > 0.2 && loud.share > 0.3, "a saved file is not silent: read back, most of it is sound")
        check(full.seconds > brief.seconds * 4 && abs(playingTime(full.file) - full.seconds) < 0.15 && abs(playingTime(brief.file) - brief.seconds) < 0.15 && hasSound(full.file),
              "its playing time grows with the text, and is the time the file really plays")
        let again = try? Speak.save(short, voice: voice.id, into: folder)
        check(again?.file.lastPathComponent == "Hello there 2.m4a" && files.fileExists(atPath: brief.file.path), "saving the same words again makes a second file and leaves the first")

        // AIFF, and the speeds.
        let plain = try? Speak.save(long, voice: voice.id, kind: .aiff, into: folder)
        let kind = plain.flatMap { try? AVAudioFile(forReading: $0.file) }?.fileFormat.settings[AVFormatIDKey] as? UInt32
        check(plain?.file.pathExtension == "aiff" && kind == kAudioFormatLinearPCM && abs((plain?.seconds ?? 0) - full.seconds) < 0.05 && (plain?.file.bytes ?? 0) > full.file.bytes * 2
            && plain.map { loudness($0.file).peak > 0.2 } == true, "AIFF holds the same speech, unsqueezed")
        let slow = try? Speak.save(long, voice: voice.id, speed: 0.5, into: folder), fast = try? Speak.save(long, voice: voice.id, speed: 2, into: folder)
        print(String(format: "     at half speed %.2f s, at the usual speed %.2f s, at double speed %.2f s", slow?.seconds ?? 0, full.seconds, fast?.seconds ?? 0))
        check((slow?.seconds ?? 0) > full.seconds * 1.4 && (fast?.seconds ?? 99) < full.seconds * 0.7 && fast.map { loudness($0.file).peak > 0.2 } == true, "slower speech plays longer and faster speech shorter")
        check(Speak.rate(for: 1) == 0.5 && Speak.rate(for: 0.5) == 0 && abs(Speak.rate(for: 2) - 2.0 / 3) < 0.001 && Speak.rate(for: 9) == Speak.rate(for: 2), "speeds are turned into what macOS calls them, and kept within what is offered")

        // Another voice says it differently.
        if let other = voices.first(where: { $0.language == voice.language && $0.id != voice.id && !$0.novelty }) {
            let said = try? Speak.save(long, voice: other.id, into: folder)
            print(String(format: "     %@ takes %.2f s over it", other.title, said?.seconds ?? 0))
            check(said != nil && said.map { loudness($0.file).peak > 0.1 } == true && said.flatMap { try? Data(contentsOf: $0.file) } != (try? Data(contentsOf: full.file)), "another voice of the same language makes a different file")
        }

        // The shape of the sound, for drawing it.
        let shape = try? Speak.shape(long, voice: voice.id)
        let bars = shape?.bars(48) ?? []
        check(shape.map { abs($0.seconds - full.seconds) < 0.05 && $0.levels.count > 100 && ($0.levels.max() ?? 0) > 0.05 } == true && bars.count == 48 && bars.max() == 1
            && (bars.min() ?? 1) < 0.5 && bars.allSatisfy { (0...1).contains($0) },
            "the loudness of the speech from start to end is worked out without playing it, as long as the saved file")
        let fewer = Speak.Shape(levels: [0.2, 0.4, 0.1, 0.1], seconds: 1).bars(2)
        check(Speak.Shape().bars(10) == Array(repeating: 0, count: 10) && Speak.Shape(levels: [0.5, 0.25], seconds: 1).bars(4) == [1, 1, 0.5, 0.5]
            && fewer.count == 2 && fewer[0] == 1 && abs(fewer[1] - 1.0 / 3) < 0.001, "and is spread over as many bars as there is room for, the loudest at full height")
    } else {
        check(false, "speech is saved as a sound file")
    }

    // A long text is spoken to the end. macOS makes it in stretches, with a pause between them
    // that looks like the end.
    let sentence = "The quick brown fox jumps over the lazy dog. "
    let one = try? Speak.shape(sentence, voice: voice.id), thirty = try? Speak.shape(String(repeating: sentence, count: 30), voice: voice.id)
    print(String(format: "     one sentence %.2f s, thirty of them %.2f s", one?.seconds ?? 0, thirty?.seconds ?? 0))
    check((thirty?.seconds ?? 0) > (one?.seconds ?? 99) * 25, "a long text is spoken to its end, not to its first pause")

    // Failures and stopping.
    func refusal(_ text: String, _ id: String) -> String {
        do { _ = try Speak.save(text, voice: id, into: folder); return "" } catch { return error.localizedDescription }
    }
    let before = (try? files.contentsOfDirectory(atPath: folder.path))?.count
    check(refusal("  \n ", voice.id) == "Type something to say first." && refusal("Hello", "no.such.voice") == "That voice is not on this Mac.", "no words, and a voice that is not installed, are refused in plain words")
    var asked = 0, halted = false
    do {
        _ = try Speak.save(String(repeating: sentence, count: 400), voice: voice.id, into: folder, stopped: { asked += 1; return asked > 30 })
    } catch { halted = error is Stopped }
    check(halted && (try? files.contentsOfDirectory(atPath: folder.path))?.count == before, "saving can be stopped part of the way, and none of these leaves a file behind")
    check(Speak.name(for: "\n  What's this/that: a \"test\"?\nSecond line") == "What's thisthat a test" && Speak.name(for: "?!") == "Speech" && Speak.name(for: " \n") == "Speech"
        && Speak.name(for: String(repeating: "word ", count: 30)).count <= 40, "a file is named after the first words, without the marks a name cannot have")

    // Playing aloud is never tried here. What can be shown in silence: it refuses what saving refuses.
    let player = Speak.Player()
    var refused = false
    do { try player.play(" ", voice: voice.id) } catch { refused = true }
    player.stop()
    check(refused && !player.isPlaying, "asked to say nothing, the player refuses and stays quiet")
}

// MARK: Eject Disks and Disk Speed Test

/// Runs hdiutil and gives back what it printed, or nil if it failed.
private func hdiutil(_ arguments: [String]) -> String? {
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return nil }
    let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return process.terminationStatus == 0 ? printed : nil
}

/// A path with every link in it followed, as the system writes the places disks are joined on.
private func real(_ url: URL) -> String {
    guard let path = realpath(url.path, nil) else { return url.path }
    defer { free(path) }
    return String(cString: path)
}

/// How much of a file the system is holding in memory, from 0 to 1. Less than 0 if it cannot tell.
private func held(_ file: URL) -> Double {
    let handle = open(file.path, O_RDONLY)
    guard handle >= 0 else { return -1 }
    defer { close(handle) }
    var status = stat()
    guard fstat(handle, &status) == 0, status.st_size > 0 else { return -1 }
    let length = Int(status.st_size), page = Int(getpagesize())
    guard let map = mmap(nil, length, PROT_READ, MAP_SHARED, handle, 0), map != MAP_FAILED else { return -1 }
    defer { munmap(map, length) }
    var pages = [CChar](repeating: 0, count: (length + page - 1) / page)
    guard mincore(map, length, &pages) == 0 else { return -1 }
    return Double(pages.filter { $0 & 1 != 0 }.count) / Double(pages.count)
}

/// A small disk for the checks to eject and to measure: a disk image inside scratch, joined on
/// inside scratch too, and hidden from the Finder. It is the only disk the checks ever hand to
/// anything that ejects or writes.
private final class CheckDisk {
    let image: URL, place: URL

    init?(_ name: String, megabytes: Int = 8) {
        let folder = scratch.appendingPathComponent("disks", isDirectory: true)
        image = folder.appendingPathComponent(name + ".dmg")
        place = folder.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        guard hdiutil(["create", "-size", "\(megabytes)m", "-fs", "HFS+", "-volname", name, image.path]) != nil, attach() else { return nil }
    }

    @discardableResult func attach() -> Bool {
        hdiutil(["attach", image.path, "-nobrowse", "-mountpoint", place.path]) != nil && Disks.isMounted(place)
    }

    /// Lets go of the disk if it is still joined on. Called at the end of every check that made one.
    func detach() {
        if Disks.isMounted(place) { _ = hdiutil(["detach", place.path, "-force"]) }
    }

    /// The disk as the engine lists it, hidden volumes included.
    var listed: Disks.Disk? { Disks.list(hidden: true).first { real($0.url) == real(place) } }

    /// Whether macOS still has the image attached at all, joined on or not.
    var attached: Bool { hdiutil(["info"])?.contains(real(image)) ?? true }
}

private func checkDisks() {
    section("Eject Disks")
    let files = FileManager.default

    // Reading only. Nothing here is ever ejected but the small disk image made further down.
    let all = Disks.list(hidden: true), shown = Disks.list()
    let fixed = (files.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey], options: []) ?? []).filter {
        let values = try? $0.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey])
        return values?.volumeIsInternal == true && values?.volumeIsEjectable != true && values?.volumeIsRemovable != true
    }
    func tally(_ disks: [Disks.Disk]) -> String {
        Dictionary(grouping: disks, by: \.title).map { "\($0.value.count) × \($0.key)" }.sorted().joined(separator: ", ")
    }
    print("     the Finder's disks that can be ejected: \(shown.isEmpty ? "none" : tally(shown)); with the hidden ones: \(all.isEmpty ? "none" : tally(all))")
    check(Disks.read(URL(fileURLWithPath: "/")) == nil && !all.contains { $0.url.path == "/" || $0.url.path.hasPrefix("/System/") }, "the startup disk is not among the disks that can be ejected")
    check(!fixed.isEmpty && fixed.allSatisfy { volume in Disks.read(volume) == nil && !all.contains { real($0.url) == real(volume) } }, "nor is any of the \(fixed.count) volumes inside this Mac")
    check(Disks.read(scratch) == nil && Disks.read(scratch.appendingPathComponent("no such disk")) == nil && Disks.read(URL(fileURLWithPath: "/dev")) == nil
        && Disks.read(URL(fileURLWithPath: "/System/Volumes/Data/home")) == nil, "a folder, a place that is not there, and the places the system makes up for itself are not disks")
    check(Set(shown.map(\.url)).isSubset(of: Set(all.map(\.url))) && all.allSatisfy { !$0.name.isEmpty && !$0.title.isEmpty && $0.full >= 0 && $0.full <= 1 && ($0.kind == .network || $0.total > 0) },
          "every disk listed has a name, a kind and a size, and those the Finder shows are among them")

    // The words, with no disk needed.
    check(Disks.lit(0, of: 24) == 0 && Disks.lit(0.001, of: 24) == 1 && Disks.lit(0.5, of: 24) == 12 && Disks.lit(0.99, of: 24) == 23 && Disks.lit(1, of: 24) == 24 && Disks.lit(0.5, of: 0) == 0,
          "the bar of dots lights one dot for anything at all, and its last only for a disk with no room left")
    check(Disks.isCardReader("Apple SDXC Reader") && Disks.isCardReader("Generic USB3.0 Card Reader") && Disks.isCardReader("SD/MMC") && !Disks.isCardReader("SanDisk Extreme Pro")
        && !Disks.isCardReader("Corsair EX400U"), "a card reader is known by its name, and a drive that only sounds like one is not taken for it")
    let busy = NSError(domain: NSCocoaErrorDomain, code: 769, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSMachErrorDomain, code: 49168)])
    let mine = NSError(domain: NSCocoaErrorDomain, code: 769, userInfo: [NSFileManagerUnmountDissentingProcessIdentifierErrorKey: NSNumber(value: getpid())])
    let me = ProcessInfo.processInfo.processName
    print("     this program is called: \(Disks.program(getpid()))")
    check(Disks.reason(busy, for: "Backup") == "Backup is in use. Close what is open on it, then eject again."
        && Disks.reason(NSError(domain: NSCocoaErrorDomain, code: 1), for: "Backup") == "Backup could not be ejected. macOS did not say why."
        && Disks.reason(mine, for: "Backup").hasPrefix("Backup is in use by \(me)") && Disks.reason(mine, for: "Backup").hasSuffix(". Close what it has open there, then eject again.")
        && Disks.program(1) == "launchd", "a disk that will not go is explained in plain words, with the name of the program using it when macOS gives one")

    // A disk of the checks' own.
    guard let disk = CheckDisk("Dotbelt Check Disk") else {
        check(false, "a small disk image is made and joined on for the checks")
        return
    }
    defer { disk.detach() }
    /// Ejecting goes through these two, which hand over the checks' own disk and nothing else.
    func own(_ found: Disks.Disk) -> Bool { real(found.url) == real(disk.place) && real(found.url).hasPrefix(real(scratch) + "/") }
    func eject(_ found: Disks.Disk) -> String? {
        guard own(found) else { return "not the checks' own disk" }
        do { try Disks.eject(found); return nil } catch { return error.localizedDescription }
    }
    func ejectAll(_ found: [Disks.Disk]) -> [(disk: Disks.Disk, reason: String)]? {
        found.allSatisfy(own) ? Disks.ejectAll(found) : nil
    }

    guard let found = disk.listed else {
        check(false, "the disk image is listed among the disks that can be ejected")
        return
    }
    print("     \(found.name): \(found.title), \(found.format), \(Bytes.text(found.total)), \(Bytes.text(found.used)) used")
    check(found.name == "Dotbelt Check Disk" && found.kind == .image && found.title == "Disk image" && found.format == "Mac OS Extended" && found.total > 7_000_000 && found.total <= 8_388_608
        && found.free > 0 && found.free < found.total && found.full > 0 && found.full < 0.2 && found.maker.isEmpty,
        "a disk image is listed as one, with its name, its layout, its size and how full it is")
    check(!Disks.list().contains { real($0.url) == real(disk.place) } && !all.contains { real($0.url) == real(disk.place) }, "it is left out of the usual list, as everything the Finder hides is")
    let cargo = disk.place.appendingPathComponent("cargo.bin")
    try? Data(repeating: 3, count: 3_000_000).write(to: cargo)
    let fuller = disk.listed
    check(fuller.map { $0.used - found.used >= 3_000_000 && $0.used - found.used < 3_200_000 && $0.full > 0.36 && $0.full < 0.6 } == true, "with three megabytes put on it, it reads that much fuller")

    // In use: it says so and by whom, and stays.
    let held = try? FileHandle(forReadingFrom: cargo)
    let refusal = eject(found) ?? ""
    print("     \(refusal)")
    check(held != nil && refusal.hasPrefix("Dotbelt Check Disk is in use by \(me)") && Disks.isMounted(disk.place) && cargo.bytes == 3_000_000 && disk.listed != nil,
          "while a file on it is held open it will not eject: the reason names the program holding it, and the disk and the file stay")
    let stuck = ejectAll([found])
    check(stuck?.count == 1 && stuck?.first?.disk == found && stuck?.first?.reason == refusal && Disks.isMounted(disk.place), "Eject All gives it back as one that would not go, with the same reason")

    // Let go of, it ejects.
    try? held?.close()
    check(eject(found) == nil && !Disks.isMounted(disk.place) && disk.listed == nil && !files.fileExists(atPath: cargo.path) && !disk.attached,
          "once the file is closed it ejects: nothing is joined on there any more, it is out of the list, and macOS has let go of the image itself")
    check(eject(found) == "Dotbelt Check Disk is no longer connected." && ejectAll([found])?.isEmpty == true, "ejecting what has already gone says it is no longer connected, and Eject All counts it as gone")
    check(Disks.list().map(\.url) == shown.map(\.url), "every disk the Finder shows is still there, as before")

    // Eject All with something to do.
    if disk.attach(), let again = disk.listed, real(again.url) == real(disk.place) {
        check(ejectAll([again])?.isEmpty == true && !Disks.isMounted(disk.place) && !disk.attached, "joined on again, Eject All ejects it")
    } else {
        check(false, "the disk image is joined on a second time")
    }
}

private func checkDiskSpeed() {
    section("Disk Speed Test")
    let files = FileManager.default
    let folder = scratch.appendingPathComponent("speed", isDirectory: true)
    try? files.createDirectory(at: folder, withIntermediateDirectories: true)
    try? Data("keep".utf8).write(to: folder.appendingPathComponent("keep.txt"))
    func inside(_ folder: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    func refusal(_ folder: URL, _ bytes: Int64) -> String {
        do { _ = try DiskSpeed.run(in: folder, bytes: bytes); return "" } catch { return error.localizedDescription }
    }

    // A real run, small.
    let bytes: Int64 = 48_000_000, pieces = Int((bytes + Int64(DiskSpeed.piece) - 1) / Int64(DiskSpeed.piece))
    var moments: [DiskSpeed.Moment] = [], during: [String] = [], size: Int64 = 0, kept = (written: -1.0, read: -1.0)
    let reading = try? DiskSpeed.run(in: folder, bytes: bytes, progress: { moment in
        // While reading, the file is there, whole, in a hidden folder of its own.
        if moment.step == .reading, during.isEmpty {
            during = inside(folder)
            size = during.first { $0.hasPrefix(DiskSpeed.folderName) }.map { folder.appendingPathComponent($0).appendingPathComponent("test.bin").bytes } ?? 0
        }
        // How much of it the Mac has kept in memory: once it is all written, and once it is all read.
        if moment.step == .reading, let home = inside(folder).first(where: { $0.hasPrefix(DiskSpeed.folderName) }), moments.last?.step == .writing || moment.done == 1 {
            let share = held(folder.appendingPathComponent(home).appendingPathComponent("test.bin"))
            if moment.done == 1 { kept.read = share } else { kept.written = share }
        }
        moments.append(moment)
    })
    print(String(format: "     %@ on the scratch folder: written at %.0f MB a second, read at %.0f MB a second", Bytes.text(bytes), reading?.write ?? 0, reading?.read ?? 0))
    check(reading.map { $0.write > 1 && $0.write < 100_000 && $0.read > 1 && $0.read < 100_000 } == true, "a 48 MB file is written and read back, and both speeds are sensible")
    check(during.count == 2 && during[0].hasPrefix(".Dotbelt Speed Test ") && during[1] == "keep.txt" && size == bytes, "while it runs the file sits in a hidden folder there, at its full size")
    check(inside(folder) == ["keep.txt"] && (try? String(contentsOf: folder.appendingPathComponent("keep.txt"), encoding: .utf8)) == "keep", "afterwards the file and its folder are gone, and what was in the folder already is untouched")
    // The same measure on a file written the ordinary way, to show that it can tell.
    let usual = folder.appendingPathComponent("usual.bin")
    try? Data(repeating: 5, count: 16_000_000).write(to: usual)
    let ordinary = held(usual)
    try? files.removeItem(at: usual)
    print(String(format: "     held in memory: %.0f%% of the test file once written, %.0f%% once read back; %.0f%% of a file written the ordinary way", kept.written * 100, kept.read * 100, ordinary * 100))
    check(ordinary > 0.9 && kept.written >= 0 && kept.written < 0.15 && kept.read >= 0 && kept.read < 0.15, "the Mac keeps none of the test file in memory, written or read: the cache is off for it, so it is the disk that is timed")
    let writing = moments.filter { $0.step == .writing }, readingBack = moments.filter { $0.step == .reading }
    check(writing.count == pieces && readingBack.count == pieces && moments.prefix(pieces).allSatisfy { $0.step == .writing } && writing.last?.done == 1 && readingBack.last?.done == 1
        && zip(writing, writing.dropFirst()).allSatisfy { $0.done < $1.done } && moments.allSatisfy { $0.speed > 0 && $0.latest > 0 && $0.speed.isFinite && $0.latest.isFinite },
        "it tells how far along it is after each of its \(pieces) pieces: writing first, then reading, each to the end, with a speed every time")

    // Stopped while writing and while reading.
    var asked = 0, halted = false
    do { _ = try DiskSpeed.run(in: folder, bytes: bytes, stopped: { asked += 1; return asked > 4 }) } catch { halted = error is Stopped }
    check(halted && asked == 5 && inside(folder) == ["keep.txt"], "stopped part of the way through writing, it ends and leaves nothing behind")
    var reached = false
    halted = false
    do { _ = try DiskSpeed.run(in: folder, bytes: bytes, progress: { if $0.step == .reading, $0.done > 0.3 { reached = true } }, stopped: { reached }) } catch { halted = error is Stopped }
    check(halted && reached && inside(folder) == ["keep.txt"], "stopped part of the way through reading, the same")

    // Too little room: refused before anything is written.
    check(DiskSpeed.margin(capacity: 2_000_000_000_000) == 1_000_000_000 && DiskSpeed.margin(capacity: 8_000_000) == 800_000
        && DiskSpeed.fits(256_000_000, free: 1_256_000_000, capacity: 2_000_000_000_000) && !DiskSpeed.fits(256_000_000, free: 1_255_999_999, capacity: 2_000_000_000_000)
        && DiskSpeed.fits(4_000_000, free: 4_800_000, capacity: 8_000_000) && !DiskSpeed.fits(4_000_000, free: 4_700_000, capacity: 8_000_000) && !DiskSpeed.fits(0, free: 1 << 40, capacity: 1 << 41),
        "the room a test needs is its file and a gigabyte besides, or a tenth of a disk too small for that")
    if let room = DiskSpeed.room(at: folder) {
        let began = Date()
        let words = refusal(folder, room.free - DiskSpeed.margin(capacity: room.capacity) / 2), took = Date().timeIntervalSince(began)
        print("     \(words)")
        check(words.hasPrefix("There is not enough room on ") && words.contains(" to spare, and ") && words.hasSuffix(" is free.") && took < 1 && inside(folder) == ["keep.txt"],
              "a file that would leave less than the margin on this disk is refused at once, in plain words, and nothing is written")
    } else {
        check(false, "the room on the scratch disk can be read")
    }

    // A disk of eight megabytes: too small for sixteen, large enough for four.
    if let disk = CheckDisk("Dotbelt Speed Disk") {
        defer { disk.detach() }
        func clean() -> Bool { !inside(disk.place).contains { $0.hasPrefix(DiskSpeed.folderName) } }
        let before = disk.listed?.free ?? 0
        let words = refusal(disk.place, 16_000_000)
        print("     \(words)")
        check(words.hasPrefix("There is not enough room on Dotbelt Speed Disk for this test. It needs 16 MB and ") && clean() && disk.listed?.free == before, "a 16 MB test on an 8 MB disk is refused, and nothing is written to it")
        var most: Int64 = 0
        let small = try? DiskSpeed.run(in: disk.place, bytes: 4_000_000, progress: { _ in most = max(most, before - (disk.listed?.free ?? before)) })
        print(String(format: "     4 MB on the disk image: written at %.0f MB a second, read at %.0f MB a second", small?.write ?? 0, small?.read ?? 0))
        check(small.map { $0.write > 0.5 && $0.read > 0.5 && $0.write.isFinite && $0.read.isFinite } == true && most >= 4_000_000 && clean() && abs((disk.listed?.free ?? 0) - before) < 100_000,
              "a 4 MB test fits and runs on it: the room is taken while it runs and given back when it ends")
    } else {
        check(false, "a small disk image is made for the speed test")
    }

    // What cannot be written to.
    let locked = scratch.appendingPathComponent("speed-locked", isDirectory: true)
    try? files.createDirectory(at: locked, withIntermediateDirectories: true)
    try? files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
    let barred = refusal(locked, 8_000_000)
    try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
    check(barred == "Dotbelt may not write in speed-locked. Choose another folder." && inside(locked).isEmpty
        && refusal(folder.appendingPathComponent("keep.txt"), 8_000_000) == "keep.txt is not a folder." && refusal(scratch.appendingPathComponent("nowhere"), 8_000_000) == "nowhere is not a folder."
        && inside(folder) == ["keep.txt"], "a folder that may not be written in, a file, and a folder that is not there are each refused in plain words")
    // What a test left behind when the app was quit under it is cleared away by the next one there.
    let littered = scratch.appendingPathComponent("speed-left", isDirectory: true)
    let dead = littered.appendingPathComponent(DiskSpeed.folderName + "dead0000", isDirectory: true), other = littered.appendingPathComponent(DiskSpeed.folderName + "notes", isDirectory: true)
    try? files.createDirectory(at: dead, withIntermediateDirectories: true)
    try? files.createDirectory(at: other, withIntermediateDirectories: true)
    try? Data(repeating: 1, count: 1_000_000).write(to: dead.appendingPathComponent("test.bin"))
    try? Data("mine".utf8).write(to: other.appendingPathComponent("readme.txt"))
    let swept = try? DiskSpeed.run(in: littered, bytes: 8_000_000)
    check(swept != nil && inside(littered) == [other.lastPathComponent] && inside(other) == ["readme.txt"], "a test file left by a run that was cut short is removed by the next run there, and a folder that only shares the name is left alone")
    check(DiskSpeed.short(2847.3) == "2847" && DiskSpeed.short(94.56) == "94.6" && DiskSpeed.short(7.251) == "7.25" && DiskSpeed.sizes.map(\.name) == ["256 MB", "1 GB", "4 GB"]
        && DiskSpeed.sizes.map(\.bytes) == [256_000_000, 1_000_000_000, 4_000_000_000], "speeds are written short, and the sizes on offer are 256 MB, 1 GB and 4 GB")
}

// MARK: Record Audio

/// Sound as a microphone hands it over: a note of `pitch`, in pieces of 1,024 samples, each timed
/// from `start` on. `whole` gives whole numbers of 16 bits instead of fractions.
private func handedOver(seconds: Double, rate: Double, channels: Int, pitch: Double, start: Double, whole: Bool = false, level: Double = 0.4) -> [CMSampleBuffer] {
    let each = whole ? 2 : 4
    var layout = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: (whole ? kAudioFormatFlagIsSignedInteger : kAudioFormatFlagIsFloat) | kAudioFormatFlagIsPacked,
        mBytesPerPacket: UInt32(each * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(each * channels),
        mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(each * 8), mReserved: 0
    )
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(
        allocator: kCFAllocatorDefault, asbd: &layout, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
        formatDescriptionOut: &format
    )
    guard let format else { return [] }
    let total = Int(seconds * rate), first = CMTime(seconds: start, preferredTimescale: CMTimeScale(rate))
    var pieces: [CMSampleBuffer] = [], done = 0
    while done < total {
        let count = min(1024, total - done)
        var bytes = [UInt8](repeating: 0, count: count * channels * each)
        bytes.withUnsafeMutableBytes { raw in
            for index in 0..<count {
                let value = sin(Double(done + index) * 2 * .pi * pitch / rate) * level
                for channel in 0..<channels {
                    let at = (index * channels + channel) * each
                    if whole { raw.storeBytes(of: Int16(value * 32767), toByteOffset: at, as: Int16.self) } else { raw.storeBytes(of: Float(value), toByteOffset: at, as: Float.self) }
                }
            }
        }
        var block: CMBlockBuffer?, piece: CMSampleBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        guard let block else { break }
        CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count)
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: first + CMTime(value: CMTimeValue(done), timescale: CMTimeScale(rate)), packetDescriptions: nil, sampleBufferOut: &piece
        )
        guard let piece else { break }
        pieces.append(piece)
        done += count
    }
    return pieces
}

func checkRecorder() {
    section("Record Audio")
    let files = FileManager.default
    let folder = scratch.appendingPathComponent("recorded", isDirectory: true)
    /// What a sound file holds: how it is stored, its rate and channels, how loud it is, and the note
    /// it plays, counted from how often its wave swings from low to high.
    func heard(_ url: URL) -> (kind: UInt32, rate: Double, channels: Int, level: Double, pitch: Double) {
        guard let file = try? AVAudioFile(forReading: url), let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData
        else { return (0, 0, 0, 0, 0) }
        let samples = UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        var squares = 0.0, swings = 0, low = false
        for sample in samples {
            squares += Double(sample * sample)
            if sample < -0.05 { low = true } else if sample > 0.05, low { low = false; swings += 1 }
        }
        let kind = file.fileFormat.settings[AVFormatIDKey] as? UInt32 ?? 0
        return (kind, file.fileFormat.sampleRate, Int(file.fileFormat.channelCount), (squares / Double(max(samples.count, 1))).squareRoot(), Double(swings) / (Double(samples.count) / file.processingFormat.sampleRate))
    }

    // Names and the clock.
    let zone = TimeZone(identifier: "America/Winnipeg")!, moment = Date(timeIntervalSince1970: 1_794_800_412)
    check(Recorder.name(at: moment, in: zone) == "Audio 2026-11-15 22.40.12", "a recording is named after the moment it began: \(Recorder.name(at: moment, in: zone))")
    let place = Recorder.place(in: folder, at: moment, in: zone)
    try? files.createDirectory(at: folder, withIntermediateDirectories: true)
    try? Data("taken".utf8).write(to: place)
    let next = Recorder.place(in: folder, at: moment, in: zone)
    try? Data("taken".utf8).write(to: next)
    check(place.lastPathComponent == "Audio 2026-11-15 22.40.12.m4a" && next.lastPathComponent == "Audio 2026-11-15 22.40.12 2.m4a"
        && Recorder.place(in: folder, at: moment, in: zone).lastPathComponent == "Audio 2026-11-15 22.40.12 3.m4a" && place.deletingLastPathComponent().path == folder.path,
          "it goes in the folder given, as an M4A, and never takes the name of a file that is there")

    // Sound handed over is written into an M4A, and the clock counts what has gone in.
    let file = Recorder.place(in: folder, at: Date(timeIntervalSince1970: 1_794_800_500), in: zone)
    let tape = Recorder.Tape(to: file)
    // A microphone's clock does not start at nought: these pieces are timed from 12,345 seconds on.
    let pieces = handedOver(seconds: 3, rate: 44100, channels: 1, pitch: 440, start: 12345.678)
    check(pieces.count == 130 && tape.seconds == 0 && Recording.clock(tape.seconds) == "0:00" && !files.fileExists(atPath: file.path), "before anything is handed over the clock reads 0:00 and there is no file")
    var readings: [Double] = []
    for (index, piece) in pieces.enumerated() {
        tape.add(piece)
        if index == 43 || index == 86 { readings.append(tape.seconds) }
    }
    check(readings.count == 2 && abs(readings[0] - 44.0 * 1024 / 44100) < 0.001 && abs(readings[1] - 87.0 * 1024 / 44100) < 0.001 && abs(tape.seconds - 3) < 0.001 && Recording.clock(tape.seconds) == "0:03",
          "the clock counts the sound as it goes in: \(readings.map { String(format: "%.2f", $0) }), then \(Recording.clock(tape.seconds))")
    let length = tape.finish()
    let made = heard(file)
    print(String(format: "     %@: %.3f s, %@, plays %.3f s, rate %.0f, %d channel, level %.3f, note %.1f", file.lastPathComponent, length ?? -1, Bytes.text(file.bytes), playingTime(file), made.rate, made.channels, made.level, made.pitch))
    check(length.map { abs($0 - 3) < 0.001 } == true && abs(playingTime(file) - 3) < 0.03 && hasSound(file), "finished, the file plays for as long as the clock said")
    check(made.kind == kAudioFormatMPEG4AAC && made.rate == 44100 && made.channels == 1 && abs(made.pitch - 440) < 3 && abs(made.level - 0.283) < 0.03, "it is an M4A of AAC holding the very note handed over, as loud as it was")
    check(!tape.add(pieces[0]) && abs(playingTime(file) - 3) < 0.03, "nothing more is taken once it is finished")

    // Other microphones: two channels, 48,000 samples a second, whole numbers, and a slow one.
    func record(_ name: String, seconds: Double, rate: Double, channels: Int, pitch: Double, whole: Bool = false) -> (file: URL, length: Double?) {
        let file = folder.appendingPathComponent(name)
        try? files.removeItem(at: file)
        let tape = Recorder.Tape(to: file)
        for piece in handedOver(seconds: seconds, rate: rate, channels: channels, pitch: pitch, start: 5, whole: whole) { tape.add(piece) }
        return (file, tape.finish())
    }
    let stereo = record("stereo.m4a", seconds: 2, rate: 48000, channels: 2, pitch: 660, whole: true), wide = heard(stereo.file)
    check(stereo.length.map { abs($0 - 2) < 0.001 } == true && wide.rate == 48000 && wide.channels == 2 && abs(wide.pitch - 660) < 3 && abs(playingTime(stereo.file) - 2) < 0.03,
          "two channels at 48,000 samples a second, as whole numbers, are saved as they came")
    let slow = record("headset.m4a", seconds: 2, rate: 16000, channels: 1, pitch: 330), thin = heard(slow.file)
    print(String(format: "     a 16,000 a second microphone: saved at %.0f, plays %.3f s, note %.1f", thin.rate, playingTime(slow.file), thin.pitch))
    check(slow.length.map { abs($0 - 2) < 0.001 } == true && thin.rate == 44100 && abs(thin.pitch - 330) < 3 && abs(playingTime(slow.file) - 2) < 0.03, "a headset's slower sound is brought to a rate AAC is at home with, at the same pitch and length")
    let forms = [Recorder.form(rate: 44100, channels: 1), Recorder.form(rate: 96000, channels: 2), Recorder.form(rate: 8000, channels: 6)]
    check(forms.map { $0[AVSampleRateKey] as? Int } == [44100, 48000, 44100] && forms.map { $0[AVNumberOfChannelsKey] as? Int } == [1, 2, 2] && forms.map { $0[AVEncoderBitRateKey] as? Int } == [96000, 192_000, 192_000],
          "one channel is saved at 96 kbps and two at 192, never more than two")

    // Nothing handed over, and a place that cannot be written to.
    let empty = folder.appendingPathComponent("empty.m4a"), none = Recorder.Tape(to: empty)
    check(none.finish() == nil && !files.fileExists(atPath: empty.path) && none.seconds == 0, "with nothing handed over, no file is made")
    let blocked = Recorder.Tape(to: place)
    let refused = blocked.add(pieces[0])
    check(!refused && blocked.failed && blocked.finish() == nil && (try? String(contentsOf: place, encoding: .utf8)) == "taken", "a file that is already there is never written over")

    // How loud a take was, for drawing it.
    check(Recorder.share(Levels.floor) == 0 && Recorder.share(0) == 1 && Recorder.share(-30) == 0.5 && Recorder.share(-200) == 0 && Recorder.share(6) == 1, "loudness becomes a height: nothing at the floor, half way at minus 30 decibels, full at the top")
    let take = [0.1, 0.9, 0.2, 0.2, 0.5, 0.4]
    let three = Recorder.bars(take, 3)
    check(three.count == 3 && abs(three[0] - 0.9) < 1e-9 && abs(three[1] - 0.36) < 1e-9 && abs(three[2] - 0.81) < 1e-9 && Recorder.bars(take, 6) == take
        && Recorder.bars([0.3, 0.6], 4) == [0.3, 0.3, 0.6, 0.6] && Recorder.bars([], 3) == [0, 0, 0] && Recorder.bars([0, 0], 3) == [0, 0, 0] && Recorder.bars(take, 0).isEmpty,
          "a take's loudness is spread over as many bars as there is room for: each the usual loudness of its stretch, the tallest as tall as the loudest moment")
}

// MARK: Ask a Document

import CoreText
import PDFKit

/// A made-up annual report. Each page is its paragraphs, the first a heading, and every fact sits on
/// one page only.
private let reportPages: [[String]] = [
    ["Harbour Lane Bakery", "Annual Report 2031", "Prepared for the owners by the manager's office. Port Ellery, 14 February 2032."],
    ["The new shop",
     "Harbour Lane Bakery opened its third shop on 3 March 2031, on Quay Street in Port Ellery. Fitting it out cost 184,000 pounds, which was 9,000 pounds under the budget the owners had agreed.",
     "Marta Okonjo is the manager of the Quay Street shop. She had managed the Market Square shop since 2024, and Tomas Reyes was promoted to manage Market Square in her place.",
     "In its first ten months the Quay Street shop served about 310 customers a day, a little more than had been hoped for."],
    ["Sales",
     "Sales for the year came to 1,420,000 pounds, up 18 percent on 2030. Bread made up 46 percent of sales, cakes 31 percent and coffee the remaining 23 percent.",
     "The best single day was 21 December, when the three shops together took 14,300 pounds. The quietest week was the second week of February, when snow closed the Hill Road shop for two days.",
     "Sourdough loaves were again the best seller, at about 2,900 loaves a week across the three shops."],
    ["People",
     "The bakery now employs 37 people, of whom 12 are bakers. Staff turnover fell from 22 percent to 15 percent over the year.",
     "In April the owners raised the starting wage to 13.50 pounds an hour. Two apprentices, trained together with Port Ellery College, finished their first year and both have been offered permanent jobs.",
     "Rosa Lindqvist, the head baker, completed twenty years with the bakery in August."],
    ["Costs",
     "Flour prices rose by 11 percent over the year. In September the bakery switched its main flour supplier from Northgate Mills to Calder and Sons, which saves about 6,500 pounds a year.",
     "Electricity cost 58,000 pounds, a rise of 4,000 pounds, mostly because of the new ovens on Quay Street. Rent for the three shops together was 96,000 pounds, the same as the year before."],
    ["Equipment",
     "Two deck ovens were bought from Hallam Engineering for 42,000 pounds and installed at Quay Street before it opened.",
     "In June the old delivery van was replaced with an electric one. The old van was sold for 3,800 pounds. The electric van covers about 70 miles a day and is charged overnight at the Hill Road shop."],
    ["Customers",
     "The loyalty card, introduced in 2029, now has 6,200 members. In October the bakery asked 480 customers what they thought of it, and 91 percent said they would recommend it to a friend.",
     "The most common complaint was the lunchtime queue at the Market Square shop. A second till will be added there in the spring."],
    ["Food safety and waste",
     "All three shops were inspected by the council in May and again in October, and each kept the top hygiene rating of 5.",
     "Unsold bread is given to the Ellery Food Bank at the end of each day. In 2031 that came to 4.1 tonnes. Waste sent to landfill fell by 12 percent."],
    ["Looking ahead",
     "The owners, Priya Nair and Daniel Whitcombe, plan to open a fourth shop in 2033, but only if the Quay Street shop makes a profit in its second year. They have set aside 60,000 pounds towards it.",
     "No dividend was paid in 2031. The owners chose to keep the money in the business."],
    ["Notes",
     "The accounts for the year were audited by Fenwick and Lowe. The next annual report is due in February 2033.",
     "Questions about this report can be sent to the manager's office at 14 Harbour Lane, Port Ellery."],
]

/// A page of monthly notes for the report's appendix: plenty of numbers that answer nothing asked.
private func reportMonth(_ index: Int) -> [String] {
    let month = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][index % 12]
    let weather = ["cold and wet", "snowy", "mild", "bright", "warm", "hot", "hot and dry", "stormy", "mild and windy", "wet", "foggy", "frosty"][index % 12]
    return ["Appendix: \(month)\(index >= 12 ? " \(2019 + index / 12)" : "")",
            "In \(month) the three shops baked \(11_200 + index * 137) loaves and \(3_050 + index * 61) cakes, and poured \(5_400 + index * 93) cups of coffee. The ovens were serviced on the \(index % 20 + 4)th of the month.",
            "The weather in \(month) was \(weather), and the \(["Market Square", "Hill Road", "Quay Street"][index % 3]) shop was the busiest of the three. \(["A school visit", "A baking class", "A charity bake sale", "A tasting evening"][index % 4]) was held on the \(index % 17 + 11)th."]
}

/// A PDF set as print: each page holds its paragraphs, the first as a heading.
private func printedPDF(_ name: String, pages: [[String]]) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(url as CFURL, mediaBox: &box, nil)!
    for paragraphs in pages {
        context.beginPDFPage(nil)
        let text = NSMutableAttributedString()
        for (index, paragraph) in paragraphs.enumerated() {
            let heading = index == 0
            text.append(NSAttributedString(string: paragraph + "\n" + (heading ? "" : "\n"), attributes: [
                .font: CTFontCreateWithName((heading ? "Helvetica-Bold" : "Helvetica") as CFString, heading ? 20 : 12, nil),
            ]))
        }
        let frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0), CGPath(rect: box.insetBy(dx: 72, dy: 72), transform: nil), nil
        )
        CTFrameDraw(frame, context)
        context.endPDFPage()
    }
    context.closePDF()
    return url
}

private func checkAsking() {
    section("Ask a Document")
    func refusal(_ url: URL) -> String {
        do { _ = try Asking.open(url); return "" } catch { return error.localizedDescription }
    }

    // Taking a document apart.
    let pages = reportPages + (0..<12).map(reportMonth)
    let file = printedPDF("report.pdf", pages: pages)
    let before = try? Data(contentsOf: file)
    guard let report = try? Asking.open(file) else {
        check(false, "the made-up report opens")
        return
    }
    print("     the report: \(report.size), \(report.passages.count) passages of \(report.passages.map(\.text.count).min() ?? 0) to \(report.passages.map(\.text.count).max() ?? 0) letters")
    print("     page 3 reads: \(report.passages.filter { $0.place == 3 }.map(\.text.debugDescription).joined(separator: " + "))")
    check(report.name == "report.pdf" && report.paged && report.length == 22 && report.size == "22 pages" && report.passages.count >= 22 && Set(report.passages.map(\.place)) == Set(1...22),
          "the report is taken apart into passages, some from every one of its 22 pages")
    let squeezed = { (text: String) in text.filter { !$0.isWhitespace } }
    check(report.passages.allSatisfy { passage in squeezed(pages[passage.place - 1].joined()).contains(squeezed(passage.text)) }
        && pages.indices.allSatisfy { page in squeezed(report.passages.filter { $0.place == page + 1 }.map(\.text).joined()) == squeezed(pages[page].joined()) },
          "every passage remembers the page it is on, and the passages of a page are all of its words, in order")
    check(report.passages.allSatisfy { $0.text.count <= Asking.widest } && report.passages.first { $0.place == 3 }?.text.hasPrefix("Sales\nSales for the year came to 1,420,000 pounds") == true
        && report.label(report.passages[0]) == "Page 1", "a passage is a few sentences long, and a heading stays with what follows it")
    let column = "The committee met on Tuesday to discuss the bud-\nget for the coming year, and after a long debate\nit agreed to raise spending.\nRoads\nThe coast road is to be mended before the win-\nter, at a cost of 40,000 pounds.\n\nA last line."
    check(Asking.paragraphs(ofPage: column) == ["The committee met on Tuesday to discuss the budget for the coming year, and after a long debate it agreed to raise spending.", "Roads", "The coast road is to be mended before the winter, at a cost of 40,000 pounds.", "A last line."],
          "the lines of a printed page are put back into paragraphs, and a word broken over two lines is mended")
    let long = (1...60).map { "Sentence number \($0) of a very long paragraph says a little more than the one before it." }.joined(separator: " ")
    let cut = Asking.gather([("Heading", 4), (long, 4), ("A short one.", 9)])
    check(cut.count > 5 && cut.allSatisfy { $0.text.count <= Asking.widest } && cut[0].text.hasPrefix("Heading\nSentence number 1 ") && cut.dropLast().allSatisfy { $0.place == 4 && $0.text.hasSuffix("before it.") }
        && cut.map(\.text).joined(separator: " ").replacingOccurrences(of: "\n", with: " ") == "Heading " + long + " A short one.", "a paragraph too long for one passage is cut where its sentences end, with nothing lost")

    // A text file has lines where a PDF has pages.
    let written = pages.map { $0.joined(separator: "\n\n") }.joined(separator: "\n\n\n")
    let notes = Fixture.text("report.txt", written + "\n")
    let lines = written.components(separatedBy: "\n")
    if let plain = try? Asking.open(notes) {
        let wage = plain.passages.first { $0.text.contains("13.50 pounds an hour") }
        print("     as a text file: \(plain.size), \(plain.passages.count) passages; the starting wage is in the one at \(wage.map(plain.label) ?? "none")")
        check(!plain.paged && plain.length == lines.count && plain.size == "\(lines.count) lines" && plain.passages.allSatisfy { passage in passage.text.hasPrefix(lines[passage.place - 1]) }
            && wage.map { plain.label($0) } == "Line \(wage?.place ?? 0)", "a text file is taken apart the same way, and each passage remembers the line it starts on")
    } else {
        check(false, "a text file opens")
    }
    let rich = Fixture.folder.appendingPathComponent("report.rtf")
    try? NSAttributedString(string: written).rtf(from: NSRange(location: 0, length: (written as NSString).length), documentAttributes: [:])?.write(to: rich)
    let latin = Fixture.folder.appendingPathComponent("latin.txt")
    try? "Le café coûte 3 euros à la boulangerie.\n".data(using: .isoLatin1)?.write(to: latin)
    check((try? Asking.open(rich))?.passages.contains { $0.text.contains("13.50 pounds an hour") } == true && (try? Asking.open(latin))?.passages.first?.text == "Le café coûte 3 euros à la boulangerie.",
          "rich text is read as its words, and an old text file that is not UTF-8 is still read")

    // What cannot be asked about is refused plainly.
    let locked = Fixture.pdf("locked.pdf", pages: 2, password: "secret"), scan = Fixture.pdf("scan.pdf", pages: 2, picture: true, words: { _ in "" })
    let photo = Fixture.photo("not-a-document.jpg", width: 200, height: 150), hollow = Fixture.text("hollow.txt", " \n\n")
    print("     refusals: \(refusal(locked)) | \(refusal(scan)) | \(refusal(photo)) | \(refusal(hollow))")
    check(refusal(locked) == "locked.pdf needs a password. Unlock it first.", "a locked PDF is refused plainly")
    check(refusal(scan) == "scan.pdf has no words in it that can be read. If it is a scan, Make Searchable can read it first.", "a scan with no words in it is refused plainly")
    check(refusal(photo) == "not-a-document.jpg is not a PDF or a text file." && refusal(hollow) == "hollow.txt has no words in it." && refusal(Fixture.folder) == "fixtures is not a file that can be opened."
        && refusal(Fixture.folder.appendingPathComponent("gone.pdf")) == "gone.pdf is not a file that can be opened.", "and so are a picture, an empty file, a folder and a file that is not there")

    // Finding the passages nearest a question. Each of these is answered on one page only.
    let asked: [(String, Int)] = [
        ("How much did it cost to fit out the Quay Street shop?", 2), ("Who manages the Quay Street shop?", 2), ("What was the best day of the year for sales?", 3),
        ("How many bakers work there?", 4), ("Which supplier does the bakery buy flour from now?", 5), ("Will there be a fourth shop?", 9),
        ("What is the starting wage?", 4), ("How much were sales and what share was coffee?", 3), ("What did the electricity bill come to?", 5),
        ("How many staff does the company have?", 4), ("Who owns the business?", 9), ("What were the takings just before Christmas?", 3), ("Did shareholders get a payout?", 9),
        ("How much money has been saved for the next branch?", 9), ("What does the workforce get paid per hour?", 4), ("How big was revenue?", 3), ("Who audited the accounts?", 10),
        ("What hygiene rating did the shops get?", 8), ("How many people hold a loyalty card?", 7), ("What happened to the old van?", 6), ("Where were the ovens bought?", 6),
        ("How much bread went to charity?", 8), ("What do customers complain about?", 7), ("How long has the head baker been with the firm?", 4), ("How much is the rent?", 5),
        ("When did the third shop open?", 2),
    ]
    let began = Date()
    let ranks = asked.map { question, page -> Int in
        let near = Asking.nearness(of: question, in: report)
        let order = near.indices.sorted { near[$0] != near[$1] ? near[$0] > near[$1] : $0 < $1 }
        return (order.firstIndex { report.passages[$0].place == page } ?? 99) + 1
    }
    print(String(format: "     the right page among %d passages, for %d questions: first for %d, in the nearest four for %d, in the nearest eight for %d (%.2f s for all)",
                 report.passages.count, asked.count, ranks.filter { $0 == 1 }.count, ranks.filter { $0 <= 4 }.count, ranks.filter { $0 <= 8 }.count, Date().timeIntervalSince(began)))
    check(ranks.allSatisfy { $0 <= 5 } && ranks.filter { $0 == 1 }.count >= asked.count * 3 / 4, "the passage with the answer is among the few handed to the model for every question, and the very nearest for most")
    let near = Asking.nearest("What is the starting wage?", in: report, count: 3), none = Asking.nearness(of: "?!", in: report)
    check(near.count == 3 && near[0].place == 4 && near[0].text.contains("13.50") && none.allSatisfy { $0 == 0 } && Asking.nearness(of: "What is the starting wage?", in: report).allSatisfy { (0...1).contains($0) },
          "the nearest come first, and nearness runs from 0 to 1")

    // What the model is given, and what is made of what it writes. No model is needed for these.
    let pair = [report.passages.first { $0.place == 2 }!, report.passages.last { $0.place == 2 }!, report.passages.first { $0.place == 4 }!]
    let given = Asking.prompt("What is the starting wage?", read: pair, paged: true)
    check(given.hasPrefix("[page 2]\nThe new shop\n") && given.components(separatedBy: "[page 2]").count == 2 && given.contains("\n\n[page 4]\nPeople\n") && given.hasSuffix("\nQuestion: What is the starting wage?")
        && Asking.rules(paged: true).contains("using only what the passages say") && Asking.rules(paged: true).contains("\"Pages: none\"") && Asking.rules(paged: false).contains("\"Lines: none\""),
          "the passages go to the model under their page numbers, with the rule to answer from them alone and to say when they do not")
    let good = Asking.understand("The starting wage is 13.50 pounds an hour.\nPages: 4", read: pair), silent = Asking.understand("The document does not say who that is.\nPages: none", read: pair)
    let outside = Asking.understand("The capital of France is Paris.\nPages: none", read: pair), unnamed = Asking.understand("The new shop is on Quay Street in Port Ellery.", read: pair)
    let wrong = Asking.understand("The bakery employs 37 people, of whom 12 are bakers.\n\nPages: 99", read: pair), both = Asking.understand("It opened on 3 March 2031.\npages: [2], [4]", read: pair)
    check(good.found && good.text == "The starting wage is 13.50 pounds an hour." && good.sources == [pair[2]] && good.read == pair && both.sources == pair && both.text == "It opened on 3 March 2031.",
          "an answer is its sentences and the passages on the pages it names")
    check(!silent.found && silent.text == "The document does not say who that is." && silent.sources.isEmpty && !outside.found && outside.text == Asking.silent && outside.sources.isEmpty,
          "an answer that names no page was not taken from the document, and counts as none")
    check(unnamed.found && unnamed.sources == [pair[0]] && wrong.found && wrong.sources == [pair[2]], "where it names no page it was given, the passage that shares most words with the answer is shown")
    check(Asking.shown("It cost 184,000 pounds.\nPag") == "It cost 184,000 pounds." && Asking.shown("It cost 184,000 pounds.\nPages: 2") == "It cost 184,000 pounds." && Asking.shown("It cost") == "It cost"
        && Asking.shown("On page 2: it cost 184,000 pounds.") == "On page 2: it cost 184,000 pounds.", "while the answer is being written, the line that names the pages is kept out of sight")
    var blank = ""
    do { _ = try Asking.answer("  ", about: report) } catch { blank = error.localizedDescription }
    check(blank == "Type a question first.", "no question is refused plainly")

    // The model itself.
    if let missing = Asking.missing {
        var refused = ""
        do { _ = try Asking.answer("What is the starting wage?", about: report) } catch { refused = error.localizedDescription }
        check(refused == missing, "with no language model on this Mac it says why in a sentence")
        print("     NOT CHECKED: no question is answered here: \(missing)")
        return
    }
    // Each question is asked three times: the model's words can differ, the facts must not.
    let known: [(question: String, fact: String, page: Int)] = [
        ("How much did it cost to fit out the Quay Street shop?", "184,000", 2), ("What is the starting wage?", "13.50", 4), ("Who audited the accounts?", "Fenwick and Lowe", 10),
        ("How much bread was given to the food bank?", "4.1", 8), ("Which supplier does the bakery buy its flour from now?", "Calder", 5), ("How many members does the loyalty card have?", "6,200", 7),
    ]
    var times: [Double] = []
    for (question, fact, page) in known {
        var answers: [Asking.Answer] = []
        for _ in 0..<3 {
            let start = Date()
            if let answer = try? Asking.answer(question, about: report) { answers.append(answer) }
            times.append(Date().timeIntervalSince(start))
        }
        print("     \(question) → \(answers.first?.text ?? "nothing") [\(answers.first?.sources.map { report.label($0) }.joined(separator: ", ") ?? "")]")
        check(answers.count == 3 && answers.allSatisfy { $0.found && $0.text.contains(fact) && !$0.sources.isEmpty && $0.sources.allSatisfy { $0.place == page } && [5, 8].contains($0.read.count) && !$0.text.lowercased().contains("pages:") },
              "three times running the answer has the fact (\(fact)) and names the page it is on (page \(page))")
    }
    for question in ["Who is the head of marketing?", "What is the bakery's telephone number?", "What is the capital of France?"] {
        var answers: [Asking.Answer] = []
        for _ in 0..<3 {
            let start = Date()
            if let answer = try? Asking.answer(question, about: report) { answers.append(answer) }
            times.append(Date().timeIntervalSince(start))
        }
        print("     \(question) → \(answers.first?.text ?? "nothing")")
        check(answers.count == 3 && answers.allSatisfy { !$0.found && $0.sources.isEmpty && $0.text.hasPrefix("The document does not say") && !$0.text.contains("Paris") },
              "three times running a question the report cannot answer is said to be unanswered, with no page named")
    }
    print(String(format: "     %d answers took %.1f s each on average, %.1f s at most", times.count, times.reduce(0, +) / Double(times.count), times.max() ?? 0))

    // The answer comes a little at a time, and can be given up.
    var parts: [String] = []
    let lock = NSLock()
    let whole = try? Asking.answer("Will there be a fourth shop?", about: report, partly: { part in
        lock.lock()
        parts.append(part)
        lock.unlock()
    })
    check(whole?.found == true && whole?.text.contains("2033") == true && parts.count > 3 && parts.last == whole?.text && zip(parts, parts.dropFirst()).allSatisfy { $1.count >= $0.count || $1 == whole?.text }
        && whole?.sources.allSatisfy { $0.place == 9 } == true, "the answer is handed over as it is written, a little more each time (\(parts.count) times)")
    var halted = false, calls = 0
    let start = Date()
    do { _ = try Asking.answer("How many people work at the bakery?", about: report, stopped: { calls += 1; return calls > 3 }) } catch { halted = error is Stopped }
    let gaveUp = Date().timeIntervalSince(start)
    check(halted && gaveUp < 1, "stopped, it gives up at once (\(String(format: "%.2f", gaveUp)) s)")

    // A text file answers with the line.
    if let plain = try? Asking.open(notes), let answer = try? Asking.answer("What is the starting wage?", about: plain) {
        print("     from the text file: \(answer.text) [\(answer.sources.map { plain.label($0) }.joined(separator: ", "))]")
        check(answer.found && answer.text.contains("13.50") && answer.sources.count == 1 && answer.sources[0].text.contains("13.50 pounds an hour"), "asked of the text file, the answer names the line its passage starts on")
    } else {
        check(false, "the text file answers")
    }

    // A long document: three hundred pages of monthly notes round the report.
    let thick = printedPDF("thick.pdf", pages: (0..<150).map(reportMonth) + reportPages + (150..<290).map(reportMonth))
    var opened: Asking.Document?
    let openTook = { () -> Double in let start = Date(); opened = try? Asking.open(thick); return Date().timeIntervalSince(start) }()
    if let book = opened {
        let start = Date()
        let answer = try? Asking.answer("Who audited the accounts?", about: book)
        print(String(format: "     %d pages, %d passages: opened in %.1f s, and asked in %.1f s: %@ [%@]", book.length, book.passages.count, openTook, Date().timeIntervalSince(start), answer?.text ?? "nothing", answer?.sources.map { book.label($0) }.joined(separator: ", ") ?? ""))
        check(book.length == 300 && answer?.found == true && answer?.text.contains("Fenwick and Lowe") == true && answer?.sources.allSatisfy { $0.place == 160 } == true && answer?.sources.isEmpty == false,
              "in a document of 300 pages the answer is still found, on the right page")
    } else {
        check(false, "a long document opens")
    }
    check((try? Data(contentsOf: file)) == before && before != nil, "the document it was given is unchanged")
}

// MARK: Keep Awake and Focus Timer

/// Set for a second copy of the check program, which only keeps the Mac awake under the name given.
let holdAwakeKey = "DOTBELT_CHECK_HOLD_AWAKE"

/// What that second copy does: asks the Mac to stay awake, says so, and waits to be stopped. It goes
/// by itself after a minute at the latest, and touches no files.
func holdAwakeIfAsked() {
    guard let reason = ProcessInfo.processInfo.environment[holdAwakeKey] else { return }
    let awake = Awake(reason: reason)
    print(awake.start(minutes: nil, screen: false) ? "held" : "refused")
    fflush(stdout)
    sleep(60)
    exit(0)
}

/// Lets the main thread carry on with its own work, as it does in the app, until `done` or the time is up.
private func spin(_ seconds: Double, until done: () -> Bool) {
    let limit = Date().addingTimeInterval(seconds)
    while !done(), Date() < limit { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
}

private extension Awake {
    /// This program's own request to stay awake under a name, as macOS has it: what kind it is, and
    /// after how many seconds macOS will end it by itself (0 for never). Nil when there is none.
    /// Other programs' requests are not looked at.
    static func request(_ reason: String) -> (kind: String, seconds: Double)? {
        var all: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess, let held = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        guard let mine = held[NSNumber(value: getpid())]?.first(where: { $0["AssertName"] as? String == reason }) else { return nil }
        let ends = mine["TimeoutAction"] as? String == "TimeoutActionRelease" ? (mine["TimeoutSeconds"] as? NSNumber)?.doubleValue ?? 0 : 0
        return (mine["AssertType"] as? String ?? "", ends)
    }

    /// What `pmset -g assertions` prints.
    static func printed() -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "assertions"]
        process.standardOutput = pipe
        try? process.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return text
    }
}
