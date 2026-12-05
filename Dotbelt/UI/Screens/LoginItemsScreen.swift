import ServiceManagement
import SwiftUI

/// What starts with this Mac, which of it is on show, and the item waiting for its second click.
final class LoginItemsModel: ObservableObject {
    static let shared = LoginItemsModel()
    /// With DOTBELT_DEMO=1 the items are made up: nothing real is read and nothing can be moved.
    static let demo = UninstallModel.demo

    @Published private(set) var items: [LoginItems.Item] = []
    @Published private(set) var reading = false
    /// "all", one of the three owners, or "missing".
    @Published var filter = "all"
    /// The item whose details are open.
    @Published var open: String?
    /// The item whose Trash button has been clicked once.
    @Published private(set) var armed: String?
    @Published private(set) var note: String?
    @Published private(set) var problem: String?

    private var read = false
    /// The item to open once the list is in. DOTBELT_PICK names it, for taking a picture.
    private var wanted = ProcessInfo.processInfo.environment["DOTBELT_PICK"]

    /// Reads the launch folders: the first time the page is shown, and when asked again.
    func load(again: Bool = false) {
        guard again || !read, !reading else { return }
        read = true
        problem = nil
        note = nil
        if Self.demo {
            show(LoginItemsDemo.items)
            return
        }
        reading = true
        Trial.busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let items = LoginItems.read(.real, apps: Uninstall.apps(.real), live: LoginItems.live())
            DispatchQueue.main.async {
                self.reading = false
                Trial.busy = false
                self.show(items)
            }
        }
    }

    private func show(_ items: [LoginItems.Item]) {
        self.items = items
        if let name = wanted, let item = items.first(where: { $0.title == name || $0.name == name }) {
            open = item.id
            // In the demo the button can be pressed for a picture too, since nothing is real.
            if Self.demo, Trial.presses {
                armed = item.id
                bin(item)
            }
        }
        wanted = nil
        if let open, !items.contains(where: { $0.id == open }) { self.open = nil }
    }

    func count(_ filter: String) -> Int {
        shown(filter).count
    }

    func shown(_ filter: String) -> [LoginItems.Item] {
        switch filter {
        case "all": return items
        case "missing": return items.filter { $0.missing || $0.unreadable }
        default: return items.filter { $0.whose.rawValue == filter }
        }
    }

    func reveal(_ item: LoginItems.Item) {
        guard !Self.demo else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.file])
    }

    /// Opens the Login Items page of System Settings, where the switches are. Nothing is changed.
    func settings() {
        guard !Self.demo else { return }
        SMAppService.openSystemSettingsLoginItems()
    }

    /// The first click arms the button; the second moves the file to the Trash. Only for the
    /// person's own items.
    func bin(_ item: LoginItems.Item) {
        guard item.whose == .mine else { return }
        guard armed == item.id else {
            armed = item.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if self.armed == item.id { self.armed = nil } }
            return
        }
        armed = nil
        if !Self.demo {
            do {
                try LoginItems.trash(item, in: .real)
            } catch {
                problem = error.localizedDescription
                return
            }
        }
        items.removeAll { $0.id == item.id }
        open = nil
        problem = nil
        note = "\(item.name == item.title ? item.name : item.title + " " + item.name) is in the Trash. It will not start next time."
    }
}

struct LoginItemsScreen: View {
    @ObservedObject private var model = LoginItemsModel.shared
    private let color = ToolGroup.mac.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: model.problem == nil ? color : Look.bad)
            HStack(spacing: 12) {
                CountTile(title: "Yours", detail: "Start when you log in", count: model.count("mine"), color: color, picked: model.filter == "mine") { pick("mine") }
                CountTile(title: "All users", detail: "For every account", count: model.count("everyone"), color: color, picked: model.filter == "everyone") { pick("everyone") }
                CountTile(title: "System", detail: "Before anyone logs in", count: model.count("system"), color: color, picked: model.filter == "system") { pick("system") }
                CountTile(title: "Missing", detail: "Nothing left to start", count: model.count("missing"), color: Look.bad, picked: model.filter == "missing") { pick("missing") }
            }
            Group {
                if model.shown(model.filter).isEmpty { empty } else { list }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel()
            HStack(spacing: 10) {
                Text(model.problem ?? model.note ?? "Apps that open at login are switched on and off in System Settings.")
                    .font(.system(size: 12, weight: model.problem == nil ? .regular : .medium))
                    .foregroundStyle(model.problem == nil ? Ink.secondary : Ink.bad)
                    .lineLimit(2)
                Spacer()
                QuietButton(title: "Read again") { model.load(again: true) }
                MainButton(title: "Open Login Items Settings") { model.settings() }
            }
            .frame(height: 40)
        }
        .onAppear { model.load() }
        .animation(.easeOut(duration: 0.18), value: model.open)
        .animation(.easeOut(duration: 0.18), value: model.filter)
    }

    private func pick(_ filter: String) {
        model.filter = model.filter == filter ? "all" : filter
    }

    private var headline: String {
        if model.reading, model.items.isEmpty { return "Reading what starts" }
        if model.items.isEmpty { return "Nothing starts by itself" }
        let running = model.items.filter(\.running).count, missing = model.count("missing")
        var parts = ["\(model.items.count) \(model.items.count == 1 ? "item" : "items")"]
        if running > 0 { parts.append("\(running) running") }
        if missing > 0 { parts.append("\(missing) missing") }
        while parts.joined(separator: " · ").count > 32 { parts.removeLast() }
        return parts.joined(separator: " · ")
    }

    private var empty: some View {
        VStack(spacing: 0) {
            DotIcon(symbol: "power", color: color, pitch: 5, glow: 0.35)
                .padding(.bottom, 22)
            Text(model.reading ? "Reading…" : (model.filter == "all" ? "Nothing starts by itself on this Mac" : "Nothing here"))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Ink.primary)
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(LoginItems.Whose.allCases, id: \.self) { whose in
                    let group = model.shown(model.filter).filter { $0.whose == whose }
                    if !group.isEmpty {
                        Heading(text: "\(whose.title) · \(group.count)")
                            .padding(.horizontal, 12)
                            .padding(.top, whose == .mine ? 6 : 14)
                            .padding(.bottom, 4)
                        ForEach(group) { item in
                            StartRow(
                                item: item, open: model.open == item.id, armed: model.armed == item.id, color: color,
                                toggle: { model.open = model.open == item.id ? nil : item.id },
                                reveal: { model.reveal(item) }, bin: { model.bin(item) }
                            )
                        }
                    }
                }
            }
            .padding(8)
        }
        .scrollIndicators(.never)
    }
}

/// How many items one owner has, in dots. Clicking it shows only those.
private struct CountTile: View {
    let title: String
    let detail: String
    let count: Int
    let color: UInt32
    let picked: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Heading(text: title)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                DotLine(text: String(count), color: count == 0 ? 0x55575E : color, glow: count == 0 ? 0 : 0.62)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .panel(radius: 16, fill: picked || hovering ? Ink.raised : Ink.panel, edge: picked ? Color(hex: color, opacity: 0.7) : Ink.line)
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .onHover { hovering = $0 }
        .help(picked ? "Show everything" : "Show only these")
    }
}

/// One thing that starts by itself: a light, whose it is, what it runs and when. Clicked, it opens to
/// show the rest and what can be done with it.
private struct StartRow: View {
    let item: LoginItems.Item
    let open: Bool
    let armed: Bool
    let color: UInt32
    let toggle: () -> Void
    let reveal: () -> Void
    let bin: () -> Void
    @State private var hovering = false

    private var trouble: Bool { item.missing || item.unreadable }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Circle()
                    .fill(trouble ? Ink.bad : (item.running ? Color(hex: color) : Color.white.opacity(0.16)))
                    .frame(width: 7, height: 7)
                    .shadow(color: item.running && !trouble ? Color(hex: color, opacity: 0.9) : .clear, radius: 4)
                    .help(trouble ? "It has nothing to start" : (item.running ? "Running now" : "Not running"))
                face
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Ink.primary)
                        if item.name != item.title {
                            Text(item.name)
                                .font(.system(size: 12))
                                .foregroundStyle(Ink.secondary)
                        }
                    }
                    .lineLimit(1)
                    runs
                }
                Spacer(minLength: 8)
                Text(item.unreadable ? "" : item.starts.words)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(item.starts == .off ? Ink.faint : Ink.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Ink.faint)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            if open { details }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(open ? Color.black.opacity(0.35) : (hovering ? Color.white.opacity(0.045) : .clear)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(open ? Ink.line : .clear, lineWidth: 1))
        .onHover { hovering = $0 }
    }

    /// The icon of the app it belongs to, or a plain mark for whose it is.
    @ViewBuilder private var face: some View {
        if let app = item.app {
            AppFace(url: app, size: 28)
        } else {
            let symbol = item.unreadable ? "questionmark" : (item.whose == .mine ? "person.fill" : (item.whose == .everyone ? "person.2.fill" : "gearshape.fill"))
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .frame(width: 24, height: 24)
                .overlay {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Ink.secondary)
                }
                .frame(width: 28, height: 28)
        }
    }

    /// The program it runs, or what is wrong with it.
    private var runs: some View {
        let path = ((item.command.target ?? item.command.program ?? "") as NSString).abbreviatingWithTildeInPath
        return HStack(spacing: 5) {
            if item.unreadable {
                Text("This file cannot be read").foregroundStyle(Ink.bad)
            } else if item.missing {
                Text("Gone:").foregroundStyle(Ink.bad)
            }
            if !item.unreadable {
                Text(path.isEmpty ? "Runs nothing" : path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Ink.faint)
                    .truncationMode(.middle)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            fact("Label", item.label)
            if let program = item.command.program {
                fact("Runs", ([program] + item.command.arguments).map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: " "))
            }
            fact("File", (item.file.path as NSString).abbreviatingWithTildeInPath)
            if let loaded = item.loaded { fact("Loaded", loaded ? "Yes, macOS has it ready" : "No, it is only on disk", mono: false) }
            HStack(spacing: 8) {
                QuietButton(title: "Reveal in Finder", height: 28, action: reveal)
                if item.whose == .mine {
                    QuietButton(title: armed ? "Click again to move it" : "Move to Trash", symbol: "trash", height: 28, action: bin)
                } else {
                    Text(item.whose == .system ? "The system's: removing it needs an administrator." : "For every account: removing it needs an administrator.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Ink.faint)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
        }
        .padding(.leading, 58)
        .padding(.trailing, 14)
        .padding(.bottom, 12)
        .transition(.opacity)
    }

    private func fact(_ name: String, _ value: String, mono: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name)
                .font(.system(size: 11.5))
                .foregroundStyle(Ink.faint)
                .frame(width: 46, alignment: .leading)
            Text(value)
                .font(.system(size: mono ? 11 : 11.5, design: mono ? .monospaced : .default))
                .foregroundStyle(Ink.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

/// Made-up items for DOTBELT_DEMO. They belong to the made-up apps of the uninstall demo, and none of
/// these places exist.
enum LoginItemsDemo {
    static var items: [LoginItems.Item] {
        let home = NSHomeDirectory() + "/Library/LaunchAgents/"
        func item(
            _ whose: LoginItems.Whose, _ label: String, _ name: String, _ program: String, _ arguments: [String] = [],
            owner: String? = nil, starts: LoginItems.Starts, running: Bool = false, missing: Bool = false, script: String? = nil
        ) -> LoginItems.Item {
            let folder = whose == .mine ? home : (whose == .everyone ? "/Library/LaunchAgents/" : "/Library/LaunchDaemons/")
            let app = UninstallDemo.apps.first { $0.app.name == owner }?.app.url
            return LoginItems.Item(
                file: UninstallDemo.place(folder + label + ".plist"), whose: whose, label: label, name: name,
                command: LoginItems.Command(program: program, arguments: arguments, target: script ?? program),
                exists: !missing, owner: owner, app: missing ? nil : app, starts: starts,
                loaded: whose == .system ? nil : starts != .off, running: running
            )
        }
        var broken = LoginItems.Item(file: UninstallDemo.place(home + "com.example.inkwell.licence.plist"), whose: .mine, label: "com.example.inkwell.licence", name: "Inkwell Licence")
        broken.unreadable = true
        return [
            item(.mine, "com.example.fernmail.fetch", "Fetch", "/Applications/Fernmail.app/Contents/Library/Fetch", ["--quiet"], owner: "Fernmail", starts: .timed),
            broken,
            item(.mine, "local.nightly-backup", "Local Nightly Backup", "/bin/zsh", ["~/Scripts/nightly-backup.sh"], starts: .timed, script: NSHomeDirectory() + "/Scripts/nightly-backup.sh"),
            item(.mine, "com.example.pixelbarn.updater", "Updater", NSHomeDirectory() + "/Library/Application Support/Pixelbarn/Updater", ["--background"], owner: "Pixelbarn", starts: .off),
            item(.mine, "com.example.podlark.refresh", "Refresh", "/Applications/Podlark.app/Contents/MacOS/PodlarkRefresh", owner: "Podlark", starts: .login, running: true),
            item(.mine, "com.example.syncwillow.agent", "Agent", "/Applications/Syncwillow.app/Contents/MacOS/SyncwillowAgent", owner: "Syncwillow", starts: .kept, running: true),
            item(.mine, "com.example.tidewatch.menu", "Menu", "/Applications/Tidewatch.app/Contents/MacOS/Tidewatch", owner: "Tidewatch", starts: .login, missing: true),
            item(.everyone, "com.example.harrowprint.tray", "Tray", "/Library/Printers/Harrowprint/Tray.app/Contents/MacOS/Tray", owner: "Harrowprint", starts: .login, missing: true),
            item(.everyone, "com.example.tonewell.bridge", "Bridge", "/Library/Application Support/Tonewell/AudioBridge", owner: "Tonewell", starts: .login, running: true),
            item(.everyone, "com.example.tunnelfinch.tray", "Tray", "/Applications/Tunnelfinch.app/Contents/MacOS/Tray", owner: "Tunnelfinch", starts: .login, running: true),
            item(.system, "com.example.pixelbarn.helper", "Helper", "/Library/PrivilegedHelperTools/com.example.pixelbarn.helper", owner: "Pixelbarn", starts: .asked),
            item(.system, "com.example.syncwillow.files", "Files", "/Library/PrivilegedHelperTools/com.example.syncwillow.files", owner: "Syncwillow", starts: .kept, running: true),
            item(.system, "com.example.tonewell.driver", "Driver", "/Library/Audio/Plug-Ins/HAL/Tonewell.driver/Contents/MacOS/Loader", owner: "Tonewell", starts: .startup, running: true),
            item(.system, "com.example.tunnelfinch.tunnel", "Tunnel", "/Library/PrivilegedHelperTools/com.example.tunnelfinch.tunnel", owner: "Tunnelfinch", starts: .kept, running: true),
        ]
    }
}
