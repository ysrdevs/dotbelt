import Foundation

/// How many seconds `work` takes.
private func seconds(_ work: () -> Void) -> Double {
    let start = Date()
    work()
    return Date().timeIntervalSince(start)
}

/// The stretch of a result that a mark covers.
private func marked(_ result: TextResult, _ kind: Mark.Kind) -> [String] {
    result.marks.filter { $0.kind == kind }.map { (result.text as NSString).substring(with: $0.range) }
}

/// The old and the new text put back together from a diff, to prove that the diff describes them.
private func rebuilt(_ diff: String) -> (old: String, new: String) {
    var old: [Substring] = [], new: [Substring] = []
    for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
        let body = line.dropFirst(2)
        if line.hasPrefix("- ") {
            old.append(body)
        } else if line.hasPrefix("+ ") {
            new.append(body)
        } else {
            old.append(body)
            new.append(body)
        }
    }
    return (old.joined(separator: "\n"), new.joined(separator: "\n"))
}

/// The fewest lines that must go or come to turn one list into another, worked out the slow, sure way.
private func fewestChanges(_ old: [String], _ new: [String]) -> Int {
    var row = [Int](repeating: 0, count: new.count + 1)
    for line in old {
        var corner = 0
        for (index, other) in new.enumerated() {
            let above = row[index + 1]
            row[index + 1] = line == other ? corner + 1 : max(above, row[index])
            corner = above
        }
    }
    return old.count + new.count - 2 * (row.last ?? 0)
}

private extension CSVJSON {
    /// The table that the tool makes of JSON, read back from the CSV it writes.
    static func table(json: String) -> [[String]]? {
        let tool = CSVJSON()
        let written = tool.run(["text": json], Settings(for: tool.options, ["direction": "csv"]))
        return written.failed ? nil : try? table(written.text)
    }
}

/// Every way a tool's options can be set, up to a few dozen.
private func everySetting(_ options: [Option]) -> [[String: String]] {
    var all: [[String: String]] = [[:]]
    for option in options {
        let values: [String]
        switch option.kind {
        case .pick(let choices): values = choices.map(\.0)
        case .toggle: values = ["yes", "no"]
        case .slider(let range, _, _): values = [String(Int(range.lowerBound)), String(Int(range.upperBound))]
        default: values = [option.start]
        }
        all = all.flatMap { one in values.map { one.merging([option.key: $0]) { $1 } } }
        if all.count > 64 { all = Array(all.prefix(64)) }
    }
    return all
}

/// Random numbers that are the same every time, for checking what depends on chance.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58476D1CE4E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D049BB133111EB
        return mixed ^ (mixed >> 31)
    }
}

/// A broken source of chance that always says the same thing.
private struct Stuck: RandomNumberGenerator {
    mutating func next() -> UInt64 { 0x5555_5555_5555_5555 }
}

func checkDeveloper() {
    section("Developer")
    checkShelf(DeveloperShelf.tools, .developer)
    let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,:-+=%/!?'\"()&#_<>×→✓·")

    // JSON Formatter
    do {
        let tool = JSONFormatter()
        let tidy = run(tool, ["text": #"{"b":1.0,"a":[1,2,{"c":null}],"big":12345678901234567890,"s":"éé\n"}"#])
        check(!tidy.failed && tidy.text.contains("\"b\": 1.0") && tidy.text.contains("12345678901234567890"), "JSON Formatter keeps numbers exactly as written")
        check(tidy.text.hasPrefix("{\n  \"b\"") && tidy.status == "VALID · 12 LINES", "it indents by two and keeps the order of keys")
        let sorted = run(tool, ["text": #"{"b":1,"a":2}"#], ["sort": "yes", "shape": "small"])
        check(sorted.text == #"{"a":2,"b":1}"#, "it can sort keys and minify")
        let wrong = run(tool, ["text": "{\n  \"a\": 1,\n  \"b\" 2\n}"])
        check(wrong.failed && wrong.text.hasPrefix("Line 3, column 7: "), "a missing colon is pointed at by line and column")
        check(run(tool, ["text": "[1,2,]"]).failed && run(tool, ["text": "{\"a\":01}"]).failed && run(tool, ["text": "[1] x"]).failed, "trailing commas, leading zeros and trailing text are refused")
        check(run(tool, ["text": "   "]).text.isEmpty, "nothing in gives nothing out")
    }

    // UUID Generator
    do {
        let tool = UUIDGenerator()
        let four = run(tool, [:], ["count": "20"]).text.split(separator: "\n").map(String.init)
        check(four.count == 20 && Set(four).count == 20 && four.allSatisfy { UUID(uuidString: $0) != nil && Array($0)[14] == "4" }, "UUID Generator makes 20 different version 4 UUIDs")
        let seven = run(tool, [:], ["version": "7", "count": "50"]).text.split(separator: "\n").map(String.init)
        check(seven.allSatisfy { Array($0)[14] == "7" && "89ab".contains(Array($0)[19]) } && seven.map { String($0.prefix(13)) } == seven.map { String($0.prefix(13)) }.sorted(), "version 7 UUIDs carry the time and come out in order")
        let plain = run(tool, [:], ["upper": "yes", "hyphens": "no", "count": "1"]).text
        check(plain.count == 32 && plain == plain.uppercased(), "capitals and no hyphens work")
    }

    // Base64
    do {
        let tool = Base64()
        func encode(_ text: String, _ changes: [String: String] = [:]) -> TextResult { run(tool, ["text": text], changes) }
        func decode(_ text: String) -> TextResult { run(tool, ["text": text], ["direction": "decode"]) }
        check(encode("Hello, World!").text == "SGVsbG8sIFdvcmxkIQ==" && encode("Hello, World!").status == "ENCODED · 13 BYTES", "Base64 encodes Hello, World!")
        check(encode("Man").text == "TWFu" && encode("Ma").text == "TWE=" && encode("M").text == "TQ==", "padding is right for one, two and three bytes")
        check(encode("héllo \u{1F600}").text == "aMOpbGxvIPCfmIA=" && encode("a\r\nb").text == "YQ0KYg==", "accents, emoji and Windows line breaks are encoded as UTF-8")
        check(encode("???~~~").text == "Pz8/fn5+" && encode("???~~~", ["url": "yes"]).text == "Pz8_fn5-" && encode("??", ["url": "yes"]).text == "Pz8", "URL-safe uses - and _ and drops the padding")
        let wrapped = encode(String(repeating: "a", count: 100), ["wrap": "yes"]).text.components(separatedBy: "\n")
        check(wrapped.map(\.count) == [76, 60] && decode(wrapped.joined(separator: "\r\n")).text == String(repeating: "a", count: 100), "wrapping breaks lines at 76, and wrapped Base64 decodes again")
        check(decode("SGVsbG8sIFdvcmxkIQ==").text == "Hello, World!" && decode("SGVsbG8sIFdvcmxkIQ==").status == "DECODED · 13 BYTES", "it decodes Hello, World!")
        check(decode("  SGVs bG8s\nIFdv\tcmxk IQ ").text == "Hello, World!" && decode("TQ").text == "M", "spaces, line breaks and missing padding are forgiven")
        check(decode("Pz8_fn5-").text == "???~~~" && decode("aMOpbGxvIPCfmIA").text == "héllo \u{1F600}", "URL-safe Base64 and UTF-8 text decode")
        let bad = decode("SGVsbG8*")
        check(bad.failed && bad.status == "NOT BASE64" && bad.text.contains("\"*\" at position 8"), "a character that does not belong is a plain failure that says where")
        check(decode("SGVsb").failed && decode("SG=Vs").failed, "a wrong length and = in the middle are failures")
        let binary = decode("iVBORw0KGgo=")
        print("     " + binary.text.replacingOccurrences(of: "\n", with: "\n     "))
        check(!binary.failed && binary.status == "NOT TEXT · 8 BYTES" && binary.text.hasSuffix("00000000  89 50 4e 47 0d 0a 1a 0a                           |.PNG....|"), "bytes that are not text are shown as a hex dump")
        check(marked(binary, .quiet) == ["These 8 bytes are not text, so they are shown as hex."], "with a note, marked quiet")
        check(Base64.dump(Data(0...40)).components(separatedBy: "\n").last == "00000020  20 21 22 23 24 25 26 27  28                       | !\"#$%&'(|", "the hex dump counts in sixteens and lines up a short last row")
        check(encode("").text.isEmpty && decode("  \n ").text.isEmpty && !decode("").failed, "nothing in gives nothing out")
        let long = String(repeating: "Dotbelt çà et là \u{1F600} ", count: 45_000)
        var back = ""
        let took = seconds { back = decode(encode(long, ["wrap": "yes", "url": "yes"]).text).text }
        print("     \(Bytes.text(Int64(long.utf8.count))) encoded and decoded in \(String(format: "%.2f", took)) s")
        check(back == long && took < 3, "a megabyte goes there and back unchanged, in good time")
        let noise = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).base64EncodedString()
        var dumped = TextResult()
        let tookDump = seconds { dumped = decode(noise) }
        check(dumped.status == "NOT TEXT · 1000000 BYTES" && dumped.text.contains("Only the first 16 KB are shown") && dumped.text.components(separatedBy: "\n").count == 1026 && tookDump < 3, "a megabyte of bytes shows only its first 16 KB")
    }

    // Hash Generator
    do {
        let tool = HashGenerator()
        let abc = run(tool, ["text": "abc"])
        print("     " + abc.text.replacingOccurrences(of: "\n", with: "\n     "))
        let expected = [
            "MD5      900150983cd24fb0d6963f7d28e17f72",
            "SHA-1    a9993e364706816aba3e25717850c26c9cd0d89d",
            "SHA-256  ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            "SHA-384  cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
            "SHA-512  ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
        ]
        check(abc.text == expected.joined(separator: "\n") && abc.status == "5 HASHES · 3 BYTES", "Hash Generator gives the known digests of abc, labelled and lined up")
        check(marked(abc, .quiet) == ["MD5", "SHA-1", "SHA-256", "SHA-384", "SHA-512"], "the labels are marked quiet")
        let fox = Dictionary(uniqueKeysWithValues: HashGenerator.digests(of: Data("The quick brown fox jumps over the lazy dog".utf8)).map { ($0.name, $0.digest) })
        check(fox["MD5"] == "9e107d9d372bb6826bd81d3542a419d6" && fox["SHA-1"] == "2fd4e1c67a2d28fced849ee1bb76e7391b93eb12" && fox["SHA-256"] == "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592" && fox["SHA-384"] == "ca737f1014a48f4c0b6dd43cb177b0afd9e5169367544c494011e3317dbf9a509cb1e5dc1e85a941bbee3d7f2afbc9b1" && fox["SHA-512"] == "07e547d9586f6a73f73fbac0435ed76951218fb7d0c8d788a309d785436bbb642e93a252a954f23912547d1e8a3b5ed6e1bfd7097821233fa0538f3db854fee6", "and of the quick brown fox")
        let accents = run(tool, ["text": "héllo \u{1F600}"])
        check(accents.text.contains("MD5      207dd4f0cd7a4f13b4932646cd1f8f2b\n") && accents.text.contains("SHA-256  a53c56966616f0ec3ed9db7ea07a6034430149528bbaba8966c284f9373669c2\n") && accents.status == "5 HASHES · 11 BYTES", "accents and emoji are hashed as UTF-8")
        let capitals = run(tool, ["text": "abc"], ["upper": "yes"])
        check(capitals.text.hasPrefix("MD5      900150983CD24FB0D6963F7D28E17F72\nSHA-1    A9993E36"), "capitals can be switched on")
        check(run(tool, ["text": "abc\r\n"]).text != abc.text && run(tool, ["text": "abc "]).text != abc.text, "a line break or space at the end changes the hashes, as it should")
        check(run(tool, ["text": ""]).text.isEmpty, "nothing in gives nothing out")
        let long = String(repeating: "a", count: 1_000_000)
        var million = TextResult()
        let took = seconds { million = run(tool, ["text": long]) }
        check(million.text.contains("SHA-256  cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0\n") && million.text.contains("MD5      7707d6ae4e027c70eea2a935c2296f21\n") && took < 2, "a million letters a give the known digests")
    }

    // JWT Decoder
    do {
        let tool = JWTDecoder()
        let now = Date(timeIntervalSince1970: 1_794_744_000), paris = TimeZone(identifier: "Europe/Paris")!
        func read(_ token: String, _ secret: String = "") -> TextResult {
            tool.run(["token": token, "secret": secret], Settings(for: tool.options), now: now, zone: paris)
        }
        let known = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        let plain = read(known)
        print("     " + plain.text.replacingOccurrences(of: "\n", with: "\n     "))
        check(plain.text.hasPrefix("Header\n{\n  \"alg\": \"HS256\",\n  \"typ\": \"JWT\"\n}\n\nPayload\n{\n  \"sub\": \"1234567890\",\n  \"name\": \"John Doe\",\n  \"iat\": 1516239022\n}\n\n"), "JWT Decoder tidies the header and payload of the well-known example token")
        check(plain.text.contains("\nDates\nIssued      issued 8 years ago\n            2018-01-18 01:30:22 UTC\n            2018-01-18 02:30:22 UTC+1\n"), "it shows iat in UTC and local time, and how long ago")
        check(plain.status == "NOT CHECKED" && !plain.failed && plain.text.hasSuffix("Signed with HS256. Type the secret to check the signature."), "without a secret the signature is not checked")
        check(marked(plain, .quiet) == ["Header", "Payload", "Dates", "Signature"], "the headings are marked quiet")
        check(read(known, "your-256-bit-secret").status == "SIGNATURE VALID" && read(known, "your-256-bit-secret").text.hasSuffix("The signature is right for this secret."), "the right secret proves the HS256 signature")
        check(read(known, "your-256-bit-secreT").status == "SIGNATURE WRONG" && read(known.replacingOccurrences(of: "kpvaG4", with: "kpvaG5"), "your-256-bit-secret").status == "SIGNATURE WRONG", "a wrong secret or a changed payload is caught")
        check(read("Authorization: Bearer " + known.prefix(40) + "\n  " + known.dropFirst(40) + "\n", "your-256-bit-secret").status == "SIGNATURE VALID", "\"Bearer\" in front and line breaks inside are forgiven")

        let old = "eyJhbGciOiJIUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI0MiIsIm5hbWUiOiJab8OrIPCfmIAiLCJleHAiOjE3OTQ0ODEyMDAsImlhdCI6MTc5NDM5ODQwMCwibmJmIjoxNzk0Mzk4NDAwfQ.Ma9eiC_NNZsdiDpRZvk5-sWcIRSyZ8k84Qtn969yIzLz4evmyg8rs8B0VPhib99f"
        let expired = read(old, "s3cret")
        check(expired.status == "SIGNATURE VALID · EXPIRED" && expired.text.contains("\"name\": \"Zoë \u{1F600}\""), "an HS384 token is checked, accents and emoji in it are shown, and it is called expired")
        check(expired.text.contains("Expires     expired 3 days ago\n            2026-11-12 11:00:00 UTC\n            2026-11-12 12:00:00 UTC+1\nIssued      issued 4 days ago\n            2026-11-11 12:00:00 UTC\n            2026-11-11 13:00:00 UTC+1\nNot before  started 4 days ago\n            2026-11-11 12:00:00 UTC\n            2026-11-11 13:00:00 UTC+1"), "exp, iat and nbf are all written out: expired 3 days ago")
        let coming = "eyJhbGciOiJIUzUxMiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI0MiIsImV4cCI6MTc5NDc1MTUwMCwibmJmIjoxNzk0NzQ0NjAwfQ.7NUlHl3Nid9GtQMnqdcIJX-0LvGt0exV50BFUIYDPTly1p5ISzBaOKVUTRwHAia8SddCflwSJ65G0efyVWBDFg"
        let fresh = read(coming, "another secret")
        check(fresh.status == "SIGNATURE VALID" && fresh.text.contains("Expires     expires in 2 hours\n            2026-11-15 14:05:00 UTC\n            2026-11-15 15:05:00 UTC+1\nNot before  starts in 10 minutes\n            2026-11-15 12:10:00 UTC\n            2026-11-15 13:10:00 UTC+1"), "an HS512 token is checked: expires in 2 hours")
        check(read(coming, "s3cret").status == "SIGNATURE WRONG", "and the wrong secret for it is caught")
        let york = tool.run(["token": coming], Settings(), now: now, zone: TimeZone(identifier: "America/New_York")!)
        check(york.text.contains("Dates\nExpires     expires in 2 hours\n            2026-11-15 14:05:00 UTC\n            2026-11-15 09:05:00 UTC-5\n"), "local time follows the time zone given")
        let summer = tool.run(["token": "eyJhbGciOiJub25lIn0.eyJpYXQiOjE3ODMwMDAwMDB9."], Settings(), now: now, zone: TimeZone(identifier: "America/New_York")!)
        check(summer.text.contains("            2026-07-02 13:46:40 UTC\n            2026-07-02 09:46:40 UTC-4\n"), "a date in summer is shown with summer's distance from UTC, not today's")

        let other = read("eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxIn0.bm90IGEgcmVhbCBzaWduYXR1cmU", "a secret")
        check(other.status == "NOT CHECKED" && !other.failed && other.text.contains("\"sub\": \"1\"") && other.text.hasSuffix("Signed with RS256, which needs a public key and not a secret. The signature cannot be checked here."), "an RS256 token is decoded, and says its signature cannot be checked here")
        check(read("eyJhbGciOiJub25lIn0.eyJzdWIiOiIxIn0.").status == "NOT SIGNED", "a token with no signature says so")
        check(read("abc.def").failed && read("abc.def").text.contains("This has 2."), "two parts are not a token")
        check(read("!!!.eyJzdWIiOiIxIn0.x").failed && read("!!!.eyJzdWIiOiIxIn0.x").text.contains("header"), "a header that is not Base64 is a plain failure")
        check(read("aGVsbG8.eyJzdWIiOiIxIn0.x").text == "The header of this token is not JSON." && read("a.b.c.d.e").text.contains("encrypted"), "a header that is not JSON, and an encrypted token, are plain failures")
        check(read("").text.isEmpty && read(" \n ").status.isEmpty, "nothing in gives nothing out")
        var slow = TextResult()
        let took = seconds { slow = read(String(repeating: "eyJhbGciOiJIUzI1NiJ9", count: 50_000) + ".e30.x") }
        check(slow.failed && took < 3, "a megabyte of nonsense is refused in good time")
    }

    // Timestamp Converter
    do {
        let tool = TimestampConverter()
        let now = Date(timeIntervalSince1970: 1_794_744_000), paris = TimeZone(identifier: "Europe/Paris")!
        func read(_ time: String, _ changes: [String: String] = [:], zone: TimeZone = paris) -> TextResult {
            tool.run(["time": time], Settings(for: tool.options, changes), now: now, zone: zone)
        }
        func row(_ label: String, _ result: TextResult) -> String {
            let line = result.text.components(separatedBy: "\n").first { $0.hasPrefix(label + " ") } ?? ""
            return String(line.dropFirst(14))
        }
        let unix = read("1794753000")
        print("     " + unix.text.replacingOccurrences(of: "\n", with: "\n     "))
        check(unix.text == """
        Local time    Sun 15 November 2026
                      15:30:00 UTC+1
        UTC           Sun 15 November 2026
                      14:30:00
        Unix seconds  1794753000
        Milliseconds  1794753000000
        ISO 8601      2026-11-15T14:30:00Z
        From now      in 2 hours
        Read as       seconds since 1970
        """ && unix.status == "IN 2 HOURS", "Timestamp Converter shows a Unix time every way")
        check(read("1794753000", ["first": "utc"]).text.hasPrefix("UTC           Sun 15 November 2026\n              14:30:00\nLocal time    Sun 15 November 2026\n              15:30:00 UTC+1\nUnix"), "UTC can be shown first")
        let milli = read("1794753000123"), micro = read("1794753000123456"), nano = read("1794753000123456789")
        check(row("Read as", milli) == "milliseconds since 1970" && row("ISO 8601", milli) == "2026-11-15T14:30:00.123Z" && row("Unix seconds", milli) == "1794753000", "thirteen digits are milliseconds")
        check(row("Read as", micro) == "microseconds since 1970" && row("Read as", nano) == "nanoseconds since 1970" && row("Milliseconds", micro) == "1794753000123" && row("Milliseconds", nano) == "1794753000123", "sixteen are microseconds and nineteen nanoseconds")
        check(row("ISO 8601", read("0")) == "1970-01-01T00:00:00Z" && read("0").status == "56 YEARS AGO" && row("ISO 8601", read("-86400")) == "1969-12-31T00:00:00Z" && row("Milliseconds", read("1794753000.5")) == "1794753000500", "zero, times before 1970 and fractions of a second work")
        let spellings = [
            "2026-11-15T14:30:00Z", "2026-11-15T15:30:00+01:00", "2026-11-15 15:30", "2026-11-15T09:30:00.000-0500", "20261115T143000Z",
            "Sun, 15 Nov 2026 14:30:00 +0000", "Sun, 15 Nov 2026 14:30:00 GMT", "15 Nov 2026 15:30", "Nov 15, 2026 3:30 PM",
            "November 15, 2026 15:30", "Sun Nov 15 15:30:00 2026", "11/15/2026 15:30", "15.11.2026 15:30", "2026/11/15 15:30:00",
        ]
        let misread = spellings.filter { row("Unix seconds", read($0)) != "1794753000" }
        if !misread.isEmpty { print("     not read as 1794753000: \(misread)") }
        check(misread.isEmpty, "ISO 8601, RFC 2822 and \(spellings.count - 6) everyday spellings of the same moment all give 1794753000")
        check(row("Read as", read("2026-11-15T14:30:00Z")) == "a date with its own time zone" && row("Read as", read("2026-11-15 15:30")) == "a date in local time", "it says whether the date named a time zone or was taken as local")
        check(row("Unix seconds", read("2026-11-15")) == "1794697200" && row("Unix seconds", read("11/15/2026")) == "1794697200" && row("Unix seconds", read("15 November 2026")) == "1794697200", "a date with no time is midnight, local time")
        check(row("Unix seconds", read("11/15/26")) == "1794697200" && row("Unix seconds", read("November 15th 2026 at 3:30pm")) == "1794753000", "looser spellings are read too: a two-digit year, and \"at 3:30pm\"")
        check(row("Unix seconds", read("2026-07-01 12:00")) == "1782900000" && read("1782900000").text.hasPrefix("Local time    Wed 1 July 2026\n              12:00:00 UTC+2\n"), "summer time is allowed for")
        check(read("1794753000", zone: TimeZone(identifier: "America/St_Johns")!).text.hasPrefix("Local time    Sun 15 November 2026\n              11:00:00 UTC-3:30\n") && row("Unix seconds", read("2026-11-15 11:00", zone: TimeZone(identifier: "America/St_Johns")!)) == "1794753000", "local time follows the time zone given, half hours too")
        let empty = read("")
        check(row("Unix seconds", empty) == "1794744000" && empty.status == "NOW" && row("Read as", empty) == "the present moment" && !empty.failed, "nothing typed shows the present moment")
        check(read("1794743940").status == "1 MINUTE AGO" && read("1794657600").status == "1 DAY AGO" && read("1826280000").status == "IN 1 YEAR", "how long ago or ahead is said in the largest unit that fits")
        let wrong = ["yesterday-ish", "2026-13-45", "2026-02-30", "12:99", "1794753000x", "99999999999999999999999"]
        check(wrong.allSatisfy { read($0).failed && read($0).status == "NOT A TIME" }, "nonsense, a thirteenth month and the 30th of February are plain failures")
        var slow = TextResult()
        let took = seconds { slow = read(String(repeating: "2026-11-15 ", count: 100_000)) }
        check(slow.failed && took < 3, "a megabyte of dates is refused in good time")
    }

    // Diff Checker
    do {
        let tool = DiffChecker()
        func diff(_ old: String, _ new: String, _ changes: [String: String] = [:]) -> TextResult { run(tool, ["old": old, "new": new], changes) }
        let small = diff("a\nb\nc\nd", "a\nB\nc\ne\nf")
        check(small.text == "  a\n- b\n+ B\n  c\n- d\n+ e\n+ f" && small.status == "+3 -2", "Diff Checker shows what went and what came, in the usual form")
        check(marked(small, .removed) == ["- b", "- d"] && marked(small, .added) == ["+ B", "+ e\n+ f"], "the changed lines are marked as removed and added")
        let folded = diff("a\nb\nc\nd", "a\nB\nc\ne\nf", ["nocase": "yes"])
        check(folded.text == "  a\n  B\n  c\n- d\n+ e\n+ f" && folded.status == "+2 -1", "ignoring capitals, b and B are the same line")
        check(diff("x = 1\n\ty=2", "x=1\ny = 2").status == "+2 -2" && diff("x = 1\n\ty=2", "x=1\ny = 2", ["nospace": "yes"]).status == "NO DIFFERENCES", "ignoring spaces, lines that differ only in spacing are the same")
        check(diff("one\ntwo", "one\ntwo").text == "  one\n  two" && diff("one\r\ntwo\r\n", "one\ntwo").status == "NO DIFFERENCES", "the same text, or the same with Windows line breaks, has no differences")
        check(diff("", "a\nb").text == "+ a\n+ b" && diff("a\nb", "").status == "+0 -2" && diff("", "").text.isEmpty && diff("", "").status.isEmpty, "one side empty is all added or all removed; both empty is nothing")
        let accents = diff("café \u{1F600}\nnaïve", "café \u{1F600}\nnaive\n日本語")
        check(accents.text == "  café \u{1F600}\n- naïve\n+ naive\n+ 日本語" && marked(accents, .removed) == ["- naïve"] && marked(accents, .added) == ["+ naive\n+ 日本語"], "marks land on the right lines after emoji and accents")
        // The example from Myers' paper: ABCABBA to CBABAC takes five changes and no fewer.
        let myers = diff("A\nB\nC\nA\nB\nB\nA", "C\nB\nA\nB\nA\nC")
        check(myers.status == "+2 -3" && rebuilt(myers.text) == ("A\nB\nC\nA\nB\nB\nA", "C\nB\nA\nB\nA\nC"), "it finds the fewest changes for the example in Myers' paper")

        let lines = (0..<5000).map { "line \($0) of the old text" }
        var changed = lines
        for index in stride(from: 50, to: 5000, by: 100) { changed[index] = "line \(index) was changed" }
        changed.insert("a new line", at: 2500)
        changed.remove(at: 4000)
        let old = lines.joined(separator: "\n"), new = changed.joined(separator: "\n")
        var big = TextResult()
        let took = seconds { big = diff(old, new) }
        print("     5,000 lines with 102 changes compared in \(String(format: "%.3f", took)) s")
        check(big.status == "+51 -51" && rebuilt(big.text) == (old, new) && took < 2, "5,000 lines with scattered changes: exactly 51 added and 51 removed")

        let strangers = (0..<20_000).map { "left \($0)" }.joined(separator: "\n"), others = (0..<20_000).map { "right \($0)" }.joined(separator: "\n")
        var apart = TextResult()
        let tookApart = seconds { apart = diff(strangers, others) }
        let backwards = lines.reversed().joined(separator: "\n")
        var turned = TextResult()
        let tookTurned = seconds { turned = diff(old, backwards) }
        print("     20,000 lines with nothing in common in \(String(format: "%.2f", tookApart)) s; 5,000 lines against themselves backwards in \(String(format: "%.2f", tookTurned)) s (\(turned.status))")
        check(apart.status == "+20000 -20000" && tookApart < 5, "two texts with nothing in common are all removed and all added")
        check(rebuilt(turned.text) == (old, backwards) && tookTurned < 5, "a text against itself backwards still gives a true diff, in good time")

        var seed: UInt64 = 7
        func pick(_ below: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33) % below
        }
        var most = 0, wrong = 0
        for _ in 0..<500 {
            let one = (0..<pick(40)).map { _ in "line \(pick(6))" }, two = (0..<pick(40)).map { _ in "line \(pick(6))" }
            let result = diff(one.joined(separator: "\n"), two.joined(separator: "\n"))
            let counted = result.text.components(separatedBy: "\n").filter { $0.hasPrefix("+ ") || $0.hasPrefix("- ") }.count
            let rightStatus = counted == 0 ? (one.isEmpty ? "" : "NO DIFFERENCES") : result.status
            if counted != fewestChanges(one, two) || rebuilt(result.text) != (one.joined(separator: "\n"), two.joined(separator: "\n")) || result.status != rightStatus { wrong += 1 }
            most = max(most, counted)
        }
        check(wrong == 0 && most > 30, "500 random pairs of short texts each get a true diff with the fewest changes possible")
        let left = (0..<40_000).map { _ in "row \(pick(3000)) with some words on it" }
        var right = left
        for _ in 0..<2000 { right[pick(right.count)] = "row \(pick(3000)) rewritten" }
        for _ in 0..<500 { right.remove(at: pick(right.count)) }
        let leftText = left.joined(separator: "\n"), rightText = right.joined(separator: "\n")
        var mega = TextResult()
        let tookMega = seconds { mega = diff(leftText, rightText) }
        print("     \(Bytes.text(Int64(leftText.utf8.count))) against \(Bytes.text(Int64(rightText.utf8.count))) with thousands of changes in \(String(format: "%.2f", tookMega)) s (\(mega.status))")
        check(rebuilt(mega.text) == (leftText, rightText) && tookMega < 5, "a megabyte each side, with repeated lines and thousands of changes, gives a true diff")
    }

    // Regex Tester
    do {
        let tool = RegexTester()
        func test(_ pattern: String, _ text: String, _ replace: String = "", _ changes: [String: String] = [:]) -> TextResult {
            run(tool, ["pattern": pattern, "replace": replace, "text": text], changes)
        }
        let digits = test("\\d+", "a1 b22 c333")
        check(digits.text == "a1 b22 c333" && marked(digits, .found) == ["1", "22", "333"] && digits.status == "3 MATCHES", "Regex Tester marks every match in the text")
        let mail = test("(\\w+)@(\\w+)\\.com", "ann@example.com, bob@test.com")
        print("     " + mail.text.replacingOccurrences(of: "\n", with: "\n     "))
        let list = "Match 1: ann@example.com\n  Group 1: ann\n  Group 2: example\nMatch 2: bob@test.com\n  Group 1: bob\n  Group 2: test"
        check(mail.text == "ann@example.com, bob@test.com\n\n" + list && marked(mail, .quiet) == [list] && marked(mail, .found) == ["ann@example.com", "bob@test.com"], "with groups, the matches and what each group caught are listed after the text, marked quiet")
        check(test("(a)|(b)", "ab").text.hasSuffix("Match 1: a\n  Group 1: a\n  Group 2: (nothing)\nMatch 2: b\n  Group 1: (nothing)\n  Group 2: b"), "a group that caught nothing says so")
        let swapped = test("(\\w+)@(\\w+)\\.com", "ann@example.com, bob@test.com", "$2:$1")
        check(swapped.text == "example:ann, test:bob" && swapped.status == "2 REPLACED" && marked(swapped, .added) == ["example:ann", "test:bob"], "with a replacement, the replaced text is shown instead")
        check(test("hello", "Hello HELLO").status == "NO MATCHES" && test("hello", "Hello HELLO", "", ["nocase": "yes"]).status == "2 MATCHES", "ignore capitals")
        check(test("^\\w+$", "one\ntwo\nthree").status == "NO MATCHES" && marked(test("^\\w+$", "one\ntwo\nthree", "", ["lines": "yes"]), .found) == ["one", "two", "three"], "^ and $ at line breaks")
        check(test("a.b", "a\nb").status == "NO MATCHES" && test("a.b", "a\nb", "", ["dotall": "yes"]).status == "1 MATCH", "dot matches line breaks")
        let accents = test("é+|\u{1F600}", "\u{1F600} café \u{1F600} éé\r\nété")
        check(marked(accents, .found) == ["\u{1F600}", "é", "\u{1F600}", "éé", "é", "é"] && accents.status == "6 MATCHES", "marks land in the right place after emoji, accents and Windows line breaks")

        let mistakes: [(String, String)] = [
            ("(abc", "The ( at position 1 is never closed with )."), ("abc)", "The ) at position 4 has no ( before it."),
            ("[a-z", "The [ at position 1 is never closed with ]."), ("*a", "The * at position 1 has nothing before it to repeat."),
            ("a{3,1}", "In {3,1} the first number is larger than the second."), ("abc\\", "It ends with a backslash that has nothing after it."),
            ("a(?:b|+c)", "The + at position 7 has nothing before it to repeat."),
        ]
        for (pattern, words) in mistakes {
            let bad = test(pattern, "some text")
            if !bad.failed || !bad.text.hasSuffix(words) { print("     \(pattern) gave: \(bad.text)") }
            check(bad.failed && bad.status == "BAD PATTERN" && bad.text == "This pattern cannot be used. " + words, "the bad pattern \(pattern) is a plain failure that says what is wrong")
        }
        check(test("\\p{Nonsense}", "x").failed && test("(?<=a+)b", "x").failed, "other bad patterns fail too, in general words")
        check(test("(", "").failed && test("", "some text").text.isEmpty && test("", "some text").status.isEmpty && test("a+", "").text.isEmpty && !test("a+", "").failed, "no pattern or no text gives nothing out, but a bad pattern is said at once")

        var runaway = TextResult()
        let took = seconds { runaway = run(RegexTester(patience: 0.5), ["pattern": "(a+)+$", "text": String(repeating: "a", count: 40) + "!"]) }
        print("     a runaway pattern was stopped after \(String(format: "%.2f", took)) s: \(runaway.status)")
        check(runaway.failed && runaway.status == "TOOK TOO LONG" && took < 3, "a pattern that would take for ever is stopped and said to take too long")
        let long = String(repeating: "the quick brown fox jumps over the lazy dog\n", count: 24_000)
        var many = TextResult()
        let tookMany = seconds { many = test("\\b(f)ox\\b", long) }
        var replaced = TextResult()
        let tookReplace = seconds { replaced = test("\\bfox\\b", long, "cat") }
        print("     \(Bytes.text(Int64(long.utf8.count))) searched in \(String(format: "%.2f", tookMany)) s, replaced in \(String(format: "%.2f", tookReplace)) s")
        check(many.status == "24000 MATCHES" && many.marks.count == 10_001 && many.text.hasSuffix("  Group 1: f\nand 23800 more") && tookMany < 3, "a megabyte is searched in good time; only the first matches are marked and listed")
        check(replaced.status == "24000 REPLACED" && replaced.text == long.replacingOccurrences(of: "fox", with: "cat") && tookReplace < 3, "and every match in it is replaced")
    }

    // Clean Links
    do {
        let tool = CleanLinks()
        func clean(_ text: String) -> TextResult { run(tool, ["text": text]) }
        let one = clean("https://example.com/page?utm_source=news&id=5&utm_medium=email#top")
        check(one.text == "https://example.com/page?id=5#top" && one.status == "1 LINK · 2 TRACKERS REMOVED", "Clean Links takes utm parts out and keeps the rest of the link")
        let prose = clean("See https://example.com/?fbclid=abc. Then (https://shop.example/item?gclid=1&color=red), ok?\nPlain https://example.org/a?b=1 stays.")
        check(prose.text == "See https://example.com/. Then (https://shop.example/item?color=red), ok?\nPlain https://example.org/a?b=1 stays." && prose.status == "3 LINKS · 2 TRACKERS REMOVED", "the text around links stays exactly as typed, full stops and brackets included")
        check(marked(prose, .found) == ["https://example.com/", "https://shop.example/item?color=red"], "the links that were changed are marked")
        let names = ["utm_campaign", "utm_term", "utm_content", "utm_id", "fbclid", "gclid", "dclid", "msclkid", "mc_eid", "mc_cid", "igshid", "_hsenc", "_hsmi", "yclid", "ttclid", "twclid", "li_fat_id", "gbraid", "wbraid", "mkt_tok", "_ga", "srsltid"]
        let left = names.filter { CleanLinks.clean("https://example.com/a?x=1&\($0)=abc123&y=2").link != "https://example.com/a?x=1&y=2" }
        if !left.isEmpty { print("     not removed: \(left)") }
        check(left.isEmpty && CleanLinks.clean("https://example.com/a?UTM_Source=x&Fbclid=y").link == "https://example.com/a", "all \(names.count) well-known trackers are removed, whatever their capitals")
        check(clean("https://youtu.be/dQw4w9WgXcQ?si=abcdef&t=42").text == "https://youtu.be/dQw4w9WgXcQ?t=42" && clean("https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=abc").text == "https://www.youtube.com/watch?v=dQw4w9WgXcQ" && clean("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=0123abcd").text == "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC", "si is removed on youtube, youtu.be and spotify links")
        check(clean("https://example.com/?si=keep&s=1&t=2&ref=home").text == "https://example.com/?si=keep&s=1&t=2&ref=home" && clean("https://notyoutube.com/?si=keep").status == "1 LINK · NOTHING TO REMOVE", "and left alone everywhere else")

        // A post, a video or a product is whole without what follows its question mark, whatever it is called.
        let post = clean("https://x.com/LeBale_V45/status/2122130356706935164?a=4nZ_a0Myd-L8gS4qzEs&s=20")
        check(post.text == "https://x.com/LeBale_V45/status/2122130356706935164" && post.status == "1 LINK · 2 TRACKERS REMOVED", "a post on X is cut back to the post alone, with names nobody has listed gone too")
        check(clean("https://twitter.com/i/web/status/123456?ref_src=twsrc%5Etfw&whatever=1").text == "https://twitter.com/i/web/status/123456" && clean("https://mobile.twitter.com/someone/status/42?s=46&t=abc#m").text == "https://mobile.twitter.com/someone/status/42#m", "on twitter.com and its mobile site as well, keeping what follows a hash sign")
        check(clean("https://x.com/someone?lang=en&s=20").text == "https://x.com/someone?lang=en" && clean("https://x.com/search?q=dotbelt&src=typed_query&f=live").text == "https://x.com/search?q=dotbelt&src=typed_query&f=live", "a profile or a search on X keeps what it needs")
        check(clean("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123&index=2&t=42s&ab_channel=Someone&pp=ygUE&feature=shared").text == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123&index=2&t=42s" && clean("https://www.youtube.com/shorts/abcDEF12345?feature=share&si=x").text == "https://www.youtube.com/shorts/abcDEF12345", "a YouTube video keeps the video, the list and the time, and nothing else")
        check(clean("https://www.instagram.com/reel/C1a2b3c4d5e/?igsh=MXg5&utm_source=ig_web_copy_link").text == "https://www.instagram.com/reel/C1a2b3c4d5e/" && clean("https://www.instagram.com/p/C1a2b3/?img_index=3&hl=en").text == "https://www.instagram.com/p/C1a2b3/?img_index=3", "an Instagram post keeps only which picture of it is meant")
        check(clean("https://www.tiktok.com/@someone/video/7300000000000000000?is_from_webapp=1&sender_device=pc&web_id=7&q=x").text == "https://www.tiktok.com/@someone/video/7300000000000000000" && clean("https://www.reddit.com/r/mac/comments/1abcde/a_title/?share_id=abc&utm_name=iossmf&context=3").text == "https://www.reddit.com/r/mac/comments/1abcde/a_title/?context=3" && clean("https://open.spotify.com/episode/4uLU6hMC?si=01ab&t=95&nd=1&dlsi=x").text == "https://open.spotify.com/episode/4uLU6hMC?t=95", "TikTok, Reddit and Spotify links are cut back the same way")
        let bought = clean("https://www.amazon.ca/Some-Thing-Long-Name/dp/B0ABCDEFGH/ref=sr_1_3?crid=2X&keywords=thing&qid=1700000000&sprefix=thi%2Caps%2C100&sr=8-3&th=1")
        check(bought.text == "https://www.amazon.ca/Some-Thing-Long-Name/dp/B0ABCDEFGH?th=1" && bought.status == "1 LINK · 6 TRACKERS REMOVED" && clean("https://www.amazon.com/s?k=usb+cable&ref=nb_sb_noss").text == "https://www.amazon.com/s?k=usb+cable", "an Amazon product loses the note in its path and all but the size or colour chosen; a search there keeps its words")
        check(clean("https://example.com/user/status/123?a=1&b=2").text == "https://example.com/user/status/123?a=1&b=2" && clean("https://notx.com/a/status/1?s=20").text == "https://notx.com/a/status/1?s=20", "the same shapes on other sites are left alone")
        check(clean("https://www.google.com/url?q=https%3A%2F%2Fexample.com%2Fpath%3Fa%3D1%26utm_source%3Dx&sa=D&ust=123").text == "https://example.com/path?a=1" && clean("https://www.google.co.uk/url?sa=t&url=https%3A%2F%2Fexample.com%2F&usg=AOv").text == "https://example.com/", "a Google redirect is unwrapped, and the link inside cleaned too")
        check(clean("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2Fnews%3Ffbclid%3DIwAR0&h=AT0xyz").text == "https://example.org/news", "a Facebook redirect is unwrapped")
        check(clean("https://www.youtube.com/redirect?event=video_description&redir_token=abc&q=https%3A%2F%2Fexample.net%2Fdocs%3Fpage%3D2&v=xyz").text == "https://example.net/docs?page=2", "a YouTube redirect is unwrapped")
        check(clean("https://www.google.com/search?q=https%3A%2F%2Fexample.com").text == "https://www.google.com/search?q=https%3A%2F%2Fexample.com" && clean("https://www.google.com/url?q=not-a-link").text == "https://www.google.com/url?q=not-a-link", "a Google search, or a redirect with no link in it, is left alone")
        check(clean("www.example.com/?utm_source=x and <a href=\"http://example.com/a?b=1&amp;utm_source=x&amp;c=2\">").text == "www.example.com/ and <a href=\"http://example.com/a?b=1&amp;c=2\">", "links without https and links inside HTML are found")
        let odd = clean("\u{1F600} café https://example.com/?utm_source=x\r\nnext \u{1F600} https://example.com/caf%C3%A9?q=été&gclid=1#é\r\n")
        check(odd.text == "\u{1F600} café https://example.com/\r\nnext \u{1F600} https://example.com/caf%C3%A9?q=été#é\r\n" && marked(odd, .found) == ["https://example.com/", "https://example.com/caf%C3%A9?q=été#é"], "emoji, accents and Windows line breaks around links are kept, and the marks are in the right place")
        check(clean("no links here, just text.").text == "no links here, just text." && clean("no links here").status == "NO LINKS" && clean("").text.isEmpty && clean("").status.isEmpty, "text with no links comes back unchanged; nothing in gives nothing out")
        let long = (0..<15_000).map { "Read https://example.com/page/\($0)?utm_source=news&id=\($0)&fbclid=abc now.\n" }.joined()
        var many = TextResult()
        let took = seconds { many = clean(long) }
        print("     \(Bytes.text(Int64(long.utf8.count))) with 15,000 links cleaned in \(String(format: "%.2f", took)) s: \(many.status)")
        var tailed = TextResult()
        let tookTail = seconds { tailed = clean("(see https://example.com/a_(b)?gclid=1" + String(repeating: ")", count: 1_000_000)) }
        check(tailed.text.hasPrefix("(see https://example.com/a_(b))))") && tailed.text.count == 1_000_030 && tookTail < 3, "a link followed by a megabyte of brackets is cleaned in good time, keeping its own bracket")
        check(many.status == "15000 LINKS · 30000 REMOVED" && many.text.hasPrefix("Read https://example.com/page/0?id=0 now.\nRead https://example.com/page/1?id=1 now.\n") && !many.text.contains("utm_") && took < 5, "a megabyte of links is cleaned in good time")
    }

    // Password Generator
    do {
        let tool = PasswordGenerator()
        func make(_ changes: [String: String] = [:]) -> TextResult { run(tool, [:], changes) }
        func has(_ password: String, _ set: String) -> Bool { password.contains { set.contains($0) } }
        let small = "abcdefghijklmnopqrstuvwxyz", capital = "ABCDEFGHIJKLMNOPQRSTUVWXYZ", digit = "0123456789", symbol = "!#$%&()*+,-./:;<=>?@[]^_{}~"
        let usual = make()
        print("     \(usual.text)  \(usual.status)")
        check(usual.text.count == 20 && !usual.text.contains("\n") && usual.status == "20 CHARACTERS · 129 BITS", "Password Generator makes one password of 20 characters, and says its real strength")
        let many = make(["count": "20", "length": "8"]).text.components(separatedBy: "\n")
        check(many.count == 20 && Set(many).count == 20 && many.allSatisfy { $0.count == 8 }, "it makes 20 different passwords of 8 characters")
        var source = PasswordGenerator.Source()
        let crowd = (0..<2000).map { _ in PasswordGenerator.make(length: 8, kinds: PasswordGenerator.kinds(digits: true, symbols: true, easy: false), using: &source) }
        check(crowd.allSatisfy { has($0, small) && has($0, capital) && has($0, digit) && has($0, symbol) }, "each of 2,000 short passwords has a small letter, a capital, a digit and a symbol")
        let seen = Set(crowd.joined())
        check(seen == Set(small + capital + digit + symbol), "between them they use every one of the 89 characters and no others")
        let letters = make(["digits": "no", "symbols": "no", "count": "20", "length": "64"])
        check(!has(letters.text, digit + symbol) && letters.text.components(separatedBy: "\n").allSatisfy { $0.count == 64 && has($0, small) && has($0, capital) } && letters.status == "64 CHARACTERS · 364 BITS", "digits and symbols can be switched off, at 64 characters")
        check(!has(make(["symbols": "no", "count": "20"]).text, symbol) && has(make(["symbols": "no", "count": "20"]).text, digit) && make(["symbols": "no", "length": "12"]).status == "12 CHARACTERS · 71 BITS", "symbols alone can be switched off")
        let easy = make(["easy": "yes", "count": "20", "length": "64"])
        check(!has(easy.text, "0O1lI|") && has(easy.text, "23456789") && has(easy.text, "!#$%&*+-=?@") && easy.status == "64 CHARACTERS · 389 BITS", "easy to read leaves out 0, O, 1, l and I")
        check(abs(PasswordGenerator.bits(length: 8, kinds: PasswordGenerator.kinds(digits: false, symbols: false, easy: false)) - 45.5922) < 0.0001, "the strength counts only passwords that have every kind: 45.59 bits for 8 letters")

        var first = Seeded(state: 1), again = Seeded(state: 1), other = Seeded(state: 2)
        let settings = Settings(for: tool.options, ["count": "5"])
        let fixed = tool.run(settings, using: &first).text
        check(fixed == tool.run(settings, using: &again).text && fixed != tool.run(settings, using: &other).text, "the same random numbers give the same passwords, and other numbers give others")
        var stuck = Stuck()
        let forced = PasswordGenerator.make(length: 12, kinds: PasswordGenerator.kinds(digits: true, symbols: true, easy: false), using: &stuck)
        check(forced.count == 12 && has(forced, small) && has(forced, capital) && has(forced, digit) && has(forced, symbol), "even a broken random source ends, with every kind present")
        check(make(["length": "500", "count": "99"]).text.components(separatedBy: "\n").map(\.count) == [Int](repeating: 64, count: 20), "sizes beyond the sliders are held to 64 characters and 20 passwords")
    }

    // CSV to JSON
    do {
        let tool = CSVJSON()
        func toJSON(_ text: String, _ changes: [String: String] = [:]) -> TextResult { run(tool, ["text": text], changes) }
        func toCSV(_ text: String, _ changes: [String: String] = [:]) -> TextResult {
            run(tool, ["text": text], changes.merging(["direction": "csv"]) { first, _ in first })
        }
        let table = "name,age,active,note\nAda,36,true,\"likes \"\"quotes\"\", commas\"\nBob,007,FALSE,\"two\nlines\"\n"
        let json = toJSON(table)
        print("     " + json.text.replacingOccurrences(of: "\n", with: "\n     "))
        check(json.text == """
        [
          {
            "name": "Ada",
            "age": 36,
            "active": true,
            "note": "likes \\"quotes\\", commas"
          },
          {
            "name": "Bob",
            "age": "007",
            "active": false,
            "note": "two\\nlines"
          }
        ]
        """ && json.status == "2 ROWS · 4 COLUMNS", "CSV to JSON reads quoted fields, doubled quotes and line breaks inside quotes")
        check(run(JSONFormatter(), ["text": json.text]).status.hasPrefix("VALID"), "what it writes is valid JSON")
        check(toJSON("a;b;c\n1,5;x;\n").text.contains("\"a\": \"1,5\",\n    \"b\": \"x\",\n    \"c\": null") && toJSON("a\tb\n1\tx, y\n").text.contains("\"a\": 1,\n    \"b\": \"x, y\""), "it finds semicolons and tabs by itself")
        check(toJSON(table, ["headings": "no"]).text == "[\n  [\"name\", \"age\", \"active\", \"note\"],\n  [\"Ada\", 36, true, \"likes \\\"quotes\\\", commas\"],\n  [\"Bob\", \"007\", false, \"two\\nlines\"]\n]" && toJSON(table, ["headings": "no"]).status == "3 ROWS · 4 COLUMNS", "without headings, each row is a list")
        check(toJSON("n,ok,e\n36,true,\n", ["guess": "no"]).text.contains("\"n\": \"36\",\n    \"ok\": \"true\",\n    \"e\": \"\""), "with guessing off, everything is text")
        check(toJSON("a,b,c,d,e,f\n-1.5,1e5,12345678901234567890,0,0.50, 42 \n").text.contains("\"a\": -1.5,\n    \"b\": \"1e5\",\n    \"c\": \"12345678901234567890\",\n    \"d\": 0,\n    \"e\": 0.50,\n    \"f\": 42\n"), "numbers are guessed carefully: codes and very long numbers stay text")
        check(toJSON("\u{FEFF}naïve,\u{1F600}\r\nél\"an,\"tab\there\"\r\n\r\n").text == "[\n  {\n    \"naïve\": \"él\\\"an\",\n    \"\u{1F600}\": \"tab\\there\"\n  }\n]", "a byte order mark, Windows line breaks, accents, emoji and a stray quote are handled")
        check(toJSON("a,,a\n1,2,3,4\n5\n").text == "[\n  {\n    \"a\": 1,\n    \"column 2\": 2,\n    \"a 2\": 3,\n    \"column 4\": 4\n  },\n  {\n    \"a\": 5,\n    \"column 2\": null,\n    \"a 2\": null,\n    \"column 4\": null\n  }\n]", "missing and repeated headings get names, and short rows are filled")
        let open = toJSON("a,b\n1,\"never closed\n2,3\n")
        check(open.failed && open.text == "A quote that opens on line 2 is never closed." && open.status == "QUOTE NOT CLOSED", "a quote that is never closed is a plain failure")

        let list = #"[{"name":"Ada","age":36},{"name":"Bob, Jr.","city":"Paris \"FR\"","age":null,"tags":["a","b"],"ok":true}]"#
        let csv = toCSV(list)
        print("     " + csv.text.replacingOccurrences(of: "\n", with: "\n     "))
        check(csv.text == "name,age,city,tags,ok\nAda,36,,,\n\"Bob, Jr.\",,\"Paris \"\"FR\"\"\",\"[\"\"a\"\",\"\"b\"\"]\",true" && csv.status == "2 ROWS · 5 COLUMNS", "JSON to CSV uses every key in the order first seen and quotes only when needed")
        check(toCSV(list, ["headings": "no"]).text.hasPrefix("Ada,36,,,\n"), "the heading row can be left out")
        check(toCSV(#"[{"a":"caf\u00e9 \ud83d\ude00\nx \"y\" \\ \/","b":" pad ","c":1.50}]"#).text == "a,b,c\n\"café \u{1F600}\nx \"\"y\"\" \\ /\",\" pad \",1.50", "escapes in JSON text are read, and numbers stay as written")
        check(toCSV(#"{"a":1,"b":"x"}"#).text == "a,b\n1,x" && toCSV("[[1,\"a,b\"],[2,null]]").text == "1,\"a,b\"\n2," && toCSV("[]").text.isEmpty, "one object is one row, a list of lists is a table, and an empty list is nothing")
        let cut = toCSV("[{\"a\": 1},\n {\"a\": ]")
        check(cut.failed && cut.status == "MISTAKE AT LINE 2" && cut.text.hasPrefix("Line 2, column 8: "), "JSON with a mistake is a plain failure that says where")
        check(toCSV("[1, 2, 3]").failed && toCSV("\"text\"").failed && toCSV("[{\"a\":1}, 2]").status == "NOT A LIST" && toCSV("[1]").text.contains("needs a list of objects"), "JSON that is not a list of objects is a plain failure")
        check(toCSV(table).status == "NOT JSON" && toCSV(table).text.contains("Choose To JSON") && toJSON(list).status == "THIS IS JSON" && toJSON(list).text.contains("Choose To CSV") && !toJSON("[x],y\n1,2").failed, "a table given where JSON is wanted, or JSON where a table is, is said plainly")
        check(toCSV(toJSON(table).text).text == "name,age,active,note\nAda,36,true,\"likes \"\"quotes\"\", commas\"\nBob,007,false,\"two\nlines\"", "CSV turned to JSON and back is the same table")
        check(toJSON("").text.isEmpty && toCSV("  \n").text.isEmpty && !toCSV("").failed, "nothing in gives nothing out")
        let long = "id,name,price,stock\n" + (0..<30_000).map { "\($0),\"Item, number \($0)\",\($0).50,true\n" }.joined()
        var big = TextResult(), back = TextResult()
        let took = seconds { big = toJSON(long) }
        let tookBack = seconds { back = toCSV(big.text) }
        print("     \(Bytes.text(Int64(long.utf8.count))) of CSV to JSON in \(String(format: "%.2f", took)) s, and \(Bytes.text(Int64(big.text.utf8.count))) of JSON back in \(String(format: "%.2f", tookBack)) s")
        check(big.status == "30000 ROWS · 4 COLUMNS" && back.text + "\n" == long && took < 3 && tookBack < 3, "a megabyte of CSV goes to JSON and back unchanged, in good time")
    }

    // URL Encode
    do {
        let tool = URLEncoder()
        func encode(_ text: String, _ what: String = "piece") -> TextResult { run(tool, ["text": text], ["what": what]) }
        func decode(_ text: String, _ what: String = "piece") -> TextResult { run(tool, ["text": text], ["direction": "decode", "what": what]) }
        check(encode("a b&c=d/e?f").text == "a%20b%26c%3Dd%2Fe%3Ff" && encode("a b&c=d/e?f").status == "ENCODED · 21 CHARACTERS", "URL Encode encodes & = ? and / in one piece of a link")
        check(encode("café \u{1F600}").text == "caf%C3%A9%20%F0%9F%98%80" && encode("Az09-._~").text == "Az09-._~" && encode("100%").text == "100%25" && encode("a\r\nb").text == "a%0D%0Ab", "accents, emoji and line breaks become UTF-8 percent codes; safe characters stay")
        check(encode("https://example.com/a b?q=café&x=1#frag", "link").text == "https://example.com/a%20b?q=caf%C3%A9&x=1#frag", "a whole link keeps the characters that shape it")
        check(encode("https://e.com/a%20b c?p=100%", "link").text == "https://e.com/a%20b%20c?p=100%25" && encode("https://a.com/x y\nhttps://b.com/é", "link").text == "https://a.com/x%20y\nhttps://b.com/%C3%A9", "in a link, codes already there are not encoded twice, and each line is its own link")
        check(decode("a%20b%26c%3Dd%2Fe%3Ff").text == "a b&c=d/e?f" && decode("caf%C3%A9%20%f0%9f%98%80").text == "café \u{1F600}" && decode("caf%C3%A9").status == "DECODED · 4 CHARACTERS", "decoding a piece turns every code back, small hex letters too")
        check(decode("https://e.com/a%20b?q=x%26y%3D1&r=100%25", "link").text == "https://e.com/a b?q=x%26y%3D1&r=100%25", "decoding a whole link leaves the codes that would change its meaning")
        let bad = decode("100% sure")
        check(bad.failed && bad.status == "BAD % SIGN" && bad.text.hasPrefix("The % sign at position 4 is not followed by two hex digits"), "a bad percent sign is a plain failure that says where")
        check(decode("é%zz").text.contains("position 2") && decode("%4").failed && decode("ok%").failed, "so are %zz, and a % too near the end")
        check(decode("%C3").failed && decode("%C3").status == "NOT TEXT" && decode("%FF%FE").failed, "codes that do not spell UTF-8 text are a plain failure")
        check(encode("").text.isEmpty && decode("").text.isEmpty && !decode("").failed, "nothing in gives nothing out")
        let long = String(repeating: "Dotbelt çà & là? \u{1F600} 100% / done\r\n", count: 30_000)
        var back = ""
        let took = seconds { back = decode(encode(long).text).text }
        print("     \(Bytes.text(Int64(long.utf8.count))) encoded and decoded in \(String(format: "%.2f", took)) s")
        check(back == long && took < 3, "a megabyte goes there and back unchanged, in good time")
    }

    // Odd input must never crash a tool, and what comes out must still make sense.
    do {
        var source = Seeded(state: 2026)
        let bits = [
            "a", "B", "z", " ", " ", "\n", "\r\n", "\t", "é", "e\u{301}", "\u{1F600}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{0}", "\u{FEFF}", "\u{200B}", "\u{2028}", "中", "ß",
            ".", ",", ";", ":", "!", "?", "'", "\"", "\"\"", "-", "_", "+", "=", "&", "#", "/", "\\", "%", "%2", "%C3", "%41", "(", ")", "[", "]", "{",
            "}", "*", "^", "$", "|", "<", ">", "~", "@", "0", "1", "9", "12", "\\d", "\\w+", "(a+)+", "$1", "==", "eyJhbGciOiJIUzI1NiJ9", "e30",
            "true", "null", "http://", "https://example.com/?utm_source=x&a=1", "www.", "?q=", "utm_", "2026-11-15", "T14:30", "Z", "1794753000",
        ]
        let tools: [TextTool] = DeveloperShelf.tools.compactMap { $0 as? TextTool }.map { $0 is RegexTester ? RegexTester(patience: 0.2) : $0 }
        var runs = 0, bad: [String] = []
        for round in 0..<300 {
            var input = (0..<Int.random(in: 0..<40, using: &source)).map { _ in bits.randomElement(using: &source)! }.joined()
            if round == 0 { input = "" }
            if round == 1 { input = String(repeating: "[", count: 5000) + String(repeating: "{\"a\":", count: 5000) }
            if round == 2 { input = String(repeating: "\"", count: 9999) + String(repeating: "\n", count: 9999) }
            for tool in tools {
                var slots: [String: String] = [:]
                for slot in tool.slots {
                    // Now and then the boxes of a tool get different text, or none.
                    let own = Int.random(in: 0..<4, using: &source)
                    slots[slot.key] = own == 0 ? "" : own == 1 ? String(input.reversed()) : input
                }
                for changes in everySetting(tool.options) {
                    let result = run(tool, slots, changes)
                    runs += 1
                    let length = result.text.utf16.count
                    let fits = result.status.count <= 32 && result.status.allSatisfy(allowed.contains)
                    let marksFit = result.marks.allSatisfy { $0.range.location >= 0 && $0.range.length >= 0 && NSMaxRange($0.range) <= length }
                    let said = !result.failed || !result.text.isEmpty
                    if !fits || !marksFit || !said { bad.append("\(tool.info.id) \(changes) on \(slots): \(result.status)") }
                }
            }
        }
        if !bad.isEmpty { print("     " + bad.prefix(5).joined(separator: "\n     ")) }
        check(bad.isEmpty, "\(runs) runs on odd text, with every setting: no crash, statuses that fit, marks inside the result, failures in words")
    }

    // What one direction writes, the other must read back, whatever the text.
    do {
        var source = Seeded(state: 77)
        let bits = [
            "a", "B", "z", " ", " ", "\n", "\r\n", "\r", "é", "e\u{301}", "\u{1F600}", "\u{200B}", "中", "ß", ".", ",", ",", "\"", "\"", "'", "-",
            "+", "=", "&", "#", "/", "?", "\\", "%", "%41", "(", ")", "0", "12", "true", "null", "http://example.com/?utm_source=x&a=1",
        ]
        func words(_ most: Int) -> String {
            (0..<Int.random(in: 0..<most, using: &source)).map { _ in bits.randomElement(using: &source)! }.joined()
        }
        let base = Base64(), url = URLEncoder(), csv = CSVJSON(), links = CleanLinks(), stamp = TimestampConverter()
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var wrong: [String] = []
        for _ in 0..<400 {
            let text = words(40)
            if !text.isEmpty {
                for changes in [[:], ["url": "yes"], ["wrap": "yes"], ["url": "yes", "wrap": "yes"]] {
                    let there = run(base, ["text": text], changes).text
                    if run(base, ["text": there], ["direction": "decode"]).text != text { wrong.append("base64 \(changes) \(text.debugDescription)") }
                }
                let coded = run(url, ["text": text]).text
                if coded != text.addingPercentEncoding(withAllowedCharacters: safe) || run(url, ["text": coded], ["direction": "decode"]).text != text {
                    wrong.append("url \(text.debugDescription)")
                }
                let whole = run(url, ["text": text], ["what": "link"]).text
                if run(url, ["text": whole], ["what": "link"]).text != whole { wrong.append("url link twice \(text.debugDescription)") }
                let cleaned = run(links, ["text": text]).text
                if run(links, ["text": cleaned]).text != cleaned { wrong.append("links twice \(text.debugDescription)") }
            }
            // A table of awkward fields, written as CSV by the tool's own rule for quoting.
            let columns = Int.random(in: 2...5, using: &source)
            let table = (0..<Int.random(in: 1...6, using: &source)).map { _ in (0..<columns).map { _ in words(6) } }
            let written = table.map { $0.map(CSVJSON.field).joined(separator: ",") }.joined(separator: "\r\n")
            if (try? CSVJSON.table(written)) != table { wrong.append("csv read \(written.debugDescription)") }
            let json = run(csv, ["text": written], ["headings": "no", "guess": "no"]).text
            if (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String]] != table { wrong.append("csv to json \(written.debugDescription)") }
            if CSVJSON.table(json: json) != table { wrong.append("json to csv \(written.debugDescription)") }
        }
        let now = Date(timeIntervalSince1970: 1_794_744_000), paris = TimeZone(identifier: "Europe/Paris")!
        for _ in 0..<300 {
            let millis = Int64.random(in: 100_000_000_000...9_000_000_000_000, using: &source) * (Bool.random(using: &source) ? 1 : -1)
            func row(_ label: String, _ typed: String) -> String {
                let lines = stamp.run(["time": typed], Settings(for: stamp.options), now: now, zone: paris).text.components(separatedBy: "\n")
                return String((lines.first { $0.hasPrefix(label) } ?? "").dropFirst(14))
            }
            if row("Milliseconds", row("ISO 8601", String(millis))) != String(millis) { wrong.append("timestamp \(millis)") }
        }
        if !wrong.isEmpty { print("     " + wrong.prefix(6).joined(separator: "\n     ")) }
        check(wrong.isEmpty, "400 odd texts and tables and 300 moments go there and back unchanged: Base64, URL codes, CSV, JSON and ISO 8601")
    }

    // What every text tool shows on the dot display must fit it.
    do {
        var shown: [String] = []
        for case let tool as TextTool in DeveloperShelf.tools {
            for input in ["", "hello", "{\"a\":1}", "a,b\n1,2", "(", "%", "https://example.com/?utm_source=x", "1794753000"] {
                let slots = Dictionary(uniqueKeysWithValues: tool.slots.map { ($0.key, input) })
                shown.append(run(tool, slots).status)
                for option in tool.options {
                    guard case .pick(let choices) = option.kind else { continue }
                    for choice in choices { shown.append(run(tool, slots, [option.key: choice.0]).status) }
                }
            }
        }
        let unfit = Set(shown).filter { $0.count > 32 || !$0.allSatisfy(allowed.contains) }
        if !unfit.isEmpty { print("     does not fit the display: \(unfit)") }
        check(unfit.isEmpty, "\(Set(shown).count) different statuses all fit the display: 32 characters, capitals only")
    }

    checkNumberBases()
    checkPlistJSON()
    checkXMLFormatter()
    checkCronExplainer()
    checkYAMLJSON()
    checkByChance()
    checkLoremIpsum()
    checkUnicodeInspector()
}

private func checkNumberBases() {
    let tool = NumberBases()
    func show(_ text: String, _ from: String = "auto") -> TextResult { run(tool, ["text": text], ["from": from]) }
    func row(_ label: String, _ result: TextResult) -> String {
        let line = result.text.components(separatedBy: "\n").first { $0.hasPrefix(label + " ") } ?? ""
        return String(line.dropFirst(15))
    }

    let plain = show("255")
    print("     " + plain.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(plain.text == """
    Decimal        255
    Hexadecimal    FF
    Octal          377
    Binary         1111 1111
    Character      ÿ  U+00FF  LATIN SMALL LETTER Y WITH DIAERESIS

    Signed 8-bit   -1   FF
    Signed 16-bit  255  00FF
    Signed 32-bit  255  000000FF
    Signed 64-bit  255  00000000000000FF
    """ && plain.status == "READ AS DECIMAL · 8 BITS", "Number Bases shows 255 in every base, as the signed number its bits spell, and as its character")
    check(marked(plain, .quiet) == ["Decimal", "Hexadecimal", "Octal", "Binary", "Character", "Signed 8-bit", "Signed 16-bit", "Signed 32-bit", "Signed 64-bit"], "the labels are marked quiet")
    let spellings = ["0xFF", "0Xff", "0b11111111", "0B1111_1111", "0o377", "+255", " 255 ", "0b 1111 1111", "0x00ff"]
    check(spellings.allSatisfy { row("Decimal", show($0)) == "255" } && show("0xFF").status == "READ AS HEXADECIMAL · 8 BITS" && show("0b1").status == "READ AS BINARY · 1 BIT" && show("0o17").status == "READ AS OCTAL · 4 BITS", "0x, 0b and 0o say the base, in capitals or not, and the display says how the number was read")
    check(row("Decimal", show("ff", "16")) == "255" && row("Decimal", show("1111 1111", "2")) == "255" && row("Decimal", show("377", "8")) == "255" && row("Hexadecimal", show("255", "10")) == "FF" && row("Decimal", show("0xff", "16")) == "255", "without a prefix the number is read in the base chosen")
    check(row("Decimal", show("0b11", "16")) == "2833" && row("Decimal", show("0x1F", "10")) == "31" && row("Decimal", show("0b101", "8")) == "5" && show("0x1F", "2").status == "READ AS HEXADECIMAL · 5 BITS", "a prefix for another base wins, unless it reads as digits of the base chosen: 0b11 is B11 in hexadecimal")
    check(row("Decimal", show("1,000,000")) == "1000000" && row("Decimal", show("1_000_000")) == "1000000" && row("Hexadecimal", show("0xDEAD_BEEF")) == "DEADBEEF", "commas, underscores and spaces between the digits are let through")

    let minus = show("-42")
    check(minus.text == """
    Decimal        -42
    Hexadecimal    -2A
    Octal          -52
    Binary         -0010 1010

    Signed 8-bit   -42  D6
    Signed 16-bit  -42  FFD6
    Signed 32-bit  -42  FFFFFFD6
    Signed 64-bit  -42  FFFFFFFFFFFFFFD6
    """, "a negative number is shown with the bits that hold it in 8, 16, 32 and 64 bits")
    check(row("Decimal", show("-0x2A")) == "-42" && row("Decimal", show("\u{2212}42")) == "-42" && row("Decimal", show("-0")) == "0" && row("Signed 8-bit", show("-128")) == "-128  80" && !show("-129").text.contains("Signed 8-bit") && row("Signed 16-bit", show("-129")) == "-129  FF7F", "the sign may come before a prefix; -128 fits in 8 bits and -129 does not")
    check(row("Signed 8-bit", show("128")) == "-128  80" && row("Signed 8-bit", show("127")) == "127  7F" && !show("256").text.contains("Signed 8-bit") && row("Signed 16-bit", show("65535")) == "-1     FFFF" && row("Signed 32-bit", show("0xFFFFFFFE")) == "-2          FFFFFFFE" && row("Signed 64-bit", show("0xFFFFFFFE")) == "4294967294  00000000FFFFFFFE", "a number with its top bit set also spells a negative one: FFFFFFFE is -2 in 32 bits")
    let edge = show("9223372036854775808"), last = show("18446744073709551615"), least = show("-9223372036854775808")
    check(row("Signed 64-bit", edge) == "-9223372036854775808  8000000000000000" && row("Signed 64-bit", last) == "-1  FFFFFFFFFFFFFFFF" && row("Signed 64-bit", least) == "-9223372036854775808  8000000000000000" && show("-9223372036854775809").text.hasSuffix("\n\nToo large for 64 bits."), "the edges of 64 bits are right, and one past them is said to be too large")

    let big = show("340282366920938463463374607431768211455")
    check(row("Hexadecimal", big) == String(repeating: "F", count: 32) && row("Octal", big) == "3" + String(repeating: "7", count: 42) && row("Binary", big) == [String](repeating: "1111", count: 32).joined(separator: " ") && big.text.hasSuffix("\n\nToo large for 64 bits.") && big.status == "READ AS DECIMAL · 128 BITS", "a number beyond 64 bits is worked out exactly: two to the 128th less one is 32 Fs")
    let power = show("1267650600228229401496703205376")
    check(row("Hexadecimal", power) == "1" + String(repeating: "0", count: 25) && row("Octal", power) == "2" + String(repeating: "0", count: 33) && row("Decimal", show("-0x" + String(repeating: "f", count: 32))) == "-340282366920938463463374607431768211455", "and two to the 100th, and a negative one of 128 bits")
    // Every base against the system's own arithmetic, for numbers that fit in 64 bits, and there and
    // back for numbers that do not.
    var seed: UInt64 = 99, wrong: [String] = []
    func next() -> UInt64 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return seed ^ (seed >> 29)
    }
    for round in 0..<2000 {
        let value = next() >> (next() % 64)
        let shown = show([String(value), "0x" + String(value, radix: 16), "0b" + String(value, radix: 2), "0o" + String(value, radix: 8)][round % 4])
        if row("Decimal", shown) != String(value) || row("Hexadecimal", shown) != String(value, radix: 16, uppercase: true) || row("Octal", shown) != String(value, radix: 8)
            || row("Binary", shown).filter({ $0 != " " }).drop(while: { $0 == "0" }) != String(value, radix: 2).drop(while: { $0 == "0" })[...]
            || row("Signed 64-bit", shown).split(separator: " ").first.map(String.init) != String(Int64(bitPattern: value)) {
            wrong.append(String(value))
        }
        let long = (0..<(1 + Int(next() % 60))).map { _ in String(next() % 10) }.joined()
        let trimmed = String(long.drop(while: { $0 == "0" }))
        let hex = row("Hexadecimal", show(long)), back = row("Decimal", show("0x" + hex)), octal = row("Decimal", show(row("Octal", show(long)), "8"))
        let binary = row("Decimal", show(row("Binary", show(long)), "2"))
        if back != (trimmed.isEmpty ? "0" : trimmed) || octal != back || binary != back { wrong.append(long) }
    }
    if !wrong.isEmpty { print("     wrong: \(wrong.prefix(5))") }
    check(wrong.isEmpty, "2,000 numbers of up to 64 bits agree with the system's arithmetic in every base, and 2,000 of up to 60 digits go to hexadecimal, octal and binary and back unchanged")

    check(row("Character", show("65")) == "A  U+0041  LATIN CAPITAL LETTER A" && row("Character", show("0x1F600")) == "\u{1F600}  U+1F600  GRINNING FACE" && row("Character", show("0x20AC")) == "€  U+20AC  EURO SIGN", "a number that is a character shows the character, its code and its name")
    check(row("Character", show("10")) == "U+000A  LF, a control character" && row("Character", show("32")) == "U+0020  SPACE" && row("Character", show("0x301")) == "U+0301  COMBINING ACUTE ACCENT" && row("Character", show("127")) == "U+007F  DEL, a control character", "characters that cannot be seen are named and not drawn")
    check(!show("0x110000").text.contains("Character") && !show("0xD800").text.contains("Character") && !show("-65").text.contains("Character") && !show("0xFFFFF").text.contains("Character"), "numbers that are no character have no such row")

    let table = show("255\n-42\n\n0x41\n  0b1000000000000000\n")
    print("     " + table.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(table.text == """
    Decimal  Hex   Octal   Binary               Signed             Character
    255      FF    377     1111 1111            -1 in 8 bits       ÿ  U+00FF  LATIN SMALL LETTER Y WITH DIAERESIS
    -42      -2A   -52     -0010 1010           D6 in 8 bits
    65       41    101     0100 0001                               A  U+0041  LATIN CAPITAL LETTER A
    32768    8000  100000  1000 0000 0000 0000  -32768 in 16 bits  耀  U+8000  CJK UNIFIED IDEOGRAPH-8000
    """ && table.status == "4 NUMBERS" && marked(table, .quiet).count == 1 && marked(table, .quiet)[0].hasPrefix("Decimal  Hex "), "several numbers, one on each line, make a table that is lined up")

    let fraction = show("3.14"), letters = show("ff"), mixed = show("12a", "10")
    check(fraction.failed && fraction.status == "NOT A NUMBER" && fraction.text == "\"3.14\" is not a whole number. Only whole numbers can be shown in other bases.", "a number with a decimal point is refused plainly")
    check(letters.failed && letters.text == "\"ff\" cannot be read as decimal: \"f\" is not a decimal digit. If it is hexadecimal, write 0xff." && mixed.failed && mixed.text.hasSuffix("write 0x12a."), "letters with no prefix are not guessed to be hexadecimal: the way to say so is given")
    check(show("0b102").text == "\"0b102\" cannot be read as binary: \"2\" is not a binary digit." && show("89", "8").text.contains("\"8\" is not an octal digit") && show("0xZZ").failed && show("hello").failed && show("-").text == "There is a sign here but no number." && show("0x").text == "\"0x\" has no digits in it." && show("١٢٣").failed, "a wrong digit, a bare sign and a bare prefix are plain failures")
    let third = show("1\n2\n\n0b12\n4")
    check(third.failed && third.status == "MISTAKE AT LINE 4" && third.text.hasPrefix("Line 4: \"0b12\" cannot be read as binary"), "in a list, the line of the mistake is named")
    let longest = String(repeating: "9", count: 1024)
    var huge = TextResult()
    let took = seconds { huge = show(longest) }
    check(!huge.failed && row("Decimal", huge) == longest && huge.status == "READ AS DECIMAL · 3402 BITS" && took < 1 && show(longest + "9").failed && show(longest + "9").text.contains("1025 digits"), "1,024 digits are worked out exactly, in good time; more are refused plainly")
    check(show("").text.isEmpty && show(" \n\n ").status.isEmpty && !show("").failed, "nothing in gives nothing out")
    var many = TextResult()
    let tookMany = seconds { many = show((0..<20_000).map { "0x\(String($0 * 7919, radix: 16))" }.joined(separator: "\n")) }
    print("     a table of 20,000 numbers in \(String(format: "%.2f", tookMany)) s")
    check(many.status == "20000 NUMBERS" && many.text.components(separatedBy: "\n").count == 20_001 && many.text.contains("\n\(19_999 * 7919) ") && tookMany < 3, "a table of 20,000 numbers is made in good time")
}

/// What the system makes of JSON, or nil.
private func systemJSON(_ text: String) -> NSObject? {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) as? NSObject
}

/// What the system makes of a property list, or nil.
private func systemPlist(_ text: String) -> NSObject? {
    (try? PropertyListSerialization.propertyList(from: Data(text.utf8), options: [], format: nil)) as? NSObject
}

/// The kind of a value the system read from a property list.
private func kind(_ value: Any?) -> String {
    guard let value else { return "nothing" }
    let object = value as AnyObject
    if CFGetTypeID(object) == CFBooleanGetTypeID() { return "boolean" }
    if let number = value as? NSNumber { return CFNumberIsFloatType(number) ? "real" : "integer" }
    if value is String { return "string" }
    if value is [Any] { return "array" }
    if value is [String: Any] { return "dict" }
    if value is Date { return "date" }
    if value is Data { return "data" }
    return "other"
}

/// Random numbers that are the same every time.
private struct Dice {
    var state: UInt64

    mutating func roll(_ below: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state ^ (state >> 31)) >> 33) % below
    }
}

/// Some JSON made by chance: maps, lists, awkward text, numbers of every kind, true and false. With
/// `nothing`, null as well.
private func chanceJSON(_ dice: inout Dice, depth: Int = 0, nothing: Bool, words: [String]) -> String {
    func text(_ dice: inout Dice) -> String {
        CSVJSON.quoted((0..<dice.roll(4)).map { _ in words[dice.roll(words.count)] }.joined())
    }
    switch dice.roll(depth > 3 ? 6 : 9) {
    case 0: return text(&dice)
    case 1: return ["0", "7", "-12", "1234567890123", "1.5", "-0.25", "1e3", "2.5E-4", "100", "3.0"][dice.roll(10)]
    case 2: return dice.roll(2) == 0 ? "true" : "false"
    case 3: return nothing ? "null" : text(&dice)
    case 4: return text(&dice)
    case 5: return String(dice.roll(100_000) - 50_000)
    case 6, 7:
        var keys = Set<String>(), pairs: [String] = []
        for _ in 0..<dice.roll(5) {
            let key = text(&dice)
            if keys.insert(key).inserted { pairs.append(key + ":" + chanceJSON(&dice, depth: depth + 1, nothing: nothing, words: words)) }
        }
        return "{" + pairs.joined(separator: ",") + "}"
    default:
        return "[" + (0..<dice.roll(5)).map { _ in chanceJSON(&dice, depth: depth + 1, nothing: nothing, words: words) }.joined(separator: ",") + "]"
    }
}

private func checkPlistJSON() {
    let tool = PlistJSON()
    func toJSON(_ text: String) -> TextResult { run(tool, ["text": text]) }
    func toPlist(_ text: String) -> TextResult { run(tool, ["text": text], ["turn": "plist"]) }
    let top = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n"

    let list = top + """
    <dict>
    \t<key>Zeta</key>
    \t<string>Dotbelt &amp; Co &lt;3 caf&#233; \u{1F600}</string>
    \t<key>alpha</key>
    \t<integer>42</integer>
    \t<key>Price</key>
    \t<real>3.50</real>
    \t<key>Whole</key>
    \t<real>7</real>
    \t<key>Hidden</key>
    \t<true/>
    \t<key>Shown</key>
    \t<false/>
    \t<key>Made</key>
    \t<date>2026-11-15T14:30:00Z</date>
    \t<key>Icon</key>
    \t<data>
    \tiVBORw0K
    \tGgo=
    \t</data>
    \t<key>Tags</key>
    \t<array>
    \t\t<string>one</string>
    \t\t<dict>
    \t\t\t<key>deep</key>
    \t\t\t<array/>
    \t\t</dict>
    \t\t<integer>-0012</integer>
    \t\t<integer>0x1F</integer>
    \t\t<integer>12345678901234567890</integer>
    \t</array>
    \t<key>Empty</key>
    \t<dict/>
    \t<key>Text</key>
    \t<string>two
    lines <![CDATA[<raw> & more]]></string>
    </dict>
    </plist>
    """
    let json = toJSON(list)
    print("     " + json.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(json.text == """
    {
      "Zeta": "Dotbelt & Co <3 café \u{1F600}",
      "alpha": 42,
      "Price": 3.50,
      "Whole": 7.0,
      "Hidden": true,
      "Shown": false,
      "Made": "2026-11-15T14:30:00Z",
      "Icon": "iVBORw0KGgo=",
      "Tags": [
        "one",
        {
          "deep": []
        },
        -12,
        31,
        12345678901234567890
      ],
      "Empty": {},
      "Text": "two\\nlines <raw> & more"
    }
    """ && !json.failed, "Plist to JSON keeps the keys in the order written and every kind of value: text, numbers as written, true and false, lists and maps")
    check(json.status == "1 DATE · 1 DATA NOW TEXT", "the display says that a date and a piece of data became text")
    // The system's own reader, which puts keys in no order, must find the same values.
    let system = systemPlist(list) as? [String: Any], mine = systemJSON(json.text) as? [String: Any]
    let same = ["Zeta", "alpha", "Price", "Whole", "Hidden", "Shown", "Tags", "Empty", "Text"].allSatisfy { (system?[$0] as? NSObject) == (mine?[$0] as? NSObject) && system?[$0] != nil }
    check(same && (system?["Made"] as? Date) == ISO8601DateFormatter().date(from: mine?["Made"] as? String ?? "") && (system?["Icon"] as? Data)?.base64EncodedString() == mine?["Icon"] as? String && mine?.count == system?.count, "every value is the one the system's own property list reader finds; the date is its ISO 8601 text and the data its Base64 text")
    check(toJSON(top + "<array><date>2026-01-02T03:04:05Z</date><date>2001-01-01T00:00:00Z</date></array></plist>").status == "2 DATES NOW TEXT" && toJSON("<plist><data>AAEC</data></plist>").status == "1 DATA VALUE NOW TEXT" && toJSON("<plist><data>AAEC</data></plist>").text == "\"AAEC\"" && toJSON("<plist><array><string>a</string><integer>1</integer></array></plist>").status == "JSON · 4 LINES", "dates alone, data alone and neither are each said rightly")
    check(toJSON("<string>bare</string>").text == "\"bare\"" && toJSON("<plist version=\"1.0\"><integer>+7</integer></plist>").text == "7" && toJSON("<plist><real>1e5</real></plist>").text == "1e5" && toJSON("<plist><real>.5</real></plist>").text == "0.5" && toJSON("<plist><real>-inf</real></plist>").text == "\"-inf\"" && toJSON("<plist><string/></plist>").text == "\"\"", "a value alone, loosely written numbers, infinity and empty text are read")

    let source = #"{"name":"Ada & <Bob>","count":3,"big":12345678901234567890,"ratio":0.50,"tiny":1e-7,"on":true,"off":false,"list":[1,"two",[],{}],"nested":{"é\"q":"line\nbreak\rreturn\ttab","deep":{"x":-1}}}"#
    let made = toPlist(source)
    print("     " + made.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(made.text == top + """
    <dict>
    \t<key>name</key>
    \t<string>Ada &amp; &lt;Bob&gt;</string>
    \t<key>count</key>
    \t<integer>3</integer>
    \t<key>big</key>
    \t<integer>12345678901234567890</integer>
    \t<key>ratio</key>
    \t<real>0.50</real>
    \t<key>tiny</key>
    \t<real>1e-7</real>
    \t<key>on</key>
    \t<true/>
    \t<key>off</key>
    \t<false/>
    \t<key>list</key>
    \t<array>
    \t\t<integer>1</integer>
    \t\t<string>two</string>
    \t\t<array/>
    \t\t<dict/>
    \t</array>
    \t<key>nested</key>
    \t<dict>
    \t\t<key>é"q</key>
    \t\t<string>line
    break&#13;return\ttab</string>
    \t\t<key>deep</key>
    \t\t<dict>
    \t\t\t<key>x</key>
    \t\t\t<integer>-1</integer>
    \t\t</dict>
    \t</dict>
    </dict>
    </plist>
    """ && made.status == "PLIST · 38 LINES", "JSON to Plist writes Apple's header and layout, with the keys in the order given")
    var format = PropertyListSerialization.PropertyListFormat.binary
    let read = (try? PropertyListSerialization.propertyList(from: Data(made.text.utf8), options: [], format: &format)) as? [String: Any]
    let nested = read?["nested"] as? [String: Any]
    check(format == .xml && kind(read?["count"]) == "integer" && kind(read?["big"]) == "integer" && kind(read?["ratio"]) == "real" && kind(read?["tiny"]) == "real" && kind(read?["on"]) == "boolean" && kind(read?["off"]) == "boolean" && kind(read?["name"]) == "string" && kind(read?["list"]) == "array" && kind(read?["nested"]) == "dict", "the system reads it as an XML property list with each value of the right kind: integer, real, true or false, string, array, dict")
    check((read as NSObject?) == systemJSON(source) && (read?["big"] as? NSNumber)?.uint64Value == 12345678901234567890 && nested?["é\"q"] as? String == "line\nbreak\rreturn\ttab" && read?["on"] as? Bool == true, "and with the same values as the JSON, a carriage return and a number of 20 digits included")
    check(toPlist("\"just text\"").text == top + "<string>just text</string>\n</plist>" && toPlist("[]").text == top + "<array/>\n</plist>" && toPlist("123456789012345678901").text.contains("<real>123456789012345678901</real>") && toPlist("-0").text.contains("<integer>-0</integer>"), "a value alone is a property list too, and a whole number too large for 64 bits is written as a real")
    let back = toJSON(made.text)
    check(systemJSON(back.text) == systemJSON(source) && back.status == "JSON · 21 LINES" && back.text.contains("\"ratio\": 0.50,\n") && back.text.contains("\"tiny\": 1e-7,\n") && back.text.hasPrefix("{\n  \"name\": \"Ada & <Bob>\",\n  \"count\": 3,"), "JSON turned to a property list and back is the same JSON, with numbers as they were written")
    let again = toPlist(toJSON(toPlist(toJSON(list).text).text).text)
    check(again.text == toPlist(toJSON(list).text).text && !again.failed, "and a property list turned to JSON and back twice settles to the same property list")

    // JSON made by chance, with awkward text in it, must come back from a property list unchanged.
    var dice = Dice(state: 2026), wrong: [String] = [], kinds = 0
    let words = ["a", "B", " ", "é", "\u{1F600}", "<", ">", "&", "&amp;", "\"", "'", "\n", "\r\n", "\t", "]]>", "<!--", "\\", "0", "true", "中", "e\u{301}", "\u{2028}", "</string>"]
    for _ in 0..<400 {
        let chance = chanceJSON(&dice, nothing: false, words: words)
        let plist = toPlist(chance)
        let returned = toJSON(plist.text)
        if plist.failed || returned.failed || systemPlist(plist.text) != systemJSON(chance) || systemJSON(returned.text) != systemJSON(chance) { wrong.append(chance) }
        if chance.hasPrefix("{") || chance.hasPrefix("[") { kinds += 1 }
    }
    if !wrong.isEmpty { print("     wrong: \(wrong.prefix(3))") }
    check(wrong.isEmpty && kinds > 100, "400 pieces of JSON made by chance go to a property list that the system reads as the same values, and come back as the same JSON")

    let mistakes: [(String, String, Int)] = [
        ("<plist>\n<dict>\n<key>a</key>\n<string>x</dict>\n</plist>", "<string>, opened on line 4, is closed by </dict>", 4),
        ("<plist>\n<dict>\n<key>a</key>\n</dict></plist>", "The key \"a\" has no value after it", 4),
        ("<plist>\n<dict>\n<string>x</string></dict></plist>", "A value in a <dict> needs a <key> before it", 3),
        ("<plist>\n<dict><key>a</key>\n<key>b</key><true/></dict></plist>", "The key \"a\" has no value after it", 3),
        ("<plist>\n\n<foo/></plist>", "<foo> is not something a property list has", 3),
        ("<plist><integer>1</integer>\n<integer>2</integer></plist>", "A property list holds one value at the top, and this is a second", 2),
        ("<plist><array>\n<integer>12.5</integer></array></plist>", "<integer> holds \"12.5\", which is not a whole number", 2),
        ("<plist><real>fast</real></plist>", "<real> holds \"fast\", which is not a number", 1),
        ("<plist><array>\n\n<data>not base64!</data></array></plist>", "<data> holds something that is not Base64", 3),
        ("<plist><string>a <b>bold</b></string></plist>", "<string> holds text only, but <b> is inside it", 1),
        ("<plist><array>loose</array></plist>", "There is loose text here, outside any value", 1),
        ("<plist><dict>\n<key>a</key><string>x</string>\n", "The property list ends before every tag is closed", 2),
        ("<plist>\n<string>a & b</string></plist>", "A & here does not start a code such as &amp; or &lt;. To write a real &, use &amp;", 2),
        ("<plist>\n<string>a < b</string></plist>", "A < here does not start a tag. To write a real <, use &lt;", 2),
        ("<plist><string>a</string></plist>\n\n<more/>", "Something follows the end of the property list", 3),
    ]
    for (text, words, line) in mistakes {
        let bad = toJSON(text)
        if bad.text != "Line \(line): \(words)." { print("     gave: \(bad.text)") }
        check(bad.failed && bad.text == "Line \(line): \(words)." && bad.status == "MISTAKE AT LINE \(line)", "a property list that is wrong is a plain failure that names the line: \(words.prefix(44))")
    }
    check(toJSON("hello").failed && toJSON("hello").text.hasPrefix("Line 1: This is not XML.") && toJSON("<plist></plist>").text == "There is no value in this property list." && toJSON("<plist></plist>").status == "NOT A PLIST" && toJSON("bplist00\u{FFFD}").text.hasPrefix("This is a binary property list"), "text that is no property list, an empty one and a binary one are plain failures")
    let nothing = toPlist("{\"a\": 1, \"gone\": null}"), item = toPlist("{\"list\": [1, null]}")
    check(nothing.failed && nothing.status == "CANNOT BE A PLIST" && nothing.text == "The value of \"gone\" is null, which a property list cannot hold. Take it out, or put a value in its place." && item.text.hasPrefix("Item 2 of the value of \"list\" is null"), "null, which a property list cannot hold, is refused and the place named")
    check(toPlist("{\"a\": 1, \"a\": 2}").text == "The key \"a\" is used twice in the same object, which a property list cannot hold." && toPlist("{\"a\": \"x\\u0001\"}").failed && toPlist("{\"a\": \"x\\u0001\"}").text.contains("number 1"), "so are a key used twice and a character XML cannot carry")
    let cut = toPlist("{\"a\": [1,\n  2,\n")
    check(cut.failed && cut.status == "MISTAKE AT LINE 3" && cut.text == "Line 3, column 1: The JSON ends too soon.", "JSON with a mistake names its line and column")
    check(toJSON("{\"a\": 1}").status == "THIS IS JSON" && toJSON("[1]").failed && toPlist(list).status == "NOT JSON" && toPlist(list).text.contains("Choose To JSON"), "JSON given where a property list is wanted, or the other way round, is said plainly")
    check(toJSON("").text.isEmpty && toPlist(" \n ").status.isEmpty && !toJSON("").failed, "nothing in gives nothing out")

    let rows = (0..<12_000).map { "\t<dict>\n\t\t<key>id</key>\n\t\t<integer>\($0)</integer>\n\t\t<key>name</key>\n\t\t<string>Item &amp; number \($0)</string>\n\t\t<key>price</key>\n\t\t<real>\($0).25</real>\n\t</dict>" }
    let long = top + "<array>\n" + rows.joined(separator: "\n") + "\n</array>\n</plist>"
    var big = TextResult(), returned = TextResult()
    let took = seconds { big = toJSON(long) }
    let tookBack = seconds { returned = toPlist(big.text) }
    print("     \(Bytes.text(Int64(long.utf8.count))) of property list to JSON in \(String(format: "%.2f", took)) s, and \(Bytes.text(Int64(big.text.utf8.count))) of JSON back in \(String(format: "%.2f", tookBack)) s")
    check(big.status == "JSON · 60002 LINES" && returned.text == long && took < 4 && tookBack < 4, "a megabyte of property list goes to JSON and back unchanged, in good time")
}

/// Lists what the system's XML reader meets in a text: tags with their attributes, text, comments
/// and instructions. Runs of text that are only spaces are left out, which is all that tidying or
/// shrinking may change.
private final class XMLEvents: NSObject, XMLParserDelegate {
    private var events: [String] = [], text = ""

    static func of(_ xml: String) -> [String]? {
        let parser = XMLParser(data: Data(xml.utf8))
        let reader = XMLEvents()
        parser.delegate = reader
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse() else { return nil }
        reader.flush()
        return reader.events
    }

    private func flush() {
        if text.contains(where: { !$0.isWhitespace }) { events.append("text " + text) }
        text = ""
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        flush()
        events.append("<\(name) " + attributes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.debugDescription)" }.joined(separator: " ") + ">")
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        flush()
        events.append("</\(name)>")
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

    func parser(_ parser: XMLParser, foundComment comment: String) {
        flush()
        events.append("comment " + comment)
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        flush()
        events.append("instruction \(target) \(data ?? "")")
    }
}

/// XML made by chance: tags inside tags, attributes, text, comments and CDATA, with spaces and line
/// breaks scattered between the tags.
private func chanceXML(_ dice: inout Dice, depth: Int = 0) -> String {
    let names = ["a", "b", "item", "n-row", "été", "x-1", "_y"], words = ["one", "two &amp; three", "&lt;4", "é \u{1F600}", " spaced ", "a\nb"]
    func gap(_ dice: inout Dice) -> String { ["", "", " ", "\n", "\n    ", "\t", " \r\n "][dice.roll(7)] }
    let name = names[dice.roll(names.count)]
    var tag = "<" + name
    for index in 0..<dice.roll(3) { tag += gap(&dice) + " k\(index)" + ["=\"v &quot;q&quot;\"", " = 'it''s'", "=\"\""][dice.roll(3)].replacingOccurrences(of: "''", with: "\"") }
    switch dice.roll(depth > 4 ? 3 : 7) {
    case 0: return tag + gap(&dice) + "/>"
    case 1: return tag + ">" + words[dice.roll(words.count)] + "</" + name + gap(&dice) + ">"
    case 2: return tag + ">" + ["", " ", "<![CDATA[ <raw> & ]]>"][dice.roll(3)] + "</" + name + ">"
    case 3:
        // Text and tags mixed.
        var inside = ""
        for _ in 0..<(1 + dice.roll(3)) { inside += words[dice.roll(words.count)] + gap(&dice) + chanceXML(&dice, depth: depth + 1) + gap(&dice) }
        return tag + ">" + inside + "</" + name + ">"
    default:
        // Tags only, with spaces between them.
        var inside = gap(&dice)
        for _ in 0..<(1 + dice.roll(4)) {
            inside += (dice.roll(6) == 0 ? "<!-- note \(dice.roll(9)) -->" : dice.roll(9) == 0 ? "<?do this?>" : chanceXML(&dice, depth: depth + 1)) + gap(&dice)
        }
        return tag + ">" + inside + "</" + name + ">"
    }
}

private func checkXMLFormatter() {
    let tool = XMLFormatter()
    func tidy(_ text: String, _ changes: [String: String] = [:]) -> TextResult { run(tool, ["text": text], changes) }
    func shrink(_ text: String) -> TextResult { run(tool, ["text": text], ["do": "shrink"]) }

    let note = """
    <?xml version="1.0" encoding="UTF-8"?>
    <?xml-stylesheet type="text/xsl" href="style.xsl"?>
    <!DOCTYPE note [ <!ENTITY writer "Ada > Bob"> ]>
    <!-- a note -->
    <n:note xmlns:n="http://example.com/n"   id = '7'
       lang="en"><n:to>Tove &amp; &writer; &#233;</n:to><from>
          Jani
       </from>
    <body>Mixed <b>bold</b> and <i>italic</i> text,
       kept as it is.</body><empty/><blank></blank><spaces>   </spaces>
      <data><![CDATA[<raw> & ]]></data><list><item n="1"/><item n="2" >two</item>
      <!-- inside,
           on two lines -->
      <?target do it?></list><pre xml:space="preserve"> <a/>
       <b/> </pre>
    </n:note>
    <!-- after -->

    """
    let neat = tidy(note)
    print("     " + neat.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(neat.text == """
    <?xml version="1.0" encoding="UTF-8"?>
    <?xml-stylesheet type="text/xsl" href="style.xsl"?>
    <!DOCTYPE note [ <!ENTITY writer "Ada > Bob"> ]>
    <!-- a note -->
    <n:note xmlns:n="http://example.com/n" id='7' lang="en">
      <n:to>Tove &amp; &writer; &#233;</n:to>
      <from>
          Jani
       </from>
      <body>Mixed <b>bold</b> and <i>italic</i> text,
       kept as it is.</body>
      <empty/>
      <blank></blank>
      <spaces>   </spaces>
      <data><![CDATA[<raw> & ]]></data>
      <list>
        <item n="1"/>
        <item n="2">two</item>
        <!-- inside,
           on two lines -->
        <?target do it?>
      </list>
      <pre xml:space="preserve"> <a/>
       <b/> </pre>
    </n:note>
    <!-- after -->
    """ && neat.status == "VALID · 26 LINES" && !neat.failed, "XML Formatter puts each tag on a line of its own, indented by two, and leaves text exactly as it was")
    let kept = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<?xml-stylesheet type=\"text/xsl\" href=\"style.xsl\"?>", "<!DOCTYPE note [ <!ENTITY writer \"Ada > Bob\"> ]>", "<!-- a note -->", "xmlns:n=\"http://example.com/n\" id='7' lang=\"en\"", "Tove &amp; &writer; &#233;", "<![CDATA[<raw> & ]]>", "<?target do it?>", "<spaces>   </spaces>", "<blank></blank>", "<empty/>"]
    let small = shrink(note)
    check(kept.allSatisfy { neat.text.contains($0) && small.text.contains($0) }, "the declaration, DOCTYPE, comments, CDATA, instructions, namespaces, the order and quotes of attributes and entities as written all survive, tidied or shrunk")
    check(small.text == "<?xml version=\"1.0\" encoding=\"UTF-8\"?><?xml-stylesheet type=\"text/xsl\" href=\"style.xsl\"?><!DOCTYPE note [ <!ENTITY writer \"Ada > Bob\"> ]><!-- a note --><n:note xmlns:n=\"http://example.com/n\" id='7' lang=\"en\"><n:to>Tove &amp; &writer; &#233;</n:to><from>\n      Jani\n   </from><body>Mixed <b>bold</b> and <i>italic</i> text,\n   kept as it is.</body><empty/><blank></blank><spaces>   </spaces><data><![CDATA[<raw> & ]]></data><list><item n=\"1\"/><item n=\"2\">two</item><!-- inside,\n       on two lines --><?target do it?></list><pre xml:space=\"preserve\"> <a/>\n   <b/> </pre></n:note><!-- after -->" && small.status == "VALID · 6 LINES", "shrinking takes out only the spaces and line breaks between tags")
    let events = XMLEvents.of(note)
    check(events != nil && (events?.count ?? 0) > 30 && XMLEvents.of(neat.text) == events && XMLEvents.of(small.text) == events, "the system's XML reader finds the same tags, attributes, text and comments in all three")
    check(tidy(neat.text).text == neat.text && shrink(small.text).text == small.text && shrink(neat.text).text == small.text && tidy(small.text).text == neat.text, "tidying twice or shrinking twice changes nothing more, and each undoes the other")
    check(tidy("<a><b><c/></b></a>", ["indent": "4"]).text == "<a>\n    <b>\n        <c/>\n    </b>\n</a>" && tidy("<a><b><c/></b></a>", ["indent": "tab"]).text == "<a>\n\t<b>\n\t\t<c/>\n\t</b>\n</a>", "the indent can be four spaces or a tab")
    check(tidy("<p>one <b>two</b>\n three</p>").text == "<p>one <b>two</b>\n three</p>" && tidy("<a>\n  <p> lead</p>\n\n  <q>x</q> tail\n</a>").text == "<a>\n  <p> lead</p>\n\n  <q>x</q> tail\n</a>" && tidy("<a> <b> <c>t</c> </b> </a>").text == "<a>\n  <b>\n    <c>t</c>\n  </b>\n</a>", "an element with text of its own among its tags is not touched, while spaces between tags alone are re-made")
    check(tidy("\u{FEFF}<a\r\n  x=\"1\">\r\n<b/>\r\n</a>\r\n").text == "<a x=\"1\">\n  <b/>\n</a>" && tidy("  \n<?xml version=\"1.0\"?><a/>").text == "<?xml version=\"1.0\"?>\n<a/>" && tidy("<été ñ=\"ü\">ça \u{1F600}</été>").text == "<été ñ=\"ü\">ça \u{1F600}</été>", "a byte order mark, Windows line breaks, a blank first line and accents in names are handled")
    check(tidy("<!DOCTYPE a [<!ENTITY nbsp \"&#160;\">]><a>&nbsp;</a>").text == "<!DOCTYPE a [<!ENTITY nbsp \"&#160;\">]>\n<a>&nbsp;</a>" && tidy("<a t=\"x ]]> y &gt; z\"/>").status == "VALID · 1 LINE", "an entity that the DOCTYPE defines is let through")

    let mistakes: [(String, String, Int, Int)] = [
        ("<a>\n  <b>text</c>\n</a>", "</c> does not match <b>, which was opened on line 2", 2, 10),
        ("<a><b></a>", "</a> does not match <b>, which was opened on line 1", 1, 7),
        ("<a>\n<b>", "<b> is never closed", 2, 1),
        ("<a></a><b/>", "There can only be one outermost element, and a second starts here", 1, 8),
        ("hello", "Text cannot stand outside the outermost element", 1, 1),
        ("<a/> tail", "Nothing but comments may follow the end of the outermost element", 1, 6),
        ("</a>", "</a> closes a tag that was never opened", 1, 1),
        ("<a x=1/>", "The value of x must be in quotes", 1, 6),
        ("<a x=\"1\" x=\"2\"/>", "The attribute x is given twice in the same tag", 1, 10),
        ("<a x=\"1\"y=\"2\"/>", "A space is needed before this attribute", 1, 9),
        ("<a b>", "An = and a value in quotes are expected after the attribute b", 1, 5),
        ("<a\n  x=\"1\"\n  y=\"never />", "The value of y is never closed with a quote", 3, 5),
        ("<a x=\"<\"/>", "A < cannot be inside an attribute's value. Write &lt; instead", 1, 7),
        ("<a>fish & chips</a>", "A & here does not start an entity such as &amp;. To write a real &, use &amp;", 1, 9),
        ("<a>&nbsp;</a>", "&nbsp; is not an entity XML knows by itself. It knows &lt; &gt; &amp; &apos; and &quot;", 1, 4),
        ("<a>&#xZZ;</a>", "A & here does not start a code such as &#38; or &amp;. To write a real &, use &amp;", 1, 4),
        ("<a>1 < 2</a>", "A < here does not start a tag. To write a real <, use &lt;", 1, 6),
        ("<1a/>", "A < here does not start a tag. To write a real <, use &lt;", 1, 1),
        ("<a><!-- x -- y --></a>", "Two hyphens in a row cannot be inside a comment", 1, 11),
        ("<a><!-- never", "This comment is never closed with -->", 1, 4),
        ("<a>\n<![CDATA[ x </a>", "This CDATA is never closed with ]]>", 2, 1),
        ("<a>]]></a>", "]]> cannot stand in text. Write ]]&gt; instead", 1, 4),
        (" \n<a/>\n<?xml version=\"1.0\"?>", "<?xml ... ?> can only be at the very start", 3, 1),
        ("<a><b/></a><!DOCTYPE a>", "<!DOCTYPE can only come once, before the outermost element", 1, 12),
        ("<!-- only -->", "There is no element here. XML needs one outermost element", 1, 14),
        ("<a>\u{1}</a>", "This character cannot be in XML", 1, 4),
        ("<a>\u{1F600}é & b</a>", "A & here does not start an entity such as &amp;. To write a real &, use &amp;", 1, 7),
        ("<a><![X[ ]]></a>", "After <! only a comment, CDATA or DOCTYPE can come", 1, 4),
    ]
    for (text, words, line, column) in mistakes {
        let bad = tidy(text), wanted = "Line \(line), column \(column): \(words)."
        if bad.text != wanted { print("     \(text.debugDescription) gave: \(bad.text)") }
        check(bad.failed && bad.text == wanted && bad.status == "MISTAKE AT LINE \(line)" && shrink(text).text == wanted, "XML that is wrong is a plain failure with its line and column: \(words.prefix(50))")
    }
    check(mistakes.allSatisfy { XMLEvents.of($0.0) == nil }, "the system's XML reader refuses every one of those too")
    check(tidy("").text.isEmpty && shrink(" \n ").status.isEmpty && !tidy("").failed, "nothing in gives nothing out")

    // XML made by chance must mean the same after tidying and after shrinking.
    var dice = Dice(state: 31), wrong: [String] = [], changed = 0
    for _ in 0..<400 {
        let xml = chanceXML(&dice)
        guard let events = XMLEvents.of(xml) else {
            wrong.append("not XML: " + xml)
            continue
        }
        let neat = tidy(xml), small = shrink(xml)
        if neat.failed || small.failed || XMLEvents.of(neat.text) != events || XMLEvents.of(small.text) != events || tidy(neat.text).text != neat.text || tidy(small.text).text != neat.text || small.text.count > xml.count {
            wrong.append(xml)
        }
        if neat.text != xml { changed += 1 }
    }
    if !wrong.isEmpty { print("     wrong: \(wrong.prefix(2))") }
    check(wrong.isEmpty && changed > 200, "400 pieces of XML made by chance read the same to the system's XML reader after tidying and after shrinking")

    let deep = String(repeating: "<a>", count: 20_000) + String(repeating: "</a>", count: 20_000)
    var nested = TextResult()
    let tookDeep = seconds { nested = shrink(deep) }
    check(nested.text == deep && tookDeep < 3 && tidy(String(repeating: "<a>", count: 300) + "<b/>" + String(repeating: "</a>", count: 300)).status == "VALID · 601 LINES", "tags 20,000 deep are no trouble")
    let rows = (0..<12_000).map { "<row id=\"\($0)\"><name>Item &amp; number \($0)</name><price cur='EUR'>\($0).50</price><tags><t/><t/></tags></row>" }
    let long = "<?xml version=\"1.0\"?>\n<table>" + rows.joined() + "</table>"
    var big = TextResult(), back = TextResult()
    let took = seconds { big = tidy(long) }
    let tookBack = seconds { back = shrink(big.text) }
    print("     \(Bytes.text(Int64(long.utf8.count))) of XML tidied into \(Bytes.text(Int64(big.text.utf8.count))) in \(String(format: "%.2f", took)) s, and shrunk again in \(String(format: "%.2f", tookBack)) s")
    check(big.status == "VALID · 96003 LINES" && back.text == long.replacingOccurrences(of: "?>\n<table>", with: "?><table>") && big.text.contains("\n  <row id=\"11999\">\n    <name>Item &amp; number 11999</name>\n    <price cur='EUR'>11999.50</price>\n    <tags>\n      <t/>\n      <t/>\n    </tags>\n  </row>\n</table>") && took < 3 && tookBack < 3, "a megabyte of XML is tidied and shrunk again in good time")
}

/// The moment a clock in a time zone shows a date and time written as "2026-03-28 12:00".
private func moment(_ written: String, _ zone: TimeZone) -> Date {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.dateFormat = written.count > 16 ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
    return formatter.date(from: written) ?? Date(timeIntervalSince1970: 0)
}

private func checkCronExplainer() {
    let tool = CronExplainer()
    let paris = TimeZone(identifier: "Europe/Paris")!, york = TimeZone(identifier: "America/New_York")!, utc = TimeZone(identifier: "UTC")!
    let usual = moment("2026-11-15 13:00", paris)
    func explain(_ line: String, now: Date = usual, zone: TimeZone = paris) -> TextResult {
        tool.run(["line": line], Settings(for: tool.options), now: now, zone: zone)
    }
    func meaning(_ line: String) -> String { explain(line).text.components(separatedBy: "\n").first ?? "" }
    /// The runs listed, without the heading.
    func runs(_ line: String, _ now: String, _ zone: TimeZone = paris) -> [String] {
        Array(explain(line, now: moment(now, zone), zone: zone).text.components(separatedBy: "\n").dropFirst(3))
    }

    let office = explain("*/15 9-17 * * 1-5")
    print("     " + office.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(office.text == """
    Every 15 minutes, from 9:00 to 17:59, Monday to Friday

    Next runs, by the clock in Europe/Paris
    Mon 16 Nov 2026  09:00  UTC+1
    Mon 16 Nov 2026  09:15  UTC+1
    Mon 16 Nov 2026  09:30  UTC+1
    Mon 16 Nov 2026  09:45  UTC+1
    Mon 16 Nov 2026  10:00  UTC+1
    """ && office.status == "NEXT RUN IN 20 HOURS" && !office.failed, "Cron Explainer says what */15 9-17 * * 1-5 means in plain words, and lists the next five runs from a Sunday afternoon")
    check(marked(office, .quiet) == ["Next runs, by the clock in Europe/Paris"], "the heading of the list is marked quiet")
    let meanings: [(String, String)] = [
        ("* * * * *", "Every minute"), ("*/5 * * * *", "Every 5 minutes"), ("0 * * * *", "Every hour, on the hour"),
        ("30 * * * *", "Every hour, at 30 minutes past the hour"), ("0 0 * * *", "At 0:00, every day"), ("5 4 * * sun", "At 4:05, on Sundays"),
        ("0 22 * * 1-5", "At 22:00, Monday to Friday"), ("0 9,12,17 * * *", "At 9:00, 12:00 and 17:00, every day"),
        ("0 */2 * * *", "Every 2 hours, starting at 0:00"), ("0,30 9 * * *", "At 9:00 and 9:30, every day"),
        ("*/7 * * * *", "Every 7 minutes, starting on the hour"), ("5-59/10 * * * *", "Every 10 minutes, starting at 5 minutes past the hour"),
        ("10-20 3 * * *", "Every minute from 3:10 to 3:20"), ("15 9-11,14-17 * * MON-FRI", "Every hour from 9:15 to 11:15 and from 14:15 to 17:15, Monday to Friday"),
        ("0 0 1 1 *", "At 0:00, on 1 January"), ("0 0 1,15 * *", "At 0:00, on the 1st and 15th of the month"),
        ("0 8 1-7 * *", "At 8:00, from the 1st to the 7th of the month"), ("0 0 * * 6,0", "At 0:00, on Saturdays and Sundays"),
        ("0 0 * * 5-7", "At 0:00, Friday to Sunday"), ("0 12 1 */3 *", "At 12:00, on the 1st of the month, in January, April, July and October"),
        ("*/15 */6 * JUN-AUG *", "Every 15 minutes, in the hours that start at 0:00, 6:00, 12:00 and 18:00, from June to August"),
        ("45 23 * 12 0", "At 23:45, on Sundays, in December"), ("0 0 22 * *", "At 0:00, on the 22nd of the month"),
        ("0 0 13 * 5", "At 0:00, on the 13th of the month, and also on Fridays"),
        ("0 0 */2 * 1", "At 0:00, on every 2nd day of the month, from the 1st, but only on Mondays"),
        ("0 0 1-31 * 0-6", "At 0:00, every day"), ("@reboot", "Once, each time the computer starts"),
    ]
    let unclear = meanings.filter { meaning($0.0) != $0.1 }
    for (line, _) in unclear { print("     \(line) gave: \(meaning(line))") }
    check(unclear.isEmpty, "\(meanings.count) cron lines are each put into the words expected: steps, lists, ranges, single times, days and months")
    let same = [("@yearly", "0 0 1 1 *"), ("@annually", "0 0 1 1 *"), ("@monthly", "0 0 1 * *"), ("@weekly", "0 0 * * 0"), ("@daily", "0 0 * * *"), ("@midnight", "0 0 * * *"), ("@hourly", "0 * * * *"), ("0 0 * JAN-MAR MON", "0 0 * 1-3 1"), ("0 0 * feb Sun", "0 0 * 2 7"), ("0 0 * * SAT,SUN", "0 0 * * 6,0"), ("0\t0   1 * *", "0 0 1 * *"), ("0 0 ? * 1", "0 0 * * 1")]
    check(same.allSatisfy { explain($0.0).text == explain($0.1).text && !explain($0.0).failed }, "@daily and its kin, names such as JAN and MON in any capitals, 7 for Sunday and ? for * all read as the plain line they stand for")
    check(explain("*/15 9-17 * * 1-5 /usr/bin/backup --all").text == office.text && explain("0 0 * * * root nightly").text == explain("0 0 * * *").text, "a command after the five fields is passed over")

    check(runs("0 0 31 * *", "2026-11-15 13:00") == ["Thu 31 Dec 2026  00:00  UTC+1", "Sun 31 Jan 2027  00:00  UTC+1", "Wed 31 Mar 2027  00:00  UTC+2", "Mon 31 May 2027  00:00  UTC+2", "Sat 31 Jul 2027  00:00  UTC+2"], "the 31st skips the months that have none")
    check(runs("0 0 30 * *", "2027-01-15 13:00") == ["Sat 30 Jan 2027  00:00  UTC+1", "Tue 30 Mar 2027  00:00  UTC+2", "Fri 30 Apr 2027  00:00  UTC+2", "Sun 30 May 2027  00:00  UTC+2", "Wed 30 Jun 2027  00:00  UTC+2"] && runs("59 23 28-31 2 *", "2027-01-15 13:00").prefix(3) == ["Sun 28 Feb 2027  23:59  UTC+1", "Mon 28 Feb 2028  23:59  UTC+1", "Tue 29 Feb 2028  23:59  UTC+1"], "the 30th skips February, and the end of February is the 28th or the 29th")
    check(runs("0 0 29 2 *", "2026-11-15 13:00") == ["Tue 29 Feb 2028  00:00  UTC+1", "Sun 29 Feb 2032  00:00  UTC+1", "Fri 29 Feb 2036  00:00  UTC+1", "Wed 29 Feb 2040  00:00  UTC+1", "Mon 29 Feb 2044  00:00  UTC+1"] && explain("0 0 29 2 *").status == "NEXT RUN IN 1 YEAR", "the 29th of February runs in leap years only")
    check(runs("0 0 29 2 *", "2095-06-01 12:00", utc) == ["Wed 29 Feb 2096  00:00  UTC", "Fri 29 Feb 2104  00:00  UTC", "Wed 29 Feb 2108  00:00  UTC", "Mon 29 Feb 2112  00:00  UTC", "Sat 29 Feb 2116  00:00  UTC"], "and knows that 2100 is not a leap year")
    let never = explain("0 0 31 2 *")
    check(never.text == "At 0:00, on 31 February\n\nIt never runs: no such date exists." && never.status == "NEVER RUNS" && !never.failed && explain("0 0 31 4,6,9,11 *").status == "NEVER RUNS", "a date that does not exist is said never to run")
    check(runs("0 0 13 * 5", "2026-11-15 13:00") == ["Fri 20 Nov 2026  00:00  UTC+1", "Fri 27 Nov 2026  00:00  UTC+1", "Fri 04 Dec 2026  00:00  UTC+1", "Fri 11 Dec 2026  00:00  UTC+1", "Sun 13 Dec 2026  00:00  UTC+1"], "with a day of the month and a day of the week both set, either one will do: Fridays, and the 13th")
    check(runs("0 0 */2 * 1", "2026-11-15 13:00") == ["Mon 23 Nov 2026  00:00  UTC+1", "Mon 07 Dec 2026  00:00  UTC+1", "Mon 21 Dec 2026  00:00  UTC+1", "Mon 11 Jan 2027  00:00  UTC+1", "Mon 25 Jan 2027  00:00  UTC+1"], "but a day field that starts with a star must agree as well, as cron has it: odd days that are Mondays")
    check(runs("30 13 * * *", "2026-11-15 13:29:59").first == "Sun 15 Nov 2026  13:30  UTC+1" && runs("30 13 * * *", "2026-11-15 13:30").first == "Mon 16 Nov 2026  13:30  UTC+1" && explain("30 13 * * *", now: moment("2026-11-15 13:29:59", paris)).status == "NEXT RUN IN 1 SECOND", "a run at this very minute is not next; one a second away is")
    check(runs("0 9 * * *", "2026-11-15 13:00", york) == ["Mon 16 Nov 2026  09:00  UTC-5", "Tue 17 Nov 2026  09:00  UTC-5", "Wed 18 Nov 2026  09:00  UTC-5", "Thu 19 Nov 2026  09:00  UTC-5", "Fri 20 Nov 2026  09:00  UTC-5"] && explain("0 9 * * *", zone: york).text.contains("by the clock in America/New_York\nSun 15 Nov 2026  09:00  UTC-5"), "the runs follow the clock and the time zone that are given")

    // The days the clocks change in Paris: forward on 29 March 2026, back on 25 October.
    check(runs("30 2 * * *", "2026-03-28 12:00").prefix(3) == ["Sun 29 Mar 2026  03:00  UTC+2", "Mon 30 Mar 2026  02:30  UTC+2", "Tue 31 Mar 2026  02:30  UTC+2"], "a job set for 2:30 on the night that hour is skipped runs as the clocks jump to 3:00")
    check(runs("0 2,3 * * *", "2026-03-28 12:00").prefix(3) == ["Sun 29 Mar 2026  03:00  UTC+2", "Mon 30 Mar 2026  02:00  UTC+2", "Mon 30 Mar 2026  03:00  UTC+2"], "and runs once then, not twice, when it is also set for 3:00")
    check(runs("*/30 * * * *", "2026-03-29 01:20") == ["Sun 29 Mar 2026  01:30  UTC+1", "Sun 29 Mar 2026  03:00  UTC+2", "Sun 29 Mar 2026  03:30  UTC+2", "Sun 29 Mar 2026  04:00  UTC+2", "Sun 29 Mar 2026  04:30  UTC+2"], "a job for every half hour simply has no 2:00 or 2:30 that night")
    check(runs("30 2 * * *", "2026-10-24 12:00").prefix(3) == ["Sun 25 Oct 2026  02:30  UTC+2", "Mon 26 Oct 2026  02:30  UTC+1", "Tue 27 Oct 2026  02:30  UTC+1"], "a job set for 2:30 on the night that hour comes twice runs the first time only")
    check(runs("*/30 * * * *", "2026-10-25 01:40") == ["Sun 25 Oct 2026  02:00  UTC+2", "Sun 25 Oct 2026  02:30  UTC+2", "Sun 25 Oct 2026  02:00  UTC+1", "Sun 25 Oct 2026  02:30  UTC+1", "Sun 25 Oct 2026  03:00  UTC+1"] && runs("0 * * * *", "2026-10-25 01:40").prefix(3) == ["Sun 25 Oct 2026  02:00  UTC+2", "Sun 25 Oct 2026  02:00  UTC+1", "Sun 25 Oct 2026  03:00  UTC+1"], "while a job with a star for the minute or the hour runs in both of the repeated hours")
    check(runs("30 2 * * *", "2026-03-07 12:00", york).prefix(2) == ["Sun 08 Mar 2026  03:00  UTC-4", "Mon 09 Mar 2026  02:30  UTC-4"] && runs("30 1 * * *", "2026-10-31 12:00", york).prefix(2) == ["Sun 01 Nov 2026  01:30  UTC-4", "Mon 02 Nov 2026  01:30  UTC-5"], "the same holds on New York's own change days")
    let howe = TimeZone(identifier: "Australia/Lord_Howe")!
    check(runs("15 2 * * *", "2026-10-03 12:00", howe).prefix(2) == ["Sun 04 Oct 2026  02:30  UTC+11", "Mon 05 Oct 2026  02:15  UTC+11"], "and on Lord Howe Island, where the clocks move by half an hour")

    // Against counting every minute the slow way, with no shortcuts, for lines made from every kind of field.
    let minutes = ["*", "*/5", "0", "15,45", "10-20", "*/7", "3-59/11"], hours = ["*", "*/2", "9-17", "0", "6,18", "22-23"]
    let days = ["*", "1", "15", "1-7", "*/2", "31", "29-31"], months = ["*", "1", "2", "*/3", "6-8", "DEC"], weekdays = ["*", "1-5", "0", "6,7", "MON", "*/2", "5"]
    var dice = Dice(state: 5), wrong: [String] = [], counted = 0
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    let start = moment("2026-11-15 13:07:30", utc), startSeconds = Int(start.timeIntervalSince1970)
    for _ in 0..<300 {
        let line = [minutes[dice.roll(7)], hours[dice.roll(6)], days[dice.roll(7)], months[dice.roll(6)], weekdays[dice.roll(7)]].joined(separator: " ")
        guard let schedule = try? CronExplainer.read(line) else {
            wrong.append("not read: " + line)
            continue
        }
        var slow: [Int] = []
        let midnight = startSeconds - startSeconds % 86400
        search: for day in 0..<800 {
            let parts = calendar.dateComponents([.month, .day, .weekday], from: Date(timeIntervalSince1970: Double(midnight + day * 86400)))
            guard schedule.months[parts.month ?? 0], schedule.runs(day: parts.day ?? 0, weekday: (parts.weekday ?? 1) - 1) else { continue }
            for minute in 0..<1440 where schedule.hours[minute / 60] && schedule.minutes[minute % 60] && midnight + day * 86400 + minute * 60 > startSeconds {
                slow.append(midnight + day * 86400 + minute * 60)
                if slow.count == 5 { break search }
            }
        }
        let end = midnight + 800 * 86400
        let quick = CronExplainer.next(schedule, after: start, in: utc, count: 5).map { Int($0.timeIntervalSince1970) }.filter { $0 < end }
        if quick != slow { wrong.append(line) }
        counted += slow.count
    }
    // And through both of Paris's change days, for lines that follow the clock, a minute at a time.
    for (from, to) in [("2026-03-28 00:00", "2026-03-31 00:00"), ("2026-10-24 00:00", "2026-10-27 00:00")] {
        calendar.timeZone = paris
        let first = Int(moment(from, paris).timeIntervalSince1970), last = Int(moment(to, paris).timeIntervalSince1970)
        for _ in 0..<40 {
            let line = [["*", "*/5", "*/7", "*/20"][dice.roll(4)], hours[dice.roll(6)], days[dice.roll(5)], "*", weekdays[dice.roll(7)]].joined(separator: " ")
            guard let schedule = try? CronExplainer.read(line) else { continue }
            var slow: [Int] = []
            for time in stride(from: first + 60, to: last, by: 60) {
                let parts = calendar.dateComponents([.month, .day, .weekday, .hour, .minute], from: Date(timeIntervalSince1970: Double(time)))
                if schedule.minutes[parts.minute ?? 0], schedule.hours[parts.hour ?? 0], schedule.months[parts.month ?? 0], schedule.runs(day: parts.day ?? 0, weekday: (parts.weekday ?? 1) - 1) { slow.append(time) }
            }
            let quick = CronExplainer.next(schedule, after: Date(timeIntervalSince1970: Double(first)), in: paris, count: 5000).map { Int($0.timeIntervalSince1970) }.filter { $0 < last }
            if quick != slow { wrong.append("in Paris: " + line) }
            counted += slow.count
        }
    }
    if !wrong.isEmpty { print("     wrong: \(wrong.prefix(5))") }
    print("     \(counted) runs found the slow way and the quick way")
    check(wrong.isEmpty && counted > 10_000, "380 cron lines made by chance run at exactly the minutes found by trying every minute in turn, through both of Paris's change days too")

    let mistakes: [(String, String, String)] = [
        ("60 * * * *", "The minute field cannot be 60: minutes go from 0 to 59.", "BAD MINUTE"),
        ("0 24 * * *", "The hour field cannot be 24: hours go from 0 to 23.", "BAD HOUR"),
        ("0 0 0 * *", "The day of month field cannot be 0: days of the month go from 1 to 31.", "BAD DAY OF MONTH"),
        ("0 0 * 13 *", "The month field cannot be 13: months go from 1 to 12.", "BAD MONTH"),
        ("0 0 * * 8", "The day of week field cannot be 8: days of the week go from 0 to 7, where 0 and 7 are both Sunday.", "BAD DAY OF WEEK"),
        ("0 0 * * FUN", "The day of week field has \"FUN\" in it, which is not a number or a name such as MON.", "BAD DAY OF WEEK"),
        ("0 0 * JANUARY *", "The month field has \"JANUARY\" in it, which is not a number or a name such as FEB.", "BAD MONTH"),
        ("x * * * *", "The minute field has \"x\" in it, which is not a number.", "BAD MINUTE"),
        ("0 0 5-1 * *", "In the day of month field, the range 5-1 runs backwards.", "BAD DAY OF MONTH"),
        ("*/0 * * * *", "In the minute field, the step in \"*/0\" must be a whole number, 1 or more.", "BAD MINUTE"),
        ("0 1,,2 * * *", "The hour field has a comma with nothing beside it.", "BAD HOUR"),
        ("0 0 L * *", "The day of month field has \"L\" in it. L, W and # belong to another kind of cron and are not read here.", "BAD DAY OF MONTH"),
        ("0 0 * * 5#2", "The day of week field has \"5#2\" in it. L, W and # belong to another kind of cron and are not read here.", "BAD DAY OF WEEK"),
        ("0 0 * *", "A cron line has five fields: minute, hour, day of month, month and day of week. This has 4.", "NOT A CRON LINE"),
        ("@fortnightly", "\"@fortnightly\" is not one of cron's words. Those are @yearly, @monthly, @weekly, @daily, @hourly and @reboot.", "NOT A CRON WORD"),
    ]
    for (line, words, status) in mistakes {
        let bad = explain(line)
        if bad.text != words { print("     \(line) gave: \(bad.text)") }
        check(bad.failed && bad.text == words && bad.status == status, "the bad line \(line) is a plain failure that names the field")
    }
    let withSeconds = explain("*/30 * * * * *"), withYears = explain("0 0 12 * * ? 2027")
    check(withSeconds.failed && withSeconds.status == "SIX FIELDS" && withSeconds.text.hasPrefix("This has six fields. Lines with a field for seconds or for years are not read here") && withYears.failed && withYears.status == "SEVEN FIELDS", "a sixth field for seconds, or a seventh for years, is refused plainly")

    let table = explain("# m h dom mon dow command\nMAILTO=me@example.com\n\n*/15 9-17 * * 1-5 /usr/bin/backup --all\n0 0 * * * root nightly\n61 * * * *\n@reboot start\n0 0 31 2 * never")
    print("     " + table.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(table.text == """
    */15 9-17 * * 1-5 /usr/bin/backup --all
      Every 15 minutes, from 9:00 to 17:59, Monday to Friday
      Next: Mon 16 Nov 2026  09:00  UTC+1

    0 0 * * * root nightly
      At 0:00, every day
      Next: Mon 16 Nov 2026  00:00  UTC+1

    61 * * * *
      The minute field cannot be 61: minutes go from 0 to 59.

    @reboot start
      Once, each time the computer starts

    0 0 31 2 * never
      At 0:00, on 31 February
      It never runs: no such date exists.
    """ && table.status == "5 LINES · 1 MISTAKE" && !table.failed && marked(table, .quiet).count == 5, "a whole crontab is explained line by line, passing over its comments and settings")
    check(explain("# only a comment").failed && explain("# only a comment").status == "NOT A CRON LINE" && explain("x\ny").failed && explain("x\ny").status == "2 LINES · 2 MISTAKES", "a crontab with no job in it, or with nothing right in it, is a failure")
    check(explain("@reboot").status == "AT STARTUP" && !explain("@reboot").failed && explain("").text.isEmpty && explain(" \n ").status.isEmpty && !explain("").failed, "@reboot is explained with no times; nothing in gives nothing out")
    var slowest = TextResult()
    let took = seconds { slowest = explain((0..<300).map { "0 0 3\($0 % 2) 2 *" }.joined(separator: "\n") + "\n0 0 29 2 */7") }
    check(slowest.status == "200 LINES" && slowest.text.hasSuffix("\n\nand 101 more lines") && took < 3, "a long crontab of dates that never come is explained in good time, 200 lines of it")
}

/// Runs some work on a thread with as small a stack as the app's own working threads have, to prove
/// that deep nesting does not run it out of room there.
private func onSmallStack<T>(_ work: @escaping () -> T) -> T? {
    var result: T?
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        result = work()
        done.signal()
    }
    thread.stackSize = 512 * 1024
    thread.start()
    done.wait()
    return result
}

private func checkYAMLJSON() {
    let tool = YAMLJSON()
    func toJSON(_ text: String) -> TextResult { run(tool, ["text": text]) }
    func toYAML(_ text: String) -> TextResult { run(tool, ["text": text], ["turn": "yaml"]) }
    /// YAML read, and written as JSON on one line.
    func small(_ yaml: String) -> String {
        let read = toJSON(yaml)
        guard !read.failed else { return "FAILED: " + read.text }
        var reader = JSONReader(read.text)
        return (try? reader.document().small()) ?? "NOT JSON: " + read.text
    }

    let sample = #"""
    # A sample of most of YAML
    %YAML 1.2
    ---
    name: Dotbelt   # the app
    version: 1.20
    count: 007
    big: 12345678901234567890
    hex: 0x1F
    octal: 0o17
    float: +.5
    exp: 1e3
    neg: -12.50
    yes_no: [yes, no, on, off, y, n]
    bools: [true, True, FALSE, false]
    nulls: [null, ~, Null, ]
    empty:
    quoted: "tab\there é \U0001F600 \x41 \"q\""
    single: 'it''s # not a comment'
    url: http://example.com:8080/a?b=c#d
    time: 12:30:45
    date: 2026-11-15
    multi: this is
      one line

      after a break
    literal: |
      line one
        indented
      line three

    folded: >-
      these words
      are joined

      new paragraph
    keep: |+
      kept

    strip: |-
      no end
    list:
    - one
    - two: 2
      three: 3
    - - nested
      - list
    -   key: v
        other: w
    map in map:
      a:
        b:
          c: deep
    flow: {a: 1, b: [x, y, {z: null}], "c d": 'e', f}
    flow list: [a, b: c, [d]]
    "quoted key": 1
    ? explicit key
    : explicit value
    base: &base
      host: localhost
      port: 8080
    dev:
      <<: *base
      port: 9090
      extra: true
    all:
      <<: [*base, {zone: eu, host: other}]
    alias: *base
    anchored scalar: &txt hello
    again: *txt
    tagged: !!str 123
    tagged int: !!int "42"
    ...
    ---
    second: document
    --- just text
    --- |
      block doc
    """#
    let read = toJSON(sample)
    check(read.text == #"""
    [
      {
        "name": "Dotbelt",
        "version": 1.20,
        "count": 7,
        "big": 12345678901234567890,
        "hex": 31,
        "octal": 15,
        "float": 0.5,
        "exp": 1e3,
        "neg": -12.50,
        "yes_no": [
          "yes",
          "no",
          "on",
          "off",
          "y",
          "n"
        ],
        "bools": [
          true,
          true,
          false,
          false
        ],
        "nulls": [
          null,
          null,
          null
        ],
        "empty": null,
        "quoted": "tab\there é \#u{1F600} A \"q\"",
        "single": "it's # not a comment",
        "url": "http://example.com:8080/a?b=c#d",
        "time": "12:30:45",
        "date": "2026-11-15",
        "multi": "this is one line\nafter a break",
        "literal": "line one\n  indented\nline three\n",
        "folded": "these words are joined\nnew paragraph",
        "keep": "kept\n\n",
        "strip": "no end",
        "list": [
          "one",
          {
            "two": 2,
            "three": 3
          },
          [
            "nested",
            "list"
          ],
          {
            "key": "v",
            "other": "w"
          }
        ],
        "map in map": {
          "a": {
            "b": {
              "c": "deep"
            }
          }
        },
        "flow": {
          "a": 1,
          "b": [
            "x",
            "y",
            {
              "z": null
            }
          ],
          "c d": "e",
          "f": null
        },
        "flow list": [
          "a",
          {
            "b": "c"
          },
          [
            "d"
          ]
        ],
        "quoted key": 1,
        "explicit key": "explicit value",
        "base": {
          "host": "localhost",
          "port": 8080
        },
        "dev": {
          "host": "localhost",
          "port": 9090,
          "extra": true
        },
        "all": {
          "host": "localhost",
          "port": 8080,
          "zone": "eu"
        },
        "alias": {
          "host": "localhost",
          "port": 8080
        },
        "anchored scalar": "hello",
        "again": "hello",
        "tagged": "123",
        "tagged int": 42
      },
      {
        "second": "document"
      },
      "just text",
      "block doc\n"
    ]
    """# && read.status == "4 DOCUMENTS · 115 LINES" && !read.failed, "YAML to JSON reads maps and lists by their indent and in brackets, every kind of text, anchors with their aliases and merges, and four documents as a list")
    check(run(JSONFormatter(), ["text": read.text]).status == "VALID · 115 LINES" && systemJSON(read.text) != nil, "what it writes is valid JSON")

    let kinds: [(String, String)] = [
        ("null", "null"), ("~", "null"), ("Null", "null"), ("NULL", "null"), ("", "null"), ("true", "true"), ("True", "true"), ("TRUE", "true"),
        ("false", "false"), ("False", "false"), ("FALSE", "false"), ("yes", "\"yes\""), ("no", "\"no\""), ("on", "\"on\""), ("off", "\"off\""),
        ("y", "\"y\""), ("Yes", "\"Yes\""), ("nULL", "\"nULL\""), ("tRUE", "\"tRUE\""), ("0", "0"), ("7", "7"), ("-12", "-12"), ("+12", "12"),
        ("007", "7"), ("12345678901234567890", "12345678901234567890"), ("0o17", "15"), ("0x1F", "31"), ("0xff", "255"),
        ("0xFFFFFFFFFFFFFFFFFFFF", "1208925819614629174706175"), ("0o8", "\"0o8\""), ("0xZZ", "\"0xZZ\""), ("-0x1F", "\"-0x1F\""), ("1_000", "\"1_000\""),
        ("0b101", "\"0b101\""), ("1.5", "1.5"), ("1.50", "1.50"), ("-0.0", "-0.0"), (".5", "0.5"), ("+.5", "0.5"), ("-.5", "-0.5"), ("5.", "5.0"),
        ("1e3", "1e3"), ("1E+5", "1E+5"), ("1.5e-3", "1.5e-3"), ("00012.50", "12.50"), ("1e", "\"1e\""), (".", "\".\""), ("1.2.3", "\"1.2.3\""),
        (".inf", "\".inf\""), ("-.INF", "\"-.INF\""), (".NaN", "\".NaN\""), ("12:30", "\"12:30\""), ("2026-11-15", "\"2026-11-15\""),
        ("\"1\"", "\"1\""), ("'true'", "\"true\""), ("\"\"", "\"\""), ("!!str 123", "\"123\""), ("!!str true", "\"true\""), ("!!int \"42\"", "42"),
        ("!!float 3", "3"), ("!custom 5", "5"), ("!!binary R0lG", "\"R0lG\""),
    ]
    let misread = kinds.filter { small("v: " + $0.0) != "{\"v\":\($0.1)}" || small("- " + $0.0) != "[\($0.1)]" || small("[" + $0.0 + "]") != ($0.0.isEmpty ? "[]" : "[\($0.1)]") }
    for (yaml, _) in misread { print("     \(yaml) gave: \(small("v: " + yaml)) and \(small("[" + yaml + "]"))") }
    check(misread.isEmpty, "\(kinds.count) values are each read by the core rules of YAML 1.2, as a map's value, a list's item and in brackets: yes, no, on and off stay words, and numbers keep their digits")

    check(small("a: |\n  one\n   two\n\n  three\n\n\nb: 1") == #"{"a":"one\n two\n\nthree\n","b":1}"# && small("a: |-\n  one\n\nb: |+\n  one\n\n\nc: |+\n  last\n\n") == #"{"a":"one","b":"one\n\n\n","c":"last\n\n"}"#, "a block after | keeps its line breaks; - drops the one at the end and + keeps them all")
    check(small("a: >\n  one\n  two\n\n  three\n    four\n    five\n  six\n") == #"{"a":"one two\nthree\n  four\n  five\nsix\n"}"# && small("a: >-\n\n  one\n  two\n\n\n  three") == #"{"a":"\none two\n\nthree"}"#, "a block after > joins its lines with spaces, except around empty lines and lines indented further")
    check(small("a: |2\n    two more\n  base") == #"{"a":"  two more\nbase\n"}"# && small("- |2\n    in a list\n  base\n- >1\n   keep one\n  x") == #"["  in a list\nbase\n","  keep one\n x\n"]"# && small("a: | # a comment\n  text\nb: |\n\n# not text\nc: 1") == #"{"a":"text\n","b":"","c":1}"#, "the indent of a block can be given as a number; a comment may follow the sign, and a block may be empty")
    check(small(#"a: "tab\there \u00e9 \U0001F600 \x41 \"q\" \\ \/ \0 \e \N \_ \L \P \ud83d\ude00""#) == "{\"a\":\"tab\\there é \u{1F600} A \\\"q\\\" \\\\ / \\u0000 \\u001b \u{85} \u{A0} \u{2028} \u{2029} \u{1F600}\"}" && small("a: 'it''s ''quoted'' \\n'") == #"{"a":"it's 'quoted' \\n"}"#, "double quotes take every code YAML has, and single quotes only a doubled quote")
    check(small("a: \"one\n  two\n\n  three \\\n  four\"\nb: 'x\n  y'\nc: plain\n  text over\n\n  lines # comment\nd: 1") == #"{"a":"one two\nthree four","b":"x y","c":"plain text over\nlines","d":1}"#, "text in quotes or plain may run over lines, which join with a space; an empty line is a line break")
    check(small("a: [1, two, 'three', \"four\", [5, [6]], {k: v, 'q': 7}, ]\nb: {x: 1, y: [2, 3], z: {w: null}, bare, \"j\":8}\nc: [\n  a, # note\n  b,\n  c: d\n]\nd: {\n  a: 1,\n  b: text over\n    lines\n}\ne: []\nf: {}\ng: [a:b, http://x.y/z?q=1, 'a, b']") == #"{"a":[1,"two","three","four",[5,[6]],{"k":"v","q":7}],"b":{"x":1,"y":[2,3],"z":{"w":null},"bare":null,"j":8},"c":["a","b",{"c":"d"}],"d":{"a":1,"b":"text over lines"},"e":[],"f":{},"g":["a:b","http://x.y/z?q=1","a, b"]}"#, "lists and maps in brackets nest, run over lines, take comments, and may end in a comma")
    check(small("key:\n- a\n- b\nother:\n  - c\n  -\n    - d\n  - - e\n    - f\n  - g: 1\n    h: 2\n  -   i: 3\n      j: 4\nlast: x") == #"{"key":["a","b"],"other":["c",["d"],["e","f"],{"g":1,"h":2},{"i":3,"j":4}],"last":"x"}"#, "a list may sit at the indent of its key, and lists and maps may start on the line of a dash")
    check(small("# top\na: 1 # one\n\n  # indented comment\nb: # nothing here\n  c: 2\n#d: 3\ne: a#b\nf: 'x' # y\n") == #"{"a":1,"b":{"c":2},"e":"a#b","f":"x"}"# && small("a: 1\r\nb:\r\n  - x\r\n  - y\r\n") == #"{"a":1,"b":["x","y"]}"# && small("\u{FEFF}a: 1") == #"{"a":1}"#, "comments are passed over, a # inside a word is not one, and Windows line breaks and a byte order mark are handled")
    check(small("b: 2\na: 1\n10: ten\ntrue: yes\n~: nothing\n\"q\": 3\n? long key\n: 4\n? bare\n'': 5") == #"{"b":2,"a":1,"10":"ten","true":"yes","~":"nothing","q":3,"long key":4,"bare":null,"":5}"#, "keys keep their order and become text as they were written")

    let merged = "base: &base\n  host: localhost\n  port: 8080\n  tags: &tags [a, b]\ndev:\n  port: 9090\n  <<: *base\n  extra: true\nlate:\n  <<: *base\n  port: 1\nboth:\n  <<: [{zone: eu, host: first}, *base]\n  tags: *tags\nflow: {<<: *base, port: 2}\ncopy: *base\nword: &w hello\nagain: [*w, *w]\n"
    check(small(merged) == #"{"base":{"host":"localhost","port":8080,"tags":["a","b"]},"dev":{"port":9090,"host":"localhost","tags":["a","b"],"extra":true},"late":{"host":"localhost","port":1,"tags":["a","b"]},"both":{"zone":"eu","host":"first","port":8080,"tags":["a","b"]},"flow":{"host":"localhost","port":2,"tags":["a","b"]},"copy":{"host":"localhost","port":8080,"tags":["a","b"]},"word":"hello","again":["hello","hello"]}"#, "an alias stands for what its anchor holds, and << brings in the keys a map does not have itself, from one map or a list of them")
    check(small("a: &x 1\nb: *x\n---\nc: &x 2\nd: *x") == #"[{"a":1,"b":1},{"c":2,"d":2}]"# && toJSON("a: &x 1\n---\nb: *x").failed && small("- &a first\n- &a second\n- *a") == #"["first","second","second"]"#, "anchors belong to their document, and a name used again takes its new meaning")
    check(small("---\na: 1\n---\n- b\n...\n--- text\n---\n") == #"[{"a":1},["b"],"text",null]"# && toJSON("---\na: 1\n---\n- b").status == "2 DOCUMENTS · 8 LINES" && small("a: 1\n...\n") == #"{"a":1}"# && small("--- # only a mark\n") == "null" && small("# only a comment") == "null", "several documents become a list, one stays itself, and an empty one is null")
    check(small("just text") == "\"just text\"" && small("42") == "42" && small("- 1\n- two") == "[1,\"two\"]" && small("[a, b]") == #"["a","b"]"# && small("{\"a\": [1, 2.50, true, null, \"x\\ny\"]}") == #"{"a":[1,2.50,true,null,"x\ny"]}"#, "a document may be one value, a list, or JSON itself")

    let mistakes: [(String, String, Int)] = [
        ("a: 1\nb: 2\na: 3", "The key \"a\" is written twice in the same map", 3),
        ("a:\n  b: 1\n  b: 2", "The key \"b\" is written twice in the same map", 3),
        ("a: 1\nb: c: d", "A second colon on this line would start another key. If the colon is part of the value, put the value in quotes", 2),
        ("a:\n  b: 1\n    c: 2", "This line has a key of its own, but is indented as if it carried on the value above", 3),
        ("a:\n  - x\n\ty: 1", "A tab cannot be used to indent a line. Use spaces", 3),
        ("a: 1\n\nb: \"never closed\nc: 2", "This quote is never closed", 3),
        ("a: [1, 2\nb: 3", "This [ is never closed with ]", 1),
        ("a: 1\nb: [\"x\" \"y\"]", "A comma or ] is expected here", 2),
        ("a:\n  - {b: 1", "This { is never closed with }", 2),
        ("x: 1\ny: *nope", "There is no anchor &nope above for *nope to stand for", 2),
        ("a: &a\n  b: *a", "The anchor &a is used inside itself, which JSON cannot hold", 2),
        ("a: 1\n- b", "A list item cannot follow a key at the same indent. Indent it, or give it a key of its own", 2),
        ("- a\n- b\nc: 1", "This line does not belong to what is above it. Check how far it is indented", 3),
        ("a:\n  b: 1\n c: 2", "This line is indented further than the lines before it, and nothing above takes it", 3),
        ("a: 1\nb", "A key and a colon are expected on this line", 2),
        ("a: \"x\\q\"", "\\q is not a code that YAML knows. To write a real backslash in double quotes, use \\\\", 1),
        ("a: |x\n  t", "After | or > only +, - and a number from 1 to 9 may come", 1),
        ("a: 1\nb: @home", "A value cannot start with @. If it is text, put it in quotes", 2),
        ("a: - b", "A list cannot start on the same line as its key. Start it on the next line", 1),
        ("? [a, b]\n: v", "A key that is a list or a map cannot be written in JSON", 1),
        ("{[a]: 1}", "A key that is a list or a map cannot be written in JSON", 1),
        ("a: 1\n<<: 5", "After << a map is expected, or a list of maps, to take keys from", 2),
        ("a: [1, 2] 3", "Something follows this list on the same line", 1),
        ("a: \"b\": c", "A second colon here would make this text in quotes a key, which cannot be on the same line as another", 1),
        ("a: [1,, 2]", "A value is expected before this comma", 1),
        ("a: 1\nb: {x: 1 y: 2}", "A comma or } is expected here", 2),
    ]
    for (text, words, line) in mistakes {
        let bad = toJSON(text)
        if bad.text != "Line \(line): \(words)." { print("     \(text.debugDescription) gave: \(bad.text)") }
        check(bad.failed && bad.text == "Line \(line): \(words)." && bad.status == "MISTAKE AT LINE \(line)", "YAML that is wrong is a plain failure that names the line: \(words.prefix(48))")
    }

    let source = #"""
    {"name":"Dotbelt","n":1.20,"big":12345678901234567890,"e":1E+5,"t":true,"f":false,"z":null,"empty":"","words":["yes","No","on","~","null","true","123","1.5","0x1F","1e3",".5","-","- x","a: b","a #b","#c","*x","&y","!z","|","> q","@h","`t","%p","[x","{y","x]","'s","\"d","a,b","x:y","x:","2026-11-15","12:30","1_000","0b101","é \#u{1F600}"," lead","trail ","tab\there","---","...","<<","=","plain words","-x","?y",":z","a\\b"],"multi":"line one\nline two\n","strip":"a\nb","keep":"a\n\n\n","lead":"  spaced first\nsecond","trailsp":"a \nb","crlf":"a\r\nb","blank":"\n\n","nested":{"list":[1,[2,[3,[]]],{"k":{}},{"a":1,"b":[true,null]}],"key: odd":1,"":2,"123":3,"true":4,"multi\nkey":5},"deep":[[["x"]]],"objs":[{"a":1,"b":2},{"c":{"d":"text\nblock\n"}}]}
    """#
    let written = toYAML(source)
    print("     " + written.text.replacingOccurrences(of: "\n", with: "\n     "))
    check(written.text == #"""
    name: Dotbelt
    "n": 1.20
    big: 12345678901234567890
    e: 1E+5
    t: true
    f: false
    z: null
    empty: ""
    words:
      - "yes"
      - "No"
      - "on"
      - "~"
      - "null"
      - "true"
      - "123"
      - "1.5"
      - "0x1F"
      - "1e3"
      - ".5"
      - "-"
      - "- x"
      - "a: b"
      - "a #b"
      - "#c"
      - "*x"
      - "&y"
      - "!z"
      - "|"
      - "> q"
      - "@h"
      - "`t"
      - "%p"
      - "[x"
      - "{y"
      - x]
      - "'s"
      - "\"d"
      - a,b
      - x:y
      - "x:"
      - "2026-11-15"
      - "12:30"
      - "1_000"
      - "0b101"
      - é \#u{1F600}
      - " lead"
      - "trail "
      - "tab\there"
      - "---"
      - "..."
      - "<<"
      - "="
      - plain words
      - -x
      - ?y
      - :z
      - a\b
    multi: |
      line one
      line two
    strip: |-
      a
      b
    keep: |+
      a


    lead: |2-
        spaced first
      second
    trailsp: "a \nb"
    crlf: "a\r\nb"
    blank: "\n\n"
    nested:
      list:
        - 1
        - - 2
          - - 3
            - []
        - k: {}
        - a: 1
          b:
            - true
            - null
      "key: odd": 1
      "": 2
      "123": 3
      "true": 4
      "multi\nkey": 5
    deep:
      - - - x
    objs:
      - a: 1
        b: 2
      - c:
          d: |
            text
            block
    """# && written.status == "YAML · 99 LINES" && !written.failed, "JSON to YAML sets maps and lists out by indent, keeps keys in order and numbers as written, and writes text of several lines as a block")
    check(systemJSON(toJSON(written.text).text) == systemJSON(source) && toJSON(written.text).text.contains("\"n\": 1.20,\n") && toJSON(written.text).text.contains("\"e\": 1E+5,\n"), "and reading that YAML gives the same JSON back")
    let plainOnes = ["plain words", "x]", "a,b", "x:y", "é \u{1F600}", "-x", "?y", ":z", "a\\b", "it's", "say \"hi\"", "a#b", "50%", "x & y", "one two  three", "v1.2.3", "No.", "nulls", "True story", "0x", "1e", "+", "user@example.com", "C:\\dir"]
    let quotedOnes = ["", "yes", "No", "ON", "off", "y", "N", "~", "null", "Null", "true", "FALSE", "123", "-1", "1.5", "+.5", "0x1F", "0o17", "1e3", ".inf", "-.INF", ".nan", "1_000", "0b101", "12:30", "1:30:00", "2026-11-15", "2026-11-15T10:00:00Z", "1,000", "-", "- x", "? x", ": x", "a: b", "x:", "a #b", "#c", "*x", "&y", "!z", "|", "> q", "@h", "`t", "%p", "[x", "{y", "'s", "\"d", ", x", " lead", "trail ", "tab\there", "---", "--- x", "...", "<<", "=", "\u{2028}", "a\u{85}b", "\u{FEFF}x", "\u{1}"]
    check(plainOnes.allSatisfy { toYAML(CSVJSON.quoted($0)).text == $0 && toYAML("[" + CSVJSON.quoted($0) + "]").text == "- " + $0 } && quotedOnes.allSatisfy { toYAML(CSVJSON.quoted($0)).text.hasPrefix("\"") && toYAML("{\"k\":" + CSVJSON.quoted($0) + "}").text.hasPrefix("k: \"") }, "text is put in quotes only where it would be read as something else: \(plainOnes.count) kinds are written plain and \(quotedOnes.count) in quotes")
    check((plainOnes + quotedOnes).allSatisfy { small(toYAML("[" + CSVJSON.quoted($0) + "," + CSVJSON.quoted($0) + "]").text) == "[" + CSVJSON.quoted($0) + "," + CSVJSON.quoted($0) + "]" && small(toYAML("{" + CSVJSON.quoted($0) + ":1}").text) == "{" + CSVJSON.quoted($0) + ":1}" }, "and every one of them comes back as the same text, as a value and as a key")
    check(toYAML("\"two\\nlines\\n\"").text == "|\n  two\n  lines" && toYAML("{\"a\":\"x\\ny\",\"b\":\"x\\n\\ny\\n\\n\\n\",\"c\":[\" lead\\nnext\\n\"]}").text == "a: |-\n  x\n  y\nb: |+\n  x\n\n  y\n\n\nc:\n  - |2\n     lead\n    next" && toYAML("{\"a\":\"x \\ny\",\"b\":\"x\\r\\ny\",\"c\":\"\\n\\n\",\"d\":\"tab\\tin\\nblock\"}").text == "a: \"x \\ny\"\nb: \"x\\r\\ny\"\nc: \"\\n\\n\"\nd: |-\n  tab\tin\n  block", "a block is used only for text it hands back unchanged; lines that end in a space, and other line breaks, go in quotes")
    check(toYAML("{}").text == "{}" && toYAML("[]").text == "[]" && toYAML("7").text == "7" && toYAML("null").text == "null" && toYAML("{\"a\":{},\"b\":[],\"c\":[{},[]]}").text == "a: {}\nb: []\nc:\n  - {}\n  - []", "an empty map and an empty list are written in brackets")
    let cut = toYAML("{\"a\": [1,\n  2,\n"), twice = toYAML("{\"a\": 1, \"a\": 2}")
    check(cut.failed && cut.status == "MISTAKE AT LINE 3" && cut.text == "Line 3, column 1: The JSON ends too soon." && twice.failed && twice.status == "CANNOT BE YAML" && twice.text == "The key \"a\" is written twice in the same object, which YAML does not allow.", "JSON with a mistake names its line and column, and a key written twice is refused")
    check(toYAML("name: Ada\ntags:\n  - a\n").status == "NOT JSON" && toYAML("- a\n- b").text.contains("Choose To JSON") && toYAML("tru").status == "MISTAKE AT LINE 1", "YAML given where JSON is wanted is said plainly")

    // JSON made by chance, full of text that YAML would read as something else, must come back unchanged.
    var dice = Dice(state: 808), wrong: [String] = [], blocks = 0
    let words = ["a", "B", " ", " ", "é", "\u{1F600}", "yes", "no", "null", "~", "true", "12", "1.5", "- ", ": ", " #", "#", "\n", "\n", "\n\n", "\t", "\r\n", "\"", "'", "\\", ":", ",", "{", "[", "]", "}", "&a", "*a", "!t", "|", ">", "%", "@", "`", "---", "...", "<<", "=", "0x1F", "2026-11-15", "\u{2028}", "\u{85}", "\u{FEFF}", "\u{0}", "line", "word"]
    for _ in 0..<600 {
        let chance = chanceJSON(&dice, nothing: true, words: words)
        let yaml = toYAML(chance)
        let back = toJSON(yaml.text)
        if yaml.failed || back.failed || systemJSON(back.text) != systemJSON(chance) || toYAML(back.text).text != yaml.text { wrong.append(chance + " as " + yaml.text) }
        if yaml.text.contains("|") { blocks += 1 }
    }
    if !wrong.isEmpty { print("     wrong: \(wrong.prefix(3))") }
    print("     \(blocks) of them had text written as a block")
    check(wrong.isEmpty && blocks > 20, "600 pieces of JSON made by chance go to YAML and come back as the same JSON, and the YAML of that is the same YAML")
    check(systemJSON(toJSON(toYAML(read.text).text).text) == systemJSON(read.text) && toYAML(toJSON(toYAML(read.text).text).text).text == toYAML(read.text).text, "YAML turned to JSON, to YAML and to JSON again is the same JSON")

    // Anchors that stand for one another could make a few lines stand for millions.
    let bomb = "a: &a [x, x, x, x, x, x, x, x, x, x]\n" + (0..<8).map { level in
        let name = Character(UnicodeScalar(UInt8(98 + level))), below = Character(UnicodeScalar(UInt8(97 + level)))
        return "\(name): &\(name) [" + [String](repeating: "*\(below)", count: 10).joined(separator: ", ") + "]\n"
    }.joined()
    var burst = TextResult()
    let tookBomb = seconds { burst = toJSON(bomb) }
    check(burst.failed && burst.text.hasPrefix("Line ") && burst.text.hasSuffix(": The aliases here repeat one another more than can be written out.") && tookBomb < 1, "aliases that multiply without end are refused, at once")
    let nests = [String(repeating: "[", count: 400) + String(repeating: "]", count: 400), (0..<400).map { String(repeating: " ", count: $0) + "k:" }.joined(separator: "\n"), (0..<400).map { String(repeating: " ", count: $0 * 2) + "-" }.joined(separator: "\n")]
    check(nests.allSatisfy { toJSON($0).failed && toJSON($0).text.hasPrefix("Line ") && toJSON($0).text.hasSuffix(": This is nested too deeply.") }, "brackets, maps and lists 400 deep are refused plainly")
    let deepest = [String(repeating: "[", count: 99) + "x" + String(repeating: "]", count: 99), (0..<99).map { String(repeating: " ", count: $0) + "k:" }.joined(separator: "\n") + " v", (0..<99).map { String(repeating: " ", count: $0 * 2) + "-" }.joined(separator: "\n") + " v"]
    let fits = onSmallStack { deepest.map { toJSON($0) } } ?? []
    let nested = String(repeating: "{\"a\":[", count: 250) + "1" + String(repeating: "]}", count: 250)
    let others = onSmallStack { [toYAML(nested), toJSON(toYAML(String(repeating: "[", count: 90) + "1" + String(repeating: "]", count: 90)).text), run(PlistJSON(), ["text": nested], ["turn": "plist"]), run(XMLFormatter(), ["text": String(repeating: "<a>", count: 5000) + String(repeating: "</a>", count: 5000)])] } ?? []
    check(fits.count == 3 && fits.allSatisfy { !$0.failed && $0.status.hasPrefix("JSON · ") } && others.count == 4 && others.allSatisfy { !$0.failed }, "nesting 99 deep is read on a thread with a small stack, as the app's are; so is JSON 500 deep written as YAML and as a property list")

    let rows = (0..<9000).map { "- id: \($0)\n  name: \"Item \($0)\"\n  tags: [a, b, c]\n  price: \($0).50\n  note: |\n    two lines\n    of text\n  owner: {name: Ada, admin: true}\n" }.joined()
    var big = TextResult(), back = TextResult(), again = TextResult()
    let took = seconds { big = toJSON(rows) }
    let tookBack = seconds { back = toYAML(big.text) }
    let tookAgain = seconds { again = toJSON(back.text) }
    print("     \(Bytes.text(Int64(rows.utf8.count))) of YAML to JSON in \(String(format: "%.2f", took)) s, \(Bytes.text(Int64(big.text.utf8.count))) of JSON to YAML in \(String(format: "%.2f", tookBack)) s, and back in \(String(format: "%.2f", tookAgain)) s")
    check(big.status == "JSON · 135002 LINES" && again.text == big.text && back.text.hasPrefix("- id: 0\n  name: Item 0\n  tags:\n    - a\n    - b\n    - c\n  price: 0.50\n  note: |\n    two lines\n    of text\n  owner:\n    name: Ada\n    admin: true\n- id: 1\n") && took < 4 && tookBack < 4 && tookAgain < 4, "a megabyte of YAML goes to JSON, to YAML and to JSON again unchanged, in good time")
    check(toJSON("").text.isEmpty && toYAML(" \n ").status.isEmpty && !toJSON("").failed, "nothing in gives nothing out")
}

/// YAML, XML and property lists put together by chance from their own signs. Whatever comes of it,
/// the tools must neither crash nor let through what is wrong.
private func checkByChance() {
    var dice = Dice(state: 1234)
    func texts(_ bits: [String], _ count: Int, _ most: Int) -> [String] {
        (0..<count).map { _ in (0..<dice.roll(most)).map { _ in bits[dice.roll(bits.count)] }.joined() }
    }
    func small(_ json: String) -> String? {
        var reader = JSONReader(json)
        return try? reader.document().small()
    }

    // YAML: what is read must be JSON, and must come back the same through YAML written from it.
    let yaml = YAMLJSON()
    let yamlBits = [
        "- ", "- ", "? ", ": ", ": ", ":", "a", "b", "key", "1", "2.5", "true", "~", "no", " ", " ", "  ", "    ", "\n", "\n", "\n", "\n  ", "\n    ", "\t", "&a ", "*a", "<<: ", "|", ">", "|+", ">-", "|2",
        "[", "]", "{", "}", ",", ", ", "\"", "\"", "'", "\\", "\\n", "\\u00e9", "#", " #", "---", "---\n", "...", "!!str ", "!t ", "%", "@", "é", "\u{1F600}", "x y", "0x1F", "-", "\r\n",
    ]
    var wrong: [String] = [], good = 0
    for text in texts(yamlBits, 12_000, 30) {
        let read = run(yaml, ["text": text])
        if read.failed {
            if read.text.isEmpty || !read.status.hasPrefix("MISTAKE AT LINE ") { wrong.append("no words for " + text.debugDescription) }
            continue
        }
        guard !read.text.isEmpty else { continue }
        good += 1
        guard let json = small(read.text) else {
            wrong.append("not JSON from " + text.debugDescription)
            continue
        }
        let written = run(yaml, ["text": read.text], ["turn": "yaml"])
        let back = run(yaml, ["text": written.text])
        if written.failed || back.failed || small(back.text) != json { wrong.append("not the same back from " + text.debugDescription + " as " + written.text.debugDescription) }
    }
    if !wrong.isEmpty { print("     " + wrong.prefix(4).joined(separator: "\n     ")) }
    print("     of 12,000 texts of chance YAML, \(good) could be read")
    check(wrong.isEmpty && good > 2000, "12,000 texts put together by chance from YAML's own signs: each is refused in words with its line, or read into JSON that comes back the same through YAML")

    // XML: what is let through must be what the system's reader lets through, and mean the same after.
    let xml = XMLFormatter()
    let xmlBits = [
        "<a>", "<a>", "</a>", "</a>", "<b x=\"1\">", "</b>", "<c/>", "<c y='2' z=\"3\"/>", "text", "t", " ", " ", "\n", "&amp;", "&lt;", "&#65;", "&", "<", ">", "<!-- c -->", "<![CDATA[x<y]]>",
        "<?pi d?>", "<!DOCTYPE a>", "\"", "'", "=", "x", "/", "<a ", "-->", "]]>", "<a", "é", "<d></d>", "--",
    ]
    var laxer: [String] = [], stricter: [String] = [], changed: [String] = [], valid = 0
    for body in texts(xmlBits, 12_000, 14) {
        // Half of them are given an outermost element, or few would be XML at all.
        let text = (dice.roll(8) == 0 ? "<?xml version=\"1.0\"?>" : "") + (dice.roll(2) == 0 ? "<r>" + body + "</r>" : body)
        guard text.contains(where: { !$0.isWhitespace }) else { continue }
        let tidied = run(xml, ["text": text]), events = XMLEvents.of(text)
        if tidied.failed {
            if events != nil { stricter.append(text) }
            if tidied.text.isEmpty || !tidied.status.hasPrefix("MISTAKE AT LINE ") { changed.append("no words for " + text) }
            continue
        }
        valid += 1
        if events == nil { laxer.append(text) }
        let shrunk = run(xml, ["text": text], ["do": "shrink"])
        if XMLEvents.of(tidied.text) != events || XMLEvents.of(shrunk.text) != events || run(xml, ["text": tidied.text]).text != tidied.text { changed.append(text) }
    }
    for (name, list) in [("let through, but not by the system", laxer), ("refused, but not by the system", stricter), ("changed", changed)] where !list.isEmpty {
        print("     \(name): " + list.prefix(4).map(\.debugDescription).joined(separator: "  "))
    }
    print("     of 12,000 texts of chance XML, \(valid) were XML")
    check(laxer.isEmpty && stricter.isEmpty && changed.isEmpty && valid > 300, "12,000 texts put together by chance from XML's own signs: the same ones are let through as by the system's XML reader, and those read the same to it after tidying and shrinking")

    // Property lists: what is read must be what the system's own reader finds.
    let plist = PlistJSON()
    let plistBits = [
        "<plist>", "</plist>", "<dict>", "<dict>", "</dict>", "</dict>", "<key>k</key>", "<key>a b</key>", "<key>é</key>", "<string>s</string>", "<string>two words</string>", "<string/>",
        "<integer>1</integer>", "<integer>-7</integer>", "<real>1.5</real>", "<true/>", "<false/>", "<array>", "</array>", "<array/>", "<dict/>", " ", "\n", "x", "<integer>x</integer>", "<key>", "</key>", "&amp;",
    ]
    var differs: [String] = [], readable = 0
    for body in texts(plistBits, 12_000, 12) {
        let text = "<plist>" + body + "</plist>"
        let read = run(plist, ["text": text]), system = systemPlist(text)
        if read.failed {
            if read.text.isEmpty { differs.append("no words for " + text) }
            continue
        }
        readable += 1
        guard let mine = small(read.text) else {
            differs.append("not JSON from " + text)
            continue
        }
        // The system's reader lets a key be written twice, keeping one of them; that case is passed over.
        guard !hasRepeatedKey(read.text) else { continue }
        if let system, system != systemJSON(read.text) { differs.append(text) }
        let again = run(plist, ["text": run(plist, ["text": read.text], ["turn": "plist"]).text])
        if again.failed || small(again.text) != mine { differs.append("not the same back from " + text) }
    }
    if !differs.isEmpty { print("     differs: " + differs.prefix(4).map(\.debugDescription).joined(separator: "  ")) }
    print("     of 12,000 chance property lists, \(readable) could be read")
    check(differs.isEmpty && readable > 300, "12,000 property lists put together by chance: those that can be read give the values the system's own reader finds, and come back the same through a property list written from them")
}

/// Whether some map in JSON has the same key twice, which the system's readers settle in their own way.
private func hasRepeatedKey(_ json: String) -> Bool {
    var reader = JSONReader(json)
    guard let value = try? reader.document() else { return false }
    func repeated(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let pairs): return Set(pairs.map(\.key)).count != pairs.count || pairs.contains { repeated($0.value) }
        case .array(let items): return items.contains(where: repeated)
        case .plain: return false
        }
    }
    return repeated(value)
}

// MARK: Lorem Ipsum

private func checkLoremIpsum() {
    let tool = LoremIpsum()
    func make(_ changes: [String: String] = [:], seed: UInt64 = 7) -> TextResult {
        var source = Seeded(state: seed)
        return tool.run(Settings(for: tool.options, changes), using: &source)
    }
    func words(_ text: String) -> [String] { text.split { $0 == " " || $0 == "\n" }.map(String.init) }
    /// The sentences of a text, each without its full stop.
    func sentences(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\n\n", with: " ").components(separatedBy: ". ").map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
    }

    let usual = make()
    print("     " + usual.text.prefix(140) + "…")
    check(usual.text.components(separatedBy: "\n\n").count == 3 && usual.text.hasPrefix("Lorem ipsum dolor sit amet, consectetur adipiscing elit")
        && usual.status == "3 PARAGRAPHS · \(words(usual.text).count) WORDS" && words(usual.text).count > 40,
        "Lorem Ipsum makes three paragraphs that begin the way filler text always has, and counts their words")
    check(make().text == usual.text && make(seed: 8).text != usual.text && run(tool, [:]).text != run(tool, [:]).text,
          "the same chance gives the same text twice; other chance, and the app's own, give other text")

    // A hundred paragraphs, to measure what real text is measured by.
    let long = make(["count": "100"])
    let paragraphs = long.text.components(separatedBy: "\n\n")
    let sizes = paragraphs.map { sentences($0).count }
    let all = paragraphs.flatMap(sentences)
    let lengths = all.map { words($0).count }
    print("     100 paragraphs: \(sizes.min() ?? 0) to \(sizes.max() ?? 0) sentences each; \(all.count) sentences of \(lengths.min() ?? 0) to \(lengths.max() ?? 0) words, \(lengths.reduce(0, +) / max(all.count, 1)) on average")
    check(paragraphs.count == 100 && sizes.allSatisfy { (3...7).contains($0) } && Set(sizes).count == 5 && long.status == "100 PARAGRAPHS · \(words(long.text).count) WORDS",
          "paragraphs have from three to seven sentences, and every number between turns up")
    check(lengths.allSatisfy { (3...18).contains($0) } && (lengths.min() ?? 9) <= 4 && (lengths.max() ?? 0) >= 16 && Set(lengths).count >= 12,
          "sentences run from three words to eighteen, short ones and long ones among them")
    let proper = all.allSatisfy { sentence in
        guard let first = sentence.first, first.isUppercase, first.isASCII else { return false }
        return sentence.dropFirst().allSatisfy { ($0.isLowercase && $0.isASCII) || $0 == " " || $0 == "," }
    }
    check(proper && long.text.hasSuffix(".") && !long.text.contains("..") && !long.text.contains(" .") && !long.text.contains("  ") && !long.text.contains(",."),
          "every sentence begins with a capital, the only one in it, and ends with one full stop")
    let pieces = all.flatMap { $0.components(separatedBy: ", ") }
    check(all.contains { $0.contains(",") } && all.contains { !$0.contains(",") } && !long.text.contains(" ,") && pieces.allSatisfy { !$0.contains(",") && words($0).count >= 3 },
          "some sentences have commas and some have none, and a comma never cuts off fewer than three words")
    let used = Set(words(long.text).map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.")) })
    let twice = all.contains { sentence in
        let list = words(sentence.lowercased().replacingOccurrences(of: ",", with: ""))
        return zip(list, list.dropFirst()).contains { $0 == $1 }
    }
    check(used.isSubset(of: Set(LoremIpsum.vocabulary)) && used.count > 150 && Set(LoremIpsum.vocabulary).count == LoremIpsum.vocabulary.count && !twice,
          "the words are the old Latin ones, \(used.count) different ones here, and none comes twice running")

    // Sentences and words.
    let five = make(["make": "sentences", "count": "5"])
    check(sentences(five.text).count == 5 && !five.text.contains("\n") && five.status == "5 SENTENCES · \(words(five.text).count) WORDS"
        && five.text.hasPrefix("Lorem ipsum dolor sit amet, consectetur adipiscing elit") && make(["make": "sentences", "count": "1"]).status.hasPrefix("1 SENTENCE · ")
        && make(["count": "1"]).status.hasPrefix("1 PARAGRAPH · "), "asked for five sentences it makes five, in one paragraph")
    var exact = true
    for count in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 23, 50, 100] {
        for seed in 1...25 {
            for start in ["yes", "no"] {
                let made = make(["make": "words", "count": String(count), "start": start], seed: UInt64(seed))
                let right = words(made.text).count == count && made.text.hasSuffix(".") && made.text.first?.isUppercase == true
                    && made.status == "\(count) \(count == 1 ? "WORD" : "WORDS")" && (count < 3 || sentences(made.text).allSatisfy { words($0).count >= 3 })
                    && (start == "no" || count < 5 || made.text.hasPrefix("Lorem ipsum dolor sit amet"))
                if !right, exact { print("     wrong for \(count) words: \(made.text)") }
                exact = exact && right
            }
        }
    }
    check(exact, "asked for words it makes exactly that many, from 1 to 100, in whole sentences of three words or more, with the opening whole from five words up")
    check(make(["make": "words", "count": "3"]).text == "Lorem ipsum dolor." && make(["make": "words", "count": "5"]).text == "Lorem ipsum dolor sit amet."
        && make(["make": "words", "count": "6"]).text == "Lorem ipsum dolor sit amet, consectetur.", "a few words are the first few of the opening, with the stop and the comma in their places")

    // The opening can be switched off.
    let plain = (1...200).map { make(["start": "no", "count": "1"], seed: UInt64($0)).text }
    check(plain.allSatisfy { !$0.hasPrefix("Lorem ipsum") && $0.first?.isUppercase == true } && Set(plain.map { words($0)[0] }).count > 80
        && !make(["start": "no", "make": "words", "count": "9"]).text.hasPrefix("Lorem ipsum") && !make(["start": "no", "make": "sentences"]).text.hasPrefix("Lorem ipsum"),
        "with the opening switched off the text begins with any word at all")
    check(words(make(["make": "words", "count": "5000"]).text).count == 1000 && words(make(["make": "words", "count": "0"]).text).count == 1
        && make(["make": "nonsense"]).text.components(separatedBy: "\n\n").count == 3 && make(["count": "5000"]).status.hasPrefix("1000 PARAGRAPHS · "),
        "more than a thousand is held to a thousand and less than one to one, and an unknown kind makes paragraphs")
}

// MARK: Unicode Inspector

private func checkUnicodeInspector() {
    let tool = UnicodeInspector()
    func look(_ text: String) -> TextResult { run(tool, ["text": text]) }
    /// One line of the list cut into its columns.
    struct Line {
        var inside = false, code = "", glyph = "", name = "", utf8 = "", utf16 = "", kind = "", whole = ""
    }
    /// The lines of a result under the heading. A line with no tab in it is a remark, kept whole.
    func lines(_ result: TextResult) -> [Line] {
        result.text.components(separatedBy: "\n").dropFirst().map { text in
            let halves = text.components(separatedBy: "\t")
            guard halves.count == 2 else { return Line(whole: text) }
            let cells = halves[1].components(separatedBy: "  ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return Line(
                inside: halves[0].hasPrefix("  "), code: halves[0].prefix(11).trimmingCharacters(in: .whitespaces), glyph: String(halves[0].dropFirst(11)),
                name: cells.first ?? "", utf8: cells.count > 1 ? cells[1] : "", utf16: cells.count > 2 ? cells[2] : "", kind: cells.count > 3 ? cells[3] : "", whole: text
            )
        }
    }
    /// The lines that are marked as called out.
    func found(_ result: TextResult) -> [String] { marked(result, .found) }

    // Plain text.
    let plain = look("Hi!")
    print("     " + plain.text.replacingOccurrences(of: "\n", with: "\n     ").replacingOccurrences(of: "\t", with: "  "))
    check(plain.text == "Code point  \tName                    UTF-8  UTF-16  Kind\n"
        + "U+0048     H\tLATIN CAPITAL LETTER H  48     0048    Letter\n"
        + "U+0069     i\tLATIN SMALL LETTER I    69     0069    Letter\n"
        + "U+0021     !\tEXCLAMATION MARK        21     0021    Punctuation"
        && plain.status == "3 CHARS · 3 CODES · 0 HIDDEN" && !plain.failed && found(plain).isEmpty && marked(plain, .quiet) == [String(plain.text.prefix { $0 != "\n" })],
        "Unicode Inspector lists Hi! one character to a line: code point, character, name, UTF-8, UTF-16 and kind, lined up under a quiet heading")
    check(look("").text.isEmpty && look("").status.isEmpty && look("a").status == "1 CHAR · 1 CODE · 0 HIDDEN", "nothing in gives nothing out, and one character is counted in the singular")

    // Bytes and units, from one byte to four, and the kinds.
    let mixed = lines(look("aé€😀中5 +\t\n\u{E000}\u{378}\u{FFFE}Ω"))
    func row(_ code: String) -> Line { mixed.first { $0.code == code } ?? Line() }
    check(row("U+0061").utf8 == "61" && row("U+00E9").utf8 == "C3 A9" && row("U+20AC").utf8 == "E2 82 AC" && row("U+1F600").utf8 == "F0 9F 98 80"
        && row("U+0061").utf16 == "0061" && row("U+20AC").utf16 == "20AC" && row("U+1F600").utf16 == "D83D DE00" && row("U+1F600").glyph == "😀" && row("U+4E2D").glyph == "中",
        "the bytes of UTF-8 and the units of UTF-16 are right for characters of one, two, three and four bytes")
    check(mixed.map(\.kind) == ["Letter", "Letter", "Symbol", "Emoji", "Letter", "Digit", "Space", "Symbol", "Tab", "Line break", "Private use", "Not assigned", "Not a character", "Letter"]
        && row("U+0009").name == "TAB" && row("U+000A").name == "LINE FEED" && row("U+0020").name == "SPACE" && row("U+E000").name == "PRIVATE USE" && row("U+0378").name == "NOT ASSIGNED"
        && row("U+FFFE").name == "NOT A CHARACTER" && row("U+4E2D").name == "CJK UNIFIED IDEOGRAPH-4E2D" && row("U+03A9").name == "GREEK CAPITAL LETTER OMEGA",
        "each is given its kind in a word and its name, and what Unicode gives no name has one all the same")
    check(found(look("aé€😀中5 +\t\n\u{E000}Ω")).isEmpty && look("a b\tc\nd").status == "7 CHARS · 7 CODES · 0 HIDDEN", "the usual space, a tab and a line break are not called out")

    // What cannot be seen.
    let unseen: [(String, String, String)] = [
        ("\u{200B}", "ZERO WIDTH SPACE", "Invisible space"), ("\u{2060}", "WORD JOINER", "Invisible, stops a line break"),
        ("\u{FEFF}", "ZERO WIDTH NO-BREAK SPACE", "Invisible byte order mark"), ("\u{AD}", "SOFT HYPHEN", "Invisible hyphen"),
        ("\u{200E}", "LEFT-TO-RIGHT MARK", "Invisible direction mark"), ("\u{200F}", "RIGHT-TO-LEFT MARK", "Invisible direction mark"),
        ("\u{61C}", "ARABIC LETTER MARK", "Invisible direction mark"), ("\u{202E}", "RIGHT-TO-LEFT OVERRIDE", "Invisible, changes direction"),
        ("\u{202A}", "LEFT-TO-RIGHT EMBEDDING", "Invisible, changes direction"), ("\u{2066}", "LEFT-TO-RIGHT ISOLATE", "Invisible, changes direction"),
        ("\u{2069}", "POP DIRECTIONAL ISOLATE", "Invisible, changes direction"), ("\u{A0}", "NO-BREAK SPACE", "Not the usual space"),
        ("\u{202F}", "NARROW NO-BREAK SPACE", "Not the usual space"), ("\u{2003}", "EM SPACE", "Not the usual space"), ("\u{3000}", "IDEOGRAPHIC SPACE", "Not the usual space"),
        ("\u{2028}", "LINE SEPARATOR", "Invisible line break"), ("\u{0}", "NULL", "Control character"), ("\u{7}", "BELL", "Control character"),
        ("\u{1B}", "ESCAPE", "Control character"), ("\u{7F}", "DELETE", "Control character"), ("\u{85}", "NEXT LINE", "Control character"), ("\u{9B}", "CONTROL", "Control character"),
        ("\u{3164}", "HANGUL FILLER", "Blank letter"), ("\u{2800}", "BRAILLE PATTERN BLANK", "Blank, not a space"), ("\u{2063}", "INVISIBLE SEPARATOR", "Invisible"),
        ("\u{180E}", "MONGOLIAN VOWEL SEPARATOR", "Invisible"), ("\u{E0001}", "LANGUAGE TAG", "Invisible"), ("\u{FFF9}", "INTERLINEAR ANNOTATION ANCHOR", "Invisible"),
    ]
    var missed: [String] = []
    for (character, name, words) in unseen {
        let result = look("a\(character)b"), rows = lines(result)
        let right = rows.count == 3 && rows[1].name == name && rows[1].kind == words && rows[1].glyph == " " && result.status == "3 CHARS · 3 CODES · 1 HIDDEN"
            && found(result) == [rows[1].whole] && !result.text.unicodeScalars.contains(where: character.unicodeScalars.contains) && rows[0].kind == "Letter" && rows[2].kind == "Letter"
        if !right { missed.append(name) }
    }
    if !missed.isEmpty { print("     not as expected: \(missed.joined(separator: ", "))") }
    check(missed.isEmpty, "\(unseen.count) kinds of character that cannot be seen are each said so in plain words, marked, counted, and not written into the list themselves: zero-width spaces, joiners, direction marks, byte order marks, soft hyphens, odd spaces, control characters")
    // The Arabic number sign is a formatting character too, but one that is drawn, over the number it joins on to.
    let visible = look("\u{600}"), numbered = look("\u{600}1")
    check(found(visible).isEmpty && lines(visible)[0].kind == "Format" && lines(visible)[0].glyph == "\u{600}" && visible.status == "1 CHAR · 1 CODE · 0 HIDDEN"
        && numbered.status == "1 CHAR · 2 CODES · 0 HIDDEN" && lines(numbered).map(\.kind) == ["Format", "Format", "Digit"] && lines(numbered)[0].glyph == "\u{600}1",
        "a formatting character that is drawn, as the Arabic number sign is, is not called invisible")

    // Joiners and selectors: called out where they have no business, and not where they do their work.
    let joined = look("a\u{200D}b"), apart = lines(look("a\u{200C}b"))
    let joinedRows = lines(joined)
    check(joined.status == "2 CHARS · 3 CODES · 1 HIDDEN" && joinedRows.map(\.code) == ["2 parts", "U+0061", "U+200D", "U+0062"] && joinedRows[0].kind == "Letter with 1 hidden"
        && joinedRows[0].glyph == "a" && joinedRows[2].kind == "Invisible joiner" && found(joined) == [joinedRows[0].whole, joinedRows[2].whole]
        && apart[2].kind == "Invisible, keeps letters apart" && apart[0].kind == "Letter with 1 hidden",
        "a joiner stuck to a letter is found inside that letter, and both lines are marked")
    let family = look("👨‍👩‍👧‍👦"), familyRows = lines(family)
    check(family.status == "1 CHAR · 7 CODES · 0 HIDDEN" && familyRows.count == 8 && familyRows[0].code == "7 parts" && familyRows[0].glyph == "👨‍👩‍👧‍👦" && familyRows[0].name == "MAN + 6 more"
        && familyRows[0].utf8 == "25 bytes" && familyRows[0].utf16 == "11 units" && familyRows[0].kind == "Emoji" && familyRows.dropFirst().map(\.name) == ["MAN", "ZERO WIDTH JOINER", "WOMAN", "ZERO WIDTH JOINER", "GIRL", "ZERO WIDTH JOINER", "BOY"]
        && familyRows.dropFirst().map(\.kind) == ["Emoji", "Joiner", "Emoji", "Joiner", "Emoji", "Joiner", "Emoji"] && familyRows.dropFirst().allSatisfy(\.inside) && found(family).isEmpty
        && marked(family, .quiet).count == 8 && familyRows[1].glyph == "👨" && familyRows[2].glyph == " ",
        "a family is one character of seven code points, listed under it; its joiners are doing their work and are not called out")
    let heart = lines(look("❤️")), keycap = lines(look("1️⃣")), tone = lines(look("👍🏽"))
    check(heart.map(\.kind) == ["Emoji", "Emoji", "Picture form"] && keycap.map(\.kind) == ["Emoji", "Digit", "Picture form", "Mark"] && tone.map(\.kind) == ["Emoji", "Emoji", "Skin tone"]
        && found(look("❤️ 1️⃣ 👍🏽 ©\u{FE0E}")).isEmpty && lines(look("©\u{FE0E}"))[2].kind == "Text form", "a selector that asks for the picture or the text form of an emoji is not called out, nor is a skin tone")
    let odd = look("a\u{FE0F}"), smuggled = look("😀\u{FE0F}\u{E0100}\u{E0101}"), variant = look("葛\u{E0100}")
    check(odd.status == "1 CHAR · 2 CODES · 1 HIDDEN" && lines(odd)[2].kind == "Invisible" && lines(odd)[2].name == "VARIATION SELECTOR-16" && lines(odd)[0].glyph == "a"
        && smuggled.status == "1 CHAR · 4 CODES · 2 HIDDEN" && lines(smuggled)[0].kind == "Emoji with 2 hidden" && lines(smuggled)[0].glyph == "😀\u{FE0F}"
        && variant.status == "1 CHAR · 2 CODES · 0 HIDDEN" && lines(variant)[2].kind == "Variant form",
        "a selector on a letter, and selectors piled on an emoji, are called out; one that picks a form of a Chinese character is not")
    let tags = look("a\u{E0068}\u{E0069}\u{E0020}"), england = look("🏴\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}")
    check(tags.status == "1 CHAR · 4 CODES · 3 HIDDEN" && lines(tags).map(\.kind) == ["Letter with 3 hidden", "Letter", "Invisible, stands for h", "Invisible, stands for i", "Invisible, stands for a space"]
        && lines(tags)[0].glyph == "a" && england.status == "1 CHAR · 7 CODES · 0 HIDDEN" && lines(england)[0].name == "Flag: gbeng" && lines(england)[0].kind == "Flag"
        && lines(england)[2].kind == "Flag code" && found(england).isEmpty,
        "letters hidden behind a letter as tags are shown for what they spell; the same tags in the flag of England are its code")

    // Marks with and without their letter.
    let accent = look("e\u{301}"), accentRows = lines(accent)
    check(accent.status == "1 CHAR · 2 CODES · 0 HIDDEN" && accentRows.map(\.code) == ["2 parts", "U+0065", "U+0301"] && accentRows[0].name == "LATIN SMALL LETTER E WITH ACUTE"
        && accentRows[0].glyph == "e\u{301}" && accentRows[0].utf8 == "3 bytes" && accentRows[0].utf16 == "2 units" && accentRows[0].kind == "Letter" && accentRows[2].kind == "Mark"
        && accentRows[2].glyph == "\u{25CC}\u{301}" && accentRows[2].utf8 == "CC 81" && found(accent).isEmpty && lines(look("é"))[0].name == "LATIN SMALL LETTER E WITH ACUTE"
        && lines(look("é"))[0].code == "U+00E9", "a letter with a combining accent is one character with two parts, and is named for the single letter it could have been")
    let lone = look("\u{301}"), after = look("a\n\u{301}\u{302}"), spaced = look(" \u{301}")
    check(lone.status == "1 CHAR · 1 CODE · 1 HIDDEN" && lines(lone)[0].kind == "Mark with no letter" && lines(lone)[0].glyph == "\u{25CC}\u{301}" && found(lone).count == 1
        && after.status == "3 CHARS · 4 CODES · 2 HIDDEN" && lines(after)[2].kind == "Mark with no letter" && lines(after)[2].code == "2 parts"
        && spaced.status == "1 CHAR · 2 CODES · 1 HIDDEN" && lines(spaced)[2].kind == "Mark with no letter", "a combining mark with no letter to sit on is called out, and drawn on a dotted ring")
    let hangul = lines(look("\u{1100}\u{1161}\u{11A8}")), hindi = lines(look("क्षि"))
    check(hangul[0].name == "HANGUL SYLLABLE GAG" && hangul[0].code == "3 parts" && hangul.count == 4 && hindi[0].code == "4 parts" && hindi[0].name == "DEVANAGARI LETTER KA + 3 more" && hindi[0].kind == "Letter",
          "Korean and Hindi characters built from several parts are one each")

    // Flags and line ends.
    let flag = look("🇺🇸"), flagRows = lines(flag)
    check(flag.status == "1 CHAR · 2 CODES · 0 HIDDEN" && flagRows.map(\.code) == ["2 parts", "U+1F1FA", "U+1F1F8"] && flagRows[0].name == "Flag: US" && flagRows[0].kind == "Flag"
        && flagRows[0].glyph == "🇺🇸" && flagRows[0].utf8 == "8 bytes" && flagRows[0].utf16 == "4 units" && flagRows[1].name == "REGIONAL INDICATOR SYMBOL LETTER U"
        && flagRows[1].utf8 == "F0 9F 87 BA" && flagRows[1].utf16 == "D83C DDFA" && flagRows[1].kind == "Flag letter", "a flag is one character made of two letters, which are listed under it")
    let windows = look("a\r\nb"), windowsRows = lines(windows)
    check(windows.status == "3 CHARS · 4 CODES · 0 HIDDEN" && windowsRows.map(\.name) == ["LATIN SMALL LETTER A", "CARRIAGE RETURN + LINE FEED", "CARRIAGE RETURN", "LINE FEED", "LATIN SMALL LETTER B"]
        && windowsRows[1].kind == "Line break" && windows.text.components(separatedBy: "\n").count == 6 && !windows.text.contains("\r"),
        "a Windows line end is one character of two, and never breaks a line of the list")

    // Letters of other alphabets that pass for Latin ones.
    let fake = look("p\u{430}ypal"), fakeRows = lines(fake)
    check(fake.status == "6 CHARS · 6 CODES · 1 HIDDEN" && fakeRows[1].name == "CYRILLIC SMALL LETTER A" && fakeRows[1].kind == "Looks like Latin a" && fakeRows[1].glyph == "\u{430}"
        && found(fake) == [fakeRows[1].whole] && fakeRows[0].kind == "Letter", "a Cyrillic а among Latin letters is called out as looking like the Latin a")
    let russian = look("Привет, как дела? Сорока у ворот."), both = look("Он сказал: а вот и paypal, и ее сосед")
    check(russian.status.hasSuffix("· 0 HIDDEN") && found(russian).isEmpty && both.status.hasSuffix("· 0 HIDDEN") && lines(both).allSatisfy { !$0.kind.hasPrefix("Looks like") },
          "in Russian the same letter is only a letter, also when English words stand in the same text")
    let disguised = look("The \u{441}\u{43E}\u{440} is here"), spoof = look("Слово и p\u{430}ypal"), greek = look("\u{397}ello \u{39F}K"), real = look("Ελλάδα and Ηρα")
    check(disguised.status == "15 CHARS · 15 CODES · 3 HIDDEN" && lines(disguised)[4...6].map(\.kind) == ["Looks like Latin c", "Looks like Latin o", "Looks like Latin p"]
        && spoof.status.hasSuffix("· 1 HIDDEN") && lines(spoof)[9].kind == "Looks like Latin a" && greek.status.hasSuffix("· 2 HIDDEN") && lines(greek)[0].kind == "Looks like Latin H"
        && real.status.hasSuffix("· 0 HIDDEN"), "a whole word of look-alikes in English text is caught, one in a Latin word is caught among real Russian, and Greek capitals are caught unless Greek is being written")
    let accented = look("p\u{430}\u{301}y")
    check(lines(accented)[1].code == "2 parts" && lines(accented)[1].kind == "Looks like Latin a" && lines(accented)[2].kind == "Looks like Latin a" && accented.status == "3 CHARS · 4 CODES · 1 HIDDEN",
          "a look-alike under an accent is still caught")

    // Nothing that could turn the list round or break its lines is written into it, and it stays lined up.
    let nasty = "x\u{202E}\u{200B}\u{FEFF}\u{2028}\u{2029}\u{85}\u{B}\u{C}\r\u{200E}\u{61C}y\u{E0041}\u{200D}"
    let safe = look(nasty)
    let body = safe.text.unicodeScalars.filter { $0.value != 0x0A && $0.value != 0x09 }
    check(body.allSatisfy { UnicodeInspector.hidden($0) == nil } && safe.text.components(separatedBy: "\n").count == 17 && safe.status == "13 CHARS · 15 CODES · 12 HIDDEN",
          "direction marks, line separators and control characters are named in the list but never written into it")
    let sample = look("Hé e\u{301}\u{200B}p\u{430}ypal\u{A0}🇺🇸 👨‍👩‍👧‍👦 \u{202E}x\r\n1️⃣ a\u{E0068} ❤️ א中\t\u{7}")
    let table = sample.text.components(separatedBy: "\n")
    let starts = table.map { line -> [Int] in
        let rest = Array(line.components(separatedBy: "\t").last ?? "")
        return rest.indices.filter { index in rest[index] != " " && (index == 0 || (index >= 2 && rest[index - 1] == " " && rest[index - 2] == " ")) }
    }
    check(Set(starts).count == 1 && starts[0].count == 4 && table.allSatisfy { $0.components(separatedBy: "\t").count == 2 && Array($0.components(separatedBy: "\t")[0]).count == 12 }
        && table.allSatisfy { !$0.hasSuffix(" ") }, "every line has its name, bytes, units and kind starting in the same columns, after one tab that follows the character")
    check(sample.marks.allSatisfy { NSMaxRange($0.range) <= (sample.text as NSString).length } && found(sample).allSatisfy { table.contains($0) } && found(sample).count == 7
        && sample.status == "29 CHARS · 42 CODES · 6 HIDDEN", "the marks cover whole lines of the list: those called out, and those that hold something called out")

    // A character with hundreds of marks, and a megabyte of text.
    let zalgo = look("z" + String(repeating: "\u{301}\u{316}", count: 250)), zalgoRows = lines(zalgo)
    check(zalgo.status == "1 CHAR · 501 CODES · 0 HIDDEN" && zalgoRows[0].code == "501 parts" && zalgoRows.count == 34 && zalgoRows[33].whole.contains("and 469 more"),
          "of a letter under 500 marks the first 32 parts are listed, and the rest counted")
    let megabyte = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 23_302) + "\u{200B}tail\u{A0}"
    var large = TextResult()
    let took = seconds { large = look(megabyte) }
    let largeLines = large.text.components(separatedBy: "\n")
    print(String(format: "     %@ of plain text inspected in %.2f s: %@", Bytes.text(Int64(megabyte.utf8.count)), took, large.status))
    print("     " + largeLines.suffix(5).joined(separator: "\n     ").replacingOccurrences(of: "\t", with: "  "))
    check(took < 2 && large.status == "1M CHARS · 1M CODES · 2 HIDDEN" && largeLines.count == UnicodeInspector.most + 6
        && largeLines[UnicodeInspector.most + 2] == "And 1,047,596 more characters, not listed." && largeLines[UnicodeInspector.most + 3] == "2 of them are called out. They are these:"
        && largeLines[UnicodeInspector.most + 4].hasSuffix("Invisible space, character 1,048,591") && largeLines[UnicodeInspector.most + 5].hasSuffix("Not the usual space, character 1,048,596")
        && found(large).count == 2, "a megabyte of text is counted to its end in good time; the first thousand characters are listed, and those called out further on are shown with their place")
    let crowd = String(repeating: "👨‍👩‍👧‍👦é\u{200B}Привет ", count: 40_000)
    var busy = TextResult()
    let tookCrowd = seconds { busy = look(crowd) }
    print(String(format: "     %@ of emoji, Russian and hidden spaces inspected in %.2f s: %@", Bytes.text(Int64(crowd.utf8.count)), tookCrowd, busy.status))
    let far = busy.text.components(separatedBy: "\n").filter { $0.contains("Invisible space, character ") }
    check(tookCrowd < 4 && busy.status == "400K CHARS · 40K HIDDEN" && busy.text.components(separatedBy: "\n").count < UnicodeInspector.most + UnicodeInspector.later + 50
        && busy.text.contains(" of them are called out. The first of them:") && far.count == UnicodeInspector.later && !busy.text.contains("Looks like"),
        "a megabyte and a half of emoji and hidden characters is counted too, and only the first hundred of the far ones are shown")

    // The display.
    var unfit: [String] = []
    for characters in [0, 1, 7, 999, 9_999, 10_000, 123_456, 999_999, 1_000_000, 1_048_576, 1_949_999, 12_345_678, 987_654_321] {
        for extra in [0, 1, 250, 99_999] {
            for hidden in [0, 1, 99, 5_000, 123_456] where hidden <= characters + extra {
                let status = UnicodeInspector.status(characters: characters, codes: characters + extra, hidden: hidden)
                if status.count > 32 || !status.contains("\(characters == 1 ? " CHAR" : " CHARS")") || !status.hasSuffix(" HIDDEN") { unfit.append(status) }
            }
        }
    }
    if !unfit.isEmpty { print("     does not fit: \(unfit.prefix(5))") }
    check(unfit.isEmpty && UnicodeInspector.status(characters: 12, codes: 15, hidden: 2) == "12 CHARS · 15 CODES · 2 HIDDEN"
        && UnicodeInspector.status(characters: 1_048_576, codes: 1_048_580, hidden: 3) == "1M CHARS · 1M CODES · 3 HIDDEN"
        && UnicodeInspector.status(characters: 1_500_000, codes: 2_000_000, hidden: 0) == "1.5M CHARS · 2M CODES · 0 HIDDEN"
        && UnicodeInspector.status(characters: 123_456, codes: 123_999, hidden: 45_678) == "123K CHARS · 45K HIDDEN",
        "the display always fits: large numbers are cut short, and the code points left out when all three would not fit")
}
