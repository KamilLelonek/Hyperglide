import Foundation
import GlideCore
import Security

/// Where API keys are kept. `KeychainStore` in the app, a fake in tests.
protocol APIKeyStorage {
    func readValue(account: String) -> KeychainStore.ReadResult
    func lookUp(account: String) -> KeychainStore.Presence
    func save(_ value: String, binding: KeyBinding, account: String) -> Bool
    func bind(_ binding: KeyBinding, account: String) -> Bool
    func delete(account: String) -> Bool
}

/// The Security calls `KeychainStore` makes. Tests replace them, to stop at any step.
struct SecItemCalls {
    var copyMatching: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = { SecItemCopyMatching($0, $1) }
    var add: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
    var update: (CFDictionary, CFDictionary) -> OSStatus = { SecItemUpdate($0, $1) }
    var delete: (CFDictionary) -> OSStatus = { SecItemDelete($0) }
}

/// API keys for the HTTP model backends, stored as generic passwords in the login keychain.
///
/// Service "app.hyperglide.mac", one account per provider (e.g. "minimax", "anthropic", "custom").
/// The address a key may be sent to (`KeyBinding`) is an attribute of the same item, always written in the
/// same call as the key, so an interrupted save leaves either the old pair or the new one.
/// Items are readable after the first unlock and never synced to iCloud. Values are never logged.
///
/// Reads hit the keychain (a few milliseconds, and on an unsigned or re-signed build macOS may ask the
/// user for permission), so read once and cache the key in memory rather than reading on every turn.
struct KeychainStore: APIKeyStorage {
    static let service = "app.hyperglide.mac"

    var calls = SecItemCalls()

    /// What an item says about the address its key belongs to.
    enum StoredBinding: Equatable {
        case bound(KeyBinding)
        /// Saved by Hyperglide 0.5.1 or earlier.
        case none
        /// There is something, but it can't be read.
        case invalid
    }

    /// The outcome of reading an item: its value, no item, or a failure (the user denied access, the
    /// keychain is locked, authentication failed…) that says nothing about whether an item exists.
    enum ReadResult: Equatable {
        case found(String, StoredBinding)
        case notFound
        case failed(OSStatus)
    }

    /// The outcome of looking for an item without reading its value.
    enum Presence: Equatable {
        case present(StoredBinding)
        case absent
        case failed(OSStatus)
    }

    /// Reads the key and its address together, telling "there is none" apart from "it couldn't be read".
    func readValue(account: String) -> ReadResult {
        var query = Self.baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = calls.copyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let item = result as? [String: Any], let data = item[kSecValueData as String] as? Data,
                  let value = String(data: data, encoding: .utf8) else {
                return .failed(errSecDecode)
            }
            return .found(value, Self.binding(in: item))
        case errSecItemNotFound:
            return .notFound
        default:
            return .failed(status)
        }
    }

    /// Whether an item exists and for which address, without reading its value: an attributes-only query never
    /// asks the user for Keychain access, so it is safe at launch for every provider.
    func lookUp(account: String) -> Presence {
        var query = Self.baseQuery(account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = calls.copyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return .present(Self.binding(in: result as? [String: Any] ?? [:]))
        case errSecItemNotFound: return .absent
        default: return .failed(status)
        }
    }

    /// Stores the key with its address, replacing any previous pair, in a single Keychain call.
    func save(_ value: String, binding: KeyBinding, account: String) -> Bool {
        guard !value.isEmpty, let address = binding.encoded else { return false }
        let query = Self.baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrGeneric as String: address,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = calls.update(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        let item = query.merging(attributes) { _, new in new }
        return calls.add(item as CFDictionary) == errSecSuccess
    }

    /// Changes only the address of an existing item; the key itself is not rewritten.
    func bind(_ binding: KeyBinding, account: String) -> Bool {
        guard let address = binding.encoded else { return false }
        return calls.update(Self.baseQuery(account: account) as CFDictionary,
                            [kSecAttrGeneric as String: address] as CFDictionary) == errSecSuccess
    }

    /// Removes the key and its address. Returns true if the item is gone (including when there was none).
    func delete(account: String) -> Bool {
        let status = calls.delete(Self.baseQuery(account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func binding(in item: [String: Any]) -> StoredBinding {
        guard let value = item[kSecAttrGeneric as String] else { return .none }
        guard let data = value as? Data else { return .invalid }
        if data.isEmpty { return .none }
        return KeyBinding(encoded: data).map(StoredBinding.bound) ?? .invalid
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // Local only: never an iCloud Keychain item.
            kSecAttrSynchronizable as String: false,
        ]
    }
}
