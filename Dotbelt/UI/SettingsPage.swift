import SwiftUI

/// The Settings page: how Dotbelt is reached, where it puts new files, and how it stays up to date.
struct SettingsPage: View {
    @ObservedObject var state: AppState
    @ObservedObject private var quick = QuickWay.shared
    @ObservedObject private var updates = Updates.shared.model
    @State private var folder = Destination.label

    private let color: UInt32 = 0xE8E9EE

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Button { close() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Ink.primary)
                        .frame(width: 36, height: 36)
                        .panel(radius: 12, fill: Ink.raised)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .keyboardShortcut(.cancelAction)
                .disabled(quick.recording)
                .help("All tools")
                DotIcon(symbol: "gearshape", color: color, pitch: 2, rest: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Settings")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Ink.primary)
                    Text("How you get to \(Look.name), where it puts new files, and how it stays up to date.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Ink.secondary)
                }
                Spacer()
            }
            DotDisplay(text: headline, color: color)
            VStack(spacing: 0) {
                row("Shortcut", "Press these keys anywhere to bring up \(Look.name), then type a tool's name and press Return.") {
                    HStack(spacing: 8) {
                        if quick.recording {
                            Text("Press the keys…")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Ink.primary)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .panel(radius: 9, fill: Color.white.opacity(0.1), edge: Color.white.opacity(0.3))
                        } else if let keys = quick.shortcut {
                            HStack(spacing: 4) {
                                ForEach(Array(keys.caps.enumerated()), id: \.offset) { cap in KeyCap(text: cap.element) }
                            }
                        } else {
                            Text("None")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Ink.faint)
                        }
                        QuietButton(title: quick.recording ? "Cancel" : "Change", height: 30) { quick.record() }
                        if quick.shortcut != nil, !quick.recording {
                            QuietButton(title: "Clear", height: 30) { quick.clearShortcut() }
                        }
                    }
                }
                line
                row("Stay in the menu bar", "\(Look.name) stays ready after its window is closed. Drop files on its icon to pick a tool for them.") {
                    Flip(isOn: Binding(get: { quick.menuBar }, set: { quick.setMenuBar($0) }), tint: Color(hex: 0x4FCB7A))
                }
                line
                row("Open at login", "Start \(Look.name) quietly when you log in, with no window.") {
                    Flip(isOn: Binding(get: { quick.atLogin }, set: { quick.setAtLogin($0) }), tint: Color(hex: 0x4FCB7A))
                }
                line
                row("New files go to", folder) {
                    QuietButton(title: "Choose…", height: 30) { chooseFolder() }
                }
                line
                row("Look for updates daily", updates.found()) {
                    UpdateControls(updates: Updates.shared)
                }
            }
            .panel()
            if let problem = quick.problem {
                Text(problem)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Ink.bad)
                    .padding(.leading, 4)
            }
            Spacer(minLength: 0)
            Text("\(Look.name) \(version) · free and open source · everything stays on this Mac")
                .font(.system(size: 11.5))
                .foregroundStyle(Ink.faint)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .onDisappear { quick.stopRecording() }
    }

    private var headline: String {
        if quick.recording { return "Press the new keys" }
        if quick.shortcut != nil { return quick.menuBar ? "Ready from anywhere" : "Ready while it is open" }
        return quick.menuBar ? "In the menu bar" : "No quick way in"
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var line: some View {
        Rectangle().fill(Ink.line).frame(height: 1).padding(.horizontal, 18)
    }

    private func row<Control: View>(_ title: String, _ detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            control()
                .fixedSize()
                .layoutPriority(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(minHeight: 68)
    }

    private func close() {
        quick.stopRecording()
        state.showSettings(false)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "New files will go into this folder."
        if panel.runModal() == .OK, let url = panel.url {
            Destination.choose(url)
            folder = Destination.label
        }
    }
}

/// One key, drawn as a key.
struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: text.count > 1 ? 12 : 14, weight: .semibold))
            .foregroundStyle(Ink.primary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, text.count > 1 ? 10 : 0)
            .frame(minWidth: 30)
            .frame(height: 30)
            .panel(radius: 8, fill: Ink.raised, edge: Color.white.opacity(0.16))
    }
}
