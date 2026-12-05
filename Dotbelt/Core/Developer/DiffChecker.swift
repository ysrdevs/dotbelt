import Foundation

/// Compares two texts line by line and shows what was taken out and what was put in, the way diff does:
/// "- " before a line that is gone, "+ " before a new one, and two spaces before one that stayed.
struct DiffChecker: TextTool {
    let info = ToolInfo(
        id: "diff-checker", name: "Diff Checker", summary: "Compare two texts and see what changed.",
        group: .developer, symbol: "plus.forwardslash.minus", words: ["compare", "difference", "changes", "diff", "versions", "same"]
    )
    let slots = [
        TextSlot(key: "old", label: "Old", prompt: "Paste the old text here"),
        TextSlot(key: "new", label: "New", prompt: "Paste the new text here"),
    ]
    let options = [
        Option(key: "nocase", label: "Ignore capitals", kind: .toggle, start: "no"),
        Option(key: "nospace", label: "Ignore spaces", kind: .toggle, start: "no", hint: "Lines that differ only in their spaces and tabs count as the same."),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let old = input["old"] ?? "", new = input["new"] ?? ""
        guard !old.isEmpty || !new.isEmpty else { return TextResult() }
        let before = DiffChecker.lines(old), after = DiffChecker.lines(new)

        // Each different line gets a number, so that comparing lines is comparing numbers.
        let nocase = settings.flag("nocase"), nospace = settings.flag("nospace")
        var numbers: [String: Int32] = [:]
        func number(_ line: Substring) -> Int32 {
            var key = nospace ? String(line.filter { !$0.isWhitespace }) : String(line)
            if nocase { key = key.lowercased() }
            if let known = numbers[key] { return known }
            numbers[key] = Int32(numbers.count)
            return Int32(numbers.count - 1)
        }
        let (gone, come) = DiffChecker.changes(before.map(number), after.map(number), kinds: numbers.count)

        var written = "", marks: [Mark] = [], length = 0, added = 0, removed = 0
        var run: (kind: Mark.Kind, start: Int)?
        func close() {
            // One mark covers a run of lines, up to but not counting the last line break. Past ten
            // thousand runs the signs at the start of the lines have to do.
            if let open = run, marks.count < 10_000 {
                marks.append(Mark(range: NSRange(location: open.start, length: length - 1 - open.start), kind: open.kind))
            }
            run = nil
        }
        func write(_ sign: String, _ line: Substring, _ kind: Mark.Kind?) {
            if let kind {
                if let open = run, open.kind != kind { close() }
                if run == nil { run = (kind, length) }
            } else {
                close()
            }
            written += sign
            written += line
            written += "\n"
            length += sign.utf16.count + line.utf16.count + 1
        }
        var one = 0, two = 0
        while one < before.count || two < after.count {
            if one < before.count, gone[one] || two >= after.count {
                write("- ", before[one], .removed)
                removed += 1
                one += 1
            } else if two < after.count, come[two] || one >= before.count {
                write("+ ", after[two], .added)
                added += 1
                two += 1
            } else {
                // A line that stayed is shown as it is in the new text.
                write("  ", after[two], nil)
                one += 1
                two += 1
            }
        }
        close()
        if !written.isEmpty { written.removeLast() }
        return TextResult(text: written, status: added + removed == 0 ? "NO DIFFERENCES" : "+\(added) -\(removed)", marks: marks)
    }

    /// The lines of a text. A line break at the very end does not start another line.
    static func lines(_ text: String) -> [Substring] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// Which old lines are gone and which new lines have come, given each line as a number below `kinds`.
    static func changes(_ old: [Int32], _ new: [Int32], kinds: Int) -> (gone: [Bool], come: [Bool]) {
        // A line found in only one of the texts is certainly a change. Setting those aside first
        // makes the search far shorter and loses nothing, since they could never be matched.
        var inOld = [Bool](repeating: false, count: kinds), inNew = inOld
        for line in old { inOld[Int(line)] = true }
        for line in new { inNew[Int(line)] = true }
        let oldKept = old.indices.filter { inNew[Int(old[$0])] }, newKept = new.indices.filter { inOld[Int(new[$0])] }
        var differ = Differ(oldKept.map { old[$0] }, newKept.map { new[$0] })
        differ.compare()
        var gone = [Bool](repeating: true, count: old.count), come = [Bool](repeating: true, count: new.count)
        for (place, index) in oldKept.enumerated() { gone[index] = differ.gone[place] }
        for (place, index) in newKept.enumerated() { come[index] = differ.come[place] }
        return (gone, come)
    }

    /// Finds which lines went and which came, by Myers' method: the fewest changes that turn one list
    /// into the other, found from both ends at once so that little memory is needed. When two texts
    /// have so little in common that the fewest changes would take too long to find, it settles for a
    /// good set of changes instead of the smallest.
    struct Differ {
        private let a: [Int32], b: [Int32]
        /// Which lines of the old text are gone, and which lines of the new text have come.
        private(set) var gone: [Bool], come: [Bool]
        /// How far each diagonal has been followed, forwards from the start and backwards from the end.
        private var forward: [Int], backward: [Int]
        private let shift: Int, patience: Int

        init(_ old: [Int32], _ new: [Int32]) {
            a = old
            b = new
            gone = [Bool](repeating: false, count: old.count)
            come = [Bool](repeating: false, count: new.count)
            forward = [Int](repeating: 0, count: old.count + new.count + 3)
            backward = forward
            shift = new.count + 1
            var most = 256
            while most * most < old.count + new.count { most *= 2 }
            patience = most
        }

        mutating func compare() {
            compare(0, a.count, 0, b.count)
        }

        private mutating func compare(_ startA: Int, _ endA: Int, _ startB: Int, _ endB: Int) {
            var lowA = startA, highA = endA, lowB = startB, highB = endB
            while true {
                // Lines that match at either end need no thought.
                while lowA < highA, lowB < highB, a[lowA] == b[lowB] {
                    lowA += 1
                    lowB += 1
                }
                while lowA < highA, lowB < highB, a[highA - 1] == b[highB - 1] {
                    highA -= 1
                    highB -= 1
                }
                if lowA == highA {
                    for index in lowB..<highB { come[index] = true }
                    return
                }
                if lowB == highB {
                    for index in lowA..<highA { gone[index] = true }
                    return
                }
                // Cut the problem in two at a point the best path goes through. The smaller part is
                // done by calling this again and the larger by going round, so the calls never go deep.
                let (midA, midB) = split(lowA, highA, lowB, highB)
                if (midA == lowA && midB == lowB) || (midA == highA && midB == highB) {
                    // A cut at a corner would go round for ever. It cannot happen, but be safe.
                    for index in lowA..<highA { gone[index] = true }
                    for index in lowB..<highB { come[index] = true }
                    return
                }
                if (midA - lowA) + (midB - lowB) < (highA - midA) + (highB - midB) {
                    compare(lowA, midA, lowB, midB)
                    lowA = midA
                    lowB = midB
                } else {
                    compare(midA, highA, midB, highB)
                    highA = midA
                    highB = midB
                }
            }
        }

        /// A point on a shortest path between the corners, found by walking from both until they meet.
        private mutating func split(_ lowA: Int, _ highA: Int, _ lowB: Int, _ highB: Int) -> (Int, Int) {
            let least = lowA - highB, most = highA - lowB
            let fromStart = lowA - lowB, fromEnd = highA - highB
            let odd = (fromStart - fromEnd) & 1 != 0
            var forwardLow = fromStart, forwardHigh = fromStart, backwardLow = fromEnd, backwardHigh = fromEnd
            forward[fromStart + shift] = lowA
            backward[fromEnd + shift] = highA

            var cost = 1
            while true {
                // One more change forwards. The diagonals just outside those in use are set so that
                // they are never chosen.
                if forwardLow > least {
                    forwardLow -= 1
                    forward[forwardLow - 1 + shift] = -1
                } else {
                    forwardLow += 1
                }
                if forwardHigh < most {
                    forwardHigh += 1
                    forward[forwardHigh + 1 + shift] = -1
                } else {
                    forwardHigh -= 1
                }
                var diagonal = forwardHigh
                while diagonal >= forwardLow {
                    let below = forward[diagonal - 1 + shift], above = forward[diagonal + 1 + shift]
                    var x = below >= above ? below + 1 : above
                    var y = x - diagonal
                    while x < highA, y < highB, a[x] == b[y] {
                        x += 1
                        y += 1
                    }
                    forward[diagonal + shift] = x
                    if odd, backwardLow <= diagonal, diagonal <= backwardHigh, backward[diagonal + shift] <= x { return (x, y) }
                    diagonal -= 2
                }

                // And one more backwards.
                if backwardLow > least {
                    backwardLow -= 1
                    backward[backwardLow - 1 + shift] = Int.max
                } else {
                    backwardLow += 1
                }
                if backwardHigh < most {
                    backwardHigh += 1
                    backward[backwardHigh + 1 + shift] = Int.max
                } else {
                    backwardHigh -= 1
                }
                diagonal = backwardHigh
                while diagonal >= backwardLow {
                    let below = backward[diagonal - 1 + shift], above = backward[diagonal + 1 + shift]
                    var x = below < above ? below : above - 1
                    var y = x - diagonal
                    while x > lowA, y > lowB, a[x - 1] == b[y - 1] {
                        x -= 1
                        y -= 1
                    }
                    backward[diagonal + shift] = x
                    if !odd, forwardLow <= diagonal, diagonal <= forwardHigh, x <= forward[diagonal + shift] { return (x, y) }
                    diagonal -= 2
                }

                // Too many changes to find the very best path in good time: cut where either walk has
                // got furthest.
                if cost >= patience {
                    var bestForward = -1, bestForwardX = -1
                    diagonal = forwardHigh
                    while diagonal >= forwardLow {
                        var x = min(forward[diagonal + shift], highA), y = x - diagonal
                        if y > highB {
                            x = highB + diagonal
                            y = highB
                        }
                        if x + y > bestForward {
                            bestForward = x + y
                            bestForwardX = x
                        }
                        diagonal -= 2
                    }
                    var bestBackward = Int.max, bestBackwardX = Int.max
                    diagonal = backwardHigh
                    while diagonal >= backwardLow {
                        var x = max(backward[diagonal + shift], lowA), y = x - diagonal
                        if y < lowB {
                            x = lowB + diagonal
                            y = lowB
                        }
                        if x + y < bestBackward {
                            bestBackward = x + y
                            bestBackwardX = x
                        }
                        diagonal -= 2
                    }
                    if (highA + highB) - bestBackward < bestForward - (lowA + lowB) {
                        return (bestForwardX, bestForward - bestForwardX)
                    }
                    return (bestBackwardX, bestBackward - bestBackwardX)
                }
                cost += 1
            }
        }
    }
}
