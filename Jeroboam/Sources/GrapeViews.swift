import SwiftUI

struct GrapeListView: View {
    @Environment(JournalStore.self) private var journal
    @State private var filter = 0      // 0 all, 1 black, 2 white
    @State private var query = ""
    @State private var open: String? = nil
    @State private var opened = 0

    var body: some View {
        let all = ContentStore.shared.library.grapes.sorted { $0.name < $1.name }
        let grapes = all.filter { g in
            (filter == 0 || (filter == 1 && g.berry == .black) || (filter == 2 && g.berry != .black))
            && Search.matches(query, g.name, (g.aka ?? []).joined(separator: " "))
        }
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScreenHeader(eyebrow: "Ampelography", title: "Grapes",
                             subtitle: "The variety is the single biggest influence on how a wine smells and tastes. Start with the classics, then explore.")
                SearchBar(text: $query, prompt: "Search grapes")
                Picker("Filter", selection: $filter) {
                    Text("All").tag(0)
                    Text("Black").tag(1)
                    Text("White").tag(2)
                }
                .pickerStyle(.segmented)

                // grapes and wine cards are one list (owner, 7 Dec): a slim card per grape, name left and bunch right;
                // tapping it opens the whole wine card in place
                let tried = Tried.of(journal.persist ? journal.entries : [])
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(grapes) { g in
                        GrapeRowCard(grape: g, open: open == g.id, tried: tried.grapes[g.id] != nil) {
                            if open == g.id { withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { open = nil }; return }
                            guard freeUse("grapes", g.id, reason: "Every grape and wine card comes with Jero Plus.") else { return }
                            Haptics.tap()
                            opened += 1
                            Usage.count("grape card")
                            if opened == 3 { PlusOffer.once(after: 1.2) }   // a few cards in: the Plus offer, once
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { open = g.id }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(g.id, anchor: .top) }
                            }
                        }
                        .id(g.id)
                    }
                }
            }
            .padding(.horizontal, Metrics.margin).padding(.vertical, 16)
        }
        }
        .background(Palette.paper.ignoresSafeArea())
        .pageChrome()
        .toolbar { QuotaToolbar(section: "grapes") }
        .detailPane(first: grapes.first.map { AnyHashable($0) })
    }
}

/// One grape in the Grapes list: name and style on the left, the bunch on the right; open, it is the whole wine card.
struct GrapeRowCard: View {
    let grape: Grape
    let open: Bool
    var tried = false
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Button(action: toggle) {
                Group {
                    if open {
                        WineCardView(grape: grape, details: true)
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: "chevron.up").font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Palette.inkFaint).padding(12)
                            }
                    } else {
                        row
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityHint(open ? "Closes the card" : "Opens the wine card")
            if open {
                DetailLink(value: grape) {
                    HStack(spacing: 6) {
                        Text("Everything about \(grape.name)").font(.jero(size: 14.5, weight: .semibold))
                        Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold))
                    }
                    .foregroundStyle(Palette.wine)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(Capsule().fill(Palette.wineSoft))
                }
                .buttonStyle(PressableStyle())
                .transition(.opacity)
            }
        }
    }

    private var row: some View {
        let tint = WineCardView.tint(for: grape)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(WineCardView.styleLine(for: grape).uppercased()).font(.jero(size: 10.5, weight: .semibold)).kerning(1)
                        .foregroundStyle(tint)
                    if grape.level == 1 {
                        Text("Classic").font(.system(size: 9.5, weight: .semibold)).kerning(0.5).textCase(.uppercase)
                            .foregroundStyle(Palette.wine).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Palette.wineSoft))
                    }
                }
                Text(grape.name).font(.jero(size: 22, weight: .bold)).foregroundStyle(Palette.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(grape.aromas.prefix(3).joined(separator: " · ")).font(.jero(size: 14)).foregroundStyle(Palette.inkSoft)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            GrapeBadge(grape: grape, size: 82)
                .overlay(alignment: .bottomTrailing) { if tried { TriedTick() } }
        }
        .padding(.leading, 20).padding(.trailing, 14).padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.line.opacity(0.8), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.04), radius: 10, y: 4)
    }
}

struct GrapeDetailView: View {
    let grape: Grape
    @Environment(GameProgress.self) private var progress
    @State private var mapFor: MapRef? = nil

    var body: some View {
        let g = grape
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                WineCardView(grape: g)
                Text(rich(g.summary)).font(.system(size: 16)).foregroundStyle(Palette.ink.opacity(0.9)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                if let aka = g.aka, !aka.isEmpty {
                    Text("Also known as \(aka.joined(separator: ", "))").font(.system(size: 13.5)).foregroundStyle(Palette.inkSoft)
                }

                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle(text: "Aromas & flavors")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), alignment: .center, spacing: 14) {
                        ForEach(g.aromas, id: \.self) { a in
                            VStack(spacing: 6) {
                                FlavorIcon(aroma: a, size: 32)
                                Text(a).font(.system(size: 11)).foregroundStyle(Palette.ink).multilineTextAlignment(.center)
                                    .lineLimit(2).minimumScaleFactor(0.85)
                            }
                        }
                    }
                }

                if g.cool != nil || g.warm != nil {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionTitle(text: "Climate changes the style")
                        HStack(alignment: .top, spacing: 12) {
                            if let c = g.cool { climate("Cool", "cloud.sun", Palette.slate, c) }
                            if let w = g.warm { climate("Warm", "sun.max", Palette.brass, w) }
                        }
                    }
                }

                let regions = ContentStore.shared.regions(forGrape: g)
                if !regions.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionTitle(text: "Where it grows").padding(.bottom, 8)
                        ForEach(regions) { r in
                            NavigationLink(value: r) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Palette.ink)
                                        Text(r.country).font(.system(size: 13)).foregroundStyle(Palette.inkSoft)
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

                if let s = g.styles { textBlock("Styles", s) }
                if let a = g.ageing { textBlock("Ageing", a) }

                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle(text: "At the table")
                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(g.food, id: \.self) { f in
                            HStack(spacing: 6) {
                                Image(systemName: "fork.knife").font(.system(size: 10)).foregroundStyle(Palette.inkSoft)
                                Text(f).font(.system(size: 14)).foregroundStyle(Palette.ink)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Capsule().strokeBorder(Palette.line, lineWidth: 1))
                        }
                    }
                }

                if let f = g.fact {
                    HStack(alignment: .top, spacing: 12) {
                        Rectangle().fill(Palette.wine).frame(width: 2)
                        VStack(alignment: .leading, spacing: 6) {
                            Eyebrow("Did you know", color: Palette.wine)
                            Text(rich(f)).font(.serif(17).italic()).foregroundStyle(Palette.ink.opacity(0.9)).lineSpacing(3)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                Text("Origin: \(g.origin)").font(.system(size: 13)).foregroundStyle(Palette.inkFaint)
            }
            .padding(.horizontal, Metrics.margin).padding(.vertical, 16)
        }
        .background(Palette.paper.ignoresSafeArea())
        .pageChrome()
        .onAppear { progress.noteViewed(grape: g.id) }
    }

    private func climate(_ title: String, _ icon: String, _ tint: Color, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.ink)
            }
            Text(rich(text)).font(.system(size: 13.5)).foregroundStyle(Palette.inkSoft).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.08)))
    }

    private func textBlock(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: title)
            Text(rich(text)).font(.system(size: 16)).foregroundStyle(Palette.ink.opacity(0.88)).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
