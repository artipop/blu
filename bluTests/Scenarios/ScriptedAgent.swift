import Foundation
@testable import blu

/// An agent the scenario drives by hand: a turn starts and then stays at work until the test finishes it, so
/// "runs in parallel" and "waits in the queue" can be checked. It counts as a real agent (not a mock), so the
/// orchestrator gives it worktrees and parallel conversations like Claude.
actor ScriptedAgent: AgentAdapter {
    nonisolated let kind: AgentKind
    nonisolated let capabilities: AgentCapabilities

    struct Received: Sendable {
        var taskId: UUID
        var instruction: String
        var sessionId: String
        var workingDirectory: URL?
        var prefersQuickAnswer = false
    }

    private var turns: [UUID: (turnId: String, continuation: AsyncStream<AgentEvent>.Continuation)] = [:]
    private(set) var received: [Received] = []
    private var sessions = 0

    /// `steers`: it says it takes refinements in mid-turn; `refuses`: and then doesn't (an agent that picked ACP v1).
    init(_ kind: AgentKind = .claude, steers: Bool = false, refuses: Bool = false) {
        self.kind = kind
        self.refuses = refuses
        capabilities = AgentCapabilities(supportsSteering: steers, supportsApprovals: true, isMock: false)
    }

    private let refuses: Bool
    private(set) var steered: [String] = []

    nonisolated func run(_ request: AgentTurnRequest) -> AsyncStream<AgentEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        Task { await self.begin(request, continuation) }
        return stream
    }

    private func begin(_ request: AgentTurnRequest, _ continuation: AsyncStream<AgentEvent>.Continuation) {
        let session = request.sessionId ?? { sessions += 1; return "scripted-\(sessions)" }()
        let turnId = "scripted-turn-" + UUID().uuidString.prefix(6).lowercased()
        turns[request.taskId] = (turnId, continuation)
        received.append(Received(taskId: request.taskId, instruction: request.instruction, sessionId: session,
                                 workingDirectory: request.workingDirectory,
                                 prefersQuickAnswer: request.prefersQuickAnswer))
        continuation.yield(.sessionReady(sessionId: session))
        continuation.yield(.turnStarted(turnId: turnId))
        continuation.yield(.progress("working on: \(request.instruction)"))
    }

    /// Ends the task's turn with an answer (which may end with a question to the user). Waits up to five seconds
    /// for the turn to start; false if it never did.
    @discardableResult
    func finish(_ taskId: UUID, summary: String) async -> Bool {
        for _ in 0..<100 where turns[taskId] == nil { try? await Task.sleep(for: .milliseconds(50)) }
        guard let turn = turns.removeValue(forKey: taskId) else { return false }
        turn.continuation.yield(.completed(summary: summary, artifacts: []))
        turn.continuation.finish()
        return true
    }

    func step(_ taskId: UUID, _ line: String) async {
        for _ in 0..<100 where turns[taskId] == nil { try? await Task.sleep(for: .milliseconds(50)) }
        turns[taskId]?.continuation.yield(.progress(line))
    }

    /// The agent says something without ending the turn. Waits for the turn to start, like `finish`.
    func say(_ taskId: UUID, _ words: String, ends: Bool = false) async {
        for _ in 0..<100 where turns[taskId] == nil { try? await Task.sleep(for: .milliseconds(50)) }
        turns[taskId]?.continuation.yield(.words(words, ends: ends))
    }

    private(set) var prepared: [AgentTurnRequest] = []
    func prepare(_ request: AgentTurnRequest) async { prepared.append(request) }

    func isWorking(on taskId: UUID) -> Bool { turns[taskId] != nil }

    func steer(turnId: String, revision: Int, instruction: String) async throws {
        guard capabilities.supportsSteering, !refuses else { throw AgentError.steeringUnsupported }
        steered.append(instruction)
    }

    func interrupt(turnId: String) async {
        guard let (taskId, turn) = turns.first(where: { $0.value.turnId == turnId }) else { return }
        turns[taskId] = nil
        turn.continuation.yield(.cancelled)
        turn.continuation.finish()
    }

    func respond(turnId: String, approvalId: String, decision: ApprovalDecision) async {}
}
