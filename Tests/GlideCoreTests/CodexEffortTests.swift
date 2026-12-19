import os
import XCTest
@testable import GlideCore

/// The reasoning level picked for a Codex model reaches `turn/start`: for agent turns (through
/// `HTTPModelConfig.reasoningEffort`) and for Astra clip descriptions (`CodexMedia`). Fake server only.
final class CodexEffortMediaTests: XCTestCase {
    private let frame = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01])
    private let wav = Data("RIFF\u{0}\u{0}\u{0}\u{0}WAVEfmt ".utf8)

    private func sentEffort(_ effort: String?) async throws -> String? {
        let server = FakeCodexServer(turnScript: FakeCodexServer.replying("A window opens."))
        let launcher = FakeCodexLauncher(server: server)
        if let effort {
            _ = try await CodexMedia.analyze(prompt: "Describe", frames: [frame], audioWAV: wav, effort: effort, launcher: launcher)
        } else {
            _ = try await CodexMedia.analyze(prompt: "Describe", frames: [frame], audioWAV: wav, launcher: launcher)
        }
        XCTAssertEqual(server.params(of: "thread/start")?["model"] as? String, "gpt-6.3-astra")
        return server.params(of: "turn/start")?["effort"] as? String
    }

    func testClipDescriptionUsesThePickedLevel() async throws {
        let picked = try await sentEffort("xhigh")
        XCTAssertEqual(picked, "xhigh")
        let persistent = try await sentEffort("persistent")
        XCTAssertEqual(persistent, "persistent")
    }

    func testOldCallAndBlankLevelStayLow() async throws {
        let old = try await sentEffort(nil)
        XCTAssertEqual(old, "low", "callers of the old API keep their behavior")
        let blank = try await sentEffort("  ")
        XCTAssertEqual(blank, CodexMedia.defaultEffort)
    }
}

@MainActor
final class CodexEffortSessionTests: XCTestCase {
    private var session: HTTPModelSession?
    private var results = 0

    override func tearDown() async throws {
        session?.shutdown()
        session = nil
        CodexTransport.setLauncherForTesting(nil)
    }

    /// Each turn reads the configuration again: a level picked right before sending is the one sent.
    func testEachTurnSendsTheConfiguredLevel() async throws {
        let factory = FakeCodexFactory([FakeCodexServer.replying("one\n"), FakeCodexServer.replying("two\n")])
        CodexTransport.setLauncherForTesting(factory)
        let current = OSAllocatedUnfairLock(initialState: "high")
        let session = HTTPModelSession(configProvider: {
            var config = ModelPreset.codex.makeConfig(model: "gpt-6.3-astra", systemPrompt: "SYS")
            config.reasoningEffort = current.withLock { $0 }
            return config
        }, effortStore: .inMemoryOnly)
        session.eventHandler = { [weak self] event in
            if case .result = event { MainActor.assumeIsolated { self?.results += 1 } }
        }
        self.session = session

        try session.send(text: "first", imageJPEG: nil, priority: nil)
        await waitUntil("first result") { self.results >= 1 }
        current.withLock { $0 = "persistent" }
        try session.send(text: "second", imageJPEG: nil, priority: nil)
        await waitUntil("second result") { self.results >= 2 }

        XCTAssertEqual(factory.servers.count, 2)
        XCTAssertEqual(factory.servers[0].params(of: "turn/start")?["effort"] as? String, "high")
        XCTAssertEqual(factory.servers[1].params(of: "turn/start")?["effort"] as? String, "persistent",
                       "levels outside the HTTP fallback ladder are sent as they are")
    }
}
