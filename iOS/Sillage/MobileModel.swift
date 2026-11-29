import SwiftUI
import UserNotifications
import SillageCore

@MainActor
final class MobileModel: ObservableObject {
    @Published var entries: [Entry] = []
    @Published var series: [Series] = []
    @Published var goals: [Goal] = []
    @Published var day = Date()
    @Published var now = Date()
    @Published var editor: Entry?
    @Published var saveError: String?
    @Published var pairingError: String?
    /// Un code d'appairage reçu (QR, lien) : rien n'est relié sans la confirmation de l'utilisateur.
    @Published var pendingPairing: PairingCode?
    @Published var showSettings = false

    let store: Store
    private(set) var sync: SyncEngine!
    private var timer: Timer?
    private var syncObserver: Any?

    init() {
        let env = ProcessInfo.processInfo.environment
        if let path = env["SILLAGE_DATA"] {
            store = Store(url: URL(fileURLWithPath: path))
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            store = Store(url: base.appendingPathComponent("Sillage/data.json"))
        }
        let loaded = store.load()
        entries = loaded.entries; series = loaded.series; goals = loaded.goals
        let folder = store.url.deletingLastPathComponent()
        let secrets: SecretStore = env["SILLAGE_DATA"] != nil ? FileSecretStore(url: folder.appendingPathComponent("sync.secret")) : KeychainSecretStore()
        sync = SyncEngine(fileURL: folder.appendingPathComponent("sync.json"), secrets: secrets,
                          getDoc: { [weak self] in SyncDoc(entries: self?.entries ?? [], series: self?.series ?? [], goals: self?.goals ?? []) },
                          setDoc: { [weak self] doc in self?.applyRemote(doc) })
        syncObserver = sync.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        if Series.topUp(&series, entries: &entries, now: Date(), excluding: sync.tombstoneIDs) { persist() }
        sync.start()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    // MARK: Enregistrement

    private func applyRemote(_ doc: SyncDoc) {
        entries = doc.entries; series = doc.series; goals = doc.goals
        Series.topUp(&series, entries: &entries, now: Date(), excluding: sync.tombstoneIDs)
        persist()
    }

    private func persist() {
        if let stamped = sync.track(SyncDoc(entries: entries, series: series, goals: goals)) {
            entries = stamped.entries; series = stamped.series; goals = stamped.goals
        }
        do { try store.save(entries, series: series, goals: goals) } catch { saveError = error.localizedDescription }
        Reminders.reschedule(entries, now: Date())
    }

    private func commit(_ change: () -> Void) { change(); persist() }

    /// Appelé quand l'app revient au premier plan : on rattrape tout de suite ce qui a changé sur l'autre appareil.
    func didBecomeActive() {
        now = Date()
        sync.schedule(delay: 0)
    }

    // MARK: Actions

    func start(title: String, category: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        now = Date()
        commit { entries = Actions.startTask(entries, title: t, category: category, now: now, stopRunning: stopRunningOnStart) }
        day = Date()
    }

    var stopRunningOnStart: Bool { UserDefaults.standard.object(forKey: "stopRunningOnStart") as? Bool ?? true }

    func arrive(at planned: Entry) {
        now = Date()
        commit { entries = Actions.arrive(entries, at: planned.id, now: now, stopRunning: stopRunningOnStart) }
        day = Date()
    }

    func stop(_ id: UUID) {
        now = Date()
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        commit { entries[i].end = max(now, entries[i].start) }
    }

    func save(_ entry: Entry) {
        commit {
            if let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i] = entry } else { entries.append(entry) }
        }
    }

    func delete(_ id: UUID) { commit { entries.removeAll { $0.id == id } } }

    func newEntry(kind: EntryKind) -> Entry {
        let cal = Calendar.current
        if kind == .planned {
            let base = cal.date(bySettingHour: 10, minute: 0, second: 0, of: day) ?? day
            return Entry(title: "", category: "Santé", kind: .planned, start: base, end: base.addingTimeInterval(3600))
        }
        let end = cal.isDateInToday(day) ? now : (cal.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day)
        return Entry(title: "", category: "Repas", kind: .actual, start: end.addingTimeInterval(-3600), end: end)
    }

    // MARK: Lecture

    var dayEntries: [Entry] { DayLogic.entries(entries, on: day, now: now) }
    var running: [Entry] { entries.filter { $0.kind == .actual && $0.isRunning }.sorted { $0.start < $1.start } }
    var recents: [TaskRef] { Recents.recent(entries, now: now) }
    var totals: [(category: String, duration: TimeInterval)] { DayLogic.totals(entries, on: day, now: now, shared: true) }

    // MARK: Appairage

    /// Un lien ou un QR code peut venir de n'importe qui : on demande confirmation avant de relier (le serveur
    /// désigné recevrait les données, chiffrées avec la clé du code).
    func requestPairing(_ text: String) {
        pairingError = nil
        guard let code = PairingCode(urlString: text) else {
            pairingError = "Ce code n'est pas un code d'appairage Sillage valide."; return
        }
        pendingPairing = code
        showSettings = true
    }

    func confirmPairing() {
        guard let code = pendingPairing else { return }
        pendingPairing = nil
        do { try sync.pair(server: code.server, secret: code.secret); sync.start() }
        catch { pairingError = "Impossible d'enregistrer la clé dans le Trousseau (\((error as NSError).code))." }
    }
}

/// Rappels de rendez-vous : des notifications locales, programmées sur l'iPhone (rien ne passe par un serveur).
enum Reminders {
    static func reschedule(_ entries: [Entry], now: Date) {
        let center = UNUserNotificationCenter.current()
        let upcoming = entries.filter { $0.kind == .planned && $0.reminderMinutes != nil && $0.start > now }
            .sorted { $0.start < $1.start }.prefix(60)
        center.removeAllPendingNotificationRequests()
        guard !upcoming.isEmpty else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            for e in upcoming {
                let fire = e.start.addingTimeInterval(-TimeInterval((e.reminderMinutes ?? 0) * 60))
                guard fire > Date() else { continue }
                let content = UNMutableNotificationContent()
                content.title = e.title
                content.body = (e.reminderMinutes ?? 0) == 0 ? "C'est l'heure." : "Dans \(e.reminderMinutes ?? 0) min."
                content.sound = .default
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                center.add(UNNotificationRequest(identifier: e.id.uuidString, content: content,
                                                 trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
            }
        }
    }
}
