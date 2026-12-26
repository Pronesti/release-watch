import Foundation
import Security

/// Keeps the TMDB key in the login keychain.
enum KeyStore {
    private static var item: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: Bundle.main.bundleIdentifier ?? "ReleaseWatch", kSecAttrAccount: "TMDB"]
    }

    /// The app has no developer certificate, so after an update macOS sees a different app and may ask before
    /// letting it read the key. That waits for the user, so this runs away from the main thread.
    /// Nil if there is no key or reading it was refused.
    static func read() async -> String? {
        await Task.detached {
            var result: CFTypeRef?
            let query = item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
            return String(decoding: data, as: UTF8.self)
        }.value
    }

    /// Replaces the old item instead of updating it, so that it belongs to this version of the app.
    static func save(_ key: String) throws {
        SecItemDelete(item as CFDictionary)
        let status = SecItemAdd(item.merging([kSecValueData: Data(key.utf8), kSecAttrLabel: "ReleaseWatch TMDB key"]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyStoreError(status: status) }
    }
}

private struct KeyStoreError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        "The key couldn’t be saved in the keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))"
    }
}
