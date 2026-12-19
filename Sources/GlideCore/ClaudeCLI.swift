import Foundation
import os

/// Finds the user's Claude Code CLI, reports whether it is installed and signed in, and builds
/// the launch configuration for the agent's backend process.
public enum ClaudeCLI {

    struct Environment: Sendable {
        var homeDirectory: @Sendable () -> String
        var directoryContents: @Sendable (String) -> [String]?
        var isExecutableFile: @Sendable (String) -> Bool
        var fileExists: @Sendable (String) -> Bool
        var fileData: @Sendable (String) -> Data?
        var processEnvironment: @Sendable () -> [String: String]
        var workingDirectory: @Sendable () -> String
        var runProcess: @Sendable (_ executable: String, _ arguments: [String], _ environment: [String: String]?, _ workingDirectory: String?, _ timeout: TimeInterval) -> ClaudeProcessOutput?
        var isMainThread: @Sendable () -> Bool
        var now: @Sendable () -> Date

        static let live = Environment(
            homeDirectory: { NSHomeDirectory() },
            directoryContents: { try? FileManager.default.contentsOfDirectory(atPath: $0) },
            isExecutableFile: { ClaudeCLI.isExecutableFile($0) },
            fileExists: { FileManager.default.fileExists(atPath: $0) },
            fileData: { FileManager.default.contents(atPath: $0) },
            processEnvironment: { ProcessInfo.processInfo.environment },
            workingDirectory: { ClaudeCLI.defaultWorkingDirectory() },
            runProcess: { ClaudeProcessRunner.run($0, $1, environment: $2, workingDirectory: $3, timeout: $4) },
            isMainThread: { Thread.isMainThread },
            now: { Date() }
        )
    }

    public final class Locator: @unchecked Sendable {
        private struct DetectionCache: Sendable {
            var path: String?
            var lastShellMiss: Date?
        }

        private let environment: Environment
        private let detectionCache = OSAllocatedUnfairLock(initialState: DetectionCache())
        private let shellMissCacheInterval: TimeInterval = 60
        private let shellLookupQueue = DispatchQueue(label: "app.hyperglide.claude.locate", qos: .userInitiated)

        init(environment: Environment) {
            self.environment = environment
        }

        public func locate(override: String) -> String? {
            if let path = overridePath(override) { return path }
            return autoDetect(allowLoginShell: !environment.isMainThread())
        }

        /// Checks `override`, the in-memory cache, and well-known install paths (`stat` only; never runs a shell).
        public func cachedOrWellKnown(override: String) -> String? {
            if let path = overridePath(override) { return path }
            return cachedOrWellKnown()
        }

        public func resolve(override: String) async -> String? {
            if let known = cachedOrWellKnown(override: override) { return known }
            return await runOffMain { self.locate(override: override) }
        }

        public func status(override: String) async -> ClaudeStatus {
            let located: String?
            let cwd: String
            if let known = cachedOrWellKnown(override: override) {
                located = known
                cwd = await runOffMain { self.environment.workingDirectory() }
            } else {
                (located, cwd) = await runOffMain { (self.locate(override: override), self.environment.workingDirectory()) }
            }
            guard let path = located else {
                return ClaudeStatus(detail: L10n.tr("claude.status.not_installed_detail"))
            }
            let env = ClaudeLaunchConfig.sanitizedEnvironment(environment.processEnvironment())
            async let version = runOffMain {
                self.environment.runProcess(path, ["--version"], env, cwd, 5)
            }
            async let auth = runOffMain {
                self.environment.runProcess(path, ["auth", "status"], env, cwd, 5)
            }
            async let saved = runOffMain { self.hasSavedLogin() }
            let apiKey = env["ANTHROPIC_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ClaudeCLI.interpretStatus(path: path, version: await version, auth: await auth,
                                             hasAPIKey: !apiKey.isEmpty, hasSavedLogin: await saved)
        }

        func makeLaunchConfig(settings: AgentSettings, workingDirectory: () -> String) -> ClaudeLaunchConfig? {
            guard let path = locate(override: settings.claudePath) else { return nil }
            let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let effort = settings.effort.trimmingCharacters(in: .whitespacesAndNewlines)
            return ClaudeLaunchConfig(
                executablePath: path,
                model: model.isEmpty ? "haiku" : model,
                effort: effort.isEmpty ? "low" : effort,
                systemPrompt: SystemPrompt.build(customInstructions: settings.customInstructions),
                workingDirectory: workingDirectory()
            )
        }

        private func overridePath(_ override: String) -> String? {
            let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let path = (trimmed as NSString).expandingTildeInPath
            return environment.isExecutableFile(path) ? path : nil
        }

        func autoDetect(allowLoginShell: Bool) -> String? {
            if let found = cachedOrWellKnown() { return found }
            guard allowLoginShell, !shellRecentlyMissed() else { return nil }
            return shellLookupQueue.sync {
                if let found = cachedOrWellKnown() { return found }
                guard !shellRecentlyMissed() else { return nil }
                if let found = loginShellLookup() {
                    detectionCache.withLock { $0.path = found; $0.lastShellMiss = nil }
                    return found
                }
                detectionCache.withLock { $0.lastShellMiss = environment.now() }
                return nil
            }
        }

        private func cachedOrWellKnown() -> String? {
            if let cached = detectionCache.withLock({ $0.path }) {
                if environment.isExecutableFile(cached) { return cached }
                detectionCache.withLock { $0.path = nil }
            }
            if let found = candidatePaths(home: environment.homeDirectory()).first(where: environment.isExecutableFile) {
                detectionCache.withLock { $0.path = found }
                return found
            }
            return nil
        }

        private func shellRecentlyMissed() -> Bool {
            detectionCache.withLock { cache in
                cache.lastShellMiss.map { environment.now().timeIntervalSince($0) < shellMissCacheInterval } ?? false
            }
        }

        func candidatePaths(home: String) -> [String] {
            var paths = [
                "\(home)/.local/bin/claude",
                "\(home)/.claude/local/claude",
                "/opt/homebrew/bin/claude",
                "/usr/local/bin/claude",
                "\(home)/.npm-global/bin/claude",
                "\(home)/.bun/bin/claude",
            ]
            paths += nvmCandidates(home: home)
            return paths
        }

        func nvmCandidates(home: String) -> [String] {
            let root = "\(home)/.nvm/versions/node"
            guard let versions = environment.directoryContents(root) else { return [] }
            return versions
                .filter { !$0.hasPrefix(".") }
                .map { (name: $0, version: ClaudeCLI.versionComponents($0)) }
                .sorted { $1.version.lexicographicallyPrecedes($0.version) }
                .map { "\(root)/\($0.name)/bin/claude" }
        }

        private func loginShellLookup() -> String? {
            let env = ClaudeLaunchConfig.sanitizedEnvironment(environment.processEnvironment())
            guard let output = environment.runProcess("/bin/zsh", ["-lc", "command -v claude"], env, nil, 3),
                  !output.timedOut, output.status == 0
            else { return nil }
            return output.stdout
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last { $0.hasPrefix("/") && environment.isExecutableFile($0) }
        }

        func hasSavedLogin() -> Bool {
            let home = environment.homeDirectory()
            let procEnv = environment.processEnvironment()
            let configDir = procEnv["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.claude"
            if environment.fileExists(configDir + "/.credentials.json") { return true }
            let lookup = environment.runProcess("/usr/bin/security",
                                                ["find-generic-password", "-s", "Claude Code-credentials"],
                                                procEnv, home, 3)
            if let lookup, !lookup.timedOut, lookup.status == 0 { return true }
            if let data = environment.fileData(home + "/.claude.json"),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let account = obj["oauthAccount"] as? [String: Any], !account.isEmpty {
                return true
            }
            return false
        }
    }

    public static let sharedLocator = Locator(environment: .live)

    // MARK: Locating the binary

    /// The `claude` binary to run: `override` (with `~` expanded) when it names an executable file,
    /// otherwise an auto-detected install. Returns nil when Claude Code can't be found.
    ///
    /// Auto-detection checks the usual install locations first (cheap `stat` calls) and only then
    /// asks a login shell, which can take seconds. The shell is never asked on the main thread: there
    /// this only finds a cached or well-known install, so await ``resolve(override:)`` first (and
    /// after a nil) when a login shell may be needed. Results are cached for later calls.
    public static func locate(override: String) -> String? {
        sharedLocator.locate(override: override)
    }

    /// The cached path or first well-known install (`stat` calls only; never launches a shell).
    public static func cachedOrWellKnown(override: String) -> String? {
        sharedLocator.cachedOrWellKnown(override: override)
    }

    /// ``locate(override:)`` off the main thread, including the login-shell lookup if needed. Later
    /// calls (on any thread) find the result in the cache.
    public static func resolve(override: String) async -> String? {
        await sharedLocator.resolve(override: override)
    }

    /// Searches the cache and the usual install locations, then (if allowed) a login shell's PATH.
    static func autoDetect(allowLoginShell: Bool) -> String? {
        sharedLocator.autoDetect(allowLoginShell: allowLoginShell)
    }

    /// Well-known install locations, most common first.
    static func candidatePaths(home: String = NSHomeDirectory()) -> [String] {
        sharedLocator.candidatePaths(home: home)
    }

    /// `~/.nvm/versions/node/*/bin/claude`, newest Node version first.
    static func nvmCandidates(home: String) -> [String] {
        sharedLocator.nvmCandidates(home: home)
    }

    /// "v20.11.1" → [20, 11, 1]. Non-numeric parts count as 0.
    static func versionComponents(_ name: String) -> [Int] {
        let trimmed = name.hasPrefix("v") ? String(name.dropFirst()) : name
        return trimmed.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
    }

    static func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    // MARK: Status

    /// Whether the CLI is installed and signed in. Runs `claude --version` and `claude auth status`
    /// concurrently off the main thread (5 s timeout each). Never throws; problems end up in `detail`.
    public static func status(override: String) async -> ClaudeStatus {
        await sharedLocator.status(override: override)
    }

    /// Whether Claude Code has a stored sign-in on this Mac: its Keychain item (looked up by name only;
    /// the secret is never read), a credentials file, or an account in ~/.claude.json. `claude auth status`
    /// can say "not logged in" when it can't read the Keychain from where it was started, even though the
    /// same CLI works in the user's Terminal, so a stored login counts as signed in. A real auth failure
    /// still shows up as an error on the first request.
    static func hasSavedLogin() -> Bool {
        sharedLocator.hasSavedLogin()
    }

    /// Builds a `ClaudeStatus` from the two commands' output (pure; unit-tested).
    static func interpretStatus(path: String, version: ClaudeProcessOutput?, auth: ClaudeProcessOutput?,
                                hasAPIKey: Bool, hasSavedLogin: Bool = false) -> ClaudeStatus {
        var status = ClaudeStatus(cliPath: path)
        if let version, !version.timedOut, version.status == 0 {
            status.version = parseVersion(version.stdout)
        }
        let parsed = auth.flatMap { $0.timedOut ? nil : parseAuthStatus(stdout: $0.stdout, stderr: $0.stderr) }
        status.loggedIn = parsed?.loggedIn ?? false
        status.authMethod = parsed?.authMethod
        if !status.loggedIn && hasAPIKey {
            status.loggedIn = true
            status.authMethod = "api_key"
        }
        if !status.loggedIn && hasSavedLogin {
            status.loggedIn = true
            status.authMethod = "claude.ai"
            status.detail = L10n.tr("claude.status.saved_login")
            return status
        }
        if status.loggedIn {
            status.detail = describeSignIn(method: status.authMethod, provider: parsed?.apiProvider)
        } else if parsed?.loggedIn == false {
            status.detail = L10n.tr("claude.status.not_signed_in_detail")
        } else if auth?.timedOut == true {
            status.detail = L10n.tr("claude.status.auth_timed_out")
        } else if version == nil || version?.timedOut == true || version?.status != 0 {
            status.detail = L10n.format("claude.status.broken_install", path)
        } else {
            status.detail = L10n.tr("claude.status.unknown_auth")
        }
        return status
    }

    /// "2.1.337 (Claude Code)" → "2.1.337". Falls back to the first line.
    static func parseVersion(_ output: String) -> String? {
        guard let line = output.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty })
        else { return nil }
        if let token = line.split(separator: " ").first(where: { $0.first?.isNumber == true }) {
            return String(token)
        }
        return String(line.prefix(40))
    }

    struct AuthInfo: Equatable {
        var loggedIn: Bool?
        var authMethod: String?
        var apiProvider: String?
    }

    /// Reads `claude auth status` output: JSON (possibly surrounded by noise), else plain text.
    static func parseAuthStatus(stdout: String, stderr: String) -> AuthInfo? {
        if let start = stdout.firstIndex(of: "{"), let end = stdout.lastIndex(of: "}"), start < end,
           let obj = (try? JSONSerialization.jsonObject(with: Data(stdout[start...end].utf8))) as? [String: Any] {
            var info = AuthInfo()
            switch obj["loggedIn"] {
            case let b as Bool: info.loggedIn = b
            case let s as String: info.loggedIn = ["true", "yes", "1"].contains(s.lowercased())
            default: break
            }
            info.authMethod = (obj["authMethod"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            info.apiProvider = obj["apiProvider"] as? String
            return info
        }
        let text = (stdout + "\n" + stderr).lowercased()
        if text.contains("not logged in") || text.contains("not signed in") || text.contains("logged out") {
            return AuthInfo(loggedIn: false)
        }
        if text.contains("logged in") || text.contains("signed in") {
            return AuthInfo(loggedIn: true)
        }
        return nil
    }

    static func describeSignIn(method: String?, provider: String?) -> String {
        if let provider, !provider.isEmpty, provider.lowercased() != "firstparty" {
            let names = ["bedrock": "Amazon Bedrock", "vertex": "Google Vertex AI", "foundry": "Microsoft Foundry"]
            return L10n.format("claude.signin.provider", names[provider.lowercased()] ?? provider)
        }
        let m = (method ?? "").lowercased()
        if m.contains("claude.ai") || m.contains("claudeai") || m.contains("oauth") || m.contains("subscription") {
            return L10n.tr("claude.signin.claude_ai")
        }
        if m.contains("api") {
            return L10n.tr("claude.signin.api_key")
        }
        if m.contains("console") {
            return L10n.tr("claude.signin.console")
        }
        return m.isEmpty || m == "none"
            ? L10n.tr("claude.signin.generic")
            : L10n.format("claude.signin.generic_method", method ?? "")
    }

    // MARK: Launch configuration

    /// `~/Library/Application Support/Hyperglide/workspace`, created on demand. The CLI runs here so
    /// it never picks up a project's CLAUDE.md or settings.
    public static func workspaceDirectory(in baseDirectory: URL? = nil) -> URL {
        let base = baseDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Hyperglide/workspace", isDirectory: true)
    }

    public static func defaultWorkingDirectory(in directory: URL = ClaudeCLI.workspaceDirectory()) -> String {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory.path
        } catch {
            claudeCLILog.error("Couldn't create the workspace directory: \(error.localizedDescription, privacy: .public)")
            return NSTemporaryDirectory()
        }
    }

    /// The launch configuration for `settings`, or nil when the CLI can't be found. On the main thread
    /// it never runs the login-shell lookup (see ``locate(override:)``); await ``resolve(override:)``
    /// first when that may be needed.
    public static func makeLaunchConfig(settings: AgentSettings) -> ClaudeLaunchConfig? {
        makeLaunchConfig(settings: settings, workingDirectory: { defaultWorkingDirectory() })
    }

    static func makeLaunchConfig(settings: AgentSettings, workingDirectory: () -> String) -> ClaudeLaunchConfig? {
        sharedLocator.makeLaunchConfig(settings: settings, workingDirectory: workingDirectory)
    }

    // MARK: Helpers

    private static func runOffMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}

/// Coordinates launch-time `claude` discovery, immediate prewarm, and non-blocking status checks.
@MainActor
public final class ClaudeStartupCoordinator {
    private let locator: ClaudeCLI.Locator
    private let prewarm: @MainActor () -> Void
    private let onStatus: @MainActor (ClaudeStatus) -> Void

    private(set) var detectedPath: String?
    private var lookupTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?

    public var isLookingUp: Bool { lookupTask != nil }

    public init(locator: ClaudeCLI.Locator = ClaudeCLI.sharedLocator,
                prewarm: @escaping @MainActor () -> Void,
                onStatus: @escaping @MainActor (ClaudeStatus) -> Void = { _ in }) {
        self.locator = locator
        self.prewarm = prewarm
        self.onStatus = onStatus
    }

    /// Cheap `stat`/cache lookup on the main thread; never spawns a subprocess.
    public func knownPath(override: String) -> String? {
        if let path = locator.cachedOrWellKnown(override: override) {
            detectedPath = path
            return path
        }
        detectedPath = nil
        return nil
    }

    /// Resolves `claude` off the main thread once, then pre-warms immediately if found.
    public func locateInBackground(override: String = "") {
        guard lookupTask == nil else { return }
        lookupTask = Task { [weak self] in
            guard let self else { return }
            let path = await self.locator.resolve(override: override)
            self.lookupTask = nil
            self.detectedPath = path
            if path != nil {
                self.prewarm()
            }
        }
    }

    /// Prepares discovery for launch: cheap `stat` first, falling back to one background lookup only when absent.
    public func prepare(usesClaudeCode: Bool, override: String) {
        guard usesClaudeCode else { return }
        if knownPath(override: override) == nil {
            locateInBackground(override: override)
        }
    }

    /// Pre-warms immediately unless a Claude Code background lookup is still resolving the path.
    public func prewarmIfReady(usesClaudeCode: Bool) {
        guard !usesClaudeCode || !isLookingUp else { return }
        prewarm()
    }

    /// Full launch sequence: cheap `stat` + immediate prewarm, then async non-blocking status check.
    public func launch(usesClaudeCode: Bool, override: String) {
        prepare(usesClaudeCode: usesClaudeCode, override: override)
        prewarmIfReady(usesClaudeCode: usesClaudeCode)
        guard usesClaudeCode else { return }
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            guard let self else { return }
            await self.waitForLookup()
            let status = await self.locator.status(override: override)
            guard !Task.isCancelled else { return }
            self.onStatus(status)
        }
    }

    public func waitForLookup() async {
        await lookupTask?.value
    }

    func waitForStatusForTesting() async {
        await lookupTask?.value
        await statusTask?.value
    }
}

private let claudeCLILog = Logger(subsystem: "app.hyperglide", category: "claude")

// MARK: - Short-lived subprocesses

/// Output of a finished (or timed-out) command.
struct ClaudeProcessOutput: Sendable, Equatable {
    var status: Int32
    var stdout: String
    var stderr: String
    var timedOut: Bool
}

/// Runs short helper commands (`claude --version`, a login shell) with a hard timeout.
enum ClaudeProcessRunner {
    /// Runs `executable` synchronously and returns its output, or nil if it couldn't be started.
    /// Blocks the calling thread for at most about `timeout` + 2.5 s; never call it on the main thread.
    static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                    workingDirectory: String? = nil, timeout: TimeInterval) -> ClaudeProcessOutput? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let workingDirectory { process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true) }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            claudeCLILog.error("Couldn't run \(executable, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let stdout = ClaudePipeCollector(stdoutPipe.fileHandleForReading)
        let stderr = ClaudePipeCollector(stderrPipe.fileHandleForReading)

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                _ = exited.wait(timeout: .now() + 1)
            }
        }
        // A grandchild could keep the pipes open; don't wait for EOF forever.
        let out = stdout.collect(waitingUpTo: 0.25)
        let err = stderr.collect(waitingUpTo: 0.25)
        let status: Int32 = process.isRunning ? -1 : process.terminationStatus
        return ClaudeProcessOutput(status: status, stdout: out, stderr: err, timedOut: timedOut)
    }
}

/// Drains a pipe on a background thread into memory.
private final class ClaudePipeCollector: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: Data())
    private let finished = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle) {
        DispatchQueue.global(qos: .userInitiated).async { [state, finished] in
            ClaudePipeReading.readUntilEOF(handle) { chunk in
                let data = Data(chunk)
                state.withLock { $0.append(data) }
            }
            try? handle.close()
            finished.signal()
        }
    }

    func collect(waitingUpTo seconds: TimeInterval) -> String {
        _ = finished.wait(timeout: .now() + seconds)
        return state.withLock { String(decoding: $0, as: UTF8.self) }
    }
}

/// Blocking pipe reads with POSIX `read(2)`: returns as soon as any bytes arrive (unlike
/// `FileHandle.read(upToCount:)`, which waits for the full count) and never raises Objective-C exceptions.
enum ClaudePipeReading {
    static func readUntilEOF(_ handle: FileHandle, bufferSize: Int = 64 * 1024,
                             _ onChunk: (UnsafeRawBufferPointer) -> Void) {
        withExtendedLifetime(handle) {
            let fd = handle.fileDescriptor
            let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 16)
            defer { buffer.deallocate() }
            while true {
                let n = read(fd, buffer.baseAddress, bufferSize)
                if n > 0 {
                    onChunk(UnsafeRawBufferPointer(rebasing: buffer[0..<n]))
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return
                }
            }
        }
    }
}
