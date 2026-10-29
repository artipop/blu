import Foundation

/// Real coding agent (Codex via `codex-acp`, Claude via `claude-agent-acp`) over the Agent Client Protocol.
///
/// One agent process per adapter, started lazily and restarted if it died. Each project gets its own ACP session
/// (cwd = project folder), so several projects run concurrently on one process. ACP has no `turn/steer`, so
/// refinements are queued by the orchestrator (D7). Permission requests are never answered without the user.
actor ACPAgentAdapter: AgentAdapter {
    nonisolated let kind: AgentKind
    nonisolated let capabilities = AgentCapabilities(supportsSteering: false, supportsApprovals: true, isMock: false)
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
        /// MCP servers the session was opened with: a changed list reopens it (`session/load`).
        var mcpServers: [MCPServerDefinition]
    }

    private var client: ACPClient?
    private var starting: Task<ACPClient, Error>?
    private var loadSessionSupported = false
    private var additionalDirectoriesSupported = false
    private var httpMCPSupported = false
    private let mcpSecrets: any MCPSecrets
    /// Sessions open in the current agent process, with their cwd and linked folders.
    private var liveSessions: [String: SessionScope] = [:]
    /// Sessions with a `session/prompt` still in flight (e.g. right after an interrupt).
    private var busySessions: Set<String> = []
    private var sessionTurns: [String: String] = [:]
    private var turns: [String: Turn] = [:]

    /// `definition` overrides the launch command (tests point it at a fake agent).
    init(_ kind: AgentKind, definition: ACPAgentDefinition? = nil, mcpSecrets: any MCPSecrets = KeychainMCPSecrets.shared) {
        guard let resolved = definition ?? ACPAgentDefinition.builtIn(kind) else {
            preconditionFailure("No ACP agent for \(kind)")
        }
        self.kind = kind
        self.definition = resolved
        self.mcpSecrets = mcpSecrets
    }

    // MARK: AgentAdapter

    nonisolated func run(_ request: AgentTurnRequest) -> AsyncStream<AgentEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        let turnId = "acp-turn-" + UUID().uuidString.prefix(8).lowercased()
        Task { await self.begin(turnId: turnId, request: request, continuation: continuation) }
        return stream
    }

    func steer(turnId: String, revision: Int, instruction: String) async throws {
        throw AgentError.steeringUnsupported
    }

    func interrupt(turnId: String) async {
        guard let turn = turns[turnId] else { return }
        let client = client
        finish(turnId, .cancelled) // also answers pending permission requests with `cancelled`
        if let sessionId = turn.sessionId, let client {
            try? await client.cancel(sessionId: sessionId)
        }
    }

    func respond(turnId: String, approvalId: String, decision: ApprovalDecision) async {
        guard let index = turns[turnId]?.approvals.firstIndex(where: { $0.request.id == approvalId }),
              let approval = turns[turnId]?.approvals.remove(at: index) else { return }
        approval.continuation.resume(returning: ACPMapping.permissionOutcome(options: approval.options, decision: decision))
        if index == 0, let next = turns[turnId]?.approvals.first {
            emit(turnId, .approvalRequested(next.request))
        }
    }

    /// Stops the agent process. Running turns fail with "agent exited".
    func shutdown() async {
        let client = client
        self.client = nil
        liveSessions = [:]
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
            finish(turnId, .failed(String(localized: "The project folder isn't found: \(cwd.path)")))
            return
        }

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
        let additional = additionalDirectoriesSupported ? linked : []
        var instruction = request.instruction
        if !additionalDirectoriesSupported, !linked.isEmpty {
            // Words for the agent: English, like everything the models read (D38).
            instruction = "Linked project folders: " + linked.map(\.path).joined(separator: ", ") + "\n\n" + instruction
        }

        let sessionId: String
        do {
            sessionId = try await openSession(client, requested: request.sessionId, cwd: cwd, additional: additional,
                                              mcp: mcpServers(request, turnId: turnId))
        } catch {
            finish(turnId, .failed(await failureMessage(error, client: client)))
            return
        }
        await waitUntilIdle(sessionId)
        guard turns[turnId] != nil else { return }

        turns[turnId]?.sessionId = sessionId
        sessionTurns[sessionId] = turnId
        emit(turnId, .sessionReady(sessionId: sessionId))
        emit(turnId, .turnStarted(turnId: turnId))

        busySessions.insert(sessionId)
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

    private func waitUntilIdle(_ sessionId: String, timeout: Duration = .seconds(15)) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while busySessions.contains(sessionId), ContinuousClock.now < deadline {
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

    private func receive(_ notification: ACP.SessionNotification) {
        guard let turnId = sessionTurns[notification.sessionId], turns[turnId] != nil,
              let lines = turns[turnId]?.transcript.apply(notification.update) else { return }
        for line in lines { emit(turnId, .progress(line)) }
    }

    private func requestPermission(_ request: ACP.RequestPermissionRequest) async -> ACP.RequestPermissionOutcome {
        guard let turnId = sessionTurns[request.sessionId], turns[turnId] != nil else { return .cancelled }
        flushProgress(turnId)
        let approval = ApprovalRequest(id: "acp-approval-" + UUID().uuidString.prefix(8).lowercased(),
                                       summary: ACPMapping.permissionSummary(request),
                                       subject: ACPMapping.approvalSubject(request),
                                       canAlwaysAllow: request.options.contains { $0.kind == "allow_always" })
        return await withCheckedContinuation { continuation in
            guard turns[turnId] != nil else {
                continuation.resume(returning: .cancelled)
                return
            }
            turns[turnId]?.approvals.append(PendingApproval(request: approval, options: request.options,
                                                            continuation: continuation))
            if turns[turnId]?.approvals.count == 1 { emit(turnId, .approvalRequested(approval)) }
        }
    }

    // MARK: Process & sessions

    private func connectedClient() async throws -> ACPClient {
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
                onUpdate: { [weak self] notification in await self?.receive(notification) },
                onPermission: { [weak self] request in await self?.requestPermission(request) ?? .cancelled })
        } catch {
            throw LaunchFailure(message: String(localized: "Couldn't launch \(definition.command): \(error.localizedDescription)"))
        }
        do {
            let info = try await client.initialize()
            loadSessionSupported = info.agentCapabilities?.loadSession == true
            additionalDirectoriesSupported = info.agentCapabilities?.supportsAdditionalDirectories == true
            httpMCPSupported = info.agentCapabilities?.mcpCapabilities?.http == true
        } catch {
            let message = await failureMessage(error, client: client)
            await client.shutdown()
            throw LaunchFailure(message: message)
        }
        self.client = client
        liveSessions = [:]
        await client.setOnClose { [weak self] in
            Task { await self?.dropClient(client) }
        }
        return client
    }

    private func dropClient(_ dead: ACPClient) {
        guard client === dead else { return }
        client = nil
        liveSessions = [:]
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

    /// Reuses the session if it is open in this process with the same folders, otherwise `session/load`
    /// (when supported, also when only the linked folders changed: ACP allows that for the same cwd),
    /// else `session/new`.
    private func openSession(_ client: ACPClient, requested: String?, cwd: URL, additional: [URL],
                             mcp: (servers: [MCPServerDefinition], json: [ACPJSON])) async throws -> String {
        let scope = SessionScope(cwd: cwd.path, additional: additional.map(\.path), mcpServers: mcp.servers)
        if let requested {
            let live = liveSessions[requested]
            if live == scope { return requested }
            if loadSessionSupported, live == nil || live?.cwd == scope.cwd {
                do {
                    try await client.loadSession(id: requested, cwd: cwd, additionalDirectories: additional,
                                                 mcpServers: mcp.json)
                    liveSessions[requested] = scope
                    return requested
                } catch {
                    if (error as? JSONRPCError)?.isConnectionClosed == true { throw error }
                    // Unknown or expired session: start a fresh one below.
                }
            }
        }
        let sessionId = try await client.newSession(cwd: cwd, additionalDirectories: additional, mcpServers: mcp.json)
        liveSessions[sessionId] = scope
        return sessionId
    }

    /// The project's MCP servers as ACP wants them, with Keychain values filled in. A remote server goes only to
    /// an agent that speaks HTTP MCP; one it cannot take is reported in the transcript instead of failing the turn.
    private func mcpServers(_ request: AgentTurnRequest, turnId: String) -> (servers: [MCPServerDefinition], json: [ACPJSON]) {
        var servers: [MCPServerDefinition] = []
        var json: [ACPJSON] = []
        for server in request.mcpServers {
            if server.isRemote, !httpMCPSupported {
                emit(turnId, .progress(String(localized: "MCP “\(server.name)”: the agent doesn't connect remote MCP servers")))
                continue
            }
            let missing = server.secrets.filter {
                mcpSecrets.value(project: request.projectId, server: server.id, name: $0) == nil
            }
            if !missing.isEmpty {
                let names = missing.joined(separator: ", ")
                emit(turnId, .progress(String(localized: "MCP “\(server.name)”: no value in the Keychain for \(names)")))
            }
            servers.append(server)
            json.append(server.acpJSON { self.mcpSecrets.value(project: request.projectId, server: server.id, name: $0) })
        }
        return (servers, json)
    }
}
