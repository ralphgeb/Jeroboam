import SwiftUI

/// Wraps an atlas card. Free users: France is open, other countries need Jero Plus, and each atlas
/// section (grapes, wines, styles, great wines…) opens five cards for free. A locked card shows faded under
/// the Bordeaux lock and brings up the Jero Plus sheet.
struct PlusGate<Content: View>: View {
    var quota: String? = nil
    var id: String = ""
    var country: String? = nil
    var reason = "Open every card in the atlas with Jero Plus."
    /// Never free (the cellar, owner 3 Dec): free users and lapsed subscribers see it locked.
    var plusOnly = false
    @ViewBuilder let content: () -> Content
    @State private var granted: Bool? = nil

    private var countryLocked: Bool { country.map { !Plus.freeCountries.contains($0) } ?? false }

    var body: some View {
        let open = Plus.shared.active || (granted ?? false)
        Group {
            if open {
                content()
            } else {
                content()
                    .blur(radius: 6)
                    .saturation(0.6)
                    .opacity(0.55)
                    .allowsHitTesting(false)
                    .overlay {
                        PlusCallout(title: plusOnly ? "Your cellar is in Jero Plus" : countryLocked ? "\(country ?? "This country") is in Jero Plus" : "Your free cards are used",
                                    message: plusOnly ? "Subscribe to Jero Plus to open your bottles, see what your cellar is worth and when each wine is ready."
                                           : countryLocked ? "France is free. Every other country, map and appellation comes with Jero Plus."
                                                           : "You opened this month\u{2019}s \(AtlasQuota.limit(quota ?? "")) free cards here. Jero Plus opens them all.")
                            .onTapGesture { PaywallPresenter.shared.show(reason) }
                    }
            }
        }
        // the "3 of 5 free" pill stays top right on the card's own page too (owner, 3 Dec)
        .toolbar { if let q = quota { QuotaToolbar(section: q) } }
        .onAppear {
            guard granted == nil else { return }
            if plusOnly || countryLocked { granted = false }
            else if let q = quota { granted = AtlasQuota.use(q, id) }
            else { granted = true }
            if granted == false && !Plus.shared.active { PaywallPresenter.shared.show(reason) }
        }
    }
}

extension Region {
    /// The country this region belongs to, for the free-country rule.
    var gateCountry: String { country }
}

/// One free use of a section (an aroma slice, a color, a label, a wine card…): true when it may open; otherwise the Jero Plus
/// sheet comes up with `reason`.
@discardableResult func freeUse(_ section: String, _ id: String, reason: String = "Open everything in the atlas with Jero Plus.") -> Bool {
    if AtlasQuota.use(section, id) { return true }
    PaywallPresenter.shared.show(reason)
    return false
}

/// Plus-only data (owner, 3 Dec, like Halo): the cards still show under a soft, light blur, each with a Bordeaux lock in its
/// centre (just the glyph, no disc, no text); tapping anywhere opens Jero Plus. Every card (`cardStyle`, `GroupCard`, or
/// `.lockSpot()` on a hand-made card) inside a locked section reports its frame, and the lock is drawn over it unblurred.
struct PlusLocked: ViewModifier {
    var message: String? = nil
    var reason = "Unlock your cellar, its value and your charts with Jero Plus."
    func body(content: Content) -> some View {
        let locked = !Plus.shared.active
        content
            .environment(\.lockedSection, locked)
            .blur(radius: locked ? 3.2 : 0, opaque: false)
            .saturation(locked ? 0.85 : 1)
            .allowsHitTesting(!locked)
            .accessibilityHidden(locked)
            .overlay {
                if locked {
                    LinearGradient(colors: [Palette.paper.opacity(0.10), Palette.paper.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .overlayPreferenceValue(LockSpotKey.self) { spots in
                if locked {
                    GeometryReader { g in
                        if spots.isEmpty {
                            PlusLockMark().position(x: g.size.width / 2, y: g.size.height / 2)
                        } else {
                            ForEach(spots.indices, id: \.self) { i in
                                let r = g[spots[i]]
                                PlusLockMark().position(x: r.midX, y: r.midY)
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if locked {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { PaywallPresenter.shared.show(reason) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(message ?? "Locked. Part of Jero Plus")
                        .accessibilityAddTraits(.isButton)
                }
            }
    }
}

/// The lock on a locked card: the Bordeaux lock glyph alone, centred on the card.
struct PlusLockMark: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(Palette.bordeaux)
            .shadow(color: Palette.paper.opacity(0.9), radius: 6)
    }
}

struct LockSpotKey: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) { value += nextValue() }
}

private struct LockedSectionKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True inside a `.plusLocked()` section for a free user: cards report their frames so each gets a centred lock.
    var lockedSection: Bool {
        get { self[LockedSectionKey.self] }
        set { self[LockedSectionKey.self] = newValue }
    }
}

private struct LockSpot: ViewModifier {
    @Environment(\.lockedSection) private var locked
    func body(content: Content) -> some View {
        content.anchorPreference(key: LockSpotKey.self, value: .bounds) { locked ? [$0] : [] }
    }
}

extension View {
    /// A card that gets its own centred lock inside a locked section.
    func lockSpot() -> some View { modifier(LockSpot()) }

    /// Blurred under a lock for free users (and lapsed subscribers); tapping opens Jero Plus.
    func plusLocked(message: String? = nil, reason: String = "Unlock your cellar, its value and your charts with Jero Plus.") -> some View {
        modifier(PlusLocked(message: message, reason: reason))
    }
}
