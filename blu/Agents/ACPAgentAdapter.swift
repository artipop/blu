import Foundation

/// Settings of the agents' protocol, in `UserDefaults` (Settings ▸ General).
nonisolated enum ACPSettings {
    /// ACP v2 is a preview of the protocol, so it is asked for only when the user wants it (D49).
    static let v2Key = "acpV2"

    static func latestVersion(_ defaults: UserDefaults = .standard) -> ACP.ProtocolVersion {
        defaults.bool(forKey: v2Key) ? .v2 : .v1
    }
}

/// Real coding agent (Codex via `codex-acp`, Claude via `claude-agent-acp`) over the Agent Client Protocol.
///
/// One agent process per adapter, started lazily and restarted if it died. Each project gets its own ACP session
/// (cwd = project folder), so several projects run concurrently on one process. A running turn takes refinements in
/// ACP v2 only; in v1 the orchestrator keeps them until the turn ends (D7). Permission requests are never answered
/// without the user.
actor ACPAgentAdapter: AgentAdapter {
    nonisolated let kind: AgentKind
    /// The agent may still pick v1 when v2 is asked for: `steer` then throws.
    nonisolated var capabilities: AgentCapabilities {
        AgentCapabilities(supportsSteering: latestVersion() == .v2, supportsApprovals: true, isMock: false)
    }
    nonisolated let definition: ACPAgentDefinition

    private struct PendingApproval {
        var request: ApprovalRequest
        var options: [ACP.PermissionOption]
        var continuation: CheckedContinuation<ACP.RequestPermissionOutcome, Never>
    }

    private struct Turn {
        var continuation: AsyncStream<AgentEvent>.Continuation
        var worker: Task<Void, Never>?
        var sessionId: String?
        var transcript = ACPTurnTranscript()
        /// Permission requests in arrival order; only the first one is shown to the user.
        var approvals: [PendingApproval] = []
    }

    private struct LaunchFailure: Error { var message: String }

    private struct SessionScope: Equatable {
        var cwd: String
        var additional: [String]
        /// MCP servers the session was opened with: a changed list reopens it (`restoreSession`).
        var mcpServers: [MCPServerDefinition]
    }

    private var client: ACPClient?
    private var starting: Task<ACPClient, Error>?
    /// The latest protocol version the agent may pick, read before each launch.
    private let latestVersion: @Sendable () -> ACP.ProtocolVersion
    /// What `client` was launched with: the version it was asked for and its environment.
    private var requestedVersion = ACP.ProtocolVersion.v1
    private var environment: [String: String] = [:]
    private var features = ACPAgentFeatures(version: .v1, restoresSessions: false, additionalDirectories: false,
                                            stdioMCP: false, httpMCP: false)
    private let mcpSecrets: any MCPSecrets
    /// Sessions open in the current agent process, with their cwd and linked folders.
    private var liveSessions: [String: SessionScope] = [:]
    /// Sessions with a `session/prompt` still in flight (e.g. right after an interrupt).
    private var busySessions: Set<String> = []
    private var sessionTurns: [String: String] = [:]
    private var turns: [String: Turn] = [:]
    /// Preparations under way, by project: a turn waits for its project's one instead of doing the same work.
    private var preparing: [UUID: Task<Void, Never>] = [:]
    /// Sessions opened beforehand that no turn has used yet, one per scope.
    private var spareSessions: [(scope: SessionScope, id: String)] = []

    /// `definition` overrides the launch command (tests point it at a fake agent).
    init(_ kind: AgentKind, definition: ACPAgentDefinition? = nil, mcpSecrets: any MCPSecrets = KeychainMCPSecrets.shared,
         latestVersion: @escaping @Sendable () -> ACP.ProtocolVersion = { ACPSettings.latestVersion() }) {
        guard let resolved = definition ?? ACPAgentDefinition.builtIn(kind) else {
            preconditionFailure("No ACP agent for \(kind)")
        }
        self.kind = kind
        self.definition = resolved
        self.mcpSecrets = mcpSecrets
        self.latestVersion = latestVersion
    }

    // MARK: AgentAdapter

    nonisolated func run(_ request: AgentTurnRequest) -> AsyncStream<AgentEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        let turnId = "acp-turn-" + UUID().uuidString.prefix(8).lowercased()
        Task { await self.begin(turnId: turnId, request: request, continuation: continuation) }
        return stream
    }

    /// Launches the agent and opens the conversation's session, or a spare one for a new conversation. Problems are
    /// left for the turn to run into and report.
    func prepare(_ request: AgentTurnRequest) async {
        if let running = preparing[request.projectId] { return await running.value }
        let task = Task { await self.warmUp(request) }
        preparing[request.projectId] = task
        await task.value
        preparing[request.projectId] = nil
    }

    private func warmUp(_ request: AgentTurnRequest) async {
        var isDirectory: ObjCBool = false
        guard let cwd = request.workingDirectory?.standardizedFileURL,
              FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let client = try? await connectedClient(ownTurns: 0) else { return }
        let linked = existingDirectories(request.additionalDirectories, excluding: cwd)
        let additional = features.additionalDirectories ? linked : []
        let mcp = mcpServers(request, turnId: "", cwd: cwd)
        let scope = SessionScope(cwd: cwd.path, additional: additional.map(\.path), mcpServers: mcp.servers)
        if request.sessionId == nil, spareSessions.contains(where: { $0.scope == scope }) { return }
        guard let sessionId = try? await openSession(client, requested: request.sessionId, cwd: cwd, additional: additional,
                                                     mcp: mcp),
              sessionId != request.sessionId, liveSessions[sessionId] != nil else { return }
        spareSessions.append((scope, sessionId))
    }

    func steer(turnId: String, revision: Int, instruction: String) async throws {
        guard features.version == .v2 else { throw AgentError.steeringUnsupported }
        guard let sessionId = turns[turnId]?.sessionId, let client, busySessions.contains(sessionId) else {
            throw AgentError.unknownTurn(turnId)
        }
        try await client.join(sessionId: sessionId, text: instruction)
        emit(turnId, .steered(revision: revision))
    }

    func interrupt(turnId: String) async {
        guard let turn = turns[turnId] else { return }
        let client = client
        // v1 wants pending permission requests answered with `cancelled`, which `finish` does. In v2 that answer alone
        // means "not this operation", so the cancel goes first, or the agent would start on something else.
        var unanswered: [PendingApproval] = []
        if features.version == .v2 {
            unanswered = turn.approvals
            turns[turnId]?.approvals = []
        }
        finish(turnId, .cancelled)
        if let sessionId = turn.sessionId, let client {
            try? await client.cancel(sessionId: sessionId)
        }
        for approval in unanswered { approval.continuation.resume(returning: .cancelled) }
    }

    func respond(turnId: String, approvalId: String, decision: ApprovalDecision) async {
        guard let index = turns[turnId]?.approvals.firstIndex(where: { $0.request.id == approvalId }),
              let approval = turns[turnId]?.approvals.remove(at: index) else { return }
        approval.continuation.resume(returning: ACPMapping.permissionOutcome(options: approval.options, decision: decision))
        if index == 0, let next = turns[turnId]?.approvals.first {
            emit(turnId, .approvalRequested(next.request))
        }
    }

    /// The agent no longer waits for this permission.
    private func withdraw(turnId: String, approvalId: String) {
        guard let index = turns[turnId]?.approvals.firstIndex(where: { $0.request.id == approvalId }),
              let approval = turns[turnId]?.approvals.remove(at: index) else { return }
        approval.continuation.resume(returning: .cancelled)
        guard index == 0 else { return }
        emit(turnId, .approvalWithdrawn(approvalId: approvalId))
        if let next = turns[turnId]?.approvals.first { emit(turnId, .approvalRequested(next.request)) }
    }

    /// Stops the agent process. Running turns fail with "agent exited".
    func shutdown() async {
        let client = client
        self.client = nil
        liveSessions = [:]
        spareSessions = []
        await client?.shutdown()
    }

    // MARK: Turn

    private func begin(turnId: String, request: AgentTurnRequest, continuation: AsyncStream<AgentEvent>.Continuation) {
        turns[turnId] = Turn(continuation: continuation)
        turns[turnId]?.worker = Task { await self.work(turnId: turnId, request: request) }
    }

    private func work(turnId: String, request: AgentTurnRequest) async {
        guard let cwd = request.workingDirectory?.standardizedFileURL else {
            finish(turnId, .failed(String(localized: "The project has no folder")))
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            finish(turnId, .failed(String(localized: "Project folder not found: \(cwd.path)")))
            return
        }

        if let preparation = preparing[request.projectId] { await preparation.value }
        let client: ACPClient
        do {
            client = try await connectedClient()
        } catch {
            finish(turnId, .failed((error as? LaunchFailure)?.message ?? error.localizedDescription))
            return
        }
        guard turns[turnId] != nil else { return }

        // Linked folders that exist, without the main one. Agents that cannot take them hear about them in the prompt.
        let linked = existingDirectories(request.additionalDirectories, excluding: cwd)
        let additional = features.additionalDirectories ? linked : []
        var instruction = request.instruction
        if !features.additionalDirectories, !linked.isEmpty {
            // Words for the agent: English, like everything the models read (D38).
            instruction = "Linked project folders: " + linked.map(\.path).joined(separator: ", ") + "\n\n" + instruction
        }

        let sessionId: String
        do {
            sessionId = try await openSession(client, requested: request.sessionId, cwd: cwd, additional: additional,
                                              mcp: mcpServers(request, turnId: turnId, cwd: cwd))
        } catch {
            finish(turnId, .failed(await failureMessage(error, client: client)))
            return
        }
        await waitUntilIdle(sessionId, client: client)
        guard turns[turnId] != nil else { return }

        turns[turnId]?.sessionId = sessionId
        sessionTurns[sessionId] = turnId
        emit(turnId, .sessionReady(sessionId: sessionId))
        emit(turnId, .turnStarted(turnId: turnId))

        busySessions.insert(sessionId)
        if request.prefersQuickAnswer { await client.setQuick(true, sessionId: sessionId) }
        // Back to the usual level at once: the same session also does the real work.
        defer { if request.prefersQuickAnswer { Task { await client.setQuick(false, sessionId: sessionId) } } }
        do {
            let stopReason = try await client.prompt(sessionId: sessionId, text: instruction)
            busySessions.remove(sessionId)
            guard turns[turnId] != nil else { return }
            flushProgress(turnId)
            switch ACPMapping.stopOutcome(stopReason) {
            case .completed:
                let transcript = turns[turnId]?.transcript ?? ACPTurnTranscript()
                finish(turnId, .completed(summary: transcript.summary, artifacts: transcript.artifacts(turnId: turnId)))
            case .cancelled:
                finish(turnId, .cancelled)
            case .failed(let reason):
                finish(turnId, .failed(reason))
            }
        } catch {
            busySessions.remove(sessionId)
            if features.version == .v2, (error as? JSONRPCError)?.code == JSONRPCError.resourceNotFoundCode {
                liveSessions[sessionId] = nil // not active in the agent any more: the next turn restores it
            }
            guard turns[turnId] != nil else { return }
            flushProgress(turnId)
            finish(turnId, .failed(await failureMessage(error, client: client)))
        }
    }

    private func emit(_ turnId: String, _ event: AgentEvent) {
        turns[turnId]?.continuation.yield(event)
    }

    private func finish(_ turnId: String, _ event: AgentEvent) {
        guard let turn = turns.removeValue(forKey: turnId) else { return }
        for approval in turn.approvals { approval.continuation.resume(returning: .cancelled) }
        if let sessionId = turn.sessionId, sessionTurns[sessionId] == turnId { sessionTurns[sessionId] = nil }
        turn.continuation.yield(event)
        turn.continuation.finish()
    }

    private func flushProgress(_ turnId: String) {
        guard let lines = turns[turnId]?.transcript.flush() else { return }
        for line in lines { emit(turnId, .progress(line)) }
    }

    private func waitUntilIdle(_ sessionId: String, client: ACPClient, timeout: Duration = .seconds(15)) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            let isActive = await client.isActive(sessionId: sessionId)
            guard isActive || busySessions.contains(sessionId) else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func failureMessage(_ error: Error, client: ACPClient) async -> String {
        if let rpc = error as? JSONRPCError, rpc.isConnectionClosed {
            dropClient(client)
            try? await Task.sleep(for: .milliseconds(150)) // let the last stderr lines arrive
        }
        return ACPMapping.failureMessage(error, definition: definition, stderr: client.recentStderr())
    }

    // MARK: Agent → client

    private func receive(_ sessionId: String, _ child: ACPChildSession?, _ update: ACPSessionUpdate) {
        guard let turnId = sessionTurns[sessionId], turns[turnId] != nil else { return }
        let lines = switch update {
        case .v1(let update): turns[turnId]?.transcript.apply(update)
        case .v2(let update): turns[turnId]?.transcript.apply(update, child: child?.id)
        }
        for line in lines ?? [] { emit(turnId, .progress(line)) }
        if let words = turns[turnId]?.transcript.takeWords() { emit(turnId, .words(words.text, ends: words.ends)) }
    }

    private func requestPermission(_ sessionId: String, _ child: ACPChildSession?,
                                   _ request: ACPPermissionRequest) async -> ACP.RequestPermissionOutcome {
        guard let turnId = sessionTurns[sessionId], turns[turnId] != nil else { return .cancelled }
        flushProgress(turnId)
        let id = "acp-approval-" + UUID().uuidString.prefix(8).lowercased()
        let options: [ACP.PermissionOption]
        var approval: ApprovalRequest
        switch request {
        case .v1(let request):
            options = request.options
            approval = ApprovalRequest(id: id, summary: ACPMapping.permissionSummary(request),
                                       subject: ACPMapping.approvalSubject(request))
        case .v2(let request):
            options = request.options
            var call: ACP.ToolCall?
            if case .toolCall(let patch) = request.subject {
                // The subject is an update like any other, and may leave out what the agent has already told.
                receive(sessionId, child, .v2(.toolCall(patch)))
                call = turns[turnId]?.transcript.toolCall(patch.toolCallId, child: child?.id)
            }
            approval = ApprovalRequest(id: id, summary: ACPMapping.permissionSummary(request, toolCall: call, child: child),
                                       subject: ACPMapping.approvalSubject(request, toolCall: call))
        }
        approval.canAlwaysAllow = options.contains { $0.kind == "allow_always" }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard turns[turnId] != nil, !Task.isCancelled else {
                    continuation.resume(returning: .cancelled)
                    return
                }
                turns[turnId]?.approvals.append(PendingApproval(request: approval, options: options,
                                                                continuation: continuation))
                if turns[turnId]?.approvals.count == 1 { emit(turnId, .approvalRequested(approval)) }
            }
        } onCancel: {
            Task { await self.withdraw(turnId: turnId, approvalId: id) }
        }
    }

    // MARK: Process & sessions

    /// `ownTurns`: how many of the turns are the caller's.
    private func connectedClient(ownTurns: Int = 1) async throws -> ACPClient {
        // The setting changed: start again with the new version, unless that would stop another turn.
        if let client, requestedVersion != latestVersion(), turns.count <= ownTurns, busySessions.isEmpty {
            dropClient(client)
        }
        if let client {
            if client.isRunning, !(await client.isClosed) { return client }
            dropClient(client)
        }
        if let starting { return try await starting.value }
        let task = Task { try await self.launch() }
        starting = task
        defer { starting = nil }
        return try await task.value
    }

    private func launch() async throws -> ACPClient {
        var environment: [String: String]
        if definition.usesLoginShell {
            environment = await LoginShell.environment()
        } else {
            environment = ProcessInfo.processInfo.environment
            environment.removeValue(forKey: "CLAUDECODE")
        }
        let client: ACPClient
        do {
            client = try ACPClient(
                definition: definition, environment: environment,
                onUpdate: { [weak self] in await self?.receive($0, $1, $2) },
                onPermission: { [weak self] in await self?.requestPermission($0, $1, $2) ?? .cancelled })
        } catch {
            throw LaunchFailure(message: String(localized: "Couldn't launch \(definition.command): \(error.localizedDescription)"))
        }
        do {
            let latest = latestVersion()
            features = try await client.initialize(latest: latest)
            requestedVersion = latest
            self.environment = environment.merging(definition.environment) { $1 }
        } catch {
            let message = await failureMessage(error, client: client)
            await client.shutdown()
            throw LaunchFailure(message: message)
        }
        self.client = client
        liveSessions = [:]
        spareSessions = []
        await client.setOnClose { [weak self] in
            Task { await self?.dropClient(client) }
        }
        return client
    }

    private func dropClient(_ dead: ACPClient) {
        guard client === dead else { return }
        client = nil
        liveSessions = [:]
        spareSessions = []
        Task { await dead.shutdown() }
    }

    private func existingDirectories(_ urls: [URL], excluding cwd: URL) -> [URL] {
        var seen: Set<String> = [cwd.path]
        return urls.map(\.standardizedFileURL).filter { url in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue
            else { return false }
            return seen.insert(url.path).inserted
        }
    }

    /// Reuses the session if it is open in this process with the same folders, otherwise restores it (when supported,
    /// also when only the linked folders changed: ACP allows that for the same cwd), else `session/new`.
    private func openSession(_ client: ACPClient, requested: String?, cwd: URL, additional: [URL],
                             mcp: (servers: [MCPServerDefinition], json: [ACPJSON])) async throws -> String {
        let scope = SessionScope(cwd: cwd.path, additional: additional.map(\.path), mcpServers: mcp.servers)
        if let requested {
            let live = liveSessions[requested]
            if live == scope { return requested }
            if features.restoresSessions, live == nil || live?.cwd == scope.cwd {
                do {
                    try await client.restoreSession(id: requested, cwd: cwd, additionalDirectories: additional,
                                                    mcpServers: mcp.json)
                    liveSessions[requested] = scope
                    return requested
                } catch {
                    if (error as? JSONRPCError)?.isConnectionClosed == true { throw error }
                    // Unknown or expired session: start a fresh one below.
                }
            }
        }
        if let spare = spareSessions.firstIndex(where: { $0.scope == scope }) { return spareSessions.remove(at: spare).id }
        let sessionId = try await client.newSession(cwd: cwd, additionalDirectories: additional, mcpServers: mcp.json)
        liveSessions[sessionId] = scope
        return sessionId
    }

    /// The project's MCP servers as ACP wants them, with Keychain values filled in. A remote server goes only to
    /// an agent that speaks HTTP MCP; one it cannot take or start is reported in the transcript instead of failing the turn.
    private func mcpServers(_ request: AgentTurnRequest, turnId: String,
                            cwd: URL) -> (servers: [MCPServerDefinition], json: [ACPJSON]) {
        var servers: [MCPServerDefinition] = []
        var json: [ACPJSON] = []
        for server in request.mcpServers {
            if server.isRemote, !features.httpMCP {
                emit(turnId, .progress(String(localized: "MCP “\(server.name)”: the agent doesn't support remote MCP servers")))
                continue
            }
            if !server.isRemote, !features.stdioMCP {
                emit(turnId, .progress(String(localized: "MCP “\(server.name)”: the agent doesn't support local MCP servers")))
                continue
            }
            var object = server.acpJSON { self.mcpSecrets.value(project: request.projectId, server: server.id, name: $0) }
            if features.version == .v2 {
                let path = server.environment["PATH"] ?? environment["PATH"] ?? ""
                guard let v2 = ACPv2.mcpServer(object, cwd: cwd, path: path) else {
                    emit(turnId, .progress(String(localized: "MCP “\(server.name)”: `\(server.command)` not found")))
                    continue
                }
                object = v2
            }
            let missing = server.secrets.filter {
                mcpSecrets.value(project: request.projectId, server: server.id, name: $0) == nil
            }
            if !missing.isEmpty {
                let names = missing.joined(separator: ", ")
                emit(turnId, .progress(String(localized: "MCP “\(server.name)”: no value in the Keychain for \(names)")))
            }
            servers.append(server)
            json.append(object)
        }
        return (servers, json)
    }
}
