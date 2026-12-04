import Foundation

/// Names a wine from its label text alone by finding it in our wine list, before any Claude call (scanning "option 3").
/// Tested on real scans (tools/label_match_test.py): 7 of 32 labels found from an 8-word signature, no wrong pick.
///
/// A list wine is (producer words, its own name's words, its place's words). It matches a label when
/// - more than half of the producer's words are on the label (place words and Château/Bodegas… do not count),
/// - every word of its own name is on the label (shop extras such as Magnum, Trento DOC or (Italy) are not required; colour and
///   tier words are: Maximum Rosé is not Maximum Blanc de Blancs),
/// - a name made only of common words (Grand, Réserve, Vieilles Vignes…) also has its appellation on the label;
///   words of the "bottled by" line count for the producer only (it names places: Guigal's Château d'Ampuis); a wine named only by producer
///   and appellation ("Guigal Côtes du Rhône") takes the appellation as its name.
/// The most specific wine wins; another wine that fits just as well means the label cannot tell them apart -> nil (Claude decides).
/// A label word one letter off a list word (OCR slips: "Haltett" for Hallett) counts, for words of 6+ letters, when only one word fits.
struct LabelMatcher {
    struct Wine { let producer: Set<String>; let own: Set<String>; let place: Set<String>; let name: String; let maker: String
                  /// the list row it came from (its details: grapes, region, aromas…)
                  let row: Int32
                  /// the producer's name is only its place ("Château Margaux" in Margaux): a weaker clue, since every label of
                  /// that appellation prints the word
                  var placeNamed = false }

    private(set) var wines: [Wine] = []
    private var index: [String: [Int32]] = [:]     // own-name word -> wines
    private var words = Set<String>()              // every word the list knows (for OCR slips)
    private var freq: [String: Int] = [:]          // how many wines use each word (the commoner word wins a close call)
    private var byStart: [String: [String]] = [:]  // words by first letter + length (for two-letter slips)
    private var makerWords = Set<String>()         // the words of the list's producers' names
    private var byMaker: [String: [Int32]] = [:]   // producer word -> wines (the producer's whole range for Claude)
    private var seen = Set<String>()

    static let generic: Set<String> = ["chateau", "bodega", "bodegas", "weingut", "tenuta", "cantina", "estate", "winery", "vineyard",
        "vineyards", "cellars", "cellar", "family", "maison", "casa", "vina", "vino", "vins", "wines", "red", "white", "rose", "rosso", "bianco",
        "rouge", "blanc", "tinto", "blanco", "reserve", "reserva", "riserva", "grand", "vin", "france", "italy", "spain", "doc", "docg",
        "aoc", "igt", "appellation", "controlee", "origine", "protegee", "denominazione", "product", "produit", "bottled", "san", "the", "finca", "fincas", "quinta", "herdade", "cascina", "podere", "fattoria", "masseria", "azienda", "agricola", "castello", "schloss", "tenute", "cantine", "vinedos", "bodegues", "celler"]
    static let nameGeneric: Set<String> = ["chateau", "bodega", "bodegas", "weingut", "tenuta", "cantina", "estate", "winery", "vineyard",
        "vineyards", "cellars", "cellar", "family", "maison", "casa", "vina", "vino", "vins", "wines", "vin", "appellation", "controlee",
        "origine", "protegee", "denominazione", "product", "produit", "bottled", "the", "finca", "fincas", "quinta", "herdade", "cascina", "podere", "fattoria", "masseria", "azienda", "agricola", "castello", "schloss", "tenute", "cantine", "vinedos", "bodegues", "celler"]
    static let noise: Set<String> = ["magnum", "jeroboam", "half", "bottle", "bottles", "case", "gift", "box", "astuccio", "cassetta",
        "legno", "coffret", "etui", "italy", "france", "spain", "portugal", "germany", "austria", "usa", "california", "australia",
        "zealand", "chile", "argentina", "africa", "south", "lebanon", "greece", "hungary", "limited", "edition", "doc", "docg", "aoc",
        "aop", "igt", "igp", "dop", "freres", "fils", "pere", "sons", "brothers", "750ml", "375ml", "1500ml", "150cl", "75cl", "red", "wine"]
    /// Phrases of the "bottled by" line, in the label languages we meet most.
    static let bottler = ["mis en bouteille", "mise en bouteille", "bottled by", "bottled at", "produced and bottled", "imbottigliato",
                          "embotellado", "abgefullt", "erzeugerabfullung", "engarrafado", "eleve et mis", "elabore et mis",
                          "proprietaire a", "negociant a", "produced by", "prodotto da", "elaborado por"]
    static let saints: Set<String> = ["st", "ste", "saint", "sainte", "sankt", "sta"]
    static let weak: Set<String> = ["grand", "reserve", "reserva", "riserva", "vieilles", "vignes", "rouge", "blanc", "blancs", "rose",
        "rosso", "bianco", "tinto", "blanco", "brut", "classico", "superiore", "selection", "special", "cuvee", "premier", "villages",
        "crianza", "estate", "old", "vines", "red", "white", "dry", "sec", "cru"]

    private static func core(_ s: String, drop: Set<String> = [], generic: Set<String>) -> Set<String> {
        PriceBook.tokens(s).filter { !generic.contains($0) && !noise.contains($0) && !drop.contains($0) }
    }

    /// One row of the list (rows of the same wine in other vintages or sizes are added once).
    /// `place`: region and appellation (left out of the name and producer words); `appellation`: the words a label of this wine prints.
    mutating func add(name: String, producer: String, place: String, appellation: String = "", row: Int32 = 0) {
        let placeWords = PriceBook.tokens(place)
        let appWords = PriceBook.tokens(appellation.isEmpty ? place : appellation).subtracting(Self.generic)
        var p = Self.core(producer, drop: placeWords, generic: Self.generic)
        // "Château Margaux" in Margaux: without its place the producer has no word left, so the place word is its name
        let placeNamed = p.isEmpty
        // ...and then its whole name must be printed, common words included: "Columbia Winery" (in Columbia Valley) is not found by
        // the word "Columbia" of a Chateau Ste Michelle label's "Columbia Valley"; "Château Margaux" still is (both words printed)
        if placeNamed {
            p = Self.core(producer, generic: Self.generic)
            let full = Self.core(producer, generic: []).subtracting(Self.linking)
            if full.count > p.count { p = full }
        }
        // "Ste", "St", "Saint" are not a name of their own (and script labels lose them): "Chateau Ste Michelle" is found by "Michelle"
        if !placeNamed, !p.subtracting(Self.saints).isEmpty { p.subtract(Self.saints) }
        // a producer whose only own words are grape or colour words ("Le Grand Noir" -> "noir") would be found in every "Pinot Noir"
        // label (a DAOU Pinot Noir became Le Grand Noir): it then needs its whole name, common words included
        if !p.isEmpty, p.isSubset(of: Self.grapeWords) {
            let full = Self.core(producer, drop: placeWords, generic: []).subtracting(Self.linking)
            if full.count > p.count { p = full }
        }
        // small linking words ("nel", "della", "des", "the"…) are never a wine's name: a label's small print is full of them
        // (Tignanello's back text "nel cuore della Toscana" matched a gift box called "Antinori nel Chianti Classico")
        var own = Self.core(name, drop: PriceBook.tokens(producer).union(placeWords), generic: Self.nameGeneric).subtracting(Self.linking)
        // "Guigal Côtes du Rhône": a wine named only by its producer and appellation — the appellation is its name
        if own.isEmpty { own = appWords }
        guard !p.isEmpty, !own.isEmpty else { return }
        // a producer of only common words once its number is gone ("1848 Winery" -> "winery") would be found on every label
        // that says Winery (a Taybeh Winery Cabernet Sauvignon became 1848 Reserve Cabernet Sauvignon)
        if p.isSubset(of: Self.generic.union(Self.noise)) { return }
        let key = p.sorted().joined(separator: " ") + "|" + own.sorted().joined(separator: " ") + "|" + appWords.sorted().joined(separator: " ")
        guard seen.insert(key).inserted else { return }
        let i = Int32(wines.count)
        wines.append(Wine(producer: p, own: own, place: appWords, name: name, maker: producer, row: row, placeNamed: placeNamed))
        for w in own { index[w, default: []].append(i) }
        if !placeNamed { for w in p { byMaker[w, default: []].append(i) } }
        for w in own.union(p).union(appWords).union(placeWords) {
            freq[w, default: 0] += 1
            if words.insert(w).inserted, let f = w.first { byStart["\(f)\(w.count)", default: []].append(w) }
        }
        if !placeNamed { makerWords.formUnion(p) }
    }

    /// The label's words, as `match` reads them (the "bottled by" line apart; one-letter OCR slips corrected).
    private func labelWords(_ lines: [String]) -> (name: Set<String>, producer: Set<String>) {
        let small = lines.filter { l in Self.bottler.contains { l.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().contains($0) } }
        var label = PriceBook.tokens(lines.filter { !small.contains($0) }.joined(separator: " "))
        label.formUnion(corrections(label))
        return (label, label.union(PriceBook.tokens(small.joined(separator: " "))))
    }

    /// The wines this label might be, best first (at most `limit`): a word of their own name on the label, plus their producer
    /// or another name word or their appellation. Only a help for Claude, so looser than `match`; empty when nothing fits well.
    func shortlist(lines: [String], limit: Int = 10, range: Int = 15) -> [Wine] {
        let (label, producerWords) = labelWords(lines)
        var score: [Int32: Double] = [:]
        for w in label where !Self.weak.contains(w) {
            for i in index[w] ?? [] where score[i] == nil {
                let x = wines[Int(i)]
                let own = Double(x.own.intersection(label).count)
                let prod = Double(x.producer.intersection(producerWords).count)
                let place = Double(x.place.intersection(label).count)
                // the share of its own name that is printed matters more than its length
                let s = own / Double(max(1, x.own.count)) * 2 + prod + place * 0.5 - Double(x.own.subtracting(label).count) * 0.5
                if own >= 1 && (prod >= 1 || own >= 2 || place >= 1) && s >= 2 { score[i] = s }
            }
        }
        // one entry per wine (the same producer + name in other vintages or sizes are one)
        var seen = Set<String>()
        var out: [Wine] = []
        for (i, _) in score.sorted(by: { $0.value > $1.value }) {
            let x = wines[Int(i)]
            if seen.insert(x.maker.lowercased() + "|" + x.own.sorted().joined()).inserted { out.append(x) }
            if out.count == limit { break }
        }
        // the producer printed on the label: its whole range goes too (Trivento Reserve, Golden Reserve, Private Reserve…), so
        // Claude chooses between real wines instead of making one up ("El Cuyo" for a misread Golden Reserve)
        var makers: [Int32] = []
        var tried = Set<Int32>()
        for w in producerWords {
            for i in byMaker[w] ?? [] where tried.insert(i).inserted {
                let x = wines[Int(i)]
                if x.producer.isSubset(of: producerWords) { makers.append(i) }
            }
        }
        let makerCount = Set(makers.map { wines[Int($0)].maker.lowercased() }).count
        if makerCount >= 1 && makerCount <= 2 {
            let ranked = makers.map { wines[Int($0)] }.sorted {
                let a = $0.own.intersection(label).count, b = $1.own.intersection(label).count
                return a != b ? a > b : $0.name.count < $1.name.count
            }
            for x in ranked where out.count < limit + range {
                if seen.insert(x.maker.lowercased() + "|" + x.own.sorted().joined()).inserted { out.append(x) }
            }
        }
        return out
    }

    /// Whether the label supports this wine (for Claude's pick from the shortlist): all of its own name printed, or its producer
    /// and part of its name.
    func supports(_ x: Wine, lines: [String]) -> Bool {
        let (label, producerWords) = labelWords(lines)
        guard !x.own.intersection(label).isEmpty, !longerName(x, lines), !scattered(x, lines) else { return false }
        // a name of only common words ("Rosé") with no appellation on the label says nothing: "The Pale Rosé by Sacha Lichine" was
        // accepted for a Whispering Angel label signed by Sacha Lichine
        if x.own.isSubset(of: Self.weak) && !(!x.place.isEmpty && x.place.isSubset(of: label)) { return false }
        // the producer: more than half of its words printed (one shared word, a signature, is not enough)
        let producerOK = 2 * x.producer.intersection(producerWords).count > x.producer.count
        return x.own.isSubset(of: label) && producerOK || (producerOK && x.own.subtracting(Self.weak).isSubset(of: label))
    }

    /// Words to tell the camera's text reader to expect on this label (its second read): the list words this label's words are,
    /// or are a slip or two away from ("resene" -> Reserve), plus the producers' names it seems to show. At most `limit`.
    func hints(lines: [String], limit: Int = 300) -> [String] {
        let label = PriceBook.tokens(lines.joined(separator: " "))
        var out: [String: Int] = [:]
        for w in label where w.count >= 4 && w.allSatisfy({ $0.isLetter }) {
            if let f = freq[w] { out[w] = f; continue }
            guard w.count >= 5 else { continue }
            let near = oneEdit(w).union(w.count >= 6 ? twoEdits(w) : [])
            for c in near.sorted(by: { (freq[$0] ?? 0) > (freq[$1] ?? 0) }).prefix(3) { out[c] = freq[c] ?? 0 }
        }
        // the whole names of producers whose words are on the label ("Koonunga", "Hill" with Penfolds)
        for w in label where out[w] != nil {
            for i in (byMaker[w] ?? []).prefix(200) { for o in wines[Int(i)].own where out[o] == nil { out[o] = 0 } }
        }
        return out.sorted { $0.value > $1.value }.prefix(limit).map { $0.key.prefix(1).uppercased() + $0.key.dropFirst() }
    }

    /// The producer's words are on the label but never together on one line ("WAIRAU Cove" … "Waihopai RIVER" is not Wairau River):
    /// another producer whose name shares a word with this one.
    func scattered(_ x: Wine, _ lines: [String]) -> Bool {
        guard x.producer.count >= 2 else { return false }
        var label = PriceBook.tokens(lines.joined(separator: " "))
        label.formUnion(corrections(label))
        guard 2 * x.producer.intersection(label).count > x.producer.count else { return false }
        for l in lines {
            var t = PriceBook.tokens(l)
            t.formUnion(corrections(t))
            if 2 * x.producer.intersection(t).count > x.producer.count { return false }
        }
        return true
    }

    /// A wine remembered for this label (on the phone or online) that the label itself rules out: its producer is only the end of a
    /// longer name on it, or its producer's words are scattered over different lines. Such a memory is not used.
    func contradicts(producer: String, name: String, lines: [String]) -> Bool {
        let p = Self.core(producer, generic: Self.generic)
        guard !p.isEmpty else { return false }
        let x = Wine(producer: p, own: Self.core(name, drop: PriceBook.tokens(producer), generic: Self.nameGeneric), place: [],
                     name: name, maker: producer, row: 0, placeNamed: false)
        return longerName(x, lines) || scattered(x, lines)
    }

    /// Words of grape and colour names, printed on countless labels: never enough on their own to name a producer.
    static let grapeWords: Set<String> = ["pinot", "noir", "blanc", "gris", "grigio", "cabernet", "sauvignon", "franc", "merlot", "syrah",
        "shiraz", "chardonnay", "riesling", "malbec", "grenache", "garnacha", "tempranillo", "sangiovese", "nebbiolo", "zinfandel",
        "primitivo", "viognier", "chenin", "semillon", "muscat", "moscato", "gamay", "carmenere", "pinotage", "mourvedre", "cinsault",
        "barbera", "rose", "rouge", "bianco", "rosso", "tinto", "blanco", "verdejo", "albarino", "vermentino", "montepulciano", "petit",
        "verdot", "meunier", "gewurztraminer", "gruner", "veltliner", "noire", "nero", "negro"]

    /// Linking words of the wine languages: never part of a wine's own name.
    static let linking: Set<String> = ["nel", "nell", "nella", "nei", "negli", "della", "delle", "dello", "degli", "dei", "del",
        "dal", "dalla", "con", "per", "tra", "fra", "sul", "sulla", "una", "uno", "les", "des", "aux", "sur", "sous", "dans", "avec",
        "pour", "par", "une", "los", "las", "por", "para", "der", "die", "das", "und", "von", "vom", "zum", "zur", "dem", "den",
        "ein", "eine", "the", "and", "for", "with", "from", "dos", "com", "pelo", "pela", "uma"]

    private static let connectors: Set<String> = ["de", "du", "des", "la", "le", "les", "di", "del", "della", "da", "do", "dos", "das",
                                                  "van", "von", "d", "l", "of", "the"]

    /// On the label, the producer's first word comes right after another name word, joined by a hyphen or by "de", "la"…
    /// ("La Croix DE Marbuzet", "Haut-Marbuzet"): the label names a longer producer than this wine's.
    func longerName(_ x: Wine, _ lines: [String]) -> Bool {
        func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        let full = fold(x.maker).split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard let first = full.first(where: { x.producer.contains($0) }) else { return false }
        let own = Set(full)   // every word of the producer's own full name ("Castello DI Ama", "Domaine DE LA Romanée-Conti")
        let filler = Self.generic.union(Self.nameGeneric).union(Self.noise).union(Self.weak).union(Self.labelCommon)
        for line in lines {
            let l = fold(line)
            // the line's words with what joins each to the next (a hyphen or spaces)
            var ws: [(word: String, hyphen: Bool)] = []
            var cur = "", gap = ""
            for ch in l + " " {
                if ch.isLetter { if cur.isEmpty && !ws.isEmpty { ws[ws.count - 1].hyphen = gap.contains("-") }; cur.append(ch); gap = "" }
                else { if !cur.isEmpty { ws.append((cur, false)); cur = "" }; gap.append(ch) }
            }
            guard let i = ws.firstIndex(where: { $0.word == first }), i > 0 else { continue }
            var j = i - 1
            var joined = ws[j].hyphen
            while j >= 0 && Self.connectors.contains(ws[j].word) { joined = true; j -= 1 }
            guard joined, j >= 0 else { continue }
            let w = ws[j].word
            if w.count >= 3 && !filler.contains(w) && !own.contains(w) && !x.own.contains(w) { return true }
        }
        return false
    }

    /// True when every word is one the list's wines use (producers and names).
    /// How many wines of this producer the list has (its least common name word): a big house (Catena, Antinori, Torres) has many
    /// look-alike wines, so a name found only in passing is not enough to pick one (owner, 3 Dec: D.V. Catena read as Angélica Zapata).
    func rangeSize(_ producer: String) -> Int {
        let p = PriceBook.tokens(producer).subtracting(Self.generic).subtracting(Self.noise).subtracting(Self.saints)
        return p.map { byMaker[$0]?.count ?? 0 }.min() ?? 0
    }

    /// A line of running text (a back-label story: "married Angélica Zapata in 1934, thereby"), not a name printed on the front.
    /// Five or more words, at least three of them starting lower case.
    static func isProse(_ line: String) -> Bool {
        let ws = line.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.filter { $0.first?.isLetter == true }
        guard ws.count >= 5 else { return false }
        return ws.filter { $0.first?.isLowercase == true }.count >= 3
    }

    /// The label lines that can carry a wine's name (running text left out).
    static func frontLines(_ lines: [String]) -> [String] { lines.filter { !isProse($0) } }

    func knows(_ ws: Set<String>) -> Bool { ws.isSubset(of: words) }
    /// True when every word is a word of a producer's name in the list ("El Cuyo": "cuyo" is a place, not a producer).
    func knowsMaker(_ ws: Set<String>) -> Bool { ws.isSubset(of: makerWords) }

    /// The wine this label names, or nil when it is not in the list or the label cannot tell two wines apart.
    func match(lines: [String]) -> Wine? {
        // the "bottled by" line names the producer's address ("mis en bouteille par E. Guigal, Château d'Ampuis"): its words may
        // confirm the producer but never a wine's own name (Château d'Ampuis is also the name of Guigal's Côte-Rôtie)
        let small = lines.filter { l in Self.bottler.contains { l.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().contains($0) } }
        var label = PriceBook.tokens(lines.filter { !small.contains($0) }.joined(separator: " "))
        label.formUnion(corrections(label))
        let producerWords = label.union(PriceBook.tokens(small.joined(separator: " ")))
        var cands: [Int32] = []
        var looked = Set<Int32>()
        for w in label {
            for i in index[w] ?? [] where looked.insert(i).inserted {
                let x = wines[Int(i)]
                guard x.own.isSubset(of: label), 2 * x.producer.intersection(producerWords).count > x.producer.count else { continue }
                if x.own.isSubset(of: Self.weak) && !(!x.place.isEmpty && x.place.isSubset(of: label)) { continue }
                cands.append(i)
            }
        }
        // A tier word misread by the camera ("RESENE" for RESERVE on Trivento Golden Reserve): when nothing matched in full, a wine
        // whose own name WITHOUT its common words (reserve, grand…) is printed, with its producer, still counts; never a tie.
        if cands.isEmpty {
            for w in label where !Self.weak.contains(w) {
                for i in index[w] ?? [] where !cands.contains(i) {
                    let x = wines[Int(i)]
                    let strong = x.own.subtracting(Self.weak)
                    guard !strong.isEmpty, strong != x.own, strong.isSubset(of: label),
                          2 * x.producer.intersection(producerWords).count > x.producer.count else { continue }
                    cands.append(i)
                }
            }
        }
        // Some labels never print the producer (Rayas's "La Pialade" says only La Pialade, Côtes du Rhône): when no producer was
        // found, a wine whose own name is a rare word that only ONE producer in the list uses, with its appellation on the label,
        // is that producer's wine.
        if cands.isEmpty {
            for w in label where w.count >= 5 && !Self.weak.contains(w) {
                guard let ids = index[w], Set(ids.map { wines[Int($0)].producer }).count == 1 else { continue }
                for i in ids {
                    let x = wines[Int(i)]
                    guard x.own.isSubset(of: label), !x.own.isSubset(of: Self.weak), x.own != x.place,
                          !x.place.isEmpty, x.place.isSubset(of: label) else { continue }
                    // the wine's name must be printed together, on one line ("La Pialade"), not gathered from words scattered over
                    // the label (a Pinot-Chevauchet label prints "Neuville", "Blanc de Noirs" and "Meunier" in three places)
                    let strong = x.own.subtracting(Self.weak)
                    guard lines.contains(where: { strong.isSubset(of: PriceBook.tokens($0)) }) else { continue }
                    if !cands.contains(i) { cands.append(i) }
                }
            }
        }
        // the producer is only the end of a longer name on the label ("LA CROIX DE MARBUZET" is not Château Marbuzet,
        // "HAUT-MARBUZET" neither): not its wine
        let named = lines.filter { !small.contains($0) }
        cands.removeAll { longerName(wines[Int($0)], named) || scattered(wines[Int($0)], lines) }
        // a wine named only by its appellation counts its words once, so a named cuvée of the same place (La Landonne) beats it
        // a Château Palmer label prints "Margaux" too: a producer named only by its place never beats one named by its own words
        if cands.contains(where: { !wines[Int($0)].placeNamed }) { cands.removeAll { wines[Int($0)].placeNamed } }
        func score(_ x: Wine) -> Int { x.own == x.place ? x.own.count : x.own.count + x.place.intersection(label).count }
        let sorted = cands.map { wines[Int($0)] }.sorted {
            (score($0), $0.producer.intersection(label).count, -$0.producer.subtracting(label).count)
                > (score($1), $1.producer.intersection(label).count, -$1.producer.subtracting(label).count)
        }
        guard let best = sorted.first else { return nil }
        let rival = sorted.dropFirst().contains { score($0) == score(best) && ($0.own != best.own || $0.place.intersection(label) != best.place.intersection(label)) }
        return rival ? nil : best
    }

    /// For each 6+ letter label word the list does not know: the one list word a single letter away (changed, added or missing).
    private func corrections(_ label: Set<String>) -> Set<String> { Set(misreadMap(label).values) }

    /// The label's words that look like camera misreads of a word the list uses ("resene" -> "reserve"): words of 6+ letters the
    /// list never uses, one letter off a single known word, or else two letters off one (same first letter; the commoner word
    /// when two fit, if it is far more common). Used to read the label right and to send a misread label to the photo answer.
    func misreads(lines: [String]) -> [String: String] { misreadMap(PriceBook.tokens(lines.joined(separator: " "))) }

    /// Words printed on many labels that wine names leave out (legal lines, countries, "domaine"…): never misreads.
    static let labelCommon: Set<String> = ["domaine", "controlee", "controllata", "garantita", "origine", "origen", "denominacion", "denominazione", "appellation", "prodotto", "produit", "product", "produced", "producer", "imbottigliato", "embotellado", "bouteille", "bouteilles", "variedad", "varietal", "fundada", "fundado", "italia", "france", "espana", "portugal", "argentina", "australia", "proprietaire", "propriete", "recoltant", "viticulteur", "winemaker", "contains", "sulfites", "sulphites", "solfiti", "vintage", "cosecha", "annata", "millesime", "bottled", "grown", "region", "alcohol", "indicazione", "geografica", "tipica", "protetta", "protegida", "calificada", "qualitatswein", "pradikatswein", "trocken", "gutsabfullung", "erzeugerabfullung", "barrel", "barrels", "months", "oak", "aged", "agricola", "societa", "famille", "heritiers", "negociant", "domaines", "cantine", "tenute"]

    private func misreadMap(_ label: Set<String>) -> [String: String] {
        var out: [String: String] = [:]
        for w in label where w.count >= 6 && !words.contains(w) && w.allSatisfy({ $0.isLetter })
            && !Self.labelCommon.contains(w) && !Self.generic.contains(w) && !Self.nameGeneric.contains(w)
            && !Self.noise.contains(w) && !Self.weak.contains(w) {
            // a rare word one letter off ("refene") must not beat a common one two letters off ("reserve"): a two-letter slip
            // counts 20 times less
            var score: [String: Double] = [:]
            for c in oneEdit(w) { score[c] = Double(freq[c] ?? 0) }
            for c in twoEdits(w) where score[c] == nil { score[c] = Double(freq[c] ?? 0) / 20 }
            let ranked = score.sorted { $0.value > $1.value }
            if let best = ranked.first, ranked.count == 1 || best.value >= 5 * max(0.05, ranked[1].value) { out[w] = best.key }
        }
        return out
    }

    private func oneEdit(_ w: String) -> Set<String> {
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        let a = Array(w)
        var found = Set<String>()
        for i in 0...a.count {
            if i < a.count {
                var d = a; d.remove(at: i)
                let s = String(d); if words.contains(s) { found.insert(s) }
            }
            for c in letters {
                var ins = a; ins.insert(c, at: i)
                let s = String(ins); if words.contains(s) { found.insert(s) }
                if i < a.count, a[i] != c {
                    var sub = a; sub[i] = c
                    let s2 = String(sub); if words.contains(s2) { found.insert(s2) }
                }
            }
        }
        return found
    }

    private func twoEdits(_ w: String) -> Set<String> {
        guard w.count >= 6, let f = w.first else { return [] }
        let a = Array(w)
        var found = Set<String>()
        for n in (w.count - 2)...(w.count + 2) {
            for c in byStart["\(f)\(n)"] ?? [] where Self.distance(a, Array(c), limit: 2) <= 2 { found.insert(c) }
        }
        return found
    }

    /// Edit distance, giving up (returning limit + 1) once it must exceed `limit`.
    static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if abs(a.count - b.count) > limit { return limit + 1 }
        var prev = Array(0...b.count)
        for i in 1...max(1, a.count) where !a.isEmpty {
            var cur = [i] + Array(repeating: 0, count: b.count)
            var rowMin = i
            for j in 1...max(1, b.count) where !b.isEmpty {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > limit { return limit + 1 }
            prev = cur
        }
        return prev[b.count]
    }

    /// Words that only say the colour: "Hermitage Rouge" and "Hermitage Blanc" are one name apart by colour alone.
    /// Burgundy's grand cru appellations: a wine named only by one is "<name> Grand Cru".
    static let burgundyGrandCrus: Set<String> = ["echezeaux", "grands echezeaux", "richebourg", "romanee conti", "romanee saint vivant",
        "la tache", "la romanee", "la grande rue", "chambertin", "chambertin clos de beze", "clos de vougeot", "clos vougeot", "musigny",
        "bonnes mares", "clos de la roche", "clos saint denis", "clos de tart", "clos des lambrays", "corton", "corton charlemagne",
        "charlemagne", "montrachet", "le montrachet", "batard montrachet", "chevalier montrachet", "bienvenues batard montrachet",
        "criots batard montrachet", "latricieres chambertin", "mazis chambertin", "mazoyeres chambertin", "charmes chambertin",
        "griotte chambertin", "chapelle chambertin", "ruchottes chambertin"]
    static let colourWords: Set<String> = ["red", "white", "rose", "rouge", "blanc", "blancs", "rosso", "bianco", "tinto", "blanco", "rosado", "rosato", "noir"]

    /// The name's words without colour words, packaging and noise: equal for the red and the white of the same wine.
    static func nameKey(_ s: String) -> Set<String> {
        PriceBook.tokens(s).subtracting(colourWords).subtracting(noise).filter { !$0.allSatisfy(\.isNumber) }
    }

    /// Other list wines of the same house with the same name apart from the colour ("Chave Hermitage Rouge" for "… Blanc").
    func colourTwins(of m: Wine) -> [Wine] {
        let words = m.producer.isEmpty ? PriceBook.tokens(m.maker) : m.producer
        guard let key = words.min(by: { (byMaker[$0]?.count ?? Int.max) < (byMaker[$1]?.count ?? Int.max) }), let idx = byMaker[key] else { return [] }
        let mine = Self.nameKey(m.name)
        guard !mine.isEmpty else { return [] }
        return idx.prefix(800).map { wines[Int($0)] }.filter { $0.row != m.row && Self.nameKey($0.name) == mine }
    }

    /// The row's producer field is only a surname ("Chave") while its name starts with the whole house ("Domaine Jean Louis Chave, Hermitage"):
    /// the producer is then the whole leading phrase, so its first names are not taken for the wine's name.
    static func fullMaker(_ w: Wine) -> String {
        guard !w.maker.isEmpty else { return w.maker }
        let fold: (String) -> String = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        let lead = (w.name.components(separatedBy: CharacterSet(charactersIn: ",:–—")).first ?? "").components(separatedBy: " - ").first ?? ""
        let l = fold(lead).trimmingCharacters(in: .whitespaces), mk = fold(w.maker).trimmingCharacters(in: .whitespaces)
        guard l.count > mk.count, l.hasSuffix(mk), lead.split(separator: " ").count <= 6 else { return w.maker }
        let first = l.split(separator: " ").first.map(String.init) ?? ""
        guard ["domaine", "domaines", "chateau", "maison", "bodegas", "bodega", "weingut", "tenuta", "cantina", "clos", "casa"].contains(first) else { return w.maker }
        return lead.trimmingCharacters(in: .whitespaces)
    }

    /// The wine's name as a person would write it: the quoted part when the shop quotes it, without the producer, packaging,
    /// country or brackets ("Bread & Butter - Chardonnay - California" -> "Chardonnay").
    static func displayName(_ w: Wine) -> String {
        var s = w.name.replacingOccurrences(of: "`", with: "\u{2019}")   // shops type d`Angelus for d’Angélus
        // quote marks around a vineyard name ("1er Cru 'Sous Roche Dumay'") go: only the opening one survived the trimming
        s = s.replacingOccurrences(of: "(^|\\s)['‘’]", with: "$1", options: .regularExpression)
             .replacingOccurrences(of: "(\\w)['’](\\s|$)", with: "$1$2", options: .regularExpression)
        if let q = s.range(of: "\"[^\"]+\"", options: .regularExpression) {
            let quoted = String(s[q]).replacingOccurrences(of: "\"", with: "")
            // a quoted house name that holds the producer's own word ("Joseph Faiveley" for Domaine Faiveley) is the maker's brand, not the wine:
            // drop it and keep what the shop says around it ("Bourgogne Pinot Noir")
            if PriceBook.tokens(quoted).contains(where: { w.producer.contains($0) }) { s.removeSubrange(q) } else { s = quoted }
        }
        s = s.replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
        var makerRemoved = false
        if !w.maker.isEmpty {
            let before = s
            s = s.replacingOccurrences(of: w.maker, with: " ", options: [.caseInsensitive, .diacriticInsensitive])
            makerRemoved = s != before
        }
        let parts = s.components(separatedBy: CharacterSet(charactersIn: ",:–—")).flatMap { $0.components(separatedBy: " - ") }
        let kept = parts.map { p -> String in
            p.split(separator: " ").filter { word in
                let t = word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber }
                // the maker's phrase is already gone: a producer word left inside the name belongs to it ("Les Forts de Latour")
                return !(noise.contains(t) || t == "ch" || (!makerRemoved && w.producer.contains(t)))
            }.joined(separator: " ")
        }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -'\u{2019}")) }
         .filter { part in !PriceBook.tokens(part).isDisjoint(with: w.own) }
        let out = kept.joined(separator: " ").replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
        if !out.isEmpty { return out }
        // a wine named only by its appellation ("Hermitage"): its first part without the maker, colour words and noise
        for p in parts {
            let alt = p.split(separator: " ").filter { word in
                let t = word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber }
                return !t.isEmpty && !noise.contains(t) && t != "ch" && !colourWords.contains(t) && !w.producer.contains(t)
            }.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -'\u{2019}"))
            if !alt.isEmpty {
                // "Echezeaux Bizot" is Domaine Bizot's Echézeaux Grand Cru (owner, 3 Dec: it showed as "Domaine Bizot")
                let f = alt.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
                if burgundyGrandCrus.contains(f) { return alt + " Grand Cru" }
                return alt
            }
        }
        return w.name
    }

    /// The vintage printed on the label: the LATEST year between 1900 and next year standing on its own ("Since 1928 … 2022" is 2022;
    /// a founding year is always older than the wine).
    /// Years that follow a founding word ("ESTD. 1967", "since 1928", "depuis 1880", "dal 1898"): never the vintage.
    static let founding = ["estd", "est", "established", "since", "founded", "fondee", "fonde", "depuis", "dal", "desde", "seit",
                           "gegrundet", "fundada", "fundado", "fondata", "fondato"]

    static func years(_ lines: [String]) -> (vintages: [Int], founded: Set<Int>) {
        let next = Calendar.current.component(.year, from: Date()) + 1
        var all: [Int] = [], founded = Set<Int>()
        for l in lines {
            let low = l.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            // a dated line ("Échantillon prélevé le 25 avril 2023", "bottled on 3 May 2024") gives a date, never the vintage (Ausone 2022)
            let dated = dateWords.contains { low.contains($0) }
            var run = "", before = ""
            for ch in low + " " {
                if ch.isASCII && ch.isNumber { run.append(ch); continue }
                if run.count == 4, let y = Int(run), y >= 1920, y <= next {
                    // the word just before the year (punctuation and spaces skipped)
                    let prev = before.split(whereSeparator: { !$0.isLetter }).last.map(String.init) ?? ""
                    if founding.contains(prev) || dated { founded.insert(y) } else { all.append(y) }
                }
                if !run.isEmpty { before += run }
                run = ""
                before.append(ch)
            }
        }
        return (all, founded)
    }

    private static let dateWords = ["echantillon", "preleve", "sample", "bottled on", "imbottigliato il", "embotellado el", "abgefullt am",
        "janvier", "fevrier", "mars ", "avril", "juin", "juillet", "aout", "septembre", "octobre", "novembre", "decembre",
        "january", "february", "april", "june", "july", "august", "september", "october", "november", "december"]

    /// A year printed on a line of its own ("2022" under the château's name): the vintage, whatever else the label dates.
    static func standaloneYear(_ lines: [String]) -> String? {
        let next = Calendar.current.component(.year, from: Date()) + 1
        let ys = lines.compactMap { l -> Int? in
            let t = l.filter { $0.isLetter || $0.isNumber }
            guard t.count == 4, let y = Int(t), y >= 1920, y <= next else { return nil }
            return y
        }
        return ys.max().map(String.init)
    }

    static func vintage(_ lines: [String]) -> String {
        if let s = standaloneYear(lines) { return s }
        let y = years(lines)
        let best = y.vintages.max() ?? 0
        return best > 0 ? String(best) : ""
    }

    /// True when Claude's year is only a founding year on the label (Chateau Ste Michelle "ESTD. 1967" read as a 1967 vintage).
    static func isFoundingYear(_ vintage: String, lines: [String]) -> Bool {
        guard let v = Int(vintage) else { return false }
        let y = years(lines)
        return y.founded.contains(v) && !y.vintages.contains(v)
    }
}
