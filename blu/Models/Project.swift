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
        case .mock: "Mock-агент (тестовый)"
        case .codex: "Codex"
        case .claude: "Claude"
        case .none: "Без агента"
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

    init(previewCommand: String? = nil, previewURL: String? = nil) {
        self.previewCommand = previewCommand
        self.previewURL = previewURL
    }
}

nonisolated struct Project: Identifiable, Codable, Sendable, Hashable {
    var id: UUID
    var name: String
    var color: BlobColor
    var aliases: [String]
    var rootURL: URL?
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
        self.rootURL = rootURL
        self.agentKind = agentKind
        self.settings = settings
        self.sortIndex = sortIndex
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
