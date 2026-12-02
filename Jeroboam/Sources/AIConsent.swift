import SwiftUI

/// Permission to identify wines with outside services. Scanning sends the label's text (and sometimes a small copy of the photo)
/// through Jero's server to Anthropic (Claude), Google Cloud Vision and Brave Search. Apple asks apps to say so plainly and to
/// get the person's agreement before any personal data reaches a third-party AI service (App Review Guideline 5.1.2(i)), so
/// nothing is sent until this is on. Settings > Identify wines with AI turns it off again.
enum AIConsent {
    static let key = "jero.aiConsent"
    static var granted: Bool { UserDefaults.standard.bool(forKey: key) }
    static let explanation = "To identify a bottle, Jero sends the label\u{2019}s text, and sometimes a small copy of the photo, to Anthropic (Claude), Google Cloud Vision and Brave Search. Nothing that identifies you is sent."
}

/// Shown once, above the camera button, until the person agrees.
struct AIConsentCard: View {
    var onAllow: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.wine)
                    .accessibilityHidden(true)
                Text("Identify wines with AI").font(.jero(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
            }
            Text(AIConsent.explanation).font(.jero(size: 13.5)).foregroundStyle(Palette.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                Button { Haptics.tap(); onAllow() } label: {
                    Text("Allow").font(.jero(size: 15, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 22).frame(height: 40)
                        .background(Capsule().fill(Palette.bordeaux))
                }
                .buttonStyle(.plain)
                Link("Privacy policy", destination: PlusSheet.privacyURL)
                    .font(.jero(size: 13.5, weight: .semibold)).foregroundStyle(Palette.wine)
            }
            Text("Without it you can still keep your cellar and tastings, but bottles won\u{2019}t be identified or priced.")
                .font(.jero(size: 12)).foregroundStyle(Palette.inkFaint).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).strokeBorder(Palette.wine.opacity(0.35), lineWidth: 1))
    }
}
