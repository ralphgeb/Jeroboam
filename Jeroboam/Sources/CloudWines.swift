import Foundation

/// Every wine already scanned and checked by anyone (the worker's `wines` table), kept on the phone and matched against a
/// label's words BEFORE anything else (owner, 2 Dec: wines scanned before went through Vision and Claude again, because the
/// online lookup needed the exact same label words or the exact same name and vintage).
///
/// Downloaded from `GET /wines/export` at launch and when the app comes back (at most once an hour), cached in Caches.
enum CloudWines {
    struct Item { let wine: WineIdentity; let maker: Set<String>; let name: Set<String>; let compact: String }

    private static let lock = NSLock()
    private static var items: [Item] = []
    private static var loaded = false
    private static let stampKey = "jero.cloudWines.fetched"
    private static var file: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("cloud-wines.json")
    }

    /// Words that never identify one wine on their own.
    private static let common: Set<String> = ["blanc", "blancs", "noir", "noirs", "rouge", "rosso", "bianco", "tinto", "blanco", "brut",
        "extra", "nature", "sec", "demi", "cuvee", "reserve", "reserva", "riserva", "grand", "gran", "cru", "vin", "vino", "wine", "red",
        "white", "rose", "sparkling", "champagne", "vieilles", "vignes", "old", "vines", "classico", "superiore", "selection"]

    static func refresh(force: Bool = false) async {
        loadCache()
        let last = UserDefaults.standard.double(forKey: stampKey)
        guard force || Date().timeIntervalSince1970 - last > 3600 else { return }
        guard let rows = await PriceCloud.exportWines(), !rows.isEmpty else { return }
        if let f = file, let data = try? JSONSerialization.data(withJSONObject: rows) { try? data.write(to: f, options: .atomic) }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: stampKey)
        build(rows)
    }

    private static func loadCache() {
        lock.lock(); let done = loaded; lock.unlock()
        guard !done, let f = file, let data = try? Data(contentsOf: f),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [String] else { return }
        build(rows)
    }

    private static func build(_ rows: [String]) {
        let grapes = Set(ContentStore.shared.library.grapes.flatMap { PriceBook.tokens($0.name) })
        var out: [Item] = []
        for j in rows {
            guard let w = try? JSONDecoder().decode(WineIdentity.self, from: Data(j.utf8)), w.found, !w.name.isEmpty,
                  w.checked == true || w.fromDatabase == true || !w.grapes.isEmpty else { continue }
            let maker = PriceBook.tokens(w.producer).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
            let name = PriceBook.tokens(w.name).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise).subtracting(maker)
            // something on the label must be this wine's own: not only grape, colour or style words
            guard !maker.union(name).subtracting(common).subtracting(grapes).isEmpty else { continue }
            out.append(Item(wine: w, maker: maker, name: name, compact: WineRecognizer.compact(w.name)))
        }
        lock.lock(); items = out; loaded = true; lock.unlock()
    }

    /// How many scanned wines share this producer's words (with PriceBook.producerRange: is it a big house?).
    static func rangeSize(_ producer: String) -> Int {
        loadCache()
        let p = PriceBook.tokens(producer).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        guard !p.isEmpty else { return 0 }
        lock.lock(); let list = items; lock.unlock()
        return Set(list.filter { $0.maker.intersection(p).count * 2 > p.count }.map { WineDB.keyBase($0.wine) }).count
    }

    /// The scanned wine this label shows: its producer's words (more than half, all if few) and its whole own name printed;
    /// the best fit wins, and a tie between two different wines gives nothing.
    static func match(lines: [String]) -> WineIdentity? {
        loadCache()
        lock.lock(); let list = items; lock.unlock()
        guard !list.isEmpty else { return nil }
        let label = PriceBook.tokens(lines.joined(separator: " "))
        // the wine's own name must be printed as a name, not only in a back-label story ("married Angélica Zapata in 1934")
        let front = PriceBook.tokens(LabelMatcher.frontLines(lines).joined(separator: " "))
        let compactLabel = WineRecognizer.compact(lines.joined(separator: " "))
        var best: (score: Int, item: Item)? = nil
        var tie = false
        for it in list {
            let makerHit = it.maker.intersection(label).count
            if !it.maker.isEmpty && makerHit * 2 <= it.maker.count { continue }
            // the wine's own name: all its words printed, or (short names like "EL") written out on the label
            if !it.name.isEmpty {
                guard it.name.isSubset(of: front) else { continue }
            } else if it.compact.count < 2 || !compactLabel.contains(it.compact) || it.maker.isEmpty {
                continue
            }
            let score = makerHit * 2 + it.name.count
            guard score >= 2 else { continue }
            if let b = best {
                if score > b.score { best = (score, it); tie = false }
                else if score == b.score && WineDB.keyBase(b.item.wine) != WineDB.keyBase(it.wine) { tie = true }
            } else { best = (score, it) }
        }
        guard let b = best, !tie, !PriceBook.shared.contradicts(b.item.wine, lines: lines) else { return nil }
        var w = b.item.wine
        let year = LabelMatcher.vintage(lines)
        if !year.isEmpty { w.vintage = year }
        return w
    }
}
