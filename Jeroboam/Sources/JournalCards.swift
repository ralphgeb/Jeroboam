import SwiftUI

/// The top of a wine's page in the Journal: the things you want to know first, as four small tiles, then where it comes from.
struct WineGlance: View {
    let wine: WineIdentity
    var price: PriceInfo? = nil
    /// The score: your own points for a tasting, a rough guess for a bottle in the cellar.
    var points: Int? = nil
    var pointsAreGuess = false
    /// The price is being looked up (after a correction): the price tile shows a soft placeholder.
    var pricing = false
    /// The region map under the tiles (a bottle's page shows it lower, after the graph and the aromas).
    var showMap = true

    private var grapeLine: String { wine.grapes.first ?? "–" }

    var body: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                tile(icon: "star.fill", label: pointsAreGuess ? "Score (estimate)" : "Score",
                     value: points.map { "\($0)" } ?? "–", unit: points == nil ? "" : "pts",
                     note: points.map { RatingGuide.band($0).0 } ?? "Taste it to score it")
                tile(icon: "calendar", label: "Vintage", value: wine.vintage.isEmpty ? "NV" : wine.vintage, unit: "",
                     note: (wine.drinkWindow?.isEmpty == false) ? (wine.drinkWindow!.lowercased().hasPrefix("drink") ? wine.drinkWindow! : "Drink \(wine.drinkWindow!)") : "Drinking window unknown")
                tile(icon: "tag", label: priceLabel, value: pricing ? "…" : (price.map { $0.averageText } ?? "–"),
                     unit: price == nil || pricing ? "" : "/ 750 ml", note: pricing ? "Looking up the price…" : priceNote)
                tile(icon: "leaf", label: "Main grape", value: grapeLine, unit: "",
                     note: wine.grapes.count > 1 ? "+ \(wine.grapes.count - 1) more" : (wine.style.isEmpty ? "" : wine.style.capitalized), small: true)
            }
            if showMap { RegionMapCard(wine: wine) }
        }
    }

    private var priceLabel: String {
        guard let p = price else { return "Price" }
        return p.source == "You paid" ? "You paid" : ((p.source.hasPrefix("Cheapest") || p.source.hasPrefix("Shop price")) ? "Lowest found" : "Price (estimate)")
    }
    private var priceNote: String {
        guard let p = price else { return "Not found yet" }
        if p.source == "You paid" { return "Your own price" }
        return p.source.components(separatedBy: " · ").first ?? p.source
    }

    private func tile(icon: String, label: String, value: String, unit: String, note: String, small: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.wine)
                Text(label).font(.jero(size: 11, weight: .semibold)).foregroundStyle(Palette.inkSoft).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.jero(size: small ? 15 : 18, weight: .semibold).monospacedDigit()).foregroundStyle(Palette.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if !unit.isEmpty { Text(unit).font(.jero(size: 11.5)).foregroundStyle(Palette.inkSoft) }
            }
            Text(note).font(.jero(size: 10.5)).foregroundStyle(Palette.inkFaint).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
    }
}

/// Where the wine comes from, on the Atlas map, with a link to that place's page.
struct RegionMapCard: View {
    let wine: WineIdentity
    /// The Atlas place (or one of the extra maps) this wine comes from, if it is in the wine's own country.
    private var place: Region? {
        guard let r = ContentStore.shared.regionMatching(wine.region, country: wine.country), r.map != nil else { return nil }
        func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        let c = fold(wine.country).trimmingCharacters(in: .whitespaces), rc = fold(r.kind == "country" ? r.name : r.country)
        // "Galilee" found in another country's map is not this wine's place
        if !c.isEmpty, !rc.isEmpty, !(rc.contains(c) || c.contains(rc)) { return nil }
        return r
    }
    var body: some View {
        if let r = place, let m = r.map {
            DetailLink(value: r) {
                VStack(alignment: .leading, spacing: 0) {
                    WineMapView(mapID: m, highlight: Set(r.highlight ?? (r.kind == "country" ? [] : [r.id])), showCities: false, labelScale: 0.85, fill: true)
                        .frame(maxWidth: .infinity).aspectRatio(2, contentMode: .fit).clipped().allowsHitTesting(false)
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).font(.jero(size: 15, weight: .semibold)).foregroundStyle(Palette.ink)
                            Text(r.kind == "country" ? "Country" : r.country).font(.jero(size: 12.5)).foregroundStyle(Palette.inkSoft)
                        }
                        Spacer()
                        Text("Open in the Atlas").font(.jero(size: 12.5, weight: .semibold)).foregroundStyle(Palette.wine)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.wine)
                    }
                    .padding(12)
                }
                .background(Palette.card)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
            }
            .buttonStyle(PressableStyle())
        } else if !(wine.country + wine.region).trimmingCharacters(in: .whitespaces).isEmpty {
            PlaceCard(wine: wine)   // no map for this country yet: where it is from, in words (owner, 7 Dec)
        }
    }
}

/// Where a wine comes from when no map has it: the flag, the place and the country.
struct PlaceCard: View {
    let wine: WineIdentity
    var body: some View {
        let country = wine.country.trimmingCharacters(in: .whitespaces)
        let parts = wine.region.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(country) != .orderedSame }
        HStack(spacing: 14) {
            Text(Flag.emoji(for: country)).font(.system(size: 38))
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.wineSoft))
            VStack(alignment: .leading, spacing: 3) {
                Text("Where it's from").font(.jero(size: 12, weight: .semibold)).foregroundStyle(Palette.wine)
                Text(parts.first ?? (country.isEmpty ? "Unknown place" : country)).font(.jero(size: 17, weight: .semibold)).foregroundStyle(Palette.ink)
                    .lineLimit(2)
                let rest = (parts.dropFirst() + (parts.isEmpty ? [] : [country])).filter { !$0.isEmpty }
                if !rest.isEmpty {
                    Text(rest.joined(separator: " · ")).font(.jero(size: 13.5)).foregroundStyle(Palette.inkSoft).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}
