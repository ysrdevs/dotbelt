import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// A set of keys that brings Dotbelt up from anywhere.
struct Shortcut: Equatable, Codable {
    /// Which key, by its place on the keyboard.
    var key: UInt32
    /// The keys held with it, as the system's older keyboard calls count them.
    var marks: UInt32
    /// What the key is called, such as "Space" or "K".
    var name: String

    /// Control, Option and Space.
    static let usual = Shortcut(key: UInt32(kVK_Space), marks: UInt32(controlKey | optionKey), name: "Space")

    /// The keys one by one, as they are drawn on a keyboard: ⌃ ⌥ ⇧ ⌘ and then the key itself.
    var caps: [String] {
        var held: [String] = []
        if marks & UInt32(controlKey) != 0 { held.append("⌃") }
        if marks & UInt32(optionKey) != 0 { held.append("⌥") }
        if marks & UInt32(shiftKey) != 0 { held.append("⇧") }
        if marks & UInt32(cmdKey) != 0 { held.append("⌘") }
        return held + [name]
    }

    var label: String { caps.joined() }

    init(key: UInt32, marks: UInt32, name: String) {
        self.key = key
        self.marks = marks
        self.name = name
    }

    /// The keys of a key press, if they would do as a shortcut: at least one of Control, Option and
    /// Command must be held, or every press of that key anywhere would bring Dotbelt up.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var marks: UInt32 = 0
        if flags.contains(.control) { marks |= UInt32(controlKey) }
        if flags.contains(.option) { marks |= UInt32(optionKey) }
        if flags.contains(.command) { marks |= UInt32(cmdKey) }
        guard marks != 0 else { return nil }
        if flags.contains(.shift) { marks |= UInt32(shiftKey) }
        let named: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete", kVK_ForwardDelete: "Del", kVK_Escape: "Esc",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "Home", kVK_End: "End",
            kVK_PageUp: "Page Up", kVK_PageDown: "Page Down", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
            kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        let code = Int(event.keyCode)
        guard let name = named[code] ?? event.charactersIgnoringModifiers?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.unicodeScalars.allSatisfy({ $0.value > 0x20 && !(0xF700...0xF8FF).contains($0.value) }) || named[code] != nil
        else { return nil }
        self.init(key: UInt32(code), marks: marks, name: name)
    }
}

/// What is remembered about how Dotbelt is reached.
enum Prefs {
    private static let store = UserDefaults.standard

    /// Whether Dotbelt stays in the menu bar after its window is closed. It does, to begin with.
    static var menuBar: Bool {
        get { store.object(forKey: "menuBar") as? Bool ?? true }
        set { store.set(newValue, forKey: "menuBar") }
    }

    /// The keys that bring it up. Nil when the person has cleared them.
    static var shortcut: Shortcut? {
        get {
            guard let kept = store.data(forKey: "shortcut") else { return store.bool(forKey: "shortcutOff") ? nil : .usual }
            return try? JSONDecoder().decode(Shortcut.self, from: kept)
        }
        set {
            store.set(newValue == nil, forKey: "shortcutOff")
            store.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "shortcut")
        }
    }
}

/// Listens for the shortcut, wherever it is pressed. This is the system's own way for an app to have
/// one, and asks for no permission: Dotbelt is told about its own keys and sees no others.
final class HotKey {
    static let shared = HotKey()

    private var registered: EventHotKeyRef?
    private var listener: EventHandlerRef?
    /// What to do when the keys are pressed.
    var pressed: () -> Void = {}

    /// Starts listening for `shortcut` in place of any before it, or for nothing. False if the system
    /// would not have those keys.
    @discardableResult
    func listen(for shortcut: Shortcut?) -> Bool {
        if let registered { UnregisterEventHotKey(registered) }
        registered = nil
        guard let shortcut else { return true }
        if listener == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { HotKey.shared.pressed() }
                return noErr
            }, 1, &kind, nil, &listener)
        }
        // "DOTK", so the system can tell this shortcut from any other.
        let name = EventHotKeyID(signature: 0x444F_544B, id: 1)
        return RegisterEventHotKey(shortcut.key, shortcut.marks, name, GetApplicationEventTarget(), 0, &registered) == noErr && registered != nil
    }
}

/// Dotbelt's place in the menu bar: a small square of dots with a short menu, which also takes files
/// dropped on it.
final class MenuBarItem: NSObject, NSMenuDelegate, NSWindowDelegate {
    private var item: NSStatusItem?
    /// Opens the window: on a tool, or on the first page when given none.
    var open: (String?) -> Void = { _ in }
    var settings: () -> Void = {}
    /// Looks for a new version and shows the answer.
    var updates: () -> Void = {}
    /// Takes files dropped on the icon.
    var drop: ([URL]) -> Void = { _ in }
    /// The tools used lately, to list in the menu.
    var recent: () -> [String] = { [] }

    /// Puts the icon in the menu bar, or takes it out.
    func show(_ on: Bool) {
        if !on {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        guard item == nil else { return }
        let made = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        made.button?.image = MenuBarItem.picture
        made.button?.toolTip = Look.name
        let menu = NSMenu()
        menu.delegate = self
        made.menu = menu
        // The icon sits in a small window of its own, and that window is what a drop lands on.
        made.button?.window?.registerForDraggedTypes([.fileURL])
        made.button?.window?.delegate = self
        item = made
    }

    /// Nine dots in a square, the middle row full and the others faint, like the belt of lights in the
    /// app's icon: drawn in one ink, which the menu bar colours itself.
    private static let picture: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            for row in 0..<3 {
                for column in 0..<3 {
                    NSColor.black.withAlphaComponent(row == 1 ? 1 : 0.38).setFill()
                    NSBezierPath(ovalIn: NSRect(x: 2.5 + Double(column) * 5, y: 2.5 + Double(row) * 5, width: 3.4, height: 3.4)).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }()

    // The menu is put together each time it is opened, so that it shows what was used last.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let first = menu.addItem(withTitle: "Open \(Look.name)", action: #selector(openHome), keyEquivalent: "")
        first.target = self
        let lately = recent().compactMap { Catalog.tool($0) }
        if !lately.isEmpty {
            menu.addItem(.separator())
            for tool in lately {
                let entry = menu.addItem(withTitle: tool.info.name, action: #selector(openTool(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = tool.info.id
            }
        }
        menu.addItem(.separator())
        let look = menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        look.target = self
        let set = menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        set.target = self
        menu.addItem(withTitle: "Quit \(Look.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func openHome() { open(nil) }
    @objc private func openTool(_ sender: NSMenuItem) { open(sender.representedObject as? String) }
    @objc private func openSettings() { settings() }
    @objc private func checkForUpdates() { updates() }

    // Files dragged over the icon.
    @objc func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    @objc func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        drop(urls)
        return true
    }
}

/// Starting Dotbelt when the person logs in.
enum AtLogin {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    /// Switches it on or off, and says why not when macOS refuses.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return on ? "macOS would not add \(Look.name) to the things that open at login." : "macOS would not take \(Look.name) out of the things that open at login."
        }
    }

    /// True when this launch was macOS opening the things that open at login, not the person opening Dotbelt.
    static var startedThisLaunch: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// The settings for how Dotbelt is reached, as the Settings page shows them, and the parts that carry
/// them out.
final class QuickWay: ObservableObject {
    static let shared = QuickWay()

    /// A trial run takes a picture and quits. It must not take the person's keys, sit in their menu
    /// bar, or change what opens when they log in.
    private let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil

    @Published private(set) var shortcut: Shortcut?
    @Published private(set) var menuBar: Bool
    @Published private(set) var atLogin: Bool
    /// True while the Settings page is waiting for new keys to be pressed.
    @Published private(set) var recording = false
    @Published var problem: String?

    let bar = MenuBarItem()
    private var watcher: Any?

    private init() {
        shortcut = trial ? .usual : Prefs.shortcut
        menuBar = trial ? true : Prefs.menuBar
        atLogin = trial ? false : AtLogin.isOn
        if ProcessInfo.processInfo.environment["DOTBELT_KEYS_RECORD"] != nil { recording = true }
    }

    /// Takes up the shortcut and the place in the menu bar, as they were left.
    func start() {
        guard !trial else { return }
        if !HotKey.shared.listen(for: shortcut) { problem = "Those keys are taken by something else. Choose others." }
        bar.show(menuBar)
    }

    func setMenuBar(_ on: Bool) {
        menuBar = on
        guard !trial else { return }
        Prefs.menuBar = on
        bar.show(on)
    }

    func setAtLogin(_ on: Bool) {
        guard !trial else {
            atLogin = on
            return
        }
        problem = AtLogin.set(on)
        atLogin = AtLogin.isOn
    }

    func clearShortcut() {
        stopRecording()
        shortcut = nil
        problem = nil
        guard !trial else { return }
        Prefs.shortcut = nil
        HotKey.shared.listen(for: nil)
    }

    /// Waits for the next keys pressed in the window and makes them the shortcut. Esc gives up.
    func record() {
        guard !recording else { return stopRecording() }
        recording = true
        problem = nil
        // The old keys are let go meanwhile, so that pressing them again is heard here.
        if !trial { HotKey.shared.listen(for: nil) }
        watcher = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording else { return event }
            if event.keyCode == UInt16(kVK_Escape), event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                self.stopRecording()
            } else if let keys = Shortcut(event) {
                self.take(keys)
            } else {
                self.problem = "Hold Control, Option or Command with the key."
            }
            return nil
        }
    }

    private func take(_ keys: Shortcut) {
        let before = shortcut
        stopRecording(restore: false)
        if trial || HotKey.shared.listen(for: keys) {
            shortcut = keys
            problem = nil
            if !trial { Prefs.shortcut = keys }
        } else {
            problem = "\(keys.label) is taken by something else. Choose other keys."
            HotKey.shared.listen(for: before)
        }
    }

    func stopRecording(restore: Bool = true) {
        guard recording else { return }
        recording = false
        if let watcher { NSEvent.removeMonitor(watcher) }
        watcher = nil
        if restore, !trial { HotKey.shared.listen(for: shortcut) }
    }
}
