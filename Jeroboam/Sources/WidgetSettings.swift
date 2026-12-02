import Foundation
import WidgetKit

/// The home-screen widgets' look (Automatic, White or Dark), chosen in the app and shared with the widgets through the App Group.
enum WidgetSettings {
    static let group = "group.com.ralphgeb.jero"
    static var theme: Int {
        // dark until changed in Settings (owner, 2 Dec)
        get { (UserDefaults(suiteName: group)?.object(forKey: "widgetTheme") as? Int) ?? (UserDefaults.standard.object(forKey: "widgetTheme") as? Int) ?? 2 }
        set {
            UserDefaults(suiteName: group)?.set(newValue, forKey: "widgetTheme")
            UserDefaults.standard.set(newValue, forKey: "widgetTheme")
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
