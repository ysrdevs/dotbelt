// Checks for finding what an app leaves behind, and what starts with the Mac.
//
// Everything is looked for in a made-up Mac inside the scratch folder: made-up apps, a made-up Library
// and made-up launch folders. What they bin goes to a folder in the scratch folder, never to the real Trash.

import Foundation

/// A made-up Mac: folders for apps, a Library of the person's own, one for everyone, and macOS itself.
private struct MadeUpMac {
    let root: URL

    var applications: URL { root.appendingPathComponent("Applications", isDirectory: true) }
    var library: URL { root.appendingPathComponent("Library", isDirectory: true) }
    var shared: URL { root.appendingPathComponent("Shared Library", isDirectory: true) }
    var receipts: URL { root.appendingPathComponent("receipts", isDirectory: true) }
    var system: URL { root.appendingPathComponent("System", isDirectory: true) }

    var places: Uninstall.Places {
        Uninstall.Places(applications: [applications], library: library, shared: shared, receipts: receipts, system: system)
    }

    init(_ name: String) {
        root = scratch.appendingPathComponent(name, isDirectory: true)
        for folder in [applications, library, shared, receipts, system.appendingPathComponent("Applications")] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    /// An app with a details file and a small program inside. `inside` is the folder it goes in.
    @discardableResult
    func app(_ name: String, id: String?, inside: URL? = nil, calledInside: String? = nil) -> URL {
        let url = (inside ?? applications).appendingPathComponent(name + ".app", isDirectory: true)
        bundle(url, id: id, name: calledInside)
        file(url.appendingPathComponent("Contents/MacOS/" + name), bytes: 4000)
        return url
    }

    /// The bare bones of an app or of a part of one.
    func bundle(_ url: URL, id: String?, name: String? = nil) {
        var info: [String: Any] = ["CFBundlePackageType": "APPL"]
        if let id { info["CFBundleIdentifier"] = id }
        if let name { info["CFBundleName"] = name }
        try? FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        (info as NSDictionary).write(to: url.appendingPathComponent("Contents/Info.plist"), atomically: true)
    }

    /// A file of `bytes` bytes.
    @discardableResult
    func file(_ url: URL, bytes: Int = 100) -> URL {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(repeating: 0x2E, count: bytes).write(to: url)
        return url
    }

    /// Things in the made-up Mac, by their place in it. A name ending in "/" is a folder with two
    /// files in it, 1000 and 500 bytes; anything else is a file of 100 bytes.
    func put(_ paths: [String]) {
        for path in paths {
            let url = root.appendingPathComponent(path)
            if path.hasSuffix("/") {
                file(url.appendingPathComponent("one"), bytes: 1000)
                file(url.appendingPathComponent("deeper/two"), bytes: 500)
            } else {
                file(url)
            }
        }
    }

    /// A launch file that runs `program`.
    @discardableResult
    func launcher(_ path: String, _ program: [String], _ more: [String: Any] = [:], binary: Bool = false) -> URL {
        let url = root.appendingPathComponent(path)
        var plist: [String: Any] = ["Label": url.deletingPathExtension().lastPathComponent, "ProgramArguments": program]
        for (key, value) in more { plist[key] = value }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? PropertyListSerialization.data(fromPropertyList: plist, format: binary ? .binary : .xml, options: 0).write(to: url)
        return url
    }

    /// Where the things of a plan are, by their place in the made-up Mac, without the app itself.
    func leftovers(_ plan: Uninstall.Plan?) -> Set<String> {
        Set((plan?.leftovers ?? []).map { String($0.url.path.dropFirst(root.path.count + 1)) })
    }

    func here(_ path: String) -> Bool {
        var info = stat()
        return lstat(root.appendingPathComponent(path).path, &info) == 0
    }
}

/// Lets a folder be written to or not. Used to stand in for folders only an administrator may change.
private func lock(_ url: URL, _ locked: Bool) {
    try? FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: url.path)
}

func checkApps() {
    section("Uninstall Apps and Login Items")
    checkShelf(ScreensShelf.tools.filter { ["uninstall-apps", "login-items"].contains($0.info.id) }, .mac)
    check(ScreensShelf.tools.filter { ["uninstall-apps", "login-items"].contains($0.info.id) }.count == 2, "both tools are on the shelf")
    var binned = 0

    // Uninstall Apps: what is found, and what is left alone
    do {
        let mac = MadeUpMac("apps-found")
        let notes = mac.app("Notes", id: "com.example.app")
        let pro = mac.app("Notes Pro", id: "com.example.app2")
        let helper = mac.app("Notes Helper", id: "com.example.app.helper", inside: mac.applications.appendingPathComponent("Utilities"))
        let apple = mac.app("Movie Maker", id: "com.apple.moviemaker")
        let bare = mac.app("Plain", id: nil)
        let tinker = mac.app("Tinker", id: "com.tinker")
        mac.put(["Applications/Read Me/", "Applications/notes.txt", "Applications/.Hidden.app/Contents/Info.plist"])
        // Parts of Notes: one named for it, one borrowed from somebody else.
        mac.bundle(notes.appendingPathComponent("Contents/PlugIns/Share.appex"), id: "com.example.app.share")
        mac.bundle(notes.appendingPathComponent("Contents/Helpers/Updater.app"), id: "org.elsewhere.updater")
        // An app that is part of macOS, and a way to it from the Applications folder.
        let browser = mac.app("Browser", id: "com.apple.browser", inside: mac.system.appendingPathComponent("Applications"))
        try? FileManager.default.createSymbolicLink(at: mac.applications.appendingPathComponent("Browser.app"), withDestinationURL: browser)

        let mine = [
            "Library/Application Support/Notes/", "Library/Application Support/com.example.app/",
            "Library/Caches/com.example.app/", "Library/Caches/com.example.app.ShipIt/", "Library/Caches/Notes/",
            "Library/Preferences/com.example.app.plist", "Library/Preferences/ByHost/com.example.app.0A1B2C3D.plist",
            "Library/Saved Application State/com.example.app.savedState/", "Library/HTTPStorages/com.example.app/",
            "Library/HTTPStorages/com.example.app.binarycookies", "Library/WebKit/com.example.app/",
            "Library/Cookies/com.example.app.binarycookies", "Library/Logs/Notes/", "Library/Application Scripts/com.example.app/",
            "Library/LaunchAgents/com.example.app.agent.plist", "Library/LaunchAgents/org.elsewhere.opener.plist",
            "Library/Containers/com.example.app/", "Library/Containers/com.example.app.share/",
            "Library/Group Containers/group.com.example.app/",
            "Shared Library/Application Support/Notes/", "Shared Library/Preferences/com.example.app.plist",
            "Shared Library/LaunchDaemons/com.example.app.daemon.plist", "Shared Library/LaunchAgents/com.example.app.tray.plist",
            "Shared Library/PrivilegedHelperTools/com.example.app.tool", "receipts/com.example.app.bom", "receipts/com.example.app.plist",
        ]
        let pros = [
            "Library/Application Support/Notes Pro/", "Library/Application Support/com.example.app2/", "Library/Caches/com.example.app2/",
            "Library/Caches/Notes Pro/", "Library/Preferences/com.example.app2.plist",
            "Library/Preferences/ByHost/com.example.app2.0A1B2C3D.plist", "Library/Saved Application State/com.example.app2.savedState/",
            "Library/Logs/Notes Pro/", "Library/Application Scripts/com.example.app2/", "Library/LaunchAgents/org.elsewhere.other.plist",
            "Library/Containers/com.example.app2/", "Library/Group Containers/group.com.example.app2/",
            "Shared Library/Application Support/Notes Pro/", "Shared Library/LaunchDaemons/com.example.app2.daemon.plist",
            "receipts/com.example.app2.bom",
        ]
        let helpers = [
            "Library/Application Support/Notes Helper/", "Library/Caches/com.example.app.helper/",
            "Library/Preferences/com.example.app.helper.plist", "Library/LaunchAgents/com.example.app.helper.plist",
            "Shared Library/PrivilegedHelperTools/com.example.app.helper",
        ]
        // Things that look close and are nobody's here.
        let nobodys = [
            "Library/Application Support/My Notes Backup/", "Library/Application Support/Notes 2/", "Library/Caches/NotesPro/",
            "Library/Preferences/com.example.application.plist", "Library/Preferences/xcom.example.app.plist",
            "Library/Preferences/com.example.app-beta.plist", "Library/Preferences/Notes.plist", "Library/Logs/Notes.log",
            "Library/Containers/org.elsewhere.updater/", "Library/Application Support/Plain/", "Library/Application Support/Movie Maker/",
            "Library/Fonts/com.example.app/", "Library/com.example.app/", "Shared Library/Application Support/com.apple.moviemaker/",
        ]
        let tinkers = [
            "Library/Application Support/Tinker/", "Library/Caches/com.tinker/", "Library/Preferences/com.tinker.plist",
            "Library/Saved Application State/com.tinker.savedState/",
        ]
        mac.put(mine + pros + helpers + nobodys + tinkers + [
            "Library/Caches/com.apple.moviemaker/", "Library/Caches/com.tinker.Other/", "Library/Preferences/com.tinker.other.plist",
        ])
        // Launch files are told apart by what they run as well as by their names.
        mac.launcher("Library/LaunchAgents/com.example.app.agent.plist", ["/usr/bin/true"])
        mac.launcher("Library/LaunchAgents/com.example.app.helper.plist", ["/usr/bin/true"])
        mac.launcher("Library/LaunchAgents/org.elsewhere.opener.plist", ["/bin/sh", notes.appendingPathComponent("Contents/MacOS/Notes").path])
        mac.launcher("Library/LaunchAgents/org.elsewhere.other.plist", [pro.appendingPathComponent("Contents/MacOS/Notes Pro").path], binary: true)
        func tidy(_ paths: [String]) -> Set<String> { Set(paths.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }) }

        let offered = Uninstall.apps(mac.places)
        check(offered.map(\.name) == ["Movie Maker", "Notes", "Notes Helper", "Notes Pro", "Plain", "Tinker"], "the apps in the Applications folder and one folder down are listed by name (\(offered.count))")
        check(offered.first { $0.name == "Notes" }?.identifier == "com.example.app" && offered.contains { $0.name == "Plain" && $0.identifier == nil }, "each app's identifier is read, and an app without one is still listed")
        check(!offered.contains { $0.name == "Browser" } && (try? Uninstall.plan(for: browser, in: mac.places)) == nil
            && (try? Uninstall.plan(for: mac.applications.appendingPathComponent("Browser.app"), in: mac.places)) == nil,
            "an app that is part of macOS is not offered and cannot be planned for, even by a way round")
        check((try? Uninstall.plan(for: mac.applications.appendingPathComponent("Read Me"), in: mac.places)) == nil
            && (try? Uninstall.plan(for: mac.applications.appendingPathComponent("notes.txt"), in: mac.places)) == nil
            && (try? Uninstall.plan(for: mac.applications.appendingPathComponent("Gone.app"), in: mac.places)) == nil,
            "a folder, a file and an app that is not there are refused")

        let plan = try? Uninstall.plan(for: notes, in: mac.places)
        let found = mac.leftovers(plan)
        print("     Notes: \(found.count) leftovers found among \(mine.count + pros.count + helpers.count + nobodys.count) things")
        check(found == tidy(mine), "everything named for the app's identifier or exactly for the app is found (\(found.count) of \(mine.count))")
        if found != tidy(mine) { print("     missed \(tidy(mine).subtracting(found).sorted()), wrongly took \(found.subtracting(tidy(mine)).sorted())") }
        check(found.isDisjoint(with: tidy(pros)), "nothing of com.example.app2 or of Notes Pro is taken for com.example.app or Notes")
        check(found.isDisjoint(with: tidy(helpers)), "nothing of com.example.app.helper, an app of its own, is taken")
        check(found.isDisjoint(with: tidy(nobodys)), "a name that merely contains the app's, and folders nobody looks in, are left alone")
        check(found.contains("Library/LaunchAgents/org.elsewhere.opener.plist") && !found.contains("Library/LaunchAgents/org.elsewhere.other.plist"),
            "a launch file under another name is the app's when it runs a program inside the app, and only then")
        check(found.contains("Library/Containers/com.example.app.share") && !found.contains("Library/Containers/org.elsewhere.updater"),
            "the container of a part named for the app is found, and that of a borrowed part is not")

        let first = plan?.items.first
        let inside = (FileManager.default.subpaths(atPath: notes.path) ?? []).reduce(Int64(0)) { total, path in
            let attributes = try? FileManager.default.attributesOfItem(atPath: notes.appendingPathComponent(path).path)
            return attributes?[.type] as? FileAttributeType == .typeRegular ? total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0) : total
        }
        check(first?.kind == .app && first?.url == notes && first?.bytes == inside && inside > 4000, "the app itself comes first, with its size (\(inside) bytes)")
        func item(_ path: String) -> Uninstall.Item? { plan?.items.first { $0.url.path == mac.root.appendingPathComponent(path).path } }
        check(item("Library/Caches/com.example.app")?.bytes == 1500 && item("Library/Preferences/com.example.app.plist")?.bytes == 100,
            "a folder is measured with everything in it, and a file by itself")
        check(item("Library/Containers/com.example.app")?.bytes == nil && item("Library/Group Containers/group.com.example.app")?.bytes == nil,
            "containers are found by name alone and never looked into")
        let kinds: [(String, Uninstall.Item.Kind)] = [
            ("Library/Application Support/Notes", .support), ("Library/Caches/Notes", .caches), ("Library/Preferences/com.example.app.plist", .settings),
            ("Library/Saved Application State/com.example.app.savedState", .state), ("Library/Cookies/com.example.app.binarycookies", .web),
            ("Library/Logs/Notes", .logs), ("Library/Containers/com.example.app", .container), ("Library/LaunchAgents/com.example.app.agent.plist", .background),
            ("Shared Library/PrivilegedHelperTools/com.example.app.tool", .helper), ("receipts/com.example.app.bom", .receipt),
        ]
        check(kinds.allSatisfy { item($0.0)?.kind == $0.1 }, "each leftover is said to be what it is: caches, settings, logs and so on")
        check(plan?.items.allSatisfy(\.movable) == true, "everything in folders this account can change is marked as movable")

        let proFound = mac.leftovers(try? Uninstall.plan(for: pro, in: mac.places))
        check(proFound == tidy(pros), "Notes Pro gets its own things and none of Notes's (\(proFound.count))")
        let helperFound = mac.leftovers(try? Uninstall.plan(for: helper, in: mac.places))
        check(helperFound == tidy(helpers), "the helper app gets its own things and none of the app it is named after (\(helperFound.count))")
        let appleFound = mac.leftovers(try? Uninstall.plan(for: apple, in: mac.places))
        check(appleFound == ["Library/Caches/com.apple.moviemaker"], "one of Apple's apps is matched by identifier only, and only in the person's Library")
        let tinkerFound = mac.leftovers(try? Uninstall.plan(for: tinker, in: mac.places))
        check(tinkerFound == tidy(tinkers), "an app whose identifier is only its maker's address gets what is plainly its own, not the maker's other things (\(tinkerFound.count))")
        let barePlan = try? Uninstall.plan(for: bare, in: mac.places)
        check(barePlan?.items.count == 1 && barePlan?.items.first?.kind == .app, "an app with no identifier is offered alone, with nothing guessed")

        // The same Mac, seen differently.
        var builtIn = mac.places
        builtIn.system = mac.root.appendingPathComponent("Other System")
        mac.app("Notes", id: "com.apple.Notes", inside: builtIn.system!.appendingPathComponent("Applications"))
        let wary = mac.leftovers(try? Uninstall.plan(for: notes, in: builtIn))
        check(wary == tidy(mine).filter { !$0.hasSuffix("/Notes") } && wary.count == mine.count - 4,
            "when an app that comes with macOS has the same name, nothing is taken by name (\(wary.count))")

        var twice = mac.places
        twice.applications.append(mac.root.appendingPathComponent("More Applications"))
        mac.app("Notes copy", id: "com.example.app", inside: twice.applications[1])
        let shared = try? Uninstall.plan(for: notes, in: twice)
        check(shared?.shares == true && shared?.items.count == 1, "with a second copy of the app installed, only the app is offered and its files stay")

        var elsewhere = mac.places
        elsewhere.whereabouts = { $0 == "com.example.app.ShipIt" ? mac.root.appendingPathComponent("Volumes/Other/ShipIt.app") : nil }
        let left = mac.leftovers(try? Uninstall.plan(for: notes, in: elsewhere))
        elsewhere.whereabouts = { $0 == "com.example.app.ShipIt" ? notes.appendingPathComponent("Contents/Frameworks/ShipIt.app") : nil }
        let kept = mac.leftovers(try? Uninstall.plan(for: notes, in: elsewhere))
        check(left == tidy(mine).subtracting(["Library/Caches/com.example.app.ShipIt"]) && kept == tidy(mine),
            "what is named for an app kept somewhere else is left for it, unless that app is a part of this one")

        // With no app of that name on the Mac, what is named com.example.app.helper is a part of com.example.app.
        var alone = mac.places
        alone.applications = [mac.root.appendingPathComponent("No Applications")]
        let whole = mac.leftovers(try? Uninstall.plan(for: notes, in: alone))
        check(whole == tidy(mine).union(tidy(helpers).filter { $0.contains("com.example.app.helper") }),
            "with no helper app installed, things named for the identifier and more count as parts of the app, and names stay exact (\(whole.count))")
        check(Set(plan?.items.map(\.url.path) ?? []).count == plan?.items.count, "nothing is listed twice")

        mac.bundle(mac.root.appendingPathComponent("Phone/Pocket.app/WrappedBundle"), id: "com.example.pocket")
        try? FileManager.default.moveItem(
            at: mac.root.appendingPathComponent("Phone/Pocket.app/WrappedBundle/Contents/Info.plist"),
            to: mac.root.appendingPathComponent("Phone/Pocket.app/WrappedBundle/Info.plist")
        )
        check(Uninstall.app(at: mac.root.appendingPathComponent("Phone/Pocket.app"))?.identifier == "com.example.pocket",
            "an iPhone app's identifier is read from where such apps keep it")

        let real = Uninstall.Places.real
        check(real.applications.map(\.path) == ["/Applications", NSHomeDirectory() + "/Applications"] && real.library.path == NSHomeDirectory() + "/Library"
            && real.shared?.path == "/Library" && real.system?.path == "/System", "in the app, the places are the usual ones")
    }

    // Uninstall Apps: moving to the Trash
    do {
        let mac = MadeUpMac("apps-binned")
        let app = mac.app("Dotbelt Check", id: "com.example.dotbelt-check")
        let kept = mac.file(mac.root.appendingPathComponent("Elsewhere/kept/file"))
        mac.put([
            "Library/Preferences/com.example.dotbelt-check.plist", "Library/Caches/com.example.dotbelt-check/",
            "Library/Application Support/Dotbelt Check/", "Library/Preferences/com.example.dotbelt-check2.plist",
            "Shared Library/PrivilegedHelperTools/com.example.dotbelt-check.tool",
        ])
        let link = mac.library.appendingPathComponent("Logs/com.example.dotbelt-check")
        try? FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: kept.deletingLastPathComponent())
        let tools = mac.shared.appendingPathComponent("PrivilegedHelperTools")
        lock(tools, true)
        defer { lock(tools, false); lock(mac.applications, false) }

        guard let plan = try? Uninstall.plan(for: app, in: mac.places) else {
            check(false, "the made-up app is planned for")
            return
        }
        func item(_ path: String) -> Uninstall.Item? { plan.items.first { $0.url.path == mac.root.appendingPathComponent(path).path } }
        check(mac.leftovers(plan) == [
            "Library/Preferences/com.example.dotbelt-check.plist", "Library/Caches/com.example.dotbelt-check", "Library/Logs/com.example.dotbelt-check",
            "Library/Application Support/Dotbelt Check", "Shared Library/PrivilegedHelperTools/com.example.dotbelt-check.tool",
        ], "the app's five leftovers are found, and the look-alike is not")
        check(item("Shared Library/PrivilegedHelperTools/com.example.dotbelt-check.tool")?.movable == false
            && plan.items.filter { !$0.movable }.count == 1, "a thing in a folder this account cannot change is marked as not movable")
        check((item("Library/Logs/com.example.dotbelt-check")?.bytes ?? 9999) < 1000, "a link counts as itself, not as what it leads to")

        // A plan that has been tampered with moves nothing from outside the folders that were searched.
        var forged = plan
        forged.items.append(Uninstall.Item(url: kept, kind: .caches, bytes: 100, movable: true))
        let refused = Uninstall.trash(forged, [kept])
        check(refused.moved.isEmpty && refused.stuck.count == 1 && mac.here("Elsewhere/kept/file"), "a file from anywhere else is refused, whatever the plan says")

        // If the app itself will not go, nothing of its is touched.
        let everything = Set(plan.items.map(\.url))
        lock(mac.applications, true)
        let blocked = Uninstall.trash(plan, everything)
        lock(mac.applications, false)
        check(blocked.moved.isEmpty && blocked.stuck.map(\.item.kind) == [.app] && blocked.stuck.first?.why == "Needs an administrator."
            && mac.here("Applications/Dotbelt Check.app") && mac.here("Library/Preferences/com.example.dotbelt-check.plist")
            && mac.here("Library/Caches/com.example.dotbelt-check"), "when the app cannot be moved it says who can, and nothing else is touched")

        // The real thing: the app, two leftovers and the link go; one leftover is not ticked.
        let unticked = mac.library.appendingPathComponent("Application Support/Dotbelt Check")
        let result = Uninstall.trash(plan, everything.subtracting([unticked]))
        binned += result.moved.count
        check(result.moved.map(\.kind) == [.app, .caches, .settings, .logs], "the app goes first, then the ticked leftovers (\(result.moved.count) moved to the Trash)")
        check(!mac.here("Applications/Dotbelt Check.app") && !mac.here("Library/Preferences/com.example.dotbelt-check.plist")
            && !mac.here("Library/Caches/com.example.dotbelt-check") && !mac.here("Library/Logs/com.example.dotbelt-check"),
            "what was moved is no longer where it was")
        check(mac.here("Library/Application Support/Dotbelt Check/one") && mac.here("Library/Preferences/com.example.dotbelt-check2.plist"),
            "what was not ticked, and the look-alike, are still there")
        check(mac.here("Elsewhere/kept/file"), "moving a link leaves what it led to alone")
        check(result.stuck.count == 1 && result.stuck.first?.item.kind == .helper && result.stuck.first?.why == "Needs an administrator."
            && mac.here("Shared Library/PrivilegedHelperTools/com.example.dotbelt-check.tool"), "the thing that needs an administrator is reported and left")
        let again = Uninstall.trash(plan, everything.subtracting([unticked]))
        check(again.moved.isEmpty && again.stuck.count == 1, "asking again moves nothing more")
    }

    // Login Items
    do {
        let mac = MadeUpMac("login-items")
        let places = LoginItems.Places(
            mine: mac.library.appendingPathComponent("LaunchAgents"), everyone: mac.shared.appendingPathComponent("LaunchAgents"),
            system: mac.shared.appendingPathComponent("LaunchDaemons")
        )
        let driftwood = mac.app("Driftwood", id: "com.example.driftwood")
        let agent = mac.file(driftwood.appendingPathComponent("Contents/MacOS/Agent")).path
        let script = mac.file(mac.root.appendingPathComponent("tools/backup.sh")).path
        let tool = mac.file(mac.root.appendingPathComponent("tools/helper")).path
        let gone = mac.root.appendingPathComponent("tools/gone.sh").path
        let removed = mac.applications.appendingPathComponent("Tidewatch.app/Contents/MacOS/Tidewatch").path

        mac.launcher("Library/LaunchAgents/com.example.driftwood.agent.plist", [agent, "--quiet"], ["RunAtLoad": true])
        mac.launcher("Library/LaunchAgents/local.nightly-backup.plist", ["/bin/sh", script, "-v"], ["StartCalendarInterval": ["Hour": 3]], binary: true)
        mac.launcher("Library/LaunchAgents/com.example.tidewatch.menu.plist", ["Tidewatch"], ["Program": removed, "KeepAlive": ["SuccessfulExit": false]])
        mac.launcher("Library/LaunchAgents/com.example.old.plist", ["/bin/sh", gone])
        mac.launcher("Library/LaunchAgents/com.example.relative.plist", ["relative-tool"])
        mac.launcher("Library/LaunchAgents/com.example.sync.AutoUpdate.plist", [tool], ["Disabled": true, "RunAtLoad": true])
        mac.launcher("Library/LaunchAgents/com.vendor.thing.plist", [tool], ["AssociatedBundleIdentifiers": "com.example.driftwood"])
        mac.launcher("Library/LaunchAgents/com.example.driftwood.plist", [tool], ["StartInterval": 3600])
        mac.launcher("Library/LaunchAgents/com.example.dotbelt-check.agent.plist", [tool])
        mac.launcher("Library/LaunchAgents/odd name.plist", [tool], ["Label": "com.example.labelled"])
        mac.put(["Library/LaunchAgents/notes.txt", "Library/LaunchAgents/.hidden.plist", "Library/LaunchAgents/empty.plist"])
        try? Data().write(to: places.mine.appendingPathComponent("empty.plist"))
        try? Data("this is <<< not a property list".utf8).write(to: places.mine.appendingPathComponent("broken.plist"))
        try? PropertyListSerialization.data(fromPropertyList: ["a", "list"], format: .binary, options: 0).write(to: places.mine.appendingPathComponent("list.plist"))
        mac.launcher("Shared Library/LaunchAgents/com.example.shared.tray.plist", [tool], ["RunAtLoad": true])
        mac.launcher("Shared Library/LaunchDaemons/com.example.daemon.plist", [tool], ["RunAtLoad": true, "KeepAlive": false])
        mac.launcher("Shared Library/LaunchDaemons/com.example.ondemand.plist", [tool])

        let apps = Uninstall.apps(mac.places)
        let live = LoginItems.Live(
            loaded: ["com.example.driftwood.agent", "local.nightly-backup"], running: ["com.example.driftwood.agent"], programs: ["/bin/sh", tool]
        )
        let items = LoginItems.read(places, apps: apps, live: live)
        func item(_ label: String) -> LoginItems.Item? { items.first { $0.label == label } }
        print("     \(items.count) items read: \(items.filter(\.unreadable).count) unreadable, \(items.filter(\.missing).count) with a program that is gone")
        check(items.count == 16 && !items.contains { $0.label == "notes" || $0.label == ".hidden" }, "every launch file in the three folders is read, and nothing else (\(items.count))")
        check(items.map(\.whose) == Array(repeating: .mine, count: 13) + [.everyone, .system, .system]
            && items.prefix(13).map(\.title) == items.prefix(13).map(\.title).sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            "the person's own come first, then everyone's, then the system's, each by whose they are")

        let own = item("com.example.driftwood.agent")
        check(own?.command.program == agent && own?.command.arguments == ["--quiet"] && own?.exists == true && own?.starts == .login,
            "an ordinary launch file gives its program, what the program is given, and that it starts at login")
        check(own?.owner == "Driftwood" && own?.app?.path == driftwood.path && own?.name == "Agent", "a program inside an installed app is that app's, and is named without the app's identifier")

        let backup = item("local.nightly-backup")
        check(backup?.command.program == "/bin/sh" && backup?.command.target == script && backup?.exists == true && backup?.starts == .timed
            && backup?.name == "Local Nightly Backup" && backup?.owner == nil, "a binary launch file is read, and a shell's script is what is looked for")
        let old = item("com.example.old")
        check(old?.command.target == gone && old?.exists == false && old?.missing == true, "a script that is gone is reported as missing, though the shell is still there")
        let menu = item("com.example.tidewatch.menu")
        check(menu?.command.program == removed && menu?.exists == false && menu?.owner == "Tidewatch" && menu?.app == nil && menu?.starts == .kept
            && menu?.name == "Menu" && menu?.title == "Tidewatch", "a program inside an app that was removed is missing, and still says whose it was")
        check(item("com.example.relative")?.exists == nil && item("com.example.relative")?.missing == false, "a program given without a place is not called missing")

        let unreadable = items.filter(\.unreadable)
        check(Set(unreadable.map(\.label)) == ["broken", "empty", "list"] && unreadable.allSatisfy { $0.command.program == nil && $0.exists == nil && !$0.name.isEmpty },
            "a broken file, an empty one and one that holds a list are shown as unreadable, and the rest are still read")

        let update = item("com.example.sync.AutoUpdate")
        check(update?.starts == .off && update?.name == "Sync Auto Update" && update?.owner == "Example", "a switched-off item says so, and an item of no known app is named from its label")
        check(item("com.vendor.thing")?.owner == "Driftwood" && item("com.vendor.thing")?.app?.path == driftwood.path, "an item that names an installed app is that app's")
        let namesake = item("com.example.driftwood")
        check(namesake?.owner == "Driftwood" && namesake?.name == "Driftwood" && namesake?.starts == .timed, "an item labelled with an app's identifier is that app's")
        check(item("com.example.labelled")?.file.lastPathComponent == "odd name.plist", "the label inside the file is used, not the file's name")
        check(item("com.example.shared.tray")?.starts == .login && item("com.example.daemon")?.starts == .startup
            && item("com.example.ondemand")?.starts == .asked, "agents start at login, daemons at startup, and one with no trigger when needed")

        check(own?.loaded == true && own?.running == true && backup?.loaded == true && backup?.running == false
            && update?.loaded == false, "what macOS has loaded and what is running is carried over, and a shell is not mistaken for the script")
        check(namesake?.running == true && item("com.example.daemon")?.loaded == nil && item("com.example.daemon")?.running == true,
            "a program found among those running counts as running, and nothing is claimed about what the system has loaded")
        let quiet = LoginItems.read(places, apps: apps)
        check(quiet.allSatisfy { $0.loaded == nil && !$0.running }, "without a reading of what is running, nothing is said to be")

        let listing = "PID\tStatus\tLabel\n412\t0\tcom.example.one\n-\t0\tcom.example.two\n-\t78\tcom.example.three\nnonsense\n"
        check(LoginItems.loaded(listing) == LoginItems.Live(loaded: ["com.example.one", "com.example.two", "com.example.three"], running: ["com.example.one"]),
            "the list macOS prints of what it has loaded is read correctly")
        let now = LoginItems.live()
        check(!now.loaded.isEmpty && now.programs.contains { $0.hasSuffix("/" + URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent) },
            "macOS answers when asked what is loaded and running (\(now.loaded.count) loaded, \(now.programs.count) programs running)")

        check(LoginItems.plain("com.example.app.sync-helper") == "App Sync Helper" && LoginItems.plain("com.example.app.sync_helper", without: "com.example.app") == "Sync Helper"
            && LoginItems.plain("backup") == "Backup" && LoginItems.plain("com.example.app", without: "com.example.app") == "", "labels are turned into names to read")

        // Only the person's own can be moved, and only from their own folder.
        let tray = item("com.example.shared.tray")!, daemon = item("com.example.daemon")!, mineToGo = item("com.example.dotbelt-check.agent")!
        check((try? LoginItems.trash(tray, in: places)) == nil && (try? LoginItems.trash(daemon, in: places)) == nil
            && mac.here("Shared Library/LaunchAgents/com.example.shared.tray.plist") && mac.here("Shared Library/LaunchDaemons/com.example.daemon.plist"),
            "items for all users and for the system are refused and left where they are")
        var other = places
        other.mine = mac.root.appendingPathComponent("Somewhere Else")
        check((try? LoginItems.trash(mineToGo, in: other)) == nil && mac.here("Library/LaunchAgents/com.example.dotbelt-check.agent.plist"),
            "an item that is not in the person's own launch folder is refused")
        let moved: Void? = try? LoginItems.trash(mineToGo, in: places)
        if moved != nil { binned += 1 }
        check(moved != nil && !mac.here("Library/LaunchAgents/com.example.dotbelt-check.agent.plist") && LoginItems.read(places).count == 15,
            "one of the person's own is moved to the Trash and is gone from the list")
        check(mac.here("tools/helper") && mac.here("Applications/Driftwood.app/Contents/MacOS/Agent"), "the programs themselves are never touched")
    }

    print("     \(binned) tiny made-up things were binned by these checks, into the scratch folder")
}
