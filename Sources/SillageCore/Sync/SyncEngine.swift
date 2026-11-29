import Foundation
import Combine

/// Où est gardé le secret d'appairage (Trousseau sur iPhone, fichier privé sur Mac).
public protocol SecretStore: Sendable {
    func load() -> Data?
    func save(_ secret: Data) throws
    func delete()
}

/// Un fichier lisible uniquement par l'utilisateur (permissions 0600).
public struct FileSecretStore: SecretStore {
    let url: URL
    public init(url: URL) { self.url = url }
    public func load() -> Data? { try? Data(contentsOf: url) }
    public func save(_ secret: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try secret.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    public func delete() { try? FileManager.default.removeItem(at: url) }
}

/// Synchronisation facultative : désactivée tant qu'aucun appareil n'a été appairé, et alors rien ne sort de l'appareil.
/// Le moteur suit les modifications (dates, suppressions), échange des blocs chiffrés avec le serveur et fusionne.
@MainActor
public final class SyncEngine: ObservableObject {
    public enum Status: Equatable {
        case off
        case idle
        case syncing
        case failed(String)
    }

    private struct FileData: Codable {
        var deviceID = UUID().uuidString
        var server: URL?
        var state = SyncState()
        var tombstones: [Tombstone] = []
        var pairedAt: Date?
    }

    @Published public private(set) var status: Status = .off
    @Published public private(set) var lastSync: Date?

    private let fileURL: URL
    private let secrets: SecretStore
    private var file = FileData()
    private var keys: SyncKeys?
    private var previous = SyncDoc()
    private var timer: Timer?
    private var pending: Task<Void, Never>?
    private var running = false
    private let getDoc: () -> SyncDoc
    /// Appelé quand des changements venus d'un autre appareil ont été fusionnés (à enregistrer et afficher).
    private let setDoc: (SyncDoc) -> Void
    /// Pour les tests : un transport fourni à la place du serveur.
    var transportOverride: SyncTransport?

    public init(fileURL: URL, secrets: SecretStore, getDoc: @escaping () -> SyncDoc, setDoc: @escaping (SyncDoc) -> Void) {
        self.fileURL = fileURL; self.secrets = secrets; self.getDoc = getDoc; self.setDoc = setDoc
        if let data = try? Data(contentsOf: fileURL), let f = try? Self.decoder.decode(FileData.self, from: data) { file = f }
        if let secret = secrets.load(), file.server != nil { keys = SyncKeys(secret: secret) }
        previous = getDoc()
        status = isPaired ? .idle : .off
    }

    public var isPaired: Bool { keys != nil && file.server != nil }
    public var server: URL? { file.server }
    public var pairedAt: Date? { file.pairedAt }
    public var tombstoneIDs: Set<UUID> { Set(file.tombstones.filter { $0.kind == .entry }.map(\.id)) }

    private static var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
    private static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }

    private func saveFile() {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Self.encoder.encode(file).write(to: fileURL, options: .atomic)
    }

    // MARK: Suivi des modifications

    /// À appeler avant chaque enregistrement des données : date les changements, note les suppressions.
    /// Renvoie le document à enregistrer (avec les dates), ou nil s'il n'y a rien à changer.
    public func track(_ doc: SyncDoc, now: Date = SyncClock.now()) -> SyncDoc? {
        var cur = doc
        let changed = SyncTracker.stamp(previous: previous, current: &cur, tombstones: &file.tombstones, now: now)
        previous = cur
        if changed {
            SyncTracker.prune(&file.tombstones, olderThan: now.addingTimeInterval(-90 * 86400))
            saveFile()
        }
        if isPaired { schedule() }
        return changed ? cur : nil
    }

    // MARK: Appairage

    /// Active la synchronisation avec ce secret et ce serveur (un nouveau code sur le Mac, le code scanné sur l'iPhone).
    public func pair(server: URL, secret: Data) throws {
        try secrets.save(secret)
        keys = SyncKeys(secret: secret)
        file.server = server
        file.state = SyncState()
        file.pairedAt = SyncClock.now()
        var doc = getDoc()
        if SyncTracker.stampMissing(&doc, now: SyncClock.now()) { setDoc(doc) }
        previous = doc
        saveFile()
        status = .idle
        schedule()
    }

    /// Désactive la synchronisation sur cet appareil ; le secret est effacé. Les données locales restent intactes.
    public func unpair(deleteOnServer: Bool) async {
        if deleteOnServer, let keys, let server = file.server { try? await HTTPTransport(server: server, keys: keys).deleteVault() }
        secrets.delete()
        keys = nil
        file.server = nil; file.state = SyncState(); file.pairedAt = nil
        saveFile()
        timer?.invalidate(); timer = nil
        status = .off; lastSync = nil
    }

    /// Le code à montrer à l'autre appareil (le même secret : les deux appareils partagent le même coffre).
    public func pairingCode() -> PairingCode? {
        guard let server = file.server, let secret = secrets.load() else { return nil }
        return PairingCode(server: server, secret: secret)
    }

    // MARK: Échanges

    public func start() {
        guard isPaired else { return }
        // Des données créées avant l'appairage (ou avant une interruption) n'ont pas encore de date : on les date maintenant.
        var doc = getDoc()
        if SyncTracker.stampMissing(&doc, now: SyncClock.now()) { previous = doc; setDoc(doc) }
        timer?.invalidate()
        // Toutes les 15 s tant que l'app est ouverte : une requête minuscule, et l'autre appareil voit le changement presque aussitôt.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.schedule(delay: 0) }
        }
        schedule(delay: 0)
    }

    /// Une synchronisation peu après la dernière modification (regroupe les modifications rapprochées).
    public func schedule(delay: TimeInterval = 2) {
        guard isPaired else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    public func syncNow() async {
        guard let keys, let server = file.server, !running else { return }
        running = true; status = .syncing
        defer { running = false }
        let transport = transportOverride ?? HTTPTransport(server: server, keys: keys)
        do {
            // 1. Lire (sans toucher aux données pendant l'attente).
            let pulled = try await transport.pull(after: file.state.cursor)
            // 2. Fusionner dans les données telles qu'elles sont maintenant (l'utilisateur a pu modifier entre-temps).
            var doc = getDoc()
            let before = doc
            var tombstones = file.tombstones
            var pullState = file.state
            let out = SyncCoordinator.ingest(pulled.items, latest: pulled.latest, into: &doc, tombstones: &tombstones,
                                             state: &pullState, keys: keys)
            file.tombstones = tombstones; file.state = pullState
            if out.docChanged && doc != before {
                previous = doc          // ces changements viennent de l'extérieur : on ne les redate pas
                setDoc(doc)
            }
            saveFile()
            // 3. Envoyer ce que le serveur ne connaît pas.
            let dirty = SyncMerge.dirty(doc: getDoc(), tombstones: file.tombstones, known: file.state.known)
            var state = file.state
            let device = String(file.deviceID.prefix(8))
            defer { file.state = state; saveFile() }
            _ = try await SyncCoordinator.send(dirty, state: &state, transport: transport, keys: keys, device: device)
            lastSync = Date()
            status = .idle
        } catch let e as SyncError {
            status = .failed(Self.message(e))
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    static func message(_ e: SyncError) -> String {
        switch e {
        case .unauthorized: return "Accès refusé par le serveur : l'appairage n'est plus valide."
        case .server(let c): return "Le serveur a répondu une erreur (\(c))."
        case .network: return "Serveur injoignable. Les données restent sur cet appareil et seront envoyées au retour du réseau."
        case .crypto: return "Impossible de lire les données du serveur."
        case .invalidResponse: return "Réponse inattendue du serveur."
        }
    }
}
