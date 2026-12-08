import Foundation
import Security

/// The sign-in, kept somewhere a reinstall cannot reach.
///
/// A sideloaded tvOS app is not updated in place: the loader removes the old
/// bundle and installs the new one, which takes the app's container with it.
/// The keychain belongs to the device rather than to the bundle, so it is the
/// only place a password survives that — otherwise every build costs a person
/// typing a password with a remote, which is exactly what an "upgrade" must not
/// cost.
///
/// What is stored is the identity, not the session cookie: a cookie expires
/// silently, and the app would then be signed out with no way to say why. Three
/// fields are enough to sign in again without a person.
enum SessionVault {

    struct Identity: Codable, Equatable {
        /// `https://host:port`, as the sign-in screen composed it.
        var base: String
        var account: String
        var password: String
    }

    private static let service = "app.kino.tv.signin"
    private static let entry = "identity"

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: entry,
        ]
    }

    static func save(_ identity: Identity) {
        guard let data = try? JSONEncoder().encode(identity) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            // Available after the first unlock and nothing stricter: the
            // television has no passcode to unlock in the first place.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return }
        var addition = query
        addition.merge(attributes) { _, new in new }
        SecItemAdd(addition as CFDictionary, nil)
    }

    static func load() -> Identity? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Identity.self, from: data)
    }

    static func clear() {
        SecItemDelete(query as CFDictionary)
    }
}
