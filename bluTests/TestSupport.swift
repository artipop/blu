import Foundation
import Testing
@testable import blu

/// Polls `condition` every 10 ms until it holds or `timeout` elapses. Returns the final value of the condition.
@discardableResult
func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
        if clock.now >= deadline { return condition() }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// Lets in-flight events settle for a short time (used to prove that something does NOT happen).
func pause(_ duration: Duration = .milliseconds(150)) async {
    try? await Task.sleep(for: duration)
}

/// Whole-second date: SQLite stores dates as text with millisecond precision.
func fixedDate(_ offset: TimeInterval = 0) -> Date {
    Date(timeIntervalSince1970: 1_790_000_000 + offset)
}

/// Orchestrator wired to an in-memory store and the mock agent, recording blob events.
@MainActor
final class OrchestratorHarness {
    let store: DatabaseStore
    let orchestrator: TaskOrchestrator
    var projects: [UUID: Project] = [:]
    private(set) var events: [(UUID, BlobEvent)] = []
    private(set) var errors: [String] = []

    init(store: DatabaseStore? = nil, projects: [Project] = [],
         adapters: [any AgentAdapter] = [MockAgentAdapter(step: .milliseconds(10))]) throws {
        self.store = try store ?? DatabaseStore.inMemory()
        orchestrator = TaskOrchestrator(store: self.store, registry: AgentRegistry(adapters))
        for p in projects { self.projects[p.id] = p }
        orchestrator.projectLookup = { [weak self] id in self?.projects[id] }
        orchestrator.onBlobEvent = { [weak self] id, event in self?.events.append((id, event)) }
        orchestrator.onError = { [weak self] message in self?.errors.append(message) }
    }

    func events(for projectId: UUID) -> [BlobEvent] {
        events.filter { $0.0 == projectId }.map(\.1)
    }

    func task(_ id: UUID) -> AgentTask? { orchestrator.tasks[id] }

    func status(_ id: UUID) -> TaskStatus? { orchestrator.tasks[id]?.status }
}

extension SubmitOutcome {
    var taskId: UUID? {
        switch self {
        case .started(let id), .queued(let id), .refined(let id, _): id
        case .duplicate, .rejected: nil
        }
    }
}

@MainActor
final class SpyVoiceSession: VoiceSession {
    var state: VoiceState = .off
    var unavailableReason: String? = "spy"
    weak var delegate: VoiceSessionDelegate?
    private(set) var stopSpeakingCount = 0
    /// Spoken answers: (text, delegation id).
    private(set) var said: [(text: String, delegationId: String?)] = []
    private(set) var notes: [(text: String, delegationId: String?)] = []
    func start() async { state = .listening }
    func stop() { state = .off }
    func stopSpeaking() { stopSpeakingCount += 1 }
    func say(_ text: String, delegationId: String?) { said.append((text, delegationId)) }
    func note(_ text: String, delegationId: String?) { notes.append((text, delegationId)) }
}
