import Foundation
import UIKit
import Vision

/// What Claude returns about a photographed wine.
struct WineIdentity: Codable, Hashable {
    var found: Bool
    var name: String
    var producer: String
    var region: String
    var country: String
    var grapes: [String]
    var vintage: String
    var style: String
    var tastingNotes: [String]
    var palate: String
    var food: [String]
    var priceLow: Double
    var priceHigh: Double
    var currency: String
    var confidence: String
    var funFact: String
    var drinkWindow: String? = nil
    /// Typical blend, in percent, in the same order as `grapes` (nil when unknown).
    var grapePercent: [Int]? = nil
    /// From the wine database when it is certainly this bottle: the critics' average score and the page that quotes it.
    var dbScore: Int? = nil
    var dbScoreLink: String? = nil
    /// Every critic's score ("Wine Advocate 96", "Jancis Robinson 17/20") and, in the same order, the shop page that quotes it.
    var dbCritics: [String]? = nil
    var dbCriticLinks: [String]? = nil
    var fromDatabase: Bool? = nil
    /// True once the grapes, region and notes were checked on the web (or came from the wine database).
    var checked: Bool? = nil
    /// Claude's pick from the shortlist of Jero's wines sent with the label (1-based; 0 or nil = none of them).
    var listPick: Int? = nil
    /// A label printed in another script (Greek, Cyrillic, Georgian, Japanese…): the producer and wine as printed, and their English
    /// translation. `producer` and `name` stay in Latin letters (our list, prices and the cloud match on those).
    var labelName: String? = nil
    var labelEnglish: String? = nil

    enum CodingKeys: String, CodingKey {
        case found, name, producer, region, country, grapes, vintage, style, palate, food, currency, confidence
        case tastingNotes = "tasting_notes", priceLow = "price_low", priceHigh = "price_high", funFact = "fun_fact"
        case drinkWindow = "drink_window", grapePercent = "grape_percent", dbScore = "db_score", dbScoreLink = "db_score_link", fromDatabase = "from_database"
        case dbCritics = "db_critics", dbCriticLinks = "db_critic_links"
        case checked
        case listPick = "list_pick"
        case labelName = "label_name", labelEnglish = "label_english"
    }

    static let empty = WineIdentity(found: false, name: "", producer: "", region: "", country: "", grapes: [], vintage: "",
                                    style: "red", tastingNotes: [], palate: "", food: [], priceLow: 0, priceHigh: 0,
                                    currency: "USD", confidence: "low", funFact: "")
}

extension WineIdentity {
    /// Kept only when it really is in another script (a Latin copy of the name adds nothing).
    mutating func setLabelName(_ native: String, english: String) {
        let n = native.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Script.isNonLatin(n) else { labelName = nil; labelEnglish = nil; return }
        labelName = n
        let e = english.trimmingCharacters(in: .whitespacesAndNewlines)
        labelEnglish = e.isEmpty || Script.isNonLatin(e) ? nil : e
    }

    /// The wine's title as printed: the label's own script when it has one, else producer and name.
    var printedTitle: String? { labelName }
    /// The English line under a title in another script: the translation, else the Latin spelling.
    var englishTitle: String? {
        guard labelName != nil else { return nil }
        if let e = labelEnglish, !e.isEmpty { return e }
        let latin = [producer, name].filter { !$0.isEmpty }.joined(separator: " · ")
        return latin.isEmpty ? nil : latin
    }
}

/// Which alphabet a piece of text is written in.
enum Script {
    /// True when most of its letters are not Latin (Greek, Cyrillic, Georgian, Armenian, Hebrew, Arabic, CJK, Thai…).
    static func isNonLatin(_ s: String) -> Bool {
        var latin = 0, other = 0
        for u in s.unicodeScalars where u.properties.isAlphabetic {
            if u.value < 0x250 || (0x1E00...0x1EFF).contains(u.value) { latin += 1 } else { other += 1 }
        }
        return other >= 2 && other > latin
    }
    /// Label lines that are in another script (at least two letters of it).
    static func nonLatinLines(_ lines: [String]) -> [String] { lines.filter(isNonLatin) }

    /// Greek and Cyrillic capitals that look like Latin ones: a Latin label read as Cyrillic comes out in these.
    private static let lookalikes: [Character: Character] = [
        "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C", "Т": "T", "Х": "X", "У": "Y",
        "І": "I", "Ј": "J", "Ѕ": "S", "Α": "A", "Β": "B", "Ε": "E", "Ζ": "Z", "Η": "H", "Ι": "I", "Κ": "K", "Μ": "M", "Ν": "N",
        "Ο": "O", "Ρ": "P", "Τ": "T", "Υ": "Y", "Χ": "X"]
    /// The other-alphabet lines that are really in that alphabet: not a Latin line read again in look-alike letters
    /// ("ВОRDЕАUХ"), and with at least one letter Latin has no twin for.
    static func real(_ other: [String], latin: [String]) -> [String] {
        let latinText = latin.joined(separator: " ").uppercased().filter(\.isLetter)
        return other.filter { l in
            let up = l.uppercased().filter(\.isLetter)
            let mapped = String(up.map { lookalikes[$0] ?? $0 })
            let own = up.contains { c in lookalikes[c] == nil && c.unicodeScalars.allSatisfy { $0.value >= 0x370 } }
            return own && isNonLatin(l) && !(mapped.count >= 3 && latinText.contains(mapped))
        }
    }
}

struct RecognitionResult {
    var identity: WineIdentity
    var usedImage: Bool
    var inputTokens: Int
    var outputTokens: Int
    /// The web check of a new wine (search fee plus tokens).
    var extraUSD: Double = 0
    /// True when today's allowance was used up before this new wine could be checked online: its grapes and notes are left out.
    var limited = false
    /// What is still to do after the bottle is on screen (`WineRecognizer.finish`): checking a wine the databases do not fully
    /// know. nil when the result is final.
    var pending: Pending? = nil
    /// The other answer when the label text and the photo named different wines: the scan screen asks "Which one is it?".
    var alternative: WineIdentity? = nil
    /// enrich: named by our wine list from the label (grapes and all); only the fun fact, food, palate and drinking window are asked of Claude.
    /// refill: a wine remembered on the phone that is still missing facts (grapes, region, fun fact…): they are looked up again.
    /// read: Gemini read the label with Google Search and filled every field: only kept and shared (no further check).
    enum Pending { case vet(sig: String?), fresh(sig: String?), typed, enrich(sig: String?), refill(sig: String?), read(sig: String?) }
    /// Claude Haiku 5.5: $0.10 / MTok input, $0.50 / MTok output (prompts ≤100K tokens).
    var costUSD: Double { Double(inputTokens) * 0.10 / 1_000_000 + Double(outputTokens) * 0.50 / 1_000_000 + extraUSD }
}

/// Every phone gets a small daily allowance for wines the databases don't know yet (those need a web check, which costs money).
/// Wines already in the phone's or the shared database are free and never count.
enum DailyBudget {
    /// $0.25 a day per phone (owner, 7 Dec): once reached, no more scans that day; the quota resets at midnight.
    static var limitUSD: Double { 0.25 }
    /// The first 15 cents a day: Google Vision looks at every new photo from the start, side by side with everything else, so a
    /// new user's first 20–30 scans get the web's picture match as a cross-check. After that the cheaper order runs (Vision only
    /// for unclear labels), and web checks stop at `limitUSD`.
    static var visionFirst: Bool { !testLimit && spent < 0.15 }
    private static let testKey = "jero.testLimit"
    /// TestFlight switch (Settings) to see what happens when the limit is reached.
    static var testLimit: Bool {
        get { UserDefaults.standard.bool(forKey: testKey) }
        set { UserDefaults.standard.set(newValue, forKey: testKey) }
    }
    private static var key: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return "jero.spend." + f.string(from: Date())
    }
    static var spent: Double { UserDefaults.standard.double(forKey: key) }
    /// Scans made today on this phone (TestFlight cost line).
    static var scansToday: Int { UserDefaults.standard.integer(forKey: key.replacingOccurrences(of: "spend", with: "scans")) }
    static func countScan() {
        let k = key.replacingOccurrences(of: "spend", with: "scans")
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: k) + 1, forKey: k)
    }
    static func add(_ c: Double) { if c > 0 { UserDefaults.standard.set(spent + c, forKey: key) } }
    /// The allowance for checking new wines on the web is used up (the TestFlight switch pretends it is).
    static var reached: Bool { testLimit || spent >= limitUSD }
    /// A safety stop far above the allowance: recognising wines is cheap, but not unlimited.
    static var hardStop: Bool { reached }
}

enum RecognizerError: LocalizedError {
    case noKey, network(String), refused, badResponse, limit
    var errorDescription: String? {
        switch self {
        case .limit: return "You've reached your limit for the day. Your quota resets at midnight."
        case .noKey: return "Wine recognition isn't set up in this build."
        case .network(let m): return m
        case .refused: return "The wine couldn't be identified."
        case .badResponse: return "Unexpected response. Try again."
        }
    }
}

/// Two-step identification to keep cost low:
/// 1. On-device OCR (Apple Vision, free) → send only the label text to Claude Haiku 5.5.
/// 2. Only if the text is too thin or the answer has low confidence → send a small JPEG of the photo.
enum WineRecognizer {
    static let model = "claude-haiku-5-5"
    /// Claude Haiku 5.5 thinks by default (adaptive), and with a web search the thinking alone could use up the whole answer
    /// allowance, leaving no text: these short JSON answers need none. Allowed at effort "high" or lower; every call sends "low".
    static let noThinking: [String: Any] = ["type": "disabled"]
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    static var apiKey: String? {
        let k = (Bundle.main.object(forInfoDictionaryKey: "JeroAPIKey") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return k.isEmpty || k.hasPrefix("$(") ? nil : k
    }

    /// Claude is reached through Jero's own server (backend/cloudflare, route /claude), which holds the Anthropic key: the key is
    /// not in the app. A build without the server (old setup, local testing) can still call Anthropic with a key in the build.
    /// Set up in this build AND allowed by the person (AIConsent): nothing about a label leaves the phone before they agree.
    static var isAvailable: Bool { AIConsent.granted && (PriceCloud.claudeRequest() != nil || apiKey != nil) }

    static func claudeRequest(timeout: TimeInterval) -> URLRequest? {
        var req: URLRequest
        if let r = PriceCloud.claudeRequest() {
            req = r
        } else if let key = apiKey {
            req = URLRequest(url: endpoint)
            req.setValue(key, forHTTPHeaderField: "x-api-key")
        } else {
            return nil
        }
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        return req
    }

    // MARK: OCR

    /// The label's text, read twice: a first plain read, then a second one told which wine words to expect (the list words the first
    /// read's words are, or are a slip away from: "RESENE" is read again knowing "Reserve" and "Trivento" exist), closer in on the
    /// text and with language correction in the main wine languages. The second read's lines come first; a first-read line is kept
    /// only when the second missed it.
    static func readText(_ image: UIImage) async -> [String] {
        guard let cg = image.cgImage else { return [] }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        // other alphabets (Cyrillic, CJK, Arabic…, and Greek where iOS reads it) are read side by side; only their lines are kept
        let other = Task.detached(priority: .userInitiated) { otherScripts(cg, orientation) }
        let first = await Task.detached(priority: .userInitiated) { ocr(cg, orientation, hints: [], roi: nil) }.value
        guard !first.lines.isEmpty else { return Script.real(await other.value, latin: []) }
        let hints = await Task.detached(priority: .userInitiated) { PriceBook.shared.ocrHints(lines: first.lines) }.value
        let second = await Task.detached(priority: .userInitiated) { ocr(cg, orientation, hints: hints, roi: first.box) }.value
        let read = mergeReads(second.lines, first.lines)
        return read + Script.real(await other.value, latin: read)
    }

    /// The label's lines in a non-Latin alphabet, read with every such language this phone's text reader knows. Empty for a Latin label.
    private static func otherScripts(_ cg: CGImage, _ orientation: CGImagePropertyOrientation) -> [String] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        let latin = ["en", "fr", "it", "es", "de", "pt", "nl", "sv", "da", "no", "nb", "nn", "fi", "pl", "cs", "ro", "tr", "vi", "hr", "hu", "sk", "sl"]
        let langs = ((try? req.supportedRecognitionLanguages()) ?? []).filter { l in
            !latin.contains(String(l.prefix(2))) && !l.hasPrefix("yue")
        }
        guard !langs.isEmpty else { return [] }
        req.recognitionLanguages = langs
        req.usesLanguageCorrection = true
        req.automaticallyDetectsLanguage = true
        req.minimumTextHeight = 0.015
        let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
        do { try handler.perform([req]) } catch { return [] }
        return (req.results ?? []).sorted { $0.boundingBox.height > $1.boundingBox.height }
            .compactMap { $0.topCandidates(1).first?.string }.filter(Script.isNonLatin)
    }

    private static func ocr(_ cg: CGImage, _ orientation: CGImagePropertyOrientation, hints: [String], roi: CGRect?) -> (lines: [String], box: CGRect?) {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        if hints.isEmpty {
            req.usesLanguageCorrection = false
        } else {
            // the expected words only count with language correction on; wine labels are mostly in these languages
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["en-US", "fr-FR", "it-IT", "es-ES", "de-DE", "pt-BR"]
            req.customWords = hints
        }
        req.minimumTextHeight = roi == nil ? 0.015 : 0.01
        if let roi { req.regionOfInterest = roi }
        let handler = VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:])
        do { try handler.perform([req]) } catch { return ([], nil) }
        let obs = req.results ?? []
        // where the text is (the label), with a margin; nil when that is nearly the whole picture
        var box: CGRect? = nil
        for o in obs { box = box.map { $0.union(o.boundingBox) } ?? o.boundingBox }
        if let b = box {
            let m = b.insetBy(dx: -0.04, dy: -0.04).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            box = m.width * m.height > 0.8 || m.isNull ? nil : m
        }
        // biggest text first (names and appellations are usually large)
        let lines = obs.sorted { $0.boundingBox.height > $1.boundingBox.height }.compactMap { $0.topCandidates(1).first?.string }
        return (lines, box)
    }

    /// The second read's lines, then the first read's lines that it missed: a first-read line whose words the second read already has
    /// (the same, or a slip or two away: "RESENE" next to "RESERVE") is left out, so a misread does not come back.
    static func mergeReads(_ second: [String], _ first: [String]) -> [String] {
        guard !second.isEmpty else { return first }
        let seen = PriceBook.tokens(second.joined(separator: " "))
        let joined = second.joined(separator: " ").lowercased()
        var out = second
        for l in first {
            let ws = PriceBook.tokens(l).filter { $0.count >= 4 }
            if ws.isEmpty {
                if !joined.contains(l.lowercased().trimmingCharacters(in: .whitespaces)) { out.append(l) }
                continue
            }
            let covered = ws.filter { w in seen.contains(w) || seen.contains { LabelMatcher.distance(Array(w), Array($0), limit: 2) <= 2 } }
            if covered.count * 2 < ws.count { out.append(l) }
        }
        return out
    }

    static func usefulText(_ lines: [String]) -> String? {
        let joined = lines.prefix(40).joined(separator: "\n")
        let letters = joined.filter { $0.isLetter }.count
        return letters >= 12 ? joined : nil
    }

    // MARK: Identify

    /// A wine seen before comes straight from the phone's own database (WineDB): no network, no cost.
    /// The whole job in one go (the bottle, then its check); the scan screens use `identifyFast` + `finish` to show the bottle sooner.
    static func identify(image: UIImage) async throws -> RecognitionResult {
        let r = try await identifyFast(image: image)
        let f = await finish(r)
        var out = f; out.inputTokens = r.inputTokens; out.outputTokens = r.outputTokens; out.usedImage = r.usedImage
        return out
    }

    /// Who the bottle is, as fast as possible: the phone's database, else the shared online list and Claude side by side
    /// (the list gets a short head start, since a hit there is free). The online check of a new wine is left to `finish`.
    static func identifyFast(image: UIImage) async throws -> RecognitionResult {
        if DailyBudget.reached { throw RecognizerError.limit }   // the day's $0.25 is spent: no more scans until midnight
        lastPhoto = small(image)   // kept for the online producer search (see findProducerOnline)
        lastVision = nil; visionTask = nil; evidenceText = ""; startScan()
        let clock = ScanClock.shared
        var t = Date()
        let lines = await readText(image)   // read once: the same lines go to Claude below
        clock.add("Label", since: t)
        lastLines = lines
        t = Date()
        let sig = WineDB.signature(lines)
        // a wine remembered for this label is used, unless the label rules it out (an older, wrong answer: "La Croix de Marbuzet"
        // remembered as Château Marbuzet); a remembered wine still missing facts is filled in after it is shown
        if let sig, let hit = WineDB.shared.entry(forSignature: sig), !PriceBook.shared.contradicts(hit.identity, lines: lines) {
            clock.add("Found on phone", since: t)
            var r = RecognitionResult(identity: hit.identity, usedImage: false, inputTokens: 0, outputTokens: 0)
            if needsVet(hit.identity) { r.pending = .vet(sig: sig) }
            else if needsRefill(hit.identity) { r.pending = .refill(sig: sig) }
            return r
        }
        // a wine anyone has already scanned and checked (the online list, kept on the phone), found from the label's words:
        // free and instant, before our shop list, Vision or Claude (owner, 2 Dec)
        t = Date()
        // a label in another alphabet (Greek, Georgian, Japanese…): our Latin lists can't read it, so Gemini reads the photo
        let foreign = !Script.nonLatinLines(lines).isEmpty
        if foreign { clock.add("Label in another alphabet: Gemini reads it", since: t) }
        if !foreign, let w = await Task.detached(priority: .userInitiated, operation: { CloudWines.match(lines: lines) }).value {
            clock.add("Scanned before (online list)", since: t)
            // not sure it is this wine and not another of the house's range: Gemini reads the label (0.1 c); its answer wins if it
            // names another wine
            if useGemini, !sureOfName(w, lines: lines) || !plainOldWorld(w), isAvailable, !DailyBudget.reached {
                let tg = Date()
                let g = await geminiRead(image: image, lines: lines)
                if let g, g.identity.found, !g.identity.name.isEmpty, !sameWine(g.identity, w) {
                    clock.add("Gemini names another wine than the online list: Gemini's answer", since: tg)
                    return await settled(g, lines: lines, sig: sig)
                }
                clock.add(g == nil ? "Gemini: no answer" : "Gemini agrees with the online list", since: tg)
            }
            WineDB.shared.save(w, signature: sig)
            var r = RecognitionResult(identity: w, usedImage: false, inputTokens: 0, outputTokens: 0)
            if needsRefill(w) { r.pending = .refill(sig: sig) }
            return r
        }
        var visionBilled = false
        // Gemini reads new labels (owner, 2 Dec): Google Vision is no longer used
        let visionAllowed = !useGemini && lastPhoto != nil && DailyBudget.visionFirst && !DailyBudget.hardStop
        // our wine list may name it from the label alone: instant, free, and its grapes come with it (LabelMatcher)
        t = Date()
        if !foreign, var w = await Task.detached(priority: .userInitiated, operation: { PriceBook.shared.wine(fromLabel: lines) }).value {
            clock.add("Our wine list", since: t)
            var disagree = false
            // a strong match (the producer and the wine's whole name printed) needs no web check; a weaker one is checked by
            // Google Vision while the day's first 15 cents last (owner, 2 Dec: Vision was paid for on easy list matches)
            if visionAllowed, !strongListMatch(w, lines: lines), let jpeg = lastPhoto {
                visionTask = Task { await gatherVision(jpeg) }
            } else if visionAllowed {
                clock.add("Strong list match: no Google Vision", since: t)
            }
            if let vt = visionTask {
                t = Date()
                if let vd = await firstOfVision(vt, within: 4) {
                    visionBilled = true; lastVision = vd; evidenceText = vd.evidence
                    disagree = visionDisagrees(w, vd)
                    clock.add(disagree ? "Google Vision names another wine: Claude decides" : "Google Vision agrees", since: t)
                } else {
                    Task { if await vt.value != nil { DailyBudget.add(visionUSD) } }
                }
            }
            // a weak list match is read again by Gemini (0.1 c): if Gemini names another wine, Gemini's answer is used
            var geminiAgreed: WineIdentity? = nil
            if useGemini, !strongListMatch(w, lines: lines) || !plainOldWorld(w), isAvailable, !DailyBudget.reached {
                let tg = Date()
                let g = await geminiRead(image: image, lines: lines)
                if let g, g.identity.found, !g.identity.name.isEmpty, !sameWine(g.identity, w) {
                    clock.add("Gemini names another wine than our list: Gemini's answer", since: tg)
                    return await settled(g, lines: lines, sig: sig)
                }
                geminiAgreed = g?.identity
                clock.add(g == nil ? "Gemini: no answer" : "Gemini agrees with our list", since: tg)
                if let g = geminiAgreed {
                    if w.funFact.isEmpty { w.funFact = g.funFact }
                    if (w.drinkWindow ?? "").isEmpty { w.drinkWindow = g.drinkWindow }
                    if w.palate.isEmpty { w.palate = g.palate }
                    if w.region.isEmpty { w.region = g.region }
                    if w.country.isEmpty { w.country = g.country }
                }
            }
            w = fixCountry(w, lines: lines)
            if !disagree {
                var r = RecognitionResult(identity: w, usedImage: false, inputTokens: 0, outputTokens: 0)
                if visionBilled { DailyBudget.add(visionUSD); r.extraUSD += visionUSD; clock.addCost("Google Vision", visionUSD) }
                // named and its grapes known: only the fun fact, food and drinking window are left for Claude (after it is shown)
                if w.fromDatabase == true { WineDB.shared.save(w, signature: sig); r.pending = .enrich(sig: sig) } else { r.pending = .fresh(sig: sig) }
                return r
            }
        } else {
            clock.add("List (not found)", since: t)
            // not in our list: while the day's first 15 cents last, Google Vision starts now, side by side with the rest
            if visionAllowed, let jpeg = lastPhoto { visionTask = Task { await gatherVision(jpeg) } }
        }
        // someone else may have scanned this label already: their result is kept online, so this scan costs nothing
        let cloud = Task { () -> WineIdentity? in
            guard let sig, let w = await PriceCloud.wine(sig: sig) else { return nil }
            return PriceBook.shared.contradicts(w, lines: lines) ? nil : w   // someone's wrong answer for this label is not reused
        }
        t = Date()
        if let w = await firstOf(cloud, within: 0.8) {
            clock.add("Cloud list", since: t)
            return cloudResult(w, sig: sig)
        }
        if DailyBudget.hardStop {
            if let w = await cloud.value { return cloudResult(w, sig: sig) }
            throw RecognizerError.limit
        }
        // Gemini reads the label (photo + text + Google Search) in one call; Claude is only the fallback when Gemini gives no answer
        if useGemini {
            t = Date()
            let g = Task { await geminiRead(image: image, lines: lines) }
            let first = await withTaskGroup(of: Answer.self) { group -> Answer in
                group.addTask { if let w = await cloud.value { return .cloud(w) }; return .nothing }
                group.addTask { if let r = await g.value { return .claude(r) }; return .nothing }
                for await a in group { if case .nothing = a { continue }; group.cancelAll(); return a }
                return .nothing
            }
            switch first {
            case .cloud(let w):
                clock.add("Cloud list", since: t)
                g.cancel()
                return cloudResult(w, sig: sig)
            case .claude(let r):
                clock.add("Gemini", since: t)
                // a guess the label does not back (no text, or none of its producer/name words printed: Matalaz read as Tentenublo):
                // Google's picture search finds the pages that show this bottle, and Gemini reads them (owner, 3 Dec)
                if geminiDoubtful(r.identity, lines: lines), let better = await webMatch(image: image, lines: lines) {
                    return await settled(better, lines: lines, sig: sig)
                }
                return await settled(r, lines: lines, sig: sig)
            default:
                // no answer from the label (a drawing and no words, like Aufricht): Google's picture search, then Gemini again
                if let better = await webMatch(image: image, lines: lines) {
                    clock.add("Gemini + Google picture search", since: t)
                    return await settled(better, lines: lines, sig: sig)
                }
                clock.add("Gemini: no answer, Claude reads it", since: t)
            }
        }
        // Google Vision FIRST: the pages and pictures the web matches to this photo are read before Claude is asked, and Claude gets them
        // a clearly read label (many real words) does not need the web image search (0.35 c): Claude and Brave settle it
        let longWords = Set(Search.fold(lines.joined(separator: " ")).split(separator: " ").filter { $0.count >= 4 })
        let clearLabel = longWords.count >= 10
        if let vt = visionTask, !visionBilled {
            // started at the beginning (the day's first 15 cents)
            if let vd = await firstOfVision(vt, within: 7) {
                lastVision = vd; evidenceText = vd.evidence; visionBilled = true
            } else {
                Task { if await vt.value != nil { DailyBudget.add(visionUSD) } }
            }
        } else if visionTask != nil {
            // already read while checking the list's answer
        } else if clearLabel { ScanClock.shared.add("Google Vision skipped (label text is clear)", since: Date()) }
        else if let jpeg = lastPhoto, !DailyBudget.reached {
            let vt = Task { await gatherVision(jpeg) }
            visionTask = vt
            if let vd = await firstOfVision(vt, within: 7) {
                lastVision = vd; evidenceText = vd.evidence; visionBilled = true
            } else {
                Task { if await vt.value != nil { DailyBudget.add(visionUSD) } }   // late: still counted
            }
        }
        // the list is slow today: ask Claude now, and take whichever answers first
        t = Date()
        let claude = Task { try await identifyFresh(image: image, lines: lines) }
        let winner = await withTaskGroup(of: Answer.self) { group -> Answer in
            group.addTask { if let w = await cloud.value { return .cloud(w) }; return .nothing }
            group.addTask { do { return .claude(try await claude.value) } catch { return .failed(error) } }
            var last: Answer = .nothing
            for await a in group {
                switch a {
                case .cloud, .claude: group.cancelAll(); return a
                case .failed: last = a                           // Claude's error is what to report
                case .nothing: break
                }
            }
            return last
        }
        clock.add(winnerName(winner), since: t)
        switch winner {
        case .cloud(let w):
            claude.cancel()
            if visionBilled { DailyBudget.add(visionUSD) }
            return cloudResult(w, sig: sig)
        case .claude(var r):
            ScanClock.shared.addCost("Claude (reading the label)", r.costUSD)
            if visionBilled { r.extraUSD += visionUSD; ScanClock.shared.addCost("Google Vision", visionUSD) }
            DailyBudget.add(r.costUSD)
            r.identity = fixCountry(tidy(r.identity), lines: lines)
            // "1928" from "since 1928" (Stellenrust): a year before 1950 or after next year is not trusted; the label's latest year is
            let next = Calendar.current.component(.year, from: Date()) + 1
            if let y = Int(r.identity.vintage), y < 1950 || y > next || LabelMatcher.isFoundingYear(r.identity.vintage, lines: lines) {
                r.identity.vintage = LabelMatcher.vintage(lines)
            }
            // the year printed on its own line beats a year Claude took from a date ("prélevé le 25 avril 2023" on an Ausone 2022)
            if let s = LabelMatcher.standaloneYear(lines), r.identity.vintage != s,
               !LabelMatcher.years(lines).vintages.contains(Int(r.identity.vintage) ?? 0) { r.identity.vintage = s }
            r.identity = await Task.detached(priority: .userInitiated) { [id = r.identity] in PriceBook.shared.overlay(withLabelTier(id, lines: lines)) }.value
            if var alt = r.alternative {
                alt = tidy(alt)
                if let y = Int(alt.vintage), y < 1950 || y > next || LabelMatcher.isFoundingYear(alt.vintage, lines: lines) {
                    alt.vintage = LabelMatcher.vintage(lines)
                }
                alt = await Task.detached(priority: .userInitiated) { [a = alt] in PriceBook.shared.overlay(withLabelTier(a, lines: lines)) }.value
                r.alternative = sameWine(alt, r.identity) ? nil : alt
            }
            r.pending = .fresh(sig: sig)
            return r
        case .failed(let e): throw e
        case .nothing: throw RecognizerError.badResponse
        }
    }

    private enum Answer { case cloud(WineIdentity), claude(RecognitionResult), failed(Error), nothing }

    private static func winnerName(_ a: Answer) -> String {
        switch a {
        case .cloud: return "Cloud list"
        case .claude(let r): return r.usedImage ? "Claude (text + photo)" : "Claude"
        case .failed, .nothing: return "No answer"
        }
    }

    private static func cloudResult(_ w: WineIdentity, sig: String?) -> RecognitionResult {
        WineDB.shared.save(w, signature: sig)
        var r = RecognitionResult(identity: w, usedImage: false, inputTokens: 0, outputTokens: 0)
        if needsVet(w) { r.pending = .vet(sig: sig) }
        return r
    }

    /// The task's answer if it comes within `seconds`, else nil (the task keeps running).
    private static func firstOf(_ task: Task<WineIdentity?, Never>, within seconds: Double) async -> WineIdentity? {
        await withTaskGroup(of: WineIdentity??.self) { group in
            group.addTask { .some(await task.value) }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return .none }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? nil
        }
    }

    private static func needsVet(_ w: WineIdentity) -> Bool { w.found && !w.name.isEmpty && w.fromDatabase != true && w.checked != true }

    /// A remembered wine missing its grapes, region, fun fact or drinking window (saved by an older build, or the check found
    /// nothing): scanning it again fills what is missing. The grapes are looked for online once per wine per phone (it can cost a
    /// paid search); the rest is one small Claude call.
    private static func needsRefill(_ w: WineIdentity) -> Bool {
        guard w.found, !w.name.isEmpty else { return false }
        return w.funFact.isEmpty || w.region.isEmpty || (w.drinkWindow ?? "").isEmpty
            || (w.grapes.isEmpty && !refilled.contains(WineDB.key(w)))
    }
    private static var refilled: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "jero.refilledWines") ?? []) }
        set { UserDefaults.standard.set(Array(newValue.suffix(500)), forKey: "jero.refilledWines") }
    }

    /// The rest of the job, while the bottle is already on screen: for a wine the databases do not fully know, look it up by
    /// name (free) or check it online. Returns the final result; its tokens are 0 and `extraUSD` is what the check cost.
    static func finish(_ r0: RecognitionResult) async -> RecognitionResult {
        guard let p = r0.pending else { return r0 }
        var r = RecognitionResult(identity: r0.identity, usedImage: r0.usedImage, inputTokens: 0, outputTokens: 0)
        switch p {
        case .vet(let sig):
            let v = await vetted(r0.identity, sig: sig)
            r.identity = v.identity; r.extraUSD = v.extraUSD; r.limited = v.limited
        case .fresh(let sig):
            // a wine already checked (here or on another phone) under its name: the web check is not paid for twice, even
            // when this photo's label words differ from the last one's
            let t = Date()
            if var k = checkedThisScan[compact(r0.identity.name)] {
                // already checked moments ago in this scan: only the vintage may have changed
                if !r0.identity.vintage.isEmpty { k.vintage = r0.identity.vintage }
                ScanClock.shared.add("Already checked in this scan", since: t)
                r.identity = k; return r
            }
            if let k = await known(r0.identity, sig: sig) {
                ScanClock.shared.add("Known wine", since: t)
                r.identity = k; PriceCloud.shareWine(k, sig: sig); return r
            }
            ScanClock.shared.add("Name lookup", since: t)
            // found in our list without its grapes (Claude never saw it): the fun fact, food, palate, drinking window and a missing
            // region are asked for at the same time as the online check, so the page fills in completely
            async let facts: (WineIdentity, Double)? = r0.identity.funFact.isEmpty ? enrich(r0.identity) : nil
            // 1. Google Vision first (cheap): the web's matches for the label photo name the wine and often state its grapes
            var w = r0.identity
            var cost = 0.0
            var limited = false
            var visionGrapes = false
            if let (vw, vc, ok) = await visionCheck(w) { w = vw; cost += vc; visionGrapes = ok }
            // 2. the paid web check only when Vision did not settle the grapes
            if !visionGrapes {
                let (vw, vc, lim) = await verifyOnline(w)
                w = vw; cost += vc; limited = lim
            }
            // no producer on the label ("Barolo 2013"): search the web with the label's picture before settling for a generic wine
            let tp = Date()
            if let (f, c) = await findProducerOnline(w) { w = f; cost += c; ScanClock.shared.add("Producer search", since: tp) }
            if let (e, c) = await facts {
                cost += c
                if w.funFact.isEmpty { w.funFact = e.funFact }
                if w.food.isEmpty { w.food = e.food }
                if w.palate.isEmpty { w.palate = e.palate }
                if (w.drinkWindow ?? "").isEmpty { w.drinkWindow = e.drinkWindow }
                if w.region.isEmpty { w.region = e.region }
                if w.country.isEmpty { w.country = e.country }
            }
            // the fun fact was written before the grapes were checked: if it names a grape the wine does not have, write it again
            if !w.grapes.isEmpty, !w.funFact.isEmpty {
                let fact = Search.fold(w.funFact)
                let own = Set(w.grapes.map { Search.fold($0) })
                let clash = ContentStore.shared.library.grapes.contains { g in
                    let n = Search.fold(g.name)
                    return n.count >= 5 && !own.contains(n) && fact.contains(n)
                        && !own.contains { $0.contains(n) || n.contains($0) }
                }
                if clash {
                    var u = w; u.funFact = ""
                    let (e, c) = await enrich(u, force: true)
                    cost += c
                    w.funFact = e.funFact
                }
            }
            r.identity = w; r.extraUSD = cost; r.limited = limited
            if !limited { checkedThisScan[compact(w.name)] = w }
            WineDB.shared.save(r.identity, signature: sig)
            if !limited { PriceCloud.shareWine(r.identity, sig: sig) }   // an unchecked wine is not shared
        case .typed:
            if let k = await known(r0.identity, sig: nil) { r.identity = k; return r }
            let (w, cost, limited) = await verifyOnline(r0.identity)
            r.identity = w; r.extraUSD = cost; r.limited = limited
            WineDB.shared.save(r.identity)
        case .refill(let sig):
            let w0 = r0.identity
            let key = WineDB.key(w0)
            async let facts: (WineIdentity, Double)? = (w0.funFact.isEmpty || w0.region.isEmpty || (w0.drinkWindow ?? "").isEmpty)
                ? enrich(w0, force: true) : nil
            var w = w0, cost = 0.0, limited = false
            if w0.grapes.isEmpty && !refilled.contains(key) {
                var u = w0; u.fromDatabase = nil; u.checked = nil
                let (v, c, l) = await verifyOnline(u)
                if !v.grapes.isEmpty { w.grapes = v.grapes; w.grapePercent = v.grapePercent }
                if w.tastingNotes.isEmpty { w.tastingNotes = v.tastingNotes }
                if w.region.isEmpty { w.region = v.region }
                if w.country.isEmpty { w.country = v.country }
                w.checked = true
                cost += c; limited = l
                if !l { refilled.insert(key) }
            }
            if let (e, c) = await facts {
                cost += c
                if !e.funFact.isEmpty { w.funFact = e.funFact }
                if w.food.isEmpty { w.food = e.food }
                if w.palate.isEmpty { w.palate = e.palate }
                if (w.drinkWindow ?? "").isEmpty { w.drinkWindow = e.drinkWindow }
                if w.region.isEmpty { w.region = e.region }
                if w.country.isEmpty { w.country = e.country }
            }
            r.identity = w; r.extraUSD = cost; r.limited = limited
            WineDB.shared.save(w, signature: sig)
            if cost > 0 { PriceCloud.shareWine(w, sig: sig) }
        case .read(let sig):
            // Gemini read it with Google Search: a wine already checked (this scan, the phone, the online list) keeps its checked
            // details; otherwise Gemini's answer is kept and shared
            let t = Date()
            if var k = checkedThisScan[compact(r0.identity.name)] {
                if !r0.identity.vintage.isEmpty { k.vintage = r0.identity.vintage }
                r.identity = k; return r
            }
            if let k = await known(r0.identity, sig: sig) {
                ScanClock.shared.add("Known wine", since: t)
                r.identity = k; PriceCloud.shareWine(k, sig: sig); return r
            }
            var w = r0.identity
            w.checked = true
            if w.funFact.isEmpty, !DailyBudget.hardStop { let e = await enrich(w); w = e.0; r.extraUSD += e.1 }   // a Palestinian wine's new fact
            r.identity = w
            checkedThisScan[compact(w.name)] = w
            WineDB.shared.save(w, signature: sig)
            PriceCloud.shareWine(w, sig: sig)
        case .enrich(let sig):
            let (w, cost) = await enrich(r0.identity)
            r.identity = w; r.extraUSD = cost
            WineDB.shared.save(w, signature: sig)
            if cost > 0 { PriceCloud.shareWine(w, sig: sig) }   // the next person gets the fun fact too
        }
        return r
    }

    /// What can be shown while the check runs: grapes and notes not yet confirmed stay hidden (a guess is never shown as a fact).
    static func provisional(_ r: RecognitionResult) -> WineIdentity {
        guard r.pending != nil, r.identity.checked != true, r.identity.fromDatabase != true else { return r.identity }
        return hideUnchecked(r.identity)
    }

    /// A wine we already hold: when nothing has checked its grapes yet, check them now (if today's allowance lasts).
    /// Without a check the grapes and notes stay hidden: a guess is never shown as a fact.
    private static func vetted(_ w: WineIdentity, sig: String?) async -> RecognitionResult {
        var r = RecognitionResult(identity: w, usedImage: false, inputTokens: 0, outputTokens: 0)
        guard w.found, !w.name.isEmpty, w.fromDatabase != true, w.checked != true else { return r }
        if !isAvailable { r.identity = hideUnchecked(w); return r }
        let (v, cost, limited) = await verifyOnline(w)
        r.identity = v; r.extraUSD = cost; r.limited = limited
        if !limited { WineDB.shared.save(v, signature: sig); PriceCloud.shareWine(v, sig: sig) }
        return r
    }

    private static func hideUnchecked(_ w: WineIdentity) -> WineIdentity {
        var w = w
        w.grapes = []; w.grapePercent = nil; w.tastingNotes = []
        return w
    }

    /// Checks a wine the database doesn't know. First the cheap way: read the shop page we already know and a few
    /// search-result pages ourselves (free), and let Claude read only that text (a fraction of a cent, no tools).
    /// Only when those pages don't settle the grapes is one paid web search used. Whatever stays unconfirmed is Claude's guess.
    static func verifyOnline(_ w: WineIdentity, paid: Bool = true) async -> (WineIdentity, Double, Bool) {
        guard w.found, !w.name.isEmpty, w.fromDatabase != true else { return (w, 0, false) }
        // grapes that are certain without looking anything up: the appellation's law, or the grape printed on the label
        if let c = certainGrapes(w) {
            ScanClock.shared.add("Grapes by rule", since: Date())
            var v = w
            v.grapes = c.grapes; v.grapePercent = c.percent; v.checked = true
            return (v, 0, false)
        }
        // the same wine in another year, already checked here or online: grapes hardly change between vintages
        let ts = Date()
        var sibling = WineDB.shared.checkedSibling(of: w)
        if sibling == nil { sibling = await PriceCloud.checkedSibling(of: w) }
        if let sib = sibling {
            ScanClock.shared.add("Grapes from another vintage (\(sib.vintage.isEmpty ? "n/a" : sib.vintage))", since: ts)
            var v = w
            v.grapes = sib.grapes; v.grapePercent = sib.grapePercent; v.checked = true
            if v.style.isEmpty { v.style = sib.style }
            return (v, 0, false)
        }
        guard isAvailable else { return (w, 0, false) }
        let wine = [w.producer, w.name, w.vintage].filter { !$0.isEmpty }.joined(separator: " ")
        let place = w.region.isEmpty ? "" : " (" + w.region + ")"
        let format = """
        Reply with only one JSON object and nothing else:
        {"confirmed": true or false, "region": "", "country": "", "grapes": ["..."], "grape_percent": [100], "style": "red|white|rose|sparkling|fortified|sweet|orange", "tasting_notes": ["..."], "palate": "one sentence"}
        Set confirmed to false and grapes to [] if it does not clearly state the grapes of this wine. Use "" or [] for anything not stated.
        """
        var total = 0.0
        var v = w
        // 0. a text search (Brave, through our server; shared and kept per query, so the next phone's search of this wine is free):
        // Claude reads the titles and descriptions it returns
        let tb = Date()
        if !DailyBudget.reached {
            let query = [wine, w.region, "grapes blend"].filter { !$0.isEmpty }.joined(separator: " ")
            if let (text, billed, n) = await PriceCloud.webSearch(query) {
                if billed { total += braveUSD; DailyBudget.add(braveUSD); ScanClock.shared.addCost("Brave search", braveUSD) }
                ScanClock.shared.add("Brave search: \(n) results" + (billed ? "" : " (shared, free)"), since: tb)
                let tr = Date()
                let prompt = "Wine: \(wine)\(place).\nBelow are web search results (titles, addresses and descriptions). Report only what they say about this exact wine; never fill gaps from memory.\n\n\(text)\n\n" + format
                if let (obj, cost) = await askJSON(prompt: prompt, tools: nil, maxTokens: 1200) {
                    total += cost
                    ScanClock.shared.add("Brave reading", since: tr)
                    if apply(obj, to: &v) { v.checked = true; return (v, total, false) }
                }
            } else {
                ScanClock.shared.add("Brave search: no answer (not set up, limit or no results)", since: tb)
            }
        }
        // 1. free pages, read by Claude without tools
        let shopURL = await Task.detached(priority: .userInitiated) { PriceBook.shared.price(for: w)?.url }.value ?? WineDB.shared.entry(for: w)?.price?.url
        let clock = ScanClock.shared
        var t = Date()
        var pages = await WebFacts.pages(for: wine + " " + w.region, shopURL: shopURL)
        var report = WebFacts.lastPagesReport
        // the pages Brave found are read here too (free): their text states the grapes more often than the snippets did
        let braveURLs = PriceCloud.lastSearchURLs.prefix(4).compactMap { URL(string: $0) }
        if !braveURLs.isEmpty {
            let (bText, bReport) = await WebFacts.read(Array(braveURLs))
            if !bText.isEmpty { pages += (pages.isEmpty ? "" : "\n\n") + bText }
            report += "; Brave pages: " + bReport
        }
        clock.add(pages.isEmpty ? "Free pages (none: \(report))" : "Free pages (\(report))", since: t)
        if !pages.isEmpty {
            t = Date()
            defer { clock.add("Reading pages", since: t) }
            let prompt = "Wine: \(wine)\(place).\nBelow is text from web pages. Report only what these pages say about this exact wine; never fill gaps from memory.\n\n\(pages)\n\n" + format
            if let (obj, cost) = await askJSON(prompt: prompt, tools: nil, maxTokens: 1500) {
                total += cost
                if apply(obj, to: &v) { v.checked = true; return (v, total, false) }
            }
        }
        // a scan never pays for the web search by itself: the grapes stay hidden and the page offers "Check grapes online"
        if !paid { return (hideUnchecked(w), total, false) }
        // 2. one paid search, only if today's allowance allows it
        // the paid search is what the daily allowance protects: without it nothing about this wine has been checked, so its grapes and notes stay hidden
        if DailyBudget.reached { return (hideUnchecked(w), total, true) }
        // one paid search per scan at most
        if paidThisScan >= 1 { return (w, total, false) }
        paidThisScan += 1
        let prompt = "Use web search to check this wine: \(wine)\(place). Use the producer's own page, a wine shop page or a critic's page for this exact wine. Report only what those pages say; never fill gaps from memory.\n" + format
        let tools: [[String: Any]] = [["type": "web_search_20250305", "name": "web_search", "max_uses": 1]]
        t = Date()
        defer { clock.add("Paid search", since: t) }
        guard let (obj, cost) = await askJSON(prompt: prompt, tools: tools, maxTokens: 2000) else {
            // no connection: not marked as checked, so it is tried again next time
            return (w, total, false)
        }
        total += cost
        v.checked = true
        _ = apply(obj, to: &v)
        return (v, total, false)
    }

    /// Grapes that need no lookup: the one the appellation requires by law (content/grape_rules.yaml: Barolo is Nebbiolo,
    /// Sancerre blanc Sauvignon Blanc…), else the grapes printed on the label itself ("Marlborough Sauvignon Blanc").
    /// `percent` is [100] only when the law allows a single grape.
    static func certainGrapes(_ w: WineIdentity) -> (grapes: [String], percent: [Int]?)? {
        func fold(_ s: String) -> String {
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
                .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
        }
        func has(_ word: String, in text: String) -> Bool {
            text.range(of: "(?<![a-z])" + NSRegularExpression.escapedPattern(for: fold(word)) + "(?![a-z])", options: .regularExpression) != nil
        }
        let text = fold(w.region + " " + w.name)
        let style = w.style.lowercased()
        let color = style.contains("red") ? "red" : (style.contains("white") ? "white" : "")
        for r in ContentStore.shared.library.grapeRules ?? [] {
            if let c = r.color, c != color { continue }
            if (r.not ?? []).contains(where: { has($0, in: text) }) { continue }
            if r.match.contains(where: { has($0, in: text) }) { return ([r.grape], r.full ? [100] : nil) }
        }
        // a varietal label: the grape's own name (or another name for it) is in the wine's name
        let name = fold(w.name)
        var named: [String] = []
        for g in ContentStore.shared.library.grapes {
            // nicknames that are also family names on labels (Domaine Breton, Rolle) are not taken as the grape
            for n in [g.name] + (g.aka ?? []) where n.count >= 4 && !["breton", "bouchet", "rolle", "jaen"].contains(fold(n)) && has(n, in: name) {
                // "Vino Nobile / Rosso di Montepulciano" name the town (their wine is Sangiovese), not the Montepulciano grape
                if fold(n) == "montepulciano" && has("di montepulciano", in: name) { continue }
                if !named.contains(g.name) { named.append(g.name) }
            }
        }
        return named.isEmpty ? nil : (named, nil)
    }

    /// The label photo of the scan in progress (a small JPEG), for the online producer search.
    private static var lastPhoto: Data?
    /// What Google Vision found for this scan's photo (gathered BEFORE Claude is asked, so Claude can read it).
    struct VisionData {
        var list: String          // page titles and entity names
        var pageText: String      // grape / taste sentences from the matched pages
        var pictures: [Data]      // a few matched pictures, small
        var results: String { list + (pageText.isEmpty ? "" : "\n\nPage text:\n" + pageText) }
        var evidence: String {
            "A Google image search for this exact photo found these pages. Use them to find who made the wine and what it is, but the label's own words win if they disagree, and never take a producer from a page that shows a different wine:\n" + String(results.prefix(3000))
        }
    }
    private static var lastVision: VisionData?
    /// One scan's spending rules (owner, 2 Dec: a Tredici scan cost 6.5 cents): at most one paid web search per scan, and a wine
    /// already checked during this scan (choosing the other answer, changing the vintage) is reused instead of checked again.
    private static var paidThisScan = 0
    private static var checkedThisScan: [String: WineIdentity] = [:]
    static func startScan() { paidThisScan = 0; checkedThisScan = [:]; webMatchedThisScan = false }
    /// A wine's name with only letters and digits ("Tr-edi-ci" and "Tredici" are the same wine).
    static func compact(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber }
    }
    private static var visionTask: Task<VisionData?, Never>?
    private static var evidenceText = ""
    /// The label's words as read on the phone, for the same scan.
    private static var lastLines: [String] = []

    /// Google Vision web detection for the photo, plus the matched pages' text and a few matched pictures. Nil when Vision has nothing.
    private static func gatherVision(_ jpeg: Data) async -> VisionData? {
        let tv = Date()
        guard let (titles, ents, urls, imgs) = await PriceCloud.vision(jpeg: jpeg) else {
            ScanClock.shared.add("Google Vision: no answer (not set up, limit or no matches)", since: tv)
            return nil
        }
        async let pics = matchingPictures(imgs)
        let (pageText, pageReport) = await WebFacts.read(urls)
        let looked = await pics
        let list = (titles + ents.map { "entity: " + $0 }).prefix(20).joined(separator: "\n")
        ScanClock.shared.add("Google Vision: \(titles.count) pages found, \(looked.count) pictures; reading them: \(pageReport)", since: tv)
        return VisionData(list: list, pageText: pageText, pictures: looked)
    }

    /// The Vision data if it is ready within `seconds`, else nil (the task keeps running).
    private static func firstOfVision(_ task: Task<VisionData?, Never>, within seconds: Double) async -> VisionData? {
        await withTaskGroup(of: VisionData??.self) { group in
            group.addTask { .some(await task.value) }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return .none }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? nil
        }
    }

    /// FIRST STEP for a wine our list does not hold: Google Vision finds the pages and pictures the web matches to this label photo.
    /// Claude reads their titles and page text and looks at a few of the pictures, then says whether the guess is the same wine and
    /// gives the producer, name, vintage, colour and (only when a page states them) the grapes and blend. A correction is accepted
    /// only when the label's own words or the search results back it. Returns the wine, what it cost and whether the grapes are
    /// now confirmed (then the paid web search is skipped).
    /// Google Cloud Vision Web Detection: $3.50 per 1,000 images (the first 1,000 a month are free).
    static let visionUSD = 0.0035

    /// The list's wine is plainly on the label: its producer's own words and its whole name are printed.
    static func strongListMatch(_ w: WineIdentity, lines: [String]) -> Bool {
        let label = PriceBook.tokens(lines.joined(separator: " "))
        let maker = PriceBook.tokens(w.producer).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        let name = PriceBook.tokens(w.name).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        return !maker.isEmpty && maker.isSubset(of: label) && name.isSubset(of: label) && sureOfName(w, lines: lines)
    }

    /// A producer with this many wines (our list or the scanned ones) is a big house whose wines look alike.
    static let bigRange = 5

    /// The label really names this one wine, not just its producer: its own name words are printed outside running text (a back-label
    /// story "married Angélica Zapata in 1934" is not a name), and for a big house (Catena, Torres, Antinori: many look-alike wines)
    /// all of them on one line or two lines in a row. Otherwise the pick is only a guess, so Gemini checks it (owner, 3 Dec: a
    /// £12 D.V. Catena Tinto Histórico was filed as Angélica Zapata Malbec from "Scanned before").
    static func sureOfName(_ w: WineIdentity, lines: [String]) -> Bool {
        let maker = PriceBook.tokens(w.producer).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
        let grapes = Set(ContentStore.shared.library.grapes.flatMap { PriceBook.tokens($0.name) })
        let own = PriceBook.tokens(w.name).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise).subtracting(maker)
        let front = LabelMatcher.frontLines(lines)
        guard own.isSubset(of: PriceBook.tokens(front.joined(separator: " "))) else { return false }
        let big = max(PriceBook.shared.producerRange(w.producer), CloudWines.rangeSize(w.producer)) >= bigRange
        guard big else { return true }
        // a big house's wine named only by its grape or colour ("Catena Malbec") could be any of its range
        let distinctive = own.subtracting(grapes).subtracting(LabelMatcher.generic)
        guard !distinctive.isEmpty else { return false }
        for i in front.indices {
            let two = front[i] + " " + (i + 1 < front.count ? front[i + 1] : "")
            if distinctive.isSubset(of: PriceBook.tokens(two)) { return true }
        }
        return false
    }

    /// Google's pages for this photo never mention the wine our list picked (by its producer's or its own words): the list is
    /// probably wrong (a négociant's "Pomerol" for a Château La Fleur-Pétrus label). Places and generic words don't count.
    static func visionDisagrees(_ w: WineIdentity, _ vd: VisionData) -> Bool {
        let titles = vd.list.split(separator: "\n")
        guard titles.count >= 3 else { return false }
        let fold: (String) -> [String] = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let seen = Set(fold(vd.list))
        let place = Set(fold(w.region + " " + w.country))
        // only the wine's own distinctive words count: grape, colour and style words ("Meunier", "Blanc", "Brut") are on every
        // page of the kind, so they never confirm anything (a Pinot-Chevauchet label "agreed" with La Neuville Blanc de Meunier)
        let grapes = Set(ContentStore.shared.library.grapes.flatMap { fold($0.name) })
        let style: Set<String> = ["blanc", "blancs", "noir", "noirs", "rouge", "rose", "brut", "extra", "nature", "sec", "demi", "cuvee",
                                  "reserve", "reserva", "riserva", "grand", "cru", "vin", "vino", "wine", "red", "white", "sparkling",
                                  "champagne", "cremant", "prosecco", "cava", "millesime", "vieilles", "vignes", "old", "vines"]
        let core = Set(fold(w.producer + " " + w.name)).filter { $0.count >= 3 && Int($0) == nil }
            .subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise).subtracting(place)
            .subtracting(grapes).subtracting(style)
        // nothing distinctive to look for: the list's pick can't be confirmed, so Claude decides
        guard !core.isEmpty else { return true }
        return core.isDisjoint(with: seen)
    }
    /// Brave Search: $5 per 1,000 searches (the monthly free credit is not subtracted).
    static let braveUSD = 0.005

    static func visionCheck(_ w: WineIdentity) async -> (WineIdentity, Double, Bool)? {
        guard w.found, w.fromDatabase != true, w.checked != true, !DailyBudget.reached, let jpeg = lastPhoto else { return nil }
        var data = lastVision
        if data == nil, let vt = visionTask { data = await vt.value }
        guard let vd = data else { return nil }     // Vision had nothing (its own timing line says why)
        let lines = lastLines
        let tv = Date()
        let looked = vd.pictures
        let pageText = vd.pageText
        let results = vd.results
        let guess = [w.producer, w.name, w.vintage, w.style, w.region, w.country].filter { !$0.isEmpty }.joined(separator: ", ")
        let prompt = """
        A wine label was photographed (the first picture). Its words as read: \(lines.joined(separator: " | ")).
        Our first guess: \(guess.isEmpty ? "none" : guess).
        A Google image search for the photo found these pages:
        \(results)
        The other pictures (if any) are images the web matched to it; look at their labels too.
        Decide who made this exact wine and what it is, using only the label's words, the pictures and these results. Never guess from the region or the grape.
        Say same=true if our guess is this wine. Otherwise give the right producer and wine name only when the results clearly show them for this label. If our guess has no producer, also give the producer (the winery that made it) whenever the label or results show it, even when same=true.
        Give grapes and grape_percent only if the page titles, descriptions or text state them for this same wine (else [] ). style is one of red, white, rose, sparkling, fortified, sweet, orange (an orange or skin-contact wine is "orange").
        Reply with only one JSON object: {"same": true or false, "producer": "", "name": "", "vintage": "", "style": "", "region": "", "country": "", "grapes": [], "grape_percent": []}
        """
        guard let (o, cost) = await askJSON(prompt: prompt, tools: nil, maxTokens: 700, jpeg: jpeg, more: looked) else {
            ScanClock.shared.add("Google Vision check: Claude gave no answer", since: tv)
            return (w, 0, false)
        }
        let foldedLabel = Search.fold(lines.joined(separator: " "))
        let foldedResults = Search.fold(results)
        func words(_ s: String) -> [String] { Search.fold(s).split(separator: " ").map(String.init).filter { $0.count >= 4 } }
        /// A name is backed when over half its long words are printed on the label or in at least the results.
        func backed(_ s: String, label: Bool) -> Bool {
            let ws = words(s); guard !ws.isEmpty else { return false }
            let hay = label ? foldedLabel : foldedResults
            return Double(ws.filter { hay.contains($0) }.count) / Double(ws.count) > 0.5
        }
        var v = w
        var changed = false
        let same = (o["same"] as? Bool) ?? true
        func str(_ k: String) -> String { ((o[k] as? String) ?? "").trimmingCharacters(in: .whitespaces) }
        let p = str("producer"), n = str("name")
        if !same || v.producer.isEmpty {
            if p.count >= 3, backed(p, label: true) || backed(p, label: false), p != v.producer { v.producer = p; changed = true }
            if !same, n.count >= 3, backed(n, label: true) || backed(n, label: false), n != v.name { v.name = n; changed = true }
        }
        if v.vintage.isEmpty, str("vintage").count == 4, Int(str("vintage")) != nil { v.vintage = str("vintage"); changed = true }
        let st = str("style").lowercased()
        if ["red", "white", "rose", "sparkling", "fortified", "sweet", "orange"].contains(st), st != v.style.lowercased(), !same || v.style.isEmpty {
            v.style = st; changed = true
        }
        if v.region.isEmpty, !str("region").isEmpty { v.region = str("region") }
        if v.country.isEmpty, !str("country").isEmpty { v.country = str("country") }
        // grapes only when the page text names them (the first grape must be in it) and the changed wine is still the guess's wine
        let g = (o["grapes"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var grapesOK = false
        if !g.isEmpty, Search.fold(results).contains(Search.fold(g[0])) {
            v.grapes = g
            let pct = (o["grape_percent"] as? [NSNumber])?.map { $0.intValue } ?? []
            v.grapePercent = pct.count == g.count && pct.reduce(0, +) == 100 ? pct : nil
            v.checked = true
            grapesOK = true
        }
        // another wine than the guess: the guess's grapes are not this wine's (the list may supply the right ones below)
        if changed, !same, !grapesOK { v.grapes = []; v.grapePercent = nil }
        if changed { v = PriceBook.shared.overlay(v) }
        ScanClock.shared.add("Google Vision check: " + (changed ? "corrected the wine" : (same ? "confirmed the wine" : "no better answer")) + (grapesOK ? ", grapes from pages" : ""), since: tv)
        return (v, cost, grapesOK)
    }

    /// The label prints no readable producer (an appellation alone: "Barolo 2013"): the wine is looked up on the web with the
    /// label's picture, its words, the appellation and the year, and the producer is taken only if a page names it for this wine.
    /// One paid search (about 1 cent, inside the daily allowance).
    static func findProducerOnline(_ w: WineIdentity) async -> (WineIdentity, Double)? {
        guard w.found, w.producer.trimmingCharacters(in: .whitespaces).isEmpty, !DailyBudget.reached, paidThisScan < 1, let jpeg = lastPhoto else { return nil }
        paidThisScan += 1
        let what = [w.name, w.vintage, w.region, w.country].filter { !$0.isEmpty }.joined(separator: ", ")
        let prompt = """
        The photo is a wine label that prints no readable producer. What it shows: \(what). Search the web for this wine (the label's words and design, the appellation, the year) and find who makes it. Name a producer only if a page you found clearly states it for this wine; never guess from the region or the grape.
        Reply with only one JSON object and nothing else: {"found": true or false, "producer": "", "page": "address of the page"}
        """
        let tools: [[String: Any]] = [["type": "web_search_20250305", "name": "web_search", "max_uses": 2]]
        guard let (obj, cost) = await askJSON(prompt: prompt, tools: tools, maxTokens: 700, jpeg: jpeg) else { return nil }
        guard (obj["found"] as? Bool) == true, let p = (obj["producer"] as? String)?.trimmingCharacters(in: .whitespaces), p.count >= 3 else { return (w, cost) }
        var v = w
        v.producer = p
        v = PriceBook.shared.overlay(v)
        return (v, cost)
    }

    /// Up to four of the pictures the web matched to the label, downloaded here and made small (a few seconds at most).
    private static func matchingPictures(_ urls: [URL]) async -> [Data] {
        await withTaskGroup(of: (Int, Data?).self) { group -> [Data] in
            for (i, u) in urls.prefix(6).enumerated() {
                group.addTask {
                    var r = URLRequest(url: u); r.timeoutInterval = 4
                    guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
                          d.count < 4_000_000, let img = UIImage(data: d), img.size.width >= 120 else { return (i, nil) }
                    return (i, small(img, maxSide: 640))
                }
            }
            var out: [(Int, Data)] = []
            for await (i, d) in group { if let d { out.append((i, d)) } }
            return out.sorted { $0.0 < $1.0 }.prefix(4).map(\.1)
        }
    }

    /// One Claude call that must answer with a JSON object. Returns the object and what the call cost (also counted against today's allowance).
    private static func askJSON(prompt: String, tools: [[String: Any]]?, maxTokens: Int, jpeg: Data? = nil, more: [Data] = []) async -> ([String: Any], Double)? {
        let pics = (jpeg.map { [$0] } ?? []) + more
        let content: Any = pics.isEmpty ? prompt : pics.map { ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]] as [String: Any] }
                                                    + [["type": "text", "text": prompt] as [String: Any]]
        var body: [String: Any] = ["model": model, "max_tokens": maxTokens, "messages": [["role": "user", "content": content]],
                                   "thinking": noThinking, "output_config": ["effort": "low"]]
        if let tools { body["tools"] = tools }
        do {
            guard var req = claudeRequest(timeout: 60) else { throw RecognizerError.noKey }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let usage = json["usage"] as? [String: Any] ?? [:]
            let searches = ((usage["server_tool_use"] as? [String: Any])?["web_search_requests"] as? Int) ?? 0
            let cost = Double(usage["input_tokens"] as? Int ?? 0) * 0.10 / 1_000_000
                + Double(usage["output_tokens"] as? Int ?? 0) * 0.50 / 1_000_000 + Double(searches) * searchUSD
            DailyBudget.add(cost)
            ScanClock.shared.addCost(tools == nil ? "Claude (checks)" : "Claude (paid web search)", cost)
            let text = (json["content"] as? [[String: Any]] ?? []).filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }.joined()
            guard let o = text.lastIndex(of: "{"), let c = text.lastIndex(of: "}"), o < c,
                  let obj = try? JSONSerialization.jsonObject(with: Data(text[o...c].utf8)) as? [String: Any] else { return ([:], cost) }
            return (obj, cost)
        } catch { return nil }
    }

    /// Takes the confirmed facts into the wine. False when the pages did not clearly state the grapes.
    private static func apply(_ obj: [String: Any], to v: inout WineIdentity) -> Bool {
        guard (obj["confirmed"] as? Bool) == true else { return false }
        let grapes = (obj["grapes"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !grapes.isEmpty else { return false }
        v.grapes = grapes
        let pct = (obj["grape_percent"] as? [NSNumber])?.map { $0.intValue } ?? []
        if pct.count == grapes.count, (95...105).contains(pct.reduce(0, +)) { v.grapePercent = pct }
        else if grapes.count == 1 { v.grapePercent = [100] }
        else { v.grapePercent = nil }
        if let s = obj["region"] as? String, !s.isEmpty { v.region = s }
        if let s = obj["country"] as? String, !s.isEmpty { v.country = s }
        if let s = obj["style"] as? String, ["red", "white", "rose", "sparkling", "fortified", "sweet", "orange"].contains(s) { v.style = s }
        let notes = (obj["tasting_notes"] as? [String] ?? []).filter { !$0.isEmpty }
        if !notes.isEmpty { v.tastingNotes = notes }
        if let s = obj["palate"] as? String, !s.isEmpty { v.palate = s }
        return true
    }

    /// A wine named by our list from its label: everything about it comes from the list except what only Claude writes — the fun
    /// fact, food, palate sentence and drinking window. One text-only call (≈ $0.0004), after the bottle is already on screen;
    /// the list's producer, name, region, grapes and aromas are kept whatever Claude says.
    static func enrich(_ w: WineIdentity, force: Bool = false) async -> (WineIdentity, Double) {
        // the wine list now carries a fun fact and food for most wines: then the call is only for a missing drinking window
        guard isAvailable, !DailyBudget.hardStop, w.funFact.isEmpty || w.food.isEmpty || (w.drinkWindow ?? "").isEmpty || force else { return (w, 0) }
        let t = Date()
        defer { ScanClock.shared.add("Fun fact & food", since: t) }
        let about = [w.producer, w.name, w.vintage].filter { !$0.isEmpty }.joined(separator: " ")
            + (w.region.isEmpty ? "" : " (" + w.region + (w.country.isEmpty ? "" : ", " + w.country) + ")")
            + (w.grapes.isEmpty ? "" : ". Grapes: " + w.grapes.joined(separator: ", "))
        // Gemini without a search first (owner, 2 Dec); Claude when Gemini gives no answer
        var c: WineIdentity
        var spent = 0.0
        let before = DailyBudget.spent
        if useGemini, let g = await geminiFacts(about) {
            c = g; spent = max(0.000001, DailyBudget.spent - before)   // already in the allowance; > 0 so the wine is shared
        } else {
            guard let r = try? await call(content: [["type": "text", "text": "The user typed this wine: " + about]]) else { return (w, 0) }
            DailyBudget.add(r.costUSD)
            ScanClock.shared.addCost("Claude (fun fact & food)", r.costUSD)
            c = r.identity; spent = r.costUSD
        }
        var o = w
        if o.funFact.isEmpty || force { o.funFact = c.funFact }
        if o.food.isEmpty { o.food = c.food }
        if o.palate.isEmpty { o.palate = c.palate }
        if o.region.isEmpty { o.region = c.region }       // a list row without its place (Trivento, Penfolds had none)
        if o.country.isEmpty { o.country = c.country }
        if (o.drinkWindow ?? "").isEmpty { o.drinkWindow = c.drinkWindow }
        if o.labelName == nil, c.labelName != nil { o.labelName = c.labelName; o.labelEnglish = c.labelEnglish }
        // tasting notes stay the list's own: Claude's would be a guess, and a guess is never shown as a fact
        return (o, spent)
    }

    /// A Palestinian label or winery is filed under Palestine (owner, 4 Dec), with no fun fact about Israel (a new one is written).
    static func fixCountry(_ w: WineIdentity, lines: [String]) -> WineIdentity {
        var w = specialPlaces(w, lines: lines)
        guard PriceBook.palestinian(lines: lines, producer: w.producer) else { return w }
        if !w.country.lowercased().contains("palestin") { w.country = "Palestine" }
        let r = w.region.lowercased()
        if r.contains("israel") || r.contains("galilee") || r.contains("golan") || r.contains("judea") || r.contains("samson")
            || r.contains("shomron") || r.isEmpty {
            let f = lines.joined(separator: " ").lowercased()
            w.region = f.contains("bethlehem") ? "Bethlehem" : f.contains("west bank") ? "West Bank" : "Palestine"
        }
        if w.funFact.lowercased().contains("israel") { w.funFact = "" }
        return w
    }

    /// Hong Kong, Macau and Taiwan are named as themselves, never China (owner, 4 Dec).
    static func specialPlaces(_ w: WineIdentity, lines: [String]) -> WineIdentity {
        var w = w
        let text = (lines.joined(separator: " ") + " " + w.region + " " + w.producer).lowercased()
        for (needle, place) in [("hong kong", "Hong Kong"), ("hongkong", "Hong Kong"), ("macau", "Macau"), ("macao", "Macau"),
                                ("taiwan", "Taiwan")] where text.contains(needle) {
            if w.country.lowercased().contains("china") || w.country.isEmpty { w.country = place }
            break
        }
        return w
    }

    /// A list or online-list match is taken without asking Gemini only for a plain Old World label (France, Italy, Spain,
    /// Portugal, Germany, Austria) whose producer and name are printed; anything else is read by Gemini too (owner, 4 Dec).
    static func plainOldWorld(_ w: WineIdentity) -> Bool {
        let c = w.country.lowercased()
        return ["france", "italy", "spain", "portugal", "germany", "austria"].contains { c.contains($0) }
    }

    /// "Château Batailley 2021" with vintage 2021 would show the year twice: keep it out of the name.
    static func tidy(_ w: WineIdentity) -> WineIdentity {
        var w = w
        let v = w.vintage.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty, w.name.hasSuffix(" " + v) { w.name = String(w.name.dropLast(v.count + 1)).trimmingCharacters(in: .whitespaces) }
        w.name = chateauName(w)
        w.setLabelName(w.labelName ?? "", english: w.labelEnglish ?? "")
        return w
    }

    /// Claude often leaves the quality tier out of the name ("Viña Bosconia" for a label that says Reserva), and the wine list
    /// treats a Reserva and a plain wine as different wines, so nothing matched. The tier printed on the label is added back first;
    /// if the list still doesn't know the wine, the name stays as Claude gave it.
    static func withLabelTier(_ w: WineIdentity, lines: [String]) -> WineIdentity {
        let fold: (String) -> String = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        let label = " " + fold(lines.joined(separator: " ")).map { $0.isLetter || $0.isNumber ? $0 : " " }.reduce(into: "") { $0.append($1) } + " "
        let name = " " + fold(w.name) + " "
        for tier in ["gran reserva", "gran riserva", "grande reserve", "reserva", "riserva", "reserve", "crianza", "grand cru", "premier cru", "1er cru"] {
            let t = " " + tier + " "
            if label.contains(t) {
                if name.contains(t) { return w }
                var o = w
                o.name = w.name + " " + tier.split(separator: " ").map { $0.capitalized }.joined(separator: " ")
                return PriceBook.shared.details(for: o) != nil ? o : w
            }
        }
        return w
    }

    /// A château's main wine has no name of its own: Claude sometimes takes the label's classification words as its name
    /// ("Château Lynch-Bages" / "Grand Vin Grand Cru Classé"), and then the wine list can't find it (its words are not in
    /// "Lynch Bages"). When the name is only such words (and the place), the wine's name is the château's.
    static func chateauName(_ w: WineIdentity) -> String {
        let fold: (String) -> String = { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        let producer = fold(w.producer)
        guard producer.hasPrefix("chateau") || producer.hasPrefix("ch.") || producer.hasPrefix("clos ") || producer.hasPrefix("domaine") else { return w.name }
        let boiler: Set<String> = ["grand", "vin", "cru", "crus", "classe", "classes", "premier", "1er", "deuxieme", "troisieme",
                                   "2e", "3e", "4e", "5e", "2eme", "3eme", "4eme", "second", "seconds", "1855", "medoc", "saint", "st",
                                   "quatrieme", "cinquieme", "5eme", "bourgeois", "exceptionnel", "superieur", "superieure", "de", "du",
                                   "en", "b", "a", "appellation", "controlee", "aoc", "ac", "aop", "ap", "dop", "igp", "doc", "docg", "mis", "bouteille", "au", "chateau", "the", "red", "wine"]
        let place = Set(fold(w.region + " " + w.country).split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let words = fold(w.name).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let own = words.filter { !boiler.contains($0) && !place.contains($0) && !producer.contains($0) }
        return own.isEmpty && !words.isEmpty ? w.producer : w.name
    }

    /// `lines`: the label text already read by `identifyFast` (reading it again cost up to a second).
    /// The text call and the photo call start together: when the text answer is good enough (Claude is sure, or the producer
    /// and wine it names are printed on the label) the photo call is dropped; otherwise its answer is already on its way.
    /// One after the other they took about 10 s on a phone (text 3.5 s, then photo 6 s); side by side the worst case is the photo's time.
    private static func identifyFresh(image: UIImage, lines: [String]) async throws -> RecognitionResult {
        let (short, slips) = await Task.detached(priority: .userInitiated) {
            (PriceBook.shared.shortlist(lines: lines), PriceBook.shared.misreads(lines: lines))
        }.value
        if !slips.isEmpty {
            ScanClock.shared.add("Label misread (" + slips.map { "\($0.key) → \($0.value)" }.sorted().joined(separator: ", ")
                                 + "): the photo answer decides", since: Date())
        }
        var r = try await identifyFresh(image: image, lines: lines, shortlist: short, slips: slips)
        // Claude chose one of our wines: it is used only if the label supports it (its name, or producer and name words, printed)
        if let n = r.identity.listPick, n >= 1, n <= short.count,
           let w = await Task.detached(priority: .userInitiated, operation: { PriceBook.shared.wine(fromPick: short[n - 1], lines: lines) }).value {
            var o = w
            o.funFact = r.identity.funFact; o.palate = r.identity.palate; o.food = r.identity.food
            if (o.drinkWindow ?? "").isEmpty { o.drinkWindow = r.identity.drinkWindow }
            if o.vintage.isEmpty { o.vintage = r.identity.vintage }
            o.listPick = n
            o.labelName = r.identity.labelName; o.labelEnglish = r.identity.labelEnglish
            r.identity = o
            ScanClock.shared.add("Claude picked from our list (#\(n) of \(short.count))", since: Date())
        } else if !short.isEmpty {
            ScanClock.shared.add("Shortlist of \(short.count): none picked", since: Date())
        }
        return r
    }

    private static func identifyFresh(image: UIImage, lines: [String], shortlist: [LabelMatcher.Wine],
                                      slips: [String: String] = [:]) async throws -> RecognitionResult {
        guard isAvailable else { throw RecognizerError.noKey }
        // words the camera probably misread are named for Claude ("RESENE" is probably RESERVE)
        let slipText = slips.isEmpty ? "" : "\n\nProbable camera misreads: "
            + slips.map { "\($0.key.uppercased()) = \($0.value.uppercased())" }.sorted().joined(separator: ", ")
        let listText = shortlistText(shortlist) + slipText + (evidenceText.isEmpty ? "" : "\n\n" + evidenceText)
        guard let text = usefulText(lines) else {
            guard let jpeg = small(image) else { throw RecognizerError.badResponse }
            var r = try await call(content: imageContent(jpeg, extra: listText.isEmpty ? nil : listText))
            r.usedImage = true
            return r
        }
        let photo: Task<RecognitionResult, Error>? = small(image).map { jpeg in
            Task { try await call(content: imageContent(jpeg, extra: "OCR text, for reference:\n" + text + listText)) }
        }
        var r: RecognitionResult
        do {
            r = try await call(content: [["type": "text", "text": "Text read from the wine label (OCR, may contain errors):\n\n" + text + listText]])
        } catch {
            // the text call failed: the photo call may still answer
            guard let photo, var r2 = try? await photo.value else { throw error }
            r2.usedImage = true
            return r2
        }
        // a producer our wine list has never heard of may be a misread label ("Château Nâteau" for a curved CHÂTEAU MARGAUX):
        // then the photo's answer, already on its way, gets the last word
        let known = PriceBook.shared.knowsProducer(r.identity.producer)
        // a misread label ("RESENE" for RESERVE: Trivento Golden Reserve became "El Cuyo", a word of Luján de Cuyo) never settles it
        // from the text alone: the photo is not fooled by the camera's reading
        if (textIsEnough(r.identity, label: text) && known && slips.isEmpty) || photo == nil {
            photo?.cancel()
            r.usedImage = false
            return r
        }
        guard var r2 = try? await photo?.value else { r.usedImage = false; return r }
        r2.inputTokens += r.inputTokens
        r2.outputTokens += r.outputTokens
        r2.usedImage = true
        var out = (r2.identity.found && !r2.identity.name.isEmpty) || !r.identity.found ? r2 : r
        // the text and the photo named different wines: the photo's answer is shown first, the other one is offered beside it
        if r.identity.found, r2.identity.found, !r.identity.name.isEmpty, !r2.identity.name.isEmpty, !sameWine(r.identity, r2.identity) {
            out.alternative = out.usedImage ? r.identity : r2.identity
            ScanClock.shared.add("Text and photo disagree: \(r.identity.producer) \(r.identity.name) / \(r2.identity.producer) \(r2.identity.name)", since: Date())
        }
        return out
    }

    /// Whether two answers name the same wine: their producers share a real word (or one has none), and so do their names (or one
    /// name is all inside the other). "Trivento Golden Reserve Malbec" and "El Cuyo Mendoza Malbec" are not.
    static func sameWine(_ a: WineIdentity, _ b: WineIdentity) -> Bool {
        let skip = LabelMatcher.generic.union(LabelMatcher.noise)
        let pa = PriceBook.tokens(a.producer).subtracting(skip), pb = PriceBook.tokens(b.producer).subtracting(skip)
        // a grape or colour alone says nothing about which wine: compare what is left of the names after the producers
        let na = PriceBook.tokens(a.name).subtracting(skip).subtracting(pa).subtracting(pb)
        let nb = PriceBook.tokens(b.name).subtracting(skip).subtracting(pa).subtracting(pb)
        let producers = pa.isEmpty || pb.isEmpty || !pa.isDisjoint(with: pb)
        let names = na.isEmpty || nb.isEmpty || na.isSubset(of: nb) || nb.isSubset(of: na)
            || na.intersection(nb).subtracting(LabelMatcher.weak).count >= 2
        return producers && names
    }

    /// The label text alone settles it: Claude is sure, or (fairly sure and) the producer and the wine it names are printed on the label.
    static func textIsEnough(_ w: WineIdentity, label: String) -> Bool {
        guard w.found, !w.name.isEmpty else { return false }
        // the label rules the name out (Chambertin read in GEVREY-Chambertin, Grand Cru for a Premier Cru label): the photo decides
        if PriceBook.nameClashes(w.name, label: label) { return false }
        // a name made only of classification words ("Premier Grand Cru Classé") says nothing about which wine it is
        if chateauName(w) != w.name && !w.producer.isEmpty { return false }
        func words(_ s: String) -> [String] {
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
                .components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 4 }
        }
        let onLabel = Set(words(label))
        let common: Set<String> = ["chateau", "domaine", "bodega", "bodegas", "weingut", "tenuta", "cantina", "estate", "winery",
                                   "vineyards", "wines", "family", "reserve", "reserva", "riserva", "rouge", "blanc", "rosso", "bianco"]
        func printed(_ s: String) -> Bool {
            let ws = words(s).filter { !common.contains($0) }
            return ws.isEmpty || ws.contains { onLabel.contains($0) }
        }
        // the producer must be printed too, even when Claude is sure: "Château de la Gardine" for a La Pialade label (which only
        // names Rayas in its small print) was a confident guess; then the photo answer, already on its way, decides
        guard printed(w.producer) else { return false }
        // the wine's own name must be printed too, even when Claude is sure: "The Pale" (Sacha Lichine's other rosé) for a Whispering
        // Angel label whose script name the camera missed but whose signature it read; then the photo answer decides
        guard printed(w.name) else { return false }
        // a producer or a name made only of the place ("Château Saint-Estèphe" / "Saint-Estèphe AC" for a Château Montrose whose
        // script name the camera missed; "Maison Margaux" for Château d'Angludet): the photo decides
        let place = Set(words(w.region + " " + w.country))
            .union(["saint", "sainte", "maison", "appellation", "controlee", "controllata", "origine", "grand", "premier", "classe", "cru"])
        func onlyPlace(_ s: String) -> Bool {
            let ws = Set(words(s).filter { !common.contains($0) })
            return !ws.isEmpty && ws.isSubset(of: place)
        }
        if onlyPlace(w.producer) || onlyPlace(w.name) { return false }
        // a négociant or importer printed in the small print is not the producer ("Distribué par Peter A. Sichel, négociant à
        // Bordeaux" on a Château d'Angludet label became producer Sichel)
        let traders = ["negociant", "distribue", "distributed", "distribuito", "distribuido", "imported", "importe", "importer",
                       "importato", "importado", "selected by", "selectionne", "bottled for", "mis en bouteille par", "shipped by"]
        let lines = label.components(separatedBy: .newlines)
        let foldLine = { (l: String) in l.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased() }
        let makerWords = words(w.producer).filter { !common.contains($0) }
        if !makerWords.isEmpty {
            let homes = lines.filter { l in Set(words(l)).contains { makerWords.contains($0) } }
            if !homes.isEmpty, homes.allSatisfy({ l in let f = foldLine(l); return traders.contains { f.contains($0) } }) { return false }
        }
        return w.confidence == "high" || w.confidence == "medium"
    }

    /// The numbered shortlist added to Claude's message (empty when the list has no good candidates).
    static func shortlistText(_ s: [LabelMatcher.Wine]) -> String {
        guard !s.isEmpty else { return "" }
        let rows = s.enumerated().map { i, w in "\(i + 1). \(w.maker) — \(w.name)" }
        return "\n\nWines from Jero's list that might be this wine (pick one only if the label really is it, else 0):\n" + rows.joined(separator: "\n")
    }

    static func identify(text: String) async throws -> RecognitionResult {
        let r = try await identifyFast(text: text)
        let f = await finish(r)
        var out = f; out.inputTokens = r.inputTokens; out.outputTokens = r.outputTokens
        return out
    }

    /// A typed wine name: Claude names it; the check is left to `finish`.
    static func identifyFast(text: String) async throws -> RecognitionResult {
        guard isAvailable else { throw RecognizerError.noKey }
        startScan()
        if DailyBudget.hardStop { throw RecognizerError.limit }
        let t = Date()
        var r = try await call(content: [["type": "text", "text": "The user typed this wine: " + text]])
        ScanClock.shared.add("Claude", since: t)
        DailyBudget.add(r.costUSD)
        r.identity = tidy(r.identity)
        r.identity = await Task.detached(priority: .userInitiated) { PriceBook.shared.overlay(r.identity) }.value
        r.pending = .typed
        return r
    }

    /// The same wine (producer, name and vintage) already checked: on this phone first, then in the shared online list.
    /// The label signature of this photo is remembered too, so the next photo like it is found before any Claude call.
    private static func known(_ w: WineIdentity, sig: String?) async -> WineIdentity? {
        guard w.found, !w.name.isEmpty, w.fromDatabase != true else { return nil }
        func usable(_ x: WineIdentity) -> Bool { x.found && !x.name.isEmpty && (x.checked == true || x.fromDatabase == true) }
        if let e = WineDB.shared.entry(for: w), usable(e.identity) {
            if let sig { WineDB.shared.save(e.identity, signature: sig) }
            return e.identity
        }
        // the same wine under a slightly different spelling ("Tr-edi-ci" read this time, "Tredici" saved last time)
        let name = compact(w.name), maker = compact(w.producer)
        if name.count >= 4, let e = WineDB.shared.allEntries().first(where: { e in
            let x = e.identity
            guard usable(x), compact(x.name) == name else { return false }
            let xm = compact(x.producer)
            let sameMaker = maker.isEmpty || xm.isEmpty || xm.contains(maker) || maker.contains(xm)
            let sameYear = w.vintage.isEmpty || x.vintage.isEmpty || x.vintage == w.vintage
            return sameMaker && sameYear
        }) {
            var hit = e.identity
            if !w.vintage.isEmpty { hit.vintage = w.vintage }
            if let sig { WineDB.shared.save(hit, signature: sig) }
            return hit
        }
        if let c = await PriceCloud.wine(sig: nil, key: WineDB.key(w)), usable(c) {
            WineDB.shared.save(c, signature: sig)
            return c
        }
        return nil
    }

    private static func imageContent(_ jpeg: Data, extra: String?) -> [[String: Any]] {
        var c: [[String: Any]] = [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]]
        c.append(["type": "text", "text": "Identify the wine in this photo." + (extra.map { "\n\n" + $0 } ?? "")])
        return c
    }

    /// Downscale so the image costs roughly 1,000–1,500 input tokens.
    private static func small(_ image: UIImage, maxSide: CGFloat = 1024) -> Data? {
        let s = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * s, height: image.size.height * s)
        // scale 1: real pixels (the renderer's default is the screen's 3x, which sent photos three times too big)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return img.jpegData(compressionQuality: 0.72)
    }

    private static let system = """
    You identify wines from label text or label photos for a wine-learning journal app. \
    Return your best identification. Read the producer and wine name carefully, including script, cursive or curved lettering \
    (for example "López de Heredia Viña Tondonia"). If you can name the producer or the wine, set found=true and give your best guess, \
    lowering confidence when unsure. \
    name is the wine's own name exactly as the label prints it (the cuvée, vineyard or appellation, for example "Delicado" or "Tondonia Reserva"), \
    never a grape or style you invented. On Burgundy-style labels the name is the vineyard or village plus its rank as printed (\"Bâtard-Montrachet Grand Cru\", \"Chassagne-Montrachet Premier Cru Les Vergers\"), never the rank alone (\"Grand Cru\"); region is that same place (Bâtard-Montrachet is in Puligny-Montrachet), not a neighbouring one. When a Burgundy label prints only the producer and a village (\"Domaine Dureuil-Janthial\" + \"Rully\", \"Arnaud Baillot\" + \"Vosne-Romanée\"), the name is that village as printed (\"Rully\", \"Vosne-Romanée\"), never the producer again, and region is that village. producer is the winery on the label (for example "Ximénez-Spínola"). On a Bordeaux label the château is the producer and the wine (\"Château Montrose\", \"Château d'Angludet\"), even when its name is in script or only in the small print (\"Société Civile du Château d'Angludet\"); a négociant, distributor or importer (\"distribué par Peter A. Sichel négociant\", \"imported by\") is never the producer, and the appellation alone (\"Saint-Estèphe\", \"Margaux\") is never the name. \
    Read the largest words on the label first and do not replace them with a better-known wine. \
    Palestinian wines (Taybeh, Cremisan, Philokalia, Bethlehem, Beit Jala, the West Bank or any label saying Palestine) are from \
    Palestine: country "Palestine", region in Palestine, and their fun fact is about Palestine or the winery, never about Israel. \
    Never file a Palestinian wine under Israel or an Israeli winery. \
    Hong Kong, Macau and Taiwan are named as such in country, never China. \
    Some labels do not print the producer in large type (Château Rayas's "La Pialade" shows only La Pialade and Côtes du Rhône): \
    if you know which estate makes the named wine, give that estate as producer; if you do not, leave producer empty and set \
    confidence low. Never put a producer you are guessing from the region alone. Only if you cannot name it at all, set found=false and fill what you can (for example the region or grape). \
    tasting_notes: 4-6 short aroma/flavor descriptors typical of this wine (e.g. "Black cherry", "Vanilla"). \
    palate: one sentence on structure (sweetness, acidity, tannin, body). \
    price_low/price_high: typical current retail price range for one 750 ml bottle in US dollars, as an estimate from your knowledge (0 if unknown). \
    region: always name the wine region or appellation (for example Mendoza, Pauillac, Rioja), working it out from the producer and wine when the label does not print it.     style: one of red, white, rose, sparkling, fortified, sweet, orange. confidence: high, medium or low. \
    fun_fact: one short, accurate sentence about THIS wine or the estate that makes it (its history, vineyard, label, people or \
    how it is made); only when you know nothing specific about it, a fact about its own appellation. Never a fact about a grape, \
    colour or style this wine is not made from, and nothing you are not sure is true. \
    drink_window: when to drink it, e.g. "Now–2030" or "Drink now". \
    grape_percent: the usual blend in whole percent, in the same order as grapes, adding up to 100 (a single-variety wine is [100]). Keep every field concise. \
    list_pick: when the message lists numbered wines from Jero's wine list, give the number of the one that IS this wine (same producer \
    and same wine; any vintage), or 0 when none of them is. The list is only a help: never pick a wine just because it is listed, and \
    when none fits, identify the wine yourself as usual. Without a list, give 0. \
    \(nativeNameRule)
    """

    private static var schema: [String: Any] {
        let str: [String: Any] = ["type": "string"]
        let strArr: [String: Any] = ["type": "array", "items": ["type": "string"]]
        let num: [String: Any] = ["type": "number"]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["found", "name", "producer", "region", "country", "grapes", "vintage", "style", "tasting_notes",
                         "palate", "food", "price_low", "price_high", "currency", "confidence", "fun_fact", "drink_window"],
            "properties": [
                "found": ["type": "boolean"], "name": str, "producer": str, "region": str, "country": str, "grapes": strArr,
                "vintage": str,
                "style": ["type": "string", "enum": ["red", "white", "rose", "sparkling", "fortified", "sweet", "orange"]],
                "tasting_notes": strArr, "palate": str, "food": strArr, "price_low": num, "price_high": num, "currency": str,
                "grape_percent": ["type": "array", "items": ["type": "integer"]],
                "confidence": ["type": "string", "enum": ["high", "medium", "low"]], "fun_fact": str, "drink_window": str,
                "list_pick": ["type": "integer"], "label_name": str, "label_english": str
            ]
        ]
    }

    private static func call(content: [[String: Any]]) async throws -> RecognitionResult {
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 2000,
            "system": system,
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "thinking": noThinking,
            "messages": [["role": "user", "content": content]]
        ]
        guard var req = claudeRequest(timeout: 45) else { throw RecognizerError.noKey }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw RecognizerError.badResponse }
        if status != 200 {
            let msg = ((json["error"] as? [String: Any])?["message"] as? String) ?? "Request failed (\(status))."
            if status == 429, ((json["error"] as? [String: Any])?["type"] as? String) == "limit" { throw RecognizerError.limit }
            throw RecognizerError.network(status == 429 ? "Too many requests. Try again in a moment." : msg)
        }
        if (json["stop_reason"] as? String) == "refusal" { throw RecognizerError.refused }
        let blocks = json["content"] as? [[String: Any]] ?? []
        guard let text = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String,
              let tdata = text.data(using: .utf8) else { throw RecognizerError.badResponse }
        let identity = try JSONDecoder().decode(WineIdentity.self, from: tdata)
        let usage = json["usage"] as? [String: Any] ?? [:]
        return RecognitionResult(identity: identity, usedImage: false,
                                 inputTokens: usage["input_tokens"] as? Int ?? 0, outputTokens: usage["output_tokens"] as? Int ?? 0)
    }
}

// MARK: - Average price (web search on Wine-Searcher / CellarTracker)

/// A bottle price, either looked up on the web or estimated by the model.
struct PriceInfo: Codable, Hashable {
    var average: Double
    var low: Double
    var high: Double
    var currency: String
    var source: String          // "Wine-Searcher", "CellarTracker" or "Estimate"
    var url: String?
    var checked: Date = Date()
    /// The shops' region ("EU", "US"…) when known: a price from your own region is the one to compare with.
    var region: String? = nil

    var isEstimate: Bool { source == "Estimate" }

    static func estimate(from w: WineIdentity) -> PriceInfo? {
        guard w.priceHigh > 0 else { return nil }
        let avg = w.priceLow > 0 ? (w.priceLow + w.priceHigh) / 2 : w.priceHigh
        return PriceInfo(average: avg, low: w.priceLow, high: w.priceHigh, currency: w.currency.isEmpty ? "USD" : w.currency, source: "Estimate")
    }

    /// In the currency chosen in Settings (the price itself stays in the currency it was found in).
    func format(_ v: Double) -> String { Currency.format(v, from: currency) }
    var averageText: String { format(average) }
    /// The average in US dollars (prices from shops in Europe or the UK are kept in their own currency).
    var usd: Double { Currency.convert(average, from: currency.isEmpty ? "USD" : currency, to: "USD") }
}

extension WineRecognizer {
    /// Web search: $10 per 1,000 searches (pricing at time of writing; check current rates).
    static let searchUSD = 0.01

    /// Looks up the average retail price for one bottle on Wine-Searcher (or CellarTracker),
    /// using Claude's web search tool limited to those sites. Falls back to the model's estimate.
    /// Live price lookups are off for now: the app shows Claude's estimate from the identification (no extra cost).
    static let livePrices = false

    /// Cheapest first: our own database, the Great wines list, the model's estimate from the identification, and only then
    /// one tiny question to Haiku (no web search, a fraction of a cent). Whatever is found is kept in the database.
    static func averagePrice(for w: WineIdentity) async -> (PriceInfo?, Double) {
        // 1. this phone's own database, then the shared one online (a price anyone has already found)
        // (prices saved by older builds as 'Average of N shops' are looked up again: the list now gives the cheapest shop)
        // A shop price kept earlier (here or online) that today's list no longer gives for this wine came from another house's
        // wine of the same place (fixed after build 94): it is looked up again instead of being trusted.
        let shop = await Task.detached(priority: .userInitiated) { PriceBook.shared.price(for: w) }.value
        let listSaysNo = shop == nil && PriceBook.shared.hasList
        // a shop link that names this producer is not stale: the list just has no row for this exact bottle
        func stale(_ p: PriceInfo) -> Bool {
            listSaysNo && (p.source.hasPrefix("Shop price") || p.source.hasPrefix("Cheapest of")) && !JournalStore.linkNamesProducer(p.url, w)
        }
        // the list's own match for this exact wine comes first: a stored price may be left over from another wine (a corrected bottle
        // used to keep the wrong wine's price and shop link)
        if let p = shop { WineDB.shared.save(w, price: p); return (p, 0) }
        if let p = WineDB.shared.entry(for: w)?.price, !p.source.hasPrefix("Average of"), !stale(p), PriceRegion.suits(p) { return (p, 0) }
        // 2. the shop price list (about 70,000 wines, with the cheapest shop's link) comes first, then the shared list online
        // (a price someone's phone had to search for), then the Great wines list, then the model's own estimate
        var found: PriceInfo? = nil
        var cost = 0.0
        if let p = shop { found = p }
        else if let p = await PriceCloud.price(for: w), !stale(p), PriceRegion.suits(p) { WineDB.shared.save(w, price: p); return (p, 0) }
        else if let p = WineDB.greatPrice(for: w) { found = p }
        else if !livePrices {
            if let p = PriceInfo.estimate(from: w) { found = p }
            else { let (p, c) = await quickEstimate(for: w); found = p; cost = c }
        } else {
            let (p, c) = await livePrice(for: w); found = p; cost = c
        }
        // 3. whatever was found goes into both databases, so nobody has to look for it again
        if let p = found { WineDB.shared.save(w, price: p); PriceCloud.share(w, price: p) }
        return (found, cost)
    }

    /// One short question, no tools: about $0.0002.
    private static func quickEstimate(for w: WineIdentity) async -> (PriceInfo?, Double) {
        guard isAvailable, !w.name.isEmpty, !w.producer.isEmpty, !DailyBudget.reached else { return (nil, 0) }
        let wine = [w.producer, w.name, w.vintage].filter { !$0.isEmpty }.joined(separator: " ")
        // in Europe the estimate is for a shop in Europe (still given in dollars; the app converts it)
        let whereTo = PriceRegion.isEurope(PriceRegion.current) ? " at a shop in " + PriceRegion.name(PriceRegion.current!) : ""
        let question = "Typical current retail price\(whereTo), in US dollars, of one 750 ml bottle of \(wine)\(w.region.isEmpty ? "" : " (" + w.region + ")"). Reply with only JSON: {\"low\": number, \"average\": number, \"high\": number}. Use your best estimate; never 0."
        // Gemini without a search first (owner, 2 Dec); Claude when Gemini gives no answer
        if useGemini {
            let before = DailyBudget.spent
            if let obj = await geminiJSON(prompt: question, search: false, what: "price estimate") {
                func num(_ k: String) -> Double { (obj[k] as? NSNumber)?.doubleValue ?? 0 }
                let avg = num("average"), cost = DailyBudget.spent - before
                if avg > 0 {
                    return (PriceInfo(average: avg, low: num("low") > 0 ? num("low") : avg * 0.8, high: num("high") > 0 ? num("high") : avg * 1.25,
                                      currency: "USD", source: "Estimate"), cost)
                }
            }
        }
        let body: [String: Any] = [
            "model": model, "max_tokens": 400, "thinking": noThinking, "output_config": ["effort": "low"],
            "messages": [["role": "user", "content": "Typical current retail price in US dollars of one 750 ml bottle of \(wine)\(w.region.isEmpty ? "" : " (" + w.region + ")"). Reply with only JSON: {\"low\": number, \"average\": number, \"high\": number}. Use your best estimate; never 0."]]
        ]
        do {
            guard var req = claudeRequest(timeout: 30) else { throw RecognizerError.noKey }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, 0) }
            let usage = json["usage"] as? [String: Any] ?? [:]
            let cost = Double(usage["input_tokens"] as? Int ?? 0) * 0.10 / 1_000_000 + Double(usage["output_tokens"] as? Int ?? 0) * 0.50 / 1_000_000
            DailyBudget.add(cost)
            ScanClock.shared.addCost("Claude (price search)", cost)
            let text = (json["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            guard let o = text.firstIndex(of: "{"), let c = text.lastIndex(of: "}"), o < c,
                  let obj = try? JSONSerialization.jsonObject(with: Data(text[o...c].utf8)) as? [String: Any] else { return (nil, cost) }
            func num(_ k: String) -> Double { (obj[k] as? NSNumber)?.doubleValue ?? 0 }
            let avg = num("average")
            guard avg > 0 else { return (nil, cost) }
            return (PriceInfo(average: avg, low: num("low") > 0 ? num("low") : avg * 0.8, high: num("high") > 0 ? num("high") : avg * 1.25, currency: "USD", source: "Estimate"), cost)
        } catch { return (nil, 0) }
    }

    private static func livePrice(for w: WineIdentity) async -> (PriceInfo?, Double) {
        guard isAvailable, !w.name.isEmpty, !w.producer.isEmpty else { return (PriceInfo.estimate(from: w), 0) }
        let wine = [w.producer, w.name, w.vintage].filter { !$0.isEmpty }.joined(separator: " ")
        let prompt = """
        Find the current average retail price of one 750 ml bottle of this wine: \(wine)\(w.region.isEmpty ? "" : " (" + w.region + ")").
        Prefer Wine-Searcher's "Avg Price (ex-tax)"; if Wine-Searcher has nothing, use CellarTracker's community valuation.
        Use the exact vintage if listed, otherwise the wine across vintages.
        Reply with only one JSON object and nothing else:
        {"average": number, "low": number, "high": number, "currency": "USD", "source": "Wine-Searcher" or "CellarTracker", "url": "page used"}
        Use 0 for numbers you could not find.
        """
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 2000, "thinking": noThinking, "output_config": ["effort": "low"],
            "tools": [["type": "web_search_20250305", "name": "web_search", "max_uses": 2,
                       "allowed_domains": ["wine-searcher.com", "cellartracker.com"]]],
            "messages": [["role": "user", "content": prompt]]
        ]
        do {
            guard var req = claudeRequest(timeout: 60) else { throw RecognizerError.noKey }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (PriceInfo.estimate(from: w), 0) }
            let usage = json["usage"] as? [String: Any] ?? [:]
            let searches = ((usage["server_tool_use"] as? [String: Any])?["web_search_requests"] as? Int) ?? 0
            let cost = Double(usage["input_tokens"] as? Int ?? 0) * 0.10 / 1_000_000
                + Double(usage["output_tokens"] as? Int ?? 0) * 0.50 / 1_000_000
                + Double(searches) * searchUSD
            if (json["stop_reason"] as? String) == "refusal" { return (PriceInfo.estimate(from: w), cost) }
            let text = (json["content"] as? [[String: Any]] ?? [])
                .filter { ($0["type"] as? String) == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
            guard let open = text.lastIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
                  let obj = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any] else {
                return (PriceInfo.estimate(from: w), cost)
            }
            func num(_ k: String) -> Double { (obj[k] as? NSNumber)?.doubleValue ?? 0 }
            let avg = num("average")
            guard avg > 0 else { return (PriceInfo.estimate(from: w), cost) }
            let source = (obj["source"] as? String) ?? "Wine-Searcher"
            return (PriceInfo(average: avg, low: num("low"), high: num("high"),
                              currency: (obj["currency"] as? String) ?? "USD",
                              source: source.localizedCaseInsensitiveContains("cellar") ? "CellarTracker" : "Wine-Searcher",
                              url: obj["url"] as? String), cost)
        } catch {
            return (PriceInfo.estimate(from: w), 0)
        }
    }
}

extension CGImagePropertyOrientation {
    init(_ o: UIImage.Orientation) {
        switch o {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

// MARK: - Gemini reads the label (owner, 2 Dec 2026)

/// Gemini 3.5 Flash-Lite reads a new label in ONE call: the photo, the phone's reading of the label, our shortlist and Google Search,
/// through Jero's worker (/gemini). It replaced Google Vision + Claude's photo reading (label test on 10 photos, tools/label_compare.py:
/// 10/10 right, 2.5 s and 0.14 cent a wine, against 5.1 s and 0.63 cent). Claude stays as the fallback when Gemini gives no answer.
/// The earlier way (Vision first, Claude text + photo, paid web check) is still here behind `useGemini`; notes and results in
/// archive/label-scan-2026-12/.
extension WineRecognizer {
    static let useGemini = true
    /// Labels in another alphabet: the name as printed AND an English line (owner, 3 Dec: Greek labels).
    static let nativeNameRule = "If the producer or the wine's name is printed in a non-Latin script (Greek, Cyrillic, Georgian, "
        + "Armenian, Hebrew, Arabic, Chinese, Japanese, Korean, Thai…), still give producer and name in the Latin spelling the winery "
        + "uses abroad (else a standard transliteration), grapes in their usual English spelling, and add label_name: the producer and "
        + "wine name exactly as printed in that script, and label_english: their English translation (for example label_name "
        + "\"Κτήμα Γεροβασιλείου Μαλαγουζιά\", label_english \"Gerovassiliou Estate, Malagousia\"). For a label printed only in "
        + "Latin letters, label_name and label_english are \"\"."
    static let geminiModel = "gemini-3.5-flash-lite"
    /// Gemini 3.5 Flash-Lite: $0.30 / MTok in, $2.50 / MTok out; Google Search $0.014 a query after Google's free 5,000 a month.
    static let geminiInUSD = 0.30, geminiOutUSD = 2.50, groundingUSD = 0.014

    /// Gemini's reading of this label, or nil (not set up, limit, no answer). Costs are added to the day's allowance.
    static func geminiRead(image: UIImage, lines: [String], web: String? = nil) async -> RecognitionResult? {
        guard AIConsent.granted, !DailyBudget.hardStop, let jpeg = small(image) else { return nil }
        let (short, slips) = await Task.detached(priority: .userInitiated) {
            (PriceBook.shared.shortlist(lines: lines), PriceBook.shared.misreads(lines: lines))
        }.value
        let format = "Identify the wine in this label photo. Search the web only if you need to confirm the producer, the wine's name, "
            + "the vintage, its grapes or its price. Reply with only one JSON object with these keys: found (true or false), producer, "
            + "name, vintage, region, country, style, grapes, grape_percent, tasting_notes, palate, food, price_low, price_high, currency, "
            + "drink_window, fun_fact, confidence, list_pick. grapes, grape_percent, tasting_notes and food are lists; price_low and "
            + "price_high are numbers in US dollars for one 750 ml bottle; vintage is the harvest year printed on the label (\"\" if none). "
            + "Pick a wine from our list only when its producer or its own name is printed on the label; a shared region (Rioja) is not enough. "
            + nativeNameRule
        let label = usefulText(lines).map { "Text read from the label by the phone's camera (may contain errors):\n" + $0 } ?? ""
        let slipText = slips.isEmpty ? "" : "Probable camera misreads: "
            + slips.map { "\($0.key.uppercased()) = \($0.value.uppercased())" }.sorted().joined(separator: ", ")
        // the format first: an older worker cuts the prompt at 6,000 characters, and the shortlist is the part that can go
        let prompt = [format, web ?? "", system, label, slipText, shortlistText(short).trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        let before = DailyBudget.spent
        guard let o = await geminiJSON(prompt: prompt, jpeg: jpeg, search: true, what: "reading the label"),
              var w = geminiIdentity(o) else { return nil }
        // Gemini chose one of our wines: used only if the label supports it, with Gemini's own fun fact, palate, food and window
        if let n = w.listPick, n >= 1, n <= short.count,
           let l = await Task.detached(priority: .userInitiated, operation: { PriceBook.shared.wine(fromPick: short[n - 1], lines: lines) }).value {
            var x = l
            x.funFact = w.funFact; x.palate = w.palate; x.food = w.food
            if (x.drinkWindow ?? "").isEmpty { x.drinkWindow = w.drinkWindow }
            if x.vintage.isEmpty { x.vintage = w.vintage }
            if x.tastingNotes.isEmpty { x.tastingNotes = w.tastingNotes }
            x.listPick = n
            x.labelName = w.labelName; x.labelEnglish = w.labelEnglish
            w = x
            ScanClock.shared.add("Gemini picked from our list (#\(n) of \(short.count))", since: Date())
        }
        var r = RecognitionResult(identity: w, usedImage: true, inputTokens: 0, outputTokens: 0)
        r.extraUSD = max(0, DailyBudget.spent - before)
        return r
    }

    /// One Gemini call through the worker; the JSON object in its answer. `search: false` turns Google Search off (the fun fact,
    /// food and price questions need no search). Its cost goes to the day's allowance and the scan timings.
    /// `daily: false` = not counted in the phone's daily scan allowance (a wine list's price search has its own monthly limit).
    /// `purpose: "menu"`: a wine-list call, counted on the server against the wine-list allowance, not the daily bottle one.
    static func geminiJSON(prompt: String, jpeg: Data? = nil, search: Bool, what: String, daily: Bool = true, purpose: String? = nil) async -> [String: Any]? {
        guard AIConsent.granted, !(daily && DailyBudget.hardStop) else { return nil }
        var body: [String: Any] = ["prompt": prompt, "model": geminiModel, "thinking": ["thinkingLevel": "low"]]
        if let purpose { body["purpose"] = purpose }
        if let jpeg { body["image"] = jpeg.base64EncodedString() }
        if !search { body["search"] = false }
        guard let req = PriceCloud.geminiRequest(body: body),
              let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let cand = (json["candidates"] as? [[String: Any]])?.first ?? [:]
        let parts = ((cand["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        let u = json["usageMetadata"] as? [String: Any] ?? [:]
        let inTok = (u["promptTokenCount"] as? Int) ?? 0
        let outTok = ((u["candidatesTokenCount"] as? Int) ?? 0) + ((u["thoughtsTokenCount"] as? Int) ?? 0)
        let queries = ((cand["groundingMetadata"] as? [String: Any])?["webSearchQueries"] as? [Any])?.count ?? 0
        let cost = Double(inTok) * geminiInUSD / 1e6 + Double(outTok) * geminiOutUSD / 1e6 + Double(queries) * groundingUSD
        if daily { DailyBudget.add(cost) }
        ScanClock.shared.addCost("Gemini (" + what + (queries > 0 ? ", \(queries) Google search\(queries == 1 ? "" : "es"))" : ")"), cost)
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8)) as? [String: Any]
    }

    /// Gemini's answer is not backed by the label: low confidence, or none of the words of its producer and own name (place words
    /// left out) are printed on the label (a label with no readable words backs nothing).
    static func geminiDoubtful(_ w: WineIdentity, lines: [String]) -> Bool {
        if !w.found || w.name.isEmpty && w.producer.isEmpty || w.confidence == "low" { return true }
        // read from the photo in its own alphabet (Greek, Georgian…): the phone's Latin words can't confirm it, and needn't
        if w.labelName != nil { return false }
        let label = PriceBook.tokens(lines.joined(separator: " "))
        let place = PriceBook.tokens(w.region + " " + w.country)
        let core = PriceBook.tokens(w.producer + " " + w.name)
            .subtracting(place).subtracting(LabelMatcher.generic).subtracting(LabelMatcher.noise)
            .subtracting(LabelMatcher.colourWords).filter { $0.count >= 3 && !$0.allSatisfy(\.isNumber) }
        return core.isEmpty ? false : core.isDisjoint(with: label)
    }

    /// Google Lens (through SerpApi, ~1.5 c; owner, 3 Dec: Lens named the drawn Aufricht label at once where Google Vision found
    /// no pages), else Google Vision's web detection (0.35 c), read by Gemini with the photo. Nil when neither finds anything or
    /// Gemini still has no answer. Once per scan.
    static let lensUSD = 0.015
    static func webMatch(image: UIImage, lines: [String]) async -> RecognitionResult? {
        guard !DailyBudget.reached, !webMatchedThisScan, let jpeg = lastPhoto else { return nil }
        webMatchedThisScan = true
        let t = Date()
        // Lens takes at most ~500 KB: a smaller copy when the photo is bigger
        let lensJPEG = jpeg.count < 450_000 ? jpeg : (small(image, maxSide: 800) ?? jpeg)
        if let found = await PriceCloud.lens(jpeg: lensJPEG) {
            DailyBudget.add(lensUSD); ScanClock.shared.addCost("Google Lens (picture search)", lensUSD)
            ScanClock.shared.add("Google Lens: \(found.count) pages", since: t)
            let evidence = "A Google Lens search for this exact photo found these pages. Use them to find who made the wine and what it is, "
                + "but the label's own words win if they disagree:\n" + found.prefix(15).joined(separator: "\n")
            evidenceText = evidence
            if let r = await geminiRead(image: image, lines: lines, web: evidence),
               r.identity.found, !(r.identity.name.isEmpty && r.identity.producer.isEmpty) {
                ScanClock.shared.add("Google Lens + Gemini", since: t)
                var out = r
                out.extraUSD += lensUSD
                return out
            }
            ScanClock.shared.add("Google Lens: Gemini still has no answer", since: t)
            return nil
        }
        ScanClock.shared.add("Google Lens: no answer (not set up, limit or nothing found)", since: t)
        let task = Task { await gatherVision(jpeg) }
        guard let vd = await firstOfVision(task, within: 8) else {
            Task { if await task.value != nil { DailyBudget.add(visionUSD) } }
            return nil
        }
        DailyBudget.add(visionUSD); ScanClock.shared.addCost("Google Vision (picture search)", visionUSD)
        lastVision = vd; evidenceText = vd.evidence
        guard let r = await geminiRead(image: image, lines: lines, web: vd.evidence),
              r.identity.found, !(r.identity.name.isEmpty && r.identity.producer.isEmpty) else {
            ScanClock.shared.add("Picture search: Gemini still has no answer", since: t); return nil
        }
        ScanClock.shared.add("Picture search + Gemini", since: t)
        var out = r
        out.extraUSD += visionUSD
        return out
    }
    static var webMatchedThisScan = false

    /// The fun fact, food, palate, drinking window and place of a wine already named, from Gemini without a search.
    static func geminiFacts(_ about: String) async -> WineIdentity? {
        let format = "Reply with only one JSON object with these keys: found, producer, name, vintage, region, country, style, grapes, "
            + "grape_percent, tasting_notes, palate, food, price_low, price_high, currency, drink_window, fun_fact, confidence. "
            + "grapes, grape_percent, tasting_notes and food are lists; price_low and price_high are numbers in US dollars for one 750 ml bottle. "
            + "Add label_name and label_english when the winery prints its labels in another alphabet (Greek, Georgian, Cyrillic, "
            + "Japanese…) and you are sure how; otherwise leave them \"\"."
        guard let o = await geminiJSON(prompt: format + "\n\n" + system + "\n\nThe wine: " + about, search: false, what: "fun fact & food")
        else { return nil }
        return geminiIdentity(o)
    }

    /// Gemini's JSON as a wine (missing fields empty; numbers written as text are read).
    static func geminiIdentity(_ o: [String: Any]) -> WineIdentity? {
        func s(_ k: String) -> String {
            if let v = o[k] as? String { return v.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = o[k] as? NSNumber { return n.stringValue }
            return ""
        }
        func list(_ k: String) -> [String] {
            ((o[k] as? [Any]) ?? []).compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        func num(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? Double(s(k)) ?? 0 }
        var w = WineIdentity.empty
        w.name = s("name"); w.producer = s("producer")
        guard !(w.name.isEmpty && w.producer.isEmpty) else { return nil }
        w.found = (o["found"] as? Bool) ?? true
        w.region = s("region"); w.country = s("country"); w.vintage = s("vintage")
        if w.vintage.lowercased() == "nv" || Int(w.vintage) == nil { w.vintage = "" }
        let style = Search.fold(s("style"))
        w.style = ["red", "white", "rose", "sparkling", "fortified", "sweet", "orange"].first { style.contains($0) } ?? "red"
        w.grapes = list("grapes")
        let pct = ((o["grape_percent"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue ?? Int(($0 as? String) ?? "") }
        w.grapePercent = pct.count == w.grapes.count && !pct.isEmpty ? pct : nil
        w.tastingNotes = list("tasting_notes"); w.food = list("food"); w.palate = s("palate")
        w.priceLow = num("price_low"); w.priceHigh = num("price_high")
        w.currency = s("currency").isEmpty ? "USD" : s("currency")
        w.confidence = ["high", "medium", "low"].first { s("confidence").lowercased().contains($0) } ?? "medium"
        w.funFact = s("fun_fact")
        let dw = s("drink_window"); w.drinkWindow = dw.isEmpty ? nil : dw
        w.listPick = (o["list_pick"] as? NSNumber)?.intValue
        w.setLabelName(s("label_name"), english: s("label_english"))
        return w
    }

    /// Gemini's answer tidied like Claude's (founding years, standalone year, our list's facts on top) and handed on to `finish`.
    fileprivate static func settled(_ r0: RecognitionResult, lines: [String], sig: String?) async -> RecognitionResult {
        var r = r0
        r.identity = fixCountry(tidy(r.identity), lines: lines)
        let next = Calendar.current.component(.year, from: Date()) + 1
        if let y = Int(r.identity.vintage), y < 1920 || y > next || LabelMatcher.isFoundingYear(r.identity.vintage, lines: lines) {
            r.identity.vintage = LabelMatcher.vintage(lines)
        }
        if let s = LabelMatcher.standaloneYear(lines), r.identity.vintage != s,
           !LabelMatcher.years(lines).vintages.contains(Int(r.identity.vintage) ?? 0) { r.identity.vintage = s }
        r.identity = await Task.detached(priority: .userInitiated) { [id = r.identity] in PriceBook.shared.overlay(withLabelTier(id, lines: lines)) }.value
        r.pending = .read(sig: sig)
        return r
    }
}
