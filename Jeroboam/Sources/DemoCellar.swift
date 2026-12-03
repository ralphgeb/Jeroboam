import UIKit

/// Appetize demo builds only (appetize.yml, input demo_cellar): a cellar filled with real scanned wines and their shared label
/// photos, for screenshots (owner, 3 Dec). Loaded once, on first launch, when Info.plist JeroDemoCellar = 1 and the cellar is
/// empty. Never in TestFlight or App Store builds (the file and the flag only exist in that workflow's build).
enum DemoCellar {
    private struct Item: Decodable {
        struct Price: Decodable { let usd: Double; let source: String; let url: String? }
        let wine: WineIdentity
        let quantity: Int
        let daysAgo: Int?
        let price: Price?
        let paid: Double?
        let photo: String?
    }

    static var enabled: Bool { (Bundle.main.object(forInfoDictionaryKey: "JeroDemoCellar") as? String) == "1" }

    static func bottles() -> [CellarBottle] {
        guard enabled, let dir = Bundle.main.url(forResource: "DemoCellar", withExtension: nil),
              let data = try? Data(contentsOf: dir.appendingPathComponent("cellar.json")),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return items.map { it in
            var b = CellarBottle()
            b.wine = it.wine
            b.quantity = max(1, it.quantity)
            b.added = Date().addingTimeInterval(-Double(it.daysAgo ?? 0) * 86_400)
            if let p = it.price {
                b.price = PriceInfo(average: p.usd, low: p.usd, high: p.usd, currency: "USD", source: p.source, url: p.url)
            }
            if let paid = it.paid { b.paidUSD = paid }
            if let name = it.photo, let src = try? Data(contentsOf: dir.appendingPathComponent(name)) {
                let file = b.id.uuidString + ".jpg"
                try? src.write(to: JournalStore.photoDir.appendingPathComponent(file))
                b.photo = file
            }
            return b
        }
    }
}
