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
        check(wrong.failed && wrong.text.contains("line 3, column 7"), "a missing colon is pointed at by line and column")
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
        let long = String(repeating: "Dotkit çà et là \u{1F600} ", count: 45_000)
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
        check(plain.text.contains("\nDates       UTC                  Local\nIssued      2018-01-18 01:30:22  2018-01-18 02:30:22 UTC+1  issued 8 years ago\n"), "it shows iat in UTC and local time, and how long ago")
        check(plain.status == "NOT CHECKED" && !plain.failed && plain.text.hasSuffix("Signed with HS256. Type the secret to check the signature."), "without a secret the signature is not checked")
        check(marked(plain, .quiet) == ["Header", "Payload", "Dates       UTC                  Local", "Signature"], "the headings are marked quiet")
        check(read(known, "your-256-bit-secret").status == "SIGNATURE VALID" && read(known, "your-256-bit-secret").text.hasSuffix("The signature is right for this secret."), "the right secret proves the HS256 signature")
        check(read(known, "your-256-bit-secreT").status == "SIGNATURE WRONG" && read(known.replacingOccurrences(of: "kpvaG4", with: "kpvaG5"), "your-256-bit-secret").status == "SIGNATURE WRONG", "a wrong secret or a changed payload is caught")
        check(read("Authorization: Bearer " + known.prefix(40) + "\n  " + known.dropFirst(40) + "\n", "your-256-bit-secret").status == "SIGNATURE VALID", "\"Bearer\" in front and line breaks inside are forgiven")

        let old = "eyJhbGciOiJIUzM4NCIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI0MiIsIm5hbWUiOiJab8OrIPCfmIAiLCJleHAiOjE3OTQ0ODEyMDAsImlhdCI6MTc5NDM5ODQwMCwibmJmIjoxNzk0Mzk4NDAwfQ.Ma9eiC_NNZsdiDpRZvk5-sWcIRSyZ8k84Qtn969yIzLz4evmyg8rs8B0VPhib99f"
        let expired = read(old, "s3cret")
        check(expired.status == "SIGNATURE VALID · EXPIRED" && expired.text.contains("\"name\": \"Zoë \u{1F600}\""), "an HS384 token is checked, accents and emoji in it are shown, and it is called expired")
        check(expired.text.contains("Expires     2026-11-12 11:00:00  2026-11-12 12:00:00 UTC+1  expired 3 days ago\nIssued      2026-11-11 12:00:00  2026-11-11 13:00:00 UTC+1  issued 4 days ago\nNot before  2026-11-11 12:00:00  2026-11-11 13:00:00 UTC+1  started 4 days ago"), "exp, iat and nbf are all written out: expired 3 days ago")
        let coming = "eyJhbGciOiJIUzUxMiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiI0MiIsImV4cCI6MTc5NDc1MTUwMCwibmJmIjoxNzk0NzQ0NjAwfQ.7NUlHl3Nid9GtQMnqdcIJX-0LvGt0exV50BFUIYDPTly1p5ISzBaOKVUTRwHAia8SddCflwSJ65G0efyVWBDFg"
        let fresh = read(coming, "another secret")
        check(fresh.status == "SIGNATURE VALID" && fresh.text.contains("Expires     2026-11-15 14:05:00  2026-11-15 15:05:00 UTC+1  expires in 2 hours\nNot before  2026-11-15 12:10:00  2026-11-15 13:10:00 UTC+1  starts in 10 minutes"), "an HS512 token is checked: expires in 2 hours")
        check(read(coming, "s3cret").status == "SIGNATURE WRONG", "and the wrong secret for it is caught")
        let york = tool.run(["token": coming], Settings(), now: now, zone: TimeZone(identifier: "America/New_York")!)
        check(york.text.contains("Local\nExpires     2026-11-15 14:05:00  2026-11-15 09:05:00 UTC-5  "), "local time follows the time zone given")
        let summer = tool.run(["token": "eyJhbGciOiJub25lIn0.eyJpYXQiOjE3ODMwMDAwMDB9."], Settings(), now: now, zone: TimeZone(identifier: "America/New_York")!)
        check(summer.text.contains("Issued      2026-07-02 13:46:40  2026-07-02 09:46:40 UTC-4  "), "a date in summer is shown with summer's distance from UTC, not today's")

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
        Local time    Sunday 15 November 2026, 15:30:00 UTC+1
        UTC           Sunday 15 November 2026, 14:30:00
        Unix seconds  1794753000
        Milliseconds  1794753000000
        ISO 8601      2026-11-15T14:30:00Z
        From now      in 2 hours
        Read as       seconds since 1970
        """ && unix.status == "IN 2 HOURS", "Timestamp Converter shows a Unix time every way")
        check(read("1794753000", ["first": "utc"]).text.hasPrefix("UTC           Sunday 15 November 2026, 14:30:00\nLocal time    Sunday 15 November 2026, 15:30:00 UTC+1\nUnix"), "UTC can be shown first")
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
        check(row("Unix seconds", read("2026-07-01 12:00")) == "1782900000" && row("Local time", read("1782900000")) == "Wednesday 1 July 2026, 12:00:00 UTC+2", "summer time is allowed for")
        check(row("Local time", read("1794753000", zone: TimeZone(identifier: "America/St_Johns")!)) == "Sunday 15 November 2026, 11:00:00 UTC-3:30" && row("Unix seconds", read("2026-11-15 11:00", zone: TimeZone(identifier: "America/St_Johns")!)) == "1794753000", "local time follows the time zone given, half hours too")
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
        check(cut.failed && cut.status == "MISTAKE AT LINE 2" && cut.text.contains("line 2, column 8"), "JSON with a mistake is a plain failure that says where")
        check(toCSV("[1, 2, 3]").failed && toCSV("\"text\"").failed && toCSV("[{\"a\":1}, 2]").status == "NOT A LIST" && toCSV("[1]").text.contains("needs a list of objects"), "JSON that is not a list of objects is a plain failure")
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
        let long = String(repeating: "Dotkit çà & là? \u{1F600} 100% / done\r\n", count: 30_000)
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
}
