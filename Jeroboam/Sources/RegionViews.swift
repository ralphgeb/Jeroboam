import SwiftUI

struct RegionListView: View {
    @Environment(JournalStore.self) private var journal
    @State private var query: String
    @State private var explore: MapRef? = nil
    init(query: String = "") { _query = State(initialValue: query) }

    var body: some View {
        let lib = ContentStore.shared.library
        let countries = lib.regions.filter { $0.kind == "country" } + ContentStore.shared.extraRegions.filter { $0.kind == "country" && $0.atlas == true }
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ScreenHeader(eyebrow: "Atlas", title: "Regions & maps",
                             subtitle: "Pick a country to see its wine regions on the map.")
                SearchBar(text: $query, prompt: "Search regions, appellations, grapes")
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    VStack(alignment: .leading, spacing: 22) {
                        // Old World first (France, Italy, Spain, then the rest); then the New World (the US, Australia, New Zealand, then the rest)
                        let oldOrder = ["france", "italy", "spain", "portugal", "germany", "austria", "hungary", "greece", "england-wales", "switzerland",
                                        "georgia", "moldova", "romania", "bulgaria", "croatia", "slovenia", "cyprus", "turkey", "armenia", "lebanon"]
                        let newOrder = ["usa", "oregon", "great-lakes", "australia", "new-zealand", "chile", "argentina", "south-africa"]
                        let rank: (Region) -> Int = { c in
                            if let i = oldOrder.firstIndex(of: c.id) { return i }
                            if let i = newOrder.firstIndex(of: c.id) { return i }
                            return 100
                        }
                        let oldWorld = countries.filter { oldOrder.contains($0.id) }.sorted { rank($0) < rank($1) }
                        let newWorld = countries.filter { !oldOrder.contains($0.id) }.sorted { rank($0) < rank($1) }
                        ForEach([("Old World", oldWorld), ("New World", newWorld)], id: \.0) { title, list in
                            VStack(alignment: .leading, spacing: 10) {
                                SectionTitle(text: title, detail: "\(list.count)")
                                // the three great wine countries of each world as wide cards, the rest two by two
                                let heroes = Set(list.prefix(3).map(\.id))
                                ForEach(list.prefix(3)) { c in countryLink(c, hero: true) }
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                                    ForEach(list.filter { !heroes.contains($0.id) }) { c in countryLink(c, hero: false) }
                                }
                                .padding(.top, 2)
                            }
                        }
                        Text("Map sources: official EU wine appellation boundaries (Candiago et al. 2022, Scientific Data, CC BY 4.0); © OpenStreetMap contributors (ODbL); Natural Earth; UC Davis AVA project; geoBoundaries; Australian GIs via WineRegions (CC0).")
                            .font(.system(size: 11)).foregroundStyle(Palette.inkFaint).padding(.top, 10)
                    }
                } else {
                    AtlasSearchResults(query: query)
                }
            }
            .padding(.horizontal, Metrics.margin).padding(.bottom, 24)
        }
        .background(Palette.paper.ignoresSafeArea())
        .pageChrome()
        .railCover(item: $explore) { ref in MapExplorer(mapID: ref.id, highlight: ref.hl) }
        .detailPane(first: countries.first.map { AnyHashable($0) })
    }

    @ViewBuilder private func countryLink(_ c: Region, hero: Bool) -> some View {
        if Plus.shared.active || Plus.freeCountries.contains(c.country) {
            DetailLink(value: c) { countryCard(c, hero: hero) }.buttonStyle(PressableStyle())
        } else {
            // locked countries open the Jero Plus sheet straight away
            Button { PaywallPresenter.shared.show("France is free. \(c.name) and every other country come with Jero Plus.") } label: {
                countryCard(c, hero: hero).overlay(alignment: .topTrailing) { LockDot(size: 26).padding(10) }
            }
            .buttonStyle(PressableStyle())
        }
    }

    /// A country as a map card (owner, 2 Dec): the map fills the whole card, framed on its wine areas (the big three wide and
    /// taller), with the name over a soft dark gradient at the bottom instead of a white block.
    private func countryCard(_ c: Region, hero: Bool = false) -> some View {
        let h: CGFloat = hero ? 196 : 150
        return ZStack(alignment: .bottomLeading) {
            if let m = c.map {
                WineMapView(mapID: m, showLabels: false, showCities: false, fill: true, thumbnail: true, tightThumb: true, wineFrame: true)
                    .frame(height: h)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .allowsHitTesting(false)
            } else {
                Palette.cardAlt.frame(height: h)
            }
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.5)], startPoint: .init(x: 0.5, y: 0.45), endPoint: .bottom)
                .frame(height: h)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.name).font(.jero(size: hero ? 22 : 16, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text("\(c.sub?.count ?? 0) regions").font(.jero(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.85))
            }
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .padding(.horizontal, hero ? 16 : 12).padding(.bottom, hero ? 14 : 11)
        }
        .frame(height: h)
        .clipShape(RoundedRectangle(cornerRadius: hero ? 20 : 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: hero ? 20 : 16, style: .continuous).strokeBorder(Palette.line.opacity(0.5), lineWidth: 0.5))
        .zoomSource(ZoomID.region(c.id))
    }
}

struct RegionDetailView: View {
    #if DEBUG
    static var snapshotExplore = false
    #endif
    let region: Region
    @Environment(GameProgress.self) private var progress
    @State private var explore: MapRef? = nil
    @State private var openSub: Region? = nil

    var body: some View {
        let r = region
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                ScreenHeader(eyebrow: r.kind == "country" ? "Country" : r.country, title: r.name, subtitle: r.summary)

                if let m = r.map {
                    let hl = Set(r.highlight ?? (r.kind == "country" ? [] : [r.id]))
                    let pinIDs = (r.kind == "country" ? (r.sub ?? []) : [])
                        .filter { id in MapGeometry.get(m)?.areas.contains { $0.id == id } ?? false }
                    VStack(alignment: .leading, spacing: 8) {
                        WineMapView(mapID: m, highlight: hl, pins: pinIDs, fill: true) { id in
                            if let sub = ContentStore.shared.region(id), sub.id != r.id { openSub = sub } else { explore = MapRef(id: m, hl: [id]) }
                        }
                        .frame(height: 360)
                        .clipShape(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button { explore = MapRef(id: m, hl: hl) } label: {
                                Label("Full map", systemImage: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.onWine)
                                    .padding(.horizontal, 14).padding(.vertical, 10)
                                    .background(Capsule().fill(Palette.wine))
                                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                            }
                            .padding(12)
                        }
                        // a village or cru on a big nested map has too many neighbours for a numbered list: the full map has it
                        let deep = (MapGeometry.get(m)?.areas.filter { hl.contains($0.id) }.map(\.level).max() ?? 0) >= 1 && !(MapGeometry.get(m)?.insets.isEmpty ?? true)
                        if pinIDs.isEmpty && !deep { MapLegend(mapID: m) { id in explore = MapRef(id: m, hl: [id]) } }
                        if !deep { Text("Tap a number for its name, again to open").font(.jero(size: 12)).foregroundStyle(Palette.inkFaint) }
                    }
                }

                if let c = r.climate {
                    infoRow(icon: "thermometer.medium", title: "Climate", text: c)
                }
                if let s = ContentStore.shared.soil(r.id) {
                    infoRow(icon: "mountain.2", title: "Soil", text: s)
                }

                let grapes = ContentStore.shared.grapes(inRegion: r.id)
                if !grapes.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(text: "Key grapes")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(grapes) { g in
                                    NavigationLink(value: g) {
                                        VStack(spacing: 8) {
                                            GrapeBadge(grape: g, size: 52)
                                            Text(g.name).font(.jero(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                                                .lineLimit(2).multilineTextAlignment(.center)
                                        }
                                        .frame(width: 96)
                                        .padding(.vertical, 12)
                                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
                                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line.opacity(0.7), lineWidth: 0.5))
                                    }
                                    .buttonStyle(PressableStyle())
                                }
                            }
                        }
                    }
                }

                if let l = r.local, !l.isEmpty { infoRow(icon: "leaf", title: "Local grapes", text: l.joined(separator: ", ")) }
                if let h = r.history { textBlock("History", h) }
                if let s = r.styles { textBlock("Styles", s) }
                if let c = r.classification { textBlock("Classification", c) }
                if let l = ContentStore.shared.label(forRegion: r.id) {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(text: "How to read the label")
                        LabelDecoderCard(label: l)
                    }
                }

                if let facts = r.facts, !facts.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionTitle(text: "Worth knowing")
                        ForEach(facts, id: \.self) { f in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Circle().fill(Palette.wine).frame(width: 4.5, height: 4.5).offset(y: -3)
                                Text(rich(f)).font(.jero(size: 15)).foregroundStyle(Palette.ink.opacity(0.88)).lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                let subs = (r.sub ?? []).compactMap { ContentStore.shared.region($0) }
                if !subs.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionTitle(text: r.kind == "country" ? "Regions" : "Inside \(r.name)").padding(.bottom, 8)
                        let pinned = (r.kind == "country" ? (r.sub ?? []) : [])
                            .filter { id in r.map.flatMap { MapGeometry.get($0) }?.areas.contains { $0.id == id } ?? false }
                        ForEach(subs) { s in
                            NavigationLink(value: s) {
                                HStack(spacing: 12) {
                                    if let n = pinned.firstIndex(of: s.id), let m = r.map, let a = MapGeometry.get(m)?.areas.first(where: { $0.id == s.id }) {
                                        Text("\(n + 1)").font(.jero(size: 11, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                                            .frame(width: 22, height: 22)
                                            .background(Circle().fill(Palette.mapColor(a.color).mix(with: .black, 0.28)))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(s.name).font(.jero(size: 16, weight: .medium)).foregroundStyle(Palette.ink)
                                        Text(s.grapes.prefix(3).compactMap { ContentStore.shared.grape($0)?.name }.joined(separator: " · "))
                                            .font(.system(size: 13)).foregroundStyle(Palette.inkSoft).lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.inkFaint)
                                }
                                .padding(.vertical, 11)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Hairline()
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.margin).padding(.vertical, 16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .pageChrome()
        .railCover(item: $explore) { ref in MapExplorer(mapID: ref.id, highlight: ref.hl) }
        .navigationDestination(item: $openSub) { sub in RegionDetailView(region: sub) }
        .onAppear {
            progress.noteViewed(region: r.id)
            #if DEBUG
            if RegionDetailView.snapshotExplore, let m = r.map { explore = MapRef(id: m, hl: []) }
            if ["lbexplorer", "ptexplorer"].contains(DebugScreens.screen ?? ""), let m = r.map {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { explore = MapRef(id: m, hl: []) }
            }
            if DebugScreens.screen == "explorer", r.id == "bordeaux" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { explore = MapRef(id: "france", hl: ["pauillac"]) }
            }
            #endif
        }
    }

    private func infoRow(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(Palette.wine).frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.jero(size: 14, weight: .semibold)).foregroundStyle(Palette.ink)
                Text(rich(text)).font(.jero(size: 15)).foregroundStyle(Palette.inkSoft).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(padding: 16)
    }

    private func textBlock(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: title)
            Text(rich(text)).font(.jero(size: 16)).foregroundStyle(Palette.ink.opacity(0.88)).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
