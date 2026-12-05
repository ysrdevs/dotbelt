import CryptoKit
import Foundation

/// Reads a JSON Web Token: its header and payload as tidy JSON, its dates in plain words and, given the
/// secret, whether its signature is right. All of it happens on this Mac; nothing is sent anywhere.
struct JWTDecoder: TextTool {
    let info = ToolInfo(
        id: "jwt-decoder", name: "JWT Decoder", summary: "Read a JSON Web Token and check its signature.",
        group: .developer, symbol: "key.fill", words: ["token", "json web token", "bearer", "claims", "hs256", "signature", "auth", "login"]
    )
    let slots = [
        TextSlot(key: "token", label: "Token", prompt: "Paste a token here"),
        TextSlot(key: "secret", label: "Secret", prompt: "Optional. It stays on this Mac.", tall: false),
    ]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        run(input, settings, now: Date(), zone: .current)
    }

    /// The same, at a moment and in a time zone that are given.
    func run(_ input: [String: String], _ settings: Settings, now: Date, zone: TimeZone) -> TextResult {
        var token = (input["token"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return TextResult() }
        func refuse(_ words: String) -> TextResult { TextResult(text: words, status: "NOT A TOKEN", failed: true) }

        // Tokens are often copied with "Bearer" in front, in quotes, or broken over several lines.
        if let bearer = token.range(of: "bearer ", options: [.caseInsensitive]) { token = String(token[bearer.upperBound...]) }
        token = token.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 5 {
            return refuse("This token is encrypted (a JWE), so what is inside cannot be read without its key.")
        }
        guard parts.count == 3 else {
            return refuse("A JWT has three parts with full stops between them: header, payload and signature. This has \(parts.count).")
        }
        var values: [JSONValue] = []
        for (part, name) in zip(parts, ["header", "payload"]) {
            guard let data = try? Base64.bytes(from: part), !data.isEmpty, let json = String(data: data, encoding: .utf8) else {
                return refuse("The \(name) of this token cannot be read. It should be JSON written as Base64.")
            }
            var reader = JSONReader(json)
            guard let value = try? reader.document() else { return refuse("The \(name) of this token is not JSON.") }
            values.append(value)
        }

        var written = "", marks: [Mark] = []
        func heading(_ words: String) {
            if !written.isEmpty { written += "\n\n" }
            marks.append(Mark(range: NSRange(location: written.utf16.count, length: words.utf16.count), kind: .quiet))
            written += words
        }
        heading("Header")
        written += "\n" + values[0].tidy(indent: "  ", depth: 0)
        heading("Payload")
        written += "\n" + values[1].tidy(indent: "  ", depth: 0)

        // The dates a token carries, as seconds since 1970.
        var expired = false
        let dates: [(claim: String, label: String, past: String, future: String)] = [
            ("exp", "Expires", "expired", "expires"), ("iat", "Issued", "issued", "issued"), ("nbf", "Not before", "started", "starts"),
        ]
        var rows: [String] = []
        for kind in dates {
            guard let text = JWTDecoder.claim(kind.claim, in: values[1]), let seconds = Double(CSVJSON.unquoted(text)), seconds.isFinite,
                  let moment = TimestampConverter.unix(String(Int64(max(min(seconds, 9e18), -9e18))))
            else { continue }
            let date = Date(timeIntervalSince1970: Double(moment.millis) / 1000)
            if kind.claim == "exp", date <= now { expired = true }
            let away = TimestampConverter.away(from: now, to: date)
            // Three short lines to a date, so that none is broken in a narrow pane: how far off it
            // is, then the date in UTC and in local time.
            let margin = String(repeating: " ", count: 12)
            rows.append(
                kind.label + margin.dropFirst(kind.label.count) + (date <= now ? kind.past : kind.future) + " " + away + "\n"
                    + margin + TimestampConverter.written(date, "yyyy-MM-dd HH:mm:ss", in: TimestampConverter.utc) + " UTC\n"
                    // Each date carries its own distance from UTC: summer and winter differ.
                    + margin + TimestampConverter.written(date, "yyyy-MM-dd HH:mm:ss", in: zone) + " " + TimestampConverter.offset(of: zone, at: date)
            )
        }
        if !rows.isEmpty {
            heading("Dates")
            written += "\n" + rows.joined(separator: "\n")
        }

        let alg = JWTDecoder.claim("alg", in: values[0]).map(CSVJSON.unquoted) ?? ""
        let secret = input["secret"] ?? ""
        var status = "NOT CHECKED"
        heading("Signature")
        written += "\n"
        if alg.lowercased() == "none" || alg.isEmpty && parts[2].isEmpty {
            written += "This token is not signed, so anyone could have written it."
            status = "NOT SIGNED"
        } else if let right = JWTDecoder.isSigned(parts, with: secret, alg: alg) {
            if secret.isEmpty {
                written += "Signed with \(alg). Type the secret to check the signature."
            } else if right {
                written += "Signed with \(alg). The signature is right for this secret."
                status = "SIGNATURE VALID"
            } else {
                written += "Signed with \(alg). The signature is wrong for this secret: the token was changed, or signed with another secret."
                status = "SIGNATURE WRONG"
            }
        } else {
            written += "Signed with \(alg.isEmpty ? "an unnamed method" : alg), which needs a public key and not a secret. The signature cannot be checked here."
        }
        return TextResult(text: written, status: status + (expired ? " · EXPIRED" : ""), marks: marks)
    }

    /// The value of a claim as written, when the JSON is an object that has it.
    private static func claim(_ name: String, in value: JSONValue) -> String? {
        guard case .object(let pairs) = value else { return nil }
        for pair in pairs where CSVJSON.unquoted(pair.key) == name {
            if case .plain(let text) = pair.value { return text }
        }
        return nil
    }

    /// Whether the third part of a token is the signature of the first two under `secret`. Nil when
    /// the method is not one of HS256, HS384 and HS512, which are the ones a secret can check.
    static func isSigned(_ parts: [String], with secret: String, alg: String) -> Bool? {
        let message = Data((parts[0] + "." + parts[1]).utf8), key = SymmetricKey(data: Data(secret.utf8))
        let signature = (try? Base64.bytes(from: parts[2])) ?? Data()
        switch alg {
        case "HS256": return HMAC<SHA256>.isValidAuthenticationCode(signature, authenticating: message, using: key)
        case "HS384": return HMAC<SHA384>.isValidAuthenticationCode(signature, authenticating: message, using: key)
        case "HS512": return HMAC<SHA512>.isValidAuthenticationCode(signature, authenticating: message, using: key)
        default: return nil
        }
    }
}
