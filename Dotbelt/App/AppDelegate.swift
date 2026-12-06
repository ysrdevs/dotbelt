import AppKit
import SwiftUI

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static func main() {
        Trial.began = ProcessInfo.processInfo.systemUptime
        Command.runIfAsked()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    private var window: NSWindow?
    private let state = AppState()
    private let trial = Trial()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A trial run takes a picture of itself and quits. It stays out of the Dock and out of the way.
        NSApp.setActivationPolicy(trial.isOn ? .accessory : .regular)
        buildMenu()
        trial.prepare(state)
        // New versions: the daily look, which a trial run leaves out, and the card on the first page.
        Updates.shared.bringUp = { [weak self] in
            guard let self else { return }
            if self.trial.isOn { self.window?.orderBack(nil) } else { self.present() }
        }
        Updates.shared.start(state)

        // The window is made at its size first and given its contents after, so they are laid out once.
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: trial.size ?? NSSize(width: 1100, height: 780)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true
        )
        window.title = Look.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(Ink.background)
        window.contentMinSize = NSSize(width: 900, height: 640)
        let host = NSHostingView(rootView: Root(state: state))
        host.sizingOptions = []
        // The page runs under the title bar and to every edge; no room is kept back for it.
        host.safeAreaRegions = []
        window.contentView = host
        window.center()
        window.delegate = self
        self.window = window

        if trial.isOn {
            // Pictures are taken on the sharpest screen, or the plainest one when DOTBELT_SCREEN=1x.
            let plain = ProcessInfo.processInfo.environment["DOTBELT_SCREEN"] == "1x"
            let screens = NSScreen.screens.sorted { $0.backingScaleFactor < $1.backingScaleFactor }
            if let screen = plain ? screens.first : screens.last {
                let area = screen.visibleFrame
                window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: area.midY - window.frame.height / 2))
            }
            window.orderBack(nil)
            // How long the window took to come up: two turns of the run loop see it laid out and drawn.
            DispatchQueue.main.async {
                DispatchQueue.main.async {
                    print("OPENED IN \(Int(((ProcessInfo.processInfo.systemUptime - Trial.began) * 1000).rounded())) MS")
                }
            }
            trial.finish(state, window)
        } else {
            window.setFrameAutosaveName("DotbeltWindow")
            // The shortcut, and the place in the menu bar.
            let quick = QuickWay.shared
            HotKey.shared.pressed = { [weak self] in self?.toggle() }
            quick.bar.open = { [weak self] id in
                if let id { self?.state.show(id) } else { self?.state.summon() }
                self?.present()
            }
            quick.bar.settings = { [weak self] in self?.openSettings(nil) }
            quick.bar.updates = { [weak self] in self?.checkForUpdates(nil) }
            quick.bar.drop = { [weak self] urls in
                self?.state.hold(urls)
                self?.present()
            }
            quick.bar.recent = { [weak self] in self?.state.recent ?? [] }
            quick.start()
            // Opened by macOS at login, it waits in the menu bar with no window.
            if AtLogin.startedThisLaunch, quick.menuBar {
                NSApp.setActivationPolicy(.accessory)
            } else {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    /// With a place in the menu bar, closing the window leaves Dotbelt ready there. Without, it quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        trial.isOn || !QuickWay.shared.menuBar
    }

    /// Once the window is closed Dotbelt leaves the Dock too, and lives in the menu bar alone.
    func windowWillClose(_ notification: Notification) {
        guard !trial.isOn, QuickWay.shared.menuBar else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { present() }
        return true
    }

    /// Brings the window to the front, and Dotbelt back into the Dock.
    private func present() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// What the shortcut does: brings the window up ready to type in, or puts it away if it is
    /// already in front.
    private func toggle() {
        if let window, window.isVisible, window.isKeyWindow, NSApp.isActive {
            window.performClose(nil)
        } else {
            state.summon()
            present()
        }
    }

    @objc private func openSettings(_ sender: Any?) {
        state.showSettings(true)
        present()
    }

    /// Check for Updates…: asks now, and shows the answer on the first page whatever it is.
    @objc func checkForUpdates(_ sender: Any?) {
        Updates.shared.check()
    }

    /// A recording under way, of the screen or of sound, is finished off before the app goes, so that its file plays.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard RecordModel.shared.isRecording || RecordAudioModel.shared.isRecording else { return .terminateNow }
        RecordModel.shared.finish { RecordAudioModel.shared.finish { NSApp.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }

    /// A new version that was fetched and checked while a tool was working goes in on the way out, so the
    /// next start is the new one.
    func applicationWillTerminate(_ notification: Notification) {
        // macOS drops a request to stay awake when its app goes; these are withdrawn by hand all the same.
        Awake.shared.stop()
        Countdown.shared.reset()
        Updates.shared.model.finishOnQuit()
    }

    /// Files dropped on the app's icon are held on the home page until a tool is picked.
    func application(_ application: NSApplication, open urls: [URL]) {
        state.hold(urls.filter(\.isFileURL))
        if trial.isOn { window?.makeKeyAndOrderFront(nil) } else { present() }
    }

    @objc private func goHome(_ sender: Any?) {
        state.show(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Picks a tab of the home page from the menu: the item's tag is 0 for every shelf, then one for each.
    @objc private func pickShelf(_ sender: NSMenuItem) {
        state.show(nil)
        state.query = ""
        state.shelf = sender.tag == 0 ? nil : ToolGroup.allCases[sender.tag - 1]
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func nextShelf(_ sender: Any?) {
        state.show(nil)
        state.step(shelves: 1)
    }

    @objc private func lastShelf(_ sender: Any?) {
        state.show(nil)
        state.step(shelves: -1)
    }

    private func buildMenu() {
        let bar = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About \(Look.name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let updates = app.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
        updates.target = self
        app.addItem(.separator())
        let settings = app.addItem(withTitle: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settings.target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(Look.name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(Look.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = NSMenu(title: "File")
        let home = file.addItem(withTitle: "All Tools", action: #selector(goHome(_:)), keyEquivalent: "k")
        home.target = self
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let view = NSMenu(title: "View")
        for (index, name) in (["All"] + ToolGroup.allCases.map(\.name)).enumerated() {
            let item = view.addItem(withTitle: name, action: #selector(pickShelf(_:)), keyEquivalent: "\(index + 1)")
            item.tag = index
            item.target = self
        }
        view.addItem(.separator())
        let next = view.addItem(withTitle: "Next Shelf", action: #selector(nextShelf(_:)), keyEquivalent: "}")
        next.target = self
        let last = view.addItem(withTitle: "Previous Shelf", action: #selector(lastShelf(_:)), keyEquivalent: "{")
        last.target = self

        let windows = NSMenu(title: "Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")

        for menu in [app, file, edit, view, windows] {
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
        }
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windows
    }
}

/// The whole window: the name across the top, then the home page or one tool.
struct Root: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            // The strip the window is dragged by. Nothing here can be clicked.
            DotLine(text: Look.name.uppercased(), color: 0xFFFFFF, pitch: 2, glow: 0.3)
                .opacity(0.42)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
            if state.settings {
                SettingsPage(state: state)
                    .transition(.opacity.combined(with: .offset(y: 10)))
            } else if let id = state.open, let tool = Catalog.tool(id) {
                ToolScreen(tool: tool, state: state)
                    .id(id)
                    .transition(.opacity.combined(with: .offset(y: 10)))
            } else {
                Home(state: state)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Ink.background)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }
}

/// Switches for trying the app without touching it, set in the environment:
///
///   DOTBELT_SHOT=<file.png>     take a picture of the window when everything has settled, then quit
///   DOTBELT_SIZE=1100x780       the size of the window's contents
///   DOTBELT_OPEN=<tool id>      open a tool
///   DOTBELT_SEARCH=<words>      type into the search box
///   DOTBELT_POINT=<tool id>     light a tile as if the pointer were on it
///   DOTBELT_TAB=<shelf>         pick a tab of the home page: images, pdf, media, text, files, mac, developer
///   DOTBELT_FILES=<paths>       give the tool these files, one path to a line
///   DOTBELT_SET=key=value,...   change the tool's settings
///   DOTBELT_TEXT=<text>         type into the tool's first box (DOTBELT_TEXT2 for the second)
///   DOTBELT_RUN=1               press the tool's button
///   DOTBELT_OUTPUT=<folder>     where new files go, instead of the folder in Downloads
///   DOTBELT_HOLD=<seconds>      keep the window up that long before the picture, to measure the app at rest
///   DOTBELT_SETTINGS=1          open the Settings page (DOTBELT_KEYS_RECORD=1 shows it waiting for new keys)
///   DOTBELT_PART=<number>       take the picture part of the way through a job, once that many files are done
///   DOTBELT_STOP=1              with DOTBELT_PART: press Stop at that point instead, and take the picture after
///   DOTBELT_DEMO=1              show made-up apps and login items instead of this Mac's own
///   DOTBELT_PICK=<name>         choose an app in Uninstall Apps, or open an item in Login Items
///   DOTBELT_AWAKE=<state>       show Keep Awake as it is at some moment: timed, app, quit (made-up apps)
///   DOTBELT_TIMER=<state>       show Focus Timer as it is at some moment: running, paused, done
///
/// For new versions (a trial run never asks GitHub by itself; none of these asks it either):
///
///   DOTBELT_UPDATE_DEMO=<state> show the update card and the Settings row in a made-up state: available, long,
///                               downloading, checking, ready, restarting, failed, byhand, newest, looking,
///                               unreachable. Nothing is asked and nothing can be installed
///   DOTBELT_UPDATE_FEED=<file or url>  read the newest release from there instead of GitHub; a feed in a file
///                               may name a disk image in a file. What may be installed is still decided by
///                               the signature. A trial run reads a feed from a file only
///   DOTBELT_UPDATE_AUTO=1       with a made-up feed: press Install as well
///   DOTBELT_UPDATE_TEST_IMAGE=<dmg>  for the check program (Tools/check): install from this disk image, on
///                               made-up copies in its own folder, instead of an image it makes itself
struct Trial {
    private let env = ProcessInfo.processInfo.environment

    /// What the tools with their own screens are given in a trial run.
    static let files = (ProcessInfo.processInfo.environment["DOTBELT_FILES"] ?? "").split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    static let text = ProcessInfo.processInfo.environment["DOTBELT_TEXT"]
    static let presses = ProcessInfo.processInfo.environment["DOTBELT_RUN"] != nil
    /// Set by a screen while it is working, so the picture waits for it.
    static var busy = false
    /// When the app started, on the clock that counts from when the Mac did.
    static var began = 0.0

    var isOn: Bool { env["DOTBELT_SHOT"] != nil }

    var size: NSSize? {
        let parts = (env["DOTBELT_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? NSSize(width: parts[0], height: parts[1]) : nil
    }

    func prepare(_ state: AppState) {
        if let query = env["DOTBELT_SEARCH"] { state.query = query }
        if env["DOTBELT_OPEN"] == nil, !Trial.files.isEmpty { state.hold(Trial.files) }
        if let id = env["DOTBELT_POINT"] { state.pointed = id }
        if let tab = env["DOTBELT_TAB"] { state.shelf = ToolGroup(rawValue: tab) }
        if env["DOTBELT_SETTINGS"] != nil { state.showSettings(true) }
        guard let id = env["DOTBELT_OPEN"], let tool = Catalog.tool(id) else { return }
        state.open = id
        let changes = (env["DOTBELT_SET"] ?? "").split(separator: ",").compactMap { pair -> (String, String)? in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        if let tool = tool as? FileTool {
            let session = state.files(tool)
            for (key, value) in changes { session.settings[key] = value }
            let paths = (env["DOTBELT_FILES"] ?? "").split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
            if !paths.isEmpty { session.add(paths) }
            if env["DOTBELT_RUN"] != nil { session.run() }
        } else if let tool = tool as? TextTool {
            let session = state.text(tool)
            for (key, value) in changes { session.settings[key] = value }
            if let text = env["DOTBELT_TEXT"], let slot = tool.slots.first { session.input[slot.key] = text }
            if let text = env["DOTBELT_TEXT2"], tool.slots.count > 1 { session.input[tool.slots[1].key] = text }
            if env["DOTBELT_RUN"] != nil, tool.button != nil { session.refresh() }
        }
    }

    /// Waits for any job to end and the screen to settle, saves a picture of the window, and quits.
    func finish(_ state: AppState, _ window: NSWindow) {
        guard let path = env["DOTBELT_SHOT"] else { return }
        let began = Date()
        // DOTBELT_HOLD keeps the window up that many seconds first, for measuring the app at rest.
        let hold = Double(env["DOTBELT_HOLD"] ?? "") ?? 0
        func shoot() {
            if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print("SHOT \(path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
            }
            exit(0)
        }
        var part = Int(env["DOTBELT_PART"] ?? "")
        Timer.scheduledTimer(withTimeInterval: part == nil ? 0.2 : 0.02, repeats: true) { timer in
            var busy = false
            if let id = state.open, let tool = Catalog.tool(id) as? FileTool, env["DOTBELT_RUN"] != nil {
                let session = state.files(tool)
                busy = session.phase != .finished && session.problem == nil
                // Part of the way through: the picture is taken at once, while the rest are still going.
                if let reached = part, busy, session.made.count >= reached, env["DOTBELT_STOP"] != nil {
                    session.stop()
                    part = nil
                    return
                }
                if let part, busy, session.made.count >= part {
                    timer.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { shoot() }
                    return
                }
            }
            if let id = state.open, let tool = Catalog.tool(id) as? TextTool { busy = state.text(tool).pending }
            let waited = Date().timeIntervalSince(began)
            guard (!busy && !Trial.busy && waited > max(1.2, hold)) || waited > 180 else { return }
            timer.invalidate()
            // One more moment for the last change to be drawn.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { shoot() }
        }
    }
}
