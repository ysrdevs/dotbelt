import SwiftUI
import UniformTypeIdentifiers

/// What is being turned into a code, or what was read from one.
final class QRModel: ObservableObject {
    static let shared = QRModel()

    @Published var mode = "text"
    @Published var text = Trial.text ?? ""
    @Published var network = ""
    @Published var password = ""
    @Published var correction = "M"
    @Published private(set) var found: [String]?
    @Published private(set) var problem: String?

    /// What the code will say.
    var message: String {
        mode == "wifi" ? (network.isEmpty ? "" : QRCode.wifi(name: network, password: password)) : text
    }

    func read(_ url: URL) {
        mode = "read"
        problem = nil
        found = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try QRCode.read(url) }
            DispatchQueue.main.async {
                switch result {
                case .success(let texts): self.found = texts
                case .failure(let error): self.problem = error.localizedDescription
                }
            }
        }
    }
}

struct QRScreen: View {
    @ObservedObject private var model = QRModel.shared
    @State private var targeted = false
    @State private var copied = false
    private let color = ToolGroup.files.color

    var body: some View {
        let message = model.message
        let code = model.mode == "read" ? nil : QRCode.squares(message, correction: model.correction)
        VStack(spacing: 14) {
            DotDisplay(text: headline(code?.side, message), color: model.problem == nil ? color : Look.bad)
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 14) {
                    Segmented(choices: [("text", "Text or link"), ("wifi", "Wi-Fi"), ("read", "Read a code")], value: $model.mode)
                    switch model.mode {
                    case "wifi":
                        ControlLabel(text: "Network name")
                        Field(prompt: "The name of the Wi-Fi network", text: $model.network)
                        ControlLabel(text: "Password")
                        Field(prompt: "Leave empty for an open network", text: $model.password, mono: true)
                        Text("Guests point their phone's camera at the code to join. The password is in the code, so only show it to people you would tell it to.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Ink.faint)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    case "read":
                        reading
                    default:
                        Editor(text: $model.text, tint: Color(hex: color))
                            .overlay(alignment: .topLeading) {
                                if model.text.isEmpty {
                                    Text("Type or paste a link or any text")
                                        .font(.system(size: 12.5, design: .monospaced))
                                        .foregroundStyle(Ink.faint)
                                        .padding(.horizontal, 15)
                                        .padding(.top, 10)
                                        .allowsHitTesting(false)
                                }
                            }
                            .panel(radius: 12, fill: Color.black.opacity(0.4))
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
                if model.mode != "read" {
                    VStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(code == nil ? Color.white.opacity(0.04) : Color.white)
                            if let image = QRCode.image(message, correction: model.correction, pixels: 900) {
                                Image(decorative: image, scale: 1)
                                    .interpolation(.none)
                                    .resizable()
                                    .aspectRatio(1, contentMode: .fit)
                                    .padding(4)
                            } else {
                                DotIcon(symbol: "qrcode", color: color, pitch: 5, glow: 0.35)
                            }
                        }
                        .aspectRatio(1, contentMode: .fit)
                        ControlLabel(text: "Survives damage")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Segmented(choices: [("L", "A little"), ("M", "Some"), ("H", "A lot")], value: $model.correction)
                        Spacer(minLength: 0)
                        HStack(spacing: 10) {
                            QuietButton(title: copied ? "Copied" : "Copy") { copy(message) }
                                // With nothing to copy it is dimmed, as Save is beside it.
                                .opacity(code == nil ? 0.5 : 1)
                            MainButton(title: "Save…", enabled: code != nil) { save(message) }
                                .keyboardShortcut(.defaultAction)
                        }
                        .disabled(code == nil)
                    }
                    .padding(18)
                    .frame(width: 344)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .panel()
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { if let first = $0.first { model.read(first) } }
            return true
        }
        .animation(.easeOut(duration: 0.16), value: model.mode)
    }

    @ViewBuilder private var reading: some View {
        if let found = model.found, !found.isEmpty {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Array(found.enumerated()), id: \.offset) { _, text in
                        CopyRow(label: text.hasPrefix("http") ? "Link" : "Text", value: text, copied: false) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                    }
                }
            }
            QuietButton(title: "Read another…", height: 34) { choose() }
        } else {
            DropHint(
                symbol: "qrcode.viewfinder", color: color,
                title: model.found == nil ? "Drop a picture with a code in it" : "No code was found in that picture",
                lit: targeted, note: "QR codes and ordinary barcodes are both read."
            ) { choose() }
        }
    }

    private func headline(_ side: Int?, _ message: String) -> String {
        if model.mode == "read" {
            if model.problem != nil { return "That could not be opened" }
            guard let found = model.found else { return "Drop a picture" }
            return found.isEmpty ? "No code found" : "\(found.count) \(found.count == 1 ? "code" : "codes") found"
        }
        if message.isEmpty { return model.mode == "wifi" ? "Type the network name" : "Type something" }
        guard let side else { return "Too long for a code" }
        return "QR code · \(side) × \(side)"
    }

    private func choose() {
        if let first = Dropped.choose(folders: false, kinds: [.image]).first { model.read(first) }
    }

    private func copy(_ message: String) {
        guard let image = QRCode.image(message, correction: model.correction) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))])
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
    }

    private func save(_ message: String) {
        guard let image = QRCode.image(message, correction: model.correction) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "QR code.png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? Picture.save(image, to: url, as: .png)
    }
}
