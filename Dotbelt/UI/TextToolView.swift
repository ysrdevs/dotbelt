import SwiftUI

/// The working area of a tool that works on text: what you type on the left, the result beside it, and
/// the settings on the right.
struct TextToolView: View {
    @ObservedObject var session: TextSession
    @State private var copied = false

    private var tool: TextTool { session.tool }
    private var color: UInt32 { tool.info.group.color }

    var body: some View {
        let result = session.result
        VStack(spacing: 14) {
            if session.working {
                // A light runs along under the word for as long as the tool takes.
                TimelineView(.periodic(from: .now, by: 1.0 / 30)) { moment in
                    DotDisplay(text: "Working", color: color, progress: moment.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6)
                }
            } else {
                DotDisplay(text: result.status.isEmpty ? waiting : result.status, color: result.failed ? Look.bad : color)
            }
            HStack(alignment: .top, spacing: 14) {
                if tool.slots.count == 1, !tool.slots[0].tall {
                    // One short line to type: it goes across the top, and the answer has the full width under it.
                    VStack(spacing: 14) {
                        slot(tool.slots[0])
                        output(result)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    if !tool.slots.isEmpty {
                        VStack(spacing: 14) {
                            ForEach(tool.slots, id: \.key) { slot in
                                self.slot(slot)
                            }
                        }
                        .frame(maxWidth: tool.table ? 250 : .infinity, maxHeight: .infinity, alignment: .top)
                    }
                    output(result)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if !tool.options.isEmpty || tool.button != nil {
                    VStack(alignment: .leading, spacing: 16) {
                        if !tool.options.isEmpty {
                            Heading(text: "Options")
                            OptionsView(options: tool.options, settings: $session.settings, tint: Color(hex: color))
                        }
                        Spacer(minLength: 0)
                        if let button = tool.button {
                            MainButton(title: button) { session.refresh() }
                                .frame(maxWidth: .infinity)
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(18)
                    .frame(width: 264)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .panel()
                }
            }
        }
    }

    /// What the display says before there is an answer: what to do next.
    private var waiting: String {
        if tool.slots.isEmpty { return tool.info.name }
        let typed = tool.slots.contains { !(session.input[$0.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if typed, let button = tool.button { return "Press \(button)" }
        return "Type or paste"
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { session.input[key] ?? "" }, set: { session.input[key] = $0 })
    }

    @ViewBuilder private func slot(_ slot: TextSlot) -> some View {
        let text = binding(slot.key)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Heading(text: slot.label)
                Spacer()
                PaneButton(title: "Paste") {
                    if let pasted = NSPasteboard.general.string(forType: .string) { text.wrappedValue = pasted }
                }
                if !text.wrappedValue.isEmpty {
                    PaneButton(title: "Clear") { text.wrappedValue = "" }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            if slot.tall {
                Editor(text: text, tint: Color(hex: color))
                    .overlay(alignment: .topLeading) {
                        if text.wrappedValue.isEmpty {
                            Text(slot.prompt)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(Ink.faint)
                                .padding(.horizontal, 15)
                                .padding(.top, 12)
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                TextField("", text: text, prompt: Text(slot.prompt).foregroundColor(Ink.faint))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Ink.primary)
                    .padding(.horizontal, 15)
                    .padding(.bottom, 14)
            }
        }
        .frame(maxHeight: slot.tall ? .infinity : nil)
        .panel()
    }

    private func output(_ result: TextResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Heading(text: result.failed ? "Problem" : "Result")
                Spacer()
                if !result.text.isEmpty, !result.failed {
                    PaneButton(title: copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                    }
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            Editor(
                text: .constant(result.text), editable: false, marks: result.marks, tint: Color(hex: color),
                color: result.failed ? NSColor(Ink.bad) : nil, wraps: !tool.table || result.failed
            )
        }
        .panel(edge: result.failed ? Ink.bad.opacity(0.4) : Ink.line)
    }
}

/// A small text button in the top bar of a pane.
struct PaneButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Ink.secondary)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(Press())
    }
}

/// A plain text area that does not change what is typed: no smart quotes, dashes or corrections.
struct Editor: NSViewRepresentable {
    @Binding var text: String
    var editable = true
    var marks: [Mark] = []
    var tint: Color
    var color: NSColor? = nil
    /// False for a table: long lines run on, and the pane scrolls sideways to them.
    var wraps = true

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.isRichText = false
        view.font = Self.font
        view.textColor = color ?? Self.ink
        view.drawsBackground = false
        view.isEditable = editable
        view.isSelectable = true
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.textContainerInset = NSSize(width: 10, height: 10)
        view.insertionPointColor = NSColor(tint)
        view.selectedTextAttributes = [.backgroundColor: NSColor(tint).withAlphaComponent(0.35)]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        Self.lay(view, in: scroll, wraps: wraps)
        return scroll
    }

    /// Sets whether lines are broken at the pane's edge or run on past it.
    private static func lay(_ view: NSTextView, in scroll: NSScrollView, wraps: Bool) {
        guard view.textContainer?.widthTracksTextView != wraps else { return }
        let far = CGFloat.greatestFiniteMagnitude
        view.isHorizontallyResizable = !wraps
        view.textContainer?.widthTracksTextView = wraps
        view.textContainer?.containerSize = NSSize(width: wraps ? scroll.contentSize.width : far, height: far)
        view.maxSize = NSSize(width: far, height: far)
        if wraps { view.setFrameSize(NSSize(width: scroll.contentSize.width, height: view.frame.height)) }
        scroll.hasHorizontalScroller = !wraps
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        Self.lay(view, in: scroll, wraps: wraps)
        if view.string != text { view.string = text }
        guard !editable, let storage = view.textStorage else { return }
        let all = NSRange(location: 0, length: storage.length)
        storage.setAttributes([.font: Self.font, .foregroundColor: color ?? Self.ink], range: all)
        for mark in marks where NSMaxRange(mark.range) <= storage.length {
            switch mark.kind {
            case .added: storage.addAttribute(.backgroundColor, value: NSColor(Color(hex: 0x4FCB7A, opacity: 0.26)), range: mark.range)
            case .removed: storage.addAttribute(.backgroundColor, value: NSColor(Color(hex: Look.bad, opacity: 0.3)), range: mark.range)
            case .found: storage.addAttribute(.backgroundColor, value: NSColor(tint).withAlphaComponent(0.34), range: mark.range)
            case .quiet: storage.addAttribute(.foregroundColor, value: NSColor(white: 1, alpha: 0.4), range: mark.range)
            }
        }
    }

    private static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    private static let ink = NSColor(white: 1, alpha: 0.9)

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: Editor

        init(_ parent: Editor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, parent.editable else { return }
            parent.text = view.string
        }
    }
}
