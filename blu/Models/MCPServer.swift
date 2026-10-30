import Foundation

/// An MCP server the project's agent gets on `session/new` / `session/load` (ACP `mcpServers`, D35).
///
/// Same shape as Savoia's `MCPServerDefinition`: a command line to launch (with environment variables on top of
/// the agent's), or a URL to post to (with headers). The definition lives in the project settings, which sync;
/// values of the names listed in `secrets` live in this Mac's Keychain (`MCPSecrets`) and never in the settings.
nonisolated struct MCPServerDefinition: Identifiable, Codable, Sendable, Hashable {
    /// What prefixes the server's tools for the agent (`mcp__kaiten__…`), so ASCII and no spaces.
    var id: String
    /// What a person reads. Defaults to `id`.
    var name: String
    var command: String
    var arguments: [String]
    /// Plain values, set on top of the agent's environment.
    var environment: [String: String]
    /// A remote (Streamable HTTP) server. When set, the command is not used.
    var url: URL?
    var headers: [String: String]
    /// Environment variables (or, for a remote server, headers) whose values are in the Keychain.
    var secrets: [String]
    var isEnabled: Bool

    init(id: String, name: String? = nil, command: String = "", arguments: [String] = [],
         environment: [String: String] = [:], url: URL? = nil, headers: [String: String] = [:],
         secrets: [String] = [], isEnabled: Bool = true) {
        self.id = id
        self.name = name ?? id
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.url = url
        self.headers = headers
        self.secrets = secrets
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, command, arguments, environment, url, headers, secrets, isEnabled
    }

    /// Keys missing in older or hand-written rows get their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        url = try c.decodeIfPresent(URL.self, forKey: .url)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        secrets = try c.decodeIfPresent([String].self, forKey: .secrets) ?? []
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    var isRemote: Bool { url != nil }

    /// "Where it is", for a list.
    var location: String { url?.absoluteString ?? ([command] + arguments).joined(separator: " ") }

    /// A name that can prefix tool names: letters, digits, `-` and `_`.
    static func identifier(from text: String) -> String {
        let mapped = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "-" }
        return String(mapped).split(separator: "-").joined(separator: "-")
    }

    /// The ACP `McpServer` object, with the Keychain values filled in. A secret with no value is not sent.
    func acpJSON(secretValue: (String) -> String?) -> ACPJSON {
        func pairs(_ plain: [String: String]) -> ACPJSON {
            var values = plain.filter { !$0.value.isEmpty }
            for key in secrets { if let value = secretValue(key), !value.isEmpty { values[key] = value } }
            return .array(values.sorted { $0.key < $1.key }.map { ["name": .string($0.key), "value": .string($0.value)] })
        }
        if let url {
            return ["type": "http", "name": .string(id), "url": .string(url.absoluteString), "headers": pairs(headers)]
        }
        return ["name": .string(id), "command": .string(command),
                "args": .array(arguments.map(ACPJSON.string)), "env": pairs(environment)]
    }
}

/// Keychain values of MCP servers: one generic password per project, server and variable.
nonisolated protocol MCPSecrets: Sendable {
    func value(project: UUID, server: String, name: String) -> String?
    func setValue(_ value: String?, project: UUID, server: String, name: String) throws
}

nonisolated final class KeychainMCPSecrets: MCPSecrets, @unchecked Sendable {
    static let service = AppIdentity.keychainService("mcp")
    /// One cache for the agents and the project editor.
    static let shared = KeychainMCPSecrets()

    static func account(project: UUID, server: String, name: String) -> String {
        "\(project.uuidString.lowercased())/\(server)/\(name)"
    }

    private let lock = NSLock()
    /// Read once per run: an ad-hoc signed debug build asks for Keychain access after every rebuild (D25).
    private var cache: [String: String?] = [:]

    private func store(_ account: String, label: String? = nil) -> KeychainSecretStore {
        KeychainSecretStore(service: Self.service, account: account, label: label ?? "\(AppIdentity.displayName) — MCP \(account)")
    }

    func value(project: UUID, server: String, name: String) -> String? {
        let account = Self.account(project: project, server: server, name: name)
        return lock.withLock {
            if let cached = cache[account] { return cached }
            let value = store(account).load()
            cache[account] = value
            return value
        }
    }

    func setValue(_ value: String?, project: UUID, server: String, name: String) throws {
        let account = Self.account(project: project, server: server, name: name)
        if let value, !value.isEmpty {
            try store(account).save(value)
        } else {
            store(account).delete()
        }
        lock.withLock { cache[account] = nil }
    }
}

/// For tests and previews.
nonisolated final class InMemoryMCPSecrets: MCPSecrets, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    init(_ values: [String: String] = [:]) { self.values = values }

    func value(project: UUID, server: String, name: String) -> String? {
        lock.withLock { values[KeychainMCPSecrets.account(project: project, server: server, name: name)] }
    }

    func setValue(_ value: String?, project: UUID, server: String, name: String) throws {
        lock.withLock { values[KeychainMCPSecrets.account(project: project, server: server, name: name)] = value }
    }
}
