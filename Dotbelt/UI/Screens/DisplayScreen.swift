import SwiftUI

/// Tells a page which window it is in, and again whenever that window moves to another screen or
/// the screens change.
struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> Finder {
        let view = Finder()
        view.found = found
        return view
    }

    func updateNSView(_ view: Finder, context: Context) {
        view.found = found
    }

    final class Finder: NSView {
        var found: (NSWindow?) -> Void = { _ in }
        private var watchers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            forget()
            let center = NotificationCenter.default
            if let window {
                watchers = [NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification].map {
                    center.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in self?.tell() }
                }
                watchers.append(center.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
                ) { [weak self] _ in self?.tell() })
            }
            tell()
        }

        private func tell() {
            // Not in the middle of laying the page out.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.found(self.window)
            }
        }

        private func forget() {
            watchers.forEach(NotificationCenter.default.removeObserver)
            watchers = []
        }

        deinit { forget() }
    }
}

/// One pattern drawn exactly: every edge of it falls between two pixels of whatever it is drawn
/// into, a screen or a picture of the window, so a line one pixel wide is one pixel wide.
final class PatternView: NSView {
    var pattern = Pattern.black {
        didSet { needsDisplay = true }
    }
    /// Called with what a click or a key asks for.
    var step: (Patterns.Move) -> Void = { _ in }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // From here on a unit is a pixel, not a point.
        let toPixels = context.userSpaceToDeviceSpaceTransform
        let near = CGPoint.zero.applying(toPixels), far = CGPoint(x: bounds.width, y: bounds.height).applying(toPixels)
        let left = Int(min(near.x, far.x).rounded()), low = Int(min(near.y, far.y).rounded())
        let wide = Int(abs(far.x - near.x).rounded()), high = Int(abs(far.y - near.y).rounded())
        let scale = Int(abs(toPixels.a).rounded())
        context.saveGState()
        context.concatenate(toPixels.inverted())
        context.setShouldAntialias(false)
        // Colours are given in the screen's own colour space, so the numbers reach it as they are:
        // full red is the screen's reddest red, with no green or blue mixed in to match another screen.
        context.setFillColorSpace(window?.screen?.colorSpace?.cgColorSpace ?? CGColorSpaceCreateDeviceRGB())
        // Rows are counted from the top, which is the far end when pixels are counted upwards.
        let downwards = far.y > near.y
        for block in Patterns.blocks(pattern, width: wide, height: high, unit: Patterns.unit(pattern, scale: scale)) {
            context.setFillColor([
                CGFloat(block.colour >> 16 & 0xFF) / 255, CGFloat(block.colour >> 8 & 0xFF) / 255,
                CGFloat(block.colour & 0xFF) / 255, 1,
            ])
            let y = downwards ? low + block.y : low + high - block.y - block.high
            context.fill(CGRect(x: left + block.x, y: y, width: block.wide, height: block.high))
        }
        context.restoreGState()
    }

    override func keyDown(with event: NSEvent) {
        // A key held down counts once, or the patterns would race by.
        if !event.isARepeat, let move = Patterns.move(for: event.keyCode) { step(move) }
    }

    override func mouseDown(with event: NSEvent) {
        step(.on)
    }

    override func rightMouseDown(with event: NSEvent) {
        step(.back)
    }
}

/// The window a pattern fills a screen with. It has no frame, so it has to say that it takes keys.
private final class Curtain: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// What the display the window is on says about itself, and the test while it runs.
///
/// A trial run never fills a screen. DOTBELT_PATTERN names one pattern (black, white, red, green,
/// blue, ramp, checks, grid or bars) to draw inside the window instead, for a picture.
final class DisplayModel: ObservableObject {
    static let shared = DisplayModel()
    private static let trial = ProcessInfo.processInfo.environment["DOTBELT_SHOT"] != nil
    static let sample = trial ? Pattern(rawValue: ProcessInfo.processInfo.environment["DOTBELT_PATTERN"] ?? "") : nil

    @Published private(set) var monitor: Monitor?
    private weak var home: NSWindow?
    private var curtain: NSWindow?
    private var watchers: [NSObjectProtocol] = []

    /// Reads the screen this window is on.
    func look(at window: NSWindow?) {
        home = window
        monitor = (window?.screen ?? NSScreen.main).map(Self.read)
    }

    private static func read(_ screen: NSScreen) -> Monitor {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let mode = number.flatMap { CGDisplayCopyDisplayMode($0) }
        let scale = screen.backingScaleFactor, rate = mode?.refreshRate ?? 0
        return Monitor(
            name: screen.localizedName,
            wide: mode?.pixelWidth ?? Int(screen.frame.width * scale), high: mode?.pixelHeight ?? Int(screen.frame.height * scale),
            scale: Double(scale), hertz: rate > 0 ? rate : Double(screen.maximumFramesPerSecond),
            colour: screen.colorSpace?.localizedName ?? "Not named", vivid: screen.canRepresent(.p3)
        )
    }

    /// Fills the screen the window is on with a pattern, edge to edge.
    func start(_ pattern: Pattern = .black) {
        guard !Self.trial, curtain == nil, let screen = home?.screen ?? NSScreen.main else { return }
        let window = Curtain(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        // Over the menu bar and the Dock.
        window.level = .screenSaver
        window.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.backgroundColor = .black
        // Colours are handed to the screen untouched.
        window.colorSpace = screen.colorSpace
        let view = PatternView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.pattern = pattern
        view.step = { [weak self] move in self?.step(move) }
        window.contentView = view
        curtain = window
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSCursor.setHiddenUntilMouseMoves(true)
        // Another app coming forward, or a screen being unplugged, ends the test.
        watchers = [NSApplication.didResignActiveNotification, NSApplication.didChangeScreenParametersNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.end() }
        }
    }

    private func step(_ move: Patterns.Move) {
        guard let view = curtain?.contentView as? PatternView else { return }
        if let next = Patterns.after(view.pattern, move) {
            view.pattern = next
            NSCursor.setHiddenUntilMouseMoves(true)
        } else {
            end()
        }
    }

    func end() {
        watchers.forEach(NotificationCenter.default.removeObserver)
        watchers = []
        guard let window = curtain else { return }
        curtain = nil
        window.orderOut(nil)
        window.close()
        home?.makeKeyAndOrderFront(nil)
    }
}

struct DisplayScreen: View {
    @ObservedObject private var model = DisplayModel.shared
    private let color = ToolGroup.mac.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: color)
            Group {
                if let sample = DisplayModel.sample {
                    PatternSample(pattern: sample).padding(18)
                } else {
                    page
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel()
        }
        .background(WindowFinder { model.look(at: $0) })
    }

    private var headline: String {
        if let sample = DisplayModel.sample, let place = Pattern.allCases.firstIndex(of: sample) {
            return "\(sample.name) · \(place + 1) of \(Pattern.allCases.count)"
        }
        return model.monitor?.headline ?? "Display Test"
    }

    private var page: some View {
        GeometryReader { area in
            let room = area.size.width - 44
            // The resolution is the longest, so it gets twice the room of the others.
            let share = max((room - 3 * 14) / 5, 60)
            let monitor = model.monitor
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    Fact(title: "Resolution", value: monitor?.resolution, note: "pixels", color: color)
                        .frame(width: share * 2)
                    Fact(title: "Scale", value: monitor?.sharpness, note: monitor?.kind ?? " ", color: color)
                        .frame(width: share)
                    Fact(title: "Refresh", value: monitor?.refresh, note: "Hz", color: color)
                        .frame(width: share)
                    Fact(title: "Colour", value: monitor?.gamut, note: monitor?.colour ?? " ", color: color)
                        .frame(width: share)
                }
                .padding(.bottom, 26)
                HStack(spacing: 0) {
                    ForEach(Pattern.allCases, id: \.self) { pattern in
                        PatternTile(pattern: pattern, pitch: Self.pitch(room)) { model.start(pattern) }
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.bottom, 26)
                MainButton(title: "Start") { model.start() }
                    .keyboardShortcut(.defaultAction)
                Text("The patterns fill this screen. A click, the space bar or an arrow moves on, and esc ends it.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
                    .padding(.top, 20)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The size of a tile's dots: nine tiles of sixteen dots, with room between them.
    private static func pitch(_ room: CGFloat) -> Double {
        min(max(((room - 8 * 14) / (9 * CGFloat(PatternTile.columns))).rounded(.down), 3), 7)
    }
}

/// One thing the display says about itself, in large dot letters.
private struct Fact: View {
    let title: String
    let value: String?
    let note: String
    let color: UInt32

    var body: some View {
        VStack(spacing: 12) {
            Heading(text: title)
            DotLine(text: value ?? "--", color: value == nil ? 0x55575E : color, pitch: 5, glow: value == nil ? 0 : 0.62)
                .frame(height: 36)
            Text(note)
                .font(.system(size: 11.5))
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 8)
        }
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity)
        .panel(radius: 16, fill: Color.black.opacity(0.4))
    }
}

/// A pattern made small, in dots. A click starts the test with it.
private struct PatternTile: View {
    static let columns = 16, rows = 10

    let pattern: Pattern
    let pitch: Double
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let lights = Patterns.lights(Patterns.cells(pattern, width: Self.columns, height: Self.rows, unit: pattern == .checks ? 2 : 3))
        Button(action: action) {
            VStack(spacing: 9) {
                ZStack {
                    DotPicture(spec: DotSpec(
                        columns: Self.columns, rows: Self.rows, pitch: pitch, cells: [], color: 0xFFFFFF, glow: 0, rest: true
                    ))
                    ForEach(lights, id: \.colour) { light in
                        DotPicture(spec: DotSpec(
                            columns: Self.columns, rows: Self.rows, pitch: pitch, cells: light.levels, color: light.colour,
                            glow: hovering ? 0.7 : 0.35
                        ))
                    }
                }
                Text(pattern.short)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hovering ? Ink.primary : Ink.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .onHover { hovering = $0 }
        .help(pattern.name)
        .animation(.easeOut(duration: 0.16), value: hovering)
    }
}

/// A pattern inside the window, for a picture of it.
private struct PatternSample: NSViewRepresentable {
    let pattern: Pattern

    func makeNSView(context: Context) -> PatternView {
        let view = PatternView()
        view.pattern = pattern
        return view
    }

    func updateNSView(_ view: PatternView, context: Context) {
        view.pattern = pattern
    }
}
