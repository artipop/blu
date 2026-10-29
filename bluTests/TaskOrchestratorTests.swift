import Foundation
import Testing
@testable import blu

@Suite("TaskOrchestrator")
@MainActor
struct TaskOrchestratorTests {
    let blue = Project(name: "LEDFIT", color: .blue)
    let red = Project(name: "Портфолио", color: .red)

    func makeHarness(store: DatabaseStore? = nil) throws -> OrchestratorHarness {
        try OrchestratorHarness(store: store, projects: [blue, red])
    }

    @Test func submitRunsToCompletion() async throws {
        let h = try makeHarness()
        let outcome = h.orchestrator.submit(projectId: blue.id, instruction: "сделай меню")
        guard case .started(let id) = outcome else {
            Issue.record("expected started, got \(outcome)")
            return
        }
        #expect(h.status(id) == .running)
        #expect(h.orchestrator.activeTask(for: blue.id)?.id == id)

        #expect(await waitUntil { h.status(id) == .completed })
        let task = try #require(h.task(id))
        #expect(task.resultSummary?.contains("сделай меню") == true)
        #expect(task.startedAt != nil && task.finishedAt != nil)
        #expect(task.agentSessionId != nil)
        #expect(h.events(for: blue.id) == [.taskStarted, .taskCompleted])
        #expect(h.events(for: red.id).isEmpty)

        let artifacts = try #require(h.orchestrator.artifacts[id])
        #expect(artifacts.count == 1)
        #expect(artifacts.first?.type == .text)
        #expect(artifacts.first?.taskId == id)
        #expect(artifacts.first?.projectId == blue.id)
        // SQLite keeps dates with millisecond precision; compare identity and payload.
        let stored = try h.store.loadArtifacts(taskId: id)
        #expect(stored.map(\.id) == artifacts.map(\.id))
        #expect(stored.map(\.metadata) == artifacts.map(\.metadata))
        #expect(stored.first?.metadata["body"] == task.resultSummary)
        #expect(try h.store.loadTasks().first { $0.id == id }?.status == .completed)
        #expect(h.errors.isEmpty)
    }

    @Test func twoProjectsRunConcurrently() async throws {
        let h = try makeHarness()
        let a = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "сделай меню").taskId)
        let b = try #require(h.orchestrator.submit(projectId: red.id, instruction: "сделай меню").taskId)
        #expect(h.status(a) == .running)
        #expect(h.status(b) == .running)
        #expect(await waitUntil { h.status(a) == .completed && h.status(b) == .completed })
        #expect(h.events(for: blue.id) == [.taskStarted, .taskCompleted])
        #expect(h.events(for: red.id) == [.taskStarted, .taskCompleted])
        #expect(h.orchestrator.artifacts[a]?.allSatisfy { $0.projectId == blue.id } == true)
        #expect(h.orchestrator.artifacts[b]?.allSatisfy { $0.projectId == red.id } == true)
    }

    @Test func secondInstructionIsQueuedThenStarts() async throws {
        let h = try makeHarness()
        let first = h.orchestrator.submit(projectId: blue.id, instruction: "сделай меню")
        let second = h.orchestrator.submit(projectId: blue.id, instruction: "добавь футер")
        let firstId = try #require(first.taskId)
        let secondId = try #require(second.taskId)
        #expect(first == .started(firstId))
        #expect(second == .queued(secondId))
        #expect(h.status(secondId) == .queued)

        #expect(await waitUntil { h.status(firstId) == .completed && h.status(secondId) == .completed })
        let firstTask = try #require(h.task(firstId))
        let secondTask = try #require(h.task(secondId))
        #expect(try #require(secondTask.startedAt) >= (try #require(firstTask.finishedAt)))
        #expect(h.events(for: blue.id) == [.taskStarted, .taskCompleted, .taskStarted, .taskCompleted])
        // The project keeps its agent session across tasks.
        #expect(secondTask.agentSessionId == firstTask.agentSessionId)
    }

    @Test func cancelStopsOnlyThatProjectsTask() async throws {
        let h = try makeHarness()
        // "удали" parks the mock in needsApproval so the turn is reliably in flight.
        let a = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "удали старые файлы").taskId)
        let b = try #require(h.orchestrator.submit(projectId: red.id, instruction: "удали старые файлы").taskId)
        #expect(await waitUntil { h.status(a) == .needsApproval && h.status(b) == .needsApproval })

        #expect(h.orchestrator.cancel(projectId: blue.id) == a)
        #expect(h.status(a) == .cancelled)
        #expect(h.status(b) == .needsApproval)
        #expect(h.events(for: blue.id).last == .taskCancelled)
        #expect(h.orchestrator.pendingApprovals[a] == nil)
        #expect(h.orchestrator.pendingApprovals[b] != nil)

        h.orchestrator.respondToApproval(taskId: b, decision: .approve)
        #expect(await waitUntil { h.status(b) == .completed })
        await pause()
        #expect(h.status(a) == .cancelled)
        #expect(!h.events(for: red.id).contains(.taskCancelled))
    }

    @Test func cancelImmediatelyAfterSubmit() async throws {
        let h = try makeHarness()
        let a = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "сделай меню").taskId)
        let b = try #require(h.orchestrator.submit(projectId: red.id, instruction: "сделай меню").taskId)
        #expect(h.orchestrator.cancel(projectId: blue.id) == a)
        #expect(h.status(a) == .cancelled)
        #expect(h.events(for: blue.id) == [.taskStarted, .taskCancelled])
        #expect(await waitUntil { h.status(b) == .completed })
        await pause()
        #expect(h.status(a) == .cancelled)
        #expect(h.orchestrator.artifacts[a, default: []].isEmpty)
    }

    @Test func cancelWithNothingToCancel() throws {
        let h = try makeHarness()
        #expect(h.orchestrator.cancel(projectId: blue.id) == nil)
    }

    @Test func cancelActiveStartsNextQueued() async throws {
        let h = try makeHarness()
        let a = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "удали файлы").taskId)
        let b = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "сделай меню").taskId)
        #expect(h.status(b) == .queued)
        h.orchestrator.cancel(projectId: blue.id)
        #expect(h.status(a) == .cancelled)
        #expect(await waitUntil { h.status(b) == .completed })
    }

    @Test func refineBumpsRevisionWithoutNewTask() async throws {
        let h = try makeHarness()
        let id = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "удали лишнее и сделай меню").taskId)
        #expect(await waitUntil { h.status(id) == .needsApproval })

        let outcome = h.orchestrator.refine(projectId: blue.id, text: "меню слева")
        #expect(outcome == .refined(id, revision: 2))
        #expect(h.orchestrator.tasks.count == 1)
        #expect(h.task(id)?.revision == 2)
        // The mock confirms the steer in the transcript.
        #expect(await waitUntil { h.task(id)?.transcript.contains { $0.text.contains("took the refinement") } == true })

        h.orchestrator.respondToApproval(taskId: id, decision: .approve)
        #expect(await waitUntil { h.status(id) == .completed })
        #expect(h.orchestrator.tasks.count == 1)
        #expect(h.task(id)?.resultSummary?.contains("меню слева") == true)
        #expect(try h.store.loadTasks().count == 1)
    }

    @Test func refineTargetsActiveTaskNotQueued() throws {
        let h = try makeHarness()
        _ = h.orchestrator.submit(projectId: blue.id, instruction: "удали файлы")
        let queued = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "сделай меню").taskId)
        // Refine targets the active task first.
        let active = try #require(h.orchestrator.activeTask(for: blue.id))
        #expect(h.orchestrator.refine(projectId: blue.id, text: "меню слева") == .refined(active.id, revision: 2))
        #expect(h.task(queued)?.revision == 1)
        #expect(h.orchestrator.tasks.count == 2)
    }

    @Test func refineWithoutTaskSubmitsNewOne() throws {
        let h = try makeHarness()
        let outcome = h.orchestrator.refine(projectId: blue.id, text: "сделай меню")
        guard case .started = outcome else {
            Issue.record("expected started, got \(outcome)")
            return
        }
    }

    @Test func duplicateUtteranceIdIgnored() throws {
        let h = try makeHarness()
        let first = h.orchestrator.submit(projectId: blue.id, instruction: "сделай меню", utteranceId: "u1")
        #expect(first.taskId != nil)
        #expect(h.orchestrator.submit(projectId: blue.id, instruction: "добавь футер", utteranceId: "u1") == .duplicate)
        #expect(h.orchestrator.refine(projectId: blue.id, text: "слева", utteranceId: "u1") == .duplicate)
        #expect(h.orchestrator.tasks.count == 1)
        #expect(h.task(try #require(first.taskId))?.revision == 1)
    }

    @Test func sameInstructionWithinWindowIsDuplicate() throws {
        let h = try makeHarness()
        _ = h.orchestrator.submit(projectId: blue.id, instruction: "Сделай меню")
        #expect(h.orchestrator.submit(projectId: blue.id, instruction: "сделай меню!") == .duplicate)
        #expect(h.orchestrator.tasks.count == 1)
        // Another project is not affected.
        #expect(h.orchestrator.submit(projectId: red.id, instruction: "сделай меню").taskId != nil)
    }

    @Test func sameInstructionAfterWindowIsAccepted() throws {
        var clock = fixedDate()
        let store = try DatabaseStore.inMemory()
        let orchestrator = TaskOrchestrator(store: store,
                                            registry: AgentRegistry([MockAgentAdapter(step: .milliseconds(10))]),
                                            now: { clock })
        let project = blue
        orchestrator.projectLookup = { $0 == project.id ? project : nil }
        _ = orchestrator.submit(projectId: blue.id, instruction: "сделай меню")
        clock = clock.addingTimeInterval(6)
        #expect(orchestrator.submit(projectId: blue.id, instruction: "сделай меню").taskId != nil)
    }

    @Test func approvalApproveCompletes() async throws {
        let h = try makeHarness()
        let id = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "удали старые файлы").taskId)
        #expect(await waitUntil { h.status(id) == .needsApproval })
        #expect(h.orchestrator.pendingApprovals[id] != nil)
        #expect(h.events(for: blue.id) == [.taskStarted, .approvalRequested])

        h.orchestrator.respondToApproval(taskId: id, decision: .approve)
        #expect(h.status(id) == .running)
        #expect(await waitUntil { h.status(id) == .completed })
        #expect(h.orchestrator.pendingApprovals[id] == nil)
        #expect(h.events(for: blue.id) == [.taskStarted, .approvalRequested, .approvalResolved, .taskCompleted])
    }

    @Test func approvalDenyFails() async throws {
        let h = try makeHarness()
        let id = try #require(h.orchestrator.submit(projectId: blue.id, instruction: "delete old files").taskId)
        #expect(await waitUntil { h.status(id) == .needsApproval })
        h.orchestrator.respondToApproval(taskId: id, decision: .deny)
        #expect(await waitUntil { h.status(id) == .failed })
        #expect(h.task(id)?.error?.isEmpty == false)
        #expect(h.events(for: blue.id) == [.taskStarted, .approvalRequested, .approvalResolved, .taskFailed])
        #expect(h.orchestrator.artifacts[id, default: []].isEmpty)
    }

    @Test func unimplementedAgentIsRejected() throws {
        let codex = Project(name: "Codex", color: .orange, agentKind: .codex)
        let none = Project(name: "Пусто", color: .pink, agentKind: .none)
        let h = try OrchestratorHarness(projects: [codex, none])
        guard case .rejected = h.orchestrator.submit(projectId: codex.id, instruction: "сделай меню") else {
            Issue.record("codex must be rejected")
            return
        }
        guard case .rejected = h.orchestrator.submit(projectId: none.id, instruction: "сделай меню") else {
            Issue.record("agentless project must be rejected")
            return
        }
        guard case .rejected = h.orchestrator.submit(projectId: UUID(), instruction: "сделай меню") else {
            Issue.record("unknown project must be rejected")
            return
        }
        guard case .rejected = h.orchestrator.submit(projectId: codex.id, instruction: "   ") else {
            Issue.record("empty instruction must be rejected")
            return
        }
        #expect(h.orchestrator.tasks.isEmpty)
        #expect(try h.store.loadTasks().isEmpty)
    }

    @Test func restoreFailsInterruptedAndStartsQueued() async throws {
        let store = try DatabaseStore.inMemory()
        let running = AgentTask(projectId: blue.id, agentTurnId: "old", instruction: "старое",
                                status: .running, createdAt: fixedDate(1), startedAt: fixedDate(2))
        let approval = AgentTask(projectId: red.id, instruction: "удали", status: .needsApproval, createdAt: fixedDate(1))
        let queued = AgentTask(projectId: blue.id, instruction: "новое", status: .queued, createdAt: fixedDate(3))
        let done = AgentTask(projectId: red.id, instruction: "готово", status: .completed, createdAt: fixedDate(0))
        for t in [running, approval, queued, done] { try store.upsert(t) }

        let h = try makeHarness(store: store)
        h.orchestrator.restore()

        #expect(h.status(running.id) == .failed)
        #expect(h.task(running.id)?.error?.hasPrefix("Interrupted") == true)
        #expect(h.task(running.id)?.finishedAt != nil)
        #expect(h.status(approval.id) == .failed)
        #expect(h.status(done.id) == .completed)
        #expect(h.status(queued.id) == .running)
        #expect(try store.loadTasks().first { $0.id == running.id }?.status == .failed)

        #expect(await waitUntil { h.status(queued.id) == .completed })
        #expect(h.events(for: blue.id) == [.taskStarted, .taskCompleted])
        #expect(h.events(for: red.id).isEmpty)
    }
}
