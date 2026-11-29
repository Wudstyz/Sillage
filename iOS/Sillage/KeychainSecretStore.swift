import Foundation
import Security
import SillageCore

/// Le secret d'appairage est gardé dans le Trousseau de l'iPhone : jamais dans un fichier, jamais sauvegardé sur iCloud.
struct KeychainSecretStore: SecretStore {
    private let service = "com.wudstyz.sillage.sync"
    private let account = "vault-secret"

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func load() -> Data? {
        var q = base; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    func save(_ secret: Data) throws {
        SecItemDelete(base as CFDictionary)
        var q = base
        q[kSecValueData as String] = secret
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    func delete() { SecItemDelete(base as CFDictionary) }
}
