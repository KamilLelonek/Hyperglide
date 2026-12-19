import Security
import XCTest
import GlideCore
@testable import Glide

/// A keychain in memory behind the Security calls: every call is atomic, as in the real one, and any can fail.
private final class FakeSecItems {
    var items: [String: [String: Any]] = [:]
    /// Reading a value fails, looking for the item doesn't (the user declined the prompt).
    var deniesValues = false
    /// Everything fails (locked).
    var isLocked = false
    var failsWrites = false
    private(set) var writes: [[String: Any]] = []
    private(set) var valueReads = 0

    var calls: SecItemCalls {
        var calls = SecItemCalls()
        calls.copyMatching = { [unowned self] request, result in
            let query = request as! [String: Any]
            if isLocked { return errSecInteractionNotAllowed }
            let wantsValue = query[kSecReturnData as String] as? Bool == true
            if wantsValue { valueReads += 1 }
            guard var item = items[account(query)] else { return errSecItemNotFound }
            if wantsValue, deniesValues { return errSecAuthFailed }
            if !wantsValue { item[kSecValueData as String] = nil }
            result?.pointee = item as CFDictionary
            return errSecSuccess
        }
        calls.update = { [unowned self] query, attributes in
            let name = account(query as! [String: Any])
            guard items[name] != nil else { return errSecItemNotFound }
            return write(name, attributes as! [String: Any])
        }
        calls.add = { [unowned self] request in
            let item = request as! [String: Any]
            guard items[account(item)] == nil else { return errSecDuplicateItem }
            return write(account(item), item)
        }
        calls.delete = { [unowned self] query in
            if isLocked || failsWrites { return errSecInteractionNotAllowed }
            return items.removeValue(forKey: account(query as! [String: Any])) == nil ? errSecItemNotFound : errSecSuccess
        }
        return calls
    }

    private func account(_ query: [String: Any]) -> String { query[kSecAttrAccount as String] as? String ?? "" }

    private func write(_ account: String, _ attributes: [String: Any]) -> OSStatus {
        writes.append(attributes)
        if isLocked || failsWrites { return errSecInteractionNotAllowed }
        items[account, default: [:]].merge(attributes) { _, new in new }
        return errSecSuccess
    }

    /// An item as 0.5.1 wrote it: no address.
    func addLegacy(_ value: String, account: String) { items[account] = [kSecValueData as String: Data(value.utf8)] }

    func value(_ account: String) -> String? {
        (items[account]?[kSecValueData as String] as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    func binding(_ account: String) -> KeyBinding? {
        (items[account]?[kSecAttrGeneric as String] as? Data).flatMap { KeyBinding(encoded: $0) }
    }
}

@MainActor
final class APIKeyStoreTests: XCTestCase {
    private static let keyA = "sk-test-KEY-AAAAAAAAAAAA"
    private static let keyB = "sk-test-KEY-BBBBBBBBBBBB"
    private let a = URL(string: "https://a.example/v1")!
    private let b = URL(string: "https://b.example/v1")!
    private let id = "custom-openai"

    private var fake: FakeSecItems!
    private var suite = ""
    private var defaults: UserDefaults!
    private var settings: AppSettings!
    private var keys: APIKeyStore!

    override func setUp() async throws {
        suite = "app.glide.tests.keys.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        settings = AppSettings(defaults: defaults, preferredLanguages: ["en-US"])
        fake = FakeSecItems()
        keys = makeStore()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        L10n.setSelection(.system)
    }

    /// A new store over the same keychain and preferences: the app after a restart.
    private func makeStore(environment: [String: String] = [:], allowsEnvironment: Bool = true) -> APIKeyStore {
        APIKeyStore(storage: KeychainStore(calls: fake.calls), legacyDefaults: defaults, allowsEnvironment: allowsEnvironment,
                    environment: { environment }, address: { [settings] in settings?.keyAddress(for: $0) })
    }

    private func key(_ store: APIKeyStore? = nil, for address: URL) throws -> String {
        try (store ?? keys).requestKey(for: id, address: address, provider: "Test")
    }

    private func assertRefused(_ store: APIKeyStore? = nil, for address: URL, _ expected: APIKeyAccessError = .otherAddress(provider: "Test"),
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try key(store, for: address), file: file, line: line) {
            XCTAssertEqual($0 as? APIKeyAccessError, expected, file: file, line: line)
        }
    }

    private func binding(_ url: URL) -> KeyBinding { KeyBinding(provider: id, url: url)! }

    // MARK: One item, one address

    func testTheKeyAndItsAddressAreWrittenInOneCall() throws {
        XCTAssertEqual(keys.save("  \(Self.keyA)\n", for: id, address: a), .done)
        XCTAssertEqual(keys.save(Self.keyB, for: id, address: b), .done)
        XCTAssertEqual(fake.writes.count, 2)
        for write in fake.writes {
            XCTAssertNotNil(write[kSecValueData as String])
            XCTAssertNotNil(write[kSecAttrGeneric as String])
        }
        XCTAssertEqual(fake.value(id), Self.keyB)
        XCTAssertEqual(fake.binding(id), binding(b))
    }

    func testAKeyIsOnlyHandedOutForItsAddressCachedOrNot() throws {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        for store in [keys!, makeStore()] {
            XCTAssertEqual(try key(store, for: a), Self.keyA)
            XCTAssertEqual(try key(store, for: URL(string: "https://A.example:443/other")!), Self.keyA, "the same server")
            assertRefused(store, for: b)
            assertRefused(store, for: URL(string: "http://a.example/v1")!)
            assertRefused(store, for: URL(string: "https://a.example:8443/v1")!)
            XCTAssertEqual(store.status(for: id, address: b), .otherAddress(binding(a)))
            XCTAssertFalse(store.hasKey(for: id, address: b))
            XCTAssertTrue(store.hasKey(for: id, address: a))
        }
    }

    func testAnInterruptedSaveLeavesTheOldPairAfterARestart() throws {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        fake.failsWrites = true
        XCTAssertEqual(keys.save(Self.keyB, for: id, address: b), .keychainRefused)
        XCTAssertEqual(keys.allow(b, for: id, insteadOf: binding(a)), .keychainRefused)
        XCTAssertEqual(keys.remove(id), .keychainRefused)
        fake.failsWrites = false
        for store in [keys!, makeStore()] {
            XCTAssertEqual(try key(store, for: a), Self.keyA)
            assertRefused(store, for: b)
        }
    }

    /// The key is saved before the preferences: a crash in between leaves the new pair and the old address.
    func testACrashBetweenTheKeyAndThePreferencesSendsNothing() throws {
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        settings.model = "custom-openai/m"
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        XCTAssertEqual(keys.save(Self.keyB, for: id, address: b), .done)
        let restarted = makeStore()
        XCTAssertThrowsError(try settings.requestAPIConfig(keys: restarted))
        XCTAssertNil(settings.selectedAPIConfig(keys: restarted))
        XCTAssertNotNil(settings.apiSetupProblem(keys: restarted))
        settings.setBaseURL(b.absoluteString, for: .customOpenAI)
        XCTAssertEqual(try settings.requestAPIConfig(keys: restarted)?.apiKey, Self.keyB)
    }

    func testAnOptionalKeyForAnotherAddressStopsAServerThatNeedsNone() throws {
        let home = URL(string: "http://192.168.1.4:8000/v1")!
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        settings.setBaseURL(home.absoluteString, for: .customOpenAI)
        settings.model = "custom-openai/m"
        XCTAssertFalse(settings.requiresAPIKey(.customOpenAI))
        XCTAssertThrowsError(try settings.requestAPIConfig(keys: keys), "not even without the key")
        XCTAssertNotNil(settings.apiSetupProblem(keys: keys))
        XCTAssertEqual(keys.remove(id), .done)
        XCTAssertEqual(try settings.requestAPIConfig(keys: keys)?.apiKey, "")
        XCTAssertNil(settings.apiSetupProblem(keys: keys))
    }

    func testConsentCoversExactlyOnePairAndDoesntRewriteTheKey() throws {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        XCTAssertEqual(keys.allow(b, for: id, insteadOf: binding(URL(string: "https://c.example")!)), .changedMeanwhile)
        assertRefused(for: b)
        XCTAssertEqual(keys.allow(b, for: id, insteadOf: binding(a)), .done)
        XCTAssertNil(fake.writes.last?[kSecValueData as String])
        XCTAssertEqual(try key(for: b), Self.keyA)
        assertRefused(for: a)
    }

    func testNoAddressNoKey() {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: nil), .noAddress)
        XCTAssertEqual(keys.save(" ", for: id, address: a), .noAddress)
        XCTAssertTrue(fake.writes.isEmpty)
    }

    func testARunningTaskLocksItsKeyAndAddressOnly() {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        keys.isInUse = { [id] in $0 == id }
        settings.isConnectionInUse = { [id] in $0 == id }
        XCTAssertEqual(keys.save(Self.keyB, for: id, address: a), .inUse)
        XCTAssertEqual(keys.remove(id), .inUse)
        XCTAssertEqual(keys.allow(b, for: id, insteadOf: binding(a)), .inUse)
        XCTAssertFalse(settings.setBaseURL(b.absoluteString, for: .customOpenAI))
        XCTAssertEqual(settings.keyAddress(for: .customOpenAI), a)
        XCTAssertEqual(fake.value(id), Self.keyA)
        XCTAssertEqual(keys.save(Self.keyB, for: "openai", address: ModelPreset.openai.baseURL), .done, "another connection can be saved")
    }

    // MARK: Keys from 0.5.1

    func testAnOldKeyGetsTheAddressItWasUsedWithAndIsNotRewritten() throws {
        fake.addLegacy(Self.keyA, account: id)
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        keys.recordLegacyAddresses(settings.legacyKeyAddresses)
        // Edited, and even restarted, before the key was first read.
        settings.setBaseURL(b.absoluteString, for: .customOpenAI)
        let restarted = makeStore()
        restarted.recordLegacyAddresses(settings.legacyKeyAddresses)
        XCTAssertEqual(restarted.status(for: id, address: b), .otherAddress(binding(a)))
        assertRefused(restarted, for: b)
        XCTAssertEqual(try key(restarted, for: a), Self.keyA)
        XCTAssertEqual(fake.binding(id), binding(a))
        XCTAssertTrue(fake.writes.allSatisfy { $0[kSecValueData as String] == nil }, "only the address was added")
    }

    func testAnInterruptedMigrationFinishesLater() throws {
        fake.addLegacy(Self.keyA, account: id)
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        keys.recordLegacyAddresses(settings.legacyKeyAddresses)
        fake.failsWrites = true
        XCTAssertEqual(try key(for: a), Self.keyA)
        assertRefused(for: b)
        XCTAssertNil(fake.binding(id))
        fake.failsWrites = false
        XCTAssertEqual(try key(makeStore(), for: a), Self.keyA)
        XCTAssertEqual(fake.binding(id), binding(a))
    }

    func testAnOldKeyWithoutAReliableAddressNeedsConfirmation() throws {
        fake.addLegacy(Self.keyA, account: id)
        keys.recordLegacyAddresses(settings.legacyKeyAddresses) // No address was ever entered.
        XCTAssertNil(settings.legacyKeyAddresses[id])
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        XCTAssertEqual(keys.status(for: id), .otherAddress(nil))
        assertRefused(for: a)
        XCTAssertEqual(keys.allow(a, for: id, insteadOf: nil), .done)
        XCTAssertEqual(try key(for: a), Self.keyA)
    }

    // MARK: Denied, absent, present

    func testADeniedReadIsNotAMissingKeyAndTryAgainWorksAtOnce() async throws {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        let store = makeStore()
        fake.deniesValues = true
        assertRefused(store, for: a, .unreadable(provider: "Test"))
        XCTAssertEqual(store.status(for: id, address: a), .unreadable)
        await waitUntilTrue { store.revision == 1 }
        let reads = fake.valueReads
        assertRefused(store, for: a, .unreadable(provider: "Test"))
        XCTAssertEqual(fake.valueReads, reads, "automatic attempts wait")

        fake.deniesValues = false
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        XCTAssertEqual(store.retry(id), .present, "no waiting for the user")
        XCTAssertEqual(try key(store, for: a), Self.keyA)
        await waitUntilTrue { store.revision > 1 }
    }

    func testAFailedLookUpIsNotRememberedAsAbsence() {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        let store = makeStore()
        fake.isLocked = true
        XCTAssertEqual(store.status(for: id, address: a), .unreadable)
        fake.isLocked = false
        store.retry(id)
        XCTAssertEqual(store.status(for: id, address: a), .present)
        XCTAssertEqual(store.status(for: "openai", address: a), .absent)
    }

    func testAskingForTheStatusNeverReadsTheValue() {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        let store = makeStore()
        _ = store.status(for: id, address: a)
        _ = store.hasKey(for: id, address: b)
        XCTAssertEqual(fake.valueReads, 0)
    }

    private func waitUntilTrue(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    // MARK: Environment and debug modes

    func testTheEnvironmentOnlyCountsWhereItIsAllowed() throws {
        let variables = ["GLIDE_CUSTOM_OPENAI_API_KEY": Self.keyB]
        let debug = makeStore(environment: variables)
        debug.recordStartupAddresses([id: a])
        XCTAssertEqual(debug.status(for: id, address: a), .environment)
        XCTAssertEqual(try key(debug, for: a), Self.keyB)
        let release = makeStore(environment: variables, allowsEnvironment: false)
        release.recordStartupAddresses([id: a])
        XCTAssertNil(release.environmentKey(for: id))
        XCTAssertFalse(release.hasKey(for: id, address: a))
        XCTAssertEqual(release.status(for: id, address: a), .absent)
        XCTAssertEqual(try key(release, for: a), "")
    }

    func testAnEnvironmentKeyNeverReachesAnAddressEnteredLater() throws {
        let store = makeStore(environment: ["GLIDE_CUSTOM_OPENAI_API_KEY": Self.keyB, "GLIDE_OPENAI_API_KEY": Self.keyB])
        store.recordStartupAddresses([id: a])
        store.recordStartupAddresses([id: b]) // Too late to change it.
        settings.model = "custom-openai/m"
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        XCTAssertEqual(try settings.requestAPIConfig(keys: store)?.apiKey, Self.keyB)
        settings.setBaseURL(b.absoluteString, for: .customOpenAI)
        XCTAssertEqual(store.status(for: id, address: b), .absent)
        XCTAssertFalse(store.hasKey(for: id, address: b))
        XCTAssertEqual(try settings.requestAPIConfig(keys: store)?.apiKey, "")
        XCTAssertEqual(store.save(Self.keyA, for: id, address: b), .done)
        XCTAssertEqual(try key(store, for: b), Self.keyA, "the key saved for the new address")
        XCTAssertEqual(store.status(for: "openai", address: ModelPreset.openai.baseURL), .environment, "a fixed address needs no record")
        XCTAssertEqual(store.status(for: id, address: nil), .otherAddress(binding(b)))
    }

    // MARK: The command bar's hint

    func testTheHintOffersTheStepThatFixesTheKey() {
        settings.model = "openai/gpt-x"
        let address = ModelPreset.openai.baseURL
        XCTAssertEqual(settings.apiKeyRepair(keys: keys), .enterKey)
        XCTAssertNotNil(settings.apiSetupProblem(keys: keys))
        XCTAssertEqual(keys.save(Self.keyA, for: "openai", address: address), .done)
        XCTAssertNil(settings.apiKeyRepair(keys: keys))
        XCTAssertNil(settings.apiSetupProblem(keys: keys))
        XCTAssertEqual(keys.remove("openai"), .done)
        XCTAssertEqual(settings.apiKeyRepair(keys: keys), .enterKey)

        XCTAssertEqual(keys.save(Self.keyA, for: "openai", address: address), .done)
        let restarted = makeStore()
        fake.deniesValues = true
        XCTAssertThrowsError(try settings.requestAPIConfig(keys: restarted))
        XCTAssertEqual(settings.apiKeyRepair(keys: restarted), .retryRead)
        XCTAssertNotNil(settings.apiSetupProblem(keys: restarted))
        restarted.retry("openai")
        XCTAssertEqual(settings.apiKeyRepair(keys: restarted), .retryRead, "refused again")
        fake.deniesValues = false
        restarted.retry("openai")
        XCTAssertNil(settings.apiKeyRepair(keys: restarted))
    }

    func testTheHintLeavesOtherProblemsAlone() {
        settings.setBaseURL("http://localhost:8000/v1", for: .customOpenAI)
        settings.model = "custom-openai/m"
        XCTAssertNil(settings.apiKeyRepair(keys: keys), "an optional key")
        settings.setBaseURL("", for: .customOpenAI)
        XCTAssertNil(settings.apiKeyRepair(keys: keys), "the address comes first")
        settings.model = "codex/gpt-6.3-astra"
        XCTAssertNil(settings.apiKeyRepair(keys: keys))
    }

    func testDebugModesNeverSendASavedKeyToAnotherAddress() throws {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        settings.setBaseURL(b.absoluteString, for: .customOpenAI)
        XCTAssertEqual(try DebugOptions.apiKey(for: .customOpenAI, baseURL: b, settings: settings, keys: keys), "")
        XCTAssertThrowsError(try DebugOptions.apiKey(for: .customOpenAI, baseURL: nil, settings: settings, keys: keys))
        let refused = DebugOptions.apiConfig(for: "custom-openai/m", baseURL: nil, settings: settings, keys: keys)
        XCTAssertNil(refused.config)
        XCTAssertFalse(try XCTUnwrap(refused.problem).contains(Self.keyA))
    }

    func testListingInDebugStopsBeforeTheRequest() async {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        settings.setBaseURL(b.absoluteString, for: .customOpenAI)
        var lines: [String] = []
        let code = await ModelListing.run(arguments: ["Glide", "--list-models", id], settings: settings, keys: keys, listProviderModels: { _, _ in
            XCTFail("asked the server")
            return []
        }, emit: { lines.append($0) })
        XCTAssertEqual(code, 1)
        XCTAssertFalse(lines.joined().contains(Self.keyA))
    }

    // MARK: A running task

    func testATaskKeepsItsServerAndKeyWhateverIsPickedMeanwhile() throws {
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        settings.model = "custom-openai/m"
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        let pin = APIConnectionPin()
        func config(launching: Bool = false, busy: Bool = true) throws -> HTTPModelConfig? {
            try pin.config(settings: settings, keys: keys, isLaunching: launching, isBusy: busy)
        }
        XCTAssertEqual(try config(launching: true)?.baseURL, a)
        settings.setBaseURL(b.absoluteString, for: .customOpenAI)
        XCTAssertEqual(try config()?.baseURL, a)
        XCTAssertEqual(try config()?.apiKey, Self.keyA)
        settings.model = "openai/gpt-x"
        XCTAssertEqual(try config()?.baseURL, a, "the missing OpenAI key is no concern of this task")
    }

    func testWarmingUpForAnotherServerDoesntBecomeTheTasksConnection() throws {
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        settings.model = "custom-openai/m"
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        let pin = APIConnectionPin()
        _ = try pin.config(settings: settings, keys: keys, isLaunching: true, isBusy: false)
        // Looked at another provider and came back before the settings change was noticed.
        settings.model = "ollama/qwen"
        _ = try pin.config(settings: settings, keys: keys, isLaunching: false, isBusy: false)
        settings.model = "custom-openai/m"
        XCTAssertEqual(try pin.config(settings: settings, keys: keys, isLaunching: false, isBusy: true)?.baseURL, a)
    }

    func testAnotherKeyOrServerIsAnotherConnectionAtOnce() {
        settings.setBaseURL(a.absoluteString, for: .customOpenAI)
        settings.model = "custom-openai/m"
        let start = settings.agentSettings(keys: keys).connection
        XCTAssertEqual(settings.agentSettings(keys: keys).connection, start)
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        let saved = settings.agentSettings(keys: keys).connection
        XCTAssertNotEqual(saved, start)
        settings.setBaseURL(b.absoluteString, for: .customOpenAI)
        XCTAssertNotEqual(settings.agentSettings(keys: keys).connection, saved)
        XCTAssertFalse("\(String(describing: saved))".contains(Self.keyA))
    }

    // MARK: The field in Settings

    private func makeEditor(tested: @escaping @Sendable () -> Void = {}, listed: @escaping @Sendable () -> Void = {})
        -> (UIProviderSetup, UIProviderSetupState) {
        let state = UIProviderSetupState(testConnection: { _ in
            tested()
            return ModelConnectionTest(ok: true, firstTokenMs: 1, totalMs: 1, message: "ok")
        }, listProviderModels: { _, _ in
            listed()
            return ["m"]
        })
        state.reset(for: .customOpenAI, settings: settings)
        return (UIProviderSetup(preset: .customOpenAI, settings: settings, keys: keys, state: state), state)
    }

    func testTestingAndListingStopAtAKeyForAnotherAddress() async throws {
        XCTAssertEqual(keys.save(Self.keyA, for: id, address: a), .done)
        settings.setBaseURL(b.absoluteString, for: .customOpenAI)
        settings.model = "custom-openai/m"
        let (editor, state) = makeEditor(tested: { XCTFail("tested") }, listed: { XCTFail("listed") })
        XCTAssertNotNil(editor.testBlocker)
        XCTAssertFalse(editor.canList)
        XCTAssertTrue(editor.showsKeyField)
        editor.runTest()
        editor.refreshModels()
        await Task.yield()
        XCTAssertFalse(state.testing)
        XCTAssertFalse(state.refreshing)
        XCTAssertNotNil(state.listError)
    }

    func testAnotherConnectionClearsTheListAndTheTest() async {
        settings.setBaseURL("http://localhost:8000/v1", for: .customOpenAI)
        settings.model = "custom-openai/m"
        let (editor, state) = makeEditor()
        editor.refreshModels()
        editor.runTest()
        await waitUntilTrue { !state.fetchedModels.isEmpty && state.testResult != nil }
        state.connectionChanged()
        XCTAssertTrue(state.fetchedModels.isEmpty)
        XCTAssertNil(state.testResult)
    }

    func testTheFieldTellsTheStatesApartInBothLanguages() {
        for language in [InterfaceLanguage.english, .polish] {
            L10n.setSelection(language)
            func display(_ status: APIKeyStatus, requiresKey: Bool = true) -> APIKeyFieldDisplay {
                APIKeyFieldDisplay(status: status, presetID: id, address: binding(b), requiresKey: requiresKey)
            }
            let states = [display(.absent), display(.present), display(.unreadable), display(.otherAddress(binding(a))), display(.otherAddress(nil))]
            XCTAssertEqual(Set(states.map(\.title)).count, states.count)
            XCTAssertEqual(states.map(\.actions), [[], [.remove], [.tryAgain, .remove], [.allowAddress, .remove], [.allowAddress, .remove]])
            XCTAssertTrue(states[3].detail.contains("https://a.example") && states[3].detail.contains("https://b.example"), states[3].detail)
            XCTAssertFalse(display(.environment).acceptsKey)
            XCTAssertEqual(display(.absent, requiresKey: false).tone, .neutral)
            let noAddress = APIKeyFieldDisplay(status: .absent, presetID: id, address: nil, requiresKey: true)
            XCTAssertFalse(noAddress.acceptsKey)
            for change in [APIKeyChange.inUse, .noAddress, .changedMeanwhile, .keychainRefused] { XCTAssertNotNil(change.problem) }
            XCTAssertNil(APIKeyChange.done.problem)
        }
    }
}
