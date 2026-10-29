import Foundation

nonisolated enum TaskStatus: String, Codable, Sendable, CaseIterable {
    case draft, queued, running, needsApproval, completed, failed, cancelled

    /// The task holds the project's "editing slot".
    var isActive: Bool { self == .running || self == .needsApproval }
    var isTerminal: Bool { self == .completed || self == .failed || self == .cancelled }

    var displayName: String {
        switch self {
        case .draft: String(localized: "draft")
        case .queued: String(localized: "queued")
        case .running: String(localized: "running")
        case .needsApproval: String(localized: "waiting for permission")
        case .completed: String(localized: "done")
        case .failed: String(localized: "error")
        case .cancelled: String(localized: "cancelled")
        }
    }
}

nonisolated struct TranscriptEntry: Codable, Sendable, Hashable {
    nonisolated enum Role: String, Codable, Sendable {
        case user, agent, system
    }

    var at: Date
    var role: Role
    var text: String

    init(at: Date = Date(), role: Role, text: String) {
        self.at = at
        self.role = role
        self.text = text
    }
}

/// A unit of work delegated to a coding agent. Named `AgentTask` to avoid clashing with `Swift.Task`.
nonisolated struct AgentTask: Identifiable, Codable, Sendable, Hashable {
    var id: UUID
    var projectId: UUID
    /// The agent conversation the task belongs to: one agent session (and worktree) per conversation (D34).
    var conversationId: UUID
    var agentSessionId: String?
    var agentTurnId: String?
    /// Incremented on every accepted clarification.
    var revision: Int
    var instruction: String
    var transcript: [TranscriptEntry]
    var status: TaskStatus
    var createdAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    var resultSummary: String?
    var error: String?
    /// Set when the task runs in its own git worktree.
    var workspace: TaskWorkspace?

    init(
        id: UUID = UUID(),
        projectId: UUID,
        conversationId: UUID? = nil,
        agentSessionId: String? = nil,
        agentTurnId: String? = nil,
        revision: Int = 1,
        instruction: String,
        transcript: [TranscriptEntry] = [],
        status: TaskStatus = .draft,
        createdAt: Date = Date(),
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        resultSummary: String? = nil,
        error: String? = nil,
        workspace: TaskWorkspace? = nil
    ) {
        self.id = id
        self.projectId = projectId
        self.conversationId = conversationId ?? id
        self.agentSessionId = agentSessionId
        self.agentTurnId = agentTurnId
        self.revision = revision
        self.instruction = instruction
        self.transcript = transcript
        self.status = status
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.resultSummary = resultSummary
        self.error = error
        self.workspace = workspace
    }
}
