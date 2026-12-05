import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// The working area of a tool that takes files: a display, the files, the settings, and the button.
struct FileToolView: View {
    @ObservedObject var session: FileSession
    @State private var targeted = false
    @State private var folder = Destination.label

    private var tool: FileTool { session.tool }
    private var color: UInt32 { tool.info.group.color }

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: session.headline, color: color, progress: session.fraction)
            HStack(alignment: .top, spacing: 14) {
                Group {
                    if session.items.isEmpty { empty } else { list }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .panel(edge: targeted ? Color(hex: color, opacity: 0.85) : Ink.line)
                if !tool.options.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        Heading(text: "Options")
                        // More options than a small window has room for can be scrolled to.
                        ScrollView {
                            OptionsView(options: tool.options, settings: $session.settings, tint: Color(hex: color))
                                .padding(.horizontal, 18)
                                .padding(.bottom, 18)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .padding(.horizontal, -18)
                        .padding(.bottom, -18)
                    }
                    .padding(18)
                    .frame(width: 284)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .panel()
                    .disabled(session.phase != .idle)
                    .opacity(session.phase == .idle ? 1 : 0.55)
                }
            }
            footer
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { session.add($0) }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: session.phase)
        .animation(.easeOut(duration: 0.18), value: session.items)
        .animation(.easeOut(duration: 0.18), value: session.made.count)
    }

    private var empty: some View {
        VStack(spacing: 0) {
            DotIcon(symbol: tool.info.symbol, color: color, pitch: 5, glow: targeted ? 1 : 0.35)
                .padding(.bottom, 22)
            Text("Drop \(Noun.of(tool, count: 2)) here")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Ink.primary)
            Text(tool.takesFolders ? "or choose them" : "or a folder of them")
                .font(.system(size: 12.5))
                .foregroundStyle(Ink.secondary)
                .padding(.top, 4)
                .padding(.bottom, 18)
            QuietButton(title: "Choose…", height: 34) { choose() }
            Text("Your originals are never changed.")
                .font(.system(size: 11.5))
                .foregroundStyle(Ink.faint)
                .padding(.top, 22)
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(session.joined) { made in
                        ResultRow(made: made, color: color)
                    }
                    ForEach(session.items) { item in
                        FileRow(
                            item: item, made: session.result(for: item), working: session.isBusy(item), color: color,
                            idle: session.phase == .idle,
                            ordered: tool.inOrder, sized: tool.aboutSize, remove: { session.remove(item) }, move: { session.move(item, by: $0) }
                        )
                    }
                }
                .padding(8)
            }
            if session.phase == .idle {
                Rectangle().fill(Ink.line).frame(height: 1)
                HStack {
                    QuietButton(title: "Add more…", symbol: "plus", height: 30) { choose() }
                    Spacer()
                    if tool.inOrder {
                        Text("They are joined in this order.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Ink.faint)
                    }
                    Spacer()
                    QuietButton(title: "Clear", height: 30) { session.reset() }
                }
                .padding(10)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if tool.saves {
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
            }
            if let problem = session.problem {
                Text(problem)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Ink.bad)
                    .lineLimit(2)
            }
            Spacer()
            switch session.phase {
            case .idle:
                if let forecast = session.forecast {
                    Text(forecast)
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Ink.secondary)
                        .padding(.trailing, 4)
                        .transition(.opacity)
                }
                MainButton(title: runTitle, enabled: session.ready) { session.run() }
                    .keyboardShortcut(.defaultAction)
            case .working:
                QuietButton(title: "Stop") { session.stop() }
            case .finished:
                if tool.saves {
                    QuietButton(title: "Start over") { session.reset() }
                    MainButton(title: "Show in Finder") { reveal() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    MainButton(title: "Start over") { session.reset() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(height: 40)
    }

    private var runTitle: String {
        let count = session.items.count
        if count == 0 { return tool.verb }
        if count < tool.least { return "Add \(tool.least - count) more" }
        return "\(tool.verb) \(tool.link.isEmpty ? "" : tool.link + " ")\(count) \(Noun.of(tool, count: count))"
    }

    private func choose() {
        let onlyFolders = tool.takesFolders && tool.accepts == [.folder]
        session.add(Dropped.choose(files: !onlyFolders, kinds: tool.takesFolders ? [] : tool.accepts))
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

    private func reveal() {
        let files = session.made.compactMap { $0.output.file }
        if files.isEmpty {
            NSWorkspace.shared.open(Destination.folder)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(files)
        }
    }
}

/// A small picture of a file.
struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .aspectRatio(contentMode: image == nil ? .fit : .fill)
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .task(id: url) {
                // A small picture of a page of text is a white square; the file's icon says more.
                guard let kind = UTType(filenameExtension: url.pathExtension), [UTType.image, .movie, .pdf].contains(where: { kind.conforms(to: $0) }) else { return }
                let request = QLThumbnailGenerator.Request(
                    fileAt: url, size: CGSize(width: 36, height: 36), scale: 2, representationTypes: .thumbnail
                )
                if let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                    image = made.nsImage
                }
            }
    }
}

/// One of the files given to the tool, and what became of it.
struct FileRow: View {
    let item: FileSession.Item
    let made: FileSession.Made?
    /// True while this file is the one being worked on.
    var working = false
    let color: UInt32
    let idle: Bool
    let ordered: Bool
    /// True when the tool is for making files smaller, so a saving is shown as a number.
    var sized = false
    let remove: () -> Void
    let move: (Int) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(url: item.url)
            VStack(alignment: .leading, spacing: 2) {
                Text(made?.output.file?.lastPathComponent ?? item.url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                detail
            }
            Spacer(minLength: 8)
            if let made {
                Change(before: item.bytes, made: made, color: color, sized: sized)
                    .transition(.opacity)
            } else if working {
                WorkingDots(color: color)
                    .frame(width: WorkingDots.size.width, height: WorkingDots.size.height)
                    .padding(.trailing, 2)
                    .transition(.opacity)
            } else if idle, hovering {
                if ordered {
                    SmallIcon(symbol: "chevron.up") { move(-1) }
                    SmallIcon(symbol: "chevron.down") { move(1) }
                }
                SmallIcon(symbol: "xmark") { remove() }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? Color.white.opacity(0.045) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) {
            NSWorkspace.shared.activateFileViewerSelecting([made?.output.file ?? item.url])
        }
        .onDrag { NSItemProvider(contentsOf: made?.output.file ?? item.url) ?? NSItemProvider() }
    }

    /// The text a tool gave, when it is one line. A long line is cut in its middle; all of it is copied.
    private static func brief(_ output: Output) -> String {
        guard let text = output.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.contains("\n") else { return "" }
        return text
    }

    /// Whether what was made is the same kind of thing as what it was made from, so their sizes are
    /// worth showing side by side: a picture and a picture, but not a picture and the text read from it.
    private static func alike(_ before: URL, _ after: URL?) -> Bool {
        guard let after, let one = UTType(filenameExtension: before.pathExtension), let two = UTType(filenameExtension: after.pathExtension) else { return false }
        return one == two || [UTType.image, .movie, .audio, .pdf].contains { one.conforms(to: $0) && two.conforms(to: $0) }
    }

    @ViewBuilder private var detail: some View {
        if let made, made.output.failed {
            Text([made.output.note, FileRow.brief(made.output)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Ink.bad)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        } else if let made {
            let note = made.output.note.isEmpty ? "" : " · " + made.output.note
            Text(made.bytes > 0
                ? (FileRow.alike(item.url, made.output.file) ? "\(Bytes.text(item.bytes)) → " : "") + "\(Bytes.text(made.bytes))\(note)"
                : [made.output.note, FileRow.brief(made.output)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        } else {
            Text(Bytes.text(item.bytes))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Ink.secondary)
        }
    }
}

/// Three dots that light one after another, beside a file that is being worked on. The window server
/// moves them, so they cost the app nothing however many rows show them.
struct WorkingDots: NSViewRepresentable {
    let color: UInt32

    static let size = CGSize(width: 21, height: 5)

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: CGRect(origin: .zero, size: WorkingDots.size))
        view.wantsLayer = true
        let row = CAReplicatorLayer()
        row.frame = view.bounds
        row.instanceCount = 3
        row.instanceTransform = CATransform3DMakeTranslation(8, 0, 0)
        row.instanceDelay = 0.16
        let dot = CALayer()
        dot.frame = CGRect(x: 0, y: 0, width: 5, height: 5)
        dot.cornerRadius = 2.5
        dot.backgroundColor = NSColor(Color(hex: color)).cgColor
        dot.opacity = 0.22
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.22
        pulse.duration = 0.64
        pulse.repeatCount = .infinity
        pulse.isRemovedOnCompletion = false
        dot.add(pulse, forKey: "pulse")
        row.addSublayer(dot)
        view.layer?.addSublayer(row)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// How much smaller or larger the new file is, or a tick when size is not the point.
struct Change: View {
    let before: Int64
    let made: FileSession.Made
    let color: UInt32
    var sized = true

    private var share: Int {
        guard sized, before > 0, made.bytes > 0, made.bytes < before, made.output.file?.isFolder == false else { return 0 }
        return Int((Double(before - made.bytes) / Double(before) * 100).rounded())
    }

    var body: some View {
        if made.output.failed {
            HStack(spacing: 6) {
                // What was found can still be copied when it is not what was hoped for.
                if let text = made.output.text { copy(text) }
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.bad)
                    .frame(width: 24, height: 24)
            }
        } else if let text = made.output.text {
            copy(text)
        } else if share > 0 {
            // Only a saving is worth a number, and only where saving is the point; a file that grew
            // or stayed much the same gets a tick.
            Text("−\(share)%")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(Color(hex: color))
        } else {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color(hex: color))
        }
    }
}

extension Change {
    private func copy(_ text: String) -> some View {
        SmallIcon(symbol: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        .help("Copy")
    }
}

/// A result that came from all the files together.
struct ResultRow: View {
    let made: FileSession.Made
    let color: UInt32

    var body: some View {
        HStack(spacing: 12) {
            if let file = made.output.file { Thumbnail(url: file) }
            VStack(alignment: .leading, spacing: 2) {
                Text(made.output.file?.lastPathComponent ?? made.output.note)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text([made.bytes > 0 ? Bytes.text(made.bytes) : "", made.output.note].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Ink.secondary)
            }
            Spacer()
            Image(systemName: made.output.failed ? "exclamationmark.triangle.fill" : "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(made.output.failed ? Ink.bad : Color(hex: color))
        }
        .padding(.horizontal, 10)
        .frame(height: 56)
        .panel(radius: 12, fill: Color(hex: color, opacity: 0.09), edge: Color(hex: color, opacity: 0.35))
        .padding(.bottom, 6)
        .onTapGesture(count: 2) {
            if let file = made.output.file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        .onDrag { made.output.file.flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
    }
}

/// A small round button with only a symbol.
struct SmallIcon: View {
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Ink.secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(Press())
    }
}
