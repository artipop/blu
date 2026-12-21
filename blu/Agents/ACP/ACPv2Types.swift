import Foundation

// Agent Client Protocol version 2 wire types (https://agentclientprotocol.com/protocol/v2) — only what blu uses (D49).
// Enum-like fields stay strings and unions keep a fallback case: v2 lets an agent send values this client doesn't
// know. Shapes that didn't change since v1 (content blocks, locations, plan entries, options) are `ACP`'s.

nonisolated enum ACPv2 {
    /// A field of an update that patches an entity: omitted leaves the stored value, `null` clears it.
    enum Patch<Value: Sendable & Equatable>: Sendable, Equatable {
        case keep
        case clear
        case set(Value)

        /// A value of the wrong shape is malformed, and the whole update with it.
        init(_ json: ACPJSON?, _ decode: (ACPJSON) throws -> Value) throws {
            switch json {
            case nil: self = .keep
            case .null?: self = .clear
            case let value?: self = .set(try decode(value))
            }
        }

        func applied(to value: Value?) -> Value? {
            switch self {
            case .keep: value
            case .clear: nil
            case .set(let new): new
            }
        }
    }

    // MARK: initialize

    struct InitializeRequest: Codable, Sendable {
        var protocolVersion = ACP.ProtocolVersion.v2.rawValue
        var info: ACP.Implementation
        /// blu offers no elicitation and no terminal sign-in: it opens the agent's own CLI (D7).
        var capabilities: [String: ACPJSON] = [:]
    }

    /// What the agent supports. Every marker is an object; missing or `null` means "no".
    struct InitializeResponse: Sendable {
        var info: ACP.Implementation?
        var additionalDirectories: Bool
        var stdioMCP: Bool
        var httpMCP: Bool

        init(json: ACPJSON) {
            info = try? json["info"]?.decode()
            let session = json["capabilities"]?["session"]
            func supports(_ marker: ACPJSON?) -> Bool { marker?.objectValue != nil }
            additionalDirectories = supports(session?["additionalDirectories"])
            stdioMCP = supports(session?["mcp"]?["stdio"])
            httpMCP = supports(session?["mcp"]?["http"])
        }
    }

    // MARK: session/update

    /// Foreground work of a session. Only `idle` ends it: `unknown` and states this client has never heard of are
    /// "busy with something".
    enum ForegroundState: Sendable, Equatable {
        case busy(String)
        case idle(TurnEnd)

        init(json: ACPJSON) throws {
            guard let state = json["state"]?.stringValue else { throw JSONRPCError.invalidParams("state_update") }
            self = state == "idle" ? .idle(TurnEnd(json: json)) : .busy(state)
        }
    }

    /// Why foreground work stopped. The agent may not know (`stopReason` nil), and `error` may come without details.
    struct TurnEnd: Sendable, Equatable {
        var stopReason: String?
        var error: JSONRPCError?

        init(stopReason: String?, error: JSONRPCError? = nil) {
            self.stopReason = stopReason
            self.error = error
        }

        init(json: ACPJSON) {
            stopReason = json["stopReason"]?.stringValue
            // Next to any other stop reason `error` is an unknown field.
            if stopReason == "error" { error = try? json["error"]?.decode() }
        }
    }

    struct ToolCallPatch: Sendable, Equatable {
        var toolCallId: String
        var name: Patch<String> = .keep
        var title: Patch<String> = .keep
        var kind: Patch<String> = .keep
        var status: Patch<String> = .keep
        var content: Patch<[ACP.ToolCallContent]> = .keep
        var locations: Patch<[ACP.ToolCallLocation]> = .keep

        init(toolCallId: String) { self.toolCallId = toolCallId }

        init(json: ACPJSON) throws {
            toolCallId = try ACPv2.string(json, "toolCallId")
            name = try Patch(json["name"], ACPv2.string)
            title = try Patch(json["title"], ACPv2.string)
            kind = try Patch(json["kind"], ACPv2.string)
            status = try Patch(json["status"], ACPv2.string)
            content = try Patch(json["content"]) { try ACPv2.array($0).compactMap(ACPv2.toolCallContent) }
            locations = try Patch(json["locations"]) { try $0.decode() }
        }

        /// A call seen for the first time starts from the defaults: `pending`, everything else empty.
        func applied(to call: ACP.ToolCall?) -> ACP.ToolCall {
            var result = call ?? ACP.ToolCall(toolCallId: toolCallId)
            result.toolName = name.applied(to: result.toolName)
            result.title = title.applied(to: result.title)
            result.kind = kind.applied(to: result.kind)
            result.status = status.applied(to: result.status) ?? "pending"
            result.content = content.applied(to: result.content)
            result.locations = locations.applied(to: result.locations)
            return result
        }
    }

    enum SessionUpdate: Sendable, Equatable {
        case userMessage(id: String)
        case agentMessage(id: String, content: Patch<[ACP.ContentBlock]>)
        case agentMessageChunk(id: String, ACP.ContentBlock)
        case toolCall(ToolCallPatch)
        case toolCallContent(id: String, ACP.ToolCallContent?)
        case plan(id: String, [ACP.PlanEntry])
        case state(ForegroundState)
        case subagent(sessionId: String, title: Patch<String>)
        case replayComplete
        /// Thoughts, terminals, notices, usage, …, and kinds added by a newer agent.
        case other(kind: String)

        init(json: ACPJSON) throws {
            let kind = try ACPv2.string(json, "sessionUpdate")
            switch kind {
            case "user_message", "user_message_chunk":
                self = .userMessage(id: try ACPv2.string(json, "messageId"))
            case "agent_message":
                self = .agentMessage(id: try ACPv2.string(json, "messageId"),
                                     content: try Patch(json["content"]) { try $0.decode() })
            case "agent_message_chunk":
                guard let content = json["content"] else { throw JSONRPCError.invalidParams("missing content") }
                self = .agentMessageChunk(id: try ACPv2.string(json, "messageId"), try content.decode())
            case "tool_call_update":
                self = .toolCall(try ToolCallPatch(json: json))
            case "tool_call_content_chunk":
                guard let content = json["content"] else { throw JSONRPCError.invalidParams("missing content") }
                self = .toolCallContent(id: try ACPv2.string(json, "toolCallId"), ACPv2.toolCallContent(content))
            case "plan_update":
                guard let plan = json["plan"] else { throw JSONRPCError.invalidParams("missing plan") }
                // A Markdown plan, or a type of a later version, has no entries to show.
                guard plan["type"]?.stringValue == "items" else { self = .other(kind: kind); return }
                self = .plan(id: try ACPv2.string(plan, "planId"), try (plan["entries"] ?? .array([])).decode())
            case "state_update":
                self = .state(try ForegroundState(json: json))
            case "subagent_update":
                self = .subagent(sessionId: try ACPv2.string(json, "sessionId"), title: try Patch(json["title"], ACPv2.string))
            case "replay_complete":
                self = .replayComplete
            default:
                self = .other(kind: kind)
            }
        }
    }

    // MARK: session/request_permission

    struct PermissionRequest: Sendable, Equatable {
        enum Subject: Sendable, Equatable {
            /// A patch of a tool call the client may already know.
            case toolCall(ToolCallPatch)
            case command(String, cwd: String)
            /// No subject, or one of a type this client doesn't know: no project rule may cover it.
            case unspecified
        }

        var sessionId: String
        /// The agent's words for the prompt. They don't describe the operation reliably: that is the subject's job.
        var title: String
        var details: String?
        var subject: Subject
        var options: [ACP.PermissionOption]

        init(params: ACPJSON?) throws {
            guard let params else { throw JSONRPCError.invalidParams("session/request_permission") }
            sessionId = try ACPv2.string(params, "sessionId")
            title = try ACPv2.string(params, "title")
            details = params["description"]?.stringValue
            options = try (params["options"] ?? .null).decode()
            let json = params["subject"]
            switch json?["type"]?.stringValue {
            case "tool_call": subject = .toolCall(try ToolCallPatch(json: json?["toolCall"] ?? .null))
            case "command": subject = .command(try ACPv2.string(json ?? .null, "command"), cwd: try ACPv2.string(json ?? .null, "cwd"))
            default: subject = .unspecified
            }
        }
    }

    // MARK: MCP servers

    /// blu's server object (`MCPServerDefinition.acpJSON`) in the v2 shape: every transport is named, and a stdio
    /// command is an absolute path (agents reject `npx`). Nil when the command is nowhere to be found.
    static func mcpServer(_ json: ACPJSON, cwd: URL, path: String) -> ACPJSON? {
        guard var object = json.objectValue, object["type"] == nil else { return json }
        guard let command = absolutePath(of: object["command"]?.stringValue ?? "", cwd: cwd, path: path) else { return nil }
        object["type"] = "stdio"
        object["command"] = .string(command)
        return .object(object)
    }

    /// Where a command line's first word is, by the rules of a shell: a path as it is, a name through `PATH`.
    static func absolutePath(of command: String, cwd: URL, path: String) -> String? {
        guard !command.isEmpty else { return nil }
        if command.contains("/") {
            let path = (command as NSString).expandingTildeInPath
            return path.hasPrefix("/") ? path : cwd.appendingPathComponent(path).standardizedFileURL.path
        }
        return path.split(separator: ":").map { "\($0)/\(command)" }
            .first { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: Decoding helpers

    private static func string(_ json: ACPJSON, _ key: String) throws -> String {
        guard let value = json[key]?.stringValue else { throw JSONRPCError.invalidParams(key) }
        return value
    }

    private static func string(_ json: ACPJSON) throws -> String {
        guard let value = json.stringValue else { throw JSONRPCError.invalidParams("expected a string") }
        return value
    }

    private static func array(_ json: ACPJSON) throws -> [ACPJSON] {
        guard let value = json.arrayValue else { throw JSONRPCError.invalidParams("expected an array") }
        return value
    }

    /// Nil for a content type this client doesn't know.
    private static func toolCallContent(_ json: ACPJSON) -> ACP.ToolCallContent? {
        guard json["type"]?.stringValue == "diff" else { return ACP.ToolCallContent(json: json) }
        let changes = (json["changes"]?.arrayValue ?? []).compactMap { change -> ACP.FileChange? in
            guard let path = change["path"]?.stringValue else { return nil }
            return ACP.FileChange(operation: change["operation"]?.stringValue ?? "", path: path,
                                  oldPath: change["oldPath"]?.stringValue)
        }
        return .changes(changes)
    }
}
