import Foundation
import os

let openCodeLog = Logger(subsystem: "app.hyperglide", category: "opencode")

/// Finds the OpenCode CLI (opencode.ai) and runs `opencode serve` the way Glide needs it:
/// - bound to 127.0.0.1 with a random password, so other apps can't use it;
/// - with its own empty config folder and OpenCode's external skills, plugins and project config off, so
///   none of the user's OpenCode setup (MCP servers, skills, plugins) slows the first step down
///   (measured: 23 s → 4 s) or ends up in the prompt; sign-ins (OpenCode's data folder) are kept;
/// - with a "glide" agent: Glide's system prompt, and every tool denied except `read`, which must ask
///   (`agentPermissions`); `OpenCodeSession` rejects every request, so the model only writes commands.
public enum OpenCodeCLI {
    /// The agent Glide defines in the server's config and names in every message.
    public static let agentName = "glide"
    /// The OpenCode provider of a model id without a provider ("deepseek-v4.1-flash-free").
    public static let defaultProvider = "opencode"

    // MARK: Locating the binary

    /// Well-known install locations, most common first (the install script, Homebrew, npm, bun, the app).
    static func candidatePaths(home: String = NSHomeDirectory()) -> [String] {
        [
            "\(home)/.opencode/bin/opencode",
            "/opt/homebrew/bin/opencode",
            "/usr/local/bin/opencode",
            "\(home)/.local/bin/opencode",
            "\(home)/.npm-global/bin/opencode",
            "\(home)/.bun/bin/opencode",
            "/Applications/OpenCode.app/Contents/MacOS/opencode-cli",
        ] + ClaudeCLI.nvmCandidates(home: home).map { ($0 as NSString).deletingLastPathComponent + "/opencode" }
    }

    /// The `opencode` binary: a well-known install, else (off the main thread) a login shell's PATH.
    public static func locate() -> String? {
        if let found = candidatePaths().first(where: ClaudeCLI.isExecutableFile) { return found }
        guard !Thread.isMainThread else { return nil }
        let env = ClaudeLaunchConfig.sanitizedEnvironment(ProcessInfo.processInfo.environment)
        guard let output = ClaudeProcessRunner.run("/bin/zsh", ["-lc", "command -v opencode"], environment: env, timeout: 3),
              !output.timedOut, output.status == 0 else { return nil }
        return output.stdout.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.hasPrefix("/") && ClaudeCLI.isExecutableFile($0) }
    }

    /// `locate()` off the main thread.
    public static func resolve() async -> String? {
        await Task.detached(priority: .userInitiated) { locate() }.value
    }

    // MARK: Model ids

    /// "deepseek-v4.1-flash-free" → ("opencode", "deepseek-v4.1-flash-free");
    /// "github-copilot/gpt-5.4-mini" → ("github-copilot", "gpt-5.4-mini"); "opencode/x" → ("opencode", "x").
    public static func split(model: String) -> (providerID: String, modelID: String) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slash = trimmed.firstIndex(of: "/") else { return (defaultProvider, trimmed) }
        return (String(trimmed[..<slash]), String(trimmed[trimmed.index(after: slash)...]))
    }

    // MARK: Launch settings

    /// Where Glide keeps OpenCode's working folder, config folder and server pid, and in `probes` one folder of each
    /// for every connection test.
    public static func supportDirectory(in baseDirectory: URL? = nil) -> URL {
        let base = baseDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Hyperglide/OpenCode", isDirectory: true)
    }

    /// Where OpenCode 1.x keeps its sign-ins. Glide never opens it, only looks at when it changed
    /// (`OpenCodeSignInMark`).
    static func signInFile(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let data = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (environment["HOME"] ?? NSHomeDirectory()) + "/.local/share"
        return URL(fileURLWithPath: data).appendingPathComponent("opencode/auth.json")
    }

    /// The sign-in file as its metadata shows it now (`OpenCodeSignInMark`), without opening it: tells a model list or
    /// a test made before a sign-in, a sign-out or a renewed token from one made after. An equal mark confirms no
    /// session, and says nothing for a server that keeps its sign-ins elsewhere (`keepsSignInsInFile`).
    public static func currentSignInMark() -> OpenCodeSignInMark { OpenCodeSignInMark(file: signInFile()) }

    /// Whether a server of this version keeps its sign-ins in `signInFile`, so that the file shows a change: a released
    /// 1.x and nothing else. OpenCode 2 only imports the file once and leaves it as it was, whoever signs in later,
    /// and its betas call themselves "0.0.0-beta-…".
    static func keepsSignInsInFile(version: String?) -> Bool {
        let parts = (version ?? "").split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "1" && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }
    }

    /// The agent's prompt: Glide's system prompt plus the example exchange (OpenCode keeps the
    /// conversation itself, so the example can't be sent as earlier messages).
    public static func agentPrompt(systemPrompt: String, exampleUser: String, exampleReply: String) -> String {
        let noTools = "\n\nYou have no tools here, and any working directory or environment details you are shown are "
            + "not part of the task: never read files or call a tool. Write every command as a plain line of text."
        guard !exampleUser.isEmpty, !exampleReply.isEmpty else { return systemPrompt + noTools }
        return systemPrompt + noTools + "\n\n# Example\nThis message:\n\(exampleUser)\n\nis answered with exactly:\n\(exampleReply)"
    }

    /// The "glide" agent's permissions: every tool denied except `read`, which must ask, and Glide
    /// rejects every request (`OpenCodeSession`), so no tool ever runs.
    ///
    /// Why not deny everything: OpenCode's free models answer a request that offers the model no tools with
    /// "Free usage exceeded" (seen with OpenCode 1.18 and deepseek-v4.1-flash-free; turning every tool off
    /// with `tools` or `permission` both did it). One tool that has to ask is accepted and costs about
    /// 800 input tokens. Keys are serialized sorted, so "*" comes before "read" and the later, more specific
    /// rule wins.
    public static let agentPermissions: [String: String] = ["*": "deny", "read": "ask"]

    /// `OPENCODE_CONFIG_CONTENT`: the "glide" agent (prompt, `agentPermissions`), no sharing, no updates.
    public static func configContent(agentPrompt: String,
                                     environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        var config: [String: Any] = [
            "$schema": "https://opencode.ai/config.json",
            "autoupdate": false,
            "share": "disabled",
            "agent": [
                agentName: [
                    "mode": "primary",
                    "description": "Hyperglide: controls the Mac with line commands",
                    "prompt": agentPrompt,
                    "permission": agentPermissions,
                ] as [String: Any],
            ],
        ]
        #if DEBUG
        // Debug builds only: other agent permissions, to compare which tool the free models accept and the
        // model leaves alone. Only "ask" and "deny" are taken: an "allow" rule would run its tool without asking.
        if let raw = environment["GLIDE_OPENCODE_PERMISSIONS"], let data = raw.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: String],
           case let permissions = parsed.filter({ $0.value == "ask" || $0.value == "deny" }), !permissions.isEmpty,
           var agents = config["agent"] as? [String: Any], var agent = agents[agentName] as? [String: Any] {
            agent["permission"] = permissions
            agents[agentName] = agent
            config["agent"] = agents
        }
        // Debug builds only: extra top-level config (e.g. a provider key for tests), never the agent.
        if let extra = environment["GLIDE_OPENCODE_EXTRA_CONFIG"], let data = extra.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for (key, value) in object where key != "agent" { config[key] = value }
        }
        #endif
        let data = (try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The server's environment: the user's (minus parent-session variables), its own config folder, the
    /// switches that keep the user's OpenCode setup out, the password and the config.
    public static func environment(base: [String: String], configHome: URL, password: String,
                                   configContent: String) -> [String: String] {
        var env = ClaudeLaunchConfig.sanitizedEnvironment(base)
        for key in env.keys where key.hasPrefix("OPENCODE_") { env.removeValue(forKey: key) }
        env["XDG_CONFIG_HOME"] = configHome.path
        env["OPENCODE_CONFIG_CONTENT"] = configContent
        env["OPENCODE_SERVER_PASSWORD"] = password
        for flag in ["OPENCODE_DISABLE_CLAUDE_CODE", "OPENCODE_DISABLE_EXTERNAL_SKILLS", "OPENCODE_DISABLE_DEFAULT_PLUGINS",
                     "OPENCODE_DISABLE_PROJECT_CONFIG", "OPENCODE_DISABLE_LSP_DOWNLOAD", "OPENCODE_DISABLE_AUTOUPDATE",
                     "OPENCODE_DISABLE_SHARE"] {
            env[flag] = "1"
        }
        return env
    }

    /// The whole line "opencode server listening on http://127.0.0.1:52811" (any case, line end trimmed) → that URL:
    /// 127.0.0.1 or localhost and a port, nothing else on the line or in the address (no user, path, query or #). Any
    /// other line naming a local address, such as a warning, says nothing about where the server listens.
    public static func listeningURL(in line: String) -> URL? {
        let prefix = "opencode server listening on http://"
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.hasPrefix(prefix) else { return nil }
        let address = text.dropFirst(prefix.count).split(separator: ":", omittingEmptySubsequences: false)
        guard address.count == 2, address[0] == "127.0.0.1" || address[0] == "localhost",
              (1...5).contains(address[1].count), address[1].allSatisfy({ ("0"..."9").contains($0) }),
              let port = Int(address[1]), (1...65535).contains(port) else { return nil }
        return URL(string: "http://\(address[0]):\(port)")
    }

    static func randomPassword() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            return UUID().uuidString + UUID().uuidString
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Models

    /// The models OpenCode offers (`opencode models`), as Glide model names: OpenCode's own without
    /// their provider ("deepseek-v4.1-flash-free"), free ones first, then other signed-in providers'
    /// as "<provider>/<model>".
    public static func listModels(supportDirectory: URL = OpenCodeCLI.supportDirectory()) async throws -> [String] {
        try await listModels(supportDirectory: supportDirectory, locate: { await resolve() }, timeout: 30)
    }

    /// `listModels` with the CLI replaceable (tests). A cancel, also one that comes before anything started, throws
    /// `CancellationError` and stops only the `opencode models` this started (or keeps it from starting); the lookup of
    /// the binary goes on, as it may be shared. The time limit stops it too, and fails like any other error.
    static func listModels(supportDirectory: URL, locate: () async -> String?, timeout: TimeInterval) async throws -> [String] {
        guard let executable = await locate() else { throw OpenCodeError.notInstalled }
        try Task.checkCancellation()
        let configHome = supportDirectory.appendingPathComponent("config", isDirectory: true)
        try? FileManager.default.createDirectory(at: configHome, withIntermediateDirectories: true)
        let env = environment(base: ProcessInfo.processInfo.environment, configHome: configHome,
                              password: randomPassword(), configContent: configContent(agentPrompt: ""))
        let cancellation = ClaudeProcessCancellation()
        let output = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                ClaudeProcessRunner.run(executable, ["models"], environment: env, workingDirectory: NSHomeDirectory(),
                                        timeout: timeout, cancellation: cancellation, stopsDescendants: true)
            }.value
        } onCancel: {
            cancellation.cancel()
        }
        if output?.cancelled == true || Task.isCancelled { throw CancellationError() }
        guard let output, !output.timedOut, output.status == 0 else {
            throw OpenCodeError.failed(L10n.tr("opencode.error.list_failed"))
        }
        return parseModelList(output.stdout)
    }

    static func parseModelList(_ text: String) -> [String] {
        let ids = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter(isModelID)
        let prefix = defaultProvider + "/"
        let own = ids.filter { $0.hasPrefix(prefix) }.map { id -> String in
            // "opencode/x" is listed as "x"; "opencode/team/x" stays whole, as `split` would read "team" as the provider.
            let short = String(id.dropFirst(prefix.count))
            return short.contains("/") ? id : short
        }
        let free = own.filter { $0.hasSuffix("-free") }
        let paid = own.filter { !$0.hasSuffix("-free") }
        let others = ids.filter { !$0.hasPrefix(prefix) }
        return free + paid + others
    }

    /// "provider/model" or "provider/group/model": no empty part, and nothing a path, an address or a query is made of.
    private static func isModelID(_ id: String) -> Bool {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._:+-"))
        return parts.count >= 2 && !parts[0].contains(":") && parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.unicodeScalars.allSatisfy { allowed.contains($0) }
        }
    }
}

public enum OpenCodeError: Error, LocalizedError, Equatable, Sendable {
    case notInstalled
    case launchFailed(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled:
            return L10n.tr("opencode.error.not_installed")
        case let .launchFailed(detail):
            let suffix = detail.isEmpty ? "" : ": \(detail)"
            return L10n.format("opencode.error.launch_failed", suffix)
        case let .failed(message):
            return message
        }
    }
}

/// The state of OpenCode's sign-in file, from its metadata alone: the file holds keys and is never opened.
/// A hint, not proof: different marks mean a sign-in, a sign-out or just a renewed token, and equal ones only that
/// no change shows in the metadata (a file put back with its old times would look the same). Equal marks say nothing
/// about a server that keeps its sign-ins elsewhere (`OpenCodeCLI.keepsSignInsInFile`). Kept in memory only.
public enum OpenCodeSignInMark: Equatable, Sendable {
    case absent
    case present(device: Int32, inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int)
    /// The file can't be looked at, so nothing says the account is still the same.
    case unknown

    init(file: URL) {
        var info = stat()
        guard stat(file.path, &info) == 0 else {
            self = errno == ENOENT || errno == ENOTDIR ? .absent : .unknown
            return
        }
        self = .present(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                        seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
    }

    func isSame(as other: OpenCodeSignInMark) -> Bool { self == other && self != .unknown }
}

/// One process, by its number and the moment it started: a number the system has given to another process since
/// never matches. Read with `proc_pidinfo`, without running anything; only the user's own processes are seen.
struct OpenCodeProcessRecord: Equatable, Sendable {
    let pid: pid_t
    let startSeconds: UInt64
    let startMicroseconds: UInt64

    /// The process running under `pid` now, and its parent; nil if there is none of the user's.
    static func running(pid: pid_t) -> (record: OpenCodeProcessRecord, parent: pid_t)? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else { return nil }
        return (OpenCodeProcessRecord(pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec),
                pid_t(bitPattern: info.pbi_ppid))
    }

    init(pid: pid_t, startSeconds: UInt64, startMicroseconds: UInt64) {
        self.pid = pid
        self.startSeconds = startSeconds
        self.startMicroseconds = startMicroseconds
    }

    /// "pid seconds microseconds", as a pid file holds it. A bare number (what Glide 0.5 wrote) doesn't parse.
    init?(line: String) {
        let parts = line.split(whereSeparator: \.isWhitespace)
        guard parts.count == 3, let pid = pid_t(parts[0]), pid > 1,
              let seconds = UInt64(parts[1]), let microseconds = UInt64(parts[2]) else { return nil }
        self.init(pid: pid, startSeconds: seconds, startMicroseconds: microseconds)
    }

    var line: String { "\(pid) \(startSeconds) \(startMicroseconds)" }

    /// Still running as this very process, not only under its number.
    var isRunning: Bool { Self.running(pid: pid)?.record == self }

    /// The user's processes `pid` started, and theirs (a wrapper's server), each found through its parent and taken by
    /// its record; at most `limit`. Never by name, never a process group.
    static func descendants(of pid: pid_t, limit: Int = 64) -> [OpenCodeProcessRecord] {
        guard let root = running(pid: pid)?.record else { return [] }
        var found: [OpenCodeProcessRecord] = []
        var parents = [root]
        while let parent = parents.popLast(), found.count < limit {
            var children = [pid_t](repeating: 0, count: limit)
            let count = children.withUnsafeMutableBytes { proc_listchildpids(parent.pid, $0.baseAddress, Int32($0.count)) }
            guard parent.isRunning else { continue } // The list is of this very process, not of a number reused since.
            for child in children.prefix(max(0, Int(count))) where child > 1 && child != parent.pid {
                guard found.count < limit else { break }
                guard let now = running(pid: child), now.parent == parent.pid, !found.contains(now.record) else { continue }
                found.append(now.record)
                parents.append(now.record)
            }
        }
        return found
    }
}

/// Whichever of several outcomes comes first (a port, an exit, a time limit, a cancel), for any number of waiters; one
/// that comes before a wait is kept for it.
final class OpenCodeFirst<Value: Sendable>: @unchecked Sendable {
    private struct State {
        var value: Value?
        var waiters: [CheckedContinuation<Value, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// Waits with `continuation`; false when the outcome is known already (it is resumed with it at once). For a caller
    /// that starts something inside `withCheckedContinuation` only when nothing ended the wait before.
    func wait(_ continuation: CheckedContinuation<Value, Never>) -> Bool {
        let known = state.withLockUnchecked { state -> Value? in
            if let value = state.value { return value }
            state.waiters.append(continuation)
            return nil
        }
        guard let known else { return true }
        continuation.resume(returning: known)
        return false
    }

    func value() async -> Value {
        await withCheckedContinuation { _ = self.wait($0) }
    }

    func resolve(_ value: Value) {
        let waiters = state.withLockUnchecked { state -> [CheckedContinuation<Value, Never>] in
            guard state.value == nil else { return [] }
            state.value = value
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: value) }
    }
}

/// One `opencode serve` process. Started with `launch`, which returns once the server listens. Its pid file names it
/// by number and start time (`OpenCodeProcessRecord`), so that a server left behind by a crash is stopped at the next
/// launch, and nothing else ever is. Every Glide server has a folder of its own: the conversation's, and one per
/// connection test (`makeProbeFolder`).
final class OpenCodeServerProcess: @unchecked Sendable {
    let url: URL
    let password: String
    let agentPrompt: String
    private let process: Process
    private let exit: OpenCodeFirst<Void>
    /// What it had started when it was stopped (`terminate`).
    private let tree: OSAllocatedUnfairLock<[OpenCodeProcessRecord]>

    private init(url: URL, password: String, agentPrompt: String, process: Process, exit: OpenCodeFirst<Void>,
                 tree: OSAllocatedUnfairLock<[OpenCodeProcessRecord]>) {
        self.url = url
        self.password = password
        self.agentPrompt = agentPrompt
        self.process = process
        self.exit = exit
        self.tree = tree
    }

    var isRunning: Bool { process.isRunning }

    var authorization: String {
        "Basic " + Data("opencode:\(password)".utf8).base64EncodedString()
    }

    /// Starts a server in `supportDirectory` and waits until it says where it listens. A cancel (also one that comes
    /// before anything started), the time limit or an early exit stops the process started here and what it started
    /// (`terminate`), and only those, and returns once they are gone.
    static func launch(executable: String, agentPrompt: String,
                       supportDirectory: URL = OpenCodeCLI.supportDirectory(), portTimeout: TimeInterval = 20,
                       onExit: @escaping @Sendable () -> Void) async throws -> OpenCodeServerProcess {
        try Task.checkCancellation()
        let workDir = supportDirectory.appendingPathComponent("workdir", isDirectory: true)
        let configHome = supportDirectory.appendingPathComponent("config", isDirectory: true)
        let pidFile = supportDirectory.appendingPathComponent("server.pid")
        for dir in [workDir, configHome] { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let probes = supportDirectory.appendingPathComponent("probes", isDirectory: true)
        await blocking {
            OpenCodeServerProcess.stopLeftover(pidFile: pidFile)
            OpenCodeServerProcess.removeAbandonedProbes(in: probes)
        }
        try Task.checkCancellation()

        let password = OpenCodeCLI.randomPassword()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["serve", "--hostname", "127.0.0.1", "--port", "0", "--pure"]
        process.currentDirectoryURL = workDir
        process.environment = OpenCodeCLI.environment(base: ProcessInfo.processInfo.environment, configHome: configHome,
                                                      password: password,
                                                      configContent: OpenCodeCLI.configContent(agentPrompt: agentPrompt))
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr

        let outcome = OpenCodeFirst<Result<URL, Error>>()
        let exit = OpenCodeFirst<Void>()
        let written = OSAllocatedUnfairLock<String?>(initialState: nil)
        let started = OSAllocatedUnfairLock(initialState: false)
        let tree = OSAllocatedUnfairLock<[OpenCodeProcessRecord]>(initialState: [])
        process.terminationHandler = { _ in
            DispatchQueue.global(qos: .utility).async {
                // What it started, stopped with it, may take a moment longer. Its pid file goes, and it counts as
                // exited, only once that is gone too; a pid file kept says something may still run.
                let gone = OpenCodeServerProcess.isGone(tree.withLock { $0 }, within: 3)
                if gone, let line = written.withLock({ $0 }) {
                    OpenCodeServerProcess.removePIDFile(pidFile, ifItNames: line)
                    OpenCodeServerProcess.removeFinishedProbe(supportDirectory)
                }
                exit.resolve(())
                outcome.resolve(.failure(OpenCodeError.launchFailed("")))
                onExit()
            }
        }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<URL, Error>, Never>) in
                guard outcome.wait(continuation) else { return } // Cancelled already: nothing is started.
                do {
                    try process.run()
                } catch {
                    outcome.resolve(.failure(OpenCodeError.launchFailed(""))) // Its description names the path.
                    return
                }
                started.withLock { $0 = true }
                if let record = OpenCodeProcessRecord.running(pid: process.processIdentifier)?.record {
                    written.withLock { $0 = record.line }
                    try? record.line.write(to: pidFile, atomically: true, encoding: .utf8)
                    // It may have ended before the file was there: then its exit couldn't remove it.
                    if !process.isRunning { OpenCodeServerProcess.removePIDFile(pidFile, ifItNames: record.line) }
                }
                DispatchQueue.global(qos: .utility).async {
                    var buffer = ""
                    ClaudePipeReading.readUntilEOF(stdout.fileHandleForReading) { chunk in
                        buffer += String(decoding: chunk, as: UTF8.self)
                        while let newline = buffer.firstIndex(where: \.isNewline) {
                            let line = String(buffer[..<newline])
                            buffer.removeSubrange(...newline)
                            if let url = OpenCodeCLI.listeningURL(in: line) { outcome.resolve(.success(url)) }
                        }
                        // An unfinished line is never read: its port may be cut short.
                    }
                }
                DispatchQueue.global(qos: .utility).async {
                    // Read so that the server never waits on it, and dropped: it can quote what was said to it.
                    ClaudePipeReading.readUntilEOF(stderr.fileHandleForReading) { _ in }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + portTimeout) {
                    outcome.resolve(.failure(OpenCodeError.launchFailed("")))
                }
            }
        } onCancel: {
            outcome.resolve(.failure(CancellationError()))
        }
        let url: URL
        do {
            url = try result.get()
        } catch {
            if started.withLock({ $0 }) { // It was started: stop it, and only it. Otherwise no exit will ever come.
                terminate(process, tree: tree)
                await exit.value()
            }
            throw error
        }
        return OpenCodeServerProcess(url: url, password: password, agentPrompt: agentPrompt, process: process, exit: exit,
                                     tree: tree)
    }

    /// Ends this server and what it started (SIGTERM, SIGKILL after 2 s). Its pid file goes once all of that exited.
    func stop() {
        Self.terminate(process, tree: tree)
    }

    /// Returns once this server's process, and what it started and was stopped with it, exited.
    func stopped() async {
        await exit.value()
    }

    /// `process` was started here and isn't reaped while it runs, so its number can't be anybody else's meanwhile. What
    /// it started (an npm or bun wrapper's server) is found under it now and signalled one by one, each only while its
    /// record still matches: never a process group, never by name.
    private static func terminate(_ process: Process, tree: OSAllocatedUnfairLock<[OpenCodeProcessRecord]>) {
        guard process.isRunning else { return }
        let children = OpenCodeProcessRecord.descendants(of: process.processIdentifier)
        tree.withLock { $0 = children }
        process.terminate()
        signalEach(children, SIGTERM)
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
            OpenCodeServerProcess.signalEach(children, SIGKILL)
        }
    }

    /// Each process only while it still is the one recorded (same number, start and user).
    static func signalEach(_ records: [OpenCodeProcessRecord], _ signal: Int32) {
        for record in records where record.isRunning { kill(record.pid, signal) }
    }

    /// Blocking work (waiting for processes to end) on a GCD queue, never on the main thread or the cooperative pool.
    static func blocking(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                work()
                continuation.resume()
            }
        }
    }

    // MARK: Pid files

    /// Removes `pidFile` only while it still names the process `line` describes: another server may have written it since.
    static func removePIDFile(_ pidFile: URL, ifItNames line: String) {
        guard itemType(pidFile) == .typeRegular, let text = try? String(contentsOf: pidFile, encoding: .utf8),
              text.trimmingCharacters(in: .whitespacesAndNewlines) == line else { return }
        try? FileManager.default.removeItem(at: pidFile)
    }

    /// Stops a server a previous Glide run left behind (crash, force quit): only the very process the file names (same
    /// number, same start time), only the user's, and only once its parent is gone; each signal only after checking all
    /// of that again (SIGTERM, then SIGKILL after `grace`). A file naming nothing to stop (a bare number from Glide 0.5,
    /// a process that ended) or a link is removed, never followed or signalled; anything else there (a folder) is left
    /// as it is. Returns false, and keeps the file, when it names a server that a running app still has, or one that is
    /// still there after the signals. Blocks for up to `grace` + 1 s: never call it on the main thread.
    @discardableResult
    static func stopLeftover(pidFile: URL, grace: TimeInterval = 2) -> Bool {
        guard let type = itemType(pidFile), type == .typeRegular || type == .typeSymbolicLink else { return true }
        guard type == .typeRegular, let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let recorded = OpenCodeProcessRecord(line: text),
              let now = OpenCodeProcessRecord.running(pid: recorded.pid), now.record == recorded else {
            try? FileManager.default.removeItem(at: pidFile)
            return true
        }
        guard now.parent == 1 else { return false }
        let children = OpenCodeProcessRecord.descendants(of: recorded.pid)
        guard isOrphan(recorded) else { return false } // Checked again right before the first signal.
        kill(recorded.pid, SIGTERM)
        signalEach(children, SIGTERM)
        if !isGone([recorded] + children, within: grace) {
            if isOrphan(recorded) { kill(recorded.pid, SIGKILL) }
            signalEach(children, SIGKILL)
        }
        guard isGone([recorded] + children, within: 1) else { return false }
        try? FileManager.default.removeItem(at: pidFile)
        return true
    }

    /// The very process `record` names, the user's, and its parent is gone.
    private static func isOrphan(_ record: OpenCodeProcessRecord) -> Bool {
        guard let now = OpenCodeProcessRecord.running(pid: record.pid) else { return false }
        return now.record == record && now.parent == 1
    }

    /// Blocks until none of `records` runs, for at most `seconds`.
    static func isGone(_ records: [OpenCodeProcessRecord], within seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while records.contains(where: \.isRunning) {
            guard Date() < deadline else { return false }
            usleep(20_000)
        }
        return true
    }

    // MARK: Connection test folders

    /// A new, empty folder for one connection test under `probes`, named "<pid>-<seconds>-<microseconds>-<UUID>" after
    /// this Hyperglide process, so that `removeAbandonedProbes` never touches the folders of a running Hyperglide.
    static func makeProbeFolder(in probes: URL) -> URL? {
        guard let owner = OpenCodeProcessRecord.running(pid: getpid())?.record else { return nil }
        if itemType(probes) == nil { try? FileManager.default.createDirectory(at: probes, withIntermediateDirectories: true) }
        guard itemType(probes) == .typeDirectory else { return nil }
        let folder = probes.appendingPathComponent("\(owner.line.replacingOccurrences(of: " ", with: "-"))-\(UUID().uuidString)",
                                                   isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            return nil
        }
        return folder
    }

    /// A connection test is over: its folder goes once nothing it started runs, which its pid file says by being gone.
    /// Whichever comes last, this or the server's exit (`removeFinishedProbe`), removes it: each marks its own part
    /// first, then looks at the other's. A server that never ends leaves it for `removeAbandonedProbes`.
    static func removeProbeFolder(_ folder: URL) {
        FileManager.default.createFile(atPath: folder.appendingPathComponent(probeDone).path, contents: nil)
        removeFinishedProbe(folder)
    }

    private static let probeDone = "done"

    /// Removes `folder` only if it is a connection test's of this Hyperglide (`makeProbeFolder`) that is over, and
    /// nothing in it runs: never the conversation's folder or another app's.
    private static func removeFinishedProbe(_ folder: URL) {
        guard folder.deletingLastPathComponent().lastPathComponent == "probes",
              let owner = OpenCodeProcessRecord.running(pid: getpid())?.record,
              folder.lastPathComponent.hasPrefix(owner.line.replacingOccurrences(of: " ", with: "-") + "-"),
              itemType(folder) == .typeDirectory,
              itemType(folder.appendingPathComponent(probeDone)) == .typeRegular,
              itemType(folder.appendingPathComponent("server.pid")) == nil else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Removes the folders `makeProbeFolder` made for a Hyperglide that is gone (crash, force quit), stopping their
    /// servers as `stopLeftover` does (blocking, off the main thread). Anything else, a link, the folders of a running
    /// Hyperglide and of a server that is still there stay.
    static func removeAbandonedProbes(in probes: URL) {
        guard itemType(probes) == .typeDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: probes.path) else { return }
        for name in names {
            let parts = name.split(separator: "-", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4, UUID(uuidString: parts[3])?.uuidString == parts[3],
                  let owner = OpenCodeProcessRecord(line: parts[0..<3].joined(separator: " ")),
                  owner.line == parts[0..<3].joined(separator: " "), !owner.isRunning else { continue }
            let folder = probes.appendingPathComponent(name, isDirectory: true)
            guard itemType(folder) == .typeDirectory,
                  stopLeftover(pidFile: folder.appendingPathComponent("server.pid")) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The item itself, a link never followed; nil if there is none.
    private static func itemType(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }
}
