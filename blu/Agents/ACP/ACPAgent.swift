// Adapted from Savoia (https://github.com/artipop/savoia/tree/main/Savoia/ACP)
import Foundation

/// How to launch an ACP agent as a subprocess. Injectable so tests can point the adapter at a fake agent.
nonisolated struct ACPAgentDefinition: Hashable, Sendable {
    var name: String
    var command: String
    var arguments: [String] = []
    /// Added on top of the base environment.
    var environment: [String: String] = [:]
    /// Take PATH etc. from the user's interactive login shell (`LoginShell`): GUI apps lack nvm/homebrew paths.
    var usesLoginShell = true
    /// What the user runs in Terminal to sign in, e.g. `codex login`.
    var loginCommand: String?
    /// Extra hint shown after the login command (Claude needs `/login` inside its prompt).
    var loginHint: String?

    var shellCommandLine: String {
        ([command] + arguments).map { "'\($0.replacingOccurrences(of: "'", with: "'\\''"))'" }
            .joined(separator: " ")
    }

    /// OpenAI Codex via `codex-acp` (global npm install, uses the `codex login` credentials).
    static let codex = ACPAgentDefinition(name: "Codex", command: "codex-acp", loginCommand: "codex login")

    /// Claude Code via `claude-agent-acp` (uses the local `claude` login).
    static let claude = ACPAgentDefinition(name: "Claude", command: "claude-agent-acp", loginCommand: "claude",
                                           loginHint: String(localized: "then /login"))

    static func builtIn(_ kind: AgentKind) -> ACPAgentDefinition? {
        switch kind {
        case .codex: .codex
        case .claude: .claude
        case .mock, .none: nil
        }
    }

    /// npm package that installs the adapter binary.
    var npmPackage: String? {
        switch command {
        case "codex-acp": "@agentclientprotocol/codex-acp"
        case "claude-agent-acp": "@agentclientprotocol/claude-agent-acp"
        default: nil
        }
    }
}

/// Runs an agent process and exposes its stdio as a JSON-RPC connection.
nonisolated final class ACPAgentProcess: @unchecked Sendable {
    let definition: ACPAgentDefinition
    let connection: JSONRPCConnection
    private let process: Process
    private let stderrPipe: Pipe
    private var stderrLog: [String] = []
    private let lock = NSLock()

    init(definition: ACPAgentDefinition, environment: [String: String]) throws {
        // A vanished agent must not kill the app when we write to its stdin.
        signal(SIGPIPE, SIG_IGN)
        self.definition = definition
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", "exec " + definition.shellCommandLine]
        var env = environment
        env.merge(definition.environment) { $1 }
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stderrPipe = stderr
        connection = JSONRPCConnection(input: stdout.fileHandleForReading, output: stdin.fileHandleForWriting)

        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            self.lock.withLock {
                self.stderrLog.append(text)
                if self.stderrLog.count > 200 { self.stderrLog.removeFirst(self.stderrLog.count - 200) }
            }
        }
        try process.run()
        ACPProcessRegistry.shared.add(process)
        let connection = connection
        Task { await connection.start() }
    }

    var isRunning: Bool { process.isRunning }

    func terminate() {
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        let connection = connection
        Task { await connection.close() }
        if process.isRunning { process.terminate() }
        ACPProcessRegistry.shared.remove(process)
    }

    /// Last lines the agent printed on stderr.
    func recentStderr(lines: Int = 8) -> String {
        let text = lock.withLock { stderrLog.suffix(40).joined() }
        return text.split(separator: "\n", omittingEmptySubsequences: true).suffix(lines).joined(separator: "\n")
    }
}

/// Every agent process the app started, so they can be stopped synchronously when the app quits (no orphans).
nonisolated final class ACPProcessRegistry: @unchecked Sendable {
    static let shared = ACPProcessRegistry()
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    func add(_ process: Process) { lock.withLock { processes[ObjectIdentifier(process)] = process } }
    func remove(_ process: Process) { lock.withLock { processes[ObjectIdentifier(process)] = nil } }

    var runningCount: Int { lock.withLock { processes.values.filter(\.isRunning).count } }

    func terminateAll() {
        let all = lock.withLock { () -> [Process] in
            defer { processes.removeAll() }
            return Array(processes.values)
        }
        for process in all where process.isRunning { process.terminate() }
    }
}
