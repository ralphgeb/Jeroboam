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

/// Plus-only data (owner, 3 Dec, like Halo): the cards still show under a soft, light blur with a Bordeaux lock; tapping
/// anywhere opens Jero Plus. `message` adds one quiet line under the lock (long sections, where the lock sits near the top).
struct PlusLocked: ViewModifier {
    var message: String? = nil
    var reason = "Unlock your cellar, its value and your charts with Jero Plus."
    func body(content: Content) -> some View {
        let locked = !Plus.shared.active
        content
            .blur(radius: locked ? 3.2 : 0, opaque: false)
            .saturation(locked ? 0.85 : 1)
            .allowsHitTesting(!locked)
            .accessibilityHidden(locked)
            .overlay {
                if locked {
                    // a faint porcelain veil keeps the blurred cards calm instead of smudged
                    LinearGradient(colors: [Palette.paper.opacity(0.10), Palette.paper.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: message == nil ? .center : .top) {
                if locked {
                    // just the Bordeaux lock, no text (owner, 3 Dec); long sections keep it near their top
                    PlusLockMark().padding(.top, message == nil ? 0 : 36)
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

/// The lock on a locked card: a Bordeaux disc with a white lock, and an optional short line on a frosted pill.
struct PlusLockMark: View {
    var caption: String? = nil
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(Palette.bordeaux)
                Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1)
                Image(systemName: "lock.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: 42, height: 42)
            .shadow(color: Palette.bordeaux.opacity(0.28), radius: 10, y: 4)
            if let caption {
                Text(caption)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .frame(maxWidth: 280)
            }
        }
    }
}

extension View {
    /// Blurred under a lock for free users (and lapsed subscribers); tapping opens Jero Plus.
    func plusLocked(message: String? = nil, reason: String = "Unlock your cellar, its value and your charts with Jero Plus.") -> some View {
        modifier(PlusLocked(message: message, reason: reason))
    }
}
