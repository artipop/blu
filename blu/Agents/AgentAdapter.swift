import Foundation

nonisolated struct AgentCapabilities: Sendable, Equatable {
    /// Can apply a clarification to a running turn (ACP v2: a prompt while the session is at work).
    var supportsSteering: Bool
    var supportsApprovals: Bool
    /// The adapter is a test double; UI must label its output as such.
    var isMock: Bool
}

nonisolated struct AgentTurnRequest: Sendable {
    var taskId: UUID
    var projectId: UUID
    /// Reused per project so each project keeps its own agent history.
    var sessionId: String?
    var workingDirectory: URL?
    /// Linked project folders the agent may also use (D28).
    var additionalDirectories: [URL] = []
    /// The project's enabled MCP servers (D35); their Keychain values are read by the adapter.
    var mcpServers: [MCPServerDefinition] = []
    var instruction: String
    /// The user is waiting for the answer in a conversation: less thinking is better than a long wait (D50).
    var prefersQuickAnswer = false
}

nonisolated struct ApprovalRequest: Sendable, Hashable, Codable {
    var id: String
    var summary: String
    /// What is asked, for "always allow requests like this" (D36). Nil from agents that don't say.
    var subject: ApprovalSubject?
    /// The agent itself offers "always allow" for this request.
    var canAlwaysAllow = false
}

nonisolated enum ApprovalDecision: String, Sendable {
    case approve
    /// Allow, and tell the agent to stop asking about this kind of request (ACP `allow_always`).
    case approveAlways
    case deny
}

nonisolated struct ArtifactDraft: Sendable, Hashable {
    var type: ArtifactType
    var uri: String
    var metadata: [String: String]
}

nonisolated enum AgentEvent: Sendable {
    case sessionReady(sessionId: String)
    case turnStarted(turnId: String)
    case progress(String)
    /// The agent's own words as they stream in, raw. `ends`: it stopped talking to do something else.
    case words(String, ends: Bool)
    case steered(revision: Int)
    case approvalRequested(ApprovalRequest)
    /// The agent stopped waiting for the answer by itself and goes on.
    case approvalWithdrawn(approvalId: String)
    case completed(summary: String, artifacts: [ArtifactDraft])
    case failed(String)
    case cancelled
}

nonisolated enum AgentError: Error, LocalizedError {
    case steeringUnsupported
    case unknownTurn(String)

    var errorDescription: String? {
        switch self {
        case .steeringUnsupported: String(localized: "The agent can't take refinements of a running task")
        case .unknownTurn(let id): String(localized: "Unknown agent turn: \(id)")
        }
    }
}

/// Unified interface for coding agents (mock, Codex App Server, Claude via ACP).
nonisolated protocol AgentAdapter: Sendable {
    var kind: AgentKind { get }
    var capabilities: AgentCapabilities { get }

    /// Starts a turn. The stream always ends with `.completed`, `.failed` or `.cancelled`.
    func run(_ request: AgentTurnRequest) -> AsyncStream<AgentEvent>
    /// The user is about to give the agent work like this (`instruction` is empty): do what takes time beforehand.
    func prepare(_ request: AgentTurnRequest) async
    func steer(turnId: String, revision: Int, instruction: String) async throws
    func interrupt(turnId: String) async
    func respond(turnId: String, approvalId: String, decision: ApprovalDecision) async
}

extension AgentAdapter {
    func prepare(_ request: AgentTurnRequest) async {}
}

/// Maps agent kinds to adapters. Kinds without an adapter are reported as unavailable.
nonisolated struct AgentRegistry: Sendable {
    private var adapters: [AgentKind: any AgentAdapter]

    init(_ adapters: [any AgentAdapter]) {
        var map: [AgentKind: any AgentAdapter] = [:]
        for a in adapters { map[a.kind] = a }
        self.adapters = map
    }

    func adapter(for kind: AgentKind) -> (any AgentAdapter)? { adapters[kind] }
}
