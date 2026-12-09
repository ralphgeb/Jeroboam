import SwiftUI
import ImageIO
import PhotosUI
import Observation

// MARK: - Models

/// One tasting: either a known wine, or a blind tasting where the wine is revealed (and scored) at the end.
struct JournalEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var photo: String? = nil
    var wine = WineIdentity.empty
    var identified = false
    // the drinker's own tasting
    var colorID: String? = nil
    var intensity = 2
    var aromas: [String] = []
    var sweetness = 1
    var acidity = 3
    var tannin = 3
    var body = 3
    var finish = 3
    var rating = 88                       // 100-point scale (older entries used 1–10)
    var quality: [String] = []
    var notes = ""
    // blind tasting (optional so older journals still load)
    var blind: Bool? = nil
    var guessGrape: String? = nil
    var guessCountry: String? = nil
    var score: Int? = nil
    var price: PriceInfo? = nil
    /// Up to 3 photos added to the notes (JPEG, 900 px, kept inside the tasting so they go to iCloud with it).
    var notePhotos: [Data]? = nil
    /// The cellar bottle this tasting was moved from ("Move to tastings"): kept so it can be put back in the cellar.
    var cellarCopy: CellarBottle? = nil

    var title: String { wine.labelName ?? (wine.name.isEmpty ? "Untitled wine" : wine.name) }
    /// The rating on the 100-point scale (older 1–10 ratings are converted).
    var points: Int { rating <= 10 ? 50 + rating * 5 : rating }
    var isBlind: Bool { blind == true }
}

/// A bottle you own.
struct CellarBottle: Codable, Identifiable, Hashable {
    var id = UUID()
    var added = Date()
    var photo: String? = nil
    var wine = WineIdentity.empty
    var quantity = 1
    var price: PriceInfo? = nil
    var notes = ""
    /// What you paid for one bottle, in US dollars (optional): the cellar compares it with today's value.
    var paidUSD: Double? = nil
    /// A tiny picture of the bottle, kept in iCloud so the cellar looks the same on every phone.
    var thumb: Data? = nil

    var title: String { wine.labelName ?? (wine.name.isEmpty ? "Untitled wine" : wine.name) }
    var value: Double { (price?.usd ?? 0) * Double(quantity) }   // in US dollars, whatever currency the price was found in
    var paidTotal: Double? { paidUSD.map { $0 * Double(quantity) } }
    /// Sets what you paid; when no market price is known, it also stands in as the bottle's value.
    mutating func setPaid(_ v: Double?) {
        paidUSD = v
        if price == nil || price?.source == "You paid" {
            price = v.map { PriceInfo(average: $0, low: $0, high: $0, currency: "USD", source: "You paid") }
        }
    }

    /// A rough guess at the critic score: from the Great wines list when this bottle is on it, otherwise from the price.
    var roughRating: Int? {
        if let s = wine.dbScore { return s }
        let name = (wine.name + " " + wine.producer).lowercased()
        if !name.trimmingCharacters(in: .whitespaces).isEmpty,
           let g = ContentStore.shared.library.great?.first(where: {
               let n = $0.name.lowercased(), p = $0.producer.lowercased()
               let last = p.split(separator: " ").last.map(String.init) ?? p
               return !n.isEmpty && name.contains(n) && (last.isEmpty || name.contains(last))
           }), g.scoreValue > 0 { return g.scoreValue }
        guard let avg = price?.average, avg > 0 else { return nil }
        switch avg {
        case ..<15: return 86
        case ..<30: return 88
        case ..<60: return 90
        case ..<120: return 92
        case ..<300: return 94
        default: return 96
        }
    }
    var vintageText: String { wine.vintage.isEmpty ? "NV" : wine.vintage }
}

@Observable
final class JournalStore {
    var entries: [JournalEntry] = [] { didSet { save() } }
    var cellar: [CellarBottle] = [] { didSet { saveCellar() } }
    var lookups = 0 { didSet { UserDefaults.standard.set(lookups, forKey: "jero.lookups") } }
    var spentUSD: Double = 0 { didSet { UserDefaults.standard.set(spentUSD, forKey: "jero.spent") } }

    @ObservationIgnored private let url: URL = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("journal.json")
    }()
    @ObservationIgnored private let cellarURL: URL = {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("cellar.json")
    }()

    static var photoDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// False for the made-up journal shown to free users (never written to disk).
    @ObservationIgnored var persist = true

    /// A made-up cellar and tastings, shown greyed out behind the Jero Plus lock.
    static let sample: JournalStore = {
        let j = JournalStore(empty: true)
        func wine(_ name: String, _ producer: String, _ region: String, _ country: String, _ grapes: [String], _ vintage: String,
                  _ style: String, _ notes: [String]) -> WineIdentity {
            var w = WineIdentity.empty
            w.found = true; w.name = name; w.producer = producer; w.region = region; w.country = country; w.grapes = grapes
            w.vintage = vintage; w.style = style; w.tastingNotes = notes; w.confidence = "high"
            return w
        }
        let bottles: [(WineIdentity, Int, Double)] = [
            (wine("Château Musar", "Château Musar", "Bekaa Valley", "Lebanon", ["Cabernet Sauvignon", "Cinsault", "Carignan"], "2016", "red", ["Red cherry", "Dried fig", "Cloves"]), 2, 58),
            (wine("Barolo Bussia", "Prunotto", "Barolo", "Italy", ["Nebbiolo"], "2019", "red", ["Rose", "Tar", "Red cherry"]), 3, 72),
            (wine("Sancerre Les Monts Damnés", "Henri Bourgeois", "Sancerre", "France", ["Sauvignon Blanc"], "2022", "white", ["Grapefruit", "Flint"]), 4, 41),
            (wine("Brut Réserve", "Charles Heidsieck", "Champagne", "France", ["Chardonnay", "Pinot Noir"], "NV", "sparkling", ["Brioche", "Pear"]), 1, 69),
        ]
        for (w, q, p) in bottles {
            var b = CellarBottle(); b.wine = w; b.quantity = q
            b.price = PriceInfo(average: p, low: p * 0.85, high: p * 1.2, currency: "USD", source: "Estimate")
            j.cellar.append(b)
        }
        var e = JournalEntry()
        e.wine = bottles[0].0; e.identified = true; e.blind = true; e.aromas = ["Red cherry", "Cloves", "Earth"]
        e.guessGrape = "Cabernet Sauvignon"; e.guessCountry = "France"; e.body = 4; e.tannin = 4; e.rating = 92
        e.score = TastingScore.total(e)
        j.entries.append(e)
        var f = JournalEntry(); f.wine = bottles[2].0; f.identified = true; f.aromas = ["Grapefruit", "Flint"]; f.rating = 9
        j.entries.append(f)
        return j
    }()

    private init(empty: Bool) { persist = false }

    /// An empty journal kept in memory only (TestFlight "fresh journal": the app as a new user sees it).
    static func blank() -> JournalStore { JournalStore(empty: true) }

    init() {
        if let data = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([JournalEntry].self, from: data) { entries = e }
        if let data = try? Data(contentsOf: cellarURL), let c = try? JSONDecoder().decode([CellarBottle].self, from: data) { cellar = c }
        // Appetize demo builds: a full cellar for screenshots, once (DemoCellar.swift)
        if cellar.isEmpty, DemoCellar.enabled, !UserDefaults.standard.bool(forKey: "jero.demoCellarLoaded") {
            cellar = DemoCellar.bottles()
            UserDefaults.standard.set(true, forKey: "jero.demoCellarLoaded")
            if let d = try? JSONEncoder().encode(cellar) { try? d.write(to: cellarURL, options: .atomic) }
        }
        lookups = UserDefaults.standard.integer(forKey: "jero.lookups")
        spentUSD = UserDefaults.standard.double(forKey: "jero.spent")
    }

    private func save() { guard persist else { return }; if let d = try? JSONEncoder().encode(entries) { try? d.write(to: url, options: .atomic) }; CloudSync.shared.journalChanged(); Notifications.shared.journalChanged() }
    private func saveCellar() { guard persist else { return }; if let d = try? JSONEncoder().encode(cellar) { try? d.write(to: cellarURL, options: .atomic) }; CloudSync.shared.journalChanged(); Notifications.shared.journalChanged() }

    func savePhoto(_ image: UIImage, id: UUID) -> String? {
        let name = id.uuidString + ".jpg"
        let maxSide: CGFloat = 1600
        let s = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * s, height: image.size.height * s)
        // scale 1: 1,600 real pixels (the default renderer scale is the screen's, which made 4,800-pixel files)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = img.jpegData(compressionQuality: 0.8) else { return nil }
        try? data.write(to: Self.photoDir.appendingPathComponent(name))
        return name
    }

    static func image(_ name: String?) -> UIImage? {
        guard let n = name else { return nil }
        return UIImage(contentsOfFile: photoDir.appendingPathComponent(n).path)
    }

    /// A small copy of a photo for tiles and rows (at most 600 px), decoded once and kept in memory: lists no longer
    /// decode every full-size label photo each time they appear.
    private static let thumbs: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 300; return c }()
    static func thumbnail(_ name: String?) -> UIImage? {
        guard let n = name else { return nil }
        if let t = thumbs.object(forKey: n as NSString) { return t }
        guard let t = downsampled(n, maxPixel: 600) else { return image(n) }
        thumbs.setObject(t, forKey: n as NSString)
        return t
    }

    /// The photo for a page header and the full-screen viewer (at most 2,400 px), decoded once: older versions saved
    /// photos at 4,800 px, too big to decode each time a page is drawn.
    private static let large: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 6; return c }()
    static func display(_ name: String?) -> UIImage? {
        guard let n = name else { return nil }
        if let t = large.object(forKey: n as NSString) { return t }
        guard let t = downsampled(n, maxPixel: 2400) ?? image(n) else { return nil }
        large.setObject(t, forKey: n as NSString)
        return t
    }

    /// A smaller copy of a saved photo, read straight from the file (ImageIO: fast, little memory, any thread).
    static func downsampled(_ name: String?, maxPixel: Int) -> UIImage? {
        guard let n = name else { return nil }
        let url = photoDir.appendingPathComponent(n) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
    /// A photo file was replaced (a bigger copy came from iCloud): its small copies are made again.
    static func forgetThumbnail(_ name: String) { thumbs.removeObject(forKey: name as NSString); large.removeObject(forKey: name as NSString) }

    func upsert(_ e: JournalEntry) {
        if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i] = e } else { entries.insert(e, at: 0) }
    }

    func delete(_ e: JournalEntry) {
        CloudSync.shared.noteDeleted(e.id)
        entries.removeAll { $0.id == e.id }
        if let p = e.photo, !cellar.contains(where: { $0.photo == p }) { try? FileManager.default.removeItem(at: Self.photoDir.appendingPathComponent(p)) }
    }

    /// Once: bottles priced from the shop list before it told red from white are priced again.
    /// On the main actor: after each await it carries on there, never beside iCloud's changes to the cellar on another thread.
    @MainActor func repriceShopBottlesOnce() async {
        let flag = "jero.cellarColorFix2"
        guard persist, !UserDefaults.standard.bool(forKey: flag) else { return }
        WineDB.shared.dropShopPricesOnce()
        for b in cellar {
            guard let src = b.price?.source, src.hasPrefix("Cheapest of") || src.hasPrefix("Shop price") || src.hasPrefix("Average of") else { continue }
            let (p, _) = await WineRecognizer.averagePrice(for: b.wine)
            if let i = cellar.firstIndex(where: { $0.id == b.id }) { cellar[i].price = p }
        }
        UserDefaults.standard.set(true, forKey: flag)
    }

    /// Bottles follow the shop list and the wine database: when they are updated (checked every few hours), prices, grapes, aromas
    /// and scores of bottles the database knows for certain change too. Prices you typed yourself and estimates stay as they are.
    /// On the main actor: after each await it carries on there, never beside iCloud's changes to the cellar on another thread.
    @MainActor func refreshFromShopList() async {
        guard persist else { return }
        for b in cellar {
            let wine = b.wine
            let (fresh, upgraded) = await Task.detached(priority: .utility) { () -> (PriceInfo?, WineIdentity) in
                (PriceBook.shared.price(for: wine), PriceBook.shared.overlay(wine))
            }.value
            guard let i = cellar.firstIndex(where: { $0.id == b.id }) else { continue }
            if upgraded.fromDatabase == true, upgraded != wine { cellar[i].wine = upgraded; WineDB.shared.save(upgraded) }
            let src = b.price?.source ?? ""
            let shopPriced = src.hasPrefix("Cheapest of") || src.hasPrefix("Shop price")
            if let p = fresh, !shopPriced || abs(p.average - (b.price?.average ?? 0)) > 0.5 || p.url != b.price?.url {
                // a shop price replaces an older one, and also an estimate or no price at all (owner, 2 Dec: 904 2004 stayed at an
                // estimate of £55 while the shops sell it near £100)
                cellar[i].price = p
                WineDB.shared.save(upgraded.fromDatabase == true ? upgraded : wine, price: p)
            } else if fresh == nil, shopPriced, PriceBook.shared.hasList, !Self.linkNamesProducer(b.price?.url, wine) {
                // the list no longer gives this wine a shop price and the old link is another house's wine: back to an estimate.
                // A link that names this producer is kept (it was right; the list just has no row for this exact bottle today).
                cellar[i].price = PriceInfo.estimate(from: wine)
            }
        }
    }

    /// The shop link's own words include the producer's (a "la-rioja-alta-gran-reserva-904-2004" page for La Rioja Alta).
    static func linkNamesProducer(_ url: String?, _ w: WineIdentity) -> Bool {
        guard let url, !url.isEmpty else { return false }
        let slug = PriceBook.tokens(url.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " "))
        let maker = PriceBook.tokens(w.producer).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        return !maker.isEmpty && !maker.isDisjoint(with: slug)
    }

    func upsert(_ b: CellarBottle) {
        if let i = cellar.firstIndex(where: { $0.id == b.id }) { cellar[i] = b } else { cellar.insert(b, at: 0) }
    }

    /// Adds a scanned bottle; if the same wine (same name, producer and vintage) is already in the cellar, it is counted there
    /// instead of making a second card. Returns true when it was merged into an existing one.
    @discardableResult func addOrMerge(_ b: CellarBottle) -> Bool {
        let k = WineDB.key(b.wine)
        guard !k.isEmpty, let i = cellar.firstIndex(where: { WineDB.key($0.wine) == k }) else { cellar.insert(b, at: 0); return false }
        var c = cellar[i]
        c.quantity += b.quantity
        if let p = b.paidUSD { c.paidUSD = p }
        if c.price == nil || c.price?.source == "You paid" { c.price = b.price ?? c.price }
        if c.photo == nil { c.photo = b.photo }
        cellar[i] = c
        return true
    }

    /// Groups of cellar cards that are the same wine (made before scans were merged automatically).
    var duplicateGroups: [[CellarBottle]] {
        Dictionary(grouping: cellar) { WineDB.key($0.wine) }.filter { !$0.key.isEmpty && $0.value.count > 1 }.map(\.value)
    }

    /// Merges every duplicate into one card: bottles add up, and the price paid per bottle is averaged.
    func mergeDuplicates() {
        for group in duplicateGroups {
            guard var keep = group.first else { continue }
            let qty = group.reduce(0) { $0 + $1.quantity }
            let paid = group.filter { $0.paidUSD != nil }
            if !paid.isEmpty { keep.paidUSD = paid.reduce(0.0) { $0 + ($1.paidUSD ?? 0) * Double($1.quantity) } / Double(max(1, paid.reduce(0) { $0 + $1.quantity })) }
            if keep.price == nil || keep.price?.source == "You paid" { keep.price = group.compactMap(\.price).first(where: { $0.source != "You paid" }) ?? keep.price }
            if keep.photo == nil { keep.photo = group.compactMap(\.photo).first }
            keep.quantity = qty
            let drop = Set(group.dropFirst().map(\.id))
            for d in drop { CloudSync.shared.noteDeleted(d) }
            cellar.removeAll { drop.contains($0.id) }
            if let i = cellar.firstIndex(where: { $0.id == keep.id }) { cellar[i] = keep }
        }
    }

    /// End of a tasting of a cellar bottle: one bottle leaves the cellar and the tasting keeps a copy of it, so it can go back.
    func moveToTastings(_ b: CellarBottle, entryID: UUID) {
        if let i = entries.firstIndex(where: { $0.id == entryID }) {
            var copy = b; copy.quantity = 1
            entries[i].cellarCopy = copy
        }
        takeOne(b)
    }

    /// The bottle a tasting was moved from goes back to the cellar (counted with the same wine if it is still there).
    func moveBackToCellar(_ e: JournalEntry) {
        guard var c = e.cellarCopy, let i = entries.firstIndex(where: { $0.id == e.id }) else { return }
        c.id = UUID(); c.quantity = 1
        addOrMerge(c)
        entries[i].cellarCopy = nil
    }

    /// One bottle drunk: the count goes down, and the card leaves the cellar with its last bottle.
    func takeOne(_ b: CellarBottle) {
        if b.quantity > 1 { var c = b; c.quantity -= 1; upsert(c) } else { delete(b) }
    }

    /// The cellar card of this wine (same name, producer and vintage), if it is in the cellar.
    func cellarBottle(for w: WineIdentity) -> CellarBottle? {
        let k = WineDB.key(w)
        return k.isEmpty ? nil : cellar.first { WineDB.key($0.wine) == k }
    }

    func delete(_ b: CellarBottle) {
        CloudSync.shared.noteDeleted(b.id)
        cellar.removeAll { $0.id == b.id }
        if let p = b.photo, !entries.contains(where: { $0.photo == p || $0.cellarCopy?.photo == p }) { try? FileManager.default.removeItem(at: Self.photoDir.appendingPathComponent(p)) }
    }

    func noteCost(_ usd: Double) {
        guard usd > 0 else { return }
        lookups += 1
        spentUSD += usd
    }

    var bottleCount: Int { cellar.reduce(0) { $0 + $1.quantity } }
    var cellarValue: Double { cellar.reduce(0) { $0 + $1.value } }
    /// Cellar totals are added up in US dollars (prices are kept in the currency they were found in) and shown in yours.
    var cellarCurrency: String { "USD" }
    var averageRating: Double { entries.isEmpty ? 0 : Double(entries.map(\.points).reduce(0, +)) / Double(entries.count) }
    var blindAverage: Int? {
        let s = entries.compactMap(\.score)
        return s.isEmpty ? nil : s.reduce(0, +) / s.count
    }
}

func money(_ v: Double, _ currency: String) -> String { Currency.format(v, from: currency) }

func styleColor(_ s: String) -> Color {
    switch s {
    case "white": return Color(hex: "#C9A227")
    case "rose": return Color(hex: "#E07A93")
    case "sparkling": return Color(hex: "#C9A54A")
    case "fortified", "sweet": return Color(hex: "#B8701E")
    case "orange": return Color(hex: "#E08A3C")
    default: return Color(hex: "#8B1538")
    }
}

// MARK: - Journal tab

/// The Journal: free users scan ten wines a month and can add them to the cellar, but the cellar itself (bottle pages, value,
/// charts) and blind tastings come with Jero Plus, also for lapsed subscribers (owner, 3 Dec).
struct JournalView: View {
    @AppStorage("jero.freshJournal") private var fresh = false
    var body: some View {
        if fresh && Distribution.isTestFlight {
            // TestFlight: a brand-new journal; the real one is untouched and comes back when the switch is off
            JournalHome().environment(JournalPreview.blank)
        } else {
            JournalHome()
        }
    }
}

/// Free wine scans: ten a month, counted when a photo is sent to be identified.
enum ScanQuota {
    static var limit: Int { AtlasQuota.limit("scans") }
    static var left: Int { AtlasQuota.left("scans") }
    static var canScan: Bool { Plus.shared.active || left > 0 }
    static func spend() { AtlasQuota.use("scans", UUID().uuidString) }
    static var reason: String { "You\u{2019}ve used your \(limit) free scans this month. Jero Plus gives you unlimited scans and unlocks your cellar." }
    /// Inside the scan button: "7/10 scans left" (this month).
    static var detail: String { left > 0 ? "\(left)/\(limit) scans left" : "None left this month" }
}

struct JournalHome: View {
    @Environment(JournalStore.self) private var journal
    @Environment(GameProgress.self) private var progress
    @State private var section = 0
    @State private var scan = false
    @State private var blind = false
    @State private var menu = false
    @AppStorage("jero.tastingsCompact") private var tastingsAsList = true   // like the cellar: the compact list first

    var body: some View {
        NavigationStack {
            CollapsingPage(eyebrow: "Your wines", title: "Cellar",
                           subtitle: "Scan bottles into your cellar, taste them, and pick well from any wine list.") {

                    HStack(spacing: 12) {
                        actionTile(icon: ScanQuota.canScan ? "camera.viewfinder" : "lock.fill", title: "Scan a wine",
                                   detail: Plus.shared.active ? "Details and price" : ScanQuota.detail, primary: true) { scan = true }
                        // the wine list reader replaces blind tasting here (owner, 7 Dec); Jero Plus only
                        actionTile(icon: Plus.shared.active ? "list.bullet.rectangle" : "lock.fill", title: "Scan a List",
                                   detail: Plus.shared.active ? "Sorts and picks" : "With Jero Plus", primary: false) {
                            if Plus.shared.active { menu = true } else { PaywallPresenter.shared.show("Scan restaurant wine lists with Jero Plus: the wines you\u{2019}ll like, and the ones that are good value.") }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)   // both tiles as tall as the taller one

                    if journal.cellar.isEmpty && journal.entries.isEmpty {
                        // a new journal: a welcome, the taste quiz and what the journal will show (no made-up wines)
                        JournalWelcome(onScan: { scan = true }, onBlind: { blind = true })
                        JournalExtras(onBlind: { blind = true })
                    } else {
                        Picker("Section", selection: $section) {
                            Text("Cellar").tag(0)
                            Text("Tastings").tag(1)
                        }
                        .pickerStyle(.segmented)

                        if section == 0 { if !debugChartsOnly { cellarSection } } else { tastingsSection }
                        // the charts follow the tab: your cellar's bottles, or the wines you have tasted
                        // free users (and lapsed subscribers) see the charts blurred under a lock (owner, 3 Dec, like Halo)
                        JournalInsights(tasted: section == 1)
                            .id("journalCharts")
                            .plusLocked(message: section == 0 ? "See what your cellar holds: styles, grapes, prices and when each bottle is ready."
                                                              : "See your tastings in charts: styles, grapes, your palate and your blind scores.")
                        CollectionCard().plusLocked()
                        JournalExtras(onBlind: { blind = true }).plusLocked()
                        TasteQuizCard()   // kept at the bottom once the journal has wines
                    }
                    // the scan history sits under "Open your cellar" (owner, 5 Dec); here only when the cellar list isn't shown
                    if section != 0 || journal.cellar.isEmpty { historyLink }
                    Color.clear.frame(height: 20)
            }
            .background(Palette.paper.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .background(NavCapture(tab: 3))
            .detailPane(first: section == 0 ? (Plus.shared.active ? journal.cellar.first : nil).map { AnyHashable($0) } : journal.entries.first.map { AnyHashable($0) })
            .navigationDestination(for: JournalEntry.self) { e in EntryDetailView(entryID: e.id) }
            .navigationDestination(for: CellarBottle.self) { b in PlusGate(reason: cellarReason, plusOnly: true) { CellarDetailView(bottleID: b.id) } }
            .navigationDestination(for: CellarRoute.self) { _ in PlusGate(reason: cellarReason, plusOnly: true) { CellarView() } }
            .navigationDestination(for: HistoryRoute.self) { _ in ScanHistoryView() }
            .navigationDestination(for: CollectionRoute.self) { _ in CollectionView() }
            .navigationDestination(for: Wine.self) { w in PlusGate(quota: "wines", id: w.id) { WineDetailView(wine: w) } }
            .navigationDestination(for: Grape.self) { g in PlusGate(quota: "grapes", id: g.id) { GrapeDetailView(grape: g) } }
            .navigationDestination(for: Region.self) { r in PlusGate(country: r.gateCountry, reason: "Every country and appellation comes with Jero Plus.") { RegionDetailView(region: r) } }
            .navigationDestination(for: WineStyle.self) { st in PlusGate(quota: "styles", id: st.id) { StyleDetailView(style: st) } }
        }
        .fullScreenCover(isPresented: $scan) { ScanFlow() }
        .fullScreenCover(isPresented: $blind) { TastingFlow(blind: true) }
        .fullScreenCover(isPresented: $menu) { WineListFlow().plusSheetHost() }
        // free: ten scans a month, blind tastings with Jero Plus (owner, 3 Dec)
        .onChange(of: scan) { _, on in
            if on && !ScanQuota.canScan { scan = false; PaywallPresenter.shared.show(ScanQuota.reason) }
        }
        .onChange(of: blind) { _, on in
            if on && !Plus.shared.active { blind = false; PaywallPresenter.shared.show("Taste blind and get scored with Jero Plus.") }
        }
        // a new tasting can stamp a grape, a country or a classic: milestones are checked (and celebrated) straight away
        .onChange(of: journal.entries.count) { _, _ in if journal.persist { progress.checkAchievements() } }
        .onAppear {
            #if DEBUG
            DebugScreens.journalHook(journal) { kind in
                if kind == "scan" { scan = true } else if kind == "blind" { blind = true } else if kind == "tastings" { section = 1 }
            }
            #endif
        }
    }

    private func actionTile(icon: String, title: String, detail: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 17))
                    .foregroundStyle(primary ? Palette.onWine : Palette.wine)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(primary ? Palette.onWine.opacity(0.15) : Palette.wineSoft))
                VStack(alignment: .leading, spacing: 1) {
                    // never cut off: a narrow tile wraps onto a second line instead of ending in "…"
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(primary ? Palette.onWine : Palette.ink)
                        .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(primary ? Palette.onWine.opacity(0.75) : Palette.inkSoft)
                        .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(primary ? Palette.wine : Palette.card))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(primary ? .clear : Palette.line.opacity(0.7), lineWidth: 0.5))
        }
        .buttonStyle(PressableStyle())
    }

    /// DEBUG screenshot `journallockedcharts`: the locked charts straight under the switch.
    private var debugChartsOnly: Bool {
        #if DEBUG
        return DebugScreens.screen == "journallockedcharts"
        #else
        return false
        #endif
    }

    // ---- cellar
    private var cellarReason: String { "Subscribe to Jero Plus to unlock your cellar." }

    @ViewBuilder private var cellarSection: some View {
        if journal.cellar.isEmpty {
            CellarWelcome(onScan: { scan = true })
        } else {
            HStack(spacing: 10) {
                stat("\(journal.bottleCount)", journal.bottleCount == 1 ? "bottle" : "bottles")
                let countries = Set(journal.cellar.map { $0.wine.country.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }).count
                let regions = Set(journal.cellar.map { $0.wine.region.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }).count
                stat("\(countries)", countries == 1 ? "country" : "countries")
                stat("\(regions)", regions == 1 ? "region" : "regions")
            }
            let first = Array(journal.cellar.prefix(6))
            GroupCard {
                ForEach(Array(first.enumerated()), id: \.element.id) { i, b in
                    if Plus.shared.active {
                        DetailLink(value: b) { cellarRow(b, last: i == first.count - 1) }
                            .buttonStyle(RowPressStyle())
                    } else {
                        // free: the bottles are listed, but they open with Jero Plus
                        Button { PaywallPresenter.shared.show(cellarReason) } label: { cellarRow(b, last: i == first.count - 1) }
                            .buttonStyle(RowPressStyle())
                    }
                }
            }
            if Plus.shared.active {
                NavigationLink(value: CellarRoute()) {
                    openCellarLabel(icon: "square.stack.3d.up.fill", title: "Open your cellar",
                                    detail: "\(journal.bottleCount) \(journal.bottleCount == 1 ? "bottle" : "bottles") · worth \(money(journal.cellarValue, journal.cellarCurrency)) · filter and sort")
                }
                .buttonStyle(PressableStyle())
            } else {
                Button { PaywallPresenter.shared.show(cellarReason) } label: {
                    openCellarLabel(icon: "lock.fill", title: "Subscribe to unlock your cellar",
                                    detail: "\(journal.bottleCount) \(journal.bottleCount == 1 ? "bottle" : "bottles") · value, charts and drinking windows")
                }
                .buttonStyle(PressableStyle())
            }
            historyLink
        }
    }

    /// "See all previously scanned wines" (ScanHistoryView).
    @ViewBuilder private var historyLink: some View {
        if journal.persist { NavigationLink(value: HistoryRoute()) {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 16)).foregroundStyle(Palette.wine)
                    .frame(width: 38, height: 38).background(Circle().fill(Palette.wineSoft))
                VStack(alignment: .leading, spacing: 2) {
                    Text("See all previously scanned wines").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text("Everything you have scanned, even if it left your cellar").font(.system(size: 12.5)).foregroundStyle(Palette.inkSoft).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.inkFaint)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
        }
        .buttonStyle(PressableStyle())
        }
    }

    private func openCellarLabel(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Palette.onWine)
                .frame(width: 38, height: 38).background(Circle().fill(Palette.onWine.opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.onWine)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Text(detail)
                    .font(.system(size: 12.5)).foregroundStyle(Palette.onWine.opacity(0.8)).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.onWine.opacity(0.8))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.wine))
    }

    private func cellarRow(_ b: CellarBottle, last: Bool) -> some View {
        HStack(spacing: 12) {
            Thumb(photo: b.photo, style: b.wine.style).frame(width: 46, height: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(b.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.ink).lineLimit(1)
                Text([b.wine.producer, b.wine.region, b.wine.country].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12.5)).foregroundStyle(Palette.inkSoft).lineLimit(1)
                Text("Vintage \(b.vintageText)")
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.wine).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(b.price.map { $0.averageText } ?? "–").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.ink)
                Text("× \(b.quantity)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.inkSoft)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .overlay(alignment: .bottom) { if !last { Hairline().padding(.leading, 72) } }
        .contentShape(Rectangle())
    }

    // ---- tastings
    @ViewBuilder private var tastingsSection: some View {
        if journal.entries.isEmpty {
            TastingsWelcome(onBlind: { withAnimation { section = 0 } })
        } else {
            HStack(spacing: 10) {
                stat("\(journal.entries.count)", journal.entries.count == 1 ? "tasting" : "tastings")
                stat(String(format: "%.0f", journal.averageRating), "avg. points")
                stat(journal.blindAverage.map { "\($0)" } ?? "–", "blind score")
            }
            HStack {
                Text("Newest first").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.inkSoft)
                Spacer()
                LayoutSwitch(asList: $tastingsAsList)
            }
            let list = journal.entries.sorted { $0.date > $1.date }
            if tastingsAsList {
                GroupCard {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
                        DetailLink(value: e) { EntryRow(entry: e, last: i == list.count - 1) }.buttonStyle(RowPressStyle())
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                    ForEach(list) { e in
                        DetailLink(value: e) { EntryTile(entry: e) }.buttonStyle(PressableStyle())
                    }
                }
            }
        }
    }

    private func stat(_ v: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(v).font(.system(size: 18, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.ink).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.system(size: 11.5)).foregroundStyle(Palette.inkSoft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
    }

    private func empty(icon: String, title: String, text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 26, weight: .light)).foregroundStyle(Palette.wine)
                .frame(width: 60, height: 60).background(Circle().fill(Palette.wineSoft))
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.ink)
            Text(text).font(.system(size: 14)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
        }
        .padding(.vertical, 26).padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
    }
}

/// Bottle photo, or a soft placeholder in the wine's color.
struct Thumb: View {
    let photo: String?
    let style: String
    var body: some View {
        Group {
            if let img = JournalStore.thumbnail(photo) {
                // the picture is laid over an empty box, so a tall photo is cut to the box instead of making it taller;
                // the overflowing part must not take touches either (it used to open the bottle below in the cellar grid)
                Color.clear.overlay { Image(uiImage: img).resizable().scaledToFill().allowsHitTesting(false) }.clipped()
            } else {
                ZStack {
                    styleColor(style).opacity(0.14)
                    WineGlass(color: styleColor(style), fill: 0.5).padding(10)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct EntryTile: View {
    let entry: JournalEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Thumb(photo: entry.photo, style: entry.wine.style)
                    .frame(height: 150).frame(maxWidth: .infinity)
                    .clipShape(Rectangle())
                if entry.isBlind {
                    Image(systemName: "eye.slash").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Capsule().fill(Palette.bordeaux.opacity(0.92)))
                        .padding(8)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                if !entry.wine.producer.isEmpty {
                    Text(entry.wine.producer).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.wine).lineLimit(1)
                }
                Text(entry.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink).lineLimit(2)
                Text([entry.wine.vintage, entry.wine.region].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11.5)).foregroundStyle(Palette.inkSoft).lineLimit(1)
                Text("Tried " + entry.date.formatted(.dateTime.year()))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.wine).lineLimit(1)
            }
            .padding(10)
        }
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
    }
}

// MARK: - Shared pieces

/// Take a photo, pick one, or type the wine.
struct CaptureStep: View {
    var eyebrow: String
    var title: String
    var subtitle: String
    @Binding var image: UIImage?
    /// Called the moment a library photo is chosen, before it has loaded, so the next screen can appear at once.
    var onPicking: (() -> Void)? = nil
    var onTyped: (String) -> Void
    @State private var showCamera = false
    @State private var pickerItem: PhotosPickerItem? = nil
    @State private var typed = ""

    @AppStorage(AIConsent.key) private var aiAllowed = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ScreenHeader(eyebrow: eyebrow, title: title, subtitle: subtitle)
            Button { showCamera = true } label: { Label("Take a photo", systemImage: "camera") }
                .buttonStyle(PrimaryButtonStyle())
            PhotosPicker(selection: $pickerItem, matching: .images, preferredItemEncoding: .current) {
                Text("Choose from library").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            }
            HStack {
                Rectangle().fill(Palette.line).frame(height: 0.5)
                Text("or").font(.system(size: 12)).foregroundStyle(Palette.inkFaint)
                Rectangle().fill(Palette.line).frame(height: 0.5)
            }
            VStack(alignment: .leading, spacing: 8) {
                TextField("Type the wine, e.g. Cloudy Bay Sauvignon Blanc 2023", text: $typed)
                    .textInputAutocapitalization(.words)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
                Button("Continue") { onTyped(typed.trimmingCharacters(in: .whitespaces)) }
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.wine)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if aiAllowed { AINote() } else {
                Text("Identifying wines with AI is off (Settings), so bottles won\u{2019}t be named or priced.")
                    .font(.system(size: 12.5)).foregroundStyle(Palette.inkSoft)
            }
            if aiAllowed && !WineRecognizer.isAvailable {
                Text("Wine recognition isn't set up in this build, so details and prices won't load.")
                    .font(.system(size: 12.5)).foregroundStyle(Palette.inkSoft)
            }
        }
        .cameraPicker(request: $showCamera, image: $image)
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            onPicking?()
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let img = await Task.detached(priority: .userInitiated) { UIImage.jeroThumbnail(from: data) }.value
                    if let img { image = img }
                }
            }
        }
    }
}

/// Everything known about an identified wine.
struct WineInfoCard: View {
    let wine: WineIdentity
    /// The grapes and tasting notes are still being checked: their places show soft placeholders instead of popping in later.
    var checking = false
    /// On a page that already shows the name, the producer, the tiles and the region map (a saved bottle): no repeated header, no tabs.
    var compact = false
    /// Offers a small vintage picker above the drinking-window graph when the label printed no year.
    var onVintage: ((String) -> Void)? = nil
    @State private var tab = 0
    @State private var openGrape: Grape? = nil

    var body: some View {
        if compact { compactBody } else { fullBody }
    }

    /// Grapes, vintage + drinking window, what is in the glass, the fun fact: one card, nothing the page already says.
    private var compactBody: some View {
        let w = wine
        return VStack(alignment: .leading, spacing: 16) {
            if checking && w.grapes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBar(height: 38, radius: 12)
                    SkeletonBar(width: 200, height: 38, radius: 12)
                }
            }
            if !w.grapes.isEmpty { grapeChips(w.grapes, percent: w.grapePercent) }
            if w.vintage.trimmingCharacters(in: .whitespaces).isEmpty, !checking, let pick = onVintage { VintageChip(onPick: pick) }
            if let d = w.drinkWindow, !d.isEmpty { DrinkWindowChart(window: d, vintage: w.vintage) }
            if !w.tastingNotes.isEmpty || !w.palate.isEmpty || !w.food.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("In the glass").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.inkSoft)
                    if !w.tastingNotes.isEmpty {
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(w.tastingNotes.prefix(5), id: \.self) { n in
                                VStack(spacing: 5) {
                                    FlavorIcon(aroma: n, size: 28)
                                    Text(n).font(.system(size: 10.5)).multilineTextAlignment(.center).lineLimit(2)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    if !w.palate.isEmpty { Text(w.palate).font(.system(size: 14.5)).foregroundStyle(Palette.ink.opacity(0.88)) }
                    if !w.food.isEmpty { info("fork.knife", w.food.prefix(3).joined(separator: " · ")) }
                }
            }
            if !w.funFact.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 14)).foregroundStyle(Palette.wine).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Did you know").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.inkSoft)
                        Text(w.funFact).font(.system(size: 14.5)).foregroundStyle(Palette.ink.opacity(0.9)).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.cardAlt))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
    }

    @ViewBuilder private var fullBody: some View {
        let w = wine
        let region = ContentStore.shared.regionMatching(w.region, country: w.country)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                if !w.producer.isEmpty { Eyebrow(w.producer, color: styleColor(w.style)) }
                Text([w.labelName ?? w.name, w.vintage].filter { !$0.isEmpty }.joined(separator: " ")).font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                // a label in another alphabet: the name as printed above, its English translation under it
                if let en = w.englishTitle {
                    Text(en).font(.system(size: 14, weight: .medium)).italic().foregroundStyle(Palette.inkSoft)
                }
                Text([w.region, w.country].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 14)).foregroundStyle(Palette.inkSoft)
            }
            Picker("Info", selection: $tab) {
                Text("Bottle").tag(0)
                Text("In the glass").tag(1)
                Text("Region").tag(2)
            }
            .pickerStyle(.segmented)
            switch tab {
            case 1:
                if checking && w.tastingNotes.isEmpty {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(0..<5, id: \.self) { _ in
                            VStack(spacing: 7) { SkeletonCircle(size: 28); SkeletonBar(width: 38, height: 8) }.frame(maxWidth: .infinity)
                        }
                    }
                    .transition(.opacity)
                }
                if !w.tastingNotes.isEmpty {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(w.tastingNotes.prefix(5), id: \.self) { n in
                            VStack(spacing: 5) {
                                FlavorIcon(aroma: n, size: 28)
                                Text(n).font(.system(size: 10.5)).multilineTextAlignment(.center).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                if !w.palate.isEmpty { Text(w.palate).font(.system(size: 14.5)).foregroundStyle(Palette.ink.opacity(0.88)) }
                if !w.food.isEmpty { info("fork.knife", w.food.prefix(3).joined(separator: " · ")) }
            case 2:
                if let r = region {
                    Text(r.summary).font(.system(size: 14.5)).foregroundStyle(Palette.ink.opacity(0.88))
                    if let m = r.map {
                        WineMapView(mapID: m, highlight: Set(r.highlight ?? [r.id]), showCities: false, labelScale: 0.85, fill: true)
                            .frame(height: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                } else {
                    Text("This region isn't in the atlas yet.").font(.system(size: 14)).foregroundStyle(Palette.inkSoft)
                }
            default:
                if checking && w.grapes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(height: 38, radius: 12)
                        SkeletonBar(width: 200, height: 38, radius: 12)
                    }
                    .transition(.opacity)
                }
                if !w.grapes.isEmpty { grapeChips(w.grapes, percent: w.grapePercent).transition(.opacity) }
                info("wineglass", w.style.capitalized)
                if w.vintage.trimmingCharacters(in: .whitespaces).isEmpty, !checking, let pick = onVintage { VintageChip(onPick: pick) }
                if let d = w.drinkWindow, !d.isEmpty { DrinkWindowChart(window: d, vintage: w.vintage) }
                if !w.found {
                    Text("Best guess, so double-check the name.").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.pink)
                }
            }
            if !w.funFact.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 14)).foregroundStyle(Palette.wine).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Did you know").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.inkSoft)
                        Text(w.funFact).font(.system(size: 14.5)).foregroundStyle(Palette.ink.opacity(0.9)).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.cardAlt))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
    }

    /// Every grape on show at once, with its share of the blend; known varieties open their grape card.
    private func grapeChips(_ names: [String], percent: [Int]? = nil) -> some View {
        let shares: [Int] = (percent?.count == names.count) ? percent! : []
        return VStack(alignment: .leading, spacing: 10) {
            if !shares.isEmpty {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(Array(names.enumerated()), id: \.offset) { i, _ in
                            Capsule().fill(Palette.wine.opacity(max(0.25, 1 - Double(i) * 0.22)))
                                .frame(width: max(6, (geo.size.width - CGFloat(names.count - 1) * 2) * CGFloat(shares[i]) / 100))
                        }
                    }
                }
                .frame(height: 10)
            }
            ForEach(Array(names.enumerated()), id: \.offset) { i, n in
                let g = matchGrape(n)
                Button { openGrape = g } label: {
                    HStack(spacing: 10) {
                        if let g { GrapeBadge(grape: g, size: 26) } else { Image(systemName: "leaf").font(.system(size: 13)).frame(width: 26) }
                        Text(n).font(.system(size: 15, weight: .medium))
                        Spacer(minLength: 6)
                        if !shares.isEmpty { Text("\(shares[i])%").font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.wine) }
                        if g != nil { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.inkFaint) }
                    }
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.wineSoft))
                }
                .buttonStyle(.plain)
                .disabled(g == nil)
            }
        }
        .scrollIndicators(.hidden)
        .sheet(item: $openGrape) { g in
            NavigationStack {
                PlusGate(quota: "grapes", id: g.id) { GrapeDetailView(grape: g) }
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { openGrape = nil } } }
                    .environment(\.hasRail, false)
            }
        }
    }

    private func info(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Palette.wine).frame(width: 18)
            Text(text).font(.system(size: 14.5)).foregroundStyle(Palette.ink)
        }
    }
}

/// Average price with its source.
/// A Wine-Searcher search for this bottle: the winery AND the wine's name (a bare "Chardonnay" finds nothing useful), then the vintage.
/// Producer words that the wine's name already holds are not repeated; the region and country stay out.
enum WineSearcherLink {
    static func url(for w: WineIdentity) -> URL? {
        func words(_ s: String) -> [String] {
            s.folding(options: .diacriticInsensitive, locale: .current).lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let name = words(w.name)
        guard !name.isEmpty else { return nil }
        let have = Set(name)
        let maker = words(w.producer).filter { !have.contains($0) }
        let slug = (maker + name).joined(separator: "+")
        let v = w.vintage.trimmingCharacters(in: .whitespaces)
        return URL(string: "https://www.wine-searcher.com/find/" + slug + (v.count == 4 ? "/" + v : ""))
    }
}

struct PriceCard: View {
    let price: PriceInfo?
    var loading = false
    var quantity: Int? = nil
    var wine: WineIdentity? = nil
    var onRefresh: (() -> Void)? = nil

    /// The shop we found the price at, or else a search for this exact bottle on Wine-Searcher.
    private var shopLink: (URL, String)? {
        if let u = price?.url, let url = URL(string: u), let host = url.host {
            return (url, "Cheapest found: " + host.replacingOccurrences(of: "www.", with: ""))
        }
        guard let w = wine else { return nil }
        guard let url = WineSearcherLink.url(for: w) else { return nil }
        return (url, "Compare prices on Wine-Searcher")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "tag").font(.system(size: 17)).foregroundStyle(Palette.wine)
                .frame(width: 40, height: 40).background(Circle().fill(Palette.wineSoft))
            VStack(alignment: .leading, spacing: 2) {
                if loading {
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(width: 130, height: 18)
                        SkeletonBar(width: 190, height: 10)
                        SkeletonBar(width: 150, height: 10)
                    }
                } else if let p = price {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(p.averageText).font(.system(size: 20, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.ink)
                        Text(p.source == "You paid" ? "you paid per bottle" : ((p.source.hasPrefix("Cheapest") || p.source.hasPrefix("Shop price")) ? "lowest per 750 ml" : "avg. per bottle")).font(.system(size: 12.5)).foregroundStyle(Palette.inkSoft)
                    }
                    if p.source != "You paid" {
                        Text(p.isEstimate ? (p.low > 0 && p.high > 0 ? "Estimated by Claude · \(p.format(p.low))–\(p.format(p.high))" : "Estimated by Claude") :
                                (p.low > 0 && p.high > p.low * 1.02 ? "\(p.format(p.low))–\(p.format(p.high)) · \(p.source)" : p.source))
                            .font(.system(size: 12)).foregroundStyle(Palette.inkFaint)
                    }
                    if let (url, text) = shopLink {
                        Link(destination: url) {
                            Label(text, systemImage: "arrow.up.right.square")
                                .font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundStyle(Palette.wine).padding(.top, 2)
                    }
                    if let q = quantity, q > 1 {
                        Text("\(q) bottles · \(p.format(p.average * Double(q)))").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.ink)
                    }
                } else {
                    Text("No price estimate for this wine").font(.system(size: 14)).foregroundStyle(Palette.inkSoft)
                }
            }
            Spacer()
            if let onRefresh, !loading, WineRecognizer.livePrices {
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.inkSoft)
                        .frame(width: 32, height: 32).background(Circle().fill(Palette.cardAlt))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
    }
}

/// Type in what you paid when the app found no price (it then counts as the bottle's price).
struct PricePaidField: View {
    @Binding var price: PriceInfo?
    @State private var text = ""
    var body: some View {
        if price == nil || price?.source == "You paid" {
            HStack(spacing: 10) {
                Image(systemName: "banknote").font(.system(size: 15)).foregroundStyle(Palette.wine)
                TextField("Price you paid (optional)", text: $text).keyboardType(.decimalPad)
                Text(Currency.code).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.inkSoft)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
            .onAppear {
                if let p = price, p.source == "You paid" { text = String(Int(Currency.convert(p.average, from: p.currency, to: Currency.code).rounded())) }
            }
            .onChange(of: text) { _, t in
                let v = Double(t.replacingOccurrences(of: ",", with: ".")) ?? 0
                price = v > 0 ? PriceInfo(average: v, low: v, high: v, currency: Currency.code, source: "You paid") : nil
            }
        }
    }
}

/// A link to the critics' scores for this wine, like the price card's link: the page that quotes them when one is known,
/// else a Wine-Searcher search by the wine's name and vintage.
struct ScoreLinkCard: View {
    let wine: WineIdentity
    var score: Int? = nil
    var link: String? = nil
    private static func url(_ l: String?) -> URL? {
        guard let l, !l.isEmpty else { return nil }
        return URL(string: l.hasPrefix("http") ? l : "https://" + l)
    }
    /// Wine-Searcher lists the critics' scores of a wine for free.
    private var searchURL: URL? {
        WineSearcherLink.url(for: wine)
    }
    /// ("Wine Advocate", "96", page quoting it) for every critic the wine database knows.
    private var critics: [(name: String, score: String, url: URL?)] {
        let names = wine.dbCritics ?? []
        let links = wine.dbCriticLinks ?? []
        return names.enumerated().compactMap { i, c in
            guard let cut = c.lastIndex(of: " ") else { return nil }
            return (String(c[..<cut]), String(c[c.index(after: cut)...]), Self.url(i < links.count ? links[i] : link))
        }
    }
    /// "hedonism.co.uk/products/…" -> "Hedonism"
    static func shopName(_ u: URL) -> String {
        let host = (u.host ?? "").replacingOccurrences(of: "www.", with: "")
        let known = ["hedonism.co.uk": "Hedonism", "zachys.com": "Zachys", "zyn.ca": "Zyn", "merchantofwine.com": "Merchant of Wine",
                     "winechateau.com": "Wine Chateau", "thatcherswine.com": "Thatcher's", "chambersstwines.com": "Chambers Street",
                     "wineonline.ie": "Wine Online", "crushwineco.com": "Crush", "tannico.it": "Tannico", "fieldandfawcett.co.uk": "Field & Fawcett",
                     "parcellewine.com": "Parcelle", "biondivino.com": "Biondivino", "flatiron-wines.com": "Flatiron", "nyc.flatiron-wines.com": "Flatiron",
                     "sf.flatiron-wines.com": "Flatiron", "wine.sothebys.com": "Sotheby's", "greatwinesdirect.co.uk": "Great Wines Direct",
                     "schenk-wine.ch": "Schenk", "caskcartel.com": "CaskCartel"]
        if let k = known[host] { return k }
        let first = host.split(separator: ".").first.map(String.init) ?? host
        return first.prefix(1).uppercased() + first.dropFirst()
    }
    var body: some View {
        let list = critics
        let fallback = Self.url(link) ?? searchURL
        if fallback != nil || !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "star.leadinghalf.filled").font(.system(size: 17)).foregroundStyle(Palette.wine)
                        .frame(width: 40, height: 40).background(Circle().fill(Palette.wineSoft))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(score.map { "\($0) pts" } ?? "Critic scores").font(.system(size: 20, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.ink)
                            if score != nil {
                                Text(list.count > 1 ? "average of \(list.count) critics" : "critics' average").font(.system(size: 12.5)).foregroundStyle(Palette.inkSoft)
                            }
                        }
                        if list.isEmpty, let fallback {
                            Link(destination: fallback) {
                                Label(link == nil ? "See the scores on Wine-Searcher" : "See where these scores come from", systemImage: "arrow.up.right.square")
                                    .font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                            }
                            .foregroundStyle(Palette.wine).padding(.top, 2)
                        }
                    }
                    Spacer()
                }
                if !list.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.offset) { i, c in
                            HStack(spacing: 10) {
                                Text(c.name).font(.system(size: 14)).foregroundStyle(Palette.ink).lineLimit(1)
                                Spacer(minLength: 8)
                                if let u = c.url {
                                    Link(destination: u) {
                                        Label("quoted by " + Self.shopName(u), systemImage: "arrow.up.right")
                                            .labelStyle(.titleAndIcon).font(.system(size: 12)).lineLimit(1)
                                    }
                                    .foregroundStyle(Palette.wine)
                                }
                                Text(c.score).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.ink)
                                    .frame(minWidth: 40, alignment: .trailing)
                            }
                            .padding(.vertical, 7)
                            if i < list.count - 1 { Divider().overlay(Palette.line.opacity(0.6)) }
                        }
                    }
                    if let searchURL {
                        Link(destination: searchURL) {
                            Label("Compare critics' scores on Wine-Searcher", systemImage: "arrow.up.right.square")
                                .font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundStyle(Palette.wine)
                    }
                    Text("Scores as quoted by wine shops; the critics' own reviews need a subscription.")
                        .font(.system(size: 12)).foregroundStyle(Palette.inkFaint)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
        }
    }
}

/// Fixes a wrongly read wine: its name, producer, vintage and region. The corrected wine replaces the wrong one in this phone's
/// own wine list and is shared (anonymously) so the next scan of this label starts from the right name.
struct EditWineSheet: View {
    @State var wine: WineIdentity
    var onSave: (WineIdentity) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("As printed on the label") {
                    TextField("Wine name (for example Delicado)", text: $wine.name)
                    TextField("Producer (for example Ximénez-Spínola)", text: $wine.producer)
                    TextField("Vintage (or NV)", text: $wine.vintage).keyboardType(.numbersAndPunctuation)
                }
                Section {
                    TextField("Region or appellation", text: $wine.region)
                    TextField("Country", text: $wine.country)
                } header: { Text("Where it is from") } footer: {
                    Text("When you save, Jero looks this wine up again: its grapes, region, price, score and notes are updated to match.")
                }
            }
            .navigationTitle("Correct the wine").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { var w = wine; w.found = true; onSave(w); dismiss() }.fontWeight(.semibold).disabled(wine.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

/// What you paid for a bottle: editable any time, and the cellar compares it with today's value.
struct PaidField: View {
    @Binding var paidUSD: Double?
    @State private var text = ""
    @State private var saved = false
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "creditcard").font(.system(size: 14)).foregroundStyle(Palette.wine)
            TextField("Price you paid, per bottle", text: $text).font(.system(size: 14.5)).keyboardType(.decimalPad).focused($focused)
            Text(Currency.code).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.inkSoft)
            if focused {
                Button("Save") { focused = false; Haptics.success(); withAnimation { saved = true } }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.onWine)
                    .padding(.horizontal, 11).padding(.vertical, 5).background(Capsule().fill(Palette.wine))
            } else if saved || paidUSD != nil {
                Label("Saved", systemImage: "checkmark.circle.fill").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Palette.correct).labelStyle(.titleAndIcon)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Save") { focused = false; Haptics.success(); withAnimation { saved = true } }.fontWeight(.semibold) } }
        .onAppear { if let p = paidUSD { text = String(Int(Currency.convert(p, from: "USD", to: Currency.code).rounded())) } }
        .onChange(of: text) { _, t in
            let v = Double(t.replacingOccurrences(of: ",", with: ".")) ?? 0
            paidUSD = v > 0 ? Currency.convert(v, from: Currency.code, to: "USD") : nil
            saved = false
        }
    }
}

/// Close button + progress bar used by the flows.
struct FlowHeader: View {
    var progress: Double
    var onClose: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Close")
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.line).frame(height: 4)
                    Capsule().fill(Palette.wine).frame(width: max(4, geo.size.width * progress), height: 4)
                        .animation(.spring(), value: progress)
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 36)
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }
}

// MARK: - Scan a wine (details, price, add to cellar)

struct ScanFlow: View {
    @Environment(JournalStore.self) private var journal
    @Environment(\.dismiss) private var dismiss

    @State private var image: UIImage? = nil
    @State private var wine = WineIdentity.empty
    @State private var identified = false
    @State private var working = false
    @State private var error: String? = nil
    @State private var price: PriceInfo? = nil
    @State private var pricing = false
    @State private var checking = false   // the bottle is shown; its grapes and notes are being checked
    @State private var quantity = 1
    @State private var added = false
    @State private var tasteNow = false
    @State private var started = false
    @State private var paidUSD: Double? = nil
    // the label text and the photo named different wines: both are offered ("Which one is it?")
    @State private var alternative: WineIdentity? = nil
    @State private var firstResult: RecognitionResult? = nil
    @State private var noted = false     // this scan is already in the scan list (a later choice corrects it)
    @State private var run = 0           // a choice made meanwhile wins over the first answer's check
    @State private var editing = false   // "Not the right wine?"

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width >= AdaptiveLayout.twoPaneThreshold
            VStack(spacing: 0) {
                FlowHeader(progress: started ? (added ? 1 : 0.6) : 0.15) { dismiss() }
                if wide {
                    // Duo sideways: the label on the left, everything about the wine on the right
                    HStack(spacing: 0) {
                        FlowPhotoPane(image: image, blur: false).frame(width: g.size.width / 2)
                        Rectangle().fill(Palette.line.opacity(0.6)).frame(width: 0.5)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                if !started { capture } else { details }
                            }
                            .padding(.horizontal, Metrics.margin).padding(.top, 10).padding(.bottom, 40)
                        }
                        .scrollIndicators(.hidden)
                        .frame(width: g.size.width / 2 - 0.5)
                        .environment(\.windowWidth, g.size.width / 2).environment(\.isWide, false)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if !started { capture } else { result }
                        }
                        .padding(.horizontal, Metrics.margin).padding(.top, 10).padding(.bottom, 40)
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .background(Palette.paper.ignoresSafeArea())
        // every change on the result (the check ending, the price arriving, another wine chosen) eases in instead of jumping
        .animation(.smooth(duration: 0.4), value: checking)
        .animation(.smooth(duration: 0.4), value: wine)
        .animation(.smooth(duration: 0.4), value: pricing)
        .animation(.smooth(duration: 0.4), value: identified)
        .onChange(of: image) { _, img in if img != nil { begin() } }
        .fullScreenCover(isPresented: $tasteNow) { TastingFlow(blind: false, wine: wine, image: image, price: price) }
    }

    private func begin() {
        withAnimation { started = true }
        Task { await identify() }
    }

    private var capture: some View {
        CaptureStep(eyebrow: "Scan a wine", title: "Snap the label",
                    subtitle: "Fill the frame with the front label. You'll get the details and the average price.",
                    image: $image, onPicking: { withAnimation { started = true }; working = WineRecognizer.isAvailable }) { typed in
            wine.name = typed
            begin()
        }
    }

    @ViewBuilder private var result: some View {
        if let img = image {
            TappablePhoto(image: img, height: 200)   // a tap shows the whole label, also while the wine is being looked up
        }
        details
    }

    @ViewBuilder private var details: some View {
        if working {
            ScanSkeleton()
        } else {
            if let e = error { ErrorNote(message: e) }
            if identified, let alt = alternative, !added {
                WhichWineCard(current: wine, other: alt) { choose(alt) }
            }
            if identified {
                WineInfoCard(wine: wine, checking: checking, onVintage: added ? nil : { y in
                    wine.vintage = y
                    price = nil
                    Task {
                        async let priced: Void = findPrice()
                        var probe = wine; probe.drinkWindow = nil
                        let (e, c) = await WineRecognizer.enrich(probe, force: true)   // the drinking window follows the year
                        journal.noteCost(c)
                        if wine.vintage == y, let d = e.drinkWindow, !d.isEmpty { wine.drinkWindow = d }
                        await priced
                    }
                })
            }
            if identified && !added {
                Button { editing = true } label: {
                    Label("Not the right wine? Correct its name", systemImage: "pencil").font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Palette.wine).padding(.top, -6)
                .sheet(isPresented: $editing) { EditWineSheet(wine: wine) { typed in correct(typed) } }
            }
            if checking { CheckingNote().transition(.opacity) }
            // what to expect in the glass, before deciding to add it (waits for checked grapes: a guess is never shown); until then a
            // placeholder of the same size holds its place, so nothing jumps when the check ends
            if identified && checking { ProfileSkeleton().transition(.opacity) }
            if identified && !checking { BottleProfileCard(wine: wine).transition(.opacity) }
            if !identified {
                TextField("Wine name", text: $wine.name)
                    .font(.system(size: 17, weight: .semibold))
                    .padding(14).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
            }
            PriceCard(price: price, loading: pricing, wine: wine, onRefresh: identified ? { Task { await findPrice() } } : nil)
            if identified { ScoreLinkCard(wine: wine, score: wine.dbScore, link: wine.dbScoreLink) }
            if identified { PaidField(paidUSD: $paidUSD) }

            VStack(spacing: 12) {
                HStack {
                    Text("Bottles").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.ink)
                    Spacer()
                    Stepper(value: $quantity, in: 1...99) {
                        Text("\(quantity)").font(.system(size: 15, weight: .semibold).monospacedDigit())
                    }
                    .fixedSize()
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))

                Button { addToCellar() } label: {
                    Label(added ? "Added to cellar" : "Add to cellar", systemImage: added ? "checkmark" : "plus")
                }
                .buttonStyle(PrimaryButtonStyle(enabled: !added && !wine.name.isEmpty))
                .disabled(added || wine.name.isEmpty)

                Button { tasteNow = true } label: { Label("Taste it now", systemImage: "wineglass") }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(wine.name.isEmpty)
                if added {
                    Button("Done") { dismiss() }.font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.wine)
                        .frame(maxWidth: .infinity).padding(.top, 4)
                }
            }
        }
    }

    /// The bottle appears as soon as it is known; its price is looked up and its grapes and notes checked side by side after that.
    private func identify() async {
        guard WineRecognizer.isAvailable else { return }
        if DailyBudget.reached { error = RecognizerError.limit.errorDescription; return }   // before a free scan is spent
        if !ScanQuota.canScan { PaywallPresenter.shared.show(ScanQuota.reason); return }
        if !Plus.shared.active { ScanQuota.spend() }
        ScanClock.shared.start()
        working = true; error = nil
        var first: RecognitionResult? = nil
        do {
            let r: RecognitionResult
            if let img = image { r = try await WineRecognizer.identifyFast(image: img) }
            else { r = try await WineRecognizer.identifyFast(text: wine.name) }
            var w = WineRecognizer.provisional(r)
            if w.name.isEmpty { w.name = wine.name }
            wine = w
            identified = true
            journal.noteCost(r.costUSD)
            first = r
            firstResult = r
            alternative = r.alternative.map { WineRecognizer.provisional(RecognitionResult(identity: $0, usedImage: true, inputTokens: 0, outputTokens: 0)) }
        } catch { self.error = error.localizedDescription }
        working = false
        guard let r0 = first else { return }
        let mine = run
        let shownName = wine.name
        checking = r0.pending != nil
        let hadProducer = !wine.producer.trimmingCharacters(in: .whitespaces).isEmpty
        async let priced: Void = findPrice()
        let r = await WineRecognizer.finish(r0)
        journal.noteCost(r.costUSD)
        guard run == mine else { await priced; return }   // the other wine was chosen meanwhile: its own check takes over
        var w = r.identity
        if w.name.isEmpty || wine.name != shownName { w.name = wine.name }   // a correction typed meanwhile wins
        wine = w
        checking = false
        if r.limited { self.error = RecognizerError.limit.errorDescription }
        WineDB.shared.noteScan(w, image: image)
        noted = true
        await priced
        // the online search found the producer: the price is looked up again for the right wine
        if !hadProducer, !wine.producer.trimmingCharacters(in: .whitespaces).isEmpty { await findPrice() }
        ScanClock.shared.finish(wine: wine.name)   // TestFlight: Settings > TestFlight > Scan timings
    }

    /// "Not the right wine?" on the result: the typed names are looked up again (list, else Claude and the online check), the
    /// bottle shown and priced again; if the scan was already in the scan list, the correction goes everywhere (scan list, online
    /// list, fingerprints, other phones).
    private func correct(_ typed: WineIdentity) {
        run += 1
        let mine = run
        let was = wine
        alternative = nil
        wine = typed
        price = nil
        checking = true
        Task {
            let (w, cost) = await WineRelook.lookUp(typed, was: was)
            journal.noteCost(cost)
            guard run == mine else { return }
            wine = w
            checking = false
            if !noted { WineDB.shared.noteScan(w, image: image); ScanClock.shared.finish(wine: w.name) }
            WineDB.shared.correct(from: was, to: w, image: image)
            noted = true
            await findPrice()
        }
    }

    /// The other answer was the right one: it is shown, checked and priced, and the first one stays offered (to switch back).
    /// If the first was already in the scan list, the list (and the online list) are corrected.
    private func choose(_ pick: WineIdentity) {
        guard let r0 = firstResult else { return }
        run += 1
        let mine = run
        let was = wine
        alternative = was
        wine = pick
        price = nil
        checking = true
        Haptics.tap()
        Task {
            async let priced: Void = findPrice()
            var r = r0
            r.identity = pick; r.alternative = nil
            if r.pending == nil { r.pending = .fresh(sig: nil) }
            let f = await WineRecognizer.finish(r)
            journal.noteCost(f.costUSD)
            guard run == mine else { await priced; return }
            var w = f.identity
            if w.name.isEmpty { w.name = pick.name }
            wine = w
            checking = false
            // the scan counts once, for the chosen wine; then the first answer is corrected everywhere: the scan list and its iCloud
            // copy, the online list (its row, label signature and fingerprints move to the chosen wine) and the scan timings
            if !noted {
                WineDB.shared.noteScan(w, image: image)
                ScanClock.shared.finish(wine: w.name)
            }
            WineDB.shared.correct(from: was, to: w, image: image)
            noted = true
            await priced
        }
    }

    private func findPrice() async {
        pricing = true
        let t = Date()
        defer { ScanClock.shared.add("Price", since: t) }
        let (p, cost) = await WineRecognizer.averagePrice(for: wine)
        price = p
        journal.noteCost(cost)
        pricing = false
    }

    private func addToCellar() {
        Usage.use("cellar add")
        var b = CellarBottle()
        b.wine = wine
        b.quantity = quantity
        b.price = price
        b.setPaid(paidUSD)
        if let img = image { b.photo = journal.savePhoto(img, id: b.id) }
        journal.addOrMerge(b)
        Haptics.success()
        withAnimation { added = true }
        // added: the scan is finished, back to the journal
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { dismiss() }
    }
}

// MARK: - Tasting (known wine or blind)

struct TastingFlow: View {
    @Environment(JournalStore.self) private var journal
    @Environment(GameProgress.self) private var progress
    @Environment(\.dismiss) private var dismiss

    let blind: Bool
    var wine: WineIdentity? = nil
    var image: UIImage? = nil
    var price: PriceInfo? = nil

    enum Step: Int, CaseIterable { case photo, identify, look, smell, taste, guess, verdict, done }
    @State private var ratingGuide = false
    @AppStorage("jero.seenRatingGuide") private var seenRatingGuide = false

    @State private var step: Step = .photo
    @State private var entry = JournalEntry()
    @State private var photo: UIImage? = nil
    @State private var working = false
    @State private var pricing = false
    @State private var error: String? = nil
    @State private var aromaQuery = ""
    @State private var expandedFamily: String? = nil
    @State private var grapeOptions: [String] = []
    @State private var countryOptions: [String] = []
    @State private var prepared = false

    private var steps: [Step] {
        Step.allCases.filter { s in
            if s == .guess && !blind { return false }
            if (s == .photo || s == .identify) && wine != nil { return false }
            return true
        }
    }

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width >= AdaptiveLayout.twoPaneThreshold
            if wide {
                // Duo sideways: the bottle on the left (hidden while tasting blind), the steps on the right
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        FlowHeader(progress: Double(steps.firstIndex(of: step) ?? 0) / Double(max(1, steps.count - 1))) { dismiss() }
                        FlowPhotoPane(image: photo, blur: false)
                    }
                    .frame(width: g.size.width / 2)
                    Rectangle().fill(Palette.line.opacity(0.6)).frame(width: 0.5)
                    stepScroll
                        .overlay(alignment: .bottom) { footer }
                        .frame(width: g.size.width / 2 - 0.5)
                        .environment(\.windowWidth, g.size.width / 2).environment(\.isWide, false)
                }
            } else {
                VStack(spacing: 0) {
                    FlowHeader(progress: Double(steps.firstIndex(of: step) ?? 0) / Double(max(1, steps.count - 1))) { dismiss() }
                    stepScroll
                }
                .overlay(alignment: .bottom) { footer }
            }
        }
        .background(Palette.paper.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.3), value: step)
        .onChange(of: photo) { _, img in if img != nil && step == .photo { go(.identify) } }
        .sheet(isPresented: $ratingGuide, onDismiss: { seenRatingGuide = true }) { RatingGuideSheet() }
        .onAppear(perform: prepare)
    }

    private var stepScroll: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch step {
                    case .photo: photoStep
                    case .identify: identifyStep
                    case .look: lookStep
                    case .smell: smellStep
                    case .taste: tasteStep
                    case .guess: guessStep
                    case .verdict: verdictStep
                    case .done: doneStep
                    }
                }
                .padding(.horizontal, Metrics.margin)
                .padding(.top, 10)
                .padding(.bottom, 120)
                .id(step)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            }
            .scrollIndicators(.hidden)
    }

    private func prepare() {
            // the first blind tasting starts with how to score a wine
            if blind && !seenRatingGuide { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { ratingGuide = true } }
            guard !prepared else { return }
            prepared = true
            entry.blind = blind ? true : nil
            if let w = wine {
                entry.wine = w
                entry.identified = true
                entry.price = price
                photo = image
                step = .look
            }
    }

    private func go(_ s: Step) { withAnimation { step = s } }

    private func next() {
        if step == .verdict { finish(); return }
        if let i = steps.firstIndex(of: step), i + 1 < steps.count {
            if steps[i + 1] == .guess { prepareGuess() }
            go(steps[i + 1])
        }
    }

    @ViewBuilder private var footer: some View {
        switch step {
        case .photo, .identify: EmptyView()
        case .done:
            doneActions
                .padding(.horizontal, Metrics.margin).padding(.top, 24).padding(.bottom, 10)
                .background(LinearGradient(colors: [Palette.paper.opacity(0), Palette.paper, Palette.paper], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        default:
            Button(step == .verdict ? (blind ? "Reveal the wine" : "Save to journal") : "Continue") { next() }
                .buttonStyle(PrimaryButtonStyle(enabled: step != .guess || (entry.guessGrape != nil && entry.guessCountry != nil)))
                .disabled(step == .guess && (entry.guessGrape == nil || entry.guessCountry == nil))
                .padding(.horizontal, Metrics.margin)
                .padding(.bottom, 10)
                .background(LinearGradient(colors: [Palette.paper.opacity(0), Palette.paper], startPoint: .top, endPoint: .center).ignoresSafeArea())
        }
    }

    // ---- photo
    private var photoStep: some View {
        CaptureStep(eyebrow: blind ? "Blind tasting" : "New tasting", title: "Snap the label",
                    subtitle: blind ? "Jero reads the label and keeps the answer hidden until you've tasted."
                                    : "Fill the frame with the front label.",
                    image: $photo) { typed in
            entry.wine.name = typed
            go(.identify)
        }
    }

    // ---- identify (blind: only the price is shown)
    private var identifyStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let img = photo {
                TappablePhoto(image: img, height: 220)   // a tap shows the whole label; never blurred, the bottle is in your hand
            }
            if working {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Reading the label…").font(.system(size: 15)).foregroundStyle(Palette.inkSoft)
                }
                .padding(.vertical, 16)
            } else if blind {
                VStack(alignment: .leading, spacing: 8) {
                    Text(entry.identified ? "Got it. The wine stays secret for now." : "Couldn't read this label.")
                        .font(.system(size: 19, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text("The only clue is the price. Taste it, guess the grape and the country, then see how close you were.")
                        .font(.system(size: 15)).foregroundStyle(Palette.inkSoft)
                }
                PriceCard(price: entry.price, loading: pricing, wine: entry.wine)
                if let e = error { ErrorNote(message: e) }
                Button("Start blind tasting") { go(.look) }
                    .buttonStyle(PrimaryButtonStyle(enabled: entry.identified))
                    .disabled(!entry.identified)
            } else {
                if let e = error { ErrorNote(message: e) }
                if !entry.identified {
                    // the label couldn't be read: the name is typed by hand
                    TextField("Wine name", text: $entry.wine.name)
                        .font(.system(size: 17, weight: .semibold))
                        .padding(14).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
                }
                Button("Start tasting") { go(.look) }
                    .buttonStyle(PrimaryButtonStyle(enabled: !entry.wine.name.isEmpty))
                    .disabled(entry.wine.name.isEmpty)
                if entry.identified { WineInfoCard(wine: entry.wine) }
            }
        }
        .task {
            guard !entry.identified, WineRecognizer.isAvailable else { return }
            working = true; error = nil
            var first: RecognitionResult? = nil
            do {
                let r: RecognitionResult
                if let img = photo { r = try await WineRecognizer.identifyFast(image: img) }
                else { r = try await WineRecognizer.identifyFast(text: entry.wine.name) }
                var w = WineRecognizer.provisional(r)
                if w.name.isEmpty { w.name = entry.wine.name }
                entry.wine = w
                entry.identified = true
                journal.noteCost(r.costUSD)
                first = r
            } catch { self.error = error.localizedDescription }
            working = false
            guard let r0 = first else { return }
            // the price (blind tastings show it) and the check run side by side while the taster gets started
            async let priced: Void = blindPrice()
            let shownName = entry.wine.name
            let r = await WineRecognizer.finish(r0)
            var w = r.identity
            if w.name.isEmpty || entry.wine.name != shownName { w.name = entry.wine.name }
            entry.wine = w
            if r.limited { self.error = RecognizerError.limit.errorDescription }
            journal.noteCost(r.costUSD)
            WineDB.shared.noteScan(w, image: photo)
            await priced
        }
    }

    /// Blind tastings show only the price: looked up while the taster gets started.
    private func blindPrice() async {
        guard blind else { return }
        pricing = true
        let (p, cost) = await WineRecognizer.averagePrice(for: entry.wine)
        entry.price = p
        journal.noteCost(cost)
        pricing = false
    }

    // ---- look
    private var colorFamily: String {
        let s = entry.wine.style
        return s == "white" || s == "sparkling" || s == "sweet" || s == "orange" ? "white" : (s == "rose" ? "rose" : "red")
    }

    private var lookStep: some View {
        let colors = ContentStore.shared.library.colors.filter { $0.chart == true && $0.family == colorFamily }
        return VStack(alignment: .leading, spacing: 18) {
            stepTitle("Look", "Which color is closest?")
            coach("Tilt your glass over something white. Judge depth at the center, and the hue at the rim.")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 4), spacing: 12) {
                ForEach(colors) { c in
                    Button { entry.colorID = c.id; Haptics.tap() } label: {
                        VStack(spacing: 5) {
                            let on = entry.colorID == c.id
                            Rectangle().fill(Color(hex: c.hex)).aspectRatio(1, contentMode: .fit)
                                .overlay(Rectangle().strokeBorder(on ? Palette.wine : Palette.ink.opacity(0.08), lineWidth: on ? 4 : 0.5))
                                .overlay(alignment: .topTrailing) {
                                    if on { Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(.white, Palette.wine).padding(4) }
                                }
                                .scaleEffect(on ? 1.04 : 1)
                                .shadow(color: on ? Palette.wine.opacity(0.35) : .clear, radius: 6, y: 2)
                            Text(c.name).font(.system(size: 10.5, weight: on ? .bold : .medium)).foregroundStyle(on ? Palette.wine : Palette.ink).lineLimit(2)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            scale("Intensity", value: $entry.intensity, labels: ["Pale", "Medium", "Deep"])
        }
    }

    // ---- smell
    private var smellStep: some View {
        let cats = ContentStore.shared.allAromaCategories()
        let q = aromaQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let results = q.isEmpty ? [] : cats.flatMap(\.items).filter { $0.lowercased().contains(q) }
        return VStack(alignment: .leading, spacing: 18) {
            stepTitle("Smell", "What can you find in the glass?")
            coach("Take a short sniff. Swirl once and sniff again. Pick a family first, then the exact smell.")
            if !entry.aromas.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(entry.aromas, id: \.self) { a in
                            Button { entry.aromas.removeAll { $0 == a } } label: {
                                HStack(spacing: 6) {
                                    FlavorIcon(aroma: a, size: 16)
                                    Text(a).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Palette.ink)
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.inkSoft)
                                }
                                .padding(.horizontal, 11).padding(.vertical, 7)
                                .background(Capsule().fill(Palette.card))
                                .overlay(Capsule().strokeBorder(Palette.wine.opacity(0.5), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.inkSoft)
                TextField("Search aromas", text: $aromaQuery).textInputAutocapitalization(.never)
            }
            .padding(12)
            .background(Capsule().fill(Palette.card))
            if !results.isEmpty {
                FlowLayout(spacing: 8, lineSpacing: 8) { ForEach(results, id: \.self) { aromaToggle($0, highlighted: false) } }
            }
            if q.isEmpty {
                // two families per row; the one you tap opens right under its own row
                let rows = stride(from: 0, to: cats.count, by: 2).map { Array(cats[$0..<min($0 + 2, cats.count)]) }
                VStack(spacing: 10) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 10) {
                            ForEach(row) { cat in familyButton(cat) }
                            if row.count == 1 { Color.clear.frame(maxWidth: .infinity) }
                        }
                        if let id = expandedFamily, let cat = row.first(where: { $0.id == id }) {
                            VStack(alignment: .leading, spacing: 10) {
                                Eyebrow(cat.name)
                                FlowLayout(spacing: 8, lineSpacing: 8) { ForEach(cat.items, id: \.self) { aromaToggle($0, highlighted: false) } }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(hex: cat.color).opacity(0.10)))
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
            }
        }
    }

    private func familyButton(_ cat: AromaCategory) -> some View {
        let picked = cat.items.filter { entry.aromas.contains($0) }.count
        let open = expandedFamily == cat.id
        return Button { withAnimation(.easeInOut(duration: 0.2)) { expandedFamily = open ? nil : cat.id } } label: {
            HStack(spacing: 10) {
                FlavorIcon(aroma: cat.items.first ?? "", size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(cat.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.ink).lineLimit(1)
                    Text(picked > 0 ? "\(picked) picked" : "\(cat.items.count) aromas").font(.system(size: 11.5)).foregroundStyle(Palette.inkSoft)
                }
                Spacer(minLength: 0)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.inkFaint)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(picked > 0 ? Color(hex: cat.color).opacity(0.30) : Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(open ? Palette.wine : (picked > 0 ? Color(hex: cat.color).mix(with: .black, 0.15) : Palette.line.opacity(0.7)),
                              lineWidth: open || picked > 0 ? 2.2 : 0.7))
            .overlay(alignment: .topTrailing) {
                if picked > 0 {
                    Text("\(picked)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20).background(Circle().fill(Palette.wine)).offset(x: 6, y: -6)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func coach(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            BrandDroplet(size: 30)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Palette.card))
            Text(text).font(.system(size: 14.5)).foregroundStyle(Palette.ink)
                .padding(12)
                .background(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 14, bottomTrailingRadius: 14,
                                                   topTrailingRadius: 14, style: .continuous).fill(Palette.card))
        }
    }

    private func aromaToggle(_ a: String, highlighted: Bool) -> some View {
        let on = entry.aromas.contains(a)
        return Button {
            if on { entry.aromas.removeAll { $0 == a } } else { entry.aromas.append(a) }
            Haptics.tap()
        } label: {
            HStack(spacing: 5) {
                if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                FlavorIcon(aroma: a, size: 16, color: on ? Palette.onWine : nil)
                Text(a).font(.system(size: 13.5, weight: on ? .semibold : .medium))
            }
            .foregroundStyle(on ? Palette.onWine : Palette.ink)
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(Capsule().fill(on ? Palette.wine : (highlighted ? Palette.wineSoft : Palette.card)))
            .overlay(Capsule().strokeBorder(on ? Palette.wine : Palette.line.opacity(0.8), lineWidth: on ? 0 : 0.7))
            .shadow(color: on ? Palette.wine.opacity(0.3) : .clear, radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }

    // ---- taste
    private var tasteStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            stepTitle("Taste", "Structure, one sensation at a time.")
            coach("Take a sip and let it coat your mouth. Mouth watering? That's acidity. Drying gums? That's tannin.")
            scale("Sweetness", value: $entry.sweetness, labels: ["Dry", "Off-dry", "Medium", "Sweet"])
            scale("Acidity", value: $entry.acidity, labels: ["Low", "Med−", "Medium", "Med+", "High"])
            if colorFamily == "red" {
                scale("Tannin", value: $entry.tannin, labels: ["Low", "Med−", "Medium", "Med+", "High"])
            }
            scale("Body", value: $entry.body, labels: ["Light", "Med−", "Medium", "Med+", "Full"])
            scale("Finish", value: $entry.finish, labels: ["Short", "Med−", "Medium", "Med+", "Long"])
        }
    }

    // ---- guess (blind)
    private func prepareGuess() {
        guard grapeOptions.isEmpty else { return }
        let lib = ContentStore.shared.library
        let truthGrape = matchGrape(entry.wine.grapes.first)?.name ?? entry.wine.grapes.first ?? ""
        let berry = matchGrape(entry.wine.grapes.first)?.berry ?? (colorFamily == "red" ? .black : .white)
        var g = lib.grapes.filter { $0.berry == berry && $0.name != truthGrape && $0.level <= 2 }.map(\.name).shuffled().prefix(3).map { $0 }
        if !truthGrape.isEmpty { g.append(truthGrape) }
        grapeOptions = g.shuffled()
        let truthCountry = entry.wine.country
        var c = lib.regions.filter { $0.kind == "country" && $0.name != truthCountry }.map(\.name).shuffled().prefix(3).map { $0 }
        if !truthCountry.isEmpty { c.append(truthCountry) }
        countryOptions = c.shuffled()
    }

    private var guessStep: some View {
        VStack(alignment: .leading, spacing: 20) {
            stepTitle("Your guess", "Trust your nose and palate.")
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Grape")
                ForEach(grapeOptions, id: \.self) { g in option(g, selected: entry.guessGrape == g) { entry.guessGrape = g } }
            }
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Country")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                    ForEach(countryOptions, id: \.self) { c in option(c, selected: entry.guessCountry == c) { entry.guessCountry = c } }
                }
            }
        }
    }

    private func option(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button { action(); Haptics.tap() } label: { Text(text) }
            .buttonStyle(TileStyle(state: selected ? .selected : .idle))
    }

    // ---- verdict
    private var verdictStep: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                stepTitle("Verdict", "Score it out of 100, like the critics.")
                Spacer()
                Button { ratingGuide = true } label: {
                    Image(systemName: "questionmark.circle").font(.system(size: 20)).foregroundStyle(Palette.wine)
                }
            }
            VStack(spacing: 2) {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text("\(entry.points)").font(.system(size: 64, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.bordeaux)
                        .contentTransition(.numericText())
                    Text("/100").font(.system(size: 20, weight: .medium)).foregroundStyle(Palette.inkFaint)
                }
                Text(RatingGuide.band(entry.points).0).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.wine)
            }
            .frame(maxWidth: .infinity)
            Slider(value: Binding(get: { Double(entry.points) }, set: { entry.rating = Int($0.rounded()); Haptics.tap() }), in: 50...100, step: 1)
                .tint(Palette.wine)
            HStack {
                Text("50").font(.system(size: 11)).foregroundStyle(Palette.inkFaint)
                Spacer()
                Text("80 good · 90 outstanding · 95+ classic").font(.system(size: 11)).foregroundStyle(Palette.inkFaint)
                Spacer()
                Text("100").font(.system(size: 11)).foregroundStyle(Palette.inkFaint)
            }
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow("What stood out")
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(["Balanced", "Long finish", "Intense", "Complex", "Great value", "Would buy again", "Too oaky", "Too sweet", "Harsh"], id: \.self) { q in
                        let on = entry.quality.contains(q)
                        Button {
                            if on { entry.quality.removeAll { $0 == q } } else { entry.quality.append(q) }
                        } label: {
                            Text(q).font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(on ? Palette.onWine : Palette.ink)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(Capsule().fill(on ? Palette.wine : Palette.card))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow("Notes")
                TextField("Where, with whom, with what…", text: $entry.notes, axis: .vertical)
                    .lineLimit(3...6)
                    .padding(14).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
                NotePhotosRow(photos: Binding(get: { entry.notePhotos ?? [] }, set: { entry.notePhotos = $0.isEmpty ? nil : $0 }))
            }
        }
    }

    // ---- done / reveal
    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            // the bottle you tasted: its picture, the colour you saw, your score
            TastedHero(entry: entry, photo: photo, blind: blind, xp: blind ? 25 : 15)
            if blind, let s = entry.score {
                HStack(spacing: 18) {
                    ZStack {
                        GoalRing(progress: Double(s) / 100, lineWidth: 6).frame(width: 72, height: 72)
                        VStack(spacing: 0) {
                            Text("\(s)").font(.system(size: 22, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.ink)
                            Text("/100").font(.system(size: 10)).foregroundStyle(Palette.inkFaint)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(TastingScore.breakdown(entry).enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 8) {
                                Image(systemName: item.2 ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.system(size: 13)).foregroundStyle(item.2 ? Palette.correct : Palette.wrong)
                                Text(item.1).font(.system(size: 13.5)).foregroundStyle(Palette.ink)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(padding: 16)
            }
            // your nose: what you picked, right in green, wrong in red, then what you missed
            TastedAromasCard(wine: entry.wine, picked: entry.aromas)
            // your palate against what this wine is expected to be
            if WineProfile.estimate(entry.wine) != nil {
                BottleProfileCard(wine: entry.wine, tasting: entry)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Your palate").font(.jero(size: 17, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text("We don't know this wine's profile yet, so here are your own marks.")
                        .font(.jero(size: 13)).foregroundStyle(Palette.inkSoft).padding(.top, -4)
                    palateRow("Sweetness", entry.sweetness, of: 4)
                    palateRow("Acidity", entry.acidity, of: 5)
                    if entry.wine.style == "red" { palateRow("Tannin", entry.tannin, of: 5) }
                    palateRow("Body", entry.body, of: 5)
                    palateRow("Finish", entry.finish, of: 5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(padding: 16)
            }
            if blind {
                WineInfoCard(wine: entry.wine)
                if entry.price != nil { PriceCard(price: entry.price, wine: entry.wine) }
            }
        }
    }

    private func palateRow(_ name: String, _ v: Int, of n: Int) -> some View {
        HStack(spacing: 12) {
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink).frame(width: 80, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(1...n, id: \.self) { i in Capsule().fill(i <= v ? Palette.brass : Palette.line).frame(height: 5) }
            }
        }
    }

    /// The last page's buttons, pinned at the bottom. A bottle from the cellar: taking one out or keeping it IS the way to finish
    /// (no separate Done); any other wine: Done.
    @ViewBuilder private var doneActions: some View {
        VStack(spacing: 10) {
            if let b = journal.cellarBottle(for: entry.wine) {
                Text(b.quantity > 1 ? "You have \(b.quantity) of these in your cellar. You can move it back from the tasting later."
                                    : "This bottle is in your cellar. You can move it back from the tasting later.")
                    .font(.jero(size: 13.5, weight: .medium)).foregroundStyle(Palette.inkSoft).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button { Haptics.success(); journal.moveToTastings(b, entryID: entry.id); dismiss() } label: { Text("Move to tastings") }
                        .buttonStyle(PrimaryButtonStyle())
                    Button { Haptics.tap(); dismiss() } label: { Text("Keep in cellar") }
                        .buttonStyle(SecondaryButtonStyle())
                }
            } else {
                Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private func finish() {
        Usage.use("tasting saved")
        if let img = photo { entry.photo = journal.savePhoto(img, id: entry.id) }
        entry.date = Date()
        if blind { entry.score = TastingScore.total(entry) }
        journal.upsert(entry)
        progress.award(xp: blind ? 25 : 15)
        Haptics.success()
        go(.done)   // the last page asks, at its bottom, whether to take a bottle out of the cellar
    }

    private func stepTitle(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t).font(.screenTitle).kerning(-0.4).foregroundStyle(Palette.ink)
            Text(sub).font(.system(size: 15)).foregroundStyle(Palette.inkSoft)
        }
    }

    private func scale(_ title: String, value: Binding<Int>, labels: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(title)
            HStack(spacing: 6) {
                ForEach(Array(labels.enumerated()), id: \.offset) { i, l in
                    let v = i + 1
                    Button { value.wrappedValue = v; Haptics.tap() } label: {
                        Text(l).font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(value.wrappedValue == v ? Palette.onWine : Palette.ink)
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(value.wrappedValue == v ? Palette.wine : Palette.card))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

func matchGrape(_ name: String?) -> Grape? {
    guard var n = name?.lowercased(), !n.isEmpty else { return nil }
    // names garbled by a wrong text encoding in some shop data ("mourvã¨dre", "sã©millon")
    if n.contains("ã") {
        for (bad, good) in [("ã¨", "è"), ("ã©", "é"), ("ã¼", "ü"), ("ã±", "ñ"), ("ã­", "í"), ("ã¡", "á"), ("ã³", "ó"), ("ã¢", "â"), ("ã´", "ô")] {
            n = n.replacingOccurrences(of: bad, with: good)
        }
    }
    return GrapeIndex.shared.match(n)
}

/// Grape names and other names, looked up exactly first, then the longest name inside a longer one ("Malvasia Nera" is
/// Malvasia Nera, not Malvasia; "Lambrusco Grasparossa" is Lambrusco). Built once from the library.
final class GrapeIndex {
    static let shared = GrapeIndex()
    private let exact: [String: Grape]
    private let names: [(String, Grape)]     // longest first, folded

    private init() {
        func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        var e: [String: Grape] = [:], all: [(String, Grape)] = []
        for g in ContentStore.shared.library.grapes {
            for n in [g.name] + (g.aka ?? []) {
                let f = fold(n)
                if e[f] == nil { e[f] = g }
                all.append((f, g))
            }
        }
        exact = e
        names = all.sorted { $0.0.count > $1.0.count }
    }

    private func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }

    func match(_ raw: String) -> Grape? {
        let n = fold(raw).trimmingCharacters(in: .whitespaces)
        if let g = exact[n] { return g }
        // "Ruländer (Pinot Gris)", "Pinot Gris / Grigio": each part on its own
        for part in n.components(separatedBy: CharacterSet(charactersIn: "()/,;")).map({ $0.trimmingCharacters(in: .whitespaces) })
            where part.count >= 3 && part != n {
            if let g = exact[part] { return g }
        }
        // the longest known name inside it, as whole words ("old vine zinfandel", "lambrusco grasparossa")
        let padded = " " + n.map { $0.isLetter || $0.isNumber ? $0 : " " }.reduce(into: "") { $0.append($1) } + " "
        for (f, g) in names where f.count >= 4 {
            let p = " " + f.map { $0.isLetter || $0.isNumber ? $0 : " " }.reduce(into: "") { $0.append($1) } + " "
            if padded.contains(p) { return g }
        }
        return nil
    }
}

/// Blind-tasting score out of 100: grape 30, country 20, aromas 30, structure 20.
enum TastingScore {
    static func grapeRight(_ e: JournalEntry) -> Bool {
        guard let g = e.guessGrape?.lowercased(), !g.isEmpty else { return false }
        return e.wine.grapes.contains { $0.lowercased().contains(g) || g.contains($0.lowercased()) }
    }
    static func countryRight(_ e: JournalEntry) -> Bool {
        guard let c = e.guessCountry, !c.isEmpty else { return false }
        return e.wine.country.localizedCaseInsensitiveContains(c) || c.localizedCaseInsensitiveContains(e.wine.country)
    }
    static func aromaFraction(_ e: JournalEntry) -> Double {
        let typical = e.wine.tastingNotes.map { $0.lowercased() }
        guard !typical.isEmpty else { return 0.5 }
        var hits = 0.0
        let fams = Set(typical.compactMap { ContentStore.shared.aromaCategory(forItem: $0)?.id })
        for a in e.aromas {
            if typical.contains(a.lowercased()) { hits += 1 }
            else if let f = ContentStore.shared.aromaCategory(forItem: a)?.id, fams.contains(f) { hits += 0.5 }
        }
        return min(1, hits / Double(min(4, typical.count)))
    }
    static func structureFraction(_ e: JournalEntry) -> Double {
        guard let g = matchGrape(e.wine.grapes.first) else { return 0.5 }
        var checks = [abs(g.body - e.body) <= 1, abs(g.acidity - e.acidity) <= 1]
        if g.berry == .black { checks.append(abs(g.tannin - e.tannin) <= 1) }
        return Double(checks.filter { $0 }.count) / Double(checks.count)
    }
    static func total(_ e: JournalEntry) -> Int {
        let s = (grapeRight(e) ? 30.0 : 0) + (countryRight(e) ? 20 : 0) + aromaFraction(e) * 30 + structureFraction(e) * 20
        return Int(s.rounded())
    }
    /// (id, text, good)
    static func breakdown(_ e: JournalEntry) -> [(String, String, Bool)] {
        [("g", grapeRight(e) ? "Grape: \(e.guessGrape ?? "") ✓" : "Grape: you said \(e.guessGrape ?? "–")", grapeRight(e)),
         ("c", countryRight(e) ? "Country: \(e.guessCountry ?? "") ✓" : "Country: you said \(e.guessCountry ?? "–")", countryRight(e)),
         ("a", "Aromas: \(Int((aromaFraction(e) * 100).rounded()))% match", aromaFraction(e) >= 0.5),
         ("s", "Structure: \(Int((structureFraction(e) * 100).rounded()))% match", structureFraction(e) >= 0.5)]
    }
}

// MARK: - Tasting detail

struct EntryDetailView: View {
    let entryID: UUID
    @Environment(JournalStore.self) private var journal
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        if let e = journal.entries.first(where: { $0.id == entryID }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let img = JournalStore.display(e.photo) {
                        TappablePhoto(image: img)   // a tap shows the whole picture
                    }
                    HStack(alignment: .top) {
                        ScreenHeader(eyebrow: (e.isBlind ? "Blind · " : "") + e.date.formatted(date: .abbreviated, time: .omitted), title: e.title,
                                     subtitle: [e.wine.englishTitle ?? "", e.wine.vintage, e.wine.labelName == nil ? e.wine.producer : "", e.wine.region].filter { !$0.isEmpty }.joined(separator: " · "))
                        VStack(spacing: 0) {
                            Text("\(e.points)").font(.system(size: 30, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.bordeaux)
                            Text(e.score != nil ? "/100" : "/10").font(.system(size: 12)).foregroundStyle(Palette.inkFaint)
                        }
                        .padding(.top, 20)
                    }
                    if e.cellarCopy != nil {
                        Button { Haptics.success(); withAnimation { journal.moveBackToCellar(e) } } label: {
                            Label("Move back to cellar", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                    if e.isBlind {
                        GroupCard {
                            ForEach(Array(TastingScore.breakdown(e).enumerated()), id: \.offset) { i, item in
                                HStack(spacing: 10) {
                                    Image(systemName: item.2 ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(item.2 ? Palette.correct : Palette.inkFaint)
                                    Text(item.1).font(.system(size: 14.5)).foregroundStyle(Palette.ink)
                                    Spacer()
                                }
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .overlay(alignment: .bottom) { if i < 3 { Hairline().padding(.leading, 40) } }
                            }
                        }
                    }
                    // your tasting first: notes, what stood out, the colour you saw, your photos
                    yourNotes(e)
                    // the palate once: what this wine is expected to be, with your marks beside it (only yours if it is unknown)
                    if e.identified && WineProfile.estimate(e.wine) != nil {
                        BottleProfileCard(wine: e.wine, tasting: e)
                    } else {
                        section("Your palate") {
                            VStack(alignment: .leading, spacing: 8) {
                                row("Sweetness", e.sweetness, of: 4)
                                row("Acidity", e.acidity, of: 5)
                                if e.wine.style == "red" { row("Tannin", e.tannin, of: 5) }
                                row("Body", e.body, of: 5)
                                row("Finish", e.finish, of: 5)
                            }
                        }
                    }
                    if !e.aromas.isEmpty || !AromaCompareCard.typical(e.wine).isEmpty {
                        TastedAromasCard(wine: e.wine, picked: e.aromas)   // the same marking as at the end of the tasting
                    }
                    // then the bottle itself
                    if e.identified { WineInfoCard(wine: e.wine) }
                    if let p = e.price { PriceCard(price: p, wine: e.wine) }
                    if e.identified { ScoreLinkCard(wine: e.wine, score: e.wine.dbScore, link: e.wine.dbScoreLink) }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Text("Delete tasting").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.wrong)
                    }
                    .padding(.top, 10)
                }
                .padding(.horizontal, Metrics.margin)
                .padding(.vertical, 12)
            }
            .background(Palette.paper.ignoresSafeArea())
            .pageChrome()
            .confirmationDialog("Delete this tasting?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { journal.delete(e); dismiss() }
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: title)
            c()
        }
    }

    /// Notes, what stood out, the colour and the note photos in one card (nothing when the tasting has none of them).
    @ViewBuilder private func yourNotes(_ e: JournalEntry) -> some View {
        let color = e.colorID.flatMap { ContentStore.shared.color($0) }
        let photos = e.notePhotos ?? []
        if !e.notes.isEmpty || !e.quality.isEmpty || color != nil || !photos.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Your notes").font(.jero(size: 17, weight: .semibold)).foregroundStyle(Palette.ink)
                if !e.notes.isEmpty {
                    Text(e.notes).font(.jero(size: 15)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                }
                if !e.quality.isEmpty {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(e.quality, id: \.self) { q in
                            Text(q).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.wine)
                                .padding(.horizontal, 10).padding(.vertical, 5).background(Capsule().fill(Palette.wineSoft))
                        }
                    }
                }
                if let c = color {
                    HStack(spacing: 10) {
                        Rectangle().fill(Color(hex: c.hex)).frame(width: 22, height: 22)
                        Text("Colour: \(c.name)").font(.jero(size: 14)).foregroundStyle(Palette.inkSoft)
                    }
                }
                if !photos.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Array(photos.enumerated()), id: \.offset) { _, d in
                                if let img = UIImage(data: d) { TappablePhoto(image: img, height: 120).frame(width: 120) }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle(padding: 16)
        }
    }

    private func row(_ name: String, _ v: Int, of n: Int) -> some View {
        HStack(spacing: 12) {
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink).frame(width: 80, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(1...n, id: \.self) { i in Capsule().fill(i <= v ? Palette.wine : Palette.line).frame(height: 5) }
            }
        }
    }
}

// MARK: - Cellar bottle detail

struct CellarDetailView: View {
    let bottleID: UUID
    @Environment(JournalStore.self) private var journal
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var pricing = false
    @State private var tasting = false
    @State private var editing = false
    @State private var relooking = false   // looking the wine up again after a correction

    var body: some View {
        if let b = journal.cellar.first(where: { $0.id == bottleID }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let img = JournalStore.display(b.photo) {
                        TappablePhoto(image: img)   // a tap shows the whole picture
                    }
                    ScreenHeader(eyebrow: "In your cellar", title: b.title,
                                 subtitle: [b.wine.englishTitle ?? b.wine.producer, "Added " + b.added.formatted(date: .abbreviated, time: .omitted)].filter { !$0.isEmpty }.joined(separator: " · "))
                    Button { editing = true } label: {
                        Label("Not the right wine? Correct its name", systemImage: "pencil").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(Palette.wine).padding(.top, -8)
                    Button { tasting = true } label: { Label("Taste this bottle", systemImage: "wineglass") }
                        .buttonStyle(PrimaryButtonStyle())
                    if relooking { CheckingNote(text: "Looking up \(b.title) again…") }
                    WineGlance(wine: b.wine, price: b.price, points: b.roughRating, pointsAreGuess: true, pricing: pricing, showMap: false)
                    WineInfoCard(wine: b.wine, compact: true, onVintage: { y in setVintage(y, on: b) })
                    // body, acidity, tannin… expected from its grapes and place; your own marks beside them once you have tasted it
                    BottleProfileCard(wine: b.wine, tasting: journal.entries.first { WineDB.key($0.wine) == WineDB.key(b.wine) })
                    RegionMapCard(wine: b.wine)
                    PriceCard(price: b.price, loading: pricing, quantity: b.quantity, wine: b.wine) { Task { await refresh(b) } }
                    PaidField(paidUSD: Binding(get: { b.paidUSD }, set: { v in var c = b; c.setPaid(v); journal.upsert(c) }))
                    if let paid = b.paidTotal, b.value > 0 {
                        let diff = b.value - paid
                        HStack {
                            Text("Today vs. what you paid").font(.system(size: 14)).foregroundStyle(Palette.inkSoft)
                            Spacer()
                            Text((diff >= 0 ? "+" : "−") + money(abs(diff), b.price?.currency ?? "USD"))
                                .font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(diff >= 0 ? Palette.correct : Palette.wrong)
                        }
                        .padding(.horizontal, 4)
                    }
                    HStack {
                        Text("Bottles").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.ink)
                        Spacer()
                        Stepper(value: Binding(get: { b.quantity }, set: { v in var c = b; c.quantity = v; journal.upsert(c) }), in: 0...99) {
                            Text("\(b.quantity)").font(.system(size: 15, weight: .semibold).monospacedDigit())
                        }
                        .fixedSize()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
                    ScoreLinkCard(wine: b.wine, score: b.wine.dbScore, link: b.wine.dbScoreLink)
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Text("Remove from cellar").font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.wrong)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
                }
                .padding(.horizontal, Metrics.margin)
                .padding(.vertical, 12)
            }
            .background(Palette.paper.ignoresSafeArea())
            .pageChrome()
            // prices saved as an average by older builds are checked again: the list now shows the cheapest shop
            .task { if let p = b.price, p.source.hasPrefix("Average of"), !pricing { await refresh(b) } }
            .fullScreenCover(isPresented: $tasting) {
                TastingFlow(blind: false, wine: b.wine, image: JournalStore.image(b.photo), price: b.price)
            }
            .sheet(isPresented: $editing) {
                EditWineSheet(wine: b.wine) { fixed in
                    // the old price belonged to the wrong wine: it goes at once (the price tile and card show it loading)
                    var c = b; c.wine = fixed
                    if c.price?.source != "You paid" { c.price = nil }
                    journal.upsert(c)
                    pricing = true
                    WineDB.shared.correct(from: b.wine, to: fixed, image: JournalStore.image(b.photo))
                    // the corrected wine is looked up again straight away: grapes, region, score, notes, then the price
                    Task { await relook(c, was: b.wine) }
                }
            }
            .confirmationDialog("Remove this wine from your cellar?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { journal.delete(b); dismiss() }
            }
        } else {
            // the bottle left the cellar (taken out after a tasting): back to the cellar, not a blank page
            Color.clear.onAppear { dismiss() }
        }
    }


    /// After a correction: the wine is identified again from the names you typed (our wine list first, else Claude and the
    /// online check), and everything about it is replaced; what you typed (name, producer, and any field you changed) wins.
    private func relook(_ b: CellarBottle, was old: WineIdentity) async {
        relooking = true
        pricing = true
        defer { relooking = false; pricing = false }
        do {
            let (w, cost) = await WineRelook.lookUp(b.wine, was: old)
            journal.noteCost(cost)
            // tastings of the same (wrong) wine follow the correction
            let oldKey = WineDB.key(old)
            for e in journal.entries where WineDB.key(e.wine) == oldKey {
                var f = e; f.wine = w; journal.upsert(f)
            }
            if var c = journal.cellar.first(where: { $0.id == b.id }) {
                c.wine = w
                if c.price?.source != "You paid" { c.price = nil }
                journal.upsert(c)
                WineDB.shared.save(w)
                PriceCloud.shareWine(w)
                await refresh(c, corrected: true)
                return
            }
        }
        await refresh(b, corrected: true)
    }

    /// The bottle's price looked up again. After a correction the new wine's price replaces the old one even when nothing is
    /// found (the old one was the wrong wine's), and the bottle is read fresh from the journal so no other change is lost.
    /// The label printed no year and one was chosen: the bottle is re-priced for that year and its drinking window follows it.
    private func setVintage(_ y: String, on b: CellarBottle) {
        var c = b
        c.wine.vintage = y
        c.wine.drinkWindow = nil
        if c.price?.source != "You paid" { c.price = nil }
        journal.upsert(c)
        Task {
            async let priced: Void = refresh(c, corrected: true)
            let (e, cost) = await WineRecognizer.enrich(c.wine, force: true)
            journal.noteCost(cost)
            if var n = journal.cellar.first(where: { $0.id == b.id }), n.wine.vintage == y, let d = e.drinkWindow, !d.isEmpty {
                n.wine.drinkWindow = d
                journal.upsert(n)
            }
            await priced
        }
    }

    private func refresh(_ b: CellarBottle, corrected: Bool = false) async {
        pricing = true
        let (p, cost) = await WineRecognizer.averagePrice(for: b.wine)
        journal.noteCost(cost)
        if var c = journal.cellar.first(where: { $0.id == b.id }) {
            if let p { c.price = p } else if corrected, c.price?.source != "You paid" { c.price = nil }
            if p != nil || corrected { journal.upsert(c) }
        }
        pricing = false
    }
}

// MARK: - Camera

extension UIImage {
    /// A copy no bigger than `maxSide` points on its long edge (a camera photo is 12 megapixels: decoding and drawing it
    /// at full size made the scan screen freeze for a second after the shutter).
    func jeroScaled(maxSide: CGFloat = 1600) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let k = maxSide / longest
        let target = CGSize(width: size.width * k, height: size.height * k)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        return UIGraphicsImageRenderer(size: target, format: fmt).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
    /// Decodes a picked photo straight to a small size (never builds the full-size bitmap).
    static func jeroThumbnail(from data: Data, maxSide: CGFloat = 1600) -> UIImage? {
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxSide]
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    @Binding var image: UIImage?
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            // show the next screen at once: hand over a small copy
            parent.image = (info[.originalImage] as? UIImage)?.jeroScaled()
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// The 100-point scale, as critics use it.
enum RatingGuide {
    static let bands: [(ClosedRange<Int>, String, String)] = [
        (96...100, "Classic", "A great wine: everything in balance, complex and long. Rare."),
        (90...95, "Outstanding", "Real character and style. A wine you remember."),
        (85...89, "Very good", "Well made, with something special about it."),
        (80...84, "Good", "Solid and pleasant; nothing wrong, nothing striking."),
        (70...79, "Average", "Drinkable but plain, or with small flaws."),
        (50...69, "Below average", "Faulty, unbalanced or dull."),
    ]
    static func band(_ p: Int) -> (String, String) {
        let b = bands.first { $0.0.contains(p) } ?? bands.last!
        return (b.1, b.2)
    }
}

struct RatingGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(eyebrow: "Before you taste", title: "Scoring out of 100",
                             subtitle: "Jero uses the 100-point scale made famous by Robert Parker and used by Wine Spectator, James Suckling and Vinous. Every wine starts at 50; the points above that reward what you find in the glass.")
                VStack(spacing: 0) {
                    ForEach(Array(RatingGuide.bands.enumerated()), id: \.offset) { i, b in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(b.0.lowerBound)–\(b.0.upperBound)").font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white).frame(width: 64, height: 26)
                                .background(Capsule().fill(Palette.bordeaux.opacity(1 - Double(i) * 0.13)))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.1).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                                Text(b.2).font(.system(size: 13.5)).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 10)
                        if i < RatingGuide.bands.count - 1 { Hairline() }
                    }
                }
                .cardStyle(padding: 14)
                VStack(alignment: .leading, spacing: 8) {
                    Eyebrow("How the points add up")
                    Text("Critics weigh balance (fruit, acid, tannin, alcohol in harmony), intensity, complexity and length of the finish, the same BLIC you learn in the course. Score what is in the glass, not the label or the price.")
                        .font(.system(size: 15)).foregroundStyle(Palette.ink).lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .cardStyle(padding: 16)
                Button { dismiss() } label: {
                    Text("Got it").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.bordeaux))
                }
                .buttonStyle(PressableStyle())
            }
            .padding(Metrics.margin)
        }
        .background(Palette.paper.ignoresSafeArea())
        .presentationDragIndicator(.visible)
    }
}


/// The drinking window as a curve: it rises to the peak and falls away, with today marked.
struct DrinkWindowChart: View {
    let window: String
    let vintage: String
    @State private var touched: CGFloat? = nil

    /// The wine's life from its vintage: it rises to its peak, then slowly fades; the drinking window is shaded. The peak comes
    /// from the vintage and the end of the window (a little past the middle of its life), so a 1976 Spätlese peaked decades ago
    /// and a 2024 Bordeaux peaks in a year or two: no two wines draw the same curve.
    private struct Life {
        let start: Int, end: Int, born: Int?, lo: Int, hi: Int, peak: Double
        init?(window: String, vintage: String) {
            guard let w = DrinkWindow.years(window) else { return nil }
            start = w.start; end = w.end
            let now = Calendar.current.component(.year, from: Date())
            if let v = Int(vintage.prefix(4)), v >= 1900, v <= w.end { born = v } else { born = nil }
            if let v = born {
                peak = min(Double(w.end) - 0.5, max(Double(v) + 1, Double(v) + Double(w.end - v) * 0.55))
                lo = v
            } else {
                peak = Double(w.start) + Double(w.end - w.start) * 0.4
                lo = min(w.start, now) - 2
            }
            hi = max(w.end, now) + max(2, (w.end - lo) / 12)
        }
        /// 0…1: how good the wine is that year (low when young, 1 at its peak, fading after, gone past the window).
        func level(_ t: Double) -> Double {
            let a = Double(lo), b = Double(end), p = peak
            if t <= p {
                let u = max(0, min(1, (t - a) / max(0.5, p - a)))
                return 0.18 + 0.82 * (u * u * (3 - 2 * u))
            }
            if t <= b {
                let u = (t - p) / max(0.5, b - p)
                return 1 - 0.55 * u * u
            }
            let u = min(1, (t - b) / max(1, Double(hi) - b))
            return 0.45 * (1 - u) * (1 - u) + 0.03
        }
    }

    private func phase(_ yr: Int, _ l: Life) -> String {
        // Follows the curve, not the window's first year: a past-peak wine whose window was read as "now–2026" used to show
        // "Too young" on its own peak.
        let t = Double(yr)
        if yr > l.end { return "Past its best" }
        if abs(t - l.peak) <= max(1, Double(l.end - l.lo) * 0.15) { return "At its peak" }
        if t > l.peak { return "Past its peak, still good" }
        return l.level(t) < 0.6 ? "Too young" : "Getting there"
    }

    var body: some View {
        if let l = Life(window: window, vintage: vintage) {
            let now = Calendar.current.component(.year, from: Date())
            let span = Double(max(1, l.hi - l.lo))
            let peakYear = Int(l.peak.rounded())
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "calendar").font(.system(size: 13)).foregroundStyle(Palette.wine)
                    Text("Drink " + (l.start == l.end ? "in " + String(l.start) : String(l.start) + "–" + String(l.end)))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink)
                    Spacer()
                    Text(Double(now) > l.peak + 1 ? "Peaked ~" + String(peakYear)
                         : (Double(now) < l.peak - 1 ? "Peak ~" + String(peakYear) : "At its peak now"))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.wine)
                }
                GeometryReader { geo in
                    let W = geo.size.width, H = geo.size.height - 18
                    let x: (Double) -> CGFloat = { CGFloat(($0 - Double(l.lo)) / span) * W }
                    let y: (Double) -> CGFloat = { 4 + (1 - CGFloat(l.level($0))) * (H - 4) }
                    let curve = Path { p in
                        let n = 80
                        for i in 0...n {
                            let t = Double(l.lo) + span * Double(i) / Double(n)
                            let pt = CGPoint(x: x(t), y: y(t))
                            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                        }
                    }
                    let area = Path { p in
                        p.addPath(curve)
                        p.addLine(to: CGPoint(x: W, y: H)); p.addLine(to: CGPoint(x: 0, y: H)); p.closeSubpath()
                    }
                    ZStack(alignment: .topLeading) {
                        // the drinking window
                        Rectangle().fill(Palette.wine.opacity(0.08))
                            .frame(width: max(2, x(Double(l.end) + 0.5) - x(Double(l.start) - 0.5)), height: H)
                            .offset(x: x(Double(l.start) - 0.5))
                        Path { p in p.move(to: CGPoint(x: 0, y: H)); p.addLine(to: CGPoint(x: W, y: H)) }
                            .stroke(Palette.line, lineWidth: 1)
                        area.fill(LinearGradient(colors: [Palette.wine.opacity(0.26), Palette.wine.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        curve.stroke(Palette.wine, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        Circle().fill(Palette.wine).frame(width: 9, height: 9).position(x: x(l.peak), y: y(l.peak))
                        if (l.lo...l.hi).contains(now) {
                            Path { p in p.move(to: CGPoint(x: x(Double(now)), y: 0)); p.addLine(to: CGPoint(x: x(Double(now)), y: H)) }
                                .stroke(Palette.ink.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            Circle().fill(Palette.ink).frame(width: 6, height: 6).position(x: x(Double(now)), y: y(Double(now)))
                            Text("Today").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.ink)
                                .position(x: min(max(x(Double(now)), 18), W - 18), y: H + 11)
                        }
                        if abs(x(Double(now)) - 14) > 40 {
                            Text(String(l.lo)).font(.system(size: 10)).foregroundStyle(Palette.inkSoft).position(x: 14, y: H + 11)
                        }
                        if abs(x(Double(now)) - (W - 14)) > 40 {
                            Text(String(l.hi)).font(.system(size: 10)).foregroundStyle(Palette.inkSoft).position(x: W - 14, y: H + 11)
                        }
                        // press or drag on the chart: the year under your finger and how the wine is drinking then
                        if let t = touched {
                            let yr = Int((Double(l.lo) + Double(t / max(W, 1)) * span).rounded())
                            let cx = min(max(t, 50), W - 50)
                            Path { p in p.move(to: CGPoint(x: t, y: 0)); p.addLine(to: CGPoint(x: t, y: H)) }
                                .stroke(Palette.wine, lineWidth: 1.5)
                            VStack(spacing: 1) {
                                Text(String(yr)).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                Text(phase(yr, l)).font(.system(size: 10)).foregroundStyle(.white.opacity(0.9))
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.wine))
                            .position(x: cx, y: 14)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { touched = min(max($0.location.x, 0), W) }
                        .onEnded { _ in withAnimation(.easeOut(duration: 0.3)) { touched = nil } })
                }
                .frame(height: 92)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Drinking window \(l.start) to \(l.end), " + (Double(now) > l.peak + 1 ? "peaked around \(peakYear)" : "peak around \(peakYear)"))
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.wineSoft.opacity(0.6)))
        } else {
            HStack(spacing: 8) {
                Image(systemName: "calendar").font(.system(size: 13)).foregroundStyle(Palette.wine)
                Text(window).font(.system(size: 14)).foregroundStyle(Palette.ink)
            }
        }
    }
}

/// The left half of a scan or tasting on the Duo sideways: the label photo (blurred while tasting blind), or a quiet placeholder.
struct FlowPhotoPane: View {
    let image: UIImage?
    var blur: Bool
    var body: some View {
        ZStack {
            if let img = image {
                Color.clear.overlay { Image(uiImage: img).resizable().scaledToFill() }.clipped()
                    .blur(radius: blur ? 18 : 0)
                    .clipShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.wineSoft)
                VStack(spacing: 12) {
                    SplashMark().frame(width: 64, height: 64)
                    Text("Your label shows here").font(.system(size: 15)).foregroundStyle(Palette.inkSoft)
                }
            }
        }
        .padding(Metrics.margin)
        .animation(.easeInOut(duration: 0.3), value: blur)
    }
}


/// "Checking grapes and tasting notes…" under a bottle that is already on screen.
/// The label text and the photo named different wines: the one shown and the other, to choose with one tap.
struct WhichWineCard: View {
    let current: WineIdentity
    let other: WineIdentity
    let onPick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Which one is it?").font(.jero(size: 17, weight: .semibold)).foregroundStyle(Palette.ink)
            Text("The label could be read two ways. Tap the other wine if it's the right one.")
                .font(.jero(size: 14)).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            row(current, chosen: true)
            Button(action: onPick) { row(other, chosen: false) }.buttonStyle(.plain)
                .accessibilityHint("Shows this wine instead")
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
    }

    private func row(_ w: WineIdentity, chosen: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20)).foregroundStyle(chosen ? Palette.wine : Palette.inkSoft)
            VStack(alignment: .leading, spacing: 2) {
                if !w.producer.isEmpty {
                    Text(w.producer).font(.jero(size: 12, weight: .semibold)).foregroundStyle(Palette.wine).lineLimit(1)
                }
                Text([w.name, w.vintage].filter { !$0.isEmpty }.joined(separator: " "))
                    .font(.jero(size: 15, weight: .medium)).foregroundStyle(Palette.ink).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(chosen ? Palette.wine.opacity(0.5) : Palette.line, lineWidth: chosen ? 1.5 : 1))
        .contentShape(Rectangle())
    }
}

struct CheckingNote: View {
    var text = "Checking grapes and tasting notes…"
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13)).foregroundStyle(Palette.inkSoft)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}

/// One small control for a missing vintage, right above the drinking-window graph: tap it, scroll the wheel to the year, set it.
struct VintageChip: View {
    var onPick: (String) -> Void
    @State private var open = false
    @State private var year = Calendar.current.component(.year, from: Date()) - 5
    private var thisYear: Int { Calendar.current.component(.year, from: Date()) }

    var body: some View {
        HStack(spacing: 8) {
            Text("No year on the label").font(.jero(size: 13)).foregroundStyle(Palette.inkSoft)
            Spacer(minLength: 6)
            Button { Haptics.tap(); open = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 11, weight: .semibold))
                    Text("Add vintage").font(.jero(size: 13, weight: .semibold))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(Palette.wine)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Palette.wineSoft))
            }
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $open) {
            VStack(spacing: 6) {
                Text("Which vintage?").font(.jero(size: 16, weight: .semibold)).foregroundStyle(Palette.ink).padding(.top, 18)
                Text("It sets the price and when to drink it.").font(.jero(size: 13)).foregroundStyle(Palette.inkSoft)
                Picker("Vintage", selection: $year) {
                    ForEach(Array((1950...thisYear).reversed()), id: \.self) { y in Text(String(y)).tag(y) }
                }
                .pickerStyle(.wheel).frame(height: 130)
                Button { open = false; onPick(String(year)) } label: { Text("Set \(String(year))") }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, Metrics.margin)
                Button { open = false; onPick("NV") } label: {
                    Text("Non-vintage (NV)").font(.jero(size: 13, weight: .semibold)).foregroundStyle(Palette.wine)
                }
                .buttonStyle(.plain).padding(.bottom, 8)
            }
            .presentationDetents([.height(360)])
            .background(Palette.paper.ignoresSafeArea())
        }
    }
}
