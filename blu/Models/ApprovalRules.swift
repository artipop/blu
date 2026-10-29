import Foundation

/// What the agent asks permission for, as far as rules need it (D36).
nonisolated struct ApprovalSubject: Sendable, Hashable, Codable {
    /// The agent's tool name when it says one: `mcp__kaiten__list_cards`, `Bash`, `Edit`.
    var tool: String?
    /// ACP tool kind: read, edit, delete, move, search, execute, think, fetch, other.
    var kind: String?
    /// The call's title — for a shell command, the command line.
    var title: String?
    var paths: [String] = []

    /// The MCP server the tool belongs to: `mcp__<server>__<tool>` (Claude) or `Tool: <server>/<tool>` (Codex).
    var mcpServer: String? {
        for name in [tool, title].compactMap({ $0 }) {
            if name.hasPrefix("mcp__") {
                let rest = name.dropFirst(5)
                if let end = rest.range(of: "__") { return String(rest[..<end.lowerBound]) }
            }
            if name.hasPrefix("Tool: "), let slash = name.firstIndex(of: "/") {
                return String(name[name.index(name.startIndex, offsetBy: 6)..<slash])
            }
        }
        return nil
    }

    private var isFileChange: Bool { ["edit", "delete", "move"].contains(kind ?? "") }

    /// "Requests like this one": the same MCP tool; a shell command with the same program; edits of any file
    /// inside the task's folders; otherwise the same tool, or the same kind of action.
    var similarKey: String {
        if mcpServer != nil, let name = tool ?? title { return "mcp:" + name }
        if kind == "execute" { return "execute:" + (program ?? "") }
        if isFileChange { return "files" }
        if let tool { return "tool:" + tool }
        return "kind:" + (kind ?? "other")
    }

    /// The first word of the command line (`git`, `npm`), without backticks or `cd …&&`.
    private var program: String? {
        guard let title else { return nil }
        let command = title.trimmingCharacters(in: CharacterSet(charactersIn: "` ")).components(separatedBy: "&&").last ?? title
        return command.split(whereSeparator: \.isWhitespace).first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "`\"'")) }
    }

    /// How the key reads on a button and in the project editor.
    static func describe(similarKey key: String) -> String {
        let value = key.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        switch key.split(separator: ":").first {
        case "mcp": return ToolNames.display(value)
        case "execute": return value.isEmpty ? String(localized: "terminal commands") : String(localized: "\(value) commands")
        case "files": return String(localized: "file edits in the project's folders")
        case "tool": return ToolNames.display(value)
        default: return String(localized: "“\(value)” actions")
        }
    }

    /// Whether the call only touches files inside `folders` (a call that names no file does not qualify).
    func staysInside(_ folders: [URL]) -> Bool {
        guard !paths.isEmpty, !folders.isEmpty else { return false }
        let roots = folders.map { $0.standardizedFileURL.path.hasSuffix("/") ? $0.standardizedFileURL.path : $0.standardizedFileURL.path + "/" }
        return paths.allSatisfy { path in
            let file = URL(fileURLWithPath: path).standardizedFileURL.path
            return roots.contains { file.hasPrefix($0) || file + "/" == $0 }
        }
    }
}

/// Permissions a project gives its agent without asking (D36). Stored in the project settings.
nonisolated struct ApprovalRules: Codable, Sendable, Hashable {
    /// Every request, without asking.
    var allowAll = false
    /// MCP servers (ids, as in `mcp__<id>__…`) whose every tool is allowed.
    var mcpServers: [String] = []
    /// `ApprovalSubject.similarKey`s that are allowed.
    var similar: [String] = []

    init(allowAll: Bool = false, mcpServers: [String] = [], similar: [String] = []) {
        self.allowAll = allowAll
        self.mcpServers = mcpServers
        self.similar = similar
    }

    private enum CodingKeys: String, CodingKey { case allowAll, mcpServers, similar }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allowAll = try c.decodeIfPresent(Bool.self, forKey: .allowAll) ?? false
        mcpServers = try c.decodeIfPresent([String].self, forKey: .mcpServers) ?? []
        similar = try c.decodeIfPresent([String].self, forKey: .similar) ?? []
    }

    var isEmpty: Bool { !allowAll && mcpServers.isEmpty && similar.isEmpty }

    /// Why the request is allowed, or nil when the user has to answer. File changes are allowed by a rule only
    /// inside `folders` (the task's working copy and the project's folders).
    func allows(_ subject: ApprovalSubject, folders: [URL]) -> String? {
        if allowAll { return String(localized: "everything is allowed in the project") }
        if let server = subject.mcpServer, mcpServers.contains(server) { return String(localized: "everything from MCP \(server)") }
        let key = subject.similarKey
        guard similar.contains(key) else { return nil }
        if key == "files", !subject.staysInside(folders) { return nil }
        return ApprovalSubject.describe(similarKey: key)
    }

    /// How a user's choice on the approval card changes the rules.
    enum Scope: Sendable, Hashable {
        case similar(String)
        case mcpServer(String)
        case everything
    }

    mutating func add(_ scope: Scope) {
        switch scope {
        case .similar(let key): if !similar.contains(key) { similar.append(key) }
        case .mcpServer(let id): if !mcpServers.contains(id) { mcpServers.append(id) }
        case .everything: allowAll = true
        }
    }
}

/// Tool names as a person reads them: `mcp__kaiten__list_cards` → `kaiten list_cards` (as in Savoia).
nonisolated enum ToolNames {
    static func display(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name }
        return name.dropFirst(5).replacingOccurrences(of: "__", with: " ")
    }
}
