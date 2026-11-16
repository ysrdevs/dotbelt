import SwiftUI

/// The first page: a display, a search box, and every tool on its shelf.
struct Home: View {
    @ObservedObject var state: AppState
    @FocusState private var searching: Bool
    @State private var targeted = false

    private let columns = [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 12)]

    var body: some View {
        let found = Catalog.search(state.query)
        let pointed = state.pointed.flatMap { Catalog.tool($0) }
        VStack(spacing: 14) {
            DotDisplay(
                text: pointed?.info.name ?? (state.held.isEmpty
                    ? (targeted ? "Drop them anywhere" : "\(Catalog.all.count) tools · all on this Mac")
                    : "\(state.held.count) \(state.held.count == 1 ? "file" : "files") · pick a tool"),
                color: pointed?.info.group.color ?? 0xE8E9EE
            )
            if state.held.isEmpty { search(first: found.first) } else { holding }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if !state.held.isEmpty {
                        let fitting = Catalog.all.filter { AppState.fits($0, state.held) }
                        if fitting.isEmpty {
                            Text("No tool takes these files.")
                                .font(.system(size: 14))
                                .foregroundStyle(Ink.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 60)
                        } else {
                            shelf("Tools for these", color: 0xE8E9EE, fitting)
                        }
                    } else if state.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        let recent = state.recent.compactMap { Catalog.tool($0) }
                        if recent.count > 1 { shelf("Used lately", color: 0xE8E9EE, recent) }
                        ForEach(ToolGroup.allCases, id: \.self) { group in
                            let tools = Catalog.tools(in: group)
                            if !tools.isEmpty { shelf(group.name, color: group.color, tools) }
                        }
                    } else if found.isEmpty {
                        Text("No tool matches “\(state.query)”.")
                            .font(.system(size: 14))
                            .foregroundStyle(Ink.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    } else {
                        shelf("\(found.count) found", color: 0xE8E9EE, found)
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, 28)
        .onAppear { searching = true }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            Dropped.urls(from: providers) { state.hold($0) }
            return true
        }
        .animation(.easeOut(duration: 0.18), value: state.held)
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
}

/// One tool on the home page: its icon in lights, its name, and what it does.
struct ToolTile: View {
    let info: ToolInfo
    let forced: Bool
    let point: (Bool) -> Void
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        let lit = hovering || forced
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    DotIcon(symbol: info.symbol, color: info.group.color, glow: 0.4)
                    DotIcon(symbol: info.symbol, color: info.group.color, glow: 1, rest: false)
                        .opacity(lit ? 1 : 0)
                }
                Spacer(minLength: 10)
                Text(info.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(info.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 3)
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
            point(inside)
        }
        .animation(.easeOut(duration: 0.16), value: lit)
    }
}
