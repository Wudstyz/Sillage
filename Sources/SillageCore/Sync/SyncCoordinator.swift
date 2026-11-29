import Foundation

/// Le serveur ne voit que des blocs chiffrés qu'il range dans l'ordre d'arrivée.
public protocol SyncTransport: Sendable {
    /// Ajoute un bloc au journal du coffre ; renvoie son numéro d'ordre.
    func push(_ blob: String) async throws -> Int
    /// Les blocs arrivés après `cursor`, dans l'ordre, et le dernier numéro.
    func pull(after cursor: Int) async throws -> (items: [(seq: Int, blob: String)], latest: Int)
}

/// Ce que chaque appareil retient de l'état de la synchronisation.
public struct SyncState: Codable, Equatable, Sendable {
    /// Dernier bloc du serveur déjà lu.
    public var cursor: Int = 0
    /// Pour chaque donnée, la date de la version que le serveur connaît (évite de la renvoyer en boucle).
    public var known: [String: Date] = [:]
    public init() {}
}

public struct SyncOutcome: Equatable, Sendable {
    public var received = 0
    public var sent = 0
    /// Vrai si le document local a changé (il faut le sauvegarder et rafraîchir l'écran).
    public var docChanged = false
}

public enum SyncCoordinator {
    /// Phase 1 (sans attente) : fusionne dans le document les blocs lus sur le serveur.
    public static func ingest(_ items: [(seq: Int, blob: String)], latest: Int, into doc: inout SyncDoc,
                              tombstones: inout [Tombstone], state: inout SyncState, keys: SyncKeys) -> SyncOutcome {
        var out = SyncOutcome()
        for item in items {
            // Un bloc illisible (autre appareil trop récent, corruption) est ignoré plutôt que de bloquer tout le reste.
            guard let opened = try? SyncCrypto.open(item.blob, keys: keys) else { continue }
            out.received += opened.records.count
            if SyncMerge.apply(opened.records, to: &doc, tombstones: &tombstones) { out.docChanged = true }
            for r in opened.records where (state.known[r.id.uuidString] ?? .distantPast) < r.modifiedAt {
                state.known[r.id.uuidString] = r.modifiedAt
            }
        }
        state.cursor = max(state.cursor, latest)
        return out
    }

    /// Un tour de synchronisation : lire ce qui est arrivé, le fusionner, puis envoyer ce que le serveur ne connaît pas encore.
    public static func run(doc: inout SyncDoc, tombstones: inout [Tombstone], state: inout SyncState,
                           transport: SyncTransport, keys: SyncKeys, device: String) async throws -> SyncOutcome {
        let pulled = try await transport.pull(after: state.cursor)
        var out = ingest(pulled.items, latest: pulled.latest, into: &doc, tombstones: &tombstones, state: &state, keys: keys)
        let dirty = SyncMerge.dirty(doc: doc, tombstones: tombstones, known: state.known)
        out.sent = try await send(dirty, state: &state, transport: transport, keys: keys, device: device)
        return out
    }

    /// Phase 2 : chiffre et envoie des changements, par paquets.
    public static func send(_ dirty: [SyncRecord], state: inout SyncState, transport: SyncTransport,
                            keys: SyncKeys, device: String) async throws -> Int {
        var sent = 0
        var start = 0
        while start < dirty.count {
            let chunk = Array(dirty[start..<min(start + 200, dirty.count)])
            start += 200
            let seq = try await transport.push(try SyncCrypto.seal(chunk, device: device, keys: keys))
            // Notre propre bloc revient au prochain tour : on avance le curseur seulement s'il est contigu.
            if seq == state.cursor + 1 { state.cursor = seq }
            for r in chunk { state.known[r.id.uuidString] = r.modifiedAt }
            sent += chunk.count
        }
        return sent
    }
}

/// Un « serveur » en mémoire, pour les tests et les aperçus.
public actor InMemoryTransport: SyncTransport {
    private var log: [String] = []
    public init() {}
    public func push(_ blob: String) async throws -> Int { log.append(blob); return log.count }
    public func pull(after cursor: Int) async throws -> (items: [(seq: Int, blob: String)], latest: Int) {
        (log.enumerated().filter { $0.offset + 1 > cursor }.map { (seq: $0.offset + 1, blob: $0.element) }, log.count)
    }
}

/// Le vrai serveur : HTTPS, jeton d'accès, blocs chiffrés.
public struct HTTPTransport: SyncTransport {
    let base: URL
    let keys: SyncKeys
    let session: URLSession

    public init(server: URL, keys: SyncKeys, session: URLSession = .shared) {
        self.base = server; self.keys = keys; self.session = session
    }

    private func request(_ path: String, method: String, body: Data? = nil, query: [URLQueryItem] = []) async throws -> Data {
        var c = URLComponents(url: base.appendingPathComponent("v1/vaults/\(keys.vaultID)/\(path)"), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var req = URLRequest(url: c.url!, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("Bearer \(keys.token)", forHTTPHeaderField: "Authorization")
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let data: Data, resp: URLResponse
        do { (data, resp) = try await session.data(for: req) } catch { throw SyncError.network(error.localizedDescription) }
        guard let http = resp as? HTTPURLResponse else { throw SyncError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw SyncError.unauthorized }
        guard (200..<300).contains(http.statusCode) else { throw SyncError.server(http.statusCode) }
        return data
    }

    public func push(_ blob: String) async throws -> Int {
        let body = try JSONEncoder().encode(["blob": blob])
        let data = try await request("log", method: "POST", body: body)
        guard let r = try? JSONDecoder().decode([String: Int].self, from: data), let seq = r["seq"] else { throw SyncError.invalidResponse }
        return seq
    }

    public func pull(after cursor: Int) async throws -> (items: [(seq: Int, blob: String)], latest: Int) {
        struct Item: Decodable { let seq: Int; let blob: String }
        struct Resp: Decodable { let items: [Item]; let latest: Int }
        let data = try await request("log", method: "GET", query: [URLQueryItem(name: "after", value: String(cursor))])
        guard let r = try? JSONDecoder().decode(Resp.self, from: data) else { throw SyncError.invalidResponse }
        return (r.items.map { ($0.seq, $0.blob) }, r.latest)
    }

    /// Efface définitivement le coffre sur le serveur (« oublier cet appairage »).
    public func deleteVault() async throws { _ = try await request("", method: "DELETE") }
}
