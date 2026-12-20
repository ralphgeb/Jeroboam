import SwiftUI
import StoreKit

/// Asks for an App Store rating with Apple's own pop-up, only when someone is clearly enjoying the app:
/// after a good moment (a lesson or exam at 80%+, a saved tasting), once they have had a few of them,
/// at least 3 days after the first launch, never twice in the same version and at most every 4 months.
/// Apple shows the pop-up at most 3 times a year and may skip it; nothing here can force it.
enum ReviewPrompt {
    static let ask = Notification.Name("jero.askReview")
    private static let d = UserDefaults.standard

    /// Counts a good moment and, when the time is right, asks (after a short pause so the screen settles).
    static func goodMoment(_ weight: Int = 1) {
        let n = d.integer(forKey: "jero.review.moments") + weight
        d.set(n, forKey: "jero.review.moments")
        let first = d.object(forKey: "jero.review.firstLaunch") as? Date ?? Date()
        if d.object(forKey: "jero.review.firstLaunch") == nil { d.set(first, forKey: "jero.review.firstLaunch") }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let last = d.object(forKey: "jero.review.lastAsked") as? Date
        guard n >= 5,
              Date().timeIntervalSince(first) >= 3 * 86_400,
              d.string(forKey: "jero.review.version") != version,
              last.map({ Date().timeIntervalSince($0) >= 120 * 86_400 }) ?? true else { return }
        d.set(version, forKey: "jero.review.version")
        d.set(Date(), forKey: "jero.review.lastAsked")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { NotificationCenter.default.post(name: ask, object: nil) }
    }

    /// Remembers the first launch (called once at start-up).
    static func launched() {
        if d.object(forKey: "jero.review.firstLaunch") == nil { d.set(Date(), forKey: "jero.review.firstLaunch") }
    }
}

/// Shows Apple's rating pop-up when `ReviewPrompt` asks. Put once on the root view.
struct ReviewPromptHost: ViewModifier {
    @Environment(\.requestReview) private var requestReview
    func body(content: Content) -> some View {
        content
            .onAppear { ReviewPrompt.launched() }
            .onReceive(NotificationCenter.default.publisher(for: ReviewPrompt.ask)) { _ in requestReview() }
    }
}
