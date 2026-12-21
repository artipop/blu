import Foundation
import Testing
@testable import blu

/// ACPAgentAdapter against a fake ACP agent (python3 over stdio, see FakeACPAgent).
@Suite("ACPAgentAdapter", .serialized)
struct ACPAgentAdapterTests {
    private func request(_ text: String, cwd: URL?, sessionId: String? = nil) -> AgentTurnRequest {
        AgentTurnRequest(taskId: UUID(), projectId: UUID(), sessionId: sessionId, workingDirectory: cwd, instruction: text)
    }

    private func makeAdapter() throws -> (ACPAgentAdapter, URL) {
        let (definition, dir) = try FakeACPAgent.definition()
        return (ACPAgentAdapter(.codex, definition: definition, latestVersion: { .v1 }), dir)
    }

    @Test func completesWithSummaryProgressAndArtifact() async throws {
        let (adapter, dir) = try makeAdapter()
        defer { Task { await adapter.shutdown() } }
        #expect(adapter.capabilities == AgentCapabilities(supportsSteering: false, supportsApprovals: true, isMock: false))

        let events = EventCollector.start(adapter.run(request("tell me", cwd: dir)))
        #expect(await events.waitFinished())
        let all = await events.events
        guard case .sessionReady = all.first, case .turnStarted = all.dropFirst().first else {
            Issue.record("expected sessionReady, turnStarted first: \(all)")
            return
        }
        let progress = await events.progress
        #expect(progress.contains("Plan: ✓ Read the README; → Answer"))
        #expect(progress.contains("▸ Read README.md (running)"))
        #expect(progress.contains("▸ Read README.md (done)"))
        #expect(progress.contains("Hello. This is the fake agent's answer."))
        #expect(progress.contains("Result: all done"))
        guard case .completed(let summary, let artifacts) = await events.last else {
            Issue.record("expected completed, got \(String(describing: await events.last))")
            return
        }
        #expect(summary == "Hello. This is the fake agent's answer.\nResult: all done")
        #expect(artifacts.first?.type == .text)
        #expect(artifacts.first?.metadata["title"] == "Agent's answer")
        #expect(artifacts.first?.metadata["body"] == summary)
    }

    @Test func missingWorkingDirectoryFails() async throws {
        let (adapter, _) = try makeAdapter()
        let events = EventCollector.start(adapter.run(request("tell me", cwd: nil)))
        #expect(await events.waitFinished())
        guard case .failed(let message) = await events.last else { Issue.record("expected failed"); return }
        #expect(message == "The project has no folder")
        #expect(await events.events.count == 1)
    }

    @Test func approveSelectsAllowOnceAndReportsEditedFile() async throws {
        let (adapter, dir) = try makeAdapter()
        defer { Task { await adapter.shutdown() } }
        let events = EventCollector.start(adapter.run(request("permission", cwd: dir)))
        #expect(await events.waitFor { $0.approval != nil })
        let approval = try #require(await events.approval)
        #expect(approval.summary.contains("Edit a.txt"))
        let turnId = try #require(await events.turnId)
        // Nothing is answered until the user decides.
        await pause(.milliseconds(300))
        #expect(await events.finished == false)

        await adapter.respond(turnId: turnId, approvalId: "wrong-id", decision: .approve)
        await pause(.milliseconds(100))
        #expect(await events.finished == false)

        await adapter.respond(turnId: turnId, approvalId: approval.id, decision: .approve)
        #expect(await events.waitFinished())
        guard case .completed(let summary, let artifacts) = await events.last else { Issue.record("expected completed"); return }
        #expect(summary == "File changed: chosen=once")
        let diff = try #require(artifacts.first { $0.type == .diff })
        #expect(diff.metadata["path"] == dir.appendingPathComponent("a.txt").path)
    }

    @Test func denySelectsRejectOnce() async throws {
        let (adapter, dir) = try makeAdapter()
        defer { Task { await adapter.shutdown() } }
        let events = EventCollector.start(adapter.run(request("permission", cwd: dir)))
        #expect(await events.waitFor { $0.approval != nil })
        let approval = try #require(await events.approval)
        await adapter.respond(turnId: try #require(await events.turnId), approvalId: approval.id, decision: .deny)
        #expect(await events.waitFinished())
        guard case .completed(let summary, let artifacts) = await events.last else { Issue.record("expected completed"); return }
        #expect(summary == "Change rejected: chosen=no")
        #expect(artifacts.allSatisfy { $0.type == .text }, "a rejected edit is not an artifact")
    }

    @Test func interruptWhileWaitingForApprovalCancels() async throws {
        let (adapter, dir) = try makeAdapter()
        defer { Task { await adapter.shutdown() } }
        let events = EventCollector.start(adapter.run(request("permission", cwd: dir)))
        #expect(await events.waitFor { $0.approval != nil })
        await adapter.interrupt(turnId: try #require(await events.turnId))
        #expect(await events.waitFinished())
        guard case .cancelled = await events.last else { Issue.record("expected cancelled"); return }
    }

    @Test func interruptSendsCancelAndEndsWithCancelled() async throws {
        let (adapter, dir) = try makeAdapter()
        defer { Task { await adapter.shutdown() } }
        let events = EventCollector.start(adapter.run(request("wait", cwd: dir)))
        #expect(await events.waitFor { $0.progress.contains("Starting a long job.") })
        let turnId = try #require(await events.turnId)
        let sessionId = try #require(await events.sessionId)
        await adapter.interrupt(turnId: turnId)
        #expect(await events.waitFinished())
        guard case .cancelled = await events.last else { Issue.record("expected cancelled"); return }

        // The agent got session/cancel: the next turn on the same session runs normally.
        let next = EventCollector.start(adapter.run(request("cwd", cwd: dir, sessionId: sessionId)))
        #expect(await next.waitFinished())
        #expect(await next.sessionId == sessionId)
        guard case .completed(let summary, _) = await next.last else { Issue.record("expected completed"); return }
        #expect(summary == "cwd=\(dir.path)")
    }

    @Test func twoConcurrentSessionsStayIndependent() async throws {
        let (adapter, _) = try makeAdapter()
        defer { Task { await adapter.shutdown() } }
        let a = try makeTempDirectory("project-a")
        let b = try makeTempDirectory("project-b")
        let longA = EventCollector.start(adapter.run(request("wait", cwd: a)))
        #expect(await longA.waitFor { $0.turnId != nil })
        let quickB = EventCollector.start(adapter.run(request("cwd", cwd: b)))
        #expect(await quickB.waitFinished())
        guard case .completed(let summary, _) = await quickB.last else { Issue.record("expected completed"); return }
        #expect(summary == "cwd=\(b.path)")
        #expect(await longA.finished == false, "B finishing does not touch A")
        #expect(await longA.sessionId != quickB.sessionId)
        #expect(await quickB.progress.contains("Starting a long job.") == false)

        await adapter.interrupt(turnId: try #require(await longA.turnId))
        #expect(await longA.waitFinished())
        guard case .cancelled = await longA.last else { Issue.record("expected cancelled"); return }
    }

    /// The session opened beforehand is the one the turn uses, and only one turn gets it.
    @Test func preparedSessionIsUsedOnce() async throws {
        let (adapter, dir) = try makeAdapter()
        defer { Task { await adapter.shutdown() } }
        func opened() throws -> Set<String> {
            let data = try Data(contentsOf: dir.appendingPathComponent("sessions.json"))
            return Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
        }
        await adapter.prepare(request("", cwd: dir))
        await adapter.prepare(request("", cwd: dir))
        let prepared = try opened()
        #expect(prepared.count == 1)

        let first = EventCollector.start(adapter.run(request("cwd", cwd: dir)))
        #expect(await first.waitFinished())
        #expect(await first.sessionId == prepared.first)
        #expect(await first.words == "cwd=\(dir.path)")
        let second = EventCollector.start(adapter.run(request("cwd", cwd: dir)))
        #expect(await second.waitFinished())
        #expect(await second.sessionId != prepared.first)
    }

    @Test func sessionIsLoadedAfterRestartWithoutReplayingHistory() async throws {
        let (definition, dir) = try FakeACPAgent.definition()
        let first = ACPAgentAdapter(.codex, definition: definition)
        let events = EventCollector.start(first.run(request("cwd", cwd: dir)))
        #expect(await events.waitFinished())
        let sessionId = try #require(await events.sessionId)
        await first.shutdown()

        // A new process (app relaunch): session/load resumes it; replayed history is not shown as progress.
        let second = ACPAgentAdapter(.codex, definition: definition)
        defer { Task { await second.shutdown() } }
        let resumed = EventCollector.start(second.run(request("cwd", cwd: dir, sessionId: sessionId)))
        #expect(await resumed.waitFinished())
        #expect(await resumed.sessionId == sessionId)
        #expect(await resumed.progress.contains("REPLAYED HISTORY") == false)

        // Unknown session id → falls back to session/new.
        let fresh = EventCollector.start(second.run(request("cwd", cwd: dir, sessionId: "gone")))
        #expect(await fresh.waitFinished())
        let freshId = try #require(await fresh.sessionId)
        #expect(freshId != "gone")
        guard case .completed = await fresh.last else { Issue.record("expected completed"); return }
    }

    @Test func refusalAuthAndCrashFail() async throws {
        let (adapter, dir) = try makeAdapter()
        defer { Task { await adapter.shutdown() } }

        let refuse = EventCollector.start(adapter.run(request("refuse", cwd: dir)))
        #expect(await refuse.waitFinished())
        guard case .failed(let refusal) = await refuse.last else { Issue.record("expected failed"); return }
        #expect(refusal == "The agent refused the task")

        let auth = EventCollector.start(adapter.run(request("auth", cwd: dir)))
        #expect(await auth.waitFinished())
        guard case .failed(let login) = await auth.last else { Issue.record("expected failed"); return }
        #expect(login == "Sign-in needed: run `fake login` in Terminal")

        let crash = EventCollector.start(adapter.run(request("crash", cwd: dir)))
        #expect(await crash.waitFinished())
        guard case .failed(let crashed) = await crash.last else { Issue.record("expected failed"); return }
        #expect(crashed.contains("boom: fatal agent error"))

        // The process is restarted for the next turn.
        let again = EventCollector.start(adapter.run(request("cwd", cwd: dir)))
        #expect(await again.waitFinished())
        guard case .completed = await again.last else { Issue.record("expected completed after restart"); return }
    }

    @Test func missingBinaryFailsReadably() async throws {
        let dir = try makeTempDirectory("missing")
        let definition = ACPAgentDefinition(name: "Nope", command: "blu-no-such-agent-binary", usesLoginShell: false)
        let adapter = ACPAgentAdapter(.claude, definition: definition)
        let events = EventCollector.start(adapter.run(request("hi", cwd: dir)))
        #expect(await events.waitFinished())
        guard case .failed(let message) = await events.last else { Issue.record("expected failed"); return }
        #expect(message.contains("blu-no-such-agent-binary"))
    }

    @Test func shutdownLeavesNoProcesses() async throws {
        let (adapter, dir) = try makeAdapter()
        let events = EventCollector.start(adapter.run(request("wait", cwd: dir)))
        #expect(await events.waitFor { $0.turnId != nil })
        #expect(ACPProcessRegistry.shared.runningCount >= 1)
        ACPProcessRegistry.shared.terminateAll()
        #expect(await events.waitFinished())
        guard case .failed = await events.last else { Issue.record("expected failed after the agent was killed"); return }
        #expect(await waitUntil { ACPProcessRegistry.shared.runningCount == 0 })
    }
}

/// The orchestrator drives a real ACP adapter (fake agent). Same serialized suite: `terminateAll` above
/// must not hit processes of a test running in parallel.
extension ACPAgentAdapterTests {
    @MainActor @Test func orchestratorRunsTwoProjectsIndependently() async throws {
        let (definition, _) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.codex, definition: definition)
        defer { Task { await adapter.shutdown() } }
        let a = Project(name: "Alpha", color: .blue, rootURL: try makeTempDirectory("orc-a"), agentKind: .codex)
        let b = Project(name: "Beta", color: .red, rootURL: try makeTempDirectory("orc-b"), agentKind: .codex)
        let noFolder = Project(name: "Gamma", color: .green, agentKind: .codex)
        let h = try OrchestratorHarness(projects: [a, b, noFolder], adapters: [adapter])

        let ta = try #require(h.orchestrator.submit(projectId: a.id, instruction: "cwd").taskId)
        let tb = try #require(h.orchestrator.submit(projectId: b.id, instruction: "cwd").taskId)
        let tc = try #require(h.orchestrator.submit(projectId: noFolder.id, instruction: "cwd").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) {
            h.status(ta) == .completed && h.status(tb) == .completed && h.status(tc) == .failed
        })
        #expect(h.task(ta)?.resultSummary == "cwd=\(a.rootURL!.path)")
        #expect(h.task(tb)?.resultSummary == "cwd=\(b.rootURL!.path)")
        #expect(h.task(tc)?.error == "The project has no folder")
        #expect(h.task(ta)?.agentSessionId != h.task(tb)?.agentSessionId)

        // Session is reused for the next task of the same project.
        let ta2 = try #require(h.orchestrator.submit(projectId: a.id, instruction: "cwd again").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(ta2) == .completed })
        #expect(h.task(ta2)?.agentSessionId == h.task(ta)?.agentSessionId)
    }

    @MainActor @Test func orchestratorApprovalAndCancel() async throws {
        let (definition, dir) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.claude, definition: definition)
        defer { Task { await adapter.shutdown() } }
        let p = Project(name: "Alpha", color: .blue, rootURL: dir, agentKind: .claude)
        let h = try OrchestratorHarness(projects: [p], adapters: [adapter])

        let t1 = try #require(h.orchestrator.submit(projectId: p.id, instruction: "permission").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(t1) == .needsApproval })
        h.orchestrator.respondToApproval(taskId: t1, decision: .approve)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(t1) == .completed })
        #expect(h.orchestrator.artifacts[t1]?.contains { $0.type == .diff } == true)

        let t2 = try #require(h.orchestrator.submit(projectId: p.id, instruction: "wait").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.task(t2)?.agentTurnId != nil })
        h.orchestrator.cancel(projectId: p.id)
        #expect(h.status(t2) == .cancelled)
        // The refinement queue is used (no steering over ACP).
        let t3 = try #require(h.orchestrator.submit(projectId: p.id, instruction: "cwd").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(t3) == .completed })
    }
}
