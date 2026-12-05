import Foundation

/// Every tool in the app, shelf by shelf.
enum Catalog {
    static let all: [Tool] = ImagesShelf.tools + PDFShelf.tools + MediaShelf.tools + TextShelf.tools
        + FilesShelf.tools + MacShelf.tools + DeveloperShelf.tools + ScreensShelf.tools

    static func tool(_ id: String) -> Tool? {
        all.first { $0.info.id == id }
    }

    static func tools(in group: ToolGroup) -> [Tool] {
        all.filter { $0.info.group == group }
    }

    /// The tools that match what was typed, best first. Every word typed must be found somewhere in the
    /// tool's name, summary, shelf or search words.
    static func search(_ query: String) -> [Tool] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return all }
        let scored = all.compactMap { tool -> (Tool, Int)? in
            let info = tool.info
            let name = info.name.lowercased()
            let rest = ([info.summary, info.group.name] + info.words).joined(separator: " ").lowercased()
            var score = 0
            for word in words {
                if name.hasPrefix(word) { score += 4 }
                else if name.split(separator: " ").contains(where: { $0.hasPrefix(word) }) { score += 3 }
                else if name.contains(word) { score += 2 }
                else if rest.contains(word) { score += 1 }
                else { return nil }
            }
            return (tool, score)
        }
        return scored.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
