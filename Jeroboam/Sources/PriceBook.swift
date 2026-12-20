import Foundation

/// The shop price list (content/prices): about 70,000 wines with their average price across shops. Looked up by name words
/// and vintage when a bottle is scanned or typed in. Loaded the first time it is needed.
/// Where shop prices come from: the list keeps each wine's price by region (US, UK, EU, CH, CA, AU, NZ).
enum PriceRegion {
    static func of(currency c: String) -> String? {
        switch c.uppercased() {
        case "USD": return "US"
        case "GBP": return "UK"
        case "EUR": return "EU"
        case "CHF": return "CH"
        case "CAD": return "CA"
        case "AUD": return "AU"
        case "NZD": return "NZ"
        // the rest of Europe buys from European shops (owner, 20 Dec)
        case "SEK", "NOK", "DKK", "PLN", "CZK", "HUF", "RON", "BGN", "ISK": return "EU"
        default: return nil
        }
    }
    /// The region of the currency you use (it follows the country under About you).
    static var current: String? { of(currency: Currency.code) }

    /// Owner, 20 Dec: people in Europe see European shop prices and links (their own country's first); when the list only has a
    /// US price they get an estimate instead (wine costs less in Europe). Everyone else sees US shops.
    static let europe: Set<String> = ["UK", "EU", "CH"]
    static func isEurope(_ r: String?) -> Bool { r.map { europe.contains($0) } ?? false }
    /// The shop regions to look in, in order, for someone in region `r`.
    static func order(for r: String?) -> [String] {
        guard let r else { return ["US"] }
        if isEurope(r) { return [r] + ["UK", "EU", "CH"].filter { $0 != r } }
        return ["US"]
    }
    /// Whether a price kept earlier (on this phone or shared online) suits someone in region `r`: in Europe only European shop
    /// prices, estimates and what you paid; anywhere else, anything.
    static func suits(_ p: PriceInfo, _ r: String? = current) -> Bool {
        guard isEurope(r) else { return true }
        if p.isEstimate || p.source == "You paid" { return true }
        if let pr = p.region { return europe.contains(pr) }
        return ["Shops in the UK", "Shops in Europe", "Shops in Switzerland"].contains { p.source.hasPrefix($0) }
    }
    static func name(_ r: String) -> String {
        switch r {
        case "US": return "the US"
        case "UK": return "the UK"
        case "EU": return "Europe"
        case "CH": return "Switzerland"
        case "CA": return "Canada"
        case "AU": return "Australia"
        case "NZ": return "New Zealand"
        default: return r
        }
    }
}

final class PriceBook {
    static let shared = PriceBook()

    private struct Row {
        let usd: Double, low: Double, high: Double
        let vintage: String
        let size: Int
        let shops: Int
        let link: String
        /// the producer as the list has it (its words must be in the wine we price: another house's wine of the same place is not it)
        let maker: String
        let tokens: Set<String>
        let color: Int8      // 0 unknown, 1 red, 2 white, 3 rosé
        let detail: Detail?
        /// Prices by region, as the list has them: "UK:18.50:GBP:link|EU:22.00:EUR:" (empty link = the row's own link).
        var regional: Substring = ""
    }
    /// What the wine database knows about a bottle besides its price (only in the downloaded list).
    /// The list's grape field made readable: "Grenache^Cinsault;Cinsault;Rose Blend" (a shop's blend group, repeats, a style word)
    /// becomes Grenache, Cinsault. Kept as it is when it is already clean (its percents then still line up).
    static func cleanGrapes(_ field: String, percents: String) -> [String] {
        let raw = field.split(separator: ";").map(String.init)
        guard raw.contains(where: { $0.contains("^") }) || raw.contains(where: isStyleWord)
                || Set(raw.map { $0.lowercased() }).count < raw.count else { return raw }
        var out: [String] = [], seen = Set<String>()
        for part in raw.flatMap({ $0.split(separator: "^").map { $0.trimmingCharacters(in: .whitespaces) } }) where !part.isEmpty {
            let k = part.lowercased().replacingOccurrences(of: "cinsualt", with: "cinsault")
            if seen.insert(k).inserted { out.append(k == part.lowercased() ? part : "Cinsault") }
        }
        let real = out.filter { !isStyleWord($0) }
        return real.isEmpty ? out : real
    }
    private static func isStyleWord(_ g: String) -> Bool {
        let t = g.lowercased()
        return t == "blend" || t.hasSuffix(" blend") || t.hasPrefix("non-varietal") || t == "field blend"
    }

    struct Detail { let colour: String, country: String, region: String, appellation: String, grapes: [String], aromas: [String], score: Int?, scoreLink: String?, percents: [Int]
                    var critics: [String] = [], criticLinks: [String] = [], food: [String] = [], factID: String = "" }
    struct WineDetails { let colour: String, country: String, region: String, appellation: String, grapes: [String], aromas: [String], score: Int?, scoreLink: String?, percents: [Int]
                         var critics: [String] = [], criticLinks: [String] = [], food: [String] = [], funFact: String = "" }
    /// The list's fun facts, stored once each at the end of the file ('#fact<TAB>f12<TAB>text'); rows point at them by id.
    private var facts: [String: String] = [:]
    /// A fact about this wine or its winery ('f' ids). Facts about its place ('p') or grape ('g') are left out: they read as unrelated
    /// to the bottle (Burgundy's Gamay ban on a Saint-Aubin white); Claude or Gemini write one about the wine instead.
    private func fact(_ id: String) -> String { id.hasPrefix("f") ? facts[id] ?? "" : "" }
    private var rows: [Row] = []
    private var index: [String: [Int32]] = [:]
    private var labels = LabelMatcher()   // names a wine from its label text (LabelMatcher.swift)
    private let lock = NSLock()
    private var loaded = false

    private static let skip: Set<String> = ["wine", "wines", "the", "and", "des", "les", "del", "della", "domaine", "cuvee", "vintage"]

    static func tokens(_ s: String) -> Set<String> {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var out = Set<String>()
        var cur = ""
        for ch in folded {
            if ch.isLetter || ch.isNumber { cur.append(ch) }
            else { if cur.count >= 3 && !skip.contains(cur) && !(cur.count == 4 && Int(cur) != nil) { out.insert(cur) }; cur = "" }
        }
        if cur.count >= 3 && !skip.contains(cur) && !(cur.count == 4 && Int(cur) != nil) { out.insert(cur) }
        return out
    }

    /// A wine whose name is only short words ("EL", "Z") leaves nothing but the producer to match on, so any wine of the house would win
    /// (El Ixsir was priced as Ixsir Altitudes). For such names the shop page's address must contain the short word.
    static func shortNameWords(_ w: WineIdentity) -> [String] {
        guard tokens(w.name).subtracting(tokens(w.producer)).isEmpty else { return [] }
        let folded = w.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return folded.split { !$0.isLetter }.map(String.init).filter { $0.count <= 2 }
    }
    private static func linkHas(_ row: Row, _ words: [String]) -> Bool {
        if words.isEmpty { return true }
        let have = Set(row.link.lowercased().split { !$0.isLetter }.map(String.init))
        return words.allSatisfy { have.contains($0) }
    }

    // Words that name the color outright beat words that only suggest it (a "Rioja Reserva Blanco" is white even though Rioja is red country).
    private static let whiteSure: Set<String> = ["white", "blanc", "bianco", "blanco", "branco", "weiss", "weisswein", "blancs"]
    private static let redSure: Set<String> = ["red", "rouge", "rosso", "tinto", "rot", "rotwein", "tinta", "nero", "noir"]
    private static let roseSure: Set<String> = ["rose", "rosato", "rosado", "rosat"]
    private static let whiteHint: Set<String> = ["chardonnay", "riesling", "chenin", "viognier", "albarino", "gruner", "veltliner", "vermentino", "muscadet", "semillon", "gewurztraminer", "grigio", "gris", "verdejo", "fiano", "greco", "soave", "chablis", "sancerre", "muscat", "moscato", "trebbiano", "garganega", "cortese", "arneis", "godello", "assyrtiko", "marsanne", "roussanne", "sauternes", "meursault", "montrachet", "sauvignon"]
    private static let redHint: Set<String> = ["cabernet", "merlot", "syrah", "shiraz", "malbec", "nebbiolo", "sangiovese", "tempranillo", "zinfandel", "barolo", "barbaresco", "chianti", "brunello", "pomerol", "pauillac", "margaux", "medoc", "montepulciano", "primitivo", "mourvedre", "carmenere", "pinotage", "tannat", "aglianico", "amarone", "valpolicella", "priorat"]

    /// Quality-tier words: a different tier is a different wine.
    private static let topTierWords: Set<String> = ["gran", "grand", "grande", "premier", "superiore", "crianza", "joven", "selezione"]
    private static let tierWords: Set<String> = topTierWords.union(["reserva", "riserva", "reserve", "cru"])

    /// red (1) / white (2) / rosé (3) from the words of a name; 0 when it cannot tell.
    static func color(of text: String) -> Int8 {
        let t = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var words = Set<String>()
        var cur = ""
        for ch in t { if ch.isLetter { cur.append(ch) } else { if !cur.isEmpty { words.insert(cur) }; cur = "" } }
        if !cur.isEmpty { words.insert(cur) }
        if t.contains("blanc de") { return 2 }
        func pick(_ w: Set<String>, _ r: Set<String>, _ ro: Set<String>) -> Int8 {
            let hw = !words.isDisjoint(with: w), hr = !words.isDisjoint(with: r), hro = !words.isDisjoint(with: ro)
            if hro && !hw && !hr { return 3 }
            if hw && !hr && !hro { return 2 }
            if hr && !hw && !hro { return 1 }
            return 0
        }
        let sure = pick(whiteSure, redSure, roseSure)
        if sure != 0 { return sure }
        return pick(whiteHint, redHint, [])
    }
    /// The color the scanned wine is meant to be: the identified style first, then the words in its name.
    static func color(of w: WineIdentity) -> Int8 {
        let st = w.style.lowercased()
        if st.contains("ros") { return 3 }
        if st.contains("white") { return 2 }
        if st.contains("red") { return 1 }
        return color(of: w.producer + " " + w.name)
    }

    /// Strictest possible match: the same producer and name words (nothing missing, at most three extra), the same vintage, the same
    /// quality tier and a colour that does not disagree. Returns what the database knows, or nil when it is not certainly this bottle.
    func details(for w: WineIdentity) -> WineDetails? {
        loadIfNeeded()
        let q = Self.tokens(w.producer + " " + w.name)
        guard q.count >= 2, !rows.isEmpty, !Self.noRealProducer(w) else { return nil }
        let want = Int(w.vintage.trimmingCharacters(in: .whitespaces))
        let wineColor = Self.color(of: w)
        let qTier = q.intersection(Self.tierWords)
        let rare = q.compactMap { t in index[t].map { (t, $0) } }.sorted { $0.1.count < $1.1.count }.prefix(2)
        guard rare.count >= 1 else { return nil }
        let short = Self.shortNameWords(w)
        var seen = Set<Int32>()
        var best: [(extra: Int, row: Row, same: Bool)] = []
        for (_, posting) in rare where posting.count < 12_000 {
            for i in posting where seen.insert(i).inserted {
                let r = rows[Int(i)]
                guard let d = r.detail, q.isSubset(of: r.tokens), r.tokens.count - q.count <= 3, Self.linkHas(r, short),
                      Self.makerFits(r, q) else { continue }
                // the same wine of another vintage still tells grapes, place and aromas (the list shares them between vintages); its score is not used
                guard r.tokens.intersection(Self.tierWords) == qTier else { continue }
                let dc: Int8 = d.colour == "r" ? 1 : (d.colour == "w" ? 2 : (d.colour == "p" ? 3 : 0))
                if wineColor != 0, dc != 0, dc != wineColor { continue }
                best.append((r.tokens.count - q.count, r, Int(r.vintage) == want))
            }
        }
        // the same vintage first, then the cleanest name match
        guard let pick = best.min(by: { a, b in
            if a.same != b.same { return a.same }
            if a.extra != b.extra { return a.extra < b.extra }
            return a.row.detail?.score != nil && b.row.detail?.score == nil
        }), let top = pick.row.detail else { return nil }
        // every near-equal candidate must agree on the country, or it is not certainly this bottle
        let near = best.filter { $0.same == pick.same && $0.extra == pick.extra }.compactMap { $0.row.detail }
        if near.contains(where: { !$0.country.isEmpty && !top.country.isEmpty && $0.country != top.country }) { return nil }
        let scored = pick.same ? near.first { $0.score != nil } : nil
        return WineDetails(colour: top.colour, country: top.country, region: top.region, appellation: top.appellation, grapes: top.grapes,
                           aromas: top.aromas, score: pick.same ? (scored?.score ?? top.score) : nil, scoreLink: pick.same ? (scored?.scoreLink ?? top.scoreLink) : nil,
                           percents: top.percents,
                           critics: pick.same ? (scored?.critics ?? top.critics) : [], criticLinks: pick.same ? (scored?.criticLinks ?? top.criticLinks) : [],
                           food: top.food, funFact: fact(top.factID))
    }

    /// More than half of the list row's producer words are in the wine we look for (Château/Domaine…, "Ste" not counted).
    /// "Drink Washington State" named by its place (Wahluke Slope) took another winery's Wahluke Slope red and its shop link.
    private static func makerFits(_ r: Row, _ q: Set<String>) -> Bool {
        let m = tokens(r.maker).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise).subtracting(LabelMatcher.saints)
        return m.isEmpty || m.intersection(q).count * 2 > m.count
    }

    /// The producer is only a place ("Wahluke Slope" from Wahluke Slope, Washington) or missing: the list cannot tell which wine it is.
    private static func noRealProducer(_ w: WineIdentity) -> Bool {
        let all = tokens(w.producer)
        let p = all.subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        if p.isEmpty { return all.isEmpty || all.isSubset(of: LabelMatcher.noise) }
        // "Château Margaux" or "Columbia Winery" is a real house named after its place; a bare "Wahluke Slope" is only the place
        return all.isDisjoint(with: LabelMatcher.generic) && p.isSubset(of: tokens(w.region + " " + w.country))
    }

    /// Puts what the database knows over what the model guessed, when (and only when) it is certainly this bottle.
    func overlay(_ w: WineIdentity) -> WineIdentity {
        guard let d = details(for: w) else { return w }
        var o = w
        if !d.country.isEmpty { o.country = d.country }
        let place = [d.appellation, d.region].filter { !$0.isEmpty }
        if !place.isEmpty { o.region = place.count == 2 && !place[0].localizedCaseInsensitiveContains(place[1]) ? place.joined(separator: ", ") : place[0] }
        if !d.grapes.isEmpty { o.grapes = d.grapes; o.grapePercent = d.percents.count == d.grapes.count ? d.percents : nil }
        if !d.aromas.isEmpty { o.tastingNotes = Array(d.aromas.prefix(6)) }
        switch d.colour { case "r": o.style = "red"; case "w": o.style = "white"; case "p": o.style = "rose"; case "s": o.style = "sparkling"
                          case "o": o.style = "orange"; case "f": o.style = "fortified"; case "d": o.style = "sweet"; default: break }
        o.dbScore = d.score; o.dbScoreLink = d.scoreLink; o.confidence = "high"; o.fromDatabase = true
        o.dbCritics = d.critics.isEmpty ? nil : d.critics; o.dbCriticLinks = d.criticLinks.isEmpty ? nil : d.criticLinks
        // the list's food pairings and fun fact save the Claude call that would write them
        if o.food.isEmpty, !d.food.isEmpty { o.food = Array(d.food.prefix(4)) }
        if o.funFact.isEmpty, !d.funFact.isEmpty { o.funFact = d.funFact }
        return o
    }

    /// The downloaded wine list is loaded (so "not in the list" means something).
    var hasList: Bool { loadIfNeeded(); lock.lock(); defer { lock.unlock() }; return !rows.isEmpty }

    /// Reads the list and builds its search index now (in the background at launch), so the first scan does not wait for it.
    func warm() { loadIfNeeded() }

    /// Throws the loaded list away so the next lookup reads the newly downloaded file.
    func reload() {
        lock.lock(); defer { lock.unlock() }
        rows = []; index = [:]; facts = [:]; labels = LabelMatcher(); loaded = false
    }

    private func loadIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        // the list is not in the app (it would add 29 MB to the download): PriceUpdater fetches it, compressed, after install.
        // Until it arrives, lookups fall back to the shared online list and the estimate; reload() reads it once it is here.
        guard let url = PriceUpdater.downloaded
                ?? Bundle.main.url(forResource: "prices", withExtension: "tsv", subdirectory: "Prices"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { loaded = false; return }
        rows.reserveCapacity(200_000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if f.count == 3, f[0] == "#fact" { facts[f[1]] = f[2]; continue }
            guard f.count >= 8, let usd = Double(f[4]), usd > 0 else { continue }
            let toks = Self.tokens(f[0] + " " + f[1])
            guard !toks.isEmpty else { continue }
            let i = Int32(rows.count)
            var detail: Detail? = nil
            if f.count >= 17, !(f[9].isEmpty && f[10].isEmpty && f[11].isEmpty && f[13].isEmpty && (f.count < 22 || (f[20].isEmpty && f[21].isEmpty))) {
                detail = Detail(colour: f[9], country: f[10], region: f[11], appellation: f[12],
                                grapes: Self.cleanGrapes(f[13], percents: f.count > 17 ? f[17] : ""), aromas: f[14].split(separator: ";").map(String.init),
                                score: Int(f[15]), scoreLink: f[16].isEmpty ? nil : f[16],
                                percents: Self.cleanGrapes(f[13], percents: f.count > 17 ? f[17] : "") == f[13].split(separator: ";").map(String.init)
                                    ? (f.count > 17 ? f[17].split(separator: ";").compactMap { Int($0) } : []) : [],
                                critics: f.count > 18 ? f[18].split(separator: ";").map(String.init) : [],
                                criticLinks: f.count > 19 ? f[19].split(separator: ";", omittingEmptySubsequences: false).map(String.init) : [],
                                food: f.count > 20 ? f[20].split(separator: ";").map(String.init) : [],
                                factID: f.count > 21 ? f[21] : "")
            }
            rows.append(Row(usd: usd, low: Double(f[5]) ?? 0, high: Double(f[6]) ?? 0, vintage: f[2], size: Int(f[3]) ?? 750, shops: Int(f[7]) ?? 1, link: f.count > 8 ? f[8] : "", maker: f[1], tokens: toks, color: Self.color(of: f[0] + " " + f[1] + " " + (f.count > 8 ? f[8].replacingOccurrences(of: "-", with: " ") : "")), detail: detail,
                            regional: f.count > 22 ? Substring(f[22]) : ""))
            for t in toks { index[t, default: []].append(i) }
            labels.add(name: f[0], producer: f[1], place: f.count > 12 ? f[11] + " " + f[12] : "", appellation: f.count > 12 ? f[12] : "", row: i)
        }
    }

    /// The cheapest price for this wine in the list. Among the rows that match the name, the vintage decides first (the same
    /// year, else the closest year), then 750 ml, then the lowest price; the price shown is that cheapest shop's price and the
    /// link goes to the same shop.
    func price(for w: WineIdentity, region: String? = PriceRegion.current) -> PriceInfo? {
        loadIfNeeded()
        let q = Self.tokens(w.producer + " " + w.name)
        let wineColor = Self.color(of: w)
        guard !q.isEmpty, !rows.isEmpty, !Self.noRealProducer(w) else { return nil }
        let producerWords = Self.tokens(w.producer).subtracting(LabelMatcher.generic)
        // estate words (Cellar, Vineyard, Estate…) a shop may leave out do not count against a match
        let qc: Set<String> = { let c = q.subtracting(LabelMatcher.generic); return c.count >= 2 ? c : q }()
        let rare = q.compactMap { t in index[t].map { (t, $0) } }.sorted { $0.1.count < $1.1.count }.prefix(3)
        guard !rare.isEmpty else { return nil }
        let short = Self.shortNameWords(w)
        // the wine's own words (its name without the producer's): a shop row must have them, or it is another wine of the house
        // (Borgogno's Derthona was priced as their Barbera d'Alba, owner 2 Dec)
        let own = Self.tokens(w.name).subtracting(Self.tokens(w.producer)).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        var seen = Set<Int32>()
        var cands: [(score: Double, row: Row)] = []
        for (_, posting) in rare where posting.count < 12_000 {
            for i in posting where seen.insert(i).inserted {
                let r = rows[Int(i)]
                // the producer's own words must be there: classification words alone ("Premier Grand Cru Classé") fit many
                // châteaux (a misread "Château Nâteau" was priced as Château Canon)
                if !producerWords.isEmpty && producerWords.isDisjoint(with: r.tokens) { continue }
                if !Self.makerFits(r, q) { continue }
                if !own.isEmpty && own.intersection(r.tokens).count * 4 < own.count * 3 { continue }
                let matched = qc.intersection(r.tokens).count
                let coverage = Double(matched) / Double(qc.count)
                guard coverage >= 0.75, matched >= min(2, qc.count), Self.linkHas(r, short) else { continue }
                // a Reserva and a Gran Reserva (or a Grand Cru and a plain village wine) are different wines, whatever the price
                let qTier = q.intersection(Self.tierWords), rTier = r.tokens.intersection(Self.tierWords)
                if qTier.isEmpty ? !rTier.isDisjoint(with: Self.topTierWords) : qTier != rTier { continue }
                // a white and a red of the same name are different wines: never take the other color's price
                if wineColor != 0, r.color != 0, r.color != wineColor { continue }
                cands.append((coverage * 10 - Double(r.tokens.count - matched) * 0.15, r))
            }
        }
        guard let top = cands.map(\.score).max() else { return nil }
        // the best-matching names only (a different wine of the same house must not win on price)
        let pool = cands.filter { $0.score >= top - 0.35 }
        let want = Int(w.vintage.trimmingCharacters(in: .whitespaces))
        func gap(_ r: Row) -> Int {
            guard let want else { return 0 }
            guard let y = Int(r.vintage) else { return 40 }   // no vintage in the list: after any real year
            return abs(y - want)
        }
        /// A price per 750 ml bottle: a magnum or a 3 L bottle is divided down, a half bottle scaled up.
        // big bottles cost more per glass (a magnum of 904 2004 at £270 is not £135 a bottle): 15% off per 750 ml for them
        func per750(_ r: Row, _ v: Double) -> Double {
            guard r.size > 0 && abs(r.size - 750) > 60 else { return v }
            return v * 750 / Double(r.size) * (r.size > 750 ? 0.85 : 1)
        }
        func lowest(_ r: Row) -> Double { per750(r, r.low > 0 ? r.low : r.usd) }
        func sizeGap(_ r: Row) -> Double { r.size > 0 ? abs(log(Double(r.size) / 750)) : 0 }
        // 1) the same vintage, else the closest, a normal bottle counting as 3 years closer than a magnum or half bottle (a 750 ml
        //    of the year next door says more than a magnum of the year itself); 2) the size closest to 750 ml; 3) the cleanest
        //    name match; 4) the lowest price
        func distance(_ r: Row) -> Int { gap(r) + (sizeGap(r) > 0.2 ? 3 : 0) }
        guard let best = pool.min(by: { a, b in
            if distance(a.row) != distance(b.row) { return distance(a.row) < distance(b.row) }
            if abs(sizeGap(a.row) - sizeGap(b.row)) > 0.05 { return sizeGap(a.row) < sizeGap(b.row) }
            if abs(a.score - b.score) > 0.01 { return a.score > b.score }
            return lowest(a.row) < lowest(b.row)
        }) else { return nil }
        let r = best.row
        // shops near you (owner, 20 Dec): Europe -> European shops (your own country first), everyone else -> US shops
        if let (reg, local) = PriceRegion.order(for: region).lazy.compactMap({ g in Self.regionalPrice(r, g).map { (g, $0) } }).first {
            let region = reg
            var src = "Shops in " + PriceRegion.name(region)
            if let want, let y = Int(r.vintage), y != want { src += " · \(r.vintage) vintage" }
            let v = per750(r, local.price)
            return PriceInfo(average: v, low: v, high: v, currency: local.currency, source: src,
                             url: (local.link.isEmpty ? r.link : local.link).isEmpty ? nil : "https://" + (local.link.isEmpty ? r.link : local.link),
                             region: region)
        }
        // in Europe a price from shops elsewhere (mostly American, dearer) is not shown: the estimate for Europe is used instead
        if PriceRegion.isEurope(region) { return nil }
        var src = r.shops > 1 ? "Cheapest of \(r.shops) shops" : "Shop price"
        if let want, let y = Int(r.vintage), y != want { src += " · \(r.vintage) vintage" }
        if r.size > 0 && abs(r.size - 750) > 60 {
            let l = Double(r.size) / 1000
            src += " · \(l == l.rounded() ? String(Int(l)) : String(format: "%.1f", l)) L bottle, per 750 ml"
        }
        // only shops elsewhere: say where they are (an American shop price is not what a bottle costs in Europe)
        let away = Self.regions(r)
        if let region, !away.isEmpty, !away.contains(region) { src += " · " + away.map(PriceRegion.name).joined(separator: ", ") }
        return PriceInfo(average: lowest(r), low: lowest(r), high: max(per750(r, r.high), lowest(r)), currency: "USD",
                         source: src, url: r.link.isEmpty ? nil : "https://" + r.link, region: away.count == 1 ? away[0] : nil)
    }

    private static func regionalPrice(_ r: Row, _ region: String) -> (price: Double, currency: String, link: String)? {
        for part in r.regional.split(separator: "|") {
            let f = part.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
            guard f.count >= 3, f[0] == region, let v = Double(f[1]), v > 0 else { continue }
            return (v, String(f[2]), f.count > 3 ? String(f[3]) : "")
        }
        return nil
    }
    private static func regions(_ r: Row) -> [String] {
        r.regional.split(separator: "|").compactMap { $0.split(separator: ":").first.map(String.init) }
    }

    /// Whether the list knows this producer: every real word of its name (not Château/Domaine…, not places) is a word the list's
    /// producers use. A misread name ("Nâteau") is unknown; so is a small producer the list doesn't carry (then the photo decides).
    /// Before the list has been downloaded every producer counts as known.
    func knowsProducer(_ producer: String) -> Bool {
        loadIfNeeded()
        guard !rows.isEmpty else { return true }
        let words = PriceBook.tokens(producer).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        return !words.isEmpty && labels.knowsMaker(words)
    }

    /// How many wines of this producer our list has (see LabelMatcher.rangeSize).
    func producerRange(_ producer: String) -> Int { loadIfNeeded(); return labels.rangeSize(producer) }

    /// The wine a label names, found in the list from the label's text alone (no Claude call), with what the list knows about it.
    /// nil when the list does not have it or the label could be two of its wines.
    func wine(fromLabel lines: [String]) -> WineIdentity? {
        loadIfNeeded()
        guard !rows.isEmpty, let m = labels.match(lines: lines), !labelDisagrees(m, lines: lines) else { return nil }
        let id = identity(of: m, lines: lines)
        // a producer that is only a landscape word ("The Valley") is on every Napa Valley / Walla Walla Valley label: never settles it
        let core = Self.tokens(id.producer).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        if !core.isEmpty, core.isSubset(of: Self.landscapeWords) { return nil }
        if Self.otherEstate(id, lines: lines) || Self.otherAppellation(id, lines: lines) || Self.bottlerOnly(id, lines: lines) { return nil }
        if Self.initialsMissing(id.name, label: lines.joined(separator: " ")) { return nil }   // "V.V." not on this label
        if Self.disputedPlace(id, lines: lines) { return nil }                                // Palestine / Israel: Gemini decides
        var out = id
        out.name = WineRecognizer.chateauName(id)   // "2e Grand Cru classé Saint-Estèphe AC" is Cos d'Estournel's own wine
        return out
    }

    private static func foldWords(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The label names an estate ("Château La Fleur-Pétrus") that is not the list wine's: a négociant's generic "Pomerol" from
    /// Jean-Pierre Moueix (whose name is in the small print) is not it.
    static func otherEstate(_ w: WineIdentity, lines: [String]) -> Bool {
        let mine = Set(foldWords(w.producer + " " + w.name))
        let small: Set<String> = ["la", "le", "les", "l", "d", "de", "du", "des", "et", "a", "au", "aux"]
        for l in lines {
            let ws = foldWords(l)
            for (i, word) in ws.enumerated() where word == "chateau" || word == "domaine" || word == "clos" {
                // the estate's first real word after Château/Domaine ("Mis en bouteille au château" names none)
                guard let first = ws.dropFirst(i + 1).first(where: { !small.contains($0) && $0.count >= 3 }) else { continue }
                if ["proprietaire", "proprietaires", "mis", "mise", "par", "bouteille", "france", "gironde", "bordeaux", "viticole", "familial", "familiale"].contains(first) { continue }
                if !mine.contains(first) { return true }
            }
        }
        return false
    }

    /// A wine named only by its appellation ("Pomerol") whose producer is printed only as the bottler or négociant ("mis en
    /// bouteilles par Jean-Pierre Moueix" on a Château La Fleur-Pétrus label, whose "Château" the camera misread): not settled here.
    static func bottlerOnly(_ w: WineIdentity, lines: [String]) -> Bool {
        let place = Set(foldWords(w.region + " " + w.country))
        let own = foldWords(w.name).filter { $0.count >= 3 && Int($0) == nil && !place.contains($0) }
        guard own.isEmpty else { return false }
        let maker = Set(foldWords(w.producer).filter { $0.count >= 3 })
        guard !maker.isEmpty else { return false }
        let marks = ["par ", "negociant", "bottled by", "bottled for", "mis en bouteille", "distribu", "imported", "selected by", "eleve par"]
        let homes = lines.filter { !maker.isDisjoint(with: foldWords($0)) }
        guard !homes.isEmpty else { return false }
        return homes.allSatisfy { l in
            let f = " " + foldWords(l).joined(separator: " ") + " "
            return marks.contains { f.contains(" " + $0) }
        }
    }

    /// "Appellation Vosne-Romanée Contrôlée" printed, and the list wine is from another appellation (Arnaud Baillot's Vosne-Romanée
    /// matched a list row "Arnaud Chassagne-Montrachet").
    static func otherAppellation(_ w: WineIdentity, lines: [String]) -> Bool {
        let mine = Set(foldWords(w.region + " " + w.name))
        guard !mine.isEmpty else { return false }
        let filler: Set<String> = ["d", "de", "du", "origine", "protegee", "controlee", "controllata", "garantita", "appellation"]
        for l in lines {
            let ws = foldWords(l)
            guard let a = ws.firstIndex(of: "appellation"), let c = ws.lastIndex(where: { $0.hasPrefix("control") || $0 == "protegee" }), c > a + 1 else { continue }
            let named = ws[(a + 1)..<c].filter { !filler.contains($0) && $0.count >= 3 }
            if !named.isEmpty, !Set(named).isSubset(of: mine) { return true }
        }
        return false
    }

    /// Words a producer's name can be made only of when it is really just a place or a landscape.
    private static let landscapeWords: Set<String> = ["valley", "hills", "hill", "river", "creek", "ridge", "mountain", "mountains", "coast",
        "island", "lake", "bay", "vale", "slope", "springs", "canyon", "flats", "station", "napa", "sonoma",
        // places that name American wine areas (a label printing "Willamette Valley" is not "Willamette Valley Vineyards")
        "willamette", "chehalem", "dundee", "yamhill", "carlton", "eola", "amity", "mcminnville", "ribbon", "umpqua", "rogue", "applegate",
        "columbia", "yakima", "walla", "carneros", "russian", "anderson", "alexander", "dry", "paso", "robles", "edna", "lodi", "livermore",
        "monterey", "santa", "barbara", "ynez", "lucia", "highlands", "mendocino", "finger", "lakes", "hood", "oregon", "washington",
        "california", "central", "coast", "north", "south", "oakville", "rutherford", "stags", "leap", "howell", "spring", "diamond"]

    /// Grape names a label may print in large letters (synonyms share a key).
    private static let printableGrapes: [String: String] = [
        "pinot noir": "pinot noir", "spatburgunder": "pinot noir", "chardonnay": "chardonnay", "cabernet sauvignon": "cabernet sauvignon",
        "merlot": "merlot", "syrah": "syrah", "shiraz": "syrah", "sauvignon blanc": "sauvignon blanc", "riesling": "riesling",
        "malbec": "malbec", "tempranillo": "tempranillo", "sangiovese": "sangiovese", "nebbiolo": "nebbiolo", "grenache": "grenache",
        "garnacha": "grenache", "zinfandel": "zinfandel", "primitivo": "zinfandel", "pinot grigio": "pinot gris", "pinot gris": "pinot gris",
        "chenin blanc": "chenin blanc", "viognier": "viognier", "gamay": "gamay", "carmenere": "carmenere", "cabernet franc": "cabernet franc",
        "gewurztraminer": "gewurztraminer", "gruner veltliner": "gruner veltliner", "albarino": "albarino", "pinotage": "pinotage",
    ]
    private static func foldText(_ s: String) -> String {
        " " + s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .map { $0.isLetter ? $0 : " " }.reduce(into: "") { $0.append($1) }.split(separator: " ").joined(separator: " ") + " "
    }
    private static func grapeKeys(_ text: String) -> Set<String> {
        let t = foldText(text)
        var out = Set<String>()
        for (name, key) in printableGrapes where t.contains(" " + name + " ") { out.insert(key) }
        // "Sauvignon Blanc" also contains no "pinot"; but "Cabernet Sauvignon" must not count as Sauvignon Blanc and vice versa
        return out
    }

    /// The label disagrees with this list wine: it says another colour ("Bourgogne BLANC… White Burgundy" is not a red; "Pinot Noir
    /// RED Burgundy" is not a white) or prints a grape the wine is not made from. Then the list pick is not used (Claude decides).
    private func labelDisagrees(_ m: LabelMatcher.Wine, lines: [String]) -> Bool {
        let text = lines.joined(separator: " ")
        let r = rows[Int(m.row)]
        var rc = r.color
        if let d = r.detail { switch d.colour { case "r": rc = 1; case "w": rc = 2; case "p": rc = 3; default: break } }
        let lc = Self.labelColor(text)
        if lc != 0, rc != 0, lc != rc { return true }
        // the label prints no colour and the list holds this wine in another colour too (Chave Hermitage Rouge / Blanc): a list row cannot
        // say which one the bottle is, so Vision and Claude (who see the photo) decide
        if lc == 0, rc != 0 {
            for t in labels.colourTwins(of: m) {
                let tr = rows[Int(t.row)]
                var tc = tr.color
                if let d = tr.detail { switch d.colour { case "r": tc = 1; case "w": tc = 2; case "p": tc = 3; default: break } }
                if tc != 0, tc != rc { return true }
            }
        }
        if Self.nameClashes(m.name, label: text) { return true }
        if let d = r.detail, !d.grapes.isEmpty {
            let printed = Self.grapeKeys(text)
            let mine = Self.grapeKeys(d.grapes.joined(separator: " , "))
            if !printed.isEmpty, !mine.isEmpty, printed.isDisjoint(with: mine) { return true }
        }
        return false
    }

    /// The wine's name is ruled out by the label: (1) a word of its name is printed only inside a longer hyphenated place
    /// ("Chambertin" only in GEVREY-Chambertin, "Musigny" only in CHAMBOLLE-Musigny): Chambertin Grand Cru is not a Gevrey-Chambertin,
    /// Musigny is not a Bonnes-Mares; (2) the label says Premier Cru and the name Grand Cru, or the other way round.
    /// Initials in the wine's name ("V.V.", "S.S.") that the label does not print, neither as initials nor spelled out
    /// ("Vecchie Vigne", "Vieilles Vignes"): another cuvée of the producer. Le Ragnaie V.V. is not the plain Le Ragnaie Brunello.
    static func initialsMissing(_ name: String, label: String) -> Bool {
        func groups(_ t: String) -> Set<String> {
            guard let re = try? NSRegularExpression(pattern: "(?<![A-Za-z])(?:[A-Za-z]\\.\\s?){2,4}") else { return [] }
            let ns = t as NSString
            return Set(re.matches(in: t, range: NSRange(location: 0, length: ns.length)).map {
                ns.substring(with: $0.range).lowercased().filter(\.isLetter)
            })
        }
        let need = groups(name).filter { $0.count >= 2 }
        guard !need.isEmpty else { return false }
        let fold = label.folding(options: [.diacriticInsensitive], locale: nil)
        let all = fold.lowercased().split { !$0.isLetter }.map(String.init)
        let have = groups(fold).union(all)            // "V.V." or "VV" printed
        let words = all.filter { $0.count >= 3 }
        for g in need where !have.contains(g) {
            let n = g.count
            let spelled = words.count >= n && (0...(words.count - n)).contains { i in
                String(words[i..<(i + n)].compactMap(\.first)) == g
            }
            if !spelled { return true }
        }
        return false
    }

    /// Words that mark a Palestinian wine on its label or in its producer's name (owner, 4 Dec: never file them under Israel).
    static let palestineWords: Set<String> = ["palestine", "palestinian", "palestina", "taybeh", "cremisan", "philokalia",
        "bethlehem", "ramallah", "hebron", "jericho", "jenin", "nablus", "beit", "jala"]

    /// The label (or the wine's producer) is Palestinian.
    static func palestinian(lines: [String], producer: String = "") -> Bool {
        let t = tokens(lines.joined(separator: " ") + " " + producer)
        let f = lines.joined(separator: " ").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return !t.isDisjoint(with: palestineWords.subtracting(["beit", "jala"])) || f.contains("west bank") || f.contains("beit jala")
    }

    /// A list or remembered wine from Israel or Palestine that this label doesn't clearly name is not trusted: a Palestinian label
    /// is never an Israeli wine (Taybeh's Nadim became 1848 Winery, Galilee), and a wine of either needs its whole producer printed.
    /// The scan then goes to Gemini (with Google Search), which names the right winery.
    static func disputedPlace(_ w: WineIdentity, lines: [String]) -> Bool {
        let country = w.country.lowercased()
        let label = tokens(lines.joined(separator: " "))
        if palestinian(lines: lines), !country.contains("palestin") { return true }
        guard country.contains("israel") || country.contains("palestin") || w.region.lowercased().contains("galilee")
                || w.region.lowercased().contains("golan") || w.region.lowercased().contains("judea") else { return false }
        let own = tokens(w.producer).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        return own.isEmpty || !own.isSubset(of: label)
    }

    static func nameClashes(_ name: String, label: String) -> Bool {
        func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        // Burgundy villages joined to their famous vineyard: the camera often drops the hyphen ("Chambolle Musigny")
        func join(_ t: String) -> String {
            var t = t
            for v in ["gevrey", "chambolle", "morey", "vosne", "nuits", "puligny", "chassagne", "aloxe", "pernand", "savigny", "flagey", "auxey", "blagny"] {
                t = t.replacingOccurrences(of: v + " ", with: v + "-")
            }
            return t
        }
        let l = join(fold(label)), n = join(fold(name))
        func compounds(_ t: String) -> Set<String> {
            guard let re = try? NSRegularExpression(pattern: "[a-z]+(?:[-‑][a-z]+)+") else { return [] }
            let ns = t as NSString
            return Set(re.matches(in: t, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range).replacingOccurrences(of: "‑", with: "-") })
        }
        let lc = compounds(l), nc = compounds(n)
        var loose = l
        for c in lc { loose = loose.replacingOccurrences(of: c, with: " ") }
        let looseWords = Set(loose.split { !$0.isLetter }.map(String.init))
        var nameLoose = n
        for c in nc { nameLoose = nameLoose.replacingOccurrences(of: c, with: " ") }
        for w in Set(nameLoose.split { !$0.isLetter }.map(String.init)) where w.count >= 5 && !looseWords.contains(w) {
            // the word is on the label only as part of a compound the name doesn't have
            if lc.contains(where: { $0.split(separator: "-").contains(Substring(w)) && !nc.contains($0) }) { return true }
        }
        let lPremier = l.contains("premier cru") || l.contains("1er cru"), lGrand = l.contains("grand cru")
        let nPremier = n.contains("premier cru") || n.contains("1er cru"), nGrand = n.contains("grand cru")
        if lPremier && !lGrand && nGrand && !nPremier { return true }
        if lGrand && !lPremier && nPremier && !nGrand { return true }
        return false
    }

    /// The colour a label states outright (white/blanc/bianco…, red/rouge/rosso…, rosé…), never guessed from grape names; 0 if none
    /// or both ("Blanc de Noirs" counts as white).
    static func labelColor(_ text: String) -> Int8 {
        let t = foldText(text)
        if t.contains(" blanc de ") { return 2 }
        let words = Set(t.split(separator: " ").map(String.init))
        let w = !words.isDisjoint(with: whiteSure), r = !words.isDisjoint(with: redSure.subtracting(["noir", "nero"])), p = !words.isDisjoint(with: roseSure)
        if w && !r && !p { return 2 }
        if r && !w && !p { return 1 }
        if p && !w && !r { return 3 }
        return 0
    }

    /// Up to 10 wines of the list this label might be (sent to Claude as a help, never as the answer).
    /// The label itself rules this remembered wine out (see LabelMatcher.contradicts). Works before the list is loaded.
    func contradicts(_ w: WineIdentity, lines: [String]) -> Bool {
        if labels.contradicts(producer: w.producer, name: w.name, lines: lines) { return true }
        let label = Self.tokens(lines.joined(separator: " "))
        // a producer that is only a place ("Sancerre", for three different Sancerre labels) is nobody's wine
        if !w.producer.isEmpty, Self.noRealProducer(w) { return true }
        // a remembered wine of this producer whose own name is not on this label is another wine (Domaine Louis Latour Grand Cru
        // for a Corton label): the label must print the wine's own words, or - for a name of classification words only - its place
        let nameWords = Self.tokens(w.name).subtracting(Self.tokens(w.producer)).subtracting(LabelMatcher.nameGeneric)
            .subtracting(LabelMatcher.linking).subtracting(LabelMatcher.noise)
        let strong = nameWords.subtracting(LabelMatcher.weak)
        if !strong.isEmpty {
            if !strong.isSubset(of: label) { return true }
        } else if let first = w.region.split(separator: ",").first {
            let place = Self.tokens(String(first)).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
            if !place.isEmpty, place.isDisjoint(with: label) { return true }
        }
        if Self.nameClashes(w.name, label: lines.joined(separator: " ")) { return true }
        if Self.initialsMissing(w.name, label: lines.joined(separator: " ")) { return true }
        if Self.disputedPlace(w, lines: lines) { return true }
        // a remembered wine of another colour than the label states (a Bourgogne Blanc remembered as a red) is not used
        let lc = Self.labelColor(lines.joined(separator: " ")), wc = Self.color(of: w)
        return lc != 0 && wc != 0 && lc != wc
    }

    /// Words for the camera's second read of this label (see LabelMatcher.hints); empty before the list is loaded.
    func ocrHints(lines: [String]) -> [String] {
        loadIfNeeded()
        return rows.isEmpty ? [] : labels.hints(lines: lines)
    }

    /// Label words that look like camera misreads ("resene" -> "reserve"); empty before the list is loaded.
    func misreads(lines: [String]) -> [String: String] {
        rows.isEmpty ? [:] : labels.misreads(lines: lines)
    }

    func shortlist(lines: [String]) -> [LabelMatcher.Wine] {
        loadIfNeeded()
        return rows.isEmpty ? [] : labels.shortlist(lines: lines)
    }

    /// The shortlisted wine Claude picked, if the label supports it (else nil: Claude's own answer stands).
    func wine(fromPick m: LabelMatcher.Wine, lines: [String]) -> WineIdentity? {
        guard labels.supports(m, lines: lines), !labelDisagrees(m, lines: lines) else { return nil }
        return identity(of: m, lines: lines)
    }

    private func identity(of m: LabelMatcher.Wine, lines: [String]) -> WineIdentity {
        var w = WineIdentity.empty
        w.found = true; w.confidence = "high"; w.fromDatabase = true
        let house = LabelMatcher.fullMaker(m)
        w.producer = house
        let named = house == m.maker ? m : LabelMatcher.Wine(producer: m.producer, own: m.own, place: m.place, name: m.name, maker: house, row: m.row, placeNamed: m.placeNamed)
        w.name = LabelMatcher.displayName(named)
        w.vintage = LabelMatcher.vintage(lines)
        let r = rows[Int(m.row)]
        if let d = r.detail {
            w.food = Array(d.food.prefix(4)); w.funFact = fact(d.factID)
            if !d.country.isEmpty { w.country = d.country }
            let place = [d.appellation, d.region].filter { !$0.isEmpty }
            if !place.isEmpty { w.region = place.count == 2 && !place[0].localizedCaseInsensitiveContains(place[1]) ? place.joined(separator: ", ") : place[0] }
            w.grapes = d.grapes; w.grapePercent = d.percents.count == d.grapes.count && !d.grapes.isEmpty ? d.percents : nil
            w.tastingNotes = Array(d.aromas.prefix(6))
            switch d.colour { case "r": w.style = "red"; case "w": w.style = "white"; case "p": w.style = "rose"; case "s": w.style = "sparkling"
                              case "o": w.style = "orange"; case "f": w.style = "fortified"; case "d": w.style = "sweet"; default: break }
        }
        if w.style.isEmpty { w.style = ["", "red", "white", "rose"][Int(r.color)] }
        // the label says rosé (or rosato, rosado): a shop that filed it as red is wrong
        let printed = PriceBook.tokens(lines.joined(separator: " "))
        if w.style == "red", !printed.isDisjoint(with: ["rose", "rosato", "rosado", "rosat"]) { w.style = "rose" }
        // a better-matching row of the same wine (its vintage, its critic scores) when there is one
        let o = overlay(w)
        if o.fromDatabase == true { w.dbScore = o.dbScore; w.dbScoreLink = o.dbScoreLink; w.dbCritics = o.dbCritics; w.dbCriticLinks = o.dbCriticLinks }
        // without grapes it is not settled: the usual check runs after it is shown
        if w.grapes.isEmpty { w.fromDatabase = nil }
        return w
    }
}
