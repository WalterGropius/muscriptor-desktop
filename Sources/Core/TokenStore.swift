#if canImport(Security)
import Foundation
import Security

/// The Hugging Face token, in the user's login keychain and nowhere else.
struct TokenStore {
    static let standard = TokenStore(service: "MuScriptor Desktop")

    let service: String

    private var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "Hugging Face token"]
    }

    /// Only looks for the item without reading it, so macOS never asks for permission here.
    var exists: Bool { SecItemCopyMatching(item as CFDictionary, nil) == errSecSuccess }

    func read() -> String? {
        var result: CFTypeRef?
        let query = item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String) throws {
        let value: [CFString: Any] = [kSecValueData: Data(token.utf8)]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            throw SetupFailure(.other, detail: "Couldn't save the token in your keychain: \(reason)")
        }
    }

    func delete() { SecItemDelete(item as CFDictionary) }
}
#endif
