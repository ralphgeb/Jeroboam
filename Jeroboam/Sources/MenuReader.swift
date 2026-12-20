import SwiftUI
import Vision
import CoreImage
import PhotosUI
import Charts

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
    /// Where the shop price is from ("Europe", "the UK"); empty for an estimate.
    var shopWhere: String = ""
    /// The wine was found in our own wine list (grapes, region and price are the list's).
    var known = false
    /// The heading it was listed under ("Burgundy", "By the glass"…), when there was one.
    var section: String = ""
    /// The words as the list printed them (producer and name), used to find the wine on the photo.
    var printed: String? = nil
    /// Where it is on the list photos (worked out once the list is read; nil when it can't be found).
    var spot: MenuSpot? = nil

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

/// A piece of text on a page photo and where it is (0–1, from the top left).
struct MenuLine: Codable, Hashable {
    var text: String
    var x: Double, y: Double, w: Double, h: Double
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

/// A photographed wine list.
/// A wine's place on the list photos (fractions of the page, top left first).
struct MenuSpot: Codable, Hashable {
    var page: Int
    var x: Double, y: Double, w: Double, h: Double
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

struct MenuScan: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var restaurant: String = ""
    var currency: String = "USD"
    var thumb: Data? = nil
    var wines: [MenuWine] = []
    /// What reading it cost (Gemini), in dollars.
    var costUSD: Double = 0
    /// How many page photos are kept (MenuStore.page(_:_:)), and the text found on each, with its place.
    var pages: Int? = nil
    var lines: [[MenuLine]]? = nil
    /// Every piece of text Vision read on each page, as it read it (older lists only have `lines`, merged across columns).
    var obs: [[MenuLine]]? = nil
    /// The country the list was scanned in, when chosen on the start page ("" or nil = worked out from the list).
    var country: String? = nil

    static func == (a: MenuScan, b: MenuScan) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
    var title: String { restaurant.isEmpty ? "Wine list" : restaurant }
}

/// The last 30 wine lists with their page photos, kept on the phone and in iCloud (JournalCloud, one record per list).
@Observable final class MenuStore {
    static let shared = MenuStore()
    private(set) var scans: [MenuScan] = []
    private static var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("winelists", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private var url: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("winelists.json") }
    init() {
        if let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode([MenuScan].self, from: d) { scans = s }
    }
    static func pageURL(_ id: UUID, _ n: Int) -> URL { dir.appendingPathComponent("\(id.uuidString)-\(n).jpg") }
    static func page(_ id: UUID, _ n: Int) -> UIImage? { UIImage(contentsOfFile: pageURL(id, n).path) }
    static func pageImages(_ s: MenuScan) -> [UIImage] { (0..<(s.pages ?? 0)).compactMap { page(s.id, $0) } }

    func add(_ s: MenuScan) {
        scans.removeAll { $0.id == s.id }
        scans.insert(s, at: 0)
        scans.sort { $0.date > $1.date }
        while scans.count > 30, let old = scans.popLast() { forget(old) }
        save()
        CloudSync.shared.journalChanged()
    }
    /// A list changed after it was saved (its wines found on the photos).
    func update(_ s: MenuScan) {
        guard let i = scans.firstIndex(where: { $0.id == s.id }) else { return }
        scans[i] = s
        save()
        CloudSync.shared.journalChanged()
    }
    func remove(_ s: MenuScan) {
        scans.removeAll { $0.id == s.id }
        forget(s)
        save()
        CloudSync.shared.noteDeletedRecord(Self.recordName(s.id))
    }
    private func forget(_ s: MenuScan) {
        for n in 0..<(s.pages ?? 0) { try? FileManager.default.removeItem(at: Self.pageURL(s.id, n)) }
    }
    private func save() { if let d = try? JSONEncoder().encode(scans) { try? d.write(to: url, options: .atomic) } }

    // MARK: iCloud: one record per list (the Bottle type, like the scan list), the list and its pages in one file

    static let recordPrefix = "winelist-"
    static func recordName(_ id: UUID) -> String { recordPrefix + id.uuidString }
    private struct Backup: Codable { var scan: MenuScan; var pages: [Data] }

    /// The file sent to iCloud for one list, and the list itself (what decides whether it changed). Nil when it can't be made.
    static func backupFile(_ s: MenuScan) -> (url: URL, meta: Data)? {
        let pages = (0..<(s.pages ?? 0)).compactMap { try? Data(contentsOf: pageURL(s.id, $0)) }
        guard let data = try? JSONEncoder().encode(Backup(scan: s, pages: pages)), let meta = try? JSONEncoder().encode(s) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(recordName(s.id) + ".json")
        guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return (file, meta)
    }

    /// A list that came down from iCloud.
    @discardableResult func restore(file: Data) -> MenuScan? {
        guard let b = try? JSONDecoder().decode(Backup.self, from: file) else { return nil }
        for (n, d) in b.pages.enumerated() where !FileManager.default.fileExists(atPath: Self.pageURL(b.scan.id, n).path) {
            try? d.write(to: Self.pageURL(b.scan.id, n), options: .atomic)
        }
        if !scans.contains(where: { $0.id == b.scan.id }) {
            scans.append(b.scan)
            scans.sort { $0.date > $1.date }
            save()
        }
        return b.scan
    }
    func removeFromCloud(_ recordName: String) {
        guard recordName.hasPrefix(Self.recordPrefix), let id = UUID(uuidString: String(recordName.dropFirst(Self.recordPrefix.count))),
              let s = scans.first(where: { $0.id == id }) else { return }
        scans.removeAll { $0.id == id }
        forget(s)
        save()
    }
}

// MARK: - Reading

enum MenuReader {
    enum Stage: Int { case reading, sorting, matching, choosing }

    /// The photo turned upright and kept big enough to read the small print (at most 2,200 px).
    static func upright(_ image: UIImage, maxSide: CGFloat = 2200) -> UIImage {
        let s = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * s).rounded(), height: (image.size.height * s).rounded())
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// A photo of a list taken at an angle, made flat and level before it is read (owner, 7 Dec): the page's own edges are found
    /// and pulled square (perspective), then the picture is turned so the text runs level. The straightened photo is the one kept,
    /// so the highlights sit on the lines. Left as it is when nothing sure is found.
    static func straighten(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        var ci = CIImage(cgImage: cg)
        var changed = false
        // 1. the page's edges -> a flat rectangle
        let doc = VNDetectDocumentSegmentationRequest()
        try? VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:]).perform([doc])
        if let r = doc.results?.first, r.confidence > 0.6 {
            let W = CGFloat(cg.width), H = CGFloat(cg.height)
            let p = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft].map { CGPoint(x: $0.x * W, y: $0.y * H) }
            var area: CGFloat = 0
            for i in 0..<4 { let a = p[i], b = p[(i + 1) % 4]; area += a.x * b.y - b.x * a.y }
            let share = abs(area) / 2 / (W * H)
            // a real page (not a small box on it) that is not already the whole picture
            if share > 0.3, share < 0.97, let f = CIFilter(name: "CIPerspectiveCorrection") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(CIVector(cgPoint: p[0]), forKey: "inputTopLeft")
                f.setValue(CIVector(cgPoint: p[1]), forKey: "inputTopRight")
                f.setValue(CIVector(cgPoint: p[2]), forKey: "inputBottomRight")
                f.setValue(CIVector(cgPoint: p[3]), forKey: "inputBottomLeft")
                if let out = f.outputImage, out.extent.width > 200, out.extent.height > 200 {
                    ci = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
                    changed = true
                }
            }
        }
        // 2. the slope of the text lines -> turned level
        if let flat = changed ? ctx.createCGImage(ci, from: ci.extent) : cg {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .fast
            req.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: flat, orientation: .up, options: [:]).perform([req])
            let W = CGFloat(flat.width), H = CGFloat(flat.height)
            var angles: [(a: CGFloat, w: CGFloat)] = []
            for o in req.results ?? [] {
                let dx = (o.topRight.x - o.topLeft.x) * W, dy = (o.topRight.y - o.topLeft.y) * H
                let len = hypot(dx, dy)
                guard len > W * 0.12 else { continue }   // long lines only: short ones give a shaky angle
                angles.append((atan2(dy, dx), len))
            }
            if angles.count >= 3 {
                // the weighted middle angle
                let s = angles.sorted { $0.a < $1.a }
                let half = s.reduce(0) { $0 + $1.w } / 2
                var acc: CGFloat = 0, mid: CGFloat = 0
                for x in s { acc += x.w; if acc >= half { mid = x.a; break } }
                let deg = abs(mid) * 180 / .pi
                if deg > 0.4, deg < 20 {
                    let c = CGPoint(x: ci.extent.midX, y: ci.extent.midY)
                    let t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: -mid).translatedBy(x: -c.x, y: -c.y)
                    let turned = ci.transformed(by: t)
                    let paper = CIImage(color: CIColor(red: 0.96, green: 0.95, blue: 0.94)).cropped(to: turned.extent)
                    ci = turned.composited(over: paper)
                    ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
                    changed = true
                }
            }
        }
        guard changed, let out = ctx.createCGImage(ci, from: ci.extent.integral) else { return image }
        return UIImage(cgImage: out)
    }

    /// The text of an upright page: pieces of text with their place (a second column is its own piece), and the rows in reading
    /// order for Gemini, where " || " separates two columns side by side.
    static func read(page image: UIImage) async -> (rows: [String], pieces: [MenuLine]) {
        guard let cg = image.cgImage else { return ([], []) }
        return await Task.detached(priority: .userInitiated) { () -> ([String], [MenuLine]) in
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["en-US", "fr-FR", "it-IT", "es-ES", "de-DE", "pt-BR"]
            req.minimumTextHeight = 0.008
            let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
            do { try handler.perform([req]) } catch { return ([], []) }
            let obs = (req.results ?? []).compactMap { o -> (CGRect, String)? in
                guard let s = o.topCandidates(1).first?.string, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                // Vision's boxes start at the bottom left: turned to start at the top left
                let b = o.boundingBox
                return (CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height), s)
            }
            // rows: boxes whose vertical middles are close
            var rows: [[(CGRect, String)]] = []
            for o in obs.sorted(by: { $0.0.midY < $1.0.midY }) {
                if let last = rows.last, let ref = last.first,
                   abs(ref.0.midY - o.0.midY) < min(ref.0.height, o.0.height) * 0.6 {
                    rows[rows.count - 1].append(o)
                } else {
                    rows.append([o])
                }
            }
            var texts: [String] = []
            // every piece as Vision read it (one column's text; never merged across columns): what `place` looks in
            let pieces = obs.map { MenuLine(text: $0.1, x: $0.0.minX, y: $0.0.minY, w: $0.0.width, h: $0.0.height) }
            for row in rows {
                let sorted = row.sorted { $0.0.minX < $1.0.minX }
                var out = ""
                var last: CGRect? = nil
                for (box, s) in sorted {
                    if let l = last {
                        // a second column: the row text marks it for Gemini
                        out += (box.minX - l.maxX > 0.22 ? " || " : "  ") + s
                    } else {
                        out = s
                    }
                    last = box
                }
                texts.append(out)
            }
            return (texts, pieces)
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

    static func prompt(_ lines: [String], currency: String, country: String = "") -> String {
        """
        These lines were read by a phone camera from a restaurant's wine list (OCR, so a few letters may be wrong; " || " separates \
        two columns side by side). Turn it into a list of the wines on it. Ignore food, cocktails, beer, spirits and soft drinks.
        Answer with ONE JSON object, no other text:
        {"r":"restaurant name if printed, else empty","c":"ISO currency of the prices (guess from symbols, else \(currency))",
         "w":[[name, producer, vintage, colour, glass_price, bottle_price, grapes, region, country, shop_price, section, printed], ...]}
        For each wine: name = the wine's own name or appellation (fix obvious OCR slips, e.g. "Chab1is" -> "Chablis"); producer = the \
        winery or empty; vintage = year or ""; colour = one of red, white, rose, sparkling, sweet, fortified, orange; glass_price and \
        bottle_price = numbers printed on the list (0 when not given; a carafe or half bottle is not a bottle); grapes = main grapes \
        joined with "/" (what the wine is usually made from when not printed); region and country; shop_price = what a 750 ml bottle \
        of this wine (this vintage) usually costs in a wine shop or supermarket in the country where this restaurant is (not abroad), \
        in the list's currency, your best estimate; section = the heading it was listed under, or ""; printed = the wine's words \
        exactly as they appear in the lines above (OCR slips included).\(country.isEmpty ? "" : " The restaurant is in \(country).")
        Keep the order of the list. Never invent wines that are not on it.

        \(lines.joined(separator: "\n"))
        """
    }

    /// Reads the photos into a wine list, telling `stage` how far it got. The pages are kept with it.
    static func read(_ images: [UIImage], country: String = "", stage: @escaping @MainActor (Stage) -> Void) async -> MenuScan? {
        ScanClock.shared.start()
        let spentBefore = DailyBudget.spent
        var t = Date()
        var scan = MenuScan()
        // flat and level first, so the lines (and later the highlights) are straight
        let pages = await Task.detached(priority: .userInitiated) { images.map { straighten(upright($0)) } }.value
        var all: [String] = []
        var pieces: [[MenuLine]] = []
        for p in pages {
            let r = await read(page: p)
            all += r.rows
            pieces.append(r.pieces)
        }
        ScanClock.shared.add("Read the list on the phone (\(all.count) lines)", since: t)
        guard all.count >= 2 else { return nil }
        await stage(.sorting)

        t = Date()
        let chosen = MenuCountry.currency(country)
        let local = chosen ?? Currency.code
        let parts = chunks(all)
        var answers: [[String: Any]] = []
        await withTaskGroup(of: [String: Any]?.self) { group in
            for (i, p) in parts.enumerated() {
                group.addTask {
                    await WineRecognizer.geminiJSON(prompt: prompt(p, currency: local, country: country), search: false,
                                                    what: parts.count > 1 ? "wine list, part \(i + 1)" : "wine list", daily: false, purpose: "menu")
                }
            }
            for await a in group { if let a { answers.append(a) } }
        }
        ScanClock.shared.add("Gemini sorted the list (\(parts.count) call\(parts.count == 1 ? "" : "s"))", since: t)
        guard !answers.isEmpty else { return nil }
        await stage(.matching)

        t = Date()
        scan.restaurant = answers.compactMap { ($0["r"] as? String)?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        // the currency is the country you're in (owner, 7 Dec): the one chosen under Scanning in, else home's (About you)
        scan.currency = local
        scan.country = country.isEmpty ? nil : country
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
        // shop prices for the wines our list has no local price for, asked on their own (owner, 7 Dec: asked next to the list's
        // own prices, Gemini's estimates were all about half of them, so every wine looked like the same good value)
        // owner, 8 Dec: real shop prices from a web search instead of guesses. First the prices already searched for anyone's
        // list in this region (free), then one search for the rest (kept for everyone), then a guess only where nothing was found.
        await searchShopPrices(&scan, country: country)
        let known = scan.wines.filter(\.known).count
        let regional = scan.wines.filter(\.shopFromList).count
        ScanClock.shared.add("Our wine list knew \(known) of \(scan.wines.count), \(regional) with local shop prices", since: t)
        guard !scan.wines.isEmpty else { return nil }
        await stage(.choosing)
        // the pages are kept, big enough to read, for "See on the list" and for later
        let id = scan.id
        let saved = await Task.detached(priority: .utility) { () -> Int in
            var n = 0
            for (i, p) in pages.enumerated() {
                if let d = p.jpegData(compressionQuality: 0.62), (try? d.write(to: MenuStore.pageURL(id, i), options: .atomic)) != nil { n += 1 }
            }
            return n
        }.value
        scan.pages = saved
        scan.obs = pieces
        scan = place(scan)
        scan.costUSD = max(0, DailyBudget.spent - spentBefore)
        if let first = pages.first { scan.thumb = small(first, side: 420) }
        ScanClock.shared.finish(wine: "Wine list: " + scan.title + " (\(scan.wines.count) wines)")
        return scan
    }

    /// Where a wine is on the pages (worked out by `place`).
    static func locate(_ m: MenuWine, in scan: MenuScan) -> (page: Int, rect: CGRect)? {
        guard let sp = scan.wines.first(where: { $0.id == m.id })?.spot ?? m.spot, sp.page < (scan.pages ?? 0) else { return nil }
        return (sp.page, sp.rect)
    }

    private static func fold(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Finds every wine on the photos. Each wine is matched to the piece of text that holds its rarest words (a word printed on
    /// many lines, like a heading's "Amarone" or "Château", counts little), helped by its vintage and price printed on the same
    /// row; a piece of text is given to one wine only, the best match first. The box covers the name and its vintage and price.
    static func place(_ scan: MenuScan) -> MenuScan {
        var scan = scan
        guard let pages = scan.obs, !pages.isEmpty else { return scan }
        struct Piece { var page: Int; var rect: CGRect; var words: Set<String>; var numbers: Set<String> }
        var pieces: [Piece] = []
        var df: [String: Int] = [:]
        for (p, lines) in pages.enumerated() {
            for l in lines {
                let t = fold(l.text)
                let w = Set(t.filter { $0.count >= 2 && Int($0) == nil })
                let n = Set(t.filter { Int($0) != nil })
                for x in w { df[x, default: 0] += 1 }
                pieces.append(Piece(page: p, rect: l.rect, words: w, numbers: n))
            }
        }
        let total = Double(max(1, pieces.count))
        func idf(_ w: String) -> Double { log(total / Double(1 + (df[w] ?? 0))) + 0.2 }
        let stop: Set<String> = ["the", "de", "du", "la", "le", "di", "del", "della", "et", "and", "les", "des", "il", "el", "da"]
        // the same row, to the right: the dotted leader's vintage and price
        func rowRight(_ i: Int) -> [Int] {
            let a = pieces[i]
            return pieces.indices.filter { j in
                let b = pieces[j]
                return j != i && b.page == a.page && b.rect.minX >= a.rect.midX && b.rect.minX - a.rect.maxX < 0.3
                    && abs(b.rect.midY - a.rect.midY) < max(a.rect.height, b.rect.height) * 0.6
            }
        }
        var candidates: [(wine: Int, piece: Int, score: Double, extra: [Int])] = []
        for (wi, m) in scan.wines.enumerated() {
            let printed = Set(fold(m.printed ?? "").filter { $0.count >= 2 && Int($0) == nil && !stop.contains($0) })
            let named = Set(fold(m.wine.producer + " " + m.wine.name).filter { $0.count >= 2 && Int($0) == nil && !stop.contains($0) })
            let wants = [printed, named].filter { !$0.isEmpty }
            guard !wants.isEmpty else { continue }
            let price = [m.bottle, m.glass].filter { $0 > 0 }.map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.2f", $0) }
            for (pi, pc) in pieces.enumerated() {
                // the best of the words as printed (Gemini's copy) and the wine's own producer and name (owner, 7 Dec: a wine whose
                // printed copy was off was never found); a line that is mostly this wine's words beats one that only shares a few
                // (two Laurent-Perrier lines: the Rosé goes to the Rosé)
                var score = 0.0
                for want in wants {
                    let hit = want.intersection(pc.words)
                    guard !hit.isEmpty else { continue }
                    let recall = hit.reduce(0) { $0 + idf($1) } / want.reduce(0) { $0 + idf($1) }
                    let own = pc.words.filter { !stop.contains($0) }
                    let precision = own.isEmpty ? 0 : hit.reduce(0) { $0 + idf($1) } / own.reduce(0) { $0 + idf($1) }
                    score = max(score, recall + 0.25 * precision)
                }
                score += Double(named.subtracting(printed).intersection(pc.words).count) * 0.04
                guard score >= 0.3 else { continue }
                var extra: [Int] = []
                var numbers = pc.numbers
                let right = rowRight(pi)
                for j in right { numbers.formUnion(pieces[j].numbers) }
                if !m.wine.vintage.isEmpty, numbers.contains(m.wine.vintage) { score += 0.15 }
                if price.contains(where: { p in numbers.contains(p) || numbers.contains(p.replacingOccurrences(of: ".", with: "")) }) { score += 0.3 }
                // the vintage and price beside the name (only short number pieces, not the next wine)
                extra = right.filter { pieces[$0].words.count <= 1 && !pieces[$0].numbers.isEmpty }
                candidates.append((wi, pi, score, extra))
            }
        }
        var usedWine = Set<Int>(), usedPiece = Set<Int>()
        // first the sure matches, one line per wine; then every wine still without a place takes its best line even if it is
        // shared or a weaker match, so a pick is never missing from the photo
        let sorted = candidates.sorted(by: { $0.score > $1.score })
        let sure = sorted.filter { $0.score >= 0.5 }
        let order = sure.map { ($0, false) } + sorted.map { ($0, true) }
        for (c, relaxed) in order {
            guard !usedWine.contains(c.wine), relaxed || !usedPiece.contains(c.piece) else { continue }
            usedWine.insert(c.wine); usedPiece.insert(c.piece)
            var r = pieces[c.piece].rect
            for j in c.extra { r = r.union(pieces[j].rect) }
            // a wine often takes two lines ("Pinot Noir  $60" over "Scar of the Sea, Santa Maria Valley, CA 2020"): the line just above
            // or below that starts in the same column and shares its words or its price joins the box
            let m = scan.wines[c.wine]
            let mine = Set(fold((m.printed ?? "") + " " + m.wine.producer + " " + m.wine.name).filter { $0.count >= 2 && Int($0) == nil && !stop.contains($0) })
            let price = [m.bottle, m.glass].filter { $0 > 0 }.map { String(Int($0.rounded())) }
            let base = pieces[c.piece]
            for (j, q) in pieces.enumerated() where j != c.piece && q.page == base.page && !usedPiece.contains(j) {
                let gap = q.rect.minY >= base.rect.maxY ? q.rect.minY - base.rect.maxY : base.rect.minY - q.rect.maxY
                guard gap >= -0.002, gap < base.rect.height * 0.9, abs(q.rect.minX - base.rect.minX) < 0.06 else { continue }
                if !mine.intersection(q.words).isEmpty || price.contains(where: { q.numbers.contains($0) }) {
                    r = r.union(q.rect); usedPiece.insert(j)
                    for k in rowRight(j) where pieces[k].words.count <= 1 && !pieces[k].numbers.isEmpty { r = r.union(pieces[k].rect) }
                }
            }
            scan.wines[c.wine].spot = MenuSpot(page: pieces[c.piece].page, x: r.minX, y: r.minY, w: r.width, h: r.height)
        }
        return scan
    }

    /// A list saved before the photos kept every piece of text: reads its pages again (on the phone, free) and finds the wines.
    static func relocate(_ scan: MenuScan) async -> MenuScan? {
        guard scan.obs == nil, (scan.pages ?? 0) > 0 else { return nil }
        var s = scan
        var obs: [[MenuLine]] = []
        for i in 0..<(scan.pages ?? 0) {
            guard let img = MenuStore.page(scan.id, i) else { obs.append([]); continue }
            obs.append(await read(page: img).pieces)
        }
        s.obs = obs
        return await Task.detached(priority: .utility) { place(s) }.value
    }

    /// Wines searched on the web per list, at most (the ones Gemini is unsure of, dearest first).
    static let searchMax = 10

    /// The key a searched shop price is kept under (the shared price list's key: wine key + colour).
    static func shopKey(_ w: WineIdentity) -> String { WineDB.key(w) + "|" + w.style.lowercased() }

    /// Shop prices for the wines our own list has no local price for: the shared searched prices of this region first (free),
    /// then Gemini's own knowledge with a "sure" flag (no search), then ONE Google-searched call for at most `searchMax` wines it
    /// was unsure of, whose answers are shared for the next list. Searched and shared prices set `shopFromList`.
    static func searchShopPrices(_ scan: inout MenuScan, country: String) async {
        let region = PriceRegion.of(currency: scan.currency) ?? scan.currency.uppercased()
        let place = country.isEmpty || country == "Europe" ? (PriceRegion.of(currency: scan.currency).map(PriceRegion.name) ?? "the country whose currency is \(scan.currency)") : country
        var todo = scan.wines.indices.filter { !scan.wines[$0].shopFromList && !(scan.wines[$0].wine.name.isEmpty && scan.wines[$0].wine.producer.isEmpty) }
        guard !todo.isEmpty else { return }
        let t = Date()
        // 1. already searched (by anyone, for a list in this region, in the last six months)
        let known = await PriceCloud.shopPrices(keys: todo.map { shopKey(scan.wines[$0].wine) }, region: region)
        for i in todo {
            guard let hit = known[shopKey(scan.wines[i].wine)] else { continue }
            scan.wines[i].shop = hit.currency.isEmpty || hit.currency == scan.currency ? hit.price : Currency.convert(hit.price, from: hit.currency, to: scan.currency)
            scan.wines[i].shopFromList = true
            scan.wines[i].shopWhere = place
        }
        todo = todo.filter { !scan.wines[$0].shopFromList }
        ScanClock.shared.add("Shop prices already searched: \(known.count)", since: t)
        guard !todo.isEmpty else { return }
        // 2. Gemini's own knowledge (no search), with how sure it is: famous, widely sold wines need no search
        let est = await shopEstimates(todo.map { scan.wines[$0] }, currency: scan.currency, country: country)
        var unsure: [Int] = []
        for (k, i) in todo.enumerated() {
            let e: (price: Double, sure: Bool) = k < est.count ? est[k] : (price: 0, sure: false)
            if e.price > 0 { scan.wines[i].shop = e.price; scan.wines[i].shopWhere = "" }
            if !(e.price > 0 && e.sure) { unsure.append(i) }
        }
        // 3. a web search only for the wines it is unsure of (owner, 8 Dec), at most `searchMax` per list, the dearest first
        //    (they decide the value picks); Google bills each search Gemini runs, about one or two a wine
        unsure.sort { scan.wines[$0].bottleEquivalent > scan.wines[$1].bottleEquivalent }
        todo = Array(unsure.prefix(searchMax))
        ScanClock.shared.add("Shop prices Gemini knows: \(est.filter { $0.sure && $0.price > 0 }.count); to search: \(todo.count) of \(unsure.count)", since: t)
        guard !todo.isEmpty else { return }
        let wines = todo.map { scan.wines[$0].wine }
        let currency = scan.currency
        let size = searchMax
        var found = [Int: (price: Double, url: String?)]()
        await withTaskGroup(of: [(Int, Double, String?)].self) { group in
            for start in stride(from: 0, to: wines.count, by: size) {
                let part = Array(wines[start..<min(wines.count, start + size)])
                group.addTask {
                    let lines = part.enumerated().map { i, w in
                        "\(i). " + [w.producer, w.name, w.vintage.isEmpty ? "" : "vintage " + w.vintage, w.region, w.country]
                            .filter { !$0.isEmpty }.joined(separator: " | ")
                    }
                    let prompt = """
                    Find what each wine below costs in wine shops in \(place). Search the web for the exact wine (producer, name and vintage \
                    when given) on shop sites and price comparison sites; one search a wine at most, and search several wines together \
                    when you can, and give the usual price of ONE 750 ml bottle in \(currency) \
                    (convert when the shop uses another currency; a case or magnum price divided down to one 750 ml bottle). \
                    Use shops in \(place) when you can find them, else the nearest country's shops. Never a restaurant price, never an auction. \
                    0 when you cannot find this exact wine (another vintage of it is fine).
                    Answer with ONE JSON object, no other text: {"p": [{"i": line number, "price": number, "url": "the shop page used"}, ...]}

                    \(lines.joined(separator: "\n"))
                    """
                    let a = await WineRecognizer.geminiJSON(prompt: prompt, search: true, what: "wine list shop price search", daily: false, purpose: "menu")
                    return ((a?["p"] as? [[String: Any]]) ?? []).compactMap { o in
                        guard let i = (o["i"] as? NSNumber)?.intValue, i >= 0, i < part.count else { return nil }
                        let v = (o["price"] as? NSNumber)?.doubleValue ?? Double("\(o["price"] ?? "")".filter { $0.isNumber || $0 == "." }) ?? 0
                        let url = (o["url"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil }
                        return v > 0 ? (start + i, v, url) : nil
                    }
                }
            }
            for await rows in group { for (k, v, url) in rows { found[k] = (v, url) } }
        }
        var share: [[String: Any]] = []
        for (k, hit) in found {
            let i = todo[k]
            let w = scan.wines[i].wine
            scan.wines[i].shop = hit.price
            scan.wines[i].shopFromList = true
            scan.wines[i].shopWhere = place
            share.append(["key": shopKey(w), "style": w.style, "price": hit.price, "currency": currency,
                          "usd": Currency.convert(hit.price, from: currency, to: "USD"), "name": w.name, "producer": w.producer,
                          "vintage": w.vintage, "url": hit.url ?? "", "source": "Web search"])
        }
        PriceCloud.shareShopPrices(share, region: region)
        ScanClock.shared.add("Shop prices searched: \(found.count) of \(todo.count)", since: t)
    }

    /// What each wine costs in a shop where the restaurant is, asked without the list's prices in view. 0 = not known.
    static func shopEstimates(_ wines: [MenuWine], currency: String, country: String) async -> [(price: Double, sure: Bool)] {
        let place = country.isEmpty ? "the country whose currency is \(currency)" : country
        var out = [(price: Double, sure: Bool)](repeating: (0, false), count: wines.count)
        let size = 70
        await withTaskGroup(of: (Int, [Double], [Bool]).self) { group in
            for start in stride(from: 0, to: wines.count, by: size) {
                let part = Array(wines[start..<min(wines.count, start + size)])
                group.addTask {
                    let lines = part.enumerated().map { i, m in
                        "\(i). " + [m.wine.producer, m.wine.name, m.wine.vintage, m.wine.region, m.wine.country].filter { !$0.isEmpty }.joined(separator: " | ")
                    }
                    let prompt = """
                    For each wine below, what does a 750 ml bottle usually cost in a wine shop or supermarket in \(place), in \(currency)? \
                    Use what you know of its normal retail price (famous estates and great vintages cost much more; everyday wines less). \
                    Never base it on a restaurant's price. 0 when you really don't know the wine.
                    "s": true only when you know this exact wine and its usual shop price well (a famous or widely sold wine); \
                    false when you are guessing from its region, grape or producer.
                    Answer with ONE JSON object, no other text: {"p": [price for line 0, price for line 1, ...], "s": [true/false for line 0, ...]} \
                    (same order).

                    \(lines.joined(separator: "\n"))
                    """
                    let a = await WineRecognizer.geminiJSON(prompt: prompt, search: false, what: "wine list shop prices", daily: false, purpose: "menu")
                    let ps = ((a?["p"] as? [Any]) ?? []).map { v -> Double in
                        if let d = v as? Double { return d }
                        if let i = v as? Int { return Double(i) }
                        return Double("\(v)".filter { $0.isNumber || $0 == "." }) ?? 0
                    }
                    let ss = ((a?["s"] as? [Any]) ?? []).map { ($0 as? Bool) ?? false }
                    return (start, ps, ss)
                }
            }
            for await (start, ps, ss) in group {
                for (k, v) in ps.enumerated() where start + k < out.count { out[start + k] = (v, k < ss.count && ss[k]) }
            }
        }
        return out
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
        let printed = str(at(11))
        m.printed = printed.isEmpty ? nil : printed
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
        // only shops of the list's own region count (owner, 7 Dec): a wine list in Europe is compared with European shop prices,
        // never American ones (wine costs much more there); without them, Gemini's estimate for a shop in the list's country stands
        let region = PriceRegion.of(currency: currency)
        if let p = PriceBook.shared.price(for: m.wine, region: region), p.average > 0, !p.isEstimate {
            if region != nil, p.region == region {
                m.shop = Currency.convert(p.average, from: p.currency, to: currency)
                m.shopFromList = true
                m.shopWhere = PriceRegion.name(region!)
            } else if m.shop <= 0 {
                // nothing better: the price elsewhere, converted, marked as an estimate
                m.shop = Currency.convert(p.average, from: p.currency, to: currency)
                m.shopWhere = p.region.map(PriceRegion.name) ?? ""
            }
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
    case great = "Great value", good = "Good value", fair = "Fair price", pricey = "Pricey", steep = "Steep"
    init?(_ markup: Double?) {
        guard let m = markup else { return nil }
        self = m <= 2.3 ? .great : m <= 3.3 ? .fair : m <= 4.3 ? .pricey : .steep
    }
    /// The tag against the rest of the list (owner, 7 Dec: when every wine is about the same markup, they still run from best
    /// to worst). `place` = 0 for the best value, 1 for the worst. A very high markup is never better than Pricey/Steep,
    /// a very low one never worse than Great value.
    init(markup m: Double, place: Double) {
        var t: ValueTag = place < 0.2 ? .great : place < 0.5 ? .good : place < 0.8 ? .fair : .pricey
        if m <= 1.6 { t = .great }
        if m > 3.6, t == .great || t == .good || t == .fair { t = .pricey }
        if m > 4.3 { t = .steep }
        self = t
    }
    var color: Color {
        switch self {
        case .great: return Palette.correct
        case .good: return Color.dynamic("#4E8A3A", "#9ACB82")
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

    static func of(_ m: MenuWine, taste t: MenuTaste, currency: String, rank: (tag: ValueTag, n: Int, of: Int)? = nil) -> MenuScore {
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
        // something new: a grape you have never tasted (with no tastings yet: a grape off the beaten track)
        if !names.isEmpty, !t.triedGrapes.isEmpty, grapes.allSatisfy({ !t.triedGrapes.contains($0) && !t.cellarGrapes.contains($0) }) {
            why.append(MenuReason(kind: .new, text: "New to you: you haven't tasted \(names[0]) yet"))
        } else if t.triedGrapes.isEmpty, let g = m.wine.grapes.compactMap(matchGrape).first, g.level >= 3 {
            why.append(MenuReason(kind: .new, text: "Worth discovering: \(g.name) is off the beaten track"))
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
        let tag = rank?.tag ?? ValueTag(m.markup)
        if let mk = m.markup, let tag {
            let times = String(format: "%.1f", mk)
            let shop = MenuMoney.text(m.shop, currency)
            let place = rank.map { " · #\($0.n) of \($0.of) for value" } ?? ""
            switch tag {
            case .great:
                score += 8
                why.append(MenuReason(kind: .value, text: "\(times)× its shop price (about \(shop)), among the best value here\(place)"))
            case .good:
                score += 5
                why.append(MenuReason(kind: .value, text: "\(times)× its shop price (about \(shop)), better than most\(place)"))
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
    struct Pick: Identifiable {
        var id: String { label }
        var label: String
        var icon: String
        var wine: MenuWine
        var score: MenuScore
        /// Each pick has its own colour, the same on its card, in the chart and on the list photo.
        var color: Color {
            switch label {
            case "Best value": return Palette.correct
            case "Something new": return Palette.slate
            default: return Palette.wine
            }
        }
        /// Every pick is marked on the list photo.
        var marked: Bool { true }
    }
    /// Always the three best (owner, 7 Dec): best for you, best value, something new.
    var picks: [Pick] = []
    /// With a price range chosen: the whole list's picks that are outside it and better than the ones inside it.
    var better: [Pick] = []
    var scores: [UUID: MenuScore] = [:]

    /// True when no wine was in the chosen price range, so the picks come from the whole list.
    var outsideBudget = false

    init(_ scan: MenuScan, taste: MenuTaste, budget: MenuBudget = MenuBudget()) {
        // value against the rest of the list: lowest markup first
        let byValue = scan.wines.filter { $0.markup != nil }.sorted { ($0.markup ?? 9) < ($1.markup ?? 9) }
        var valueRank: [UUID: (tag: ValueTag, n: Int, of: Int)] = [:]
        for (i, w) in byValue.enumerated() {
            let place = byValue.count > 1 ? Double(i) / Double(byValue.count - 1) : 0
            valueRank[w.id] = (ValueTag(markup: w.markup ?? 3, place: place), i + 1, byValue.count)
        }
        var sc: [UUID: MenuScore] = [:]
        for w in scan.wines { sc[w.id] = MenuScore.of(w, taste: taste, currency: scan.currency, rank: valueRank[w.id]) }
        let fit: (MenuWine) -> Int = { sc[$0.id]?.fit ?? 0 }
        let isNew: (MenuWine) -> Bool = { w in (sc[w.id]?.reasons ?? []).contains { $0.kind == .new } }
        let rank: (MenuWine) -> Double = { Double(fit($0)) - ($0.markup ?? 3) * 2 }
        let forYou = taste.isEmpty ? "Our pick" : "Best for you"
        func choose(_ wines: [MenuWine]) -> [Pick] {
            var used = Set<UUID>()
            var out: [Pick] = []
            func take(_ label: String, _ icon: String, _ list: [MenuWine]) {
                guard let w = list.first(where: { !used.contains($0.id) }), let score = sc[w.id] else { return }
                used.insert(w.id)
                out.append(Pick(label: label, icon: icon, wine: w, score: score))
            }
            // best for you: fit first, value as the tie-break
            take(forYou, "heart.fill", wines.sorted { rank($0) > rank($1) })
            // best value: the lowest markup among the wines that suit you (any wine with a markup when none suits well enough)
            let valued = wines.filter { $0.markup != nil }.sorted { ($0.markup ?? 9) < ($1.markup ?? 9) }
            take("Best value", "tag.fill", valued.filter { fit($0) >= 45 }.isEmpty ? valued : valued.filter { fit($0) >= 45 })
            // something new (else the best-suited wine not picked yet, so there are always three)
            let fresh = wines.filter { isNew($0) && fit($0) >= 40 }.sorted { fit($0) > fit($1) }
            take("Something new", "sparkles", fresh.isEmpty ? wines.filter(isNew).sorted { fit($0) > fit($1) } : fresh)
            return out
        }
        let whole = choose(scan.wines)
        if budget.isEmpty {
            picks = whole
        } else {
            let inside = scan.wines.filter { budget.holds($0) }
            if inside.isEmpty {
                outsideBudget = true
                picks = whole
            } else {
                picks = choose(inside)
                // the whole list's pick of each kind, when it is outside the range and better than the one inside it
                for w in whole where !budget.holds(w.wine) {
                    let mine = picks.first { $0.label == w.label }
                    let isBetter: Bool
                    switch w.label {
                    case "Best value": isBetter = mine == nil || (w.wine.markup ?? 9) < (mine?.wine.markup ?? 9) - 0.1
                    default: isBetter = mine == nil || rank(w.wine) > rank(mine!.wine) + 3
                    }
                    if isBetter { better.append(w) }
                }
            }
        }
        scores = sc
    }
}

/// The price ranges chosen on the start page (a bottle's price on the list; any of them).
struct MenuBudget: Equatable {
    static let ranges: [(lo: Double, hi: Double, name: String)] = [(50, 75, "50–75"), (75, 100, "75–100"), (100, 150, "100–150"),
                                                                    (150, 200, "150–200"), (200, .infinity, "200+")]
    var on: Set<Int> = []
    var isEmpty: Bool { on.isEmpty }
    init(_ stored: String = "") { on = Set(stored.split(separator: ",").compactMap { Int($0) }.filter { $0 < Self.ranges.count }) }
    var stored: String { on.sorted().map(String.init).joined(separator: ",") }
    func holds(_ m: MenuWine) -> Bool {
        let p = m.bottle > 0 ? m.bottle : m.bottleEquivalent
        return on.contains { i in p >= Self.ranges[i].lo && p < Self.ranges[i].hi }
    }
}

/// Where the list is: chosen on the start page when it differs from home (a trip), else worked out from the list's prices.
enum MenuCountry {
    static let choices: [(name: String, currency: String)] = [
        ("United Kingdom", "GBP"), ("United States", "USD"), ("France", "EUR"), ("Italy", "EUR"), ("Spain", "EUR"), ("Portugal", "EUR"),
        ("Germany", "EUR"), ("Netherlands", "EUR"), ("Belgium", "EUR"), ("Ireland", "EUR"), ("Austria", "EUR"), ("Greece", "EUR"),
        ("Switzerland", "CHF"), ("Canada", "CAD"), ("Australia", "AUD"), ("New Zealand", "NZD"), ("South Africa", "ZAR"),
        ("United Arab Emirates", "AED"), ("Japan", "JPY"), ("Hong Kong", "HKD"), ("Singapore", "SGD"), ("Denmark", "DKK"),
        ("Sweden", "SEK"), ("Norway", "NOK"), ("Mexico", "MXN"), ("Brazil", "BRL"), ("Argentina", "ARS"), ("Chile", "CLP"),
    ]
    static func currency(_ country: String) -> String? { choices.first { $0.name == country }?.currency }
    /// A country for a list scanned on Automatic: home when the currency is home's, else the currency's main country.
    static func guess(currency: String) -> String {
        if let h = currency == Currency.code ? home : nil, !h.isEmpty { return h }
        switch currency {
        case "EUR": return "Europe"
        default: return choices.first { $0.currency == currency }?.name ?? currency
        }
    }
    /// Home, from About you ("" when never given: the wine list page asks before the first scan).
    static var home: String { UserDefaults.standard.string(forKey: "jero.country") ?? "" }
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
    @State private var pages: [UIImage] = []
    @State private var camera = false
    @State private var shot: UIImage? = nil
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var stage: MenuReader.Stage? = nil
    @State private var result: MenuScan? = nil
    @State private var failed = false
    @State private var capped = false     // this month's wine lists are used
    @State private var store = MenuStore.shared
    @State private var width: CGFloat = 0
    @AppStorage(AIConsent.key) private var aiAllowed = true
    @Environment(JournalStore.self) private var journal
    @AppStorage("jero.menuCountry") private var country = ""        // "" = home (the "Scanning in" picker was removed, owner 7 Dec)
    @AppStorage("jero.country") private var homeCountry = ""
    @State private var askHome: (() -> Void)? = nil
    /// Automatic needs to know where you live (owner, 7 Dec): asked once, before the first photo, when About you has no country.
    private func needHome(_ then: @escaping () -> Void) {
        if country.isEmpty && homeCountry.isEmpty { askHome = then } else { then() }
    }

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
        .background(GeometryReader { g in
            Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w }
        })
        .environment(\.menuWide, width >= AdaptiveLayout.twoPaneThreshold)
        .cameraPicker(request: $camera, image: $shot)
        .onAppear { if !country.isEmpty { country = "" } }   // an old "Scanning in" choice: lists now use home's shops and currency
        .sheet(isPresented: Binding(get: { askHome != nil }, set: { if !$0 { askHome = nil } })) {
            HomeCountrySheet { name in
                homeCountry = name
                if let code = Currency.forCountry(named: name), Currency.choices.contains(code) { Currency.code = code }
                CloudSync.shared.profileChanged()
                let then = askHome
                askHome = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { then?() }
            }
            .presentationDetents([.large])
        }
        .onChange(of: shot) { _, img in if let img { if pages.count < MenuQuota.maxPages { pages.append(img) }; shot = nil } }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                for it in items {
                    // the library photo is kept big (the small print has to stay readable)
                    if let d = try? await it.loadTransferable(type: Data.self),
                       let img = await Task.detached(priority: .userInitiated, operation: { UIImage.jeroThumbnail(from: d, maxSide: 2400) }).value {
                        if pages.count < MenuQuota.maxPages { pages.append(img) }
                    }
                }
                pickerItems = []
            }
        }
        .alert("You've reached this month's limit", isPresented: $capped) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Unfortunately you've used your \(MenuQuota.perMonth) wine list scans for this month. The team is working hard to raise the limit. Your scans come back on \(MenuQuota.resets).")
        }
        .alert("We couldn't read this list", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try a sharper photo, flat and in good light, with the wine names and prices in view. This one didn't count toward your monthly scans.")
        }
    }

    @ViewBuilder private var start: some View {
        if width >= AdaptiveLayout.twoPaneThreshold {
            HStack(spacing: 0) {
                MenuPagesPane(pages: pages).frame(width: width / 2)
                Rectangle().fill(Palette.line.opacity(0.6)).frame(width: 0.5)
                startScroll.frame(width: width / 2 - 0.5)
                    .environment(\.windowWidth, width / 2).environment(\.isWide, false)
            }
        } else {
            startScroll
        }
    }

    private var startScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScreenHeader(eyebrow: "At the restaurant", title: "Scan a wine list",
                             subtitle: "Photograph the list and Jero picks the wines you'll like and the ones that are good value.")
                MenuHowItWorks()
                if TasteQuiz.saved == nil && journal.cellar.isEmpty && journal.entries.isEmpty {
                    MenuQuizCard()
                }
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
                    Button("Read \(pages.count == 1 ? "this list" : "these \(pages.count) pages")") { if MenuQuota.canScan { needHome { go() } } else { capped = true } }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!aiAllowed)
                }
                if pages.count < MenuQuota.maxPages {
                    HStack(spacing: 10) {
                        Button { if MenuQuota.canScan { needHome { camera = true } } else { capped = true } } label: {
                            Label(pages.isEmpty ? "Take a photo" : "Add a page", systemImage: "camera")
                        }
                        .buttonStyle(pages.isEmpty ? AnyButtonStyle(PrimaryButtonStyle()) : AnyButtonStyle(SecondaryButtonStyle(color: Palette.wine)))
                        PhotosPicker(selection: $pickerItems, maxSelectionCount: MenuQuota.maxPages - pages.count, matching: .images) {
                            Image(systemName: "photo.on.rectangle").font(.system(size: 18, weight: .medium)).foregroundStyle(Palette.wine)
                                .frame(width: 52, height: 52)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
                        }
                        .accessibilityLabel("Choose from library")
                    }
                }
                Text(MenuQuota.left == 0 ? "You've used this month's \(MenuQuota.perMonth) wine lists. More on \(MenuQuota.resets)."
                                         : "\(MenuQuota.left) of \(MenuQuota.perMonth) wine lists left this month.")
                    .font(.jero(size: 12)).foregroundStyle(Palette.inkFaint)
                if !aiAllowed {
                    Text("Identifying wines with AI is off (Settings > Privacy), so lists can't be read.")
                        .font(.jero(size: 12.5)).foregroundStyle(Palette.inkSoft)
                }
                if !store.scans.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle(text: "Your wine lists")
                        GroupCard {
                            ForEach(Array(store.scans.enumerated()), id: \.element.id) { i, s in
                                NavigationLink(value: s) { MenuScanRow(scan: s) }.buttonStyle(RowPressStyle())
                                    .contextMenu {
                                        Button("Delete this list", systemImage: "trash", role: .destructive) { store.remove(s) }
                                    }
                                if i < store.scans.count - 1 { Hairline().padding(.leading, 70) }
                            }
                        }
                        Text("Kept with their photos on this phone and in iCloud. Touch and hold a list to delete it.")
                            .font(.jero(size: 12)).foregroundStyle(Palette.inkFaint)
                    }
                }
            }
            .padding(.horizontal, Metrics.margin).padding(.vertical, 12)
            .readable(640)
        }
        .scrollIndicators(.hidden)
    }

    private func go() {
        guard MenuQuota.canScan else { capped = true; return }
        MenuQuota.spend()
        let imgs = pages
        withAnimation { stage = .reading }
        Task {
            let r = await MenuReader.read(imgs, country: country) { s in withAnimation { stage = s } }
            if let r {
                store.add(r)
                PriceCloud.shareMenu(r)
                Usage.count("wine list scan")
                try? await Task.sleep(nanoseconds: 450_000_000)
                withAnimation(.easeInOut(duration: 0.35)) { result = r }
                Haptics.success()
            } else {
                MenuQuota.refund()   // nothing was read: the scan doesn't count
                stage = nil
                failed = true
            }
        }
    }
}

/// Wine lists: 8 a month (was 10) for everyone, Plus included (owner, 7 Dec), counted in the Keychain so a reinstall doesn't reset it.
enum MenuQuota {
    /// Pages per wine list (owner, 8 Dec: one page for now; was 3).
    static let maxPages = 1
    /// Wine lists a month (owner, 8 Dec: 8; each one searches the web for shop prices).
    static let perMonth = 8
    private static var month: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM"
        return f.string(from: .now)
    }
    static var used: Int {
        guard let s = SecureStore.string("menuScans"), s.hasPrefix(month + ":") else { return 0 }
        return Int(s.dropFirst(month.count + 1)) ?? 0
    }
    static var left: Int { max(0, perMonth - used) }
    static var canScan: Bool { left > 0 }
    static func spend() { SecureStore.setString(month + ":" + String(used + 1), "menuScans") }
    /// A list that couldn't be read gives its scan back.
    static func refund() { if used > 0 { SecureStore.setString(month + ":" + String(used - 1), "menuScans") } }
    /// "1 January": when the next month's lists open.
    static var resets: String {
        let cal = Calendar.current
        let next = cal.date(byAdding: .month, value: 1, to: cal.date(from: cal.dateComponents([.year, .month], from: .now)) ?? .now) ?? .now
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMMM")
        return f.string(from: next)
    }
}

/// The open Duo: the wine list's pages on the left (like the label scanner), the controls on the right.
private struct MenuPagesPane: View {
    let pages: [UIImage]
    var body: some View {
        ZStack {
            if let img = pages.last {
                Color.clear.overlay { Image(uiImage: img).resizable().scaledToFill() }.clipped()
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        if pages.count > 1 {
                            Text("Page \(pages.count) of \(pages.count)").font(.jero(size: 12, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 10).padding(.vertical, 5).background(Capsule().fill(.black.opacity(0.45))).padding(12)
                        }
                    }
            } else {
                RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.wineSoft)
                VStack(spacing: 12) {
                    Image(systemName: "list.bullet.rectangle.portrait").font(.system(size: 44, weight: .light)).foregroundStyle(Palette.wine)
                    Text("Your wine list shows here").font(.system(size: 15)).foregroundStyle(Palette.inkSoft)
                }
            }
        }
        .padding(Metrics.margin)
    }
}

private struct MenuWideKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The wine list screens are wide enough for two panes (the open Duo held sideways).
    var menuWide: Bool {
        get { self[MenuWideKey.self] }
        set { self[MenuWideKey.self] = newValue }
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
            step("camera.viewfinder", "Snap", MenuQuota.maxPages == 1 ? "One page" : "Up to \(MenuQuota.maxPages) pages")
            arrow
            step("text.magnifyingglass", "We read it", "Every wine, priced")
            arrow
            step("heart.text.square", "You choose", "Picks, with reasons")
        }
        .padding(.vertical, 11).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.wineSoft.opacity(0.6)))
    }
    private var arrow: some View {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.wine.opacity(0.4)).padding(.top, 13)
    }
    private func step(_ icon: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 19, weight: .light)).foregroundStyle(Palette.wine)
                .frame(width: 38, height: 38).background(Circle().fill(Palette.card))
            Text(title).font(.jero(size: 13.5, weight: .semibold)).foregroundStyle(Palette.ink)
            Text(detail).font(.jero(size: 11.5)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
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
                row(.matching, "Checking shop prices near you")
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

/// The scanned list. On a phone: the picks, the list photos, the price chart and every wine, one under the other. On the open
/// Duo held sideways: every wine on the left, and on the right the three picks, or the wine you tapped.
struct MenuResultView: View {
    @State private var scan: MenuScan
    init(scan: MenuScan) { _scan = State(initialValue: scan) }
    @Environment(JournalStore.self) private var journal
    @AppStorage("jero.menuBudget") private var budgetStored = ""
    @State private var showAll = false
    @Environment(\.menuWide) private var wide
    @State private var sort = 0          // 0 for you, 1 value, 2 price
    @State private var colour = "all"
    @State private var open: MenuWine? = nil          // the sheet (phone)
    @State private var side: MenuWine? = nil          // the right pane (Duo)
    @State private var pagesAt: MenuPagesView.Start? = nil

    var body: some View {
        let taste = MenuTaste.from(entries: journal.entries, cellar: journal.cellar)
        let picks = MenuPicks(scan, taste: taste, budget: MenuBudget(budgetStored))
        Group {
            if wide {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            header(taste: taste)
                            pagesStrip(picks)
                            if scan.wines.contains(where: { $0.markup != nil }) { MenuValueChart(scan: scan, picks: picks) }
                            allWines(picks)
                            footer
                        }
                        .padding(.horizontal, Metrics.margin).padding(.top, 8)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxWidth: .infinity)
                    Rectangle().fill(Palette.line).frame(width: 0.5).ignoresSafeArea()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if let w = side {
                                Button { withAnimation(.easeInOut(duration: 0.25)) { side = nil } } label: {
                                    Label("Our picks", systemImage: "chevron.left").font(.jero(size: 14.5, weight: .semibold))
                                }
                                .foregroundStyle(Palette.wine)
                                MenuWineDetail(item: w, score: picks.scores[w.id], currency: scan.currency,
                                               onList: MenuReader.locate(w, in: scan) == nil ? nil : { pagesAt = .init(highlight: [w.id]) })
                                    .id(w.id)
                                    .transition(.opacity)
                            } else {
                                SectionTitle(text: "Our picks")
                                picksColumn(picks)
                            }
                        }
                        .padding(.horizontal, Metrics.margin).padding(.top, 8).padding(.bottom, 20)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxWidth: .infinity)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        header(taste: taste)
                        picksColumn(picks)
                        pagesStrip(picks)
                        if scan.wines.contains(where: { $0.markup != nil }) { MenuValueChart(scan: scan, picks: picks) }
                        allWines(picks)
                        footer
                    }
                    .padding(.horizontal, Metrics.margin).padding(.top, 8)
                }
                .scrollIndicators(.hidden)
            }
        }
        .background(Palette.paper.ignoresSafeArea())
        .sheet(item: $open) { w in
            NavigationStack {
                ScrollView {
                    MenuWineDetail(item: w, score: picks.scores[w.id], currency: scan.currency,
                                   onList: MenuReader.locate(w, in: scan) == nil ? nil : {
                                       open = nil
                                       DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { pagesAt = .init(highlight: [w.id]) }
                                   })
                        .padding(.horizontal, Metrics.margin).padding(.vertical, 12)
                }
                .background(Palette.paper.ignoresSafeArea())
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { open = nil } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)) }
                            .foregroundStyle(Palette.ink).accessibilityLabel("Close")
                    }
                }
            }
        }
        .fullScreenCover(item: $pagesAt) { st in
            MenuPagesView(scan: scan, picks: picks, start: st)
        }
        .task(id: scan.id) {
            // lists read before the photos kept every piece of text: found again on the phone, in the background
            if let s = await MenuReader.relocate(scan) { scan = s; MenuStore.shared.update(s) }
        }
    }

    private func show(_ w: MenuWine) {
        if wide { withAnimation(.easeInOut(duration: 0.25)) { side = w } } else { open = w }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Shop prices are from shops in the same part of the world as the list when our wine list has them, else estimates for a shop there. A guide, not a quote.")
                .font(.jero(size: 12)).foregroundStyle(Palette.inkFaint).fixedSize(horizontal: false, vertical: true)
            Color.clear.frame(height: 20)
        }
    }

    /// "There are better options in other price ranges (100–150)."
    private func betterNote(_ picks: MenuPicks) -> String {
        var names: [String] = []
        for p in picks.better {
            let price = p.wine.bottle > 0 ? p.wine.bottle : p.wine.bottleEquivalent
            let name = price < MenuBudget.ranges[0].lo ? "under \(Int(MenuBudget.ranges[0].lo))"
                : (MenuBudget.ranges.first { price >= $0.lo && price < $0.hi }?.name ?? "")
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        let ranges = names.isEmpty ? "" : " (" + names.joined(separator: ", ") + ")"
        return "There are better options in other price ranges\(ranges)."
    }

    private func picksColumn(_ picks: MenuPicks) -> some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Choose your price").font(.sectionTitle).foregroundStyle(Palette.ink)
                    Spacer()
                    Text("A bottle, in \(scan.currency)").font(.jero(size: 12)).foregroundStyle(Palette.inkSoft)
                }
                MenuBudgetChips(stored: $budgetStored)
                if picks.outsideBudget {
                    Text("Nothing on this list is in your price range, so these are from the whole list.")
                        .font(.jero(size: 12)).foregroundStyle(Palette.inkSoft)
                }
            }
            // with a price range chosen only its own picks show; a short note says when other ranges have better ones (owner, 8 Dec)
            if !picks.better.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.up.right.circle.fill").foregroundStyle(Palette.wine)
                    Text(betterNote(picks)).font(.jero(size: 13)).foregroundStyle(Palette.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Palette.wine.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            ForEach(picks.picks) { p in
                Button { show(p.wine) } label: { MenuPickCard(pick: p, currency: scan.currency) }
                    .buttonStyle(PressableStyle())
            }
            if (scan.pages ?? 0) > 0, picks.picks.contains(where: { $0.marked && MenuReader.locate($0.wine, in: scan) != nil }) {
                Button { pagesAt = .init(highlight: picks.picks.filter(\.marked).map(\.wine.id)) } label: {
                    Label("See them on the wine list", systemImage: "viewfinder")
                }
                .buttonStyle(SecondaryButtonStyle(color: Palette.wine))
            }
        }
    }

    private func header(taste: MenuTaste) -> some View {
        let marks = scan.wines.compactMap(\.markup)
        let avg = marks.isEmpty ? nil : marks.reduce(0, +) / Double(marks.count)
        return VStack(alignment: .leading, spacing: 14) {
            // the same header as every other screen
            ScreenHeader(eyebrow: "Wine list · " + scan.date.formatted(date: .abbreviated, time: .omitted), title: scan.title,
                         subtitle: taste.isEmpty ? "Taste a few wines in your journal and these picks get more personal."
                                                 : "Picked from your tastings, cellar and taste.")
            // the wine count takes two thirds, the average markup one third
            GeometryReader { g in
                HStack(spacing: 10) {
                    stat("\(scan.wines.count)", "wines on the list").frame(width: (g.size.width - 10) * 2 / 3)
                    stat(avg.map { String(format: "%.1f×", $0) } ?? "–", "avg markup")
                }
            }
            .frame(height: 64)
        }
    }

    private func stat(_ v: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.numeric(20, .semibold)).foregroundStyle(Palette.ink)
            Text(label).font(.jero(size: 11.5)).foregroundStyle(Palette.inkSoft).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
    }

    /// The list photos: tap one to read it again.
    @ViewBuilder private func pagesStrip(_ picks: MenuPicks) -> some View {
        let n = scan.pages ?? 0
        if n > 0 {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: n == 1 ? "The list" : "The list · \(n) pages")
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(0..<n, id: \.self) { i in
                            Button { pagesAt = .init(page: i) } label: { MenuPageThumb(scan: scan, page: i) }
                                .buttonStyle(PressableStyle())
                                .accessibilityLabel("Page \(i + 1) of the list")
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func allWines(_ picks: MenuPicks) -> some View {
        let colours = ["all"] + ["red", "white", "rose", "sparkling", "sweet", "fortified", "orange"].filter { c in scan.wines.contains { $0.wine.style == c } }
        let budget = MenuBudget(budgetStored)
        var list = scan.wines.filter { (colour == "all" || $0.wine.style == colour) && (budget.isEmpty || budget.holds($0)) }
        switch sort {
        case 0: list.sort { (picks.scores[$0.id]?.fit ?? 0) > (picks.scores[$1.id]?.fit ?? 0) }
        case 1: list.sort { ($0.markup ?? 99) < ($1.markup ?? 99) }
        default: list.sort { $0.bottleEquivalent < $1.bottleEquivalent }
        }
        let pickOf = Dictionary(picks.picks.map { ($0.wine.id, $0) }, uniquingKeysWith: { a, _ in a })
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionTitle(text: MenuBudget(budgetStored).isEmpty ? "The whole list" : "In your price range")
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
            let shown = showAll ? list : Array(list.prefix(10))
            GroupCard {
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, w in
                    Button { show(w) } label: {
                        MenuWineRow(item: w, score: picks.scores[w.id], currency: scan.currency, pick: pickOf[w.id], selected: wide && side?.id == w.id)
                    }
                    .buttonStyle(RowPressStyle())
                    if i < shown.count - 1 { Hairline().padding(.leading, 56) }
                }
            }
            if list.count > shown.count {
                Button { withAnimation(.easeInOut(duration: 0.25)) { showAll = true } } label: {
                    Text(list.count - shown.count == 1 ? "See 1 more wine" : "See the other \(list.count - shown.count) wines")
                }
                .buttonStyle(SecondaryButtonStyle(color: Palette.wine))
            } else if showAll && list.count > 10 {
                Button { withAnimation(.easeInOut(duration: 0.25)) { showAll = false } } label: { Text("Show the top 10") }
                    .buttonStyle(SecondaryButtonStyle(color: Palette.wine))
            }
        }
    }
}

private struct MenuPageThumb: View {
    let scan: MenuScan
    let page: Int
    @State private var image: UIImage? = nil
    var body: some View {
        Color.clear.frame(width: 96, height: 128)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() } else { Palette.cardAlt }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.5))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .padding(6).background(Circle().fill(.black.opacity(0.45))).padding(6)
            }
            .task(id: page) {
                let id = scan.id
                image = await Task.detached(priority: .utility) { () -> UIImage? in
                    guard let full = MenuStore.page(id, page) else { return nil }
                    return full.preparingThumbnail(of: CGSize(width: 288, height: 384)) ?? full
                }.value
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
    var color: Color = Palette.wine
    var body: some View {
        ZStack {
            Circle().stroke(Palette.line, lineWidth: size * 0.09)
            Circle().trim(from: 0, to: CGFloat(fit) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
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
            .foregroundStyle(pick.color)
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
                MatchRing(fit: pick.score.fit, color: pick.color)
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
        // the pick's colour (the same as its mark on the photo and in the chart) as a soft border, inside the card
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(pick.color.opacity(0.45), lineWidth: 1.2))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.05), radius: 12, y: 5)
    }
}

/// Every wine as a dot: across, what it costs in a shop; up, how many times that the list charges. The background runs from
/// green (good value, low) to red (steep, high); the picks are bigger, in their own colours.
private struct MenuValueChart: View {
    let scan: MenuScan
    let picks: MenuPicks
    /// A few very expensive bottles squash everything else into a corner (owner, 7 Dec): they are left out unless asked for.
    @AppStorage("jero.menuChartAll") private var everything = false

    var body: some View {
        let pickOf = Dictionary(picks.picks.map { ($0.wine.id, $0) }, uniquingKeysWith: { a, _ in a })
        let priced = scan.wines.filter { $0.markup != nil && $0.shop > 0 }
        let shops = priced.map(\.shop).sorted()
        // the cut: the 90th percentile, or where the next bottle costs more than twice the last one shown
        let cut: Double = {
            guard shops.count >= 8 else { return .infinity }
            var c = shops[Int(Double(shops.count - 1) * 0.9)]
            for i in 1..<shops.count where shops[i] > shops[i - 1] * 2 && shops[i - 1] >= shops[shops.count / 2] { c = min(c, shops[i - 1]); break }
            return c
        }()
        let hidden = everything ? 0 : priced.filter { $0.shop > cut && pickOf[$0.id] == nil }.count
        let dots = everything ? priced : priced.filter { $0.shop <= cut || pickOf[$0.id] != nil }
        let top = min(8, max(5, (dots.compactMap { $0.markup }.max() ?? 4) + 0.5))
        let right = max(10, (dots.map { $0.shop }.max() ?? 10) * 1.12)
        let others = dots.filter { pickOf[$0.id] == nil }
        let marked = dots.filter { pickOf[$0.id] != nil }
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "Price against the shop")
            VStack(alignment: .leading, spacing: 12) {
                if hidden > 0 || everything {
                    HStack {
                        Text(everything ? "Every bottle" : "\(hidden) priciest \(hidden == 1 ? "bottle" : "bottles") left out")
                            .font(.jero(size: 12)).foregroundStyle(Palette.inkSoft)
                        Spacer()
                        Toggle("Show every bottle", isOn: $everything.animation(.easeInOut(duration: 0.3)))
                            .font(.jero(size: 12.5, weight: .semibold)).tint(Palette.wine).fixedSize()
                    }
                }
                Chart {
                    RuleMark(y: .value("Typical", 3))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(Palette.ink.opacity(0.35))
                        .annotation(position: .top, alignment: .trailing, spacing: 2) {
                            Text("3× is typical").font(.jero(size: 10.5, weight: .semibold)).foregroundStyle(Palette.inkSoft)
                        }
                    ForEach(others) { w in
                        PointMark(x: .value("Shop price", w.shop), y: .value("Times the shop price", min(w.markup ?? 1, top)))
                            .symbol {
                                Circle().fill(styleColor(w.wine.style).opacity(0.7))
                                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 0.75))
                                    .frame(width: 8, height: 8)
                            }
                    }
                    ForEach(marked) { w in
                        let p = pickOf[w.id]!
                        PointMark(x: .value("Shop price", w.shop), y: .value("Times the shop price", min(w.markup ?? 1, top)))
                            .symbol {
                                ZStack {
                                    Circle().fill(.white).frame(width: 18, height: 18)
                                    Circle().fill(p.color).frame(width: 13, height: 13)
                                    Image(systemName: p.icon).font(.system(size: 6.5, weight: .bold)).foregroundStyle(.white)
                                }
                                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                            }
                    }
                }
                .chartXScale(domain: 0...right)
                .chartYScale(domain: 1...top)
                .chartYAxis {
                    AxisMarks(position: .leading, values: Array(stride(from: 1.0, through: top, by: 1))) { v in
                        AxisGridLine().foregroundStyle(Palette.line.opacity(0.6))
                        AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d))×").font(.jero(size: 10.5)) } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { v in
                        AxisGridLine().foregroundStyle(Palette.line.opacity(0.4))
                        AxisValueLabel { if let d = v.as(Double.self) { Text(MenuMoney.text(d, scan.currency)).font(.jero(size: 10.5)) } }
                    }
                }
                .chartPlotStyle { plot in
                    plot.background(
                        LinearGradient(stops: [
                            .init(color: ValueTag.great.color.opacity(0.20), location: 0),
                            .init(color: ValueTag.fair.color.opacity(0.08), location: min(0.9, 2.0 / (top - 1))),
                            .init(color: ValueTag.pricey.color.opacity(0.13), location: min(0.95, 3.2 / (top - 1))),
                            .init(color: ValueTag.steep.color.opacity(0.20), location: 1),
                        ], startPoint: .bottom, endPoint: .top)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .frame(height: 230)
                HStack(spacing: 4) {
                    Text("Shop price →").font(.jero(size: 11)).foregroundStyle(Palette.inkSoft)
                    Spacer()
                    Text("Lower is better value").font(.jero(size: 11, weight: .semibold)).foregroundStyle(ValueTag.great.color)
                }
                // the picks, in their colours
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(picks.picks.filter { $0.wine.markup != nil }) { p in
                        HStack(spacing: 5) {
                            Circle().fill(p.color).frame(width: 8, height: 8)
                            Text(p.label).font(.jero(size: 11.5, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 2)
                            Text(String(format: "%.1f×", p.wine.markup ?? 0)).font(.numeric(11.5, .medium)).foregroundStyle(Palette.inkSoft)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .frame(maxWidth: .infinity)
                        .background(Capsule().fill(p.color.opacity(0.1)))
                    }
                }
            }
            .cardStyle(padding: 14)
        }
    }
}

/// Lays chips out in rows, wrapping to the next row when one is full.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > 0, x + z.width > w { y += row + spacing; x = 0; row = 0 }
            x += z.width + spacing; row = max(row, z.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(w, widest), height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let z = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + z.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(z))
            x += z.width + spacing; row = max(row, z.height)
        }
    }
}

private struct MenuWineRow: View {
    let item: MenuWine
    let score: MenuScore?
    let currency: String
    var pick: MenuPicks.Pick? = nil
    var selected = false
    var body: some View {
        HStack(spacing: 12) {
            SilhouetteGlass(shape: MenuStyle.glass(item.wine.style), color: styleColor(item.wine.style), fill: 0.55,
                            sparkling: item.wine.style == "sparkling")
                .frame(width: 30, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title).font(.jero(size: 15, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(1)
                    if let p = pick { Image(systemName: p.icon).font(.system(size: 10, weight: .bold)).foregroundStyle(p.color) }
                }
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
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(selected ? Palette.wineSoft.opacity(0.7) : .clear)
        .contentShape(Rectangle())
    }
}

/// One wine from the list, opened: why it suits you, the price against the shop, then what it is like.
struct MenuWineDetail: View {
    let item: MenuWine
    let score: MenuScore?
    let currency: String
    /// Shows the wine on the list photo (nil when it can't be found there).
    var onList: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    // the list's heading only when it adds something ("Red · Red" was shown)
                    let style = MenuStyle.name(item.wine.style)
                    let extra = item.section.isEmpty || item.section.lowercased() == style.lowercased()
                        || MenuStyle.name(item.section.lowercased()).lowercased() == style.lowercased()
                    Eyebrow(style + (extra ? "" : " · " + item.section), color: Palette.wine)
                    Text(item.title).font(.jero(size: 26, weight: .bold)).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).font(.jero(size: 14)).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if let s = score { MatchRing(fit: s.fit, size: 64) }
            }
            if let onList {
                Button(action: onList) { Label("See it on the wine list", systemImage: "viewfinder") }
                    .buttonStyle(SecondaryButtonStyle(color: Palette.wine))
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(padding: 16)
            }
            priceCard
            BottleProfileCard(wine: item.wine)
            WineInfoCard(wine: item.wine, compact: true)
        }
    }

    /// The list's price and the shop's, as two bars.
    private var priceCard: some View {
        let list = item.bottleEquivalent
        let top = max(list, item.shop, 1)
        let shopLabel = item.shopFromList ? "In shops in " + item.shopWhere
            : (item.shopWhere.isEmpty ? "In a shop near here (estimate)" : "In shops in " + item.shopWhere + " (converted)")
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Eyebrow("Price")
                Spacer()
                if let t = score?.value { ValuePill(tag: t) }
            }
            bar(item.bottle > 0 ? "On the list" : "On the list (5 glasses)", list, top, Palette.wine)
            if item.shop > 0 { bar(shopLabel, item.shop, top, Palette.inkSoft.opacity(0.6)) }
            if let m = item.markup {
                Text(String(format: "%.1f× the shop price. Restaurants usually charge 2.5 to 3.5×.", m))
                    .font(.jero(size: 12.5)).foregroundStyle(Palette.inkSoft)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

// MARK: - The list photos, with the picks marked

struct MenuPagesView: View {
    struct Start: Identifiable {
        var id = UUID()
        var page: Int? = nil
        /// The wines to mark on the photos (empty: just the photos).
        var highlight: [UUID] = []
    }
    let scan: MenuScan
    let picks: MenuPicks
    let start: Start
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var images: [UIImage] = []

    private struct Mark: Identifiable { var id: UUID; var page: Int; var rect: CGRect; var label: String; var icon: String; var color: Color }

    private var marks: [Mark] {
        start.highlight.compactMap { id in
            guard let w = scan.wines.first(where: { $0.id == id }), let at = MenuReader.locate(w, in: scan) else { return nil }
            let p = picks.picks.first { $0.wine.id == id }
            return Mark(id: id, page: at.page, rect: at.rect, label: p?.label ?? w.title, icon: p?.icon ?? "wineglass.fill",
                        color: p?.color ?? Palette.wine)
        }
    }

    var body: some View {
        let all = marks
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if images.isEmpty {
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TabView(selection: $page) {
                    ForEach(Array(images.enumerated()), id: \.offset) { i, img in
                        ZoomablePage(image: img, marks: all.filter { $0.page == i }.map { ($0.rect, $0.label, $0.icon, $0.color) })
                            .tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: images.count > 1 ? .always : .never))
                .ignoresSafeArea()
            }
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 40, height: 40).background(Circle().fill(.black.opacity(0.45)))
                }
                .accessibilityLabel("Close")
                Spacer()
                if images.count > 1 {
                    Text("Page \(page + 1) of \(images.count)").font(.jero(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7).background(Capsule().fill(.black.opacity(0.45)))
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            if !all.isEmpty {
                VStack {
                    Spacer()
                    // the picks: tap one to turn to its page
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(all) { m in
                                Button { withAnimation { page = m.page } } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: m.icon).font(.system(size: 11, weight: .bold))
                                        Text(m.label).font(.jero(size: 13, weight: .semibold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12).frame(height: 34)
                                    .background(Capsule().fill(m.color))
                                    .overlay(Capsule().strokeBorder(.white.opacity(page == m.page ? 0.9 : 0), lineWidth: 1.5))
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden)
                    .padding(.bottom, 24)
                }
            }
        }
        .statusBarHidden()
        .task {
            let s = scan
            images = await Task.detached(priority: .userInitiated) { MenuStore.pageImages(s) }.value
            if let p = start.page { page = p } else if let first = marks.first { page = first.page }
        }
    }
}

/// A page photo that can be pinched and dragged, with the marked wines drawn on it (they zoom with it).
private struct ZoomablePage: View {
    let image: UIImage
    let marks: [(CGRect, String, String, Color)]
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var dragBase: CGSize = .zero
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            let fit = fitted(image.size, in: g.size)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable().frame(width: fit.width, height: fit.height)
                ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                    let r = CGRect(x: m.0.minX * fit.width - 6, y: m.0.minY * fit.height - 5,
                                   width: m.0.width * fit.width + 12, height: m.0.height * fit.height + 10)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(m.3.opacity(0.08))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(m.3, lineWidth: 2.5 / scale))
                        .shadow(color: m.3.opacity(pulse ? 0.7 : 0.2), radius: pulse ? 8 : 2)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                    // the pick's icon on the box's left edge (the chips at the bottom name them): nothing covers the next line
                    Image(systemName: m.2).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(m.3))
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                        .scaleEffect(1 / scale)
                        .offset(x: r.minX - 10, y: r.midY - 10)
                        .accessibilityLabel(m.1)
                }
            }
            .frame(width: fit.width, height: fit.height)
            .scaleEffect(scale)
            .offset(offset)
            .frame(width: g.size.width, height: g.size.height)
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture()
                    .onChanged { v in scale = min(5, max(1, base * v.magnification)) }
                    .onEnded { _ in base = scale; if scale <= 1.01 { withAnimation { offset = .zero; dragBase = .zero } } }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: scale > 1.01 ? 0 : 1000)
                    .onChanged { v in offset = CGSize(width: dragBase.width + v.translation.width, height: dragBase.height + v.translation.height) }
                    .onEnded { _ in dragBase = offset }
            )
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    if scale > 1.01 { scale = 1; base = 1; offset = .zero; dragBase = .zero }
                    else if let m = marks.first {
                        // zoom on the first marked wine
                        scale = 2.5; base = 2.5
                        let cx = (m.0.midX - 0.5) * fit.width, cy = (m.0.midY - 0.5) * fit.height
                        offset = CGSize(width: -cx * 2.5, height: -cy * 2.5); dragBase = offset
                    } else { scale = 2.5; base = 2.5 }
                }
            }
        }
        .onAppear {
            guard !marks.isEmpty, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatCount(3, autoreverses: true)) { pulse = true }
        }
    }

    private func fitted(_ s: CGSize, in box: CGSize) -> CGSize {
        guard s.width > 0, s.height > 0 else { return box }
        let k = min(box.width / s.width, box.height / s.height)
        return CGSize(width: s.width * k, height: s.height * k)
    }
}

/// The price ranges, as chips: tap to choose any of them (none = every price).
struct MenuBudgetChips: View {
    @Binding var stored: String
    var body: some View {
        let b = MenuBudget(stored)
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(MenuBudget.ranges.enumerated()), id: \.offset) { i, r in
                    let on = b.on.contains(i)
                    Button {
                        var n = b
                        if on { n.on.remove(i) } else { n.on.insert(i) }
                        withAnimation(.easeInOut(duration: 0.2)) { stored = n.stored }
                        Haptics.tap()
                    } label: {
                        Text(r.name).font(.jero(size: 13.5, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(on ? Palette.onWine : Palette.ink)
                            .padding(.horizontal, 13).frame(height: 34)
                            .background(Capsule().fill(on ? Palette.wine : Palette.card))
                            .overlay(Capsule().strokeBorder(on ? .clear : Palette.line, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

/// "Where do you live?": asked on the wine list page when About you has no country, so Automatic knows home's shops and currency.
struct HomeCountrySheet: View {
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""
    var body: some View {
        let all = Array(AboutYouSection.countries(including: "").dropFirst())
        let shown = q.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(q) }
        NavigationStack {
            List {
                Section {
                    Text("Jero compares a wine list with shop prices where you are. Where do you live? You can change it later under About you.")
                        .font(.jero(size: 14)).foregroundStyle(Palette.inkSoft)
                }
                Section {
                    ForEach(shown, id: \.self) { c in
                        Button { choose(c) } label: { Text(c).foregroundStyle(Palette.ink) }
                    }
                }
            }
            .searchable(text: $q, prompt: "Search countries")
            .navigationTitle("Where do you live?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// Above the wine list scan for someone Jero knows nothing about yet: the one-minute taste quiz, for picks made for them.
private struct MenuQuizCard: View {
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "heart.text.square").font(.system(size: 24, weight: .light)).foregroundStyle(Palette.wine)
                    .frame(width: 52, height: 52).background(Circle().fill(Palette.card))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Get picks made for you").font(.jero(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text("Take the 1-minute taste quiz first, and Jero picks from the list what you'll enjoy.")
                        .font(.jero(size: 13)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.wine)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.wineSoft.opacity(0.7)))
        }
        .buttonStyle(PressableStyle())
        .sheet(isPresented: $open) { TasteQuizView() }
    }
}
