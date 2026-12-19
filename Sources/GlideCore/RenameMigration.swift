import Foundation

/// What to carry over from earlier app identities (Glide `app.glide.mac`, and before it Freefall
/// `app.freefall.mac`) to Hyperglide (`app.hyperglide.mac`). Pure: the app target reads the old
/// preferences, Keychain items and folders, asks these functions what to copy or move, and does the
/// copying/moving (`LegacyDataMigration`). Nothing old in defaults or Keychain is ever deleted, and
/// nothing already present in the new location is overwritten.
public enum RenameMigration {
    public struct Source: Equatable, Sendable {
        public let defaultsDomain: String
        public let keychainService: String
        public let supportFolder: String
        public let cachesFolder: String?

        public init(defaultsDomain: String, keychainService: String, supportFolder: String, cachesFolder: String?) {
            self.defaultsDomain = defaultsDomain
            self.keychainService = keychainService
            self.supportFolder = supportFolder
            self.cachesFolder = cachesFolder
        }
    }

    public static let newBundleID = "app.hyperglide.mac"
    public static let newSupportFolder = "Hyperglide"
    public static let newCachesFolder = "Hyperglide"

    /// Immediate predecessor (Glide).
    public static let oldDefaultsDomain = "app.glide.mac"
    public static let oldKeychainService = "app.glide.mac"
    public static let oldSupportFolder = "Glide"
    public static let oldCachesFolder = "Glide"

    /// Earlier predecessor (Freefall), kept in the chain so a direct jump to Hyperglide also works.
    public static let freefallDefaultsDomain = "app.freefall.mac"
    public static let freefallKeychainService = "app.freefall.mac"
    public static let freefallSupportFolder = "Freefall"

    /// Ordered newest-first so Glide values take precedence over older Freefall values when both exist.
    public static let sources: [Source] = [
        Source(
            defaultsDomain: oldDefaultsDomain,
            keychainService: oldKeychainService,
            supportFolder: oldSupportFolder,
            cachesFolder: oldCachesFolder
        ),
        Source(
            defaultsDomain: freefallDefaultsDomain,
            keychainService: freefallKeychainService,
            supportFolder: freefallSupportFolder,
            cachesFolder: nil
        ),
    ]

    /// Set in the new preferences once the preferences and folders have been migrated.
    public static let defaultsDoneKey = "migration.renamedFromGlide.defaults"
    /// Set in the new preferences once the Keychain items have been migrated (or the user declined).
    public static let keychainDoneKey = "migration.renamedFromGlide.keychain"

    public static let legacyDefaultsDoneKey = "migration.renamedFromFreefall.defaults"
    public static let legacyKeychainDoneKey = "migration.renamedFromFreefall.keychain"

    /// The old preferences to copy: every key the new domain doesn't have yet, except the migration's own
    /// flags. A value the user already set under the new identity always wins.
    public static func defaultsToCopy(old: [String: Any], new: [String: Any]) -> [String: Any] {
        var copy: [String: Any] = [:]
        for (key, value) in old where new[key] == nil && !migrationKeys.contains(key) {
            copy[key] = value
        }
        return copy
    }

    /// The Keychain accounts (provider ids) to copy: those under the old service with no item under the
    /// new one, each once, in a stable order.
    public static func accountsToCopy(old: [String], existingNew: Set<String>) -> [String] {
        var seen = Set<String>()
        return old.filter { !$0.isEmpty && !existingNew.contains($0) && seen.insert($0).inserted }.sorted()
    }

    public enum FolderAction: Equatable, Sendable {
        /// Move the old folder to the new location.
        case move
        /// Both folders exist (a `swift run` build or an interrupted earlier launch already created the new one):
        /// move only the old items the new folder lacks (`itemsToMove`), leaving existing new items alone.
        case mergeMissing
        /// Leave everything where it is: there is no old folder.
        case none
    }

    /// The old folder moves whole when the new one doesn't exist yet; when both exist, only the old
    /// items missing from the new one move, so nothing under the new identity is overwritten.
    public static func folderAction(oldExists: Bool, newExists: Bool) -> FolderAction {
        guard oldExists else { return .none }
        return newExists ? .mergeMissing : .move
    }

    /// The top-level items of the old folder to move into an existing new one: those it doesn't have yet,
    /// in a stable order. Hidden files (.DS_Store) stay behind.
    public static func itemsToMove(old: [String], existingNew: Set<String>) -> [String] {
        Set(old.filter { !$0.isEmpty && !$0.hasPrefix(".") && !existingNew.contains($0) }).sorted()
    }

    /// How a Keychain step ended, and whether it should be tried again at the next launch.
    public enum KeychainOutcome: Equatable, Sendable, Error {
        /// Done: every item was copied or already present (or there were none).
        case finished
        /// The user declined access to the old items: don't ask again.
        case declined
        /// Couldn't read the old items now (keychain locked, interaction not allowed…): try next launch.
        case retryLater
    }

    /// Whether the Keychain migration is over: everything but `retryLater` records the flag.
    public static func recordsKeychainDone(_ outcome: KeychainOutcome) -> Bool {
        outcome != .retryLater
    }

    private static let migrationKeys: Set<String> = [
        defaultsDoneKey,
        keychainDoneKey,
        legacyDefaultsDoneKey,
        legacyKeychainDoneKey,
    ]
}
