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

/// Plus-only data (owner, 3 Dec, like Halo): the cards still show, blurred, under a lock; tapping anywhere opens Jero Plus.
/// `message` puts the full callout at the top (long sections); without it a small "Jero Plus" pill sits in the middle.
struct PlusLocked: ViewModifier {
    var message: String? = nil
    var reason = "Unlock your cellar, its value and your charts with Jero Plus."
    func body(content: Content) -> some View {
        let locked = !Plus.shared.active
        content
            .blur(radius: locked ? 5 : 0)
            .saturation(locked ? 0.7 : 1)
            .opacity(locked ? 0.8 : 1)
            .allowsHitTesting(!locked)
            .accessibilityHidden(locked)
            .overlay(alignment: message == nil ? .center : .top) {
                if locked {
                    Group {
                        if let message {
                            PlusCallout(title: "With Jero Plus", message: message).padding(.top, 24)
                        } else {
                            PlusLockPill()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: message == nil ? .infinity : nil)
                    .contentShape(Rectangle())
                    .onTapGesture { PaywallPresenter.shared.show(reason) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(message ?? "Locked. Part of Jero Plus")
                    .accessibilityAddTraits(.isButton)
                }
            }
            .overlay { if locked { Color.clear.contentShape(Rectangle()).onTapGesture { PaywallPresenter.shared.show(reason) } } }
    }
}

/// The small badge on a locked card: a lock and "Jero Plus" on a frosted pill.
struct PlusLockPill: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill").font(.system(size: 12, weight: .semibold))
            Text("Jero Plus").font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(Palette.bordeaux)
        .padding(.horizontal, 14).frame(height: 32)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Palette.line, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }
}

extension View {
    /// Blurred under a lock for free users (and lapsed subscribers); tapping opens Jero Plus.
    func plusLocked(message: String? = nil, reason: String = "Unlock your cellar, its value and your charts with Jero Plus.") -> some View {
        modifier(PlusLocked(message: message, reason: reason))
    }
}
