import Foundation

/// The tools on this shelf, in the order they are shown. To add one, write its file in this folder and
/// add it here.
enum TextShelf {
    static let tools: [Tool] = [
        ExtractText(), WordCounter(), FindReplace(), CaseConverter(), SortLines(), Markdown(),
    ]
}
