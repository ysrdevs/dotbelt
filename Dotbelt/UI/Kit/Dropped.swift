import SwiftUI
import UniformTypeIdentifiers

enum Dropped {
    /// The files that were dropped, in the order they were dropped, handed over on the main thread.
    static func urls(from providers: [NSItemProvider], then: @escaping ([URL]) -> Void) {
        var urls = [URL?](repeating: nil, count: providers.count)
        let group = DispatchGroup(), lock = NSLock()
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                lock.lock()
                urls[index] = url
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { then(urls.compactMap { $0 }) }
    }

    /// Asks for files or folders with the usual panel.
    static func choose(files: Bool = true, folders: Bool = true, kinds: [UTType] = []) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = files
        panel.canChooseDirectories = folders
        if !kinds.isEmpty { panel.allowedContentTypes = kinds }
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// A box to type one line into.
struct Field: View {
    let prompt: String
    @Binding var text: String
    var mono = false

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundColor(Color.white.opacity(0.26)))
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, design: mono ? .monospaced : .default))
            .foregroundStyle(Ink.primary)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .panel(radius: 11, fill: Color.black.opacity(0.4))
    }
}

/// The small label over a control.
struct ControlLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Ink.secondary)
    }
}

/// A switch with its label on the left.
struct Switch: View {
    let label: String
    @Binding var isOn: Bool
    let tint: Color

    var body: some View {
        HStack {
            ControlLabel(text: label)
            Spacer()
            Flip(isOn: $isOn, tint: tint)
        }
    }
}

/// The switch itself: a pill with a knob that slides.
struct Flip: View {
    @Binding var isOn: Bool
    let tint: Color

    var body: some View {
        Button { isOn.toggle() } label: {
            Capsule()
                .fill(isOn ? tint : Color.white.opacity(0.13))
                .frame(width: 36, height: 21)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isOn ? Color.white : Color.white.opacity(0.75))
                        .frame(width: 17, height: 17)
                        .padding(2)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.14), value: isOn)
    }
}

/// The empty state of a screen that takes files: the tool's icon, a line, and a button.
struct DropHint: View {
    let symbol: String
    let color: UInt32
    let title: String
    let lit: Bool
    var note = ""
    let choose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            DotIcon(symbol: symbol, color: color, pitch: 5, glow: lit ? 1 : 0.35)
                .padding(.bottom, 22)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Ink.primary)
                .padding(.bottom, 16)
            QuietButton(title: "Choose…", height: 34, action: choose)
            if !note.isEmpty {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.faint)
                    .multilineTextAlignment(.center)
                    .padding(.top, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
