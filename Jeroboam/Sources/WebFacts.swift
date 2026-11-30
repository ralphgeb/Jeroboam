import Foundation

/// The free part of the wine check: the app fetches a few web pages itself (the shop page we already know, plus the first
/// search results, or the pages an image search found) and cuts each one down to what says what the wine is: its title, its
/// description tags and the sentences about grapes and taste. Claude then only reads that short text.
enum WebFacts {
    private static let skipHosts = ["facebook.", "instagram.", "youtube.", "pinterest.", "amazon.", "tripadvisor.", "twitter.", "x.com", "tiktok.", "reddit."]
    private static let keywords = ["grape", "variet", "cépage", "cepage", "uva ", "uvas", "blend", "made from", "made with", "tasting", "aroma", "nose", "palate", "flavo"]

    /// Why the last free-pages lookup found what it found ("search found 0 links", "4 pages: 1 read, 3 blocked (HTTP 403 ×3)"), for the
    /// scan timings.
    static var lastPagesReport = ""

    /// Up to about 4,500 characters of relevant text, each page labelled with its site. Empty when nothing useful was found.
    static func pages(for query: String, shopURL: String?) async -> String {
        var urls: [URL] = []
        if let s = shopURL, let u = URL(string: s), u.scheme?.hasPrefix("http") == true { urls.append(u) }
        let (found0, searchNote) = await searchResults(query + " grape variety")
        urls += found0
        var seen = Set<String>()
        let list = Array(urls.filter { seen.insert($0.absoluteString).inserted }.prefix(4))
        guard !list.isEmpty else { lastPagesReport = "search found 0 links" + (searchNote.isEmpty ? "" : " (" + searchNote + ")"); return "" }
        let found = await withTaskGroup(of: (Int, String, String, String).self) { group -> [(Int, String, String, String)] in
            for (i, u) in list.enumerated() {
                group.addTask {
                    let (html, st) = await fetchStatus(u, timeout: 6)
                    guard let html else { return (i, u.host ?? "", "", st) }
                    let body = headline(html) + (headline(html).isEmpty ? "" : "\n") + bodyExcerpt(plain(html))
                    let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (i, u.host ?? "", text, text.isEmpty ? "no text" : "ok")
                }
            }
            var r: [(Int, String, String, String)] = []
            for await x in group { r.append(x) }
            return r.sorted { $0.0 < $1.0 }
        }
        lastPagesReport = report(found.map { $0.3 }, tried: list.count)
        var out = ""
        for (_, host, text, _) in found where !text.isEmpty {
            if out.count > 3500 { break }
            out += "Source: \(host)\n\(text)\n\n"
        }
        return String(out.prefix(4500))
    }

    /// Reads the given pages (the ones an image search found): each one's title, description tags and its grape and taste
    /// sentences, up to about 4,500 characters. The report says how many pages could be read and why the others could not.
    static func read(_ urls: [URL]) async -> (text: String, report: String) {
        let list = Array(urls.filter { u in
            let h = (u.host ?? "").lowercased()
            return u.scheme?.hasPrefix("http") == true && !skipHosts.contains(where: { h.contains($0) }) && !u.absoluteString.lowercased().hasSuffix(".pdf")
        }.prefix(6))
        guard !list.isEmpty else { return ("", "no pages to read") }
        let found = await withTaskGroup(of: (Int, String, String).self) { group -> [(Int, String, String)] in
            for (i, u) in list.enumerated() {
                group.addTask {
                    let (html, st) = await fetchStatus(u, timeout: 6)
                    guard let html else { return (i, "", st) }
                    let head = headline(html)
                    let body = bodyExcerpt(plain(html))
                    let text = [head, body].filter { !$0.isEmpty }.joined(separator: "\n")
                    return (i, text.isEmpty ? "" : "Source: \(u.host ?? "")\n\(text)\n\n", text.isEmpty ? "no text" : "ok")
                }
            }
            var r: [(Int, String, String)] = []
            for await x in group { r.append(x) }
            return r.sorted { $0.0 < $1.0 }
        }
        let text = String(found.map(\.1).joined().prefix(4500))
        return (text, report(found.map { $0.2 }, tried: list.count))
    }

    /// "5 pages: 2 read, 3 blocked (HTTP 403 ×2, no answer)"
    private static func report(_ statuses: [String], tried: Int) -> String {
        let ok = statuses.filter { $0 == "ok" }.count
        let bad = statuses.filter { $0 != "ok" }
        guard !bad.isEmpty else { return "\(tried) pages: \(ok) read" }
        var counts: [String: Int] = [:]
        for b in bad { counts[b, default: 0] += 1 }
        let why = counts.sorted { $0.value > $1.value }.map { $0.value > 1 ? "\($0.key) ×\($0.value)" : $0.key }.joined(separator: ", ")
        return "\(tried) pages: \(ok) read, \(bad.count) without text (\(why))"
    }

    /// First few result links from DuckDuckGo's plain HTML page (no account, no fee), and a note when it gave none.
    private static func searchResults(_ q: String) async -> ([URL], String) {
        var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = c.url else { return ([], "bad address") }
        let (html0, st) = await fetchStatus(url, timeout: 6)
        guard let html = html0 else { return ([], "search page: " + st) }
        guard let re = try? NSRegularExpression(pattern: "uddg=([^&\"']+)") else { return ([], "") }
        var out: [URL] = []
        let ns = html as NSString
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard let raw = ns.substring(with: m.range(at: 1)).removingPercentEncoding, let u = URL(string: raw),
                  u.scheme?.hasPrefix("http") == true, let host = u.host?.lowercased(),
                  !skipHosts.contains(where: { host.contains($0) }), !raw.lowercased().hasSuffix(".pdf") else { continue }
            out.append(u)
            if out.count >= 4 { break }
        }
        return (out, out.isEmpty ? "search page had no result links" : "")
    }

    /// The page's HTML and a short word for how it went ("ok", "HTTP 403", "no answer", "too big").
    private static func fetchStatus(_ url: URL, timeout: TimeInterval) async -> (String?, String) {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        req.setValue("text/html", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { return (nil, "HTTP \(code)") }
            guard data.count < 3_000_000 else { return (nil, "too big") }
            return (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1), "ok")
        } catch { return (nil, "no answer") }
    }

    /// What a page says about itself in its head: title, description tags (og/twitter too) and the first heading. A shop page often
    /// states the grape there ("… Cabernet Sauvignon 2015") even when its body is built by scripts and reads empty.
    private static func headline(_ html: String) -> String {
        var out: [String] = []
        func clean(_ s: String) -> String { plain(s).trimmingCharacters(in: .whitespacesAndNewlines) }
        if let r = html.range(of: "<title[^>]*>([\\s\\S]*?)</title>", options: [.regularExpression, .caseInsensitive]) {
            let t = clean(String(html[r]))
            if !t.isEmpty { out.append("Title: " + String(t.prefix(200))) }
        }
        let pat = "<meta\\s+[^>]*?(?:(?:name|property)\\s*=\\s*[\"'](?:description|og:description|og:title|twitter:description)[\"'][^>]*?content\\s*=\\s*[\"']([^\"']*)[\"']|content\\s*=\\s*[\"']([^\"']*)[\"'][^>]*?(?:name|property)\\s*=\\s*[\"'](?:description|og:description|og:title|twitter:description)[\"'])"
        if let re = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]) {
            let ns = html as NSString
            var seen = Set<String>()
            for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                for g in 1...2 where m.range(at: g).location != NSNotFound {
                    let t = clean(ns.substring(with: m.range(at: g)))
                    if t.count > 8, seen.insert(t).inserted { out.append("Description: " + String(t.prefix(300))) }
                }
                if out.count >= 5 { break }
            }
        }
        if let r = html.range(of: "<h1[^>]*>([\\s\\S]*?)</h1>", options: [.regularExpression, .caseInsensitive]) {
            let t = clean(String(html[r]))
            if !t.isEmpty { out.append("Heading: " + String(t.prefix(160))) }
        }
        return out.joined(separator: "\n")
    }

    /// The sentences of a page that talk about grapes and taste (empty when the page has none).
    private static func bodyExcerpt(_ text: String) -> String {
        let sentences = text.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        var size = 0
        for s in sentences where s.count > 12 && s.count < 400 {
            let l = s.lowercased()
            guard keywords.contains(where: { l.contains($0) }) else { continue }
            out.append(s); size += s.count
            if size > 1400 { break }
        }
        return out.joined(separator: ". ")
    }

    private static func plain(_ html: String) -> String {
        var s = html
        for pattern in ["<script[\\s\\S]*?</script>", "<style[\\s\\S]*?</style>", "<[^>]+>"] {
            s = s.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        for (a, b) in [("&amp;", "&"), ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&eacute;", "é"), ("&egrave;", "è"), ("&ntilde;", "ñ"), ("&lt;", "<"), ("&gt;", ">")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        return s.replacingOccurrences(of: "[ \\t\\r]+", with: " ", options: .regularExpression)
    }
}
