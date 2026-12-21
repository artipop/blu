// Adapted from Savoia (https://github.com/artipop/savoia/tree/main/Savoia/ACP)
import Foundation

// Agent Client Protocol (https://agentclientprotocol.com) wire types, protocol version 1 — only what blu uses.
// Version 2 is in ACPv2Types.swift (D49).
// Property keys are camelCase; discriminator values are snake_case. Enum-like fields are kept as strings so
// a value added by a newer agent does not make the whole message undecodable.

nonisolated enum ACP {
    /// The versions blu speaks. The client asks for the latest one it may use, the agent picks that or a lower one.
    enum ProtocolVersion: Int, Comparable, Sendable {
        case v1 = 1
        case v2 = 2

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    // MARK: initialize

    struct ClientCapabilities: Codable, Sendable {
        struct FileSystem: Codable, Sendable {
            /// Off: Codex and Claude edit files with their own tools inside the session cwd (D13).
            var readTextFile = false
            var writeTextFile = false
        }
        var fs = FileSystem()
        var terminal = false
    }

    struct Implementation: Codable, Sendable {
        var name: String
        var title: String?
        var version: String
    }

    struct InitializeRequest: Codable, Sendable {
        var protocolVersion = ProtocolVersion.v1.rawValue
        var clientCapabilities = ClientCapabilities()
        var clientInfo: Implementation?
    }

    struct SessionCapabilities: Codable, Sendable {
        /// `{}` when the agent accepts `additionalDirectories` on `session/new` and `session/load`.
        var additionalDirectories: ACPJSON?
    }

    struct McpCapabilities: Codable, Sendable {
        var http: Bool?
        var sse: Bool?
    }

    struct AgentCapabilities: Codable, Sendable {
        var loadSession: Bool?
        var sessionCapabilities: SessionCapabilities?
        /// Transports besides stdio the agent can connect MCP servers over.
        var mcpCapabilities: McpCapabilities?

        var supportsAdditionalDirectories: Bool {
            guard let value = sessionCapabilities?.additionalDirectories else { return false }
            if case .null = value { return false }
            return true
        }
    }

    struct AuthMethod: Codable, Sendable {
        var id: String
        var name: String
        var description: String?
    }

    struct InitializeResponse: Codable, Sendable {
        var protocolVersion: Int
        var agentCapabilities: AgentCapabilities?
        var agentInfo: Implementation?
        var authMethods: [AuthMethod]?
    }

    // MARK: session/new, session/load

    struct NewSessionRequest: Codable, Sendable {
        var cwd: String
        /// Extra workspace roots (absolute). Sent only when the agent advertises support.
        var additionalDirectories: [String]?
        var mcpServers: [ACPJSON] = []
    }

    struct NewSessionResponse: Codable, Sendable {
        var sessionId: String
    }

    struct LoadSessionRequest: Codable, Sendable {
        var sessionId: String
        var cwd: String
        var additionalDirectories: [String]?
        var mcpServers: [ACPJSON] = []
    }

    // MARK: Content

    enum ContentBlock: Codable, Sendable, Equatable {
        case text(String)
        case resourceLink(uri: String, name: String)
        case resource(uri: String, text: String?)
        case other(type: String)

        private enum CodingKeys: String, CodingKey { case type, text, uri, name, resource }
        private enum ResourceKeys: String, CodingKey { case uri, text }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            switch try c.decode(String.self, forKey: .type) {
            case "text":
                self = .text(try c.decode(String.self, forKey: .text))
            case "resource_link":
                self = .resourceLink(uri: try c.decode(String.self, forKey: .uri), name: try c.decode(String.self, forKey: .name))
            case "resource":
                let r = try c.nestedContainer(keyedBy: ResourceKeys.self, forKey: .resource)
                self = .resource(uri: try r.decode(String.self, forKey: .uri), text: try r.decodeIfPresent(String.self, forKey: .text))
            case let other:
                self = .other(type: other)
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .text(let text):
                try c.encode("text", forKey: .type); try c.encode(text, forKey: .text)
            case .resourceLink(let uri, let name):
                try c.encode("resource_link", forKey: .type); try c.encode(uri, forKey: .uri); try c.encode(name, forKey: .name)
            case .resource(let uri, let text):
                try c.encode("resource", forKey: .type)
                var r = c.nestedContainer(keyedBy: ResourceKeys.self, forKey: .resource)
                try r.encode(uri, forKey: .uri); try r.encodeIfPresent(text, forKey: .text)
            case .other(let type):
                try c.encode(type, forKey: .type)
            }
        }

        var plainText: String? {
            if case .text(let t) = self { return t }
            return nil
        }
    }

    // MARK: session/prompt

    struct PromptRequest: Codable, Sendable {
        var sessionId: String
        var prompt: [ContentBlock]
    }

    /// `stopReason` stays a string: `end_turn`, `max_tokens`, `max_turn_requests`, `refusal`, `cancelled`.
    struct PromptResponse: Codable, Sendable {
        var stopReason: String
    }

    // MARK: Tool calls

    struct ToolCallLocation: Codable, Sendable, Equatable {
        var path: String
        var line: Int?
    }

    /// One file of a v2 diff. `operation`: add, delete, modify, move, copy.
    struct FileChange: Sendable, Equatable {
        var operation: String
        var path: String
        /// Where a moved or copied file came from.
        var oldPath: String?
    }

    enum ToolCallContent: Sendable, Equatable {
        case content(ContentBlock)
        case diff(path: String, oldText: String?, newText: String)
        /// A v2 diff: the files it changes.
        case changes([FileChange])
        case terminal(terminalId: String)

        init?(json: ACPJSON) {
            switch json["type"]?.stringValue {
            case "content":
                guard let block = try? json["content"]?.decode(ContentBlock.self) else { return nil }
                self = .content(block)
            case "diff":
                guard let path = json["path"]?.stringValue, let newText = json["newText"]?.stringValue else { return nil }
                self = .diff(path: path, oldText: json["oldText"]?.stringValue, newText: newText)
            case "terminal":
                self = .terminal(terminalId: json["terminalId"]?.stringValue ?? "")
            default:
                return nil
            }
        }

        /// The files a diff touches; empty for other content.
        var changedPaths: [String] {
            switch self {
            case .diff(let path, _, _): [path]
            case .changes(let changes): changes.flatMap { [$0.oldPath, $0.path].compactMap(\.self) }
            case .content, .terminal: []
            }
        }
    }

    /// `tool_call` and `tool_call_update` share this shape (in an update everything but the id is optional).
    /// `kind`: read, edit, delete, move, search, execute, think, fetch, other.
    /// `status`: pending, in_progress, completed, failed.
    struct ToolCall: Sendable, Equatable {
        var toolCallId: String
        var title: String?
        var kind: String?
        var status: String?
        var content: [ToolCallContent]?
        var locations: [ToolCallLocation]?
        /// The agent's own tool name when it sends one (`_meta.claudeCode.toolName`, e.g. `mcp__kaiten__list_cards`).
        var toolName: String?

        init(toolCallId: String, title: String? = nil, kind: String? = nil, status: String? = nil,
             content: [ToolCallContent]? = nil, locations: [ToolCallLocation]? = nil) {
            self.toolCallId = toolCallId
            self.title = title
            self.kind = kind
            self.status = status
            self.content = content
            self.locations = locations
        }

        init(json: ACPJSON) throws {
            guard let id = json["toolCallId"]?.stringValue else { throw JSONRPCError.invalidParams("toolCallId") }
            toolCallId = id
            title = json["title"]?.stringValue
            kind = json["kind"]?.stringValue
            status = json["status"]?.stringValue
            content = json["content"]?.arrayValue?.compactMap(ToolCallContent.init(json:))
            locations = json["locations"]?.arrayValue?.compactMap { try? $0.decode(ToolCallLocation.self) }
            toolName = json["_meta"]?["claudeCode"]?["toolName"]?.stringValue
        }

        /// Every file the call names, in its locations and its diffs.
        var paths: [String] {
            let all = (locations ?? []).map(\.path) + (content ?? []).flatMap(\.changedPaths)
            return all.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
    }

    // MARK: Plan

    struct PlanEntry: Codable, Sendable, Equatable {
        var content: String
        /// pending, in_progress, completed.
        var status: String?
    }

    // MARK: session/update

    enum SessionUpdate: Sendable, Equatable {
        case agentMessageChunk(ContentBlock)
        case agentThoughtChunk(ContentBlock)
        case toolCall(ToolCall)
        case toolCallUpdate(ToolCall)
        case plan([PlanEntry])
        case unknown(kind: String)

        init(json: ACPJSON) throws {
            let kind = json["sessionUpdate"]?.stringValue ?? ""
            switch kind {
            case "agent_message_chunk": self = .agentMessageChunk(try Self.content(of: json))
            case "agent_thought_chunk": self = .agentThoughtChunk(try Self.content(of: json))
            case "tool_call": self = .toolCall(try ToolCall(json: json))
            case "tool_call_update": self = .toolCallUpdate(try ToolCall(json: json))
            case "plan": self = .plan(try (json["entries"] ?? .array([])).decode())
            default: self = .unknown(kind: kind)
            }
        }

        private static func content(of json: ACPJSON) throws -> ContentBlock {
            guard let content = json["content"] else { throw JSONRPCError.invalidParams("missing content") }
            return try content.decode()
        }
    }

    struct SessionNotification: Sendable {
        var sessionId: String
        var update: SessionUpdate

        init(params: ACPJSON?) throws {
            guard let params, let sessionId = params["sessionId"]?.stringValue, let update = params["update"] else {
                throw JSONRPCError.invalidParams("session/update")
            }
            self.sessionId = sessionId
            self.update = try SessionUpdate(json: update)
        }
    }

    // MARK: session/request_permission

    /// `kind`: allow_once, allow_always, reject_once, reject_always.
    struct PermissionOption: Codable, Sendable, Equatable {
        var optionId: String
        var name: String
        var kind: String
    }

    struct RequestPermissionRequest: Sendable {
        var sessionId: String
        var toolCall: ToolCall
        var options: [PermissionOption]

        init(sessionId: String, toolCall: ToolCall, options: [PermissionOption]) {
            self.sessionId = sessionId
            self.toolCall = toolCall
            self.options = options
        }

        init(params: ACPJSON?) throws {
            guard let params, let sessionId = params["sessionId"]?.stringValue, let toolCall = params["toolCall"] else {
                throw JSONRPCError.invalidParams("session/request_permission")
            }
            self.sessionId = sessionId
            self.toolCall = try ToolCall(json: toolCall)
            self.options = try (params["options"] ?? .array([])).decode()
        }
    }

    enum RequestPermissionOutcome: Sendable, Equatable {
        case selected(optionId: String)
        case cancelled

        var json: ACPJSON {
            switch self {
            case .selected(let id): ["outcome": ["outcome": "selected", "optionId": .string(id)]]
            case .cancelled: ["outcome": ["outcome": "cancelled"]]
            }
        }
    }
}
