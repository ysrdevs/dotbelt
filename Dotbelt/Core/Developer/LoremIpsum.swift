import Foundation

/// Makes filler text out of the old Latin words printers use: so many paragraphs, sentences or words.
/// Sentences come in different lengths and paragraphs in different sizes, as they do in real writing.
struct LoremIpsum: TextTool {
    let info = ToolInfo(
        id: "lorem-ipsum", name: "Lorem Ipsum", summary: "Make filler text by the paragraph, sentence or word.",
        group: .developer, symbol: "paragraphsign",
        words: ["placeholder", "dummy", "filler", "latin", "text", "sample", "mockup", "copy", "greeking", "lipsum"]
    )
    let slots: [TextSlot] = []
    let button: String? = "Generate"
    let options = [
        Option(key: "make", label: "Make", kind: .pick([("paragraphs", "Paragraphs"), ("sentences", "Sentences"), ("words", "Words")]), start: "paragraphs"),
        Option(key: "count", label: "How many", kind: .slider(1...100, step: 1, unit: ""), start: "3"),
        Option(key: "start", label: "Start with Lorem ipsum", kind: .toggle, start: "yes"),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        var source = SystemRandomNumberGenerator()
        return run(settings, using: &source)
    }

    /// The same, with the chance coming from `source`: the same source gives the same text.
    func run<Random: RandomNumberGenerator>(_ settings: Settings, using source: inout Random) -> TextResult {
        let count = min(max(settings.whole("count"), 1), LoremIpsum.most)
        var opening = settings.flag("start")
        /// The next sentence, of a length drawn by chance unless one is given. Only the first can be
        /// the opening, and it is drawn long enough to be said whole.
        func sentence(_ length: Int? = nil) -> String {
            defer { opening = false }
            var words = length ?? LoremIpsum.length(using: &source)
            if length == nil, opening { words = max(words, LoremIpsum.opening.count) }
            return LoremIpsum.sentence(words, opening: opening, using: &source)
        }

        let text: String, label: String
        switch settings["make"] {
        case "words":
            var sentences: [String] = [], left = count
            while left > 0 {
                var length = LoremIpsum.length(using: &source)
                // The opening is given room to be said whole, when that many words are asked for.
                if opening { length = max(length, LoremIpsum.opening.count) }
                // The last sentence takes what is left, and a word or two are never left over on their own.
                if length > left || left - length < 3 { length = left }
                sentences.append(sentence(length))
                left -= length
            }
            text = sentences.joined(separator: " ")
            label = ""
        case "sentences":
            text = (0..<count).map { _ in sentence() }.joined(separator: " ")
            label = "\(count) \(count == 1 ? "SENTENCE" : "SENTENCES") · "
        default:
            text = (0..<count).map { _ in
                // Three to seven sentences, most often five.
                let sentences = 3 + Int.random(in: 0...2, using: &source) + Int.random(in: 0...2, using: &source)
                return (0..<sentences).map { _ in sentence() }.joined(separator: " ")
            }.joined(separator: "\n\n")
            label = "\(count) \(count == 1 ? "PARAGRAPH" : "PARAGRAPHS") · "
        }
        let words = text.split { $0 == " " || $0 == "\n" }.count
        return TextResult(text: text, status: "\(label)\(words) \(words == 1 ? "WORD" : "WORDS")")
    }

    /// The most paragraphs, sentences or words made at once, however many are asked for.
    static let most = 1000

    /// How many words the next sentence has. One in six is short; the rest gather round a dozen words.
    static func length<Random: RandomNumberGenerator>(using source: inout Random) -> Int {
        if Int.random(in: 0..<6, using: &source) == 0 { return Int.random(in: 3...6, using: &source) }
        return 6 + Int.random(in: 0...6, using: &source) + Int.random(in: 0...6, using: &source)
    }

    /// One sentence of `length` words: a capital at the start, a full stop at the end, and a comma now
    /// and then in the longer ones. With `opening` it begins "Lorem ipsum dolor sit amet".
    static func sentence<Random: RandomNumberGenerator>(_ length: Int, opening: Bool = false, using source: inout Random) -> String {
        var words = opening ? Array(LoremIpsum.opening.prefix(length)) : []
        while words.count < max(length, 1) {
            let word = vocabulary[Int.random(in: 0..<vocabulary.count, using: &source)]
            if word != words.last { words.append(word) }
        }
        var text = "", run = 0
        for (index, word) in words.enumerated() {
            text += index == 0 ? word.prefix(1).uppercased() + word.dropFirst() : word
            let left = words.count - index - 1
            if left == 0 { break }
            run += 1
            let comma: Bool
            if opening, index < LoremIpsum.opening.count {
                // The opening has its commas where they have always been: after "amet" and after "elit".
                comma = index == 4 || (index == 7 && left > 1)
            } else {
                comma = run >= 3 && left >= 3 && Int.random(in: 0..<8, using: &source) == 0
            }
            if comma { run = 0 }
            text += comma ? ", " : " "
        }
        return text + "."
    }

    /// How the text has begun since the 1500s.
    static let opening = ["lorem", "ipsum", "dolor", "sit", "amet", "consectetur", "adipiscing", "elit"]

    /// The words to draw from: those of the passage of Cicero that the filler text was cut from.
    static let vocabulary: [String] = """
    lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua enim ad
    minim veniam quis nostrud exercitation ullamco laboris nisi aliquip ex ea commodo consequat duis aute irure in reprehenderit
    voluptate velit esse cillum eu fugiat nulla pariatur excepteur sint occaecat cupidatat non proident sunt culpa qui officia
    deserunt mollit anim id est laborum perspiciatis unde omnis iste natus error voluptatem accusantium doloremque laudantium totam
    rem aperiam eaque ipsa quae ab illo inventore veritatis quasi architecto beatae vitae dicta explicabo nemo ipsam quia voluptas
    aspernatur aut odit fugit consequuntur magni dolores eos ratione sequi nesciunt neque porro quisquam dolorem adipisci numquam
    eius modi tempora incidunt magnam aliquam quaerat minima nostrum exercitationem ullam corporis suscipit laboriosam aliquid
    commodi consequatur autem vel eum iure quam nihil molestiae illum quo at vero accusamus iusto odio dignissimos ducimus
    blanditiis praesentium voluptatum deleniti atque corrupti quos quas molestias excepturi occaecati cupiditate provident
    similique mollitia animi dolorum fuga harum quidem rerum facilis expedita distinctio nam libero tempore cum soluta nobis
    eligendi optio cumque impedit minus quod maxime placeat facere possimus assumenda repellendus temporibus quibusdam officiis
    debitis necessitatibus saepe eveniet voluptates repudiandae recusandae itaque earum hic tenetur sapiente delectus reiciendis
    voluptatibus maiores alias perferendis doloribus asperiores repellat
    """.split { $0 == " " || $0 == "\n" }.map(String.init)
}
