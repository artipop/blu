// Adapted from Savoia (../six/Savoia/ACP)
import Foundation

/// ACP client over one agent process: handshake, sessions, prompts, cancel. Agent-initiated traffic
/// (`session/update`, `session/request_permission`) goes to the handlers passed in.
actor ACPClient {
    typealias UpdateHandler = @Sendable (ACP.SessionNotification) async -> Void
    typealias PermissionHandler = @Sendable (ACP.RequestPermissionRequest) async -> ACP.RequestPermissionOutcome

    let definition: ACPAgentDefinition
    private let process: ACPAgentProcess
    private let connection: JSONRPCConnection
    private let onUpdate: UpdateHandler
    private let onPermission: PermissionHandler

    private(set) var agentInfo: ACP.Implementation?
    private(set) var agentCapabilities: ACP.AgentCapabilities?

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
        await connection.setOnClose(handler)
    }

    // MARK: Lifecycle

    /// The handshake. Must be called once before anything else.
    func initialize(clientInfo: ACP.Implementation = .init(name: "blu", title: "blu", version: "1.0")) async throws -> ACP.InitializeResponse {
        let onUpdate = onUpdate
        let onPermission = onPermission
        await connection.setHandlers(
            request: { method, params in
                switch method {
                case "session/request_permission":
                    let request = try ACP.RequestPermissionRequest(params: params)
                    return await onPermission(request).json
                default:
                    // fs/* and terminal/* are not offered in clientCapabilities.
                    throw JSONRPCError.methodNotFound(method)
                }
            },
            notification: { method, params in
                guard method == "session/update", let notification = try? ACP.SessionNotification(params: params) else { return }
                await onUpdate(notification)
            }
        )
        let request = ACP.InitializeRequest(clientInfo: clientInfo)
        let result = try await connection.request("initialize", params: ACPJSON(encoding: request))
        let response: ACP.InitializeResponse = try result.decode()
        guard response.protocolVersion == ACP.protocolVersion else {
            throw JSONRPCError.internalError(String(localized: "Unsupported ACP version: \(response.protocolVersion)"))
        }
        agentInfo = response.agentInfo
        agentCapabilities = response.agentCapabilities
        return response
    }

    func shutdown() {
        process.terminate()
    }

    // MARK: Sessions

    func newSession(cwd: URL, additionalDirectories: [URL] = [], mcpServers: [ACPJSON] = []) async throws -> String {
        let request = ACP.NewSessionRequest(cwd: cwd.path,
                                            additionalDirectories: additionalDirectories.isEmpty ? nil : additionalDirectories.map(\.path),
                                            mcpServers: mcpServers)
        let response: ACP.NewSessionResponse = try await connection.request("session/new", params: ACPJSON(encoding: request)).decode()
        return response.sessionId
    }

    /// Resumes a session; the agent replays its history as `session/update`s before answering.
    func loadSession(id: String, cwd: URL, additionalDirectories: [URL] = [], mcpServers: [ACPJSON] = []) async throws {
        let request = ACP.LoadSessionRequest(sessionId: id, cwd: cwd.path,
                                             additionalDirectories: additionalDirectories.isEmpty ? nil : additionalDirectories.map(\.path),
                                             mcpServers: mcpServers)
        _ = try await connection.request("session/load", params: ACPJSON(encoding: request))
    }

    /// Sends a prompt and waits for the turn to finish. Returns the raw `stopReason`.
    func prompt(sessionId: String, text: String) async throws -> String {
        let request = ACP.PromptRequest(sessionId: sessionId, prompt: [.text(text)])
        let response: ACP.PromptResponse = try await connection.request("session/prompt", params: ACPJSON(encoding: request)).decode()
        return response.stopReason
    }

    func cancel(sessionId: String) async throws {
        try await connection.notify("session/cancel", params: ["sessionId": .string(sessionId)])
    }
}
