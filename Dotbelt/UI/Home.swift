import SwiftUI

/// The first page: a display, a search box, and every tool on its shelf.
struct Home: View {
    @ObservedObject var state: AppState
    @ObservedObject private var updates = Updates.shared
    @FocusState private var searching: Bool
    @State private var targeted = false

    private let columns = [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 12)]

    var body: some View {
        let pointed = state.pointed.flatMap { Catalog.tool($0) }
        let typed = !state.query.trimmingCharacters(in: .whitespaces).isEmpty
        // What the tabs divide up: the tools for the files in hand, or what the search found, or all.
        let pool = !state.held.isEmpty ? Catalog.all.filter { AppState.fits($0, state.held) }
            : typed ? Catalog.search(state.query) : Catalog.all
        let shown = state.shelf.map { shelf in pool.filter { $0.info.group == shelf } } ?? pool
        VStack(spacing: 14) {
            DotDisplay(text: headline(pointed, shown.count), color: pointed?.info.group.color ?? state.shelf?.color ?? 0xE8E9EE)
            HStack(spacing: 10) {
                if state.held.isEmpty { search(first: shown.first) } else { holding }
                Button { state.showSettings(true) } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ink.secondary)
                        .frame(width: 46, height: 46)
                        .panel(radius: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .help("Settings")
            }
            ShelfTabs(picked: $state.shelf, pool: pool)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    // A newer version, when one is known. It keeps out of the way of a search nobody
                    // interrupted to ask about it.
                    if updates.shown, updates.asked || !state.looking { UpdateCard(updates: updates) }
                    if shown.isEmpty {
                        Text(nothing(typed))
                            .font(.system(size: 14))
                            .foregroundStyle(Ink.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    } else if state.looking || state.shelf != nil {
                        // The display and the tabs already say what these are.
                        grid(shown)
                    } else {
                        let recent = state.recent.compactMap { Catalog.tool($0) }
                        if recent.count > 1 { shelf("Used lately", color: 0xE8E9EE, recent) }
                        ForEach(ToolGroup.allCases, id: \.self) { group in
                            let tools = Catalog.tools(in: group)
                            if !tools.isEmpty { shelf(group.name, color: group.color, tools) }
                        }
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.never)
            // A fresh shelf starts at its top.
            .id(state.shelf)
            .transition(.opacity)
        }
        .padding(.horizontal, 28)
        .onAppear { searching = true }
        .onChange(of: state.focus) { _, _ in searching = true }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { state.hold($0) }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: state.held)
        .animation(.easeOut(duration: 0.16), value: state.shelf)
    }

    /// The words on the display: the tool under the pointer, the files in hand, or the shelf in view.
    private func headline(_ pointed: Tool?, _ count: Int) -> String {
        if let pointed { return pointed.info.name }
        if !state.held.isEmpty {
            let noun = state.held.contains { $0.isFolder && !$0.isPackage } ? "item" : "file"
            return "\(state.held.count) \(noun)\(state.held.count == 1 ? "" : "s") · pick a tool"
        }
        if targeted { return "Drop them anywhere" }
        if state.looking { return count == 0 ? "Nothing found" : "\(count) found" }
        if let shelf = state.shelf { return "\(shelf.name) · \(count) \(count == 1 ? "tool" : "tools")" }
        return "\(Catalog.all.count) tools · all on this Mac"
    }

    /// What to say when there is no tool to show.
    private func nothing(_ typed: Bool) -> String {
        let place = state.shelf.map { " on the \($0.name) shelf" } ?? ""
        if !state.held.isEmpty { return "No tool\(place) takes these files." }
        return typed ? "No tool\(place) matches “\(state.query)”." : "Nothing here yet."
    }

    /// The files dropped on the home page, waiting for a tool to be picked.
    private var holding: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Ink.secondary)
            Text(state.held.prefix(3).map(\.lastPathComponent).joined(separator: ", ") + (state.held.count > 3 ? " and \(state.held.count - 3) more" : ""))
                .font(.system(size: 14))
                .foregroundStyle(Ink.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button { state.hold([]) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.faint)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Put them down")
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .panel(radius: 14, edge: Color.white.opacity(0.16))
    }

    private func search(first: Tool?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Ink.secondary)
            TextField("", text: $state.query, prompt: Text("Search \(Catalog.all.count) tools").foregroundColor(Ink.faint))
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Ink.primary)
                .focused($searching)
                .onSubmit { if let first { state.show(first.info.id) } }
            if !state.query.isEmpty {
                Button { state.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.faint)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .panel(radius: 14, edge: searching ? Color.white.opacity(0.16) : Ink.line)
    }

    private func shelf(_ name: String, color: UInt32, _ tools: [Tool]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: color))
                    .frame(width: 7, height: 7)
                    .shadow(color: Color(hex: color, opacity: 0.9), radius: 4)
                Heading(text: name)
                Spacer()
            }
            .padding(.leading, 4)
            grid(tools)
        }
    }

    private func grid(_ tools: [Tool]) -> some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(tools, id: \.info.id) { tool in
                ToolTile(info: tool.info, forced: state.pointed == tool.info.id) { inside in
                    if inside { state.pointed = tool.info.id } else if state.pointed == tool.info.id { state.pointed = nil }
                } open: {
                    state.show(tool.info.id)
                }
            }
        }
    }
}

/// One tool on the home page: its icon in lights, its name, and what it does.
struct ToolTile: View {
    let info: ToolInfo
    let forced: Bool
    let point: (Bool) -> Void
    let open: () -> Void
    @State private var hovering = false
    /// The bright picture is only made once the tile has been lit for the first time.
    @State private var wasLit = false

    var body: some View {
        let lit = hovering || forced
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    DotIcon(symbol: info.symbol, color: info.group.color, glow: 0.4)
                    if lit || wasLit {
                        DotIcon(symbol: info.symbol, color: info.group.color, glow: 1, rest: false)
                            .opacity(lit ? 1 : 0)
                    }
                }
                // The words are placed from the top, so every name sits on the same line whether what
                // is under it takes one line or two.
                Text(info.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.top, 14)
                Text(info.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 3)
                Spacer(minLength: 0)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 152)
            .panel(radius: 20, fill: lit ? Ink.raised : Ink.panel, edge: lit ? Color(hex: info.group.color, opacity: 0.6) : Ink.line)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(Press())
        .onHover { inside in
            hovering = inside
            if inside { wasLit = true }
            point(inside)
        }
        .animation(.easeOut(duration: 0.16), value: lit)
    }
}

/// The tabs of the home page: every shelf together, then each on its own. A tab shows how many tools it
/// holds of those in view, so while searching, or with files in hand, it narrows what was found.
struct ShelfTabs: View {
    @Binding var picked: ToolGroup?
    let pool: [Tool]

    var body: some View {
        // In a narrow window only the picked tab keeps its number.
        ViewThatFits(in: .horizontal) {
            row(roomy: true)
            row(roomy: false)
        }
        .padding(.horizontal, 6)
        .frame(height: 46)
        .frame(maxWidth: .infinity)
        .panel(radius: 14)
    }

    private func row(roomy: Bool) -> some View {
        HStack(spacing: 0) {
            tab(nil, "All", pool.count, 0xE8E9EE, roomy)
            ForEach(ToolGroup.allCases, id: \.self) { group in
                Spacer(minLength: 2)
                tab(group, group.name, pool.filter { $0.info.group == group }.count, group.color, roomy)
            }
        }
    }

    private func tab(_ group: ToolGroup?, _ name: String, _ count: Int, _ color: UInt32, _ roomy: Bool) -> some View {
        ShelfTab(name: name, count: count, color: color, picked: picked == group, counted: roomy || picked == group) { picked = group }
    }
}

/// One tab: the shelf's light, its name, and how many tools.
struct ShelfTab: View {
    let name: String
    let count: Int
    let color: UInt32
    let picked: Bool
    /// Whether the number is shown.
    let counted: Bool
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        let empty = count == 0 && !picked
        Button(action: pick) {
            HStack(spacing: 7) {
                Circle()
                    .fill(Color(hex: color, opacity: picked ? 1 : 0.55))
                    .frame(width: 7, height: 7)
                    .shadow(color: Color(hex: color, opacity: picked ? 0.9 : 0), radius: 4)
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(picked ? Ink.primary : hovering ? Ink.primary : Ink.secondary)
                    .lineLimit(1)
                    .fixedSize()
                if counted {
                    Text("\(count)")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(picked ? Color(hex: color) : Ink.faint)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(picked ? Color(hex: color, opacity: 0.15) : Color.white.opacity(hovering ? 0.06 : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(hex: color, opacity: picked ? 0.5 : 0), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .opacity(empty ? 0.38 : 1)
        }
        .buttonStyle(Press())
        .disabled(empty)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: picked)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
