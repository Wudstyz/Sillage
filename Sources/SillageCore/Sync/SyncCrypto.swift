import Foundation
import CryptoKit

/// Les clés d'un coffre, dérivées d'un secret de 256 bits qui ne quitte jamais les appareils (il voyage dans le QR code).
/// Le serveur ne connaît que `vaultID` (un identifiant) et `token` (un jeton d'accès) : ni l'un ni l'autre ne permet de
/// retrouver le secret, ni de déchiffrer quoi que ce soit.
public struct SyncKeys: Sendable {
    let encryptionKey: SymmetricKey
    /// Identifiant public du coffre sur le serveur.
    public let vaultID: String
    /// Jeton d'accès : seuls les appareils qui ont le secret peuvent le calculer.
    public let token: String

    public init(secret: Data) {
        let master = SymmetricKey(data: secret)
        func derive(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: Data("sillage-sync".utf8), info: Data(label.utf8), outputByteCount: 32)
        }
        encryptionKey = derive("encryption-v1")
        vaultID = Self.hex(SHA256.hash(data: derive("vault-v1").withUnsafeBytes { Data($0) })).prefix(32).description
        token = Self.hex(derive("token-v1").withUnsafeBytes { Data($0) })
    }

    /// Un nouveau secret aléatoire de 256 bits.
    public static func newSecret() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 { bytes.map { String(format: "%02x", $0) }.joined() }
}

public enum SyncError: Error, Equatable, Sendable {
    case unauthorized
    case server(Int)
    case network(String)
    case crypto
    case invalidResponse
}

/// Ce qui est chiffré dans un échange : des changements, et l'appareil qui les envoie.
struct SyncEnvelope: Codable {
    var v = 1
    var device: String
    var sentAt: Date
    var records: [SyncRecord]
}

public enum SyncCrypto {
    private static var encoder: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }

    /// Chiffre des changements (AES-256-GCM, nonce aléatoire, authentifié) : le résultat est un texte base64 opaque.
    public static func seal(_ records: [SyncRecord], device: String, keys: SyncKeys, now: Date = SyncClock.now()) throws -> String {
        let plain = try encoder.encode(SyncEnvelope(device: device, sentAt: now, records: records))
        let box = try AES.GCM.seal(plain, using: keys.encryptionKey, authenticating: Data(keys.vaultID.utf8))
        guard let combined = box.combined else { throw SyncError.crypto }
        return combined.base64EncodedString()
    }

    /// Déchiffre un échange ; échoue si le contenu a été altéré ou si ce n'est pas le bon coffre.
    public static func open(_ blob: String, keys: SyncKeys) throws -> (device: String, records: [SyncRecord]) {
        guard let data = Data(base64Encoded: blob) else { throw SyncError.crypto }
        do {
            let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: keys.encryptionKey,
                                         authenticating: Data(keys.vaultID.utf8))
            let env = try decoder.decode(SyncEnvelope.self, from: plain)
            return (env.device, env.records)
        } catch { throw SyncError.crypto }
    }
}

/// Le contenu du QR code d'appairage : l'adresse du serveur et le secret.
public struct PairingCode: Equatable, Sendable {
    public let server: URL
    public let secret: Data

    public init(server: URL, secret: Data) { self.server = server; self.secret = secret }

    /// `sillage://pair?server=…&key=…` : l'appareil photo de l'iPhone propose d'ouvrir Sillage.
    public var urlString: String {
        var c = URLComponents()
        c.scheme = "sillage"; c.host = "pair"
        c.queryItems = [URLQueryItem(name: "server", value: server.absoluteString), URLQueryItem(name: "key", value: Self.base64URL(secret))]
        return c.string ?? ""
    }

    public init?(urlString: String) {
        guard let c = URLComponents(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)), c.scheme == "sillage", c.host == "pair",
              let server = c.queryItems?.first(where: { $0.name == "server" })?.value.flatMap(URL.init(string:)),
              server.scheme == "https",
              let key = c.queryItems?.first(where: { $0.name == "key" })?.value, let secret = Self.fromBase64URL(key), secret.count == 32
        else { return nil }
        self.server = server; self.secret = secret
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func fromBase64URL(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }
}
