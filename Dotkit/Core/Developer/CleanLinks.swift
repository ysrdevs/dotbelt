import Foundation

/// Finds the links in a text and takes the tracking out of them: the parts added to follow who clicked
/// what, and the redirects that Google, Facebook and YouTube wrap around a link. A link to a post, a
/// video or a product on the big sites is cut back to the post itself, since everything else hung on
/// it is tracking, whatever it is called. The rest of each link and all the text around it stay
/// exactly as typed.
struct CleanLinks: TextTool {
    let info = ToolInfo(
        id: "clean-links", name: "Clean Links", summary: "Take the tracking parts out of links.",
        group: .developer, symbol: "link", words: ["url", "utm", "tracking", "tracker", "fbclid", "privacy", "share", "redirect"]
    )
    let slots = [TextSlot(key: "text", label: "Text", prompt: "Paste a link, or text with links in it")]

    func run(_ input: [String: String], _ settings: Settings) -> TextResult {
        let text = input["text"] ?? ""
        guard !text.isEmpty else { return TextResult() }
        let whole = text as NSString, written = NSMutableString()
        var marks: [Mark] = [], links = 0, removed = 0, at = 0
        for match in CleanLinks.finder.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            let found = CleanLinks.withoutTail(whole.substring(with: match.range))
            let cleaned = CleanLinks.clean(found)
            links += 1
            written.append(whole.substring(with: NSRange(location: at, length: match.range.location - at)))
            if cleaned.removed > 0 {
                marks.append(Mark(range: NSRange(location: written.length, length: cleaned.link.utf16.count), kind: .found))
                removed += cleaned.removed
            }
            written.append(cleaned.link)
            // What followed the link inside the match, such as a full stop, goes back as it was.
            at = match.range.location + found.utf16.count
        }
        written.append(whole.substring(from: at))

        var status = "NO LINKS"
        if links > 0 {
            let count = "\(links) \(links == 1 ? "LINK" : "LINKS") · "
            status = count + (removed == 0 ? "NOTHING TO REMOVE" : "\(removed) \(removed == 1 ? "TRACKER" : "TRACKERS") REMOVED")
            if status.count > 32 { status = count + "\(removed) REMOVED" }
        }
        return TextResult(text: written as String, status: status, marks: marks)
    }

    private static let finder = try! NSRegularExpression(pattern: "\\b(?:https?://|www\\.)[^\\s<>\"]+", options: [.caseInsensitive])

    /// A link as found in running text, without the punctuation that follows it there: a full stop or
    /// comma at the end, or a bracket that closes one opened before the link.
    static func withoutTail(_ found: String) -> String {
        var characters = Array(found)
        let pairs: [Character: Character] = [")": "(", "]": "[", "}": "{"]
        var counts: [Character: Int] = [:]
        for character in characters where "()[]{}".contains(character) { counts[character, default: 0] += 1 }
        while let last = characters.last {
            if ".,;:!?'*".contains(last) {
                characters.removeLast()
            } else if let opener = pairs[last], counts[last, default: 0] > counts[opener, default: 0] {
                counts[last, default: 0] -= 1
                characters.removeLast()
            } else {
                break
            }
        }
        return String(characters)
    }

    /// The pieces of a link that matter here.
    struct Parts {
        /// Everything before the question mark.
        let front: Substring
        /// What is between the question mark and the hash sign.
        let query: Substring?
        /// The hash sign and what follows it.
        let fragment: Substring
        /// The site, in small letters.
        let host: String
        let path: Substring

        init(_ link: String) {
            let hash = link.firstIndex(of: "#") ?? link.endIndex
            fragment = link[hash...]
            if let mark = link[..<hash].firstIndex(of: "?") {
                front = link[..<mark]
                query = link[link.index(after: mark)..<hash]
            } else {
                front = link[..<hash]
                query = nil
            }
            var rest = front
            if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
            var site = rest.prefix { $0 != "/" }
            path = rest[site.endIndex...]
            if let user = site.lastIndex(of: "@") { site = site[site.index(after: user)...] }
            if let port = site.lastIndex(of: ":"), !site.hasSuffix("]") { site = site[..<port] }
            host = site.lowercased()
        }

        func isOn(_ site: String) -> Bool {
            host == site || host.hasSuffix("." + site)
        }
    }

    /// A link without its tracking, and how many trackers were taken out. A redirect counts as one.
    static func clean(_ link: String) -> (link: String, removed: Int) {
        var link = link, removed = 0
        for _ in 0..<4 {
            guard let inner = unwrapped(link) else { break }
            link = inner
            removed += 1
        }
        if let shorter = withoutReferral(link) {
            link = shorter
            removed += 1
        }
        let parts = Parts(link)
        guard let query = parts.query else { return (link, removed) }
        // On a page that is whole without its question mark, only the parts known to matter stay.
        let needed = needed(on: parts)
        var kept: [Substring] = [], dropped = 0
        for piece in query.split(separator: "&", omittingEmptySubsequences: false) {
            // Links copied out of a web page's source have "&amp;" between their parts.
            let plain = piece.hasPrefix("amp;") ? piece.dropFirst(4) : piece
            let name = plain.prefix { $0 != "=" }.lowercased()
            if isTracker(name, parts) || needed.map({ !$0.contains(name) }) == true {
                if !plain.isEmpty { dropped += 1 }
            } else {
                kept.append(piece)
            }
        }
        guard dropped > 0 else { return (link, removed) }
        if let first = kept.first, first.hasPrefix("amp;") { kept[0] = first.dropFirst(4) }
        return (String(parts.front) + (kept.isEmpty ? "" : "?" + kept.joined(separator: "&")) + String(parts.fragment), removed + dropped)
    }

    /// The parts after the question mark that a page needs, when the link is to a kind of page that
    /// is whole without the rest: a post, a video, a product. Share buttons and adverts hang all sorts
    /// of names on those, new ones all the time, so there everything goes but what is listed. Nil for
    /// any other link, where only the known trackers are taken out.
    static func needed(on parts: Parts) -> Set<String>? {
        let path = String(parts.path)
        for page in pages where page.hosts.contains(where: parts.isOn) {
            if page.path.firstMatch(in: path, range: NSRange(location: 0, length: path.utf16.count)) != nil { return page.keep }
        }
        if parts.host.hasPrefix("amazon.") || parts.host.contains(".amazon."),
           product.firstMatch(in: path, range: NSRange(location: 0, length: path.utf16.count)) != nil {
            // Which colour or size of the thing is meant.
            return ["th", "psc"]
        }
        return nil
    }

    /// An Amazon link without the note of where it was clicked that is written into its path, as in
    /// ".../dp/B0ABCDEFGH/ref=sr_1_3". Nil when there is none.
    static func withoutReferral(_ link: String) -> String? {
        let parts = Parts(link)
        guard parts.host.hasPrefix("amazon.") || parts.host.contains(".amazon."), let note = parts.front.range(of: "/ref=") else { return nil }
        return String(parts.front[..<note.lowerBound]) + (parts.query.map { "?" + $0 } ?? "") + String(parts.fragment)
    }

    private static func pattern(_ text: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: text, options: [.caseInsensitive])
    }

    private static let product = pattern("/(?:dp|gp/product|gp/aw/d)/[A-Z0-9]{10}")

    /// Kinds of page that are whole without anything after the question mark, by site and by the shape
    /// of the path, and the few parts each still needs.
    private static let pages: [(hosts: [String], path: NSRegularExpression, keep: Set<String>)] = [
        (["x.com", "twitter.com"], pattern("^/(?:[^/]+|i|i/web)/status(?:es)?/[0-9]+"), []),
        (["instagram.com"], pattern("^/(?:[^/]+/)?(?:p|reel|reels|tv)/[^/]+"), ["img_index"]),
        (["threads.net", "threads.com"], pattern("^/(?:@[^/]+/post|t)/[^/]+"), []),
        (["vm.tiktok.com", "vt.tiktok.com"], pattern("^/[^/]+"), []),
        (["tiktok.com"], pattern("^/(?:@[^/]+/(?:video|photo)/[0-9]+|t/[^/]+)"), []),
        (["youtube.com"], pattern("^/watch/?$"), ["v", "t", "list", "index", "start", "end"]),
        (["youtube.com"], pattern("^/(?:shorts|live|embed)/[^/]+"), ["t", "start", "end", "list"]),
        (["youtube.com"], pattern("^/playlist/?$"), ["list"]),
        (["youtu.be"], pattern("^/[^/]+/?$"), ["t", "list", "start"]),
        (["open.spotify.com"], pattern("^/(?:intl-[a-z]+/)?(?:track|album|playlist|episode|show|artist)/[^/]+"), ["t"]),
        (["reddit.com"], pattern("^/(?:r/[^/]+/)?(?:comments|s)/[^/]+"), ["context"]),
        (["linkedin.com"], pattern("^/(?:posts|pulse|feed/update)/[^/]+"), []),
        (["facebook.com"], pattern("^/(?:reel|share)/[^/]+|^/[^/]+/(?:posts|videos)/[^/]+"), []),
        (["ebay.com", "ebay.co.uk", "ebay.ca", "ebay.de", "ebay.fr", "ebay.com.au"], pattern("^/itm/"), ["var"]),
        (["bsky.app"], pattern("^/profile/[^/]+/post/[^/]+"), []),
    ]

    /// The link inside a redirect of Google's, Facebook's or YouTube's, when `link` is one.
    static func unwrapped(_ link: String) -> String? {
        let parts = Parts(link)
        guard let query = parts.query else { return nil }
        let names: [String]
        if parts.host == "google.com" || parts.host.hasPrefix("www.google.") || parts.host.hasPrefix("google."), parts.path == "/url" {
            names = ["q", "url"]
        } else if ["l.facebook.com", "lm.facebook.com", "l.instagram.com", "l.messenger.com"].contains(parts.host) {
            names = ["u"]
        } else if parts.isOn("youtube.com"), parts.path == "/redirect" {
            names = ["q"]
        } else {
            return nil
        }
        for name in names {
            for piece in query.split(separator: "&") {
                let plain = piece.hasPrefix("amp;") ? piece.dropFirst(4) : piece
                guard plain.hasPrefix(name + "="), let inner = String(plain.dropFirst(name.count + 1)).removingPercentEncoding else { continue }
                let start = inner.prefix(8).lowercased()
                if start.hasPrefix("http://") || start.hasPrefix("https://") { return inner }
            }
        }
        return nil
    }

    /// Whether a part of a link, by its name in small letters, is there only for tracking.
    static func isTracker(_ name: String, _ parts: Parts) -> Bool {
        if everywhere.contains(name) || starts.contains(where: name.hasPrefix) { return true }
        for site in sites where site.hosts.contains(where: parts.isOn) {
            if site.names.contains(name) || site.starts.contains(where: name.hasPrefix) { return true }
        }
        if parts.host.hasPrefix("amazon.") || parts.host.contains(".amazon.") {
            return name == "ref_" || name == "ref" || name.hasPrefix("pd_rd_") || name.hasPrefix("pf_rd_")
        }
        return false
    }

    /// Beginnings of names that only trackers use: Google Analytics, Matomo and HubSpot ads.
    private static let starts = ["utm_", "mtm_", "hsa_"]

    private static let everywhere: Set<String> = [
        // Click ids of the ad networks.
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "gad_source", "gad_campaignid", "msclkid", "yclid",
        "ymclid", "ysclid", "ttclid", "twclid", "li_fat_id", "rdt_cid", "epik", "irclickid", "srsltid", "ef_id", "s_kwcid",
        "mkwid", "pcrid", "rb_clickid", "wickedid",
        // Newsletters and marketing tools.
        "mc_eid", "mc_cid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking", "mkt_tok", "vero_id",
        "vero_conv", "oly_enc_id", "oly_anon_id", "_ke", "_kx", "dm_i", "ml_subscriber", "ml_subscriber_hash",
        "trk_contact", "trk_msg", "trk_module", "trk_sid", "s_cid", "__s",
        // Analytics.
        "_ga", "_gl", "_openstat", "pk_campaign", "pk_kwd", "pk_keyword", "pk_source", "pk_medium", "pk_content",
        "pk_cid", "piwik_campaign", "piwik_kwd", "_branch_match_id", "_branch_referrer",
        // Sharing from apps.
        "igshid", "igsh", "mibextid", "fb_action_ids", "fb_action_types", "fb_source", "fb_ref", "action_object_map",
        "action_type_map", "action_ref_map", "guce_referrer", "guce_referrer_sig", "guccounter",
    ]

    /// Names that are trackers only on certain sites, where they would mean something else elsewhere.
    private static let sites: [(hosts: [String], names: Set<String>, starts: [String])] = [
        (["youtube.com", "youtu.be", "youtube-nocookie.com"], ["si", "feature", "pp"], []),
        (["spotify.com", "spotify.link"], ["si"], []),
        (["twitter.com", "x.com"], ["s", "t", "ref_src", "ref_url"], []),
        (["tiktok.com"], ["_t", "_r", "is_from_webapp", "is_copy_url", "sender_device"], []),
        (["facebook.com"], ["__tn__", "fref", "hc_ref", "refsrc", "_rdr"], ["__cft__", "__xts__"]),
        (["linkedin.com"], ["trk", "trackingid", "refid", "lipi"], []),
        (["reddit.com"], ["share_id", "rdt"], []),
    ]
}
