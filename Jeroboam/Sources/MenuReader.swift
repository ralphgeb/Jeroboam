import SwiftUI
import Vision
import PhotosUI

// MARK: - Model

/// One wine read from a restaurant's wine list: what the list says (name, prices) and what we know about it.
struct MenuWine: Codable, Identifiable, Hashable {
    var id = UUID()
    var wine: WineIdentity
    /// Prices printed on the list, in the list's currency (0 when not given).
    var glass: Double = 0
    var bottle: Double = 0
    /// What the bottle costs in a shop, in the list's currency: from our wine list when we know it, else an estimate.
    var shop: Double = 0
    var shopFromList = false
    /// The wine was found in our own wine list (grapes, region and price are the list's).
    var known = false
    /// The heading it was listed under ("Burgundy", "By the glass"…), when there was one.
    var section: String = ""

    static func == (a: MenuWine, b: MenuWine) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// The price the list charges for a bottle; a glass-only wine counts five glasses.
    var bottleEquivalent: Double { bottle > 0 ? bottle : glass * 5 }
    /// List price over shop price (3 = three times the shop price). Nil when either is unknown.
    var markup: Double? {
        guard shop > 0, bottleEquivalent > 0 else { return nil }
        return bottleEquivalent / shop
    }
    var title: String { wine.name.isEmpty ? wine.producer : wine.name }
    var subtitle: String {
        var parts: [String] = []
        if !wine.producer.isEmpty, wine.producer != title { parts.append(wine.producer) }
        if !wine.vintage.isEmpty { parts.append(wine.vintage) }
        let place = wine.region.isEmpty ? wine.country : wine.region
        if !place.isEmpty { parts.append(place) }
        return parts.joined(separator: " · ")
    }
}

/// A photographed wine list.
struct MenuScan: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var restaurant: String = ""
    var currency: String = "USD"
    var thumb: Data? = nil
    var wines: [MenuWine] = []
    /// What reading it cost (Gemini), in dollars.
    var costUSD: Double = 0

    static func == (a: MenuScan, b: MenuScan) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
    var title: String { restaurant.isEmpty ? "Wine list" : restaurant }
}

/// The last 20 wine lists, kept on the phone.
@Observable final class MenuStore {
    static let shared = MenuStore()
    private(set) var scans: [MenuScan] = []
    private var url: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("winelists.json") }
    init() {
        if let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode([MenuScan].self, from: d) { scans = s }
    }
    func add(_ s: MenuScan) { scans.insert(s, at: 0); scans = Array(scans.prefix(20)); save() }
    func remove(_ s: MenuScan) { scans.removeAll { $0.id == s.id }; save() }
    private func save() { if let d = try? JSONEncoder().encode(scans) { try? d.write(to: url, options: .atomic) } }
}

// MARK: - Reading

enum MenuReader {
    enum Stage: Int { case reading, sorting, matching, choosing }

    /// The list's text, row by row in reading order. Words side by side on one line stay together; a wide gap (a second column)
    /// is marked with " || " so the two columns can be told apart.
    static func lines(_ image: UIImage) async -> [String] {
        guard let cg = image.cgImage else { return [] }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        return await Task.detached(priority: .userInitiated) { () -> [String] in
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["en-US", "fr-FR", "it-IT", "es-ES", "de-DE", "pt-BR"]
            req.minimumTextHeight = 0.008
            let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
            do { try handler.perform([req]) } catch { return [] }
            let obs = (req.results ?? []).compactMap { o -> (CGRect, String)? in
                guard let s = o.topCandidates(1).first?.string, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return (o.boundingBox, s)
            }
            // rows: boxes whose vertical middles are close (Vision's y runs bottom to top)
            var rows: [[(CGRect, String)]] = []
            for o in obs.sorted(by: { $0.0.midY > $1.0.midY }) {
                if let last = rows.last, let ref = last.first,
                   abs(ref.0.midY - o.0.midY) < min(ref.0.height, o.0.height) * 0.6 {
                    rows[rows.count - 1].append(o)
                } else {
                    rows.append([o])
                }
            }
            return rows.map { row in
                let sorted = row.sorted { $0.0.minX < $1.0.minX }
                var out = ""
                var lastX: CGFloat? = nil
                for (box, s) in sorted {
                    if let x = lastX { out += (box.minX - x > 0.22) ? " || " : "  " }
                    out += s
                    lastX = box.maxX
                }
                return out
            }
        }.value
    }

    /// The list's lines cut into pieces Gemini can take at once (the worker takes 12,000 characters with the instructions).
    static func chunks(_ lines: [String], size: Int = 8_500) -> [[String]] {
        var out: [[String]] = [[]]
        var n = 0
        for l in lines {
            if n + l.count > size, !(out.last ?? []).isEmpty { out.append([]); n = 0 }
            out[out.count - 1].append(l); n += l.count + 1
        }
        return out.filter { !$0.isEmpty }
    }

    static func prompt(_ lines: [String], currency: String) -> String {
        """
        These lines were read by a phone camera from a restaurant's wine list (OCR, so a few letters may be wrong; " || " separates \
        two columns side by side). Turn it into a list of the wines on it. Ignore food, cocktails, beer, spirits and soft drinks.
        Answer with ONE JSON object, no other text:
        {"r":"restaurant name if printed, else empty","c":"ISO currency of the prices (guess from symbols, else \(currency))",
         "w":[[name, producer, vintage, colour, glass_price, bottle_price, grapes, region, country, shop_price, section], ...]}
        For each wine: name = the wine's own name or appellation (fix obvious OCR slips, e.g. "Chab1is" -> "Chablis"); producer = the \
        winery or empty; vintage = year or ""; colour = one of red, white, rose, sparkling, sweet, fortified, orange; glass_price and \
        bottle_price = numbers printed on the list (0 when not given; a carafe or half bottle is not a bottle); grapes = main grapes \
        joined with "/" (what the wine is usually made from when not printed); region and country; shop_price = what a 750 ml bottle \
        of this wine (this vintage) usually costs in a wine shop, in the list's currency, your best estimate; section = the heading \
        it was listed under, or "".
        Keep the order of the list. Never invent wines that are not on it.

        \(lines.joined(separator: "\n"))
        """
    }

    /// Reads the photos into a wine list, telling `stage` how far it got.
    static func read(_ images: [UIImage], stage: @escaping @MainActor (Stage) -> Void) async -> MenuScan? {
        ScanClock.shared.start()
        let spentBefore = DailyBudget.spent
        var t = Date()
        var all: [String] = []
        for img in images { all += await lines(img) }
        ScanClock.shared.add("Read the list on the phone (\(all.count) lines)", since: t)
        guard all.count >= 2 else { return nil }
        await stage(.sorting)

        t = Date()
        let local = Currency.code
        let parts = chunks(all)
        var answers: [[String: Any]] = []
        await withTaskGroup(of: [String: Any]?.self) { group in
            for (i, p) in parts.enumerated() {
                group.addTask {
                    await WineRecognizer.geminiJSON(prompt: prompt(p, currency: local), search: false,
                                                    what: parts.count > 1 ? "wine list, part \(i + 1)" : "wine list")
                }
            }
            for await a in group { if let a { answers.append(a) } }
        }
        ScanClock.shared.add("Gemini sorted the list (\(parts.count) call\(parts.count == 1 ? "" : "s"))", since: t)
        guard !answers.isEmpty else { return nil }
        await stage(.matching)

        t = Date()
        var scan = MenuScan()
        scan.restaurant = answers.compactMap { ($0["r"] as? String)?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let cur = answers.compactMap { ($0["c"] as? String)?.uppercased() }.first { $0.count == 3 } ?? local
        scan.currency = Currency.rate(cur) != nil ? cur : local
        var seen = Set<String>()
        for a in answers {
            for row in (a["w"] as? [[Any]]) ?? [] {
                guard var m = wine(from: row, currency: scan.currency) else { continue }
                let key = (m.wine.producer + "|" + m.wine.name + "|" + m.wine.vintage + "|\(m.bottle)|\(m.glass)").lowercased()
                guard seen.insert(key).inserted else { continue }
                enrich(&m, currency: scan.currency)
                scan.wines.append(m)
            }
        }
        let known = scan.wines.filter(\.known).count
        ScanClock.shared.add("Our wine list knew \(known) of \(scan.wines.count)", since: t)
        guard !scan.wines.isEmpty else { return nil }
        await stage(.choosing)
        scan.costUSD = max(0, DailyBudget.spent - spentBefore)
        if let first = images.first { scan.thumb = small(first, side: 420) }
        ScanClock.shared.finish(wine: "Wine list: " + scan.title + " (\(scan.wines.count) wines)")
        return scan
    }

    private static func num(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s.filter { $0.isNumber || $0 == "." }) ?? 0 }
        return 0
    }
    private static func str(_ v: Any?) -> String {
        if let s = v as? String { return s.trimmingCharacters(in: .whitespaces) }
        if let i = v as? Int { return String(i) }
        return ""
    }

    static func wine(from row: [Any], currency: String) -> MenuWine? {
        func at(_ i: Int) -> Any? { i < row.count ? row[i] : nil }
        let name = str(at(0)), producer = str(at(1))
        guard !(name.isEmpty && producer.isEmpty) else { return nil }
        var w = WineIdentity.empty
        w.found = true
        w.name = name
        w.producer = producer
        let v = str(at(2))
        w.vintage = v.count == 4 && Int(v) != nil ? v : ""
        let c = str(at(3)).lowercased()
        w.style = ["red", "white", "rose", "sparkling", "sweet", "fortified", "orange"].first { c.hasPrefix($0) } ?? (c.contains("ros") ? "rose" : "red")
        w.grapes = str(at(6)).split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        w.region = str(at(7))
        w.country = str(at(8))
        w.currency = currency
        w.confidence = "medium"
        var m = MenuWine(wine: w)
        m.glass = num(at(4))
        m.bottle = num(at(5))
        m.shop = num(at(9))
        m.section = str(at(10))
        guard m.glass > 0 || m.bottle > 0 || !w.name.isEmpty else { return nil }
        return m
    }

    /// Fills in what our own wine list knows: the exact wine, its grapes and region, and a real shop price.
    static func enrich(_ m: inout MenuWine, currency: String) {
        let w = m.wine
        let label = [w.producer, w.name, [w.vintage, w.region].filter { !$0.isEmpty }.joined(separator: " ")].filter { !$0.isEmpty }
        if let hit = PriceBook.shared.wine(fromLabel: label) {
            var id = hit
            if !w.vintage.isEmpty { id.vintage = w.vintage }
            if id.style.isEmpty { id.style = w.style }
            if id.grapes.isEmpty { id.grapes = w.grapes }
            if id.region.isEmpty { id.region = w.region }
            if id.country.isEmpty { id.country = w.country }
            m.wine = id
            m.known = true
        }
        if let p = PriceBook.shared.price(for: m.wine), p.average > 0, !p.isEstimate {
            m.shop = Currency.convert(p.average, from: p.currency, to: currency)
            m.shopFromList = true
        }
    }

    static func small(_ image: UIImage, side: CGFloat) -> Data? {
        let s = side / max(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * min(1, s), height: image.size.height * min(1, s))
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.7)
    }
}

// MARK: - Choosing

/// What the drinker likes, from their tastings, cellar, taste quiz and favourite style.
struct MenuTaste {
    struct Liked { var points: Int; var wine: String }
    var likedGrapes: [String: Liked] = [:]       // grape key -> best tasting of it
    var dislikedGrapes: [String: Liked] = [:]
    var cellarGrapes: Set<String> = []
    var likedPlaces: [String: Liked] = [:]       // region or country key
    var styles: Set<String> = []                 // red, white, rose, sparkling, sweet, fortified
    var quiz: TasteStyle? = nil
    var favourite: String = ""
    var palate: WineProfile? = nil
    var triedGrapes: Set<String> = []

    var isEmpty: Bool { likedGrapes.isEmpty && cellarGrapes.isEmpty && quiz == nil && favourite.isEmpty && palate == nil }

    static func key(_ s: String) -> String {
        let g = matchGrape(s)?.name ?? s
        return g.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().trimmingCharacters(in: .whitespaces)
    }

    static func from(entries: [JournalEntry], cellar: [CellarBottle]) -> MenuTaste {
        var t = MenuTaste()
        var good: [WineProfile] = []
        for e in entries where e.identified || !e.wine.name.isEmpty {
            let pts = e.rating
            let label = e.title
            for g in e.wine.grapes {
                let k = key(g)
                t.triedGrapes.insert(k)
                if pts >= 88, (t.likedGrapes[k]?.points ?? 0) < pts { t.likedGrapes[k] = Liked(points: pts, wine: label) }
                if pts <= 80, (t.dislikedGrapes[k]?.points ?? 101) > pts { t.dislikedGrapes[k] = Liked(points: pts, wine: label) }
            }
            if pts >= 88 {
                for p in [e.wine.region, e.wine.country] where !p.isEmpty {
                    let k = key(p)
                    if (t.likedPlaces[k]?.points ?? 0) < pts { t.likedPlaces[k] = Liked(points: pts, wine: label) }
                }
                if !e.wine.style.isEmpty { t.styles.insert(e.wine.style) }
                good.append(WineProfile.tasted(e))
            }
        }
        for b in cellar { for g in b.wine.grapes { t.cellarGrapes.insert(key(g)) } }
        // the taste of the wines rated highest: the average of their palates
        if !good.isEmpty {
            func avg(_ k: KeyPath<WineProfile, Int>) -> Int { Int((Double(good.map { $0[keyPath: k] }.reduce(0, +)) / Double(good.count)).rounded()) }
            t.palate = WineProfile(sweetness: avg(\.sweetness), body: avg(\.body), tannin: avg(\.tannin), acidity: avg(\.acidity), alcohol: avg(\.alcohol))
        }
        t.quiz = TasteQuiz.saved
        t.favourite = UserDefaults.standard.string(forKey: "jero.favorite") ?? ""
        return t
    }

    /// The styles the quiz and the favourite point to.
    var preferredStyles: Set<String> {
        var s = styles
        switch quiz {
        case .crisp?, .aromatic?, .rich?: s.insert("white")
        case .rose?: s.insert("rose")
        case .light?, .medium?, .bold?: s.insert("red")
        case .sparkling?: s.insert("sparkling")
        case .sweet?: s.insert("sweet")
        case nil: break
        }
        let f = favourite.lowercased()
        if f.contains("white") { s.insert("white") }
        if f.contains("red") { s.insert("red") }
        if f.contains("ros") { s.insert("rose") }
        if f.contains("sparkling") { s.insert("sparkling") }
        if f.contains("sweet") { s.insert("sweet"); s.insert("fortified") }
        return s
    }
}

/// Why a wine was chosen: one line each, with what it is based on.
struct MenuReason: Hashable {
    enum Kind { case taste, value, new, critics, style, caution }
    var kind: Kind
    var text: String
    var icon: String {
        switch kind {
        case .taste: return "heart.fill"
        case .value: return "tag.fill"
        case .new: return "sparkles"
        case .critics: return "star.fill"
        case .style: return "wineglass.fill"
        case .caution: return "exclamationmark.circle.fill"
        }
    }
    var color: Color {
        switch kind {
        case .taste: return Palette.wine
        case .value: return Palette.correct
        case .new: return Palette.slate
        case .critics: return Palette.brass
        case .style: return Palette.wine
        case .caution: return Palette.wrong
        }
    }
}

enum ValueTag: String {
    case great = "Great value", fair = "Fair price", pricey = "Pricey", steep = "Steep"
    init?(_ markup: Double?) {
        guard let m = markup else { return nil }
        self = m <= 2.3 ? .great : m <= 3.3 ? .fair : m <= 4.3 ? .pricey : .steep
    }
    var color: Color {
        switch self {
        case .great: return Palette.correct
        case .fair: return Palette.slate
        case .pricey: return Palette.brass
        case .steep: return Palette.wrong
        }
    }
}

struct MenuScore {
    var fit: Int            // 0–100, how well it suits this drinker
    var reasons: [MenuReason]
    var value: ValueTag?

    static func of(_ m: MenuWine, taste t: MenuTaste, currency: String) -> MenuScore {
        var score = 50.0
        var why: [MenuReason] = []
        let grapes = m.wine.grapes.map(MenuTaste.key)
        let names = m.wine.grapes.compactMap { matchGrape($0)?.name }

        // the grapes you rated highest
        if let best = grapes.compactMap({ g in t.likedGrapes[g].map { (g, $0) } }).max(by: { $0.1.points < $1.1.points }) {
            score += 26
            let g = matchGrape(best.0)?.name ?? best.0.capitalized
            why.append(MenuReason(kind: .taste, text: "\(g), like the \(best.1.wine) you scored \(best.1.points)"))
        } else if let g = grapes.first(where: { t.cellarGrapes.contains($0) }) {
            score += 12
            why.append(MenuReason(kind: .taste, text: "You keep \(matchGrape(g)?.name ?? g.capitalized) in your cellar"))
        }
        if let bad = grapes.compactMap({ t.dislikedGrapes[$0] }).min(by: { $0.points < $1.points }), t.likedGrapes.isEmpty || grapes.allSatisfy({ t.likedGrapes[$0] == nil }) {
            score -= 22
            why.append(MenuReason(kind: .caution, text: "You gave \(bad.wine) only \(bad.points)"))
        }
        // the places you liked
        let places = [m.wine.region, m.wine.country].filter { !$0.isEmpty }
        if let liked = places.compactMap({ t.likedPlaces[MenuTaste.key($0)] }).first {
            score += 8
            let place = m.wine.region.isEmpty ? m.wine.country : m.wine.region
            if !why.contains(where: { $0.kind == .taste }) {
                why.append(MenuReason(kind: .taste, text: "You loved \(liked.wine) from \(place)"))
            }
        }
        // taste quiz and favourite style
        if let q = t.quiz {
            let quizGrapes = Set(q.grapes.map(MenuTaste.key))
            if !quizGrapes.isDisjoint(with: grapes) {
                score += 12
                why.append(MenuReason(kind: .style, text: "Fits your taste quiz: \(q.title.lowercased())"))
            }
        }
        if t.preferredStyles.contains(m.wine.style) {
            score += 7
        } else if !t.preferredStyles.isEmpty {
            score -= 6
        }
        // the palate of the wines you rate highest
        if let mine = t.palate, let p = WineProfile.estimate(m.wine) {
            let d = abs(mine.body - p.body) + abs(mine.tannin - p.tannin) + abs(mine.acidity - p.acidity) + abs(mine.sweetness - p.sweetness)
            score += Double(max(-8, 12 - d * 4))
            if d <= 2 {
                let body = p.body >= 4 ? "Full-bodied" : p.body <= 2 ? "Light" : "Medium-bodied"
                let extra = m.wine.style == "red" ? (p.tannin >= 4 ? " with firm tannins" : p.tannin <= 2 ? " and silky" : "") : (p.acidity >= 4 ? " and fresh" : "")
                why.append(MenuReason(kind: .style, text: "\(body)\(extra), the way you like it"))
            }
        }
        // something new: a grape you have never tasted
        if !names.isEmpty, !t.triedGrapes.isEmpty, grapes.allSatisfy({ !t.triedGrapes.contains($0) && !t.cellarGrapes.contains($0) }) {
            why.append(MenuReason(kind: .new, text: "New to you: you haven't tasted \(names[0]) yet"))
        }
        // critics, when our list knows them
        if let s = m.wine.dbScore, s >= 90 {
            score += Double(min(8, s - 88))
            why.append(MenuReason(kind: .critics, text: "Critics give it \(s) points"))
        }
        // no taste known yet: the classics and the well-made
        if t.isEmpty {
            if let g = m.wine.grapes.compactMap(matchGrape).first, g.level <= 2 {
                score += 6
                why.append(MenuReason(kind: .style, text: "A classic \(g.name): an easy, safe choice"))
            }
        }
        // value against the shop price
        let tag = ValueTag(m.markup)
        if let mk = m.markup, let tag {
            let times = String(format: "%.1f", mk)
            let shop = MenuMoney.text(m.shop, currency)
            switch tag {
            case .great:
                score += 8
                why.append(MenuReason(kind: .value, text: "Only \(times)× its shop price (about \(shop)); most lists charge 3×"))
            case .fair:
                score += 2
                why.append(MenuReason(kind: .value, text: "\(times)× its shop price (about \(shop)), about normal"))
            case .pricey:
                score -= 4
                why.append(MenuReason(kind: .caution, text: "\(times)× its shop price (about \(shop))"))
            case .steep:
                score -= 10
                why.append(MenuReason(kind: .caution, text: "Steep: \(times)× its shop price (about \(shop))"))
            }
        }
        return MenuScore(fit: Int(min(99, max(5, score.rounded()))), reasons: why, value: tag)
    }
}

/// The picks shown at the top of a scanned list.
struct MenuPicks {
    struct Pick: Identifiable { var id: String { label }; var label: String; var icon: String; var wine: MenuWine; var score: MenuScore }
    var picks: [Pick] = []
    var scores: [UUID: MenuScore] = [:]

    init(_ scan: MenuScan, taste: MenuTaste) {
        var sc: [UUID: MenuScore] = [:]
        for w in scan.wines { sc[w.id] = MenuScore.of(w, taste: taste, currency: scan.currency) }
        let fit: (MenuWine) -> Int = { sc[$0.id]?.fit ?? 0 }
        let isNew: (MenuWine) -> Bool = { w in (sc[w.id]?.reasons ?? []).contains { $0.kind == .new } }
        var used = Set<UUID>()
        var out: [Pick] = []
        func take(_ label: String, _ icon: String, _ list: [MenuWine]) {
            guard let w = list.first(where: { !used.contains($0.id) }), let score = sc[w.id] else { return }
            used.insert(w.id)
            out.append(Pick(label: label, icon: icon, wine: w, score: score))
        }
        let wines = scan.wines
        let rank: (MenuWine) -> Double = { Double(fit($0)) - ($0.markup ?? 3) * 2 }
        // best for you: fit first, value as the tie-break
        take(taste.isEmpty ? "Our pick" : "Best for you", "heart.fill", wines.sorted { rank($0) > rank($1) })
        // best value: the lowest markup among the wines that suit you
        take("Best value", "tag.fill", wines.filter { $0.markup != nil && fit($0) >= 45 }.sorted { ($0.markup ?? 9) < ($1.markup ?? 9) })
        // something new
        take("Something new", "sparkles", wines.filter { isNew($0) && fit($0) >= 40 }.sorted { fit($0) > fit($1) })
        // by the glass
        take("By the glass", "wineglass", wines.filter { $0.glass > 0 }.sorted { fit($0) > fit($1) })
        picks = out
        scores = sc
    }
}

enum MenuMoney {
    static func text(_ v: Double, _ currency: String) -> String {
        let n = NumberFormatter()
        n.numberStyle = .currency
        n.currencyCode = currency
        n.maximumFractionDigits = v < 20 && v != v.rounded() ? 2 : 0
        return n.string(from: NSNumber(value: v)) ?? "\(Int(v))"
    }
}

// MARK: - Screens

/// Scan a wine list: photos -> reading -> the picks. Jero Plus only.
struct WineListFlow: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(JournalStore.self) private var journal
    @State private var pages: [UIImage] = []
    @State private var camera = false
    @State private var shot: UIImage? = nil
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var stage: MenuReader.Stage? = nil
    @State private var result: MenuScan? = nil
    @State private var failed = false
    @State private var store = MenuStore.shared
    @AppStorage(AIConsent.key) private var aiAllowed = true

    var body: some View {
        NavigationStack {
            Group {
                if let r = result {
                    MenuResultView(scan: r)
                } else if let s = stage {
                    MenuReadingView(stage: s, pages: pages)
                } else {
                    start
                }
            }
            .background(Palette.paper.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)) }
                        .foregroundStyle(Palette.ink).accessibilityLabel("Close")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: MenuScan.self) { s in MenuResultView(scan: s) }
        }
        .cameraPicker(request: $camera, image: $shot)
        .onChange(of: shot) { _, img in if let img { pages.append(img); shot = nil } }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for it in items {
                    if let d = try? await it.loadTransferable(type: Data.self),
                       let img = await Task.detached(priority: .userInitiated, operation: { UIImage.jeroThumbnail(from: d) }).value {
                        if pages.count < 3 { pages.append(img) }
                    }
                }
                pickerItems = []
            }
        }
        .alert("We couldn't read this list", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try a sharper photo, flat and in good light, with the wine names and prices in view.")
        }
    }

    private var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScreenHeader(eyebrow: "At the restaurant", title: "Scan a wine list",
                             subtitle: "Photograph the list and we'll pick the wines you'll like and the ones that are good value.")
                MenuHowItWorks()
                if !pages.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) {
                            ForEach(Array(pages.enumerated()), id: \.offset) { i, p in
                                Color.clear.frame(width: 92, height: 124)
                                    .overlay { Image(uiImage: p).resizable().scaledToFill() }.clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(alignment: .topTrailing) {
                                        Button { pages.remove(at: i) } label: {
                                            Image(systemName: "xmark.circle.fill").font(.system(size: 20)).symbolRenderingMode(.palette)
                                                .foregroundStyle(.white, .black.opacity(0.55))
                                        }
                                        .padding(4).accessibilityLabel("Remove page \(i + 1)")
                                    }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    Button("Read \(pages.count == 1 ? "this list" : "these \(pages.count) pages")") { go() }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!aiAllowed)
                }
                if pages.count < 3 {
                    HStack(spacing: 10) {
                        Button { camera = true } label: {
                            Label(pages.isEmpty ? "Take a photo" : "Add a page", systemImage: "camera")
                        }
                        .buttonStyle(pages.isEmpty ? AnyButtonStyle(PrimaryButtonStyle()) : AnyButtonStyle(SecondaryButtonStyle(color: Palette.wine)))
                        PhotosPicker(selection: $pickerItems, maxSelectionCount: 3 - pages.count, matching: .images) {
                            Image(systemName: "photo.on.rectangle").font(.system(size: 18, weight: .medium)).foregroundStyle(Palette.wine)
                                .frame(width: 52, height: 52)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                        }
                        .accessibilityLabel("Choose from library")
                    }
                }
                if !aiAllowed {
                    Text("Identifying wines with AI is off (Settings > Privacy), so lists can't be read.")
                        .font(.jero(size: 12.5)).foregroundStyle(Palette.inkSoft)
                }
                if !store.scans.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle(text: "Your wine lists")
                        GroupCard {
                            ForEach(Array(store.scans.prefix(8).enumerated()), id: \.element.id) { i, s in
                                NavigationLink(value: s) { MenuScanRow(scan: s) }.buttonStyle(RowPressStyle())
                                if i < min(8, store.scans.count) - 1 { Hairline().padding(.leading, 70) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.margin).padding(.vertical, 12)
        }
        .scrollIndicators(.hidden)
    }

    private func go() {
        let imgs = pages
        withAnimation { stage = .reading }
        Task {
            let r = await MenuReader.read(imgs) { s in withAnimation { stage = s } }
            if let r {
                store.add(r)
                try? await Task.sleep(nanoseconds: 450_000_000)
                withAnimation(.easeInOut(duration: 0.35)) { result = r }
                Haptics.success()
            } else {
                stage = nil
                failed = true
            }
        }
    }
}

/// Wraps two button styles so one button can switch between them.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

private struct MenuHowItWorks: View {
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            step("camera.viewfinder", "Snap", "Up to 3 pages")
            arrow
            step("text.magnifyingglass", "We read it", "Every wine and price")
            arrow
            step("heart.text.square", "You choose", "Picks, with reasons")
        }
        .padding(.vertical, 16).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.wineSoft.opacity(0.6)))
    }
    private var arrow: some View {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.wine.opacity(0.4)).padding(.top, 16)
    }
    private func step(_ icon: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 22, weight: .light)).foregroundStyle(Palette.wine)
                .frame(width: 46, height: 46).background(Circle().fill(Palette.card))
            Text(title).font(.jero(size: 13.5, weight: .semibold)).foregroundStyle(Palette.ink)
            Text(detail).font(.jero(size: 11.5)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct MenuScanRow: View {
    let scan: MenuScan
    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let d = scan.thumb, let img = UIImage(data: d) {
                    Color.clear.overlay { Image(uiImage: img).resizable().scaledToFill() }.clipped()
                } else {
                    Image(systemName: "list.bullet.rectangle").foregroundStyle(Palette.wine).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.wineSoft)
                }
            }
            .frame(width: 42, height: 52).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(scan.title).font(.jero(size: 15.5, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                Text("\(scan.wines.count) wines · " + scan.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.jero(size: 12.5)).foregroundStyle(Palette.inkSoft)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.inkFaint)
        }
        .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
    }
}

/// While the list is read: the photo with a sweeping line, and the steps ticking off.
private struct MenuReadingView: View {
    let stage: MenuReader.Stage
    let pages: [UIImage]
    @State private var sweep = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 10)
            ZStack {
                if let p = pages.first {
                    Color.clear.frame(width: 210, height: 280).overlay { Image(uiImage: p).resizable().scaledToFill() }.clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.wine.opacity(0.12)))
                }
                GeometryReader { g in
                    LinearGradient(colors: [Palette.wine.opacity(0), Palette.wine.opacity(0.55), Palette.wine.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 46)
                        .offset(y: sweep ? g.size.height - 23 : -23)
                }
                .frame(width: 210, height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .shadow(color: .black.opacity(0.12), radius: 16, y: 8)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { sweep = true }
            }
            VStack(alignment: .leading, spacing: 14) {
                row(.reading, "Reading the list")
                row(.sorting, "Finding every wine and price")
                row(.matching, "Checking shop prices")
                row(.choosing, "Choosing for you")
            }
            .padding(20)
            .frame(maxWidth: 320, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
            Spacer()
        }
        .padding(.horizontal, Metrics.margin)
        .frame(maxWidth: .infinity)
    }

    private func row(_ s: MenuReader.Stage, _ text: String) -> some View {
        let done = stage.rawValue > s.rawValue, now = stage == s
        return HStack(spacing: 12) {
            ZStack {
                if done {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.correct)
                } else if now {
                    ProgressView().controlSize(.small)
                } else {
                    Circle().strokeBorder(Palette.line, lineWidth: 1.5).frame(width: 18, height: 18)
                }
            }
            .frame(width: 22)
            Text(text).font(.jero(size: 15, weight: now ? .semibold : .regular))
                .foregroundStyle(done || now ? Palette.ink : Palette.inkFaint)
        }
    }
}

/// The scanned list: the picks with their reasons, the value strip, then every wine.
struct MenuResultView: View {
    let scan: MenuScan
    @Environment(JournalStore.self) private var journal
    @State private var sort = 0          // 0 for you, 1 value, 2 price
    @State private var colour = "all"
    @State private var open: MenuWine? = nil

    var body: some View {
        let taste = MenuTaste.from(entries: journal.entries, cellar: journal.cellar)
        let picks = MenuPicks(scan, taste: taste)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header(taste: taste)
                VStack(spacing: 14) {
                    ForEach(picks.picks) { p in
                        Button { open = p.wine } label: { MenuPickCard(pick: p, currency: scan.currency) }
                            .buttonStyle(PressableStyle())
                    }
                }
                if scan.wines.contains(where: { $0.markup != nil }) {
                    MenuValueStrip(scan: scan, picks: picks)
                }
                allWines(picks)
                Text("Shop prices come from our wine list when we know the wine, else they are estimates. Markups are a guide, not a quote.")
                    .font(.jero(size: 12)).foregroundStyle(Palette.inkFaint)
                if Distribution.isTestFlight {
                    Text(String(format: "TestFlight: reading this list cost %.2f¢", scan.costUSD * 100))
                        .font(.jero(size: 12, weight: .semibold)).foregroundStyle(Palette.wine)
                }
                Color.clear.frame(height: 20)
            }
            .padding(.horizontal, Metrics.margin).padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .background(Palette.paper.ignoresSafeArea())
        .sheet(item: $open) { w in MenuWineSheet(item: w, score: picks.scores[w.id], currency: scan.currency) }
    }

    private func header(taste: MenuTaste) -> some View {
        let marks = scan.wines.compactMap(\.markup)
        let avg = marks.isEmpty ? nil : marks.reduce(0, +) / Double(marks.count)
        let glasses = scan.wines.filter { $0.glass > 0 }.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                if let d = scan.thumb, let img = UIImage(data: d) {
                    Color.clear.frame(width: 64, height: 84).overlay { Image(uiImage: img).resizable().scaledToFill() }.clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.1), radius: 6, y: 3)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Wine list · " + scan.date.formatted(date: .abbreviated, time: .omitted), color: Palette.wine)
                    Text(scan.title).font(.jero(size: 28, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(2).minimumScaleFactor(0.7)
                    Text(taste.isEmpty ? "Taste a few wines in your journal and these picks get more personal."
                                       : "Picked from your tastings, cellar and taste.")
                        .font(.jero(size: 13.5)).foregroundStyle(Palette.inkSoft)
                }
            }
            HStack(spacing: 10) {
                stat("\(scan.wines.count)", "wines")
                stat("\(glasses)", "by the glass")
                stat(avg.map { String(format: "%.1f×", $0) } ?? "–", "avg markup")
            }
        }
    }

    private func stat(_ v: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.numeric(20, .semibold)).foregroundStyle(Palette.ink)
            Text(label).font(.jero(size: 11.5)).foregroundStyle(Palette.inkSoft)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
    }

    private func allWines(_ picks: MenuPicks) -> some View {
        let colours = ["all"] + ["red", "white", "rose", "sparkling", "sweet", "fortified", "orange"].filter { c in scan.wines.contains { $0.wine.style == c } }
        var list = scan.wines.filter { colour == "all" || $0.wine.style == colour }
        switch sort {
        case 0: list.sort { (picks.scores[$0.id]?.fit ?? 0) > (picks.scores[$1.id]?.fit ?? 0) }
        case 1: list.sort { ($0.markup ?? 99) < ($1.markup ?? 99) }
        default: list.sort { $0.bottleEquivalent < $1.bottleEquivalent }
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(text: "The whole list")
                Spacer()
                Menu {
                    Picker("Sort", selection: $sort) {
                        Text("Best for you").tag(0)
                        Text("Best value").tag(1)
                        Text("Price").tag(2)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(["Best for you", "Best value", "Price"][sort])
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                    }
                    .font(.jero(size: 13.5, weight: .semibold)).foregroundStyle(Palette.wine)
                }
            }
            if colours.count > 2 {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(colours, id: \.self) { c in
                            Button { withAnimation(.easeInOut(duration: 0.2)) { colour = c } } label: {
                                HStack(spacing: 6) {
                                    if c != "all" { Circle().fill(styleColor(c)).frame(width: 9, height: 9) }
                                    Text(MenuStyle.name(c)).font(.jero(size: 13.5, weight: .semibold))
                                }
                                .foregroundStyle(colour == c ? Palette.onWine : Palette.ink)
                                .padding(.horizontal, 13).frame(height: 34)
                                .background(Capsule().fill(colour == c ? Palette.wine : Palette.card))
                                .overlay(Capsule().strokeBorder(colour == c ? .clear : Palette.line, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            GroupCard {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, w in
                    Button { open = w } label: { MenuWineRow(item: w, score: picks.scores[w.id], currency: scan.currency) }
                        .buttonStyle(RowPressStyle())
                    if i < list.count - 1 { Hairline().padding(.leading, 56) }
                }
            }
        }
    }
}

enum MenuStyle {
    static func name(_ c: String) -> String {
        switch c {
        case "all": return "All"
        case "rose": return "Rosé"
        default: return c.capitalized
        }
    }
    static func glass(_ c: String) -> GlassArt.Shape {
        switch c {
        case "sparkling": return .flute
        case "white", "rose", "orange": return .white
        case "sweet", "fortified": return .tasting
        default: return .red
        }
    }
}

/// A round "how well it suits you" dial.
struct MatchRing: View {
    let fit: Int
    var size: CGFloat = 54
    var body: some View {
        ZStack {
            Circle().stroke(Palette.line, lineWidth: size * 0.09)
            Circle().trim(from: 0, to: CGFloat(fit) / 100)
                .stroke(Palette.wine, style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: -1) {
                Text("\(fit)").font(.numeric(size * 0.32, .bold)).foregroundStyle(Palette.ink)
                Text("match").font(.system(size: size * 0.15, weight: .medium)).foregroundStyle(Palette.inkSoft)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(fit) percent match")
    }
}

struct ValuePill: View {
    let tag: ValueTag
    var body: some View {
        Text(tag.rawValue).font(.jero(size: 11.5, weight: .semibold)).foregroundStyle(tag.color)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(tag.color.opacity(0.12)))
            .fixedSize()
    }
}

private struct PriceLine: View {
    let item: MenuWine
    let currency: String
    var body: some View {
        HStack(spacing: 8) {
            if item.bottle > 0 {
                Text(MenuMoney.text(item.bottle, currency)).font(.numeric(17, .semibold)).foregroundStyle(Palette.ink)
            }
            if item.glass > 0 {
                Text(MenuMoney.text(item.glass, currency) + " glass").font(.jero(size: 13, weight: .medium)).foregroundStyle(Palette.inkSoft)
            }
        }
    }
}

/// One of the picks: big and clear, with the reasons it was chosen.
private struct MenuPickCard: View {
    let pick: MenuPicks.Pick
    let currency: String
    var body: some View {
        let w = pick.wine
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: pick.icon).font(.system(size: 11, weight: .bold))
                Text(pick.label.uppercased()).font(.jero(size: 11, weight: .bold)).kerning(0.9)
                Spacer()
                if let t = pick.score.value { ValuePill(tag: t) }
            }
            .foregroundStyle(Palette.wine)
            .padding(.horizontal, 16).padding(.top, 14)
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(styleColor(w.wine.style).opacity(0.12))
                    SilhouetteGlass(shape: MenuStyle.glass(w.wine.style), color: styleColor(w.wine.style), fill: 0.55,
                                    sparkling: w.wine.style == "sparkling")
                        .frame(height: 58)
                }
                .frame(width: 60, height: 76)
                VStack(alignment: .leading, spacing: 3) {
                    Text(w.title).font(.jero(size: 18, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(2)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    if !w.subtitle.isEmpty {
                        Text(w.subtitle).font(.jero(size: 13)).foregroundStyle(Palette.inkSoft).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    PriceLine(item: w, currency: currency).padding(.top, 2)
                }
                Spacer(minLength: 0)
                MatchRing(fit: pick.score.fit)
            }
            .padding(.horizontal, 16).padding(.top, 10)
            let reasons = Array(pick.score.reasons.prefix(3))
            if !reasons.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(reasons, id: \.self) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Image(systemName: r.icon).font(.system(size: 11)).foregroundStyle(r.color).frame(width: 14)
                            Text(r.text).font(.jero(size: 13.5)).foregroundStyle(Palette.ink.opacity(0.88))
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.paper))
                .padding(.horizontal, 12).padding(.top, 12)
            }
            Color.clear.frame(height: 12)
        }
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.line.opacity(0.8), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.05), radius: 12, y: 5)
    }
}

/// Every wine on one line from good value to steep: where each sits against its shop price, the picks marked.
private struct MenuValueStrip: View {
    let scan: MenuScan
    let picks: MenuPicks
    private let lo = 1.0, hi = 6.0

    var body: some View {
        let marks: [(MenuWine, Double)] = scan.wines.compactMap { w in w.markup.map { (w, min(hi, max(lo, $0))) } }
        let pickIDs = Set(picks.picks.map(\.wine.id))
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "Price against the shop")
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { g in
                    let w = g.size.width
                    let x: (Double) -> CGFloat = { v in CGFloat((v - lo) / (hi - lo)) * w }
                    ZStack(alignment: .leading) {
                        // zones: great, fair, pricey, steep
                        HStack(spacing: 0) {
                            Rectangle().fill(ValueTag.great.color.opacity(0.18)).frame(width: x(2.3))
                            Rectangle().fill(ValueTag.fair.color.opacity(0.14)).frame(width: x(3.3) - x(2.3))
                            Rectangle().fill(ValueTag.pricey.color.opacity(0.16)).frame(width: x(4.3) - x(3.3))
                            Rectangle().fill(ValueTag.steep.color.opacity(0.16))
                        }
                        .frame(height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        // a typical list: three times the shop price
                        Rectangle().fill(Palette.ink.opacity(0.35)).frame(width: 1, height: 44).offset(x: x(3))
                        ForEach(Array(marks.enumerated()), id: \.element.0.id) { i, pair in
                            let m = pair.0, v = pair.1
                            let isPick = pickIDs.contains(m.id)
                            Circle().fill(isPick ? Palette.wine : styleColor(m.wine.style).opacity(0.55))
                                .overlay(Circle().strokeBorder(.white, lineWidth: isPick ? 2 : 1))
                                .frame(width: isPick ? 14 : 9, height: isPick ? 14 : 9)
                                .offset(x: x(v) - (isPick ? 7 : 4.5), y: CGFloat(i % 5 - 2) * 4)
                                .zIndex(isPick ? 1 : 0)
                        }
                    }
                    .frame(height: 44)
                }
                .frame(height: 44)
                HStack {
                    Text("1× shop").font(.jero(size: 11)).foregroundStyle(Palette.inkSoft)
                    Spacer()
                    Text("3× is typical").font(.jero(size: 11, weight: .semibold)).foregroundStyle(Palette.ink.opacity(0.7))
                    Spacer()
                    Text("6×+").font(.jero(size: 11)).foregroundStyle(Palette.inkSoft)
                }
                HStack(spacing: 14) {
                    legend(Palette.wine, "Our picks")
                    legend(ValueTag.great.color, "Good value")
                    legend(ValueTag.steep.color, "Steep")
                }
                .padding(.top, 2)
            }
            .cardStyle(padding: 14)
        }
    }
    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 8, height: 8)
            Text(t).font(.jero(size: 11.5)).foregroundStyle(Palette.inkSoft)
        }
    }
}

private struct MenuWineRow: View {
    let item: MenuWine
    let score: MenuScore?
    let currency: String
    var body: some View {
        HStack(spacing: 12) {
            SilhouetteGlass(shape: MenuStyle.glass(item.wine.style), color: styleColor(item.wine.style), fill: 0.55,
                            sparkling: item.wine.style == "sparkling")
                .frame(width: 30, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.jero(size: 15, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.jero(size: 12)).foregroundStyle(Palette.inkSoft).lineLimit(1)
                }
                if let s = score {
                    // how well it suits you, as a thin bar
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Palette.line).frame(height: 3)
                            Capsule().fill(Palette.wine.opacity(0.75)).frame(width: g.size.width * CGFloat(s.fit) / 100, height: 3)
                        }
                    }
                    .frame(width: 70, height: 3).padding(.top, 2)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                Text(item.bottle > 0 ? MenuMoney.text(item.bottle, currency) : MenuMoney.text(item.glass, currency) + " gl.")
                    .font(.numeric(15, .semibold)).foregroundStyle(Palette.ink)
                if let t = score?.value { ValuePill(tag: t) }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
    }
}

/// One wine from the list, opened: why it suits you, the price against the shop, then what it is like.
private struct MenuWineSheet: View {
    let item: MenuWine
    let score: MenuScore?
    let currency: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Eyebrow(MenuStyle.name(item.wine.style) + (item.section.isEmpty ? "" : " · " + item.section), color: Palette.wine)
                            Text(item.title).font(.jero(size: 26, weight: .bold)).foregroundStyle(Palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle).font(.jero(size: 14)).foregroundStyle(Palette.inkSoft)
                            }
                        }
                        Spacer(minLength: 0)
                        if let s = score { MatchRing(fit: s.fit, size: 64) }
                    }
                    if let s = score, !s.reasons.isEmpty {
                        VStack(alignment: .leading, spacing: 9) {
                            Eyebrow("Why")
                            ForEach(s.reasons, id: \.self) { r in
                                HStack(alignment: .firstTextBaseline, spacing: 9) {
                                    Image(systemName: r.icon).font(.system(size: 12)).foregroundStyle(r.color).frame(width: 16)
                                    Text(r.text).font(.jero(size: 14.5)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .cardStyle(padding: 16)
                    }
                    priceCard
                    BottleProfileCard(wine: item.wine)
                    WineInfoCard(wine: item.wine, compact: true)
                }
                .padding(.horizontal, Metrics.margin).padding(.vertical, 12)
            }
            .background(Palette.paper.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)) }
                        .foregroundStyle(Palette.ink).accessibilityLabel("Close")
                }
            }
        }
        .presentationDetents([.large])
    }

    /// The list's price and the shop's, as two bars.
    private var priceCard: some View {
        let list = item.bottleEquivalent
        let top = max(list, item.shop, 1)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Eyebrow("Price")
                Spacer()
                if let t = score?.value { ValuePill(tag: t) }
            }
            bar(item.bottle > 0 ? "On the list" : "On the list (5 glasses)", list, top, Palette.wine)
            if item.shop > 0 {
                bar(item.shopFromList ? "In a shop" : "In a shop (estimate)", item.shop, top, Palette.inkSoft.opacity(0.6))
            }
            if let m = item.markup {
                Text(String(format: "%.1f× the shop price. Restaurants usually charge 2.5 to 3.5×.", m))
                    .font(.jero(size: 12.5)).foregroundStyle(Palette.inkSoft)
            }
        }
        .cardStyle(padding: 16)
    }

    private func bar(_ label: String, _ v: Double, _ top: Double, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.jero(size: 13)).foregroundStyle(Palette.inkSoft)
                Spacer()
                Text(MenuMoney.text(v, currency)).font(.numeric(14, .semibold)).foregroundStyle(Palette.ink)
            }
            GeometryReader { g in
                Capsule().fill(c).frame(width: max(6, g.size.width * CGFloat(v / top)), height: 10)
            }
            .frame(height: 10)
        }
    }
}
