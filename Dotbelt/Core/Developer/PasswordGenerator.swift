import Foundation
import Security

/// Makes random passwords from the system's secure random source. Every password has at least one of
/// each kind of character that is switched on, and every such password is as likely as any other.
struct PasswordGenerator: TextTool {
    let info = ToolInfo(
        id: "password-generator", name: "Password Generator", summary: "Make strong random passwords.",
        group: .developer, symbol: "lock.fill", words: ["random", "secure", "strong", "secret", "passcode", "entropy"]
    )
    let slots: [TextSlot] = []
    let button: String? = "Generate"
    let options = [
        Option(key: "length", label: "Length", kind: .slider(8...64, step: 1, unit: ""), start: "20"),
        Option(key: "count", label: "How many", kind: .slider(1...20, step: 1, unit: ""), start: "1"),
        Option(key: "digits", label: "Digits", kind: .toggle, start: "yes"),
        Option(key: "symbols", label: "Symbols", kind: .toggle, start: "yes"),
        Option(
            key: "easy", label: "Easy to read", kind: .toggle, start: "no",
            hint: "Leaves out look-alikes such as 0 and O, or 1, l and I."
        ),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        var source = Source()
        return run(settings, using: &source)
    }

    /// The same, with the random numbers coming from `source`.
    func run<Random: RandomNumberGenerator>(_ settings: Settings, using source: inout Random) -> TextResult {
        let length = min(max(settings.whole("length"), 8), 64), count = min(max(settings.whole("count"), 1), 20)
        let kinds = PasswordGenerator.kinds(digits: settings.flag("digits"), symbols: settings.flag("symbols"), easy: settings.flag("easy"))
        let lines = (0..<count).map { _ in PasswordGenerator.make(length: length, kinds: kinds, using: &source) }
        let bits = Int(PasswordGenerator.bits(length: length, kinds: kinds))
        return TextResult(text: lines.joined(separator: "\n"), status: "\(length) CHARACTERS · \(bits) BITS")
    }

    /// The system's secure random source.
    struct Source: RandomNumberGenerator {
        mutating func next() -> UInt64 {
            var value: UInt64 = 0
            let status = withUnsafeMutableBytes(of: &value) { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
            if status != errSecSuccess {
                var system = SystemRandomNumberGenerator()
                return system.next()
            }
            return value
        }
    }

    /// The characters to draw from, kind by kind: small letters, capitals, digits, symbols.
    static func kinds(digits: Bool, symbols: Bool, easy: Bool) -> [[Character]] {
        var kinds = [
            Array(easy ? "abcdefghijkmnopqrstuvwxyz" : "abcdefghijklmnopqrstuvwxyz"),
            Array(easy ? "ABCDEFGHJKLMNPQRSTUVWXYZ" : "ABCDEFGHIJKLMNOPQRSTUVWXYZ"),
        ]
        if digits { kinds.append(Array(easy ? "23456789" : "0123456789")) }
        if symbols { kinds.append(Array(easy ? "!#$%&*+-=?@" : "!#$%&()*+,-./:;<=>?@[]^_{}~")) }
        return kinds
    }

    /// One password. Characters are drawn evenly from all the kinds together, and a draw that misses a
    /// kind is thrown away whole, so that no position is ever forced.
    static func make<Random: RandomNumberGenerator>(length: Int, kinds: [[Character]], using source: inout Random) -> String {
        let all = kinds.flatMap { $0 }
        var owner: [Int] = []
        for (index, kind) in kinds.enumerated() { owner += [Int](repeating: index, count: kind.count) }
        var drawn: [Int] = []
        for _ in 0..<1000 {
            drawn = (0..<length).map { _ in Int.random(in: 0..<all.count, using: &source) }
            if Set(drawn.map { owner[$0] }).count == kinds.count { return String(drawn.map { all[$0] }) }
        }
        // Only a broken random source gets here. Put one of each kind in by hand.
        var characters = drawn.map { all[$0] }
        for (index, kind) in kinds.enumerated() where index < characters.count { characters[index] = kind[0] }
        return String(characters)
    }

    /// How many bits of chance are in a password of this length: the count of all passwords that have
    /// every kind in them, as a power of two.
    static func bits(length: Int, kinds: [[Character]]) -> Double {
        let total = kinds.reduce(0) { $0 + $1.count }
        var ways = 0.0
        // All passwords, less those missing a kind, plus those missing two, and so on.
        for missing in 0..<(1 << kinds.count) {
            var left = total, sign = 1.0
            for (index, kind) in kinds.enumerated() where missing & (1 << index) != 0 {
                left -= kind.count
                sign = -sign
            }
            ways += sign * pow(Double(left), Double(length))
        }
        return log2(ways)
    }
}
