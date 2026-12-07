import SwiftUI
import CloudKit
import CryptoKit

/// iCloud sync, with no account and no sign-in: progress, profile and the journal follow the iCloud account the phone is
/// signed in to (Settings > Sync with iCloud, on by default).
///
/// - Progress, profile details and the avatar: the iCloud key-value store (small and immediate). The two phones' progress is
///   merged field by field, so neither ever goes backwards.
/// - Tastings and cellar bottles with their full-size photos: CloudKit, in the player's private database (one record per
///   tasting or bottle, the photo as an asset; no size cap of our own, it counts against the player's iCloud storage).
///   CloudKit needs the iCloud container `iCloud.com.ralphgeb.jero` in the build (Info.plist `JeroCloudKit` = 1, see
///   build-ios.yml). Builds without it keep the journal in the key-value store as before (text and small pictures).
@Observable
final class Account {
    static let shared = Account()

    /// Settings switch. On by default; turning it on fetches what iCloud has, then sends this phone's data.
    var syncEnabled: Bool = (UserDefaults.standard.object(forKey: "jero.icloudSync") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(syncEnabled, forKey: "jero.icloudSync")
            if syncEnabled && !oldValue { CloudSync.shared.restore() }
        }
    }
    var restoring = false
    /// iCloud brought back the progress of someone who used Jero before (a reinstall or a new phone): the welcome-back pages
    /// show before the app (kept until they are done, so closing the app halfway shows them again).
    var returning: Bool = UserDefaults.standard.bool(forKey: "jero.returning") {
        didSet { UserDefaults.standard.set(returning, forKey: "jero.returning") }
    }
    var lastSync: Date? = UserDefaults.standard.object(forKey: "jero.lastSync") as? Date
    /// True when the phone is signed in to iCloud (otherwise nothing can sync, whatever the switch says).
    var iCloudAvailable: Bool { FileManager.default.ubiquityIdentityToken != nil }
    /// Kept for the call sites that ask whether syncing is on.
    var signedIn: Bool { syncEnabled }

    private init() {
        // Sign in with Apple is gone: forget the identifiers earlier versions stored
        for k in ["jero.appleUserID", "jero.appleEmail"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    func markSynced() {
        lastSync = Date()
        UserDefaults.standard.set(lastSync, forKey: "jero.lastSync")
    }

    /// Settings > Erase all my data: everything on this phone and in iCloud. The app then starts again from the welcome screen.
    @MainActor
    func eraseEverything(progress: GameProgress, journal: JournalStore) async {
        await CloudSync.shared.eraseCloud()
        journal.cellar = []
        journal.entries = []
        try? FileManager.default.removeItem(at: JournalStore.photoDir)
        let d = UserDefaults.standard
        for (k, _) in d.dictionaryRepresentation() where k.hasPrefix("jero.") || k.hasPrefix("jeroboam.") {
            if k == Plus.key || k == Plus.storeKey { continue }   // a paid subscription is the App Store's to end, not ours
            d.removeObject(forKey: k)
        }
        lastSync = nil
        returning = false
        syncEnabled = true
        progress.data = ProgressData()
    }
}

/// The key-value half of iCloud sync (progress, profile, avatar; the journal too when CloudKit is not in the build),
/// and the switchboard for the CloudKit half (`JournalCloud`).
final class CloudSync {
    static let shared = CloudSync()
    private let kv = NSUbiquitousKeyValueStore.default
    private weak var progress: GameProgress?
    private weak var journal: JournalStore?
    private let profileKeys = ["jero.name", "jero.ageRange", "jero.experience", "jero.country", "jero.favorite"]
    private var pushWork: DispatchWorkItem?
    private var merging = false

    func start(_ progress: GameProgress, _ journal: JournalStore) {
        self.progress = progress
        self.journal = journal
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: kv, queue: .main) { [weak self] _ in
            self?.pull()
        }
        Task { @MainActor in JournalCloud.shared.journal = journal }
        // a new phone (or a reinstall) looks for its progress first: iCloud can take a few seconds to hand it over
        if !progress.data.onboarded && enabled { restore() } else { kv.synchronize(); pull(); syncJournal() }
    }

    var enabled: Bool { Account.shared.syncEnabled }

    /// Fetch what iCloud has first (it can take a few seconds on a new phone), send this phone's data only afterwards.
    func restore() {
        guard enabled else { return }
        Account.shared.restoring = true
        kv.synchronize()
        pull()
        syncJournal()
        for delay in [1.5, 4.0, 8.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.kv.synchronize(); self?.pull() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.pull(); Account.shared.restoring = false; self?.pushAll()
        }
    }

    func syncNow() { kv.synchronize(); pull(); pushAll() }

    /// Settings > Sync now: everything, including the CloudKit journal, and returns when it is done.
    @MainActor
    func syncNowAndWait() async {
        syncNow()
        if JournalCloud.configured { await JournalCloud.shared.syncAndWait() }
        Account.shared.markSynced()
    }

    func pushProgress(_ raw: Data) { schedulePush() }
    func profileChanged() { schedulePush() }
    func journalChanged() { schedulePush() }

    private func schedulePush() {
        guard enabled, !merging, !Account.shared.restoring else { return }
        pushWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.pushAll() }
        pushWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    private func syncJournal() {
        guard enabled, JournalCloud.configured else { return }
        Task { @MainActor in JournalCloud.shared.sync() }
    }

    private func isBlank(_ d: ProgressData) -> Bool { !d.onboarded && d.xp == 0 && d.lessons.isEmpty }

    private func encoded(_ d: ProgressData) -> Data? {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        return try? e.encode(d)
    }

    func pushAll() {
        guard enabled, !merging else { return }
        if let p = progress, !isBlank(p.data) {
            // never overwrite the other phone's progress: send the union of both
            let remote = kv.data(forKey: "progress").flatMap { try? JSONDecoder().decode(ProgressData.self, from: $0) }
            let merged = remote.map { ProgressData.merged(local: p.data, remote: $0) } ?? p.data
            if let raw = encoded(merged) { kv.set(raw, forKey: "progress") }
        }
        var profile: [String: String] = [:]
        for k in profileKeys { if let v = UserDefaults.standard.string(forKey: k), !v.isEmpty { profile[k] = v } }
        if !profile.isEmpty { kv.set(profile, forKey: "profile") }
        if let img = UserProfile.photo(), let small = Self.thumbnail(img) { kv.set(small, forKey: "avatar") }
        if let j = journal, j.persist, !JournalCloud.working {
            // until CloudKit has synced once (or in builds without it) the journal also travels in the key-value store
            // (1 MB in all, bottles with small pictures), so nothing stops syncing while the switch-over happens
            // the pictures are made off the main thread (decoding label photos there froze the app)
            let entries = j.entries.map { e -> JournalEntry in var c = e; c.photo = nil; c.notePhotos = nil; c.cellarCopy?.thumb = nil; return c }
            let bottles = j.cellar
            let kv = self.kv
            Task.detached(priority: .utility) {
                if let d = try? JSONEncoder().encode(entries), d.count < 400_000 { kv.set(d, forKey: "journal") }
                // one small decode per photo, then smaller sizes until the list fits
                let sources = Dictionary(bottles.compactMap { b in JournalStore.downsampled(b.photo, maxPixel: 720).map { (b.id, $0) } },
                                         uniquingKeysWith: { a, _ in a })
                for (w, h, q) in [(288, 360, 0.6), (192, 240, 0.58), (144, 180, 0.55), (96, 120, 0.55)] as [(CGFloat, CGFloat, CGFloat)] {
                    let cellar = bottles.map { b -> CellarBottle in
                        var c = b
                        if let img = sources[b.id] { c.thumb = CloudSync.bottleThumb(img, w: w, h: h, quality: q) }
                        c.photo = nil
                        return c
                    }
                    if let d = try? JSONEncoder().encode(cellar), d.count < 600_000 { kv.set(d, forKey: "cellar"); break }
                }
                kv.synchronize()
            }
        }
        kv.set(Array(Self.deleted), forKey: "deleted")
        kv.synchronize()
        syncJournal()
        Account.shared.markSynced()
    }

    // ids of tastings and bottles deleted on this phone, so they are not brought back by the merge
    static var deleted: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "jero.deletedIDs") ?? []) }
        set { UserDefaults.standard.set(Array(newValue.suffix(500)), forKey: "jero.deletedIDs") }
    }
    func noteDeleted(_ id: UUID) { Self.deleted.insert(id.uuidString); schedulePush() }
    /// A record that is not a tasting or bottle (a wine list) was deleted on this phone.
    func noteDeletedRecord(_ name: String) { Self.deleted.insert(name); schedulePush() }

    private func pull() {
        guard enabled else { return }
        merging = true
        defer { merging = false }
        if let p = progress, let raw = kv.data(forKey: "progress"), let remote = try? JSONDecoder().decode(ProgressData.self, from: raw) {
            let merged = ProgressData.merged(local: p.data, remote: remote)
            // someone coming back: welcome them before the app opens (set before the progress, which would open it)
            if !p.data.onboarded && remote.onboarded { Account.shared.returning = true; Account.shared.restoring = false }
            if encoded(merged) != encoded(p.data) { p.data = merged }
        }
        if let profile = kv.dictionary(forKey: "profile") as? [String: String] {
            for (k, v) in profile where (UserDefaults.standard.string(forKey: k) ?? "").isEmpty { UserDefaults.standard.set(v, forKey: k) }
            if let n = profile["jero.name"], let p = progress, p.data.name.isEmpty { p.data.name = n }
        }
        if UserProfile.photo() == nil, let data = kv.data(forKey: "avatar"), let img = UIImage(data: data) {
            UserProfile.savePhoto(img)
            UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "jero.avatarVersion") + 1, forKey: "jero.avatarVersion")
        }
        let gone = Self.deleted.union((kv.array(forKey: "deleted") as? [String]) ?? [])
        Self.deleted = gone
        // the journal from the key-value store: builds without CloudKit, and older versions' data on the way to CloudKit
        if let j = journal, j.persist {
            if let raw = kv.data(forKey: "journal"), let remote = try? JSONDecoder().decode([JournalEntry].self, from: raw) {
                let have = Set(j.entries.map(\.id))
                let add = remote.filter { !have.contains($0.id) && !gone.contains($0.id.uuidString) }
                if !add.isEmpty { j.entries = (j.entries + add).sorted { $0.date > $1.date } }
            }
            if let raw = kv.data(forKey: "cellar"), let remote = try? JSONDecoder().decode([CellarBottle].self, from: raw) {
                let have = Set(j.cellar.map(\.id))
                // restore each bottle's picture from its small iCloud copy
                func withPhoto(_ b: CellarBottle) -> CellarBottle {
                    var c = b
                    if let t = b.thumb, let img = UIImage(data: t) { c.photo = j.savePhoto(img, id: b.id) }
                    c.thumb = nil
                    return c
                }
                let add = remote.filter { !have.contains($0.id) && !gone.contains($0.id.uuidString) }.map(withPhoto)
                if !add.isEmpty { j.cellar = (j.cellar + add).sorted { $0.added > $1.added } }
                // a bottle already here without a picture gets it from iCloud
                for r in remote where r.thumb != nil {
                    if let i = j.cellar.firstIndex(where: { $0.id == r.id }), j.cellar[i].photo == nil { j.cellar[i].photo = withPhoto(r).photo }
                }
            }
        }
        Account.shared.markSynced()
    }

    /// Erase all my data: the key-value store and the CloudKit journal.
    @MainActor
    func eraseCloud() async {
        for k in ["progress", "profile", "avatar", "journal", "cellar", "deleted"] { kv.removeObject(forKey: k) }
        kv.synchronize()
        if JournalCloud.configured { await JournalCloud.shared.eraseAll() }
    }

    /// A small portrait picture of a bottle (key-value store fallback only).
    static func bottleThumb(_ image: UIImage, w: CGFloat = 288, h: CGFloat = 360, quality: CGFloat = 0.6) -> Data? {
        let size = CGSize(width: w, height: h)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let s = max(w / image.size.width, h / image.size.height)
        let drawn = CGSize(width: image.size.width * s, height: image.size.height * s)
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            image.draw(in: CGRect(x: (w - drawn.width) / 2, y: (h - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
        return img.jpegData(compressionQuality: quality)
    }

    static func thumbnail(_ image: UIImage) -> Data? {
        let side: CGFloat = 600
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return img.jpegData(compressionQuality: 0.7)
    }
}

/// Tastings and cellar bottles in CloudKit (the player's private database, zone "Journal"): one record per tasting
/// ("Tasting") or bottle ("Bottle"), the JSON in `payload`, the full-size photo as the `photo` asset.
/// Only what changed since the last sync goes up; edits and deletions made on another phone come down.
@MainActor
final class JournalCloud {
    static let shared = JournalCloud()
    static let containerID = "iCloud.com.ralphgeb.jero"
    /// The build has the iCloud container (set together with its entitlement in build-ios.yml).
    nonisolated static var configured: Bool { (Bundle.main.object(forInfoDictionaryKey: "JeroCloudKit") as? String) == "1" }
    /// CloudKit has completed a sync on this phone (its record types exist in the container's production schema).
    nonisolated static var working: Bool { configured && UserDefaults.standard.bool(forKey: "jero.ck.ok") }

    weak var journal: JournalStore?
    private var running = false
    private var again = false
    /// What the last pass did, for the TestFlight section of Settings ("iCloud photos: …").
    nonisolated static var status: String {
        let d = UserDefaults.standard
        guard configured else { return "not in this build" }
        guard let t = d.string(forKey: "jero.ck.status") else { return "not synced yet" }
        let when = (d.object(forKey: "jero.ck.statusAt") as? Date).map { " (" + $0.formatted(date: .omitted, time: .shortened) + ")" } ?? ""
        return t + when
    }
    private func note(_ t: String) {
        UserDefaults.standard.set(t, forKey: "jero.ck.status"); UserDefaults.standard.set(Date(), forKey: "jero.ck.statusAt")
    }
    private var refused: (count: Int, first: String?) = (0, nil)

    /// After a failed pass (offline, schema not deployed, iCloud full) automatic syncs wait a while; Sync now still tries.
    private var failedAt: Date?
    private lazy var container = CKContainer(identifier: Self.containerID)
    private var db: CKDatabase { container.privateCloudDatabase }
    private let zoneID = CKRecordZone.ID(zoneName: "Journal", ownerName: CKCurrentUserDefaultName)

    // a fingerprint of what was last sent (or received) for each record, so unchanged tastings and bottles stay put
    private var sent: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "jero.ck.sent") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "jero.ck.sent") }
    }
    private var deletedSent: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "jero.ck.deletedSent") ?? []) }
        set { UserDefaults.standard.set(Array(newValue.suffix(1000)), forKey: "jero.ck.deletedSent") }
    }
    private var zoneReady: Bool {
        get { UserDefaults.standard.bool(forKey: "jero.ck.zone") }
        set { UserDefaults.standard.set(newValue, forKey: "jero.ck.zone") }
    }
    private var token: CKServerChangeToken? {
        get {
            guard let d = UserDefaults.standard.data(forKey: "jero.ck.token") else { return nil }
            return try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: d)
        }
        set {
            if let t = newValue, let d = try? NSKeyedArchiver.archivedData(withRootObject: t, requiringSecureCoding: true) {
                UserDefaults.standard.set(d, forKey: "jero.ck.token")
            } else {
                UserDefaults.standard.removeObject(forKey: "jero.ck.token")
            }
        }
    }

    /// Runs one sync (pull, then push); calls made while one is running are folded into one more pass.
    func sync() {
        guard Self.configured, Account.shared.syncEnabled else { return }
        if running { again = true; return }
        if let f = failedAt, Date().timeIntervalSince(f) < 600 { return }
        running = true
        Task {
            await run()
            running = false
            if again { again = false; sync() }
        }
    }

    /// One full pass now (Sync now in Settings waits for it).
    func syncAndWait() async {
        guard Self.configured, Account.shared.syncEnabled, !running else { return }
        running = true
        await run()
        running = false
    }

    private func run() async {
        guard let j = journal, j.persist else { return }
        do {
            guard try await container.accountStatus() == .available else { note("iCloud account not available"); return }
            refused = (0, nil)
            if !zoneReady {
                _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
                zoneReady = true
            }
            try await pull(j)
            try await push(j)
            failedAt = nil
            note(refused.count == 0 ? "OK" : "\(refused.count) refused: " + (refused.first ?? "?"))
            UserDefaults.standard.set(true, forKey: "jero.ck.ok")
            Account.shared.markSynced()
        } catch let e as CKError where e.code == .changeTokenExpired {
            token = nil
        } catch let e as CKError where e.code == .zoneNotFound || e.code == .userDeletedZone {
            // the zone went away (erased on another phone): start clean, everything goes up again next time
            zoneReady = false; token = nil; sent = [:]
        } catch {
            // offline, iCloud full, throttled, record types not in production yet: try again in a while
            failedAt = Date()
            note("failed: " + Self.describe(error))
        }
    }

    private static func describe(_ e: Error) -> String {
        if let ck = e as? CKError {
            return "CKError \(ck.code.rawValue) " + (ck.userInfo[NSLocalizedDescriptionKey] as? String ?? ck.localizedDescription)
        }
        return e.localizedDescription
    }

    private static func fingerprint(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e }()
    /// The record holding the scan list (never a real bottle's id: those are UUIDs).
    static let scanListID = "scan-history"

    private func payload(_ e: JournalEntry) -> Data? { try? Self.encoder.encode(e) }
    private func payload(_ b: CellarBottle) -> Data? { var c = b; c.thumb = nil; return try? Self.encoder.encode(c) }

    // MARK: Down

    private func pull(_ j: JournalStore) async throws {
        // first everything that changed in iCloud (this waits on the network)...
        var incoming: [CKRecord] = []
        var removed: [String] = []
        var more = true
        while more {
            let r = try await db.recordZoneChanges(inZoneWith: zoneID, since: token)
            for (_, result) in r.modificationResultsByID {
                if case .success(let m) = result { incoming.append(m.record) }
            }
            removed += r.deletions.map { $0.recordID.recordName }
            token = r.changeToken
            more = r.moreComing
        }
        // ...then applied in one go to the journal as it is NOW: other launch work (the key-value restore, price updates)
        // may have changed it while we waited, and a copy taken before the wait would undo their changes
        var entries = j.entries, cellar = j.cellar
        var changed = false
        var sentNow = sent
        let gone = CloudSync.deleted
        for rec in incoming {
            guard let data = rec["payload"] as? Data else { continue }
            let rid = rec.recordID.recordName
            // the scan list ("See all previously scanned wines"): its file comes down and is merged into the phone's list
            if rid == Self.scanListID {
                if let url = (rec["photo"] as? CKAsset)?.fileURL, let file = try? Data(contentsOf: url) {
                    await Task.detached(priority: .utility) { WineDB.shared.merge(backup: file) }.value
                    sentNow[rid] = Self.fingerprint(file)
                }
                continue
            }
            if gone.contains(rid) { continue }
            // a wine list with its page photos (Scan a wine list)
            if rid.hasPrefix(MenuStore.recordPrefix) {
                if let url = (rec["photo"] as? CKAsset)?.fileURL, let file = try? Data(contentsOf: url) {
                    if let scan = MenuStore.shared.restore(file: file), let meta = try? Self.encoder.encode(scan) {
                        sentNow[rid] = Self.fingerprint(meta)
                    }
                }
                continue
            }
            let fp = Self.fingerprint(data)
            let asset = rec["photo"] as? CKAsset
            if rec.recordType == "Tasting", var e = try? JSONDecoder().decode(JournalEntry.self, from: data) {
                e.photo = Self.keepPhoto(asset, name: e.photo, id: e.id)
                if let i = entries.firstIndex(where: { $0.id == e.id }) {
                    // take the other phone's edit unless this phone changed the tasting since the last sync
                    let local = payload(entries[i]).map(Self.fingerprint)
                    if local == sentNow[rid], local != fp { entries[i] = e; changed = true }
                } else {
                    entries.append(e); changed = true
                }
                sentNow[rid] = fp
            } else if rec.recordType == "Bottle", var b = try? JSONDecoder().decode(CellarBottle.self, from: data) {
                b.photo = Self.keepPhoto(asset, name: b.photo, id: b.id)
                if let i = cellar.firstIndex(where: { $0.id == b.id }) {
                    let local = payload(cellar[i]).map(Self.fingerprint)
                    if local == sentNow[rid], local != fp { cellar[i] = b; changed = true }
                    else if cellar[i].photo == nil, b.photo != nil { cellar[i].photo = b.photo; changed = true }
                } else {
                    cellar.append(b); changed = true
                }
                sentNow[rid] = fp
            }
        }
        for rid in removed {
            let before = entries.count + cellar.count
            entries.removeAll { $0.id.uuidString == rid }
            cellar.removeAll { $0.id.uuidString == rid }
            if rid.hasPrefix(MenuStore.recordPrefix) { MenuStore.shared.removeFromCloud(rid) }
            if entries.count + cellar.count != before { changed = true }
            sentNow[rid] = nil
        }
        sent = sentNow
        if changed {
            // one assignment each, so the store saves once
            j.entries = entries.sorted { $0.date > $1.date }
            j.cellar = cellar.sorted { $0.added > $1.added }
        }
    }

    /// The downloaded photo is copied next to the others (a bigger copy replaces a small one from an older version).
    private static func keepPhoto(_ asset: CKAsset?, name: String?, id: UUID) -> String? {
        guard let src = asset?.fileURL else { return name }
        let file = name ?? (id.uuidString + ".jpg")
        let dest = JournalStore.photoDir.appendingPathComponent(file)
        let fm = FileManager.default
        let newSize = (try? fm.attributesOfItem(atPath: src.path)[.size] as? Int) ?? 0
        let oldSize = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? -1
        if newSize > oldSize {
            try? fm.removeItem(at: dest)
            try? fm.copyItem(at: src, to: dest)
            JournalStore.forgetThumbnail(file)
        }
        return file
    }

    // MARK: Up

    private func push(_ j: JournalStore) async throws {
        var records: [CKRecord] = []
        var prints: [String: String] = [:]
        let sentNow = sent
        // what changed since the last sync (cheap), then its photos made ready off the main thread
        var changes: [(type: String, rid: String, data: Data, fp: String, photo: String?)] = []
        func add(type: String, id: UUID, data: Data?, photo: String?) {
            guard let data else { return }
            let rid = id.uuidString
            let fp = Self.fingerprint(data)
            if sentNow[rid] == fp { return }
            changes.append((type, rid, data, fp, photo))
        }
        for e in j.entries { add(type: "Tasting", id: e.id, data: payload(e), photo: e.photo) }
        for b in j.cellar { add(type: "Bottle", id: b.id, data: payload(b), photo: b.photo) }
        // the scan list rides along as one record of the Bottle type (no new record type to set up in CloudKit), its whole
        // list in the photo field as a file; only when it changed
        var scanList: CKRecord? = nil
        var scanListFP: String? = nil
        if let list = await Task.detached(priority: .utility, operation: { WineDB.shared.backupData() }).value {
            let fp = Self.fingerprint(list)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("jero-scan-list.json")
            if sentNow[Self.scanListID] != fp, (try? list.write(to: file, options: .atomic)) != nil {
                let rec = CKRecord(recordType: "Bottle", recordID: CKRecord.ID(recordName: Self.scanListID, zoneID: zoneID))
                rec["payload"] = Data("{\"jeroScanList\":1}".utf8)
                rec["photo"] = CKAsset(fileURL: file)
                scanList = rec; scanListFP = fp
            }
        }
        // wine lists: one record each (the Bottle type again), the list and its readable page photos in one file
        var listRecords: [CKRecord] = []
        for scan in MenuStore.shared.scans {
            let rid = MenuStore.recordName(scan.id)
            guard let meta = try? Self.encoder.encode(scan) else { continue }
            let fp = Self.fingerprint(meta)
            if sentNow[rid] == fp || CloudSync.deleted.contains(rid) { continue }
            guard let made = await Task.detached(priority: .utility, operation: { MenuStore.backupFile(scan) }).value else { continue }
            let rec = CKRecord(recordType: "Bottle", recordID: CKRecord.ID(recordName: rid, zoneID: zoneID))
            rec["payload"] = Data("{\"jeroWineList\":1}".utf8)
            rec["photo"] = CKAsset(fileURL: made.url)
            listRecords.append(rec)
            prints[rid] = fp
        }
        let names = Set(changes.compactMap { $0.photo })
        let files: [String: URL] = await Task.detached(priority: .utility) {
            var out: [String: URL] = [:]
            for n in names { if let u = JournalCloud.uploadCopy(of: n) { out[n] = u } }
            return out
        }.value
        for c in changes {
            let rec = CKRecord(recordType: c.type, recordID: CKRecord.ID(recordName: c.rid, zoneID: zoneID))
            rec["payload"] = c.data
            if let p = c.photo, let url = files[p] { rec["photo"] = CKAsset(fileURL: url) }
            records.append(rec)
            prints[c.rid] = c.fp
        }
        if let rec = scanList, let fp = scanListFP { records.append(rec); prints[Self.scanListID] = fp }
        records += listRecords
        let toDelete = CloudSync.deleted.subtracting(deletedSent).map { CKRecord.ID(recordName: $0, zoneID: zoneID) }
        guard !records.isEmpty || !toDelete.isEmpty else { return }

        var sentAfter = sentNow
        var deletedAfter = deletedSent
        // small batches: each request carries photos, and CloudKit limits the size of one request
        var retry: [CKRecord] = []   // "Atomic failure" (CKError 22): refused only because another record of its batch was
        var start = 0
        while start < max(records.count, toDelete.count) {
            let saves = Array(records[min(start, records.count)..<min(start + 50, records.count)])
            let dels = Array(toDelete[min(start, toDelete.count)..<min(start + 50, toDelete.count)])
            let r = try await db.modifyRecords(saving: saves, deleting: dels, savePolicy: .allKeys, atomically: false)
            for (id, result) in r.saveResults {
                switch result {
                case .success: sentAfter[id.recordName] = prints[id.recordName]
                case .failure(let e):
                    if (e as? CKError)?.code == .batchRequestFailed, let rec = saves.first(where: { $0.recordID == id }) { retry.append(rec) }
                    else { refused.count += 1; if refused.first == nil { refused.first = Self.describe(e) } }
                }
            }
            for (id, result) in r.deleteResults {
                switch result {
                case .success: deletedAfter.insert(id.recordName); sentAfter[id.recordName] = nil
                case .failure(let e): if (e as? CKError)?.code == .unknownItem { deletedAfter.insert(id.recordName) }
                }
            }
            start += 50
        }
        // the refused-for-company records go one by one: the good ones are saved, and the one with a real problem names it
        for rec in retry {
            let r = try await db.modifyRecords(saving: [rec], deleting: [], savePolicy: .allKeys, atomically: false)
            for (id, result) in r.saveResults {
                switch result {
                case .success: sentAfter[id.recordName] = prints[id.recordName]
                case .failure(let e): refused.count += 1; if refused.first == nil { refused.first = Self.describe(e) + " [" + id.recordName.prefix(8) + "]" }
                }
            }
        }
        sent = sentAfter
        deletedSent = deletedAfter
    }

    /// The photo file to send: the phone's own copy when it is 1 MB or less, else a smaller copy (1,600 px, stepped down
    /// in quality until it fits) kept in the caches folder and reused while the photo is unchanged. Runs off the main thread.
    nonisolated static func uploadCopy(of name: String) -> URL? {
        let url = JournalStore.photoDir.appendingPathComponent(name)
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attrs[.size] as? Int) ?? 0
        if size <= 1_000_000 { return url }
        let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("icloud-upload", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent(name)
        // already made from this version of the photo
        if let made = (try? fm.attributesOfItem(atPath: out.path))?[.modificationDate] as? Date,
           let changed = attrs[.modificationDate] as? Date, made >= changed { return out }
        guard let image = JournalStore.downsampled(name, maxPixel: 1600) else { return url }
        for q in [0.75, 0.65, 0.55, 0.45] as [CGFloat] {
            if let d = image.jpegData(compressionQuality: q), d.count <= 1_000_000 || q == 0.45 {
                try? d.write(to: out, options: .atomic)
                return out
            }
        }
        return url
    }

    /// Erase all my data: the whole zone goes; on the next sync it is created again, empty.
    func eraseAll() async {
        _ = try? await db.modifyRecordZones(saving: [], deleting: [zoneID])
        UserDefaults.standard.removeObject(forKey: "jero.ck.ok")
        zoneReady = false
        token = nil
        sent = [:]
        deletedSent = []
    }
}

/// Settings card: iCloud sync on or off, when it last ran, and erasing everything.
struct AccountCard: View {
    @State private var account = Account.shared
    @Environment(GameProgress.self) private var progress
    @Environment(JournalStore.self) private var journal
    @State private var confirmErase = false
    @State private var erasing = false
    @State private var syncing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // iCloud sync stays here; the AI and photo switches live in Settings > Privacy (owner, 2 Dec)
            row(account.syncEnabled ? "checkmark.icloud" : "icloud.slash", "Sync with iCloud", status, $account.syncEnabled)
            Hairline().padding(.bottom, 12)
            HStack(spacing: 10) {
                if account.syncEnabled {
                    Button {
                        guard !syncing else { return }
                        Haptics.tap()
                        syncing = true
                        Task {
                            let start = Date()
                            await CloudSync.shared.syncNowAndWait()
                            // long enough to see the arrows turn, even when there was nothing to send
                            let left = 1.0 - Date().timeIntervalSince(start)
                            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
                            syncing = false
                            Haptics.success()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .rotationEffect(.degrees(syncing ? 360 : 0))
                                .animation(syncing ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .easeOut(duration: 0.2), value: syncing)
                            Text(syncing ? "Syncing…" : "Sync now")
                        }
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 9).background(Capsule().fill(Palette.wineSoft)).foregroundStyle(Palette.wine)
                    }
                    .accessibilityLabel(syncing ? "Syncing" : "Sync now")
                }
                Button(role: .destructive) { confirmErase = true } label: {
                    Text(erasing ? "Erasing…" : "Erase all my data").font(.jero(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 9).background(Capsule().fill(Palette.cardAlt)).foregroundStyle(Palette.wrong)
                }
                .disabled(erasing)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.bottom, 14)
        .alert("Erase all your data?", isPresented: $confirmErase) {
            Button("Cancel", role: .cancel) {}
            Button("Erase everything", role: .destructive) {
                erasing = true
                Task { await account.eraseEverything(progress: progress, journal: journal); erasing = false }
            }
        } message: {
            Text(Plus.shared.active || !journal.entries.isEmpty
                 ? "This deletes all your progress, your streak and your whole cellar and tastings, on this iPhone and in iCloud. It can't be undone. Your Jero Plus subscription isn't cancelled: manage it in Settings. Are you sure?"
                 : "This deletes all your progress and your streak, on this iPhone and in iCloud. It can't be undone. Are you sure?")
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String, _ on: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(Palette.wine).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.jero(size: 16)).foregroundStyle(Palette.ink)
                Text(detail).font(.jero(size: 12.5)).foregroundStyle(Palette.inkSoft).lineLimit(1).minimumScaleFactor(0.85)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: on).labelsHidden().tint(Palette.wine)
        }
        .padding(.vertical, 11)
    }

    private var status: String {
        if !account.syncEnabled { return "Off: everything stays on this iPhone" }
        if !account.iCloudAvailable { return "Sign in to iCloud to keep your progress" }
        if account.restoring { return "Restoring your progress…" }
        if let d = account.lastSync {
            if Date().timeIntervalSince(d) < 60 { return "Synced just now" }
            return "Last synced " + d.formatted(date: .abbreviated, time: .shortened)
        }
        return "Progress, tastings and cellar"
    }
}


/// Settings > Privacy: the two switches that used to sit in About you (owner, 2 Dec 2026), with the privacy policy.
struct PrivacySettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("jero.sharePhotos") private var sharePhotos = true
    @AppStorage(AIConsent.key) private var aiAllowed = true
    @AppStorage(Usage.settingKey) private var shareUsage = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    GroupCard {
                        VStack(alignment: .leading, spacing: 0) {
                            row("sparkles", "Identify wines with AI",
                                "Label photos and text are read by Google Gemini and Anthropic Claude to name the wine. Nothing about you is sent.",
                                $aiAllowed)
                            Hairline()
                            row("photo.on.rectangle", "Share label and wine-list photos",
                                "Anonymous photos of labels and restaurant wine lists help the next person's scan.", $sharePhotos)
                            Hairline()
                            row("chart.bar", "Share how you use Jero",
                                "Anonymous: time in the app, which tabs and features you use, and your country. Nothing about you.", $shareUsage)
                        }
                        .padding(.horizontal, 14)
                    }
                    Link(destination: PlusSheet.privacyURL) {
                        HStack(spacing: 6) {
                            Text("Privacy policy").font(.jero(size: 15, weight: .semibold))
                            Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(Palette.wine).padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .background(Palette.paper.ignoresSafeArea())
            .navigationTitle("Privacy").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String, _ on: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(Palette.wine).frame(width: 22).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.jero(size: 16)).foregroundStyle(Palette.ink)
                Text(detail).font(.jero(size: 12.5)).foregroundStyle(Palette.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: on).labelsHidden().tint(Palette.wine)
        }
        .padding(.vertical, 12)
    }
}
