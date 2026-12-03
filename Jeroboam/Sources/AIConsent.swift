import SwiftUI

/// Permission to identify wines with outside services. Scanning sends the label's text (and sometimes a small copy of the photo)
/// through Jero's server to Anthropic (Claude), Google Cloud Vision and Brave Search. Apple asks apps to say so plainly and to
/// let people choose (App Review Guideline 5.1.2(i)): the scan screen says so in one line, and Settings > Identify wines with AI
/// turns it off (then nothing about a label leaves the phone). A label photo is not personal data, so it is on unless switched off.
enum AIConsent {
    static let key = "jero.aiConsent"
    static var granted: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static let explanation = "To identify a bottle, Jero sends the label\u{2019}s text, and sometimes a small copy of the photo, to Google (Gemini, and Google Lens through SerpApi for labels with no words), and sometimes to Anthropic (Claude) and Brave Search. Nothing that identifies you is sent."
}

/// One quiet line under the scan buttons: says what scanning shares and where to switch it off (Settings > Identify wines with AI).
struct AINote: View {
    var body: some View {
        (Text("Labels are identified with AI (Google Gemini, Anthropic); nothing that identifies you is sent. ")
            + Text("Privacy").foregroundColor(Palette.wine))
            .font(.jero(size: 12)).foregroundStyle(Palette.inkFaint)
            .fixedSize(horizontal: false, vertical: true)
            .onTapGesture { UIApplication.shared.open(PlusSheet.privacyURL) }
            .accessibilityAddTraits(.isLink)
    }
}
