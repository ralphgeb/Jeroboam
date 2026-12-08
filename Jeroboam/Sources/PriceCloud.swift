import Foundation
import UIKit

/// The shared price list online (backend/cloudflare): asked first, and told about every price this phone had to find.
/// Quiet when it is not set up (no address in the build) or offline. Only a wine's name, producer, vintage and price go out.
enum PriceCloud {
    private static func setting(_ key: String) -> String? {
        let v = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return v.isEmpty || v.hasPrefix("$(") ? nil : v
    }
    private static var base: URL? { setting("JeroPriceURL").flatMap { URL(string: $0) } }
    private static var key: String? { setting("JeroPriceKey") }
    static var isOn: Bool { base != nil && key != nil }

    private static func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) -> URLRequest? {
        guard let base, let key, var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { return nil }
        if !query.isEmpty { c.queryItems = query }
        guard let url = c.url else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = 5
        r.setValue(key, forHTTPHeaderField: "x-jero-key")
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "content-type") }
        return r
    }

    /// A call to Claude through Jero's server (route /claude), which adds the Anthropic key and keeps each phone to its daily
    /// allowance. nil when the server is not set up in this build.
    static func claudeRequest() -> URLRequest? {
        guard setting("JeroClaudeProxy") == "1", var r = request("claude", method: "POST") else { return nil }
        r.setValue(installID, forHTTPHeaderField: "x-jero-device")
        if Distribution.isTestFlight { r.setValue("1", forHTTPHeaderField: "x-jero-tf") }   // the worker gives TestFlight phones the higher allowance
        return r
    }

    /// A call to Gemini through Jero's server (route /gemini, Google Search on), which adds the Google key and keeps each phone to
    /// its daily allowance. nil when the server is not set up in this build.
    static func geminiRequest(body: [String: Any]) -> URLRequest? {
        guard setting("JeroClaudeProxy") == "1", let data = try? JSONSerialization.data(withJSONObject: body),
              var r = request("gemini", method: "POST", body: data) else { return nil }
        r.timeoutInterval = 20
        r.setValue(installID, forHTTPHeaderField: "x-jero-device")
        if Distribution.isTestFlight { r.setValue("1", forHTTPHeaderField: "x-jero-tf") }
        return r
    }

    /// Google Cloud Vision web detection through Jero's server (route /vision): the pages, titles and names the web shows for this picture.
    /// Nil when the server has no Vision key yet or the daily limit is reached.
    static func vision(jpeg: Data) async -> (titles: [String], entities: [String], urls: [URL], images: [URL])? {
        guard var r = request("vision", method: "POST", body: try? JSONSerialization.data(withJSONObject: ["image": jpeg.base64EncodedString()])) else { return nil }
        r.timeoutInterval = 8
        r.setValue(installID, forHTTPHeaderField: "x-jero-device")
        guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let pages = (o["pages"] as? [[String: Any]] ?? []).compactMap { p -> String? in
            let t = (p["title"] as? String) ?? ""
            return t.isEmpty ? nil : t + " (" + ((p["url"] as? String) ?? "") + ")"
        }
        let urls = (o["pages"] as? [[String: Any]] ?? []).compactMap { ($0["url"] as? String).flatMap(URL.init(string:)) }
        let imgs = (o["images"] as? [String] ?? []).compactMap { URL(string: $0) }
        let ents = (o["entities"] as? [[String: Any]] ?? []).compactMap { $0["d"] as? String } + (o["guesses"] as? [String] ?? [])
        return pages.isEmpty && ents.isEmpty ? nil : (pages, ents, urls, imgs)
    }

    /// Google Lens through Jero's server (route /lens, SerpApi): the titles of the pages that show this bottle, with their site
    /// ("2019 Aufricht Blanc de Blancs Brut Nature - CellarTracker (CellarTracker)"). Nil when not set up, over the limit or empty.
    static func lens(jpeg: Data) async -> [String]? {
        guard var r = request("lens", method: "POST", body: try? JSONSerialization.data(withJSONObject: ["image": jpeg.base64EncodedString()])) else { return nil }
        r.timeoutInterval = 15
        r.setValue(installID, forHTTPHeaderField: "x-jero-device")
        guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let kg = (o["kg"] as? [String] ?? []).map { "Google's answer: " + $0 }
        let pages = (o["pages"] as? [[String: Any]] ?? []).compactMap { p -> String? in
            guard let t = p["title"] as? String, !t.isEmpty else { return nil }
            let src = (p["source"] as? String) ?? ""
            return src.isEmpty ? t : t + " (" + src + ")"
        }
        let all = kg + pages
        return all.isEmpty ? nil : all
    }

    /// A web search through Jero's server (route /search, Brave): the top results' titles, addresses and descriptions as plain text.
    /// `billed` is true when Brave was really asked; a shared answer from an earlier search of the same wine is free. Nil when the
    /// server has no search key yet, the daily limit is reached or nothing was found.
    /// The addresses of the last search's results (the pages are read for free when the snippets do not settle the grapes).
    static var lastSearchURLs: [String] = []

    static func webSearch(_ q: String) async -> (text: String, billed: Bool, count: Int)? {
        lastSearchURLs = []
        guard var r = request("search", method: "POST", body: try? JSONSerialization.data(withJSONObject: ["q": q])) else { return nil }
        r.timeoutInterval = 8
        r.setValue(installID, forHTTPHeaderField: "x-jero-device")
        guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let res = o["results"] as? [[String: Any]], !res.isEmpty else { return nil }
        lastSearchURLs = res.compactMap { $0["url"] as? String }
        let text = res.enumerated().map { i, x -> String in
            let extra = (x["extra"] as? [String] ?? []).joined(separator: " ")
            return "\(i + 1). \(x["title"] as? String ?? "")\n\(x["url"] as? String ?? "")\n\(x["description"] as? String ?? "") \(extra)"
        }.joined(separator: "\n\n")
        return (text, !((o["cached"] as? Bool) ?? false), res.count)
    }

    /// A random number made on this phone the first time it is needed: it only lets the server count each phone's daily
    /// allowance. It says nothing about the person and is not linked to anything else.
    static var installID: String {
        // kept in the Keychain too, so reinstalling or erasing doesn't give the phone a fresh daily allowance on the server
        let d = UserDefaults.standard
        if let id = SecureStore.string("installID") { if d.string(forKey: "jero.installID") != id { d.set(id, forKey: "jero.installID") }; return id }
        let id = d.string(forKey: "jero.installID") ?? UUID().uuidString
        d.set(id, forKey: "jero.installID")
        SecureStore.setString(id, "installID")
        return id
    }

    /// One day of anonymous app use (`Usage`): replaces that day's row for this install number on the server.
    static func sendUsage(_ body: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: body), var req = request("usage", method: "POST", body: data) else { return }
        req.setValue(installID, forHTTPHeaderField: "x-jero-device")
        req.timeoutInterval = 15
        Task.detached(priority: .background) { _ = try? await URLSession.shared.data(for: req) }
    }

    /// A scanned restaurant wine list for the shared list of lists (owner, 7 Dec): the wines read from it, the country and currency,
    /// and its page photos (1,600 px). Only when Settings > Privacy > Share label and wine-list photos is on. Nothing about the person.
    static func shareMenu(_ scan: MenuScan) {
        guard (UserDefaults.standard.object(forKey: "jero.sharePhotos") as? Bool ?? true) else { return }
        let wines: [[String: Any]] = scan.wines.map { m in
            ["producer": m.wine.producer, "name": m.wine.name, "vintage": m.wine.vintage, "colour": m.wine.style,
             "region": m.wine.region, "country": m.wine.country, "grapes": m.wine.grapes.joined(separator: "/"),
             "bottle": m.bottle, "glass": m.glass, "shop": m.shop, "section": m.section, "known": m.known]
        }
        let country = scan.country ?? ""
        let body: [String: Any] = ["id": scan.id.uuidString, "country": country.isEmpty ? MenuCountry.guess(currency: scan.currency) : country,
                                   "currency": scan.currency, "restaurant": scan.restaurant, "wines": wines, "pages": scan.pages ?? 0]
        guard let data = try? JSONSerialization.data(withJSONObject: body), var req = request("menu", method: "POST", body: data) else { return }
        req.setValue(installID, forHTTPHeaderField: "x-jero-device")
        req.timeoutInterval = 20
        Task.detached(priority: .background) {
            guard let (_, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return }
            for i in 0..<(scan.pages ?? 0) {
                guard let img = MenuStore.page(scan.id, i) else { continue }
                let k = min(1, 1600 / max(img.size.width, img.size.height))
                let size = CGSize(width: img.size.width * k, height: img.size.height * k)
                let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
                let small = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
                guard let jpeg = small.jpegData(compressionQuality: 0.6), jpeg.count < 900_000,
                      var r = request("menu/page", query: [URLQueryItem(name: "id", value: scan.id.uuidString), URLQueryItem(name: "n", value: String(i))],
                                      method: "POST", body: jpeg) else { continue }
                r.setValue("image/jpeg", forHTTPHeaderField: "content-type")
                r.setValue(installID, forHTTPHeaderField: "x-jero-device")
                r.timeoutInterval = 30
                _ = try? await URLSession.shared.data(for: r)
            }
        }
    }

    // MARK: shop prices searched for wine lists (owner, 8 Dec: every price found is kept for the next list)

    /// Prices already searched for these wines in shops of this region (EU, UK, US… or the list's currency), by wine key.
    static func shopPrices(keys: [String], region: String) async -> [String: (price: Double, currency: String, url: String?)] {
        guard !keys.isEmpty, let data = try? JSONSerialization.data(withJSONObject: ["region": region, "keys": keys]),
              var req = request("shopprices/lookup", method: "POST", body: data) else { return [:] }
        req.timeoutInterval = 6
        guard let (d, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let ps = o["prices"] as? [String: [String: Any]] else { return [:] }
        var out: [String: (price: Double, currency: String, url: String?)] = [:]
        for (k, v) in ps {
            guard let p = (v["price"] as? NSNumber)?.doubleValue, p > 0 else { continue }
            out[k] = (p, (v["currency"] as? String) ?? "", (v["url"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        return out
    }

    /// Keeps searched shop prices for everyone (and, in dollars, in the shared price list). Fire and forget.
    static func shareShopPrices(_ items: [[String: Any]], region: String) {
        guard !items.isEmpty, let data = try? JSONSerialization.data(withJSONObject: ["region": region, "items": items]),
              let req = request("shopprices", method: "POST", body: data) else { return }
        Task.detached(priority: .background) { _ = try? await URLSession.shared.data(for: req) }
    }

    /// The wine's key plus its color, so a white and a red of the same name never share a price.
    private static func cloudKey(_ w: WineIdentity) -> String { WineDB.key(w) + "|" + w.style.lowercased() }

    /// A price someone has already found for this wine.
    static func price(for w: WineIdentity) async -> PriceInfo? {
        guard let req = request("price", query: [URLQueryItem(name: "key", value: cloudKey(w))]) else { return nil }
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let usd = (o["usd"] as? NSNumber)?.doubleValue, usd > 0 else { return nil }
        let low = (o["low"] as? NSNumber)?.doubleValue ?? usd * 0.85, high = (o["high"] as? NSNumber)?.doubleValue ?? usd * 1.2
        let url = (o["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return PriceInfo(average: usd, low: low, high: high, currency: "USD", source: (o["source"] as? String) ?? "Estimate", url: url)
    }

    /// Adds (or improves) the shared entry. Fire and forget.
    static func share(_ w: WineIdentity, price p: PriceInfo) {
        guard p.currency == "USD" || p.currency.isEmpty, p.average > 0 else { return }
        let body: [String: Any] = ["key": cloudKey(w), "name": w.name, "producer": w.producer, "vintage": w.vintage,
                                   "usd": p.average, "low": p.low, "high": p.high, "source": p.source, "url": p.url ?? ""]
        guard let data = try? JSONSerialization.data(withJSONObject: body), let req = request("price", method: "POST", body: data) else { return }
        Task.detached(priority: .background) { _ = try? await URLSession.shared.data(for: req) }
    }

    /// Once per phone: every price this phone already knows goes into the shared list (sent slowly, a few at a time).
    static func seedOnce() async {
        guard isOn, !UserDefaults.standard.bool(forKey: "priceCloudSeeded"), UserDefaults.standard.bool(forKey: "jero.cellarColorFix2") else { return }
        let items = WineDB.shared.allEntries().compactMap { e -> (WineIdentity, PriceInfo)? in
            guard let p = e.price, p.source != "Estimate", p.currency == "USD" || p.currency.isEmpty else { return nil }
            return (e.identity, p)
        }
        for (w, p) in items.prefix(500) {
            share(w, price: p)
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        UserDefaults.standard.set(true, forKey: "priceCloudSeeded")
    }

    // MARK: wines (every scan is counted, and what Claude found out is kept so nobody pays for it twice)

    /// The wine's details as already found for a label with this signature (or this wine key).
    static func wine(sig: String?, key: String? = nil) async -> WineIdentity? {
        var q: [URLQueryItem] = []
        if let sig { q.append(URLQueryItem(name: "sig", value: sig)) } else if let key { q.append(URLQueryItem(name: "key", value: key)) } else { return nil }
        guard let req = request("wine", query: q),
              let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let j = o["json"] as? String,
              let w = try? JSONDecoder().decode(WineIdentity.self, from: Data(j.utf8)), !w.name.isEmpty else { return nil }
        return w
    }

    /// Every scanned wine's stored details (JSON strings), newest first: for `CloudWines`.
    static func exportWines() async -> [String]? {
        guard var req = request("wines/export", query: [URLQueryItem(name: "limit", value: "5000")]) else { return nil }
        req.timeoutInterval = 20
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let rows = o["rows"] as? [[String: Any]] else { return nil }
        return rows.compactMap { $0["json"] as? String }
    }

    /// Another vintage of this same wine that someone already checked online (its grapes are known), or nil.
    static func checkedSibling(of w: WineIdentity) async -> WineIdentity? {
        let base = WineDB.keyBase(w)
        guard !base.hasPrefix("|"), let req = request("wine", query: [URLQueryItem(name: "sib", value: base)]),
              let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let j = o["json"] as? String,
              let x = try? JSONDecoder().decode(WineIdentity.self, from: Data(j.utf8)), !x.grapes.isEmpty, x.vintage != w.vintage,
              w.style.isEmpty || x.style.isEmpty || w.style.lowercased() == x.style.lowercased() else { return nil }
        return x
    }

    /// Counts one more scan of this wine and keeps its details. Only the wine itself goes out: no photo, no name, no device or account.
    /// `count`: true only for the one call per scan (`WineDB.noteScan`); the same wine sent again after its check updates it without
    /// counting a second scan.
    static func shareWine(_ w: WineIdentity, sig: String? = nil, count: Bool = false) {
        guard w.found, !w.name.isEmpty, let json = (try? JSONEncoder().encode(w)).flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        var body: [String: Any] = ["key": WineDB.key(w), "json": json, "name": w.name, "producer": w.producer, "vintage": w.vintage,
                                   "region": w.region, "country": w.country, "style": w.style, "count": count]
        if let sig { body["sig"] = sig }
        guard let data = try? JSONSerialization.data(withJSONObject: body), var req = request("wine", method: "POST", body: data) else { return }
        // a counted scan carries the phone's random install number, so the server can count how many phones scan each day
        // (never linked to a person; the same number as the Claude allowance uses)
        if count { req.setValue(installID, forHTTPHeaderField: "x-jero-device") }
        Task.detached(priority: .background) { _ = try? await URLSession.shared.data(for: req) }
    }

    /// A label's visual fingerprint for the wine it turned out to be (`LabelPrint`). Anonymous: the wine's key and numbers only.
    /// Only when the owner of the phone switched on Settings > Share label photos (off by default): a small JPEG of the label, with the wine's key.
    static func sharePhoto(_ image: UIImage, for w: WineIdentity) {
        guard (UserDefaults.standard.object(forKey: "jero.sharePhotos") as? Bool ?? true), w.found, !w.name.isEmpty else { return }
        let key = WineDB.key(w)
        Task.detached(priority: .background) {
            let side = max(image.size.width, image.size.height)
            let k = min(1, 900 / max(1, side))
            let size = CGSize(width: image.size.width * k, height: image.size.height * k)
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
            let small = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            guard let jpeg = small.jpegData(compressionQuality: 0.6), jpeg.count < 400_000,
                  var req = request("photo", query: [URLQueryItem(name: "key", value: key)], method: "POST", body: jpeg) else { return }
            req.setValue("image/jpeg", forHTTPHeaderField: "content-type")
            req.setValue(installID, forHTTPHeaderField: "x-jero-device")
            req.timeoutInterval = 20
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    static func sharePrint(key: String, print: Data, revision: Int, count: Int) {
        let body: [String: Any] = ["key": key, "rev": revision, "dims": count, "vec": print.base64EncodedString()]
        guard let data = try? JSONSerialization.data(withJSONObject: body), let req = request("print", method: "POST", body: data) else { return }
        Task.detached(priority: .background) { _ = try? await URLSession.shared.data(for: req) }
    }

    /// TestFlight: the fingerprint checks GitHub made for recent scans (`FingerprintCheckView`). Raw rows; empty when unreachable.
    static func printChecks() async -> [[String: Any]] {
        guard let req = request("prints/checks", query: [URLQueryItem(name: "limit", value: "40")]),
              let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return obj["rows"] as? [[String: Any]] ?? []
    }

    /// A wine corrected by hand: the online wine list drops the wrong wine and gives its label signature, label fingerprints and
    /// fingerprint checks to the corrected one (worker `POST /wine/correct`), so the next scan of that label finds the right wine.
    /// A correction every phone takes in (see WineFixes): the wrong wine's key and the right wine.
    struct Fix { let id: Int; let from: String; let to: String; let wine: WineIdentity? }

    static func fixes(since: Int) async -> [Fix] {
        guard let req = request("wine/fixes", query: [URLQueryItem(name: "since", value: String(since))]),
              let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = o["fixes"] as? [[String: Any]] else { return [] }
        return list.compactMap { f in
            guard let id = (f["id"] as? NSNumber)?.intValue, let from = f["from"] as? String, let to = f["to"] as? String else { return nil }
            let w = (f["json"] as? String).flatMap { try? JSONDecoder().decode(WineIdentity.self, from: Data($0.utf8)) }
            return Fix(id: id, from: from, to: to, wine: w)
        }
    }

    static func correctWine(from oldKey: String, to newKey: String) {
        let body: [String: Any] = ["from": oldKey, "to": newKey]
        guard let data = try? JSONSerialization.data(withJSONObject: body), let req = request("wine/correct", method: "POST", body: data) else { return }
        Task.detached(priority: .background) { _ = try? await URLSession.shared.data(for: req) }
    }
}
