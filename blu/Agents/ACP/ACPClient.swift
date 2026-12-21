// Adapted from Savoia (https://github.com/artipop/savoia/tree/main/Savoia/ACP)
import Foundation
import os

nonisolated private let agentsLog = Logger(subsystem: AppIdentity.logSubsystem, category: "agents")

/// A child session (a subagent) of the session a prompt went to. Only ACP v2 agents report them here.
nonisolated struct ACPChildSession: Sendable, Equatable {
    var id: String
    var title: String?
}

nonisolated enum ACPSessionUpdate: Sendable, Equatable {
    case v1(ACP.SessionUpdate)
    case v2(ACPv2.SessionUpdate)
}

nonisolated enum ACPPermissionRequest: Sendable {
    case v1(ACP.RequestPermissionRequest)
    case v2(ACPv2.PermissionRequest)
}

/// What the agent can do, whatever version it told it in.
nonisolated struct ACPAgentFeatures: Sendable, Equatable {
    var version: ACP.ProtocolVersion
    var restoresSessions: Bool
    var additionalDirectories: Bool
    var stdioMCP: Bool
    var httpMCP: Bool
}

/// ACP client over one agent process: handshake, sessions, prompts, cancel. The agent picks the protocol version in
/// the handshake, and what differs between v1 and v2 on the wire ends here (D49): a prompt returns when its work is
/// over, updates and permission requests come under the session the prompt went to, with the child session if any.
actor ACPClient {
    typealias UpdateHandler = @Sendable (_ sessionId: String, _ child: ACPChildSession?, _ update: ACPSessionUpdate) async -> Void
    /// Its task is cancelled when the agent withdraws the request.
    typealias PermissionHandler = @Sendable (_ sessionId: String, _ child: ACPChildSession?,
                                             _ request: ACPPermissionRequest) async -> ACP.RequestPermissionOutcome

    let definition: ACPAgentDefinition
    private let process: ACPAgentProcess
    private let connection: JSONRPCConnection
    private let onUpdate: UpdateHandler
    private let onPermission: PermissionHandler
    private var onClose: (@Sendable () -> Void)?
    private var hasClosed = false

    private(set) var version = ACP.ProtocolVersion.v1

    // ACP v2 only.
    private var sessions: [String: ACPv2Session] = [:]
    /// Child sessions by their id, with the parent each one was announced on.
    private var children: [String: (parent: String, title: String?)] = [:]
    /// Accepted prompts whose work goes on, by session.
    private var waiters: [String: CheckedContinuation<ACPv2.TurnEnd, Error>] = [:]

    /// How hard the agent thinks in a session, when it lets the client choose (config option `thought_level`).
    private struct ThoughtLevel {
        var configId: String
        var usual: String
        var current: String
    }
    private var thoughtLevels: [String: ThoughtLevel] = [:]
    /// The value both Claude and Codex offer for quick answers.
    private static let quickLevel = "low"

    init(definition: ACPAgentDefinition, environment: [String: String],
         onUpdate: @escaping UpdateHandler, onPermission: @escaping PermissionHandler) throws {
        self.definition = definition
        self.onUpdate = onUpdate
        self.onPermission = onPermission
        process = try ACPAgentProcess(definition: definition, environment: environment)
        connection = process.connection
    }

    nonisolated var isRunning: Bool { process.isRunning }
    nonisolated func recentStderr(lines: Int = 8) -> String { process.recentStderr(lines: lines) }

    var isClosed: Bool { get async { await connection.isClosed } }

    func setOnClose(_ handler: @escaping @Sendable () -> Void) async {
        onClose = handler
        if await connection.isClosed { connectionClosed() }
    }

    private func connectionClosed() {
        hasClosed = true
        for waiter in waiters.values { waiter.resume(throwing: JSONRPCError.connectionClosed) }
        waiters = [:]
        onClose?()
        onClose = nil
    }

    // MARK: Lifecycle

    /// The handshake. Must be called once before anything else. Asks for `latest`; the agent may pick a lower version.
    func initialize(latest: ACP.ProtocolVersion,
                    clientInfo: ACP.Implementation = .init(name: "blu", title: "blu", version: "1.0")) async throws -> ACPAgentFeatures {
        await connection.setOnClose { [weak self] in Task { await self?.connectionClosed() } }
        await connection.setHandlers(
            request: { [weak self] method, params in
                guard let self else { throw JSONRPCError.connectionClosed }
                return try await self.answer(method, params)
            },
            notification: { [weak self] method, params in await self?.receive(method, params) })
        let request = switch latest {
        case .v1: try ACPJSON(encoding: ACP.InitializeRequest(clientInfo: clientInfo))
        case .v2: try ACPJSON(encoding: ACPv2.InitializeRequest(info: clientInfo))
        }
        let result = try await connection.request("initialize", params: request)
        let picked = result["protocolVersion"]?.intValue
        guard let version = picked.flatMap(ACP.ProtocolVersion.init(rawValue:)), version <= latest else {
            throw JSONRPCError.internalError(String(localized: "Unsupported ACP version: \(picked ?? 0)"))
        }
        self.version = version
        let features: ACPAgentFeatures
        let agent: ACP.Implementation?
        switch version {
        case .v1:
            let response: ACP.InitializeResponse = try result.decode()
            let capabilities = response.agentCapabilities
            agent = response.agentInfo
            features = ACPAgentFeatures(version: .v1, restoresSessions: capabilities?.loadSession == true,
                                        additionalDirectories: capabilities?.supportsAdditionalDirectories == true,
                                        stdioMCP: true, httpMCP: capabilities?.mcpCapabilities?.http == true)
        case .v2:
            await connection.rejectInvalidMessages()
            let response = ACPv2.InitializeResponse(json: result)
            agent = response.info
            features = ACPAgentFeatures(version: .v2, restoresSessions: true,
                                        additionalDirectories: response.additionalDirectories,
                                        stdioMCP: response.stdioMCP, httpMCP: response.httpMCP)
        }
        agentsLog.info("\(self.definition.name, privacy: .public): ACP v\(version.rawValue) (asked for v\(latest.rawValue)), agent \(agent?.version ?? "?", privacy: .public)")
        return features
    }

    func shutdown() {
        process.terminate()
    }

    // MARK: From the agent

    private func answer(_ method: String, _ params: ACPJSON?) async throws -> ACPJSON {
        // fs/*, terminal/* and elicitation/* are not offered in the client's capabilities.
        guard method == "session/request_permission" else { throw JSONRPCError.methodNotFound(method) }
        switch version {
        case .v1:
            let request = try ACP.RequestPermissionRequest(params: params)
            return await onPermission(request.sessionId, nil, .v1(request)).json
        case .v2:
            let request: ACPv2.PermissionRequest
            do {
                request = try ACPv2.PermissionRequest(params: params)
            } catch let error as DecodingError {
                throw JSONRPCError.invalidParams(error.localizedDescription)
            }
            let (root, child) = origin(of: request.sessionId)
            return await onPermission(root, child, .v2(request)).json
        }
    }

    private func receive(_ method: String, _ params: ACPJSON?) async {
        switch version {
        case .v1:
            guard method == "session/update", let notification = try? ACP.SessionNotification(params: params) else { return }
            await onUpdate(notification.sessionId, nil, .v1(notification.update))
        case .v2:
            switch method {
            case "$/cancel_request":
                if let id = params?["requestId"] { await connection.cancelIncoming(id: id) }
            case "session/update":
                guard let sessionId = params?["sessionId"]?.stringValue, let json = params?["update"],
                      let update = try? ACPv2.SessionUpdate(json: json) else { return }
                await receive(update, sessionId: sessionId)
            default:
                break
            }
        }
    }

    private func receive(_ update: ACPv2.SessionUpdate, sessionId: String) async {
        if case .subagent(let childId, let title) = update { announce(childId, parent: sessionId, title: title) }
        let (root, child) = origin(of: sessionId)
        guard child == nil else {
            await onUpdate(root, child, .v2(update))
            return
        }
        if sessions[sessionId, default: ACPv2Session()].isCurrent(update) { await onUpdate(sessionId, nil, .v2(update)) }
        // After the handler: everything the agent said before `idle` has been taken in when the prompt returns.
        if let end = sessions[sessionId]?.receive(update) { waiters.removeValue(forKey: sessionId)?.resume(returning: end) }
    }

    /// The first announcement fixes the child's parent; later ones only patch the title.
    private func announce(_ childId: String, parent: String, title: ACPv2.Patch<String>) {
        if let known = children[childId] {
            children[childId]?.title = title.applied(to: known.title)
        } else if origin(of: parent).root != childId {
            children[childId] = (parent, title.applied(to: nil))
        }
    }

    /// The session a prompt went to, for a session that may be its child at any depth.
    private func origin(of sessionId: String) -> (root: String, child: ACPChildSession?) {
        guard let child = children[sessionId] else { return (sessionId, nil) }
        var root = child.parent
        while let next = children[root]?.parent { root = next }
        return (root, ACPChildSession(id: sessionId, title: child.title))
    }

    // MARK: Sessions

    func newSession(cwd: URL, additionalDirectories: [URL] = [], mcpServers: [ACPJSON] = []) async throws -> String {
        let request = ACP.NewSessionRequest(cwd: cwd.path,
                                            additionalDirectories: additionalDirectories.isEmpty ? nil : additionalDirectories.map(\.path),
                                            mcpServers: mcpServers)
        let result = try await connection.request("session/new", params: ACPJSON(encoding: request))
        let response: ACP.NewSessionResponse = try result.decode()
        readThoughtLevel(result, sessionId: response.sessionId)
        return response.sessionId
    }

    /// Reopens a session: `session/load` in v1, where the agent replays the history as updates before answering;
    /// `session/resume` in v2, where it replays only on request. blu keeps its own transcripts and never asks.
    func restoreSession(id: String, cwd: URL, additionalDirectories: [URL] = [], mcpServers: [ACPJSON] = []) async throws {
        let request = ACP.LoadSessionRequest(sessionId: id, cwd: cwd.path,
                                             additionalDirectories: additionalDirectories.isEmpty ? nil : additionalDirectories.map(\.path),
                                             mcpServers: mcpServers)
        let method = switch version {
        case .v1: "session/load"
        case .v2: "session/resume"
        }
        let result = try await connection.request(method, params: ACPJSON(encoding: request))
        readThoughtLevel(result, sessionId: id)
    }

    private func readThoughtLevel(_ setup: ACPJSON, sessionId: String) {
        let option = setup["configOptions"]?.arrayValue?.first { $0["category"]?.stringValue == "thought_level" }
        guard let option, let configId = (option["configId"] ?? option["id"])?.stringValue,
              let current = option["currentValue"]?.stringValue,
              option["options"]?.arrayValue?.contains(where: { $0["value"]?.stringValue == Self.quickLevel }) == true
        else { return }
        thoughtLevels[sessionId] = ThoughtLevel(configId: configId, usual: current, current: current)
    }

    /// Less thinking for a quicker answer, or back to the session's usual level. An agent without such a choice
    /// stays as it is.
    func setQuick(_ quick: Bool, sessionId: String) async {
        guard let level = thoughtLevels[sessionId] else { return }
        let value = quick ? Self.quickLevel : level.usual
        guard value != level.current else { return }
        thoughtLevels[sessionId]?.current = value
        var params: [String: ACPJSON] = ["sessionId": .string(sessionId), "configId": .string(level.configId),
                                         "value": .string(value)]
        if version == .v2 { params["type"] = "id" }
        do {
            _ = try await connection.request("session/set_config_option", params: .object(params))
        } catch {
            agentsLog.error("\(self.definition.name, privacy: .public): the thought level stays: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Whether the agent is at work in the session, on its own initiative included. Always false in v1, which
    /// doesn't say.
    func isActive(sessionId: String) -> Bool { sessions[sessionId]?.isActive == true }

    /// Sends a prompt and waits until its work is over. Returns the raw `stopReason`, nil when the agent gave none.
    func prompt(sessionId: String, text: String) async throws -> String? {
        let request = try ACPJSON(encoding: ACP.PromptRequest(sessionId: sessionId, prompt: [.text(text)]))
        switch version {
        case .v1:
            let response: ACP.PromptResponse = try await connection.request("session/prompt", params: request).decode()
            return response.stopReason
        case .v2:
            let end = try await promptAndWait(sessionId: sessionId, request)
            if let error = end.error { throw error }
            return end.stopReason
        }
    }

    private func promptAndWait(sessionId: String, _ request: ACPJSON) async throws -> ACPv2.TurnEnd {
        // An earlier prompt still waiting here was cancelled, and its end never came.
        waiters.removeValue(forKey: sessionId)?.resume(returning: ACPv2.TurnEnd(stopReason: "cancelled"))
        let number = sessions[sessionId, default: ACPv2Session()].promptSent()
        do {
            let result = try await connection.request("session/prompt", params: request)
            guard let messageId = result["messageId"]?.stringValue else { throw JSONRPCError.invalidParams("messageId") }
            if let end = sessions[sessionId]?.accepted(number, messageId: messageId) { return end }
        } catch {
            sessions[sessionId]?.rejected(number)
            // Cancelled before the agent took the message in: not a failure.
            if (error as? JSONRPCError)?.code == JSONRPCError.requestCancelledCode { return ACPv2.TurnEnd(stopReason: "cancelled") }
            throw error
        }
        guard !hasClosed else { throw JSONRPCError.connectionClosed }
        return try await withCheckedThrowingContinuation { waiters[sessionId] = $0 }
    }

    /// Sends one more message into the work of the session's current prompt (v2 only: `session/prompt` in any state)
    /// and returns once the agent has inserted it. The prompt it joins then ends together with the work on both.
    func join(sessionId: String, text: String) async throws {
        guard let number = sessions[sessionId]?.joinSent() else { throw JSONRPCError.internalError("No work to join") }
        let end: ACPv2.TurnEnd?
        do {
            let request = try ACPJSON(encoding: ACP.PromptRequest(sessionId: sessionId, prompt: [.text(text)]))
            let result = try await connection.request("session/prompt", params: request)
            guard let messageId = result["messageId"]?.stringValue else { throw JSONRPCError.invalidParams("messageId") }
            end = sessions[sessionId]?.joined(number, messageId: messageId)
        } catch {
            if let end = sessions[sessionId]?.joinRejected(number) {
                waiters.removeValue(forKey: sessionId)?.resume(returning: end)
            }
            throw error
        }
        if let end { waiters.removeValue(forKey: sessionId)?.resume(returning: end) }
    }

    func cancel(sessionId: String) async throws {
        let end = sessions[sessionId]?.cancelSent()
        try await connection.notify("session/cancel", params: ["sessionId": .string(sessionId)])
        if let end { waiters.removeValue(forKey: sessionId)?.resume(returning: end) }
    }
}
