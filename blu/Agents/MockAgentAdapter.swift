import Foundation

/// Test agent that walks through realistic states without touching any files.
/// All messages are explicitly marked as mock.
actor MockAgentAdapter: AgentAdapter {
    nonisolated let kind = AgentKind.mock
    nonisolated let capabilities = AgentCapabilities(supportsSteering: true, supportsApprovals: true, isMock: true)

    /// Instructions containing these words (the user's words, in Russian or English) trigger a mock approval request.
    static let approvalTriggers = ["удали", "удалить", "снеси", "delete", "remove", "rm "]

    private let step: Duration

    private struct Turn {
        var continuation: AsyncStream<AgentEvent>.Continuation
        var worker: Task<Void, Never>?
        var approval: CheckedContinuation<ApprovalDecision, Never>?
        var approvalId: String?
        var refinements: [String] = []
    }

    private var turns: [String: Turn] = [:]

    init(step: Duration = .milliseconds(400)) {
        self.step = step
    }

    nonisolated func run(_ request: AgentTurnRequest) -> AsyncStream<AgentEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        let turnId = "mock-turn-" + UUID().uuidString.prefix(8).lowercased()
        Task { await self.begin(turnId: turnId, request: request, continuation: continuation) }
        return stream
    }

    private func begin(turnId: String, request: AgentTurnRequest, continuation: AsyncStream<AgentEvent>.Continuation) {
        turns[turnId] = Turn(continuation: continuation)
        turns[turnId]?.worker = Task { await self.work(turnId: turnId, request: request) }
    }

    private func work(turnId: String, request: AgentTurnRequest) async {
        let session = request.sessionId ?? "mock-session-" + request.projectId.uuidString.prefix(8).lowercased()
        emit(turnId, .sessionReady(sessionId: session))
        emit(turnId, .turnStarted(turnId: turnId))

        let steps = [String(localized: "[mock] reading the task"), String(localized: "[mock] “analyzing” the project"),
                     String(localized: "[mock] “making changes”")]
        for text in steps {
            do { try await Task.sleep(for: step) } catch { return }
            guard turns[turnId] != nil else { return }
            emit(turnId, .progress(text))
        }

        let lowered = request.instruction.lowercased()
        if Self.approvalTriggers.contains(where: { lowered.contains($0) }) {
            let approvalId = "mock-approval-" + UUID().uuidString.prefix(6).lowercased()
            turns[turnId]?.approvalId = approvalId
            emit(turnId, .approvalRequested(ApprovalRequest(
                id: approvalId,
                summary: String(localized: "[mock] Allow “deleting” for: \(request.instruction)"))))
            let decision = await withCheckedContinuation { cont in
                turns[turnId]?.approval = cont
            }
            guard turns[turnId] != nil, !Task.isCancelled else { return }
            if decision == .deny {
                finish(turnId, .failed(String(localized: "The user denied the action")))
                return
            }
            emit(turnId, .progress(String(localized: "[mock] permission granted")))
        }

        do { try await Task.sleep(for: step) } catch { return }
        guard let turn = turns[turnId] else { return }
        var summary = String(localized: "I'm a mock agent: I can't answer or do anything, I only repeat. For real work pick Claude or Codex in this project's settings. You said: \(request.instruction)")
        if !turn.refinements.isEmpty {
            summary += "\n" + String(localized: "Refinements: \(turn.refinements.joined(separator: "; "))")
        }
        let artifact = ArtifactDraft(type: .text, uri: "mock://\(turnId)/summary",
                                     metadata: ["title": String(localized: "Mock summary"), "body": summary])
        var artifacts = [artifact]
        // A page that builds itself, so the blob has something to scatter around (D37).
        if let page = DemoPreview.write(instruction: request.instruction, id: turnId) {
            artifacts.append(ArtifactDraft(type: .webPreview, uri: page.absoluteString,
                                           metadata: ["title": String(localized: "Demo page")]))
        }
        finish(turnId, .completed(summary: summary, artifacts: artifacts))
    }

    func steer(turnId: String, revision: Int, instruction: String) async throws {
        guard turns[turnId] != nil else { throw AgentError.unknownTurn(turnId) }
        turns[turnId]?.refinements.append(instruction)
        emit(turnId, .steered(revision: revision))
        emit(turnId, .progress(String(localized: "[mock] got the refinement (revision \(revision)): \(instruction)")))
    }

    func interrupt(turnId: String) async {
        guard let turn = turns[turnId] else { return }
        turn.worker?.cancel()
        turn.approval?.resume(returning: .deny)
        turns[turnId]?.approval = nil
        finish(turnId, .cancelled)
    }

    func respond(turnId: String, approvalId: String, decision: ApprovalDecision) async {
        guard let turn = turns[turnId], turn.approvalId == approvalId, let cont = turn.approval else { return }
        turns[turnId]?.approval = nil
        turns[turnId]?.approvalId = nil
        cont.resume(returning: decision)
    }

    private func emit(_ turnId: String, _ event: AgentEvent) {
        turns[turnId]?.continuation.yield(event)
    }

    private func finish(_ turnId: String, _ event: AgentEvent) {
        guard let turn = turns.removeValue(forKey: turnId) else { return }
        turn.continuation.yield(event)
        turn.continuation.finish()
    }
}
