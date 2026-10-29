import Foundation

nonisolated enum AgentKind: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Explicit test agent. Never pretends to be a real coding agent.
    case mock
    case codex
    case claude
    case none

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mock: String(localized: "Mock agent (test)")
        case .codex: "Codex"
        case .claude: "Claude"
        case .none: String(localized: "No agent")
        }
    }

    /// Real coding agent launched over ACP (needs a project folder and a login).
    var isRealAgent: Bool { self == .codex || self == .claude }

    /// Whether an adapter for this kind exists in the current build.
    var isImplemented: Bool {
        switch self {
        case .mock, .none, .codex, .claude: true
        }
    }
}

nonisolated struct ProjectSettings: Codable, Sendable, Hashable {
    /// Command that starts a local dev server for web previews (Stage 4).
    var previewCommand: String?
    /// URL opened in the preview (Stage 4).
    var previewURL: String?
    /// Every task of a real agent runs in its own git worktree on a `blu/…` branch (D29).
    var worktreePerTask: Bool
    /// MCP servers the agent gets in this project's sessions (D35). Secret values are in the Keychain.
    var mcpServers: [MCPServerDefinition]
    /// What the agent may do without asking (D36).
    var approvals: ApprovalRules

    init(previewCommand: String? = nil, previewURL: String? = nil, worktreePerTask: Bool = false,
         mcpServers: [MCPServerDefinition] = [], approvals: ApprovalRules = ApprovalRules()) {
        self.previewCommand = previewCommand
        self.previewURL = previewURL
        self.worktreePerTask = worktreePerTask
        self.mcpServers = mcpServers
        self.approvals = approvals
    }

    private enum CodingKeys: String, CodingKey { case previewCommand, previewURL, worktreePerTask, mcpServers, approvals }

    /// Settings are synced JSON: keys missing in older rows get their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        previewCommand = try c.decodeIfPresent(String.self, forKey: .previewCommand)
        previewURL = try c.decodeIfPresent(String.self, forKey: .previewURL)
        worktreePerTask = try c.decodeIfPresent(Bool.self, forKey: .worktreePerTask) ?? false
        mcpServers = try c.decodeIfPresent([MCPServerDefinition].self, forKey: .mcpServers) ?? []
        approvals = try c.decodeIfPresent(ApprovalRules.self, forKey: .approvals) ?? ApprovalRules()
    }
}

nonisolated struct Project: Identifiable, Codable, Sendable, Hashable {
    var id: UUID
    var name: String
    var color: BlobColor
    var aliases: [String]
    /// Folders on this Mac. The first is the main one: the agent's working directory. The rest are linked
    /// folders the agent may also read and edit (ACP `additionalDirectories`, D28).
    var folders: [URL]
    var agentKind: AgentKind
    var settings: ProjectSettings
    var sortIndex: Int
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        color: BlobColor,
        aliases: [String] = [],
        rootURL: URL? = nil,
        folders: [URL] = [],
        agentKind: AgentKind = .mock,
        settings: ProjectSettings = ProjectSettings(),
        sortIndex: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.aliases = aliases
        self.folders = rootURL.map { [$0] + folders.filter { $0 != rootURL } } ?? folders
        self.agentKind = agentKind
        self.settings = settings
        self.sortIndex = sortIndex
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

nonisolated extension Project {
    /// The main folder: where the agent works.
    var rootURL: URL? {
        get { folders.first }
        set {
            if let newValue {
                folders.removeAll { $0.standardizedFileURL == newValue.standardizedFileURL }
                folders.insert(newValue, at: 0)
            } else if !folders.isEmpty {
                folders.removeFirst()
            }
        }
    }

    /// Linked folders besides the main one.
    var linkedFolders: [URL] { Array(folders.dropFirst()) }
}
