import SwiftUI

/// The page of one tool: a way back, its name, and its working area.
struct ToolScreen: View {
    let tool: Tool
    @ObservedObject var state: AppState

    var body: some View {
        let info = tool.info
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Button { state.show(nil) } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Ink.primary)
                        .frame(width: 36, height: 36)
                        .panel(radius: 12, fill: Ink.raised)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .keyboardShortcut(.cancelAction)
                .help("All tools")
                DotIcon(symbol: info.symbol, color: info.group.color, pitch: 2, rest: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Ink.primary)
                    Text(info.summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Ink.secondary)
                }
                Spacer()
            }
            if let tool = tool as? FileTool {
                FileToolView(session: state.files(tool))
            } else if let tool = tool as? TextTool {
                TextToolView(session: state.text(tool))
            } else {
                Screens.view(for: info)
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
    }
}

/// The tools that have a screen of their own.
enum Screens {
    @ViewBuilder static func view(for info: ToolInfo) -> some View {
        switch info.id {
        case "color-picker": ColorScreen()
        case "qr-code": QRScreen()
        case "batch-rename": RenameScreen()
        case "find-duplicates": DuplicatesScreen()
        case "keep-awake": AwakeScreen()
        case "focus-timer": TimerScreen()
        case "speed-test": SpeedScreen()
        case "eject-disks": DisksScreen()
        case "disk-speed": DiskSpeedScreen()
        case "record-screen": RecordScreen()
        case "record-audio": RecordAudioScreen()
        case "keyboard-test": KeyboardScreen()
        case "display-test": DisplayScreen()
        case "camera-mic-check": CameraScreen()
        case "uninstall-apps": UninstallScreen()
        case "login-items": LoginItemsScreen()
        case "organise-pages": PagesScreen()
        case "sign-pdf": SignScreen()
        case "web-page-to-pdf": WebPageScreen()
        case "large-files": LargeFilesScreen()
        case "text-to-speech": SpeakScreen()
        case "redact-image": RedactImageScreen()
        case "ask-document": AskScreen()
        default:
            Text("This tool has no screen yet.")
                .foregroundStyle(Ink.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A tool's settings, drawn from its list of options.
struct OptionsView: View {
    let options: [Option]
    @Binding var settings: Settings
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(options.filter { $0.when?(settings) ?? true }, id: \.key) { option in
                VStack(alignment: .leading, spacing: 8) {
                    control(option)
                    if let hint = option.hint {
                        Text(hint)
                            .font(.system(size: 11))
                            .foregroundStyle(Ink.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Ink.secondary)
    }

    @ViewBuilder private func control(_ option: Option) -> some View {
        let value = Binding(get: { settings[option.key] }, set: { settings[option.key] = $0 })
        switch option.kind {
        case .pick(let choices):
            label(option.label)
            if choices.count <= 3 {
                Segmented(choices: choices, value: value)
            } else {
                MenuPick(choices: choices, value: value)
            }
        case .slider(let range, let step, let unit):
            HStack {
                label(option.label)
                Spacer()
                Text(Self.number(settings.number(option.key), step: step) + unit)
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Ink.primary)
            }
            // No step is given to the slider itself, which would draw a row of tick marks; the value is
            // rounded to the step here instead.
            Slider(
                value: Binding(
                    get: { settings.number(option.key) },
                    set: { settings[option.key] = Self.number((($0 - range.lowerBound) / step).rounded() * step + range.lowerBound, step: step) }
                ),
                in: range
            )
            .tint(tint)
            .controlSize(.small)
        case .toggle:
            HStack {
                label(option.label)
                Spacer()
                Flip(isOn: Binding(get: { value.wrappedValue == "yes" }, set: { value.wrappedValue = $0 ? "yes" : "no" }), tint: tint)
            }
        case .text(let prompt):
            label(option.label)
            Field(prompt: prompt, text: value)
        case .secret(let prompt):
            label(option.label)
            SecureField("", text: value, prompt: Text(prompt).foregroundColor(Color.white.opacity(0.26)))
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .panel(radius: 11, fill: Color.black.opacity(0.4))
        }
    }

    /// A slider's value as text, with as many decimal places as its step has: 3, 0.5 or 0.25.
    static func number(_ value: Double, step: Double) -> String {
        if step >= 1 { return String(Int(value.rounded())) }
        let tenths = (step * 10).rounded()
        return String(format: abs(step * 10 - tenths) < 0.0001 ? "%.1f" : "%.2f", value)
    }
}
