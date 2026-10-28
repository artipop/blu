import Foundation

/// Test agent that walks through realistic states without touching any files.
/// All messages are explicitly marked as mock.
actor MockAgentAdapter: AgentAdapter {
    nonisolated let kind = AgentKind.mock
    nonisolated let capabilities = AgentCapabilities(supportsSteering: true, supportsApprovals: true, isMock: true)

    /// Instructions containing these words trigger a mock approval request.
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

    init(step: Duration = .milliseconds(1400)) {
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

        let steps = ["[mock] читаю задачу", "[mock] «анализирую» проект", "[mock] «вношу изменения»"]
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
                summary: "[mock] Разрешить «удаление» для: \(request.instruction)")))
            let decision = await withCheckedContinuation { cont in
                turns[turnId]?.approval = cont
            }
            guard turns[turnId] != nil, !Task.isCancelled else { return }
            if decision == .deny {
                finish(turnId, .failed("Действие отклонено пользователем"))
                return
            }
            emit(turnId, .progress("[mock] разрешение получено"))
        }

        do { try await Task.sleep(for: step) } catch { return }
        guard let turn = turns[turnId] else { return }
        var summary = "Тестовый результат (mock-агент, файлы не менялись): \(request.instruction)"
        if !turn.refinements.isEmpty {
            summary += "\nУточнения: " + turn.refinements.joined(separator: "; ")
        }
        let artifact = ArtifactDraft(type: .text, uri: "mock://\(turnId)/summary",
                                     metadata: ["title": "Mock-резюме", "body": summary])
        finish(turnId, .completed(summary: summary, artifacts: [artifact]))
    }

    func steer(turnId: String, revision: Int, instruction: String) async throws {
        guard turns[turnId] != nil else { throw AgentError.unknownTurn(turnId) }
        turns[turnId]?.refinements.append(instruction)
        emit(turnId, .steered(revision: revision))
        emit(turnId, .progress("[mock] учтено уточнение (ревизия \(revision)): \(instruction)"))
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
