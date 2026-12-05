import PDFKit
import SwiftUI

/// The address typed into Web Page to PDF, the paper chosen, and what was last saved.
///
/// For a picture of the screen: DOTBELT_TEXT gives the address, DOTBELT_RUN=1 presses Save, and
/// DOTBELT_WEB=loading shows the screen as it is part of the way through loading a page, with
/// nothing loaded at all.
final class WebPageModel: ObservableObject {
    static let shared = WebPageModel()

    enum Phase: Equatable {
        case idle
        case working(Double)
        /// What was saved, how large it is, and how many seconds it took.
        case saved(WebPDF.Saved, Int64, Double)
        case failed(String)
    }

    @Published var address: String {
        didSet { if address != oldValue { changed() } }
    }
    @Published var paper = "a4" {
        didSet { if paper != oldValue { changed() } }
    }
    @Published var margin = "normal" {
        didSet { if margin != oldValue { changed() } }
    }
    @Published private(set) var phase = Phase.idle
    /// The first pages of the PDF that was saved, as pictures.
    @Published private(set) var pictures: [CGImage] = []
    private var flag = StopFlag()

    /// No more pages than this are drawn. A long page has hundreds, and the first few say enough.
    static let most = 8

    init() {
        address = Trial.text ?? ""
        if ProcessInfo.processInfo.environment["DOTBELT_WEB"] == "loading" {
            phase = .working(0.46)
        } else if Trial.presses {
            save()
        }
    }

    /// The address as it will be asked for. Nil when what is typed is not one.
    var target: URL? { WebPDF.address(address) }

    /// The site or file being asked for, in a few words.
    var name: String {
        guard let target else { return "" }
        if target.isFileURL { return target.lastPathComponent }
        let host = target.host ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var isWorking: Bool {
        if case .working = phase { return true }
        return false
    }

    /// Something was typed or chosen: what was saved is of the old page.
    private func changed() {
        guard !isWorking else { return }
        phase = .idle
        pictures = []
    }

    func save() {
        guard !isWorking else { return }
        guard let target else {
            phase = .failed("That is not a web address.")
            return
        }
        let flag = StopFlag()
        self.flag = flag
        phase = .working(0)
        pictures = []
        Trial.busy = true
        let folder = Destination.folder, paper = self.paper, margin = self.margin, began = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try WebPDF.save(page: target, into: folder, paper: paper, margin: margin, progress: { [weak self] fraction in
                    guard let self, self.flag === flag, self.isWorking else { return }
                    self.phase = .working(fraction)
                }, stopped: { flag.isSet })
            }
            let seconds = Date().timeIntervalSince(began)
            let pictures = (try? result.get()).map { WebPageModel.pictures(of: $0.file) } ?? []
            DispatchQueue.main.async {
                Trial.busy = false
                guard self.flag === flag else { return }
                switch result {
                case .success(let saved):
                    self.pictures = pictures
                    self.phase = .saved(saved, saved.file.bytes, seconds)
                case .failure(let error):
                    self.phase = error is Stopped ? .idle : .failed(error.localizedDescription)
                }
            }
        }
    }

    func stop() {
        flag.set()
    }

    /// Ready for another page.
    func clear() {
        guard !isWorking else { return }
        address = ""
        phase = .idle
        pictures = []
    }

    private static func pictures(of file: URL) -> [CGImage] {
        guard let document = PDFDocument(url: file) else { return [] }
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        // A page does not keep its PDF alive, so the PDF is held while the pictures are made.
        return withExtendedLifetime(document) {
            (0..<min(document.pageCount, most)).compactMap { index in
                document.page(at: index).flatMap { PageOrder.thumbnail($0, side: 300, scale: scale) }
            }
        }
    }
}

/// Web Page to PDF: a box for the address, the paper to print on, and the pages that came out.
struct WebPageScreen: View {
    @ObservedObject private var model = WebPageModel.shared
    @State private var folder = Destination.label
    private let color = ToolGroup.pdf.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: failed ? Look.bad : color, progress: fraction)
            HStack(spacing: 10) {
                Field(prompt: "example.com/page", text: $model.address, mono: true)
                    .onSubmit { model.save() }
                    .disabled(model.isWorking)
                PaneButton(title: "Paste") {
                    if let pasted = NSPasteboard.general.string(forType: .string) {
                        model.address = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .disabled(model.isWorking)
            }
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .frame(height: 54)
            .panel()
            HStack(alignment: .top, spacing: 14) {
                stage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .panel()
                choices
                    .padding(18)
                    .frame(width: 284)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .panel()
            }
            footer
        }
        .onDrop(of: [.url], isTargeted: nil) { providers in
            Dropped.urls(from: providers) { urls in
                if let first = urls.first, !model.isWorking { model.address = first.isFileURL ? first.path : first.absoluteString }
            }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: model.phase)
    }

    private var failed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    private var fraction: Double? {
        if case .working(let fraction) = model.phase { return fraction }
        return nil
    }

    private var headline: String {
        switch model.phase {
        case .idle:
            if model.address.allSatisfy(\.isWhitespace) { return "Type an address" }
            return model.target == nil ? "Not a web address" : "Ready · \(model.name)"
        case .working(let fraction):
            return fraction < 0.7 ? "Loading \(model.name)" : "Making pages"
        case .saved(let saved, let bytes, _):
            return "Saved · \(PDFPages.count(saved.pages, "page", "pages")) · \(Bytes.text(bytes))"
        case .failed:
            return "That did not work"
        }
    }

    // MARK: The stage

    @ViewBuilder private var stage: some View {
        switch model.phase {
        case .saved(let saved, _, _) where !model.pictures.isEmpty:
            pages(saved)
        case .working:
            hint(lit: true, title: "Loading \(model.name)", note: "It is printed as soon as it has all come.")
        case .failed(let why):
            hint(lit: false, title: why, note: "Check the address and try again.")
        default:
            hint(lit: false, title: "Type or paste the address of a page", note: "It is saved as a PDF with real pages, and its links still work.")
        }
    }

    private func hint(lit: Bool, title: String, note: String) -> some View {
        VStack(spacing: 0) {
            ZStack {
                DotIcon(symbol: "safari", color: color, pitch: 5, glow: 0.35)
                    .opacity(lit ? 0 : 1)
                DotIcon(symbol: "safari", color: color, pitch: 5, glow: 1)
                    .opacity(lit ? 1 : 0)
            }
            .padding(.bottom, 22)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(failed ? Ink.bad : Ink.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.bottom, 8)
            Text(note)
                .font(.system(size: 12.5))
                .foregroundStyle(Ink.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The pages that were saved, side by side, with the PDF's name over them.
    private func pages(_ saved: WebPDF.Saved) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Heading(text: "Saved")
                Text(saved.file.lastPathComponent)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if saved.pages > model.pictures.count {
                    Text("The first \(model.pictures.count) of \(saved.pages) pages")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Ink.faint)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
            Rectangle().fill(Ink.line).frame(height: 1)
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(Array(model.pictures.enumerated()), id: \.offset) { index, picture in
                        VStack(spacing: 8) {
                            Image(decorative: picture, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                            Text("\(index + 1)")
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .foregroundStyle(Ink.secondary)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
        }
        .onDrag { NSItemProvider(contentsOf: saved.file) ?? NSItemProvider() }
    }

    // MARK: The choices

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Heading(text: "Options")
                .padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 8) {
                ControlLabel(text: "Paper")
                Segmented(choices: [("a4", "A4"), ("letter", "Letter")], value: $model.paper)
            }
            .padding(.bottom, 18)
            VStack(alignment: .leading, spacing: 8) {
                ControlLabel(text: "Margins")
                Segmented(choices: [("narrow", "Narrow"), ("normal", "Normal"), ("wide", "Wide")], value: $model.margin)
            }
            Spacer(minLength: 12)
            readings
                .padding(.bottom, 12)
            // One line, or the column is taller than the smallest window has room for.
            Text("Goes online only to load the page.")
                .font(.system(size: 11))
                .foregroundStyle(Ink.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(model.isWorking)
        .opacity(model.isWorking ? 0.55 : 1)
    }

    /// How many pages came out, how large the PDF is and how long it took, in lights.
    private var readings: some View {
        var pages: String?, size: String?, unit = "KB", time: String?
        if case .saved(let saved, let bytes, let seconds) = model.phase {
            pages = String(saved.pages)
            let parts = Bytes.text(bytes).split(separator: " ").map(String.init)
            size = parts.first
            unit = parts.count > 1 ? parts[1] : unit
            time = String(format: seconds < 10 ? "%.1f" : "%.0f", seconds)
        }
        return HStack(spacing: 8) {
            reading(pages, pages == "1" ? "page" : "pages")
            reading(size, unit)
            reading(time, "seconds")
        }
    }

    private func reading(_ value: String?, _ unit: String) -> some View {
        VStack(spacing: 8) {
            DotLine(text: value ?? "--", color: value == nil ? 0x55575E : color, pitch: 3, glow: value == nil ? 0 : 0.62)
                .frame(height: 21)
            Text(unit)
                .font(.system(size: 10.5))
                .foregroundStyle(Ink.secondary)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .panel(radius: 12, fill: Color.black.opacity(0.4))
    }

    // MARK: The foot

    private var footer: some View {
        HStack(spacing: 10) {
            Button { chooseFolder() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                    Text("Saves to \(folder)")
                }
                .font(.system(size: 12))
                .foregroundStyle(Ink.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Choose where new files go")
            Spacer()
            switch model.phase {
            case .working:
                QuietButton(title: "Stop") { model.stop() }
            case .saved(let saved, _, _):
                QuietButton(title: "Another page") { model.clear() }
                MainButton(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([saved.file]) }
                    .keyboardShortcut(.defaultAction)
            default:
                MainButton(title: "Save as PDF", enabled: model.target != nil) { model.save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(height: 40)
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
