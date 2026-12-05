import SwiftUI

/// The keys heard while the Keyboard Test page is showing, and which keyboard is drawn.
///
/// In a trial run DOTBELT_KEYS types for the picture: key codes separated by spaces, `+` before one
/// to leave it held, `full` or `european` to change the keyboard, and `leave` to hold esc until the
/// page is left. They are sent the way real keys arrive, so the picture shows what the page heard.
final class KeyboardModel: ObservableObject {
    static let shared = KeyboardModel()
    private static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil

    @Published private(set) var typing = Typing()
    @Published private(set) var board: Board
    /// How far a held esc is towards leaving the page, from 0 to 1. Nil when it is not being held.
    @Published private(set) var leaving: Double?

    private var monitor: Any?
    private var watcher: NSObjectProtocol?
    private var escape: Timer?
    private var showing = false
    /// True from leaving the page by esc until esc comes up, so the rest of the press is not passed on.
    private var parting = false

    init() {
        let saved = UserDefaults.standard
        board = Self.trial ? Board() : Board(
            full: saved.bool(forKey: "keyboardFull"),
            european: saved.object(forKey: "keyboardEuropean") as? Bool ?? Self.likelyEuropean
        )
    }

    /// A first guess, until the person says otherwise: keyboards sold in these places have the wide
    /// return key, and most others the tall one.
    private static var likelyEuropean: Bool {
        let wide: Set<String> = ["US", "CA", "AU", "NZ", "CN", "HK", "TW", "KR", "JP", "SG", "MY", "PH", "TH", "VN", "ID", "IN"]
        return !wide.contains(Locale.current.region?.identifier ?? "US")
    }

    func choose(_ board: Board) {
        self.board = board
        guard !Self.trial else { return }
        UserDefaults.standard.set(board.full, forKey: "keyboardFull")
        UserDefaults.standard.set(board.european, forKey: "keyboardEuropean")
    }

    func reset() {
        typing = Typing()
    }

    /// Starts hearing keys. From here until `stop`, a key lights its picture and does nothing else.
    func listen() {
        showing = true
        parting = false
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged, .systemDefined]) { [weak self] event in
            guard let self else { return event }
            return self.hear(event) ? nil : event
        }
        // Keys let go while another app is in front are never heard of again.
        watcher = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            // If esc was still down from leaving the page, its release will not be heard either.
            if self.parting, !self.showing { self.deafen() } else { self.letGo() }
        }
        if Self.trial, let script = ProcessInfo.processInfo.environment["DOTBELT_KEYS"] { play(script) }
    }

    func stop() {
        showing = false
        letGo()
        if !parting { deafen() }
    }

    private func deafen() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let watcher { NotificationCenter.default.removeObserver(watcher) }
        monitor = nil
        watcher = nil
        parting = false
    }

    private func letGo() {
        escape?.invalidate()
        leaving = nil
        typing.letGo()
    }

    /// Takes one event. True when it was a key, which then goes no further.
    private func hear(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown, .keyUp:
            if parting {
                // The esc that left the page is still down. Nothing else is held back any more.
                guard event.keyCode == 53 else { return false }
                if event.type == .keyUp { deafen() }
                return true
            }
            if event.type == .keyUp {
                release(event.keyCode)
            } else if !event.isARepeat {
                press(event.keyCode)
            }
            return true
        case .flagsChanged:
            guard !parting else { return false }
            // Only the modifier keys themselves: macOS also sends this when it is merely catching up.
            guard (54...63).contains(event.keyCode) else { return true }
            switch Keys.down(event.keyCode, flags: event.modifierFlags.rawValue) {
            case .some(true): press(event.keyCode)
            case .some(false): release(event.keyCode)
            case .none:
                // Caps lock says only that it was pressed: a short flash.
                let code = event.keyCode
                press(code)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in self?.release(code) }
            }
            return true
        case .systemDefined:
            // Brightness, sound and playback keys. macOS acts on them whatever an app does, so they
            // are passed on; the page lights the function key they are printed on.
            guard !parting, event.subtype.rawValue == 8 else { return false }
            let state = (event.data1 & 0xFF00) >> 8
            if let code = Keys.media[(event.data1 & 0xFFFF_0000) >> 16] {
                if state == 0xA { press(code) } else if state == 0xB { release(code) }
            }
            return false
        default:
            return false
        }
    }

    private func press(_ code: UInt16) {
        let pressed = Keys.settle(code, on: board, fn: typing.held.contains(63))
        // A key this keyboard lacks brings up the one that has it.
        let wanted = Keys.board(for: pressed, from: board)
        if wanted != board { choose(wanted) }
        if typing.press(code, on: board) == 53 { holdEscape() }
    }

    private func release(_ code: UInt16) {
        typing.release(code, on: board)
        if code == 53 {
            escape?.invalidate()
            leaving = nil
        }
    }

    /// Esc lights like any key. Held for a second, it leaves the page.
    private func holdEscape() {
        let began = Date()
        escape?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let held = Date().timeIntervalSince(began)
            if held >= Keys.leave {
                timer.invalidate()
                self.leave()
            } else if held > 0.25 {
                // A tap of esc is only a tap: the bar starts once it is clearly being held. It moves
                // in twenty steps, so the same few pictures of it serve every time.
                let step = ((held - 0.25) / (Keys.leave - 0.25) * 20).rounded(.down) / 20
                if self.leaving != step { self.leaving = step }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        escape = timer
    }

    /// Goes back to all the tools, by handing the window the esc press that every other page
    /// answers with its Back button.
    private func leave() {
        letGo()
        parting = true
        let window = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        if let event = Self.event(.keyDown, 53, flags: 0), window?.performKeyEquivalent(with: event) == true { return }
        // No Back button answered: ask for the All Tools page the way the menu does.
        let home = NSSelectorFromString("goHome:")
        if !Self.trial, let delegate = NSApp.delegate, delegate.responds(to: home) { NSApp.sendAction(home, to: delegate, from: nil) }
    }

    private static func event(_ type: NSEvent.EventType, _ code: UInt16, flags: UInt) -> NSEvent? {
        // Letters carry their character, as real key presses do, so that shortcuts would know them.
        let face = Keys.face(code)
        let characters = code == 53 ? "\u{1B}" : code == 36 ? "\r" : face.count == 1 ? face.lowercased() : ""
        return NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: type == .flagsChanged ? "" : characters, charactersIgnoringModifiers: type == .flagsChanged ? "" : characters,
            isARepeat: false, keyCode: code
        )
    }

    /// Types what a trial run asks for.
    private func play(_ script: String) {
        Trial.busy = true
        var held: Set<UInt16> = [], wait = 0.5
        func post(_ type: NSEvent.EventType, _ code: UInt16) {
            if let event = Self.event(type, code, flags: Keys.flags(held)) { NSApp.postEvent(event, atStart: false) }
        }
        for word in script.split(separator: " ") {
            switch word {
            case "full": board.full = true
            case "european": board.european = true
            case "leave":
                post(.keyDown, 53)
                wait = Keys.leave + 0.8
            default:
                let stays = word.hasPrefix("+")
                guard let code = UInt16(word.drop { $0 == "+" }) else { continue }
                if code == 57 {
                    post(.flagsChanged, code)
                } else if (54...63).contains(code) {
                    held.insert(code)
                    post(.flagsChanged, code)
                    if !stays {
                        held.remove(code)
                        post(.flagsChanged, code)
                    }
                } else {
                    post(.keyDown, code)
                    if !stays { post(.keyUp, code) }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { Trial.busy = false }
    }
}

struct KeyboardScreen: View {
    @ObservedObject private var model = KeyboardModel.shared
    private let color = ToolGroup.mac.color

    var body: some View {
        VStack(spacing: 14) {
            if let leaving = model.leaving {
                DotDisplay(text: "Keep holding to leave", color: 0xE8E9EE, progress: leaving)
            } else {
                DotDisplay(text: model.typing.status(on: model.board), color: model.typing.last == nil ? 0xE8E9EE : color)
            }
            VStack(spacing: 0) {
                KeyboardPicture(board: model.board, typing: model.typing, color: color)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 20)
                ZStack {
                    Text("Hold esc for a second to leave.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Ink.faint)
                    HStack(spacing: 10) {
                        Segmented(
                            choices: [("short", "Compact"), ("long", "Full")],
                            value: Binding(
                                get: { model.board.full ? "long" : "short" },
                                set: { model.choose(Board(full: $0 == "long", european: model.board.european)) }
                            )
                        )
                        .frame(width: 150)
                        Spacer()
                        Segmented(
                            choices: [("wide", "Wide return"), ("tall", "Tall return")],
                            value: Binding(
                                get: { model.board.european ? "tall" : "wide" },
                                set: { model.choose(Board(full: model.board.full, european: $0 == "tall")) }
                            )
                        )
                        .frame(width: 190)
                        QuietButton(title: "Reset", height: 34) { model.reset() }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel()
        }
        .onAppear { model.listen() }
        .onDisappear { model.stop() }
    }
}

/// The keyboard in dots: every key at rest in one picture, and over it a lit picture of each key
/// that has worked, bright while the key is down and soft after.
struct KeyboardPicture: View {
    let board: Board
    let typing: Typing
    let color: UInt32
    @Environment(\.displayScale) private var scale

    private static var rest: [Board: [UInt8]] = [:]

    /// The keyboard with nothing pressed: faint keys and their legends.
    private static func rest(_ board: Board) -> [UInt8] {
        if let cells = rest[board] { return cells }
        let cells = Keys.picture(board, body: 22, mark: 140)
        rest[board] = cells
        return cells
    }

    var body: some View {
        GeometryReader { area in
            let pitch = Keys.pitch(board, width: area.size.width, height: area.size.height, scale: scale)
            let columns = Keys.columns(board)
            ZStack(alignment: .topLeading) {
                DotPicture(spec: DotSpec(
                    columns: columns, rows: Keys.rows, pitch: pitch, cells: Self.rest(board), color: 0xFFFFFF, glow: 0
                ))
                ForEach(Keys.keys(on: board), id: \.code) { key in
                    let light = typing.light(key)
                    if light > 0 {
                        // The legend is left out of the lit picture, so the one at rest shows through it.
                        DotPicture(spec: DotSpec(
                            columns: key.wide, rows: key.tall, pitch: pitch, cells: Keys.cells(key, body: 255, mark: 0),
                            color: color, glow: 0.5
                        ))
                        .opacity(light == 2 ? 1 : 0.28)
                        .animation(light == 2 ? nil : .easeOut(duration: 0.35), value: light)
                        .offset(x: CGFloat(key.x) * pitch, y: CGFloat(key.y) * pitch)
                    }
                    if light == 2, let legend = Keys.legend(key) {
                        // On a key that is down the legend is put out, dark on the bright key.
                        DotPicture(spec: DotSpec(
                            columns: legend.dots[0].count, rows: legend.dots.count, pitch: pitch,
                            cells: legend.dots.joined().map { $0 ? 255 : 0 }, color: Look.background, glow: 0
                        ))
                        .offset(x: CGFloat(key.x + legend.x) * pitch, y: CGFloat(key.y + legend.y) * pitch)
                    }
                }
            }
            .frame(width: CGFloat(columns) * pitch, height: CGFloat(Keys.rows) * pitch, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
