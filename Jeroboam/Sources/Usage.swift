import Foundation
import UIKit

/// Anonymous app use for the owner's page (owner, 7 Dec): time in the app each day, time on each tab, and how often a few things
/// are done (lessons, scans, wine lists, maps, grape cards, the offer). Kept per day on the phone and sent when the app goes to the
/// background, with the random install number only (never linked to a person; no country, no location). Always on (owner, 7 Dec).
/// App Privacy: Product Interaction, not linked, no tracking.
final class Usage {
    static let shared = Usage()

    private struct Day: Codable {
        var seconds: Double = 0; var tabs: [String: Double] = [:]; var events: [String: Int] = [:]; var sessions = 0
        var exams: [Exam]? = nil            // mock exams taken that day (optional: older saved days load)
        var lessons: [String: Int]? = nil   // lesson id -> score in % (the best of the day)
        var cards: [String: [Int]]? = nil   // question id -> [asked, wrong] (first try only), to find the hardest questions
        var quits: [String: Int]? = nil     // "lesson id@question number" -> times left there
        var texts: [String: String]? = nil  // question id -> the question's own words (app content, so the page can name it)
        var visits: [[Int]]? = nil          // each time the app was opened: [minutes after midnight, seconds it stayed open]
    }
    struct Exam: Codable { var level: Int; var score: Int; var questions: Int; var time: String }
    /// The player's progress, read when the day is sent (set at launch).
    weak var progress: GameProgress? = nil
    private static let tabNames = ["learn", "practice", "atlas", "cellar"]
    private var activeSince: Date? = nil
    private var tab = 0
    private var tabSince = Date()

    private static func dayKey(_ d: Date = .now) -> String {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
    private func load(_ day: String) -> Day {
        (UserDefaults.standard.data(forKey: "jero.usage." + day)).flatMap { try? JSONDecoder().decode(Day.self, from: $0) } ?? Day()
    }
    private func store(_ d: Day, _ day: String) {
        if let data = try? JSONEncoder().encode(d) { UserDefaults.standard.set(data, forKey: "jero.usage." + day) }
    }
    private func change(_ f: (inout Day) -> Void) {
        let k = Self.dayKey()
        var d = load(k); f(&d); store(d, k)
    }

    /// Something done (a lesson, a scan, a map opened…).
    static func count(_ event: String) { shared.change { $0.events[event, default: 0] += 1 } }

    /// A feature used (counted per day; the owner's page shows how many phones ever used each one).
    static func use(_ feature: String) { count("use:" + feature) }
    /// A screen opened: counted once per visit to the app (safe to call from a view's body).
    private static var seenNow: Set<String> = []
    static func seen(_ feature: String) {
        guard !seenNow.contains(feature) else { return }
        seenNow.insert(feature)
        DispatchQueue.main.async { use(feature) }
    }

    /// A step of onboarding reached (where new people stop).
    static func onboarding(_ step: Int) { count("ob:\(step)") }

    /// A question answered for the first time in a session.
    static func answered(_ card: String, text: String?, correct: Bool) {
        shared.change { d in
            var c = d.cards ?? [:]
            guard c[card] != nil || c.count < 300 else { return }
            var v = c[card] ?? [0, 0]
            v[0] += 1; if !correct { v[1] += 1 }
            c[card] = v; d.cards = c
            if let t = text, !t.isEmpty { var x = d.texts ?? [:]; x[card] = String(t.prefix(90)); d.texts = x }
        }
    }
    /// A lesson, practice or exam left before the end: where (`what`) and at which question (1-based).
    static func quit(_ what: String, at question: Int, of total: Int) {
        shared.change { d in
            var q = d.quits ?? [:]
            let k = String(what.prefix(50)) + "@" + String(question) + "/" + String(total)
            q[k, default: 0] += 1; d.quits = q
            d.events["quit", default: 0] += 1
        }
    }

    /// The Plus offer: why it opened, and whether it was bought or closed (by the same reason).
    private static var lastOffer = "other"
    static func offerShown(_ reason: String?) {
        let r = (reason ?? "").lowercased()
        let cat: String
        if r.contains("exam") { cat = "exam" }
        else if r.contains("guidebook") { cat = "guidebook" }
        else if r.contains("level") { cat = "level" }
        else if r.contains("search") { cat = "search" }
        else if r.contains("blind") { cat = "blind tasting" }
        else if r.contains("wine list") { cat = "wine list" }
        else if r.contains("pairing") || r.contains("food") { cat = "food" }
        else if r.contains("country") || r.contains("france is free") { cat = "country" }
        else if r.contains("scan") { cat = "scans" }
        else if r.contains("cellar") || r.contains("journal") || r.contains("bottle") { cat = "cellar" }
        else if r.contains("atlas") || r.contains("card") || r.contains("aroma") || r.contains("colo") || r.contains("label") { cat = "atlas" }
        else if r.isEmpty || r.contains("every level, the whole atlas") { cat = "general" }
        else { cat = "other" }
        lastOffer = cat
        count("offer:" + cat)
    }
    static func offerBought() { count("bought:" + lastOffer) }
    static func offerClosed() { count("closed:" + lastOffer) }

    /// A mock exam finished (owner, 7 Dec: see how people do in tests).
    static func exam(level: Int, score: Double, questions: Int) {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm"
        let e = Exam(level: level, score: Int((score * 100).rounded()), questions: questions, time: f.string(from: .now))
        shared.change { $0.exams = ($0.exams ?? []) + [e]; $0.events["mock exam", default: 0] += 1 }
    }
    /// A lesson finished, with its score.
    static func lesson(_ id: String, score: Double) {
        let s = Int((score * 100).rounded())
        shared.change { d in
            var l = d.lessons ?? [:]
            l[id] = max(l[id] ?? 0, s)
            d.lessons = l
            d.events["lesson", default: 0] += 1
        }
    }

    /// Level, XP and lessons right now, for the owner's page.
    private func snapshot() -> [String: Any]? {
        guard let p = progress else { return nil }
        let d = p.data
        let levels: [[String: Any]] = ContentStore.shared.course.levels.map { lv in
            let ids = lv.courseUnits.flatMap { $0.lessons.map(\.id) }
            return ["level": lv.number, "done": ids.filter { d.lessons[$0] != nil }.count, "total": ids.count,
                    "open": p.isLevelUnlocked(lv.number)]
        }
        return ["xp": d.xp, "streak": d.streak, "bestStreak": d.bestStreak, "startLevel": d.startLevel,
                "lessons": d.lessons.count, "perfect": d.perfectLessons, "answered": d.answered, "correct": d.correct,
                "practice": d.practiceSessions, "badges": d.achievements.count, "xpToday": d.dailyXP[GameProgress.day()] ?? 0,
                "levels": levels,
                "settings": ["appearance": ["auto", "light", "dark"][min(max(d.appearance, 0), 2)],
                             "reminders": d.reminders, "facts": d.morningFacts ?? d.reminders, "goal": d.dailyGoal,
                             "textSize": Int((TypeScale.factor * 100).rounded()),
                             "ai": UserDefaults.standard.bool(forKey: "jero.aiConsent"),
                             "icloud": (UserDefaults.standard.object(forKey: "jero.icloudSync") as? Bool) ?? true,
                             "drinkAlerts": (UserDefaults.standard.object(forKey: "jero.drinkAlerts") as? Bool) ?? true,
                             "sharePhotos": (UserDefaults.standard.object(forKey: "jero.sharePhotos") as? Bool) ?? true,
                             "voiceOver": UIAccessibility.isVoiceOverRunning, "reduceMotion": UIAccessibility.isReduceMotionEnabled]]
    }

    func becameActive() {
        Self.seenNow = []
        activeSince = .now; tabSince = .now
        let c = Calendar.current.dateComponents([.hour, .minute], from: .now)
        change { d in
            d.sessions += 1
            var v = d.visits ?? []
            if v.count < 60 { v.append([(c.hour ?? 0) * 60 + (c.minute ?? 0), 0]) }
            d.visits = v
        }
    }
    func tabChanged(_ t: Int) {
        closeTab()
        tab = t
    }
    private func closeTab() {
        let s = Date().timeIntervalSince(tabSince)
        tabSince = .now
        guard activeSince != nil, s > 0, s < 6 * 3600 else { return }
        let name = Self.tabNames[min(max(tab, 0), 3)]
        change { $0.tabs[name, default: 0] += s }
    }
    func wentAway() {
        closeTab()
        if let a = activeSince {
            let s = Date().timeIntervalSince(a)
            if s > 0, s < 6 * 3600 {
                change { d in
                    d.seconds += s
                    if var v = d.visits, !v.isEmpty { v[v.count - 1][1] += Int(s); d.visits = v }
                }
            }
        }
        activeSince = nil
        send()
    }

    /// Today's totals (and any earlier day not sent yet), replacing what the server had for that day.
    private func send() {
        let d = UserDefaults.standard
        let today = Self.dayKey()
        var days = [today]
        if let last = d.string(forKey: "jero.usage.sentDay"), last != today { days.insert(last, at: 0) }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        for day in days {
            let u = load(day)
            guard u.seconds > 0 || !u.events.isEmpty else { continue }
            PriceCloud.sendUsage(["day": day, "seconds": Int(u.seconds), "sessions": u.sessions,
                                  "tabs": u.tabs.mapValues { Int($0) }, "events": u.events, "version": version,
                                  "plus": Plus.shared.active, "tf": Distribution.isTestFlight,
                                  "exams": (u.exams ?? []).map { ["level": $0.level, "score": $0.score, "questions": $0.questions, "time": $0.time] },
                                  "lessonScores": u.lessons ?? [:], "progress": snapshot() ?? [:],
                                  "cards": u.cards ?? [:], "quits": u.quits ?? [:], "texts": u.texts ?? [:],
                                  "visits": (u.visits ?? []).map { v -> [Any] in
                                      [String(format: "%02d:%02d", (v.first ?? 0) / 60, (v.first ?? 0) % 60), v.count > 1 ? v[1] : 0] }])
        }
        d.set(today, forKey: "jero.usage.sentDay")
        // a week is kept on the phone
        if let old = Calendar.current.date(byAdding: .day, value: -8, to: .now) { d.removeObject(forKey: "jero.usage." + Self.dayKey(old)) }
    }
}
