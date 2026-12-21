import Foundation
import Synchronization
import Testing
@testable import blu

/// ACP v2 through the real adapter and a fake v2 agent (D49). In the suite of the other process tests: it is serialized.
extension ACPAgentAdapterTests {
    private func v2Adapter(_ kind: AgentKind = .codex, arguments: [String] = [],
                           latest: ACP.ProtocolVersion = .v2) throws -> (ACPAgentAdapter, URL) {
        let (definition, dir) = try FakeACPv2Agent.definition(extraArguments: arguments)
        return (ACPAgentAdapter(kind, definition: definition, latestVersion: { latest }), dir)
    }

    private func run(_ adapter: ACPAgentAdapter, _ text: String, cwd: URL, sessionId: String? = nil,
                     directories: [URL] = [], mcp: [MCPServerDefinition] = []) -> EventCollector {
        EventCollector.start(adapter.run(AgentTurnRequest(
            taskId: UUID(), projectId: UUID(), sessionId: sessionId, workingDirectory: cwd,
            additionalDirectories: directories, mcpServers: mcp, instruction: text)))
    }

    /// The summary of a turn that has to complete.
    private func summary(_ events: EventCollector, _ location: SourceLocation = #_sourceLocation) async -> String? {
        #expect(await events.waitFinished(), sourceLocation: location)
        guard case .completed(let summary, _) = await events.last else {
            Issue.record("expected completed, got \(String(describing: await events.last))", sourceLocation: location)
            return nil
        }
        return summary
    }

    private func failure(_ events: EventCollector, _ location: SourceLocation = #_sourceLocation) async -> String? {
        #expect(await events.waitFinished(), sourceLocation: location)
        guard case .failed(let message) = await events.last else {
            Issue.record("expected failed, got \(String(describing: await events.last))", sourceLocation: location)
            return nil
        }
        return message
    }

    private func isCancelled(_ events: EventCollector) async -> Bool {
        guard await events.waitFinished(), case .cancelled = await events.last else { return false }
        return true
    }

    // MARK: Refinements in mid-turn

    /// Starts a long job, sends `words` into it and returns the job's events.
    private func join(_ words: String, _ adapter: ACPAgentAdapter, _ dir: URL) async throws -> (EventCollector, Error?) {
        #expect(adapter.capabilities.supportsSteering)
        let events = run(adapter, "a long job", cwd: dir)
        #expect(await events.waitFor { $0.progress.contains("Working.") })
        let turnId = try #require(await events.turnId)
        do {
            try await adapter.steer(turnId: turnId, revision: 2, instruction: words)
            return (events, nil)
        } catch {
            return (events, error)
        }
    }

    @Test func messageJoinsTheRunningTurn() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let (events, error) = try await join("also this", adapter, dir)
        #expect(error == nil)
        #expect(await summary(events)?.contains("Took in: also this") == true)
        // The session is free again.
        #expect(await summary(run(adapter, "tell me", cwd: dir))?.contains("Result: all done") == true)
    }

    @Test func messageHeldUntilTheEndKeepsTheTurnGoing() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let (events, error) = try await join("afterwards that", adapter, dir)
        #expect(error == nil)
        #expect(await summary(events)?.contains("Second part: afterwards that") == true)
    }

    @Test func refusedMessageLeavesTheTurnItsEnd() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let (events, error) = try await join("never joins", adapter, dir)
        #expect(error != nil)
        #expect(await summary(events)?.contains("Took in: nothing") == true)
    }

    @Test func v1TurnTakesNoMessages() async throws {
        let (definition, dir) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.codex, definition: definition, latestVersion: { .v1 })
        defer { Task { await adapter.shutdown() } }
        #expect(!adapter.capabilities.supportsSteering)
        #expect(await run(adapter, "tell me", cwd: dir).waitFinished())
        await #expect(throws: AgentError.self) { try await adapter.steer(turnId: "x", revision: 2, instruction: "more") }
    }

    @Test func quickAnswerLowersTheThoughtLevelForOneTurn() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        var request = AgentTurnRequest(taskId: UUID(), projectId: UUID(), workingDirectory: dir, instruction: "setup")
        request.prefersQuickAnswer = true
        let quick = EventCollector.start(adapter.run(request))
        #expect(await summary(quick)?.contains("\"effort\": \"low\"") == true)
        let sessionId = try #require(await quick.sessionId)
        #expect(await summary(run(adapter, "setup", cwd: dir, sessionId: sessionId))?.contains("\"effort\": \"high\"") == true)
    }

    @Test func joinedMessagesAndTheEndOfWork() {
        let done = ACPv2.TurnEnd(stopReason: "end_turn")
        func working() -> ACPv2Session {
            var session = ACPv2Session()
            _ = session.accepted(session.promptSent(), messageId: "u1")
            _ = session.receive(.userMessage(id: "u1"))
            _ = session.receive(.state(.busy("running")))
            return session
        }
        // Inserted into the work, but the answer comes after its end.
        var late = working()
        let a = late.joinSent()!
        _ = late.receive(.userMessage(id: "u2"))
        #expect(late.receive(.state(.idle(done))) == nil)
        #expect(late.joined(a, messageId: "u2") == done)
        // Inserted after the end: the turn goes on to the next one.
        var after = working()
        let b = after.joinSent()!
        #expect(after.receive(.state(.idle(done))) == nil)
        #expect(after.joined(b, messageId: "u2") == nil)
        _ = after.receive(.state(.busy("running")))
        #expect(after.receive(.state(.idle(done))) == done)
        // A cancel ends the turn whatever is still held.
        var cancelled = working()
        let c = cancelled.joinSent()!
        #expect(cancelled.cancelSent() == nil)
        #expect(cancelled.receive(.state(.idle(.init(stopReason: "cancelled")))) == .init(stopReason: "cancelled"))
        #expect(cancelled.joinRejected(c) == nil)
        #expect(cancelled.joinSent() == nil, "no work to join")
    }

    // MARK: Version

    @Test func v2AgentAnswersInV2() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let events = run(adapter, "tell me", cwd: dir)
        #expect(await summary(events) == "Hello. This is the v2 agent.\nResult: all done")
        // The whole message that follows its own chunks is not told twice.
        #expect(await events.progress == ["Plan: ✓ Read the README; → Answer", "▸ Read README.md (running)",
                                          "▸ Read README.md (done)", "Hello. This is the v2 agent.", "Result: all done"])
    }

    @Test func v1AgentAskedForV2AnswersInV1() async throws {
        let (definition, dir) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.codex, definition: definition, latestVersion: { .v2 })
        defer { Task { await adapter.shutdown() } }
        let events = run(adapter, "tell me", cwd: dir)
        #expect(await summary(events) == "Hello. This is the fake agent's answer.\nResult: all done")
    }

    @Test func v2IsNotAskedForWhenTheSettingIsOff() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ACPSettings.latestVersion(defaults) == .v1)
        defaults.set(true, forKey: ACPSettings.v2Key)
        #expect(ACPSettings.latestVersion(defaults) == .v2)

        // An agent without v1 refuses: it was asked for v1.
        let (adapter, dir) = try v2Adapter(latest: .v1)
        defer { Task { await adapter.shutdown() } }
        #expect(await failure(run(adapter, "tell me", cwd: dir))?.contains("Unsupported protocol version") == true)
    }

    @Test func changedSettingAppliesToTheNextTurn() async throws {
        let (definition, dir) = try FakeACPv2Agent.definition()
        let latest = Mutex(ACP.ProtocolVersion.v2)
        let adapter = ACPAgentAdapter(.codex, definition: definition, latestVersion: { latest.withLock { $0 } })
        defer { Task { await adapter.shutdown() } }
        let first = run(adapter, "wait", cwd: dir)
        #expect(await first.waitFor { $0.progress.contains("Starting a long job.") })
        latest.withLock { $0 = .v1 }
        // Another turn is running: the process stays.
        #expect(await summary(run(adapter, "tell me", cwd: dir)) != nil)
        await adapter.interrupt(turnId: try #require(await first.turnId))
        await pause(.milliseconds(300))
        #expect(await failure(run(adapter, "tell me", cwd: dir))?.contains("Unsupported protocol version") == true)
    }

    // MARK: Prompt lifecycle

    @Test func v2EndBeforeTheAnswerToThePrompt() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        #expect(await summary(run(adapter, "early", cwd: dir)) == "Done before you knew it")
    }

    @Test func v2EndOfOtherWorkIsNotTheEndOfThePrompt() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        #expect(await summary(run(adapter, "other work", cwd: dir)) == "The asked work")
    }

    @Test func v2StopReasons() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        #expect(await failure(run(adapter, "refuse", cwd: dir)) == "The agent refused the task")
        let failed = run(adapter, "fail", cwd: dir)
        #expect(await failure(failed) == "The model is overloaded (-32050)")
        #expect(await failed.progress.contains("Trying"))
        #expect(await failure(run(adapter, "auth", cwd: dir)) == "Sign-in needed: run `fake login` in Terminal")
        #expect(await failure(run(adapter, "noreason", cwd: dir)) == "The agent stopped without saying whether the task is done")
    }

    @Test func v2Cancel() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let long = run(adapter, "wait", cwd: dir)
        #expect(await long.waitFor { $0.progress.contains("Starting a long job.") })
        let session = try #require(await long.sessionId)
        await adapter.interrupt(turnId: try #require(await long.turnId))
        #expect(await isCancelled(long))

        // Cancelled before the message was inserted, and after it but before any work: no `idle` will come.
        for words in ["held", "quiet"] {
            let events = run(adapter, words, cwd: dir, sessionId: session)
            #expect(await events.waitFor { $0.turnId != nil })
            await pause(.milliseconds(200))
            await adapter.interrupt(turnId: try #require(await events.turnId))
            #expect(await isCancelled(events))
        }

        let started = ContinuousClock.now
        let next = run(adapter, "setup", cwd: dir, sessionId: session)
        #expect(await summary(next)?.contains(#""method": "session/new""#) == true, "still the same open session")
        #expect(ContinuousClock.now - started < .seconds(5), "nothing is left to wait for")
    }

    @Test func v2CrashFailsTheTurn() async throws {
        let (adapter, dir) = try v2Adapter()
        let events = run(adapter, "wait", cwd: dir)
        #expect(await events.waitFor { $0.progress.contains("Starting a long job.") })
        ACPProcessRegistry.shared.terminateAll()
        #expect(await failure(events)?.contains("exited") == true)
    }

    @Test func v2LateUpdatesOfAnEarlierTurnStayOut() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let first = run(adapter, "tell me", cwd: dir)
        #expect(await summary(first) != nil)
        let second = run(adapter, "late", cwd: dir, sessionId: await first.sessionId)
        #expect(await summary(second) == "New answer")
        #expect(await second.progress == ["New answer"])
    }

    @Test func v2StrangeThingsAreTolerated() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let events = run(adapter, "strange", cwd: dir)
        #expect(await failure(events) == "The agent stopped: _bored")
        // A batch, a request with a null id, an unknown method, malformed parameters.
        #expect(await events.progress == ["▸ Conjure (_levitating)", "errors: -32600 -32600 -32601 -32602"])
    }

    // MARK: Permissions

    @Test func v2Permission() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let path = dir.appendingPathComponent("a.txt").path
        for (decision, outcome) in [(ApprovalDecision.approve, "once"), (.approveAlways, "always"), (.deny, "no")] {
            let events = run(adapter, "permission", cwd: dir)
            #expect(await events.waitFor { $0.approval != nil })
            let approval = try #require(await events.approval)
            // The request names the call by its id; the rest is what the agent told before.
            #expect(approval.summary == "Allow: Edit a.txt\nFiles: \(path)\nAgent's options: Always allow / Ask my lawyer / Allow / Reject")
            #expect(approval.subject == ApprovalSubject(tool: "Edit", kind: "edit", title: "Edit a.txt", paths: [path]))
            #expect(approval.canAlwaysAllow)
            await adapter.respond(turnId: try #require(await events.turnId), approvalId: approval.id, decision: decision)
            #expect(await summary(events) == "chosen=" + outcome)
            guard case .completed(_, let artifacts) = await events.last else { return }
            #expect(artifacts.filter { $0.type == .diff }.map { $0.metadata["path"] } == (decision == .deny ? [] : [path]))
            #expect(await events.progress.contains("▸ Edit a.txt (cancelled)") == (decision == .deny))
        }
    }

    @Test func v2PermissionSubjects() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let command = run(adapter, "command", cwd: dir)
        #expect(await command.waitFor { $0.approval != nil })
        let approval = try #require(await command.approval)
        #expect(approval.summary.hasPrefix("Allow: cargo test\nFolder: \(dir.path)\nTo be sure\n"))
        #expect(approval.subject?.similarKey == "execute:cargo")
        await adapter.respond(turnId: try #require(await command.turnId), approvalId: approval.id, decision: .approve)
        #expect(await summary(command) == "chosen=once")

        // The agent's prose alone is nothing a project rule may match.
        let vague = run(adapter, "nosubject", cwd: dir)
        #expect(await vague.waitFor { $0.approval != nil })
        let unclear = try #require(await vague.approval)
        #expect(unclear.subject == nil)
        #expect(unclear.summary.hasPrefix("Allow: cargo test\n"))
        await adapter.respond(turnId: try #require(await vague.turnId), approvalId: unclear.id, decision: .deny)
        #expect(await summary(vague) == "chosen=no")
    }

    @Test func v2CancelWhileWaitingForApproval() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let events = run(adapter, "permission", cwd: dir)
        #expect(await events.waitFor { $0.approval != nil })
        await adapter.interrupt(turnId: try #require(await events.turnId))
        #expect(await isCancelled(events))
        let next = run(adapter, "tell me", cwd: dir, sessionId: await events.sessionId)
        #expect(await summary(next) == "Hello. This is the v2 agent.\nResult: all done")
    }

    @MainActor @Test func v2WithdrawnPermission() async throws {
        let (adapter, dir) = try v2Adapter(.claude)
        defer { Task { await adapter.shutdown() } }
        let p = Project(name: "Alpha", color: .blue, rootURL: dir, agentKind: .claude)
        let h = try OrchestratorHarness(projects: [p], adapters: [adapter])
        let id = try #require(h.orchestrator.submit(projectId: p.id, instruction: "withdraw").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(id) == .needsApproval })
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(id) == .completed })
        #expect(h.orchestrator.pendingApprovals.isEmpty)
        #expect(h.task(id)?.resultSummary == "Went on: cancelled")
        #expect(h.events(for: p.id) == [.taskStarted, .approvalRequested, .approvalResolved, .taskCompleted])
    }

    // MARK: Sessions

    @Test func v2SessionSetup() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let linked = try makeTempDirectory("linked")
        let tools = try makeTempDirectory("tools")
        let tool = tools.appendingPathComponent("my-mcp")
        try "#!/bin/sh\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let servers = [MCPServerDefinition(id: "local", command: "my-mcp", arguments: ["-y"], environment: ["PATH": tools.path]),
                       MCPServerDefinition(id: "lost", command: "blu-no-such-mcp"),
                       MCPServerDefinition(id: "remote", url: URL(string: "https://example.com/mcp"))]
        let events = run(adapter, "setup", cwd: dir, directories: [linked], mcp: servers)
        let sent = try JSONDecoder().decode(ACPJSON.self, from: Data(try #require(await summary(events)).utf8))
        #expect(sent["additionalDirectories"] == [.string(linked.path)])
        #expect(sent["mcpServers"] == [["type": "stdio", "name": "local", "command": .string(tool.path), "args": ["-y"],
                                        "env": [["name": "PATH", "value": .string(tools.path)]]]])
        let progress = await events.progress
        #expect(progress.contains("MCP “lost”: `blu-no-such-mcp` not found"))
        #expect(progress.contains("MCP “remote”: the agent doesn't support remote MCP servers"))
    }

    @Test(arguments: [[], ["--replays"]]) func v2Resume(arguments: [String]) async throws {
        let (definition, dir) = try FakeACPv2Agent.definition(extraArguments: arguments)
        let first = ACPAgentAdapter(.codex, definition: definition, latestVersion: { .v2 })
        let events = run(first, "tell me", cwd: dir)
        #expect(await summary(events) != nil)
        let session = try #require(await events.sessionId)
        await first.shutdown()

        let second = ACPAgentAdapter(.codex, definition: definition, latestVersion: { .v2 })
        defer { Task { await second.shutdown() } }
        let resumed = run(second, "setup", cwd: dir, sessionId: session)
        let sent = try JSONDecoder().decode(ACPJSON.self, from: Data(try #require(await summary(resumed)).utf8))
        #expect(await resumed.sessionId == session)
        #expect(sent["method"] == "session/resume")
        #expect(sent["replayFrom"] == nil)
        #expect(await resumed.progress.count == 1, "nothing of a replay gets into the turn")

        // Refused as not active: the next turn resumes the session again.
        #expect(await failure(run(second, "inactive", cwd: dir, sessionId: session))?.contains("Resource not found") == true)
        let again = run(second, "setup", cwd: dir, sessionId: session)
        #expect(await summary(again)?.contains("session/resume") == true)

        // Unknown session id: a new one.
        let fresh = run(second, "tell me", cwd: dir, sessionId: "gone")
        #expect(await summary(fresh) != nil)
        #expect(await fresh.sessionId != "gone")
    }

    @Test func v2Subagents() async throws {
        let (adapter, dir) = try v2Adapter()
        defer { Task { await adapter.shutdown() } }
        let events = run(adapter, "subagent", cwd: dir)
        #expect(await events.waitFor { $0.approval != nil })
        let approval = try #require(await events.approval)
        #expect(approval.summary.hasPrefix("Allow: rm -rf build\nAsked by a subagent: Digger\n"))
        #expect(approval.subject?.similarKey == "execute:rm")
        await adapter.respond(turnId: try #require(await events.turnId), approvalId: approval.id, decision: .deny)
        // The child's `idle` ends nothing, and its words are not the answer; the file it changed is a result.
        #expect(await summary(events) == "The scout is out.\n\nThe scout is back: no")
        #expect(await events.progress == ["The scout is out.", "The scout is back: no"])
        guard case .completed(_, let artifacts) = await events.last else { return }
        #expect(artifacts.compactMap { $0.metadata["path"] } == [dir.appendingPathComponent("b.txt").path])
    }
}

/// The parts of ACP v2 that need no process.
@Suite("ACP v2")
struct ACPv2UnitTests {
    private func update(_ json: ACPJSON) throws -> ACPv2.SessionUpdate { try ACPv2.SessionUpdate(json: json) }

    @Test func messagesArePatchedById() throws {
        var t = ACPTurnTranscript()
        func apply(_ json: ACPJSON) throws -> [String] { t.apply(try update(json)) }
        _ = try apply(["sessionUpdate": "agent_message_chunk", "messageId": "a", "content": ["type": "text", "text": "Frist\n"]])
        _ = try apply(["sessionUpdate": "agent_message_chunk", "messageId": "b", "content": ["type": "text", "text": "Second"]])
        #expect(t.fullText == "Frist\nSecond")
        // A correction replaces the text in place, an omitted `content` changes nothing, `null` clears.
        #expect(try apply(["sessionUpdate": "agent_message", "messageId": "a", "content": [["type": "text", "text": "First"]]]) == ["Second"])
        #expect(try apply(["sessionUpdate": "agent_message", "messageId": "a"]).isEmpty)
        #expect(t.fullText == "First\n\nSecond")
        _ = try apply(["sessionUpdate": "agent_message", "messageId": "b", "content": nil])
        #expect(t.summary == "First")
        _ = try apply(["sessionUpdate": "agent_message_chunk", "messageId": "b", "content": ["type": "text", "text": "Again"]])
        #expect(t.summary == "First\n\nAgain")
    }

    @Test func toolCallsArePatched() throws {
        var t = ACPTurnTranscript()
        _ = t.apply(try update(["sessionUpdate": "tool_call_update", "toolCallId": "1", "title": "Edit", "kind": "edit",
                                "locations": [["path": "/p/a"]]]))
        #expect(t.toolCall("1")?.status == "pending")
        _ = t.apply(try update(["sessionUpdate": "tool_call_content_chunk", "toolCallId": "1", "content": [
            "type": "diff", "changes": [["operation": "delete", "path": "/p/b"], ["operation": "_fold", "path": "/p/c"]], "patch": nil]]))
        #expect(t.editedFiles == [.init(path: "/p/b", hasDiff: true), .init(path: "/p/c", hasDiff: true), .init(path: "/p/a", hasDiff: false)])
        _ = t.apply(try update(["sessionUpdate": "tool_call_update", "toolCallId": "1", "title": nil, "locations": nil, "content": []]))
        #expect(t.toolCall("1")?.title == nil && t.toolCall("1")?.kind == "edit")
        #expect(t.editedFiles.isEmpty)
        #expect(throws: (any Error).self) { try update(["sessionUpdate": "tool_call_update", "toolCallId": "1", "title": 5]) }
    }

    /// A message sent while cancelled work is still stopping: its `idle` is not the new prompt's.
    @Test func endOfCancelledWorkIsNotTheNextPromptsEnd() {
        var session = ACPv2Session()
        let first = session.promptSent()
        #expect(session.accepted(first, messageId: "u1") == nil)
        #expect(session.receive(.state(.busy("running"))) == nil)
        #expect(session.cancelSent() == nil)
        let second = session.promptSent()
        #expect(session.accepted(second, messageId: "u2") == nil)
        #expect(session.receive(.userMessage(id: "u2")) == nil)
        #expect(session.receive(.state(.idle(.init(stopReason: "cancelled")))) == nil)
        #expect(session.receive(.state(.busy("running"))) == nil)
        #expect(session.receive(.state(.idle(.init(stopReason: "end_turn")))) == .init(stopReason: "end_turn"))
        #expect(session.accepted(first, messageId: "u1") == .init(stopReason: "cancelled"), "the first prompt is stale")
    }

    /// `unknown` and states of later versions are not the end.
    @Test func onlyIdleEndsThePrompt() throws {
        var session = ACPv2Session()
        let prompt = session.promptSent()
        _ = session.accepted(prompt, messageId: "u1")
        for state in ["running", "requires_action", "unknown", "_napping"] {
            #expect(session.receive(try update(["sessionUpdate": "state_update", "state": .string(state)])) == nil)
            #expect(session.isActive)
        }
        #expect(session.receive(try update(["sessionUpdate": "state_update", "state": "idle", "stopReason": nil])) == .init(stopReason: nil))
        #expect(session.receive(.state(.idle(.init(stopReason: "end_turn")))) == nil, "a repeated snapshot")
    }

    @Test func capabilitiesAreObjects() {
        let response = ACPv2.InitializeResponse(json: ["capabilities": ["session": [
            "additionalDirectories": nil, "mcp": ["stdio": [:], "http": true]]]])
        #expect(!response.additionalDirectories && response.stdioMCP && !response.httpMCP)
        #expect(!ACPv2.InitializeResponse(json: [:]).stdioMCP)
    }

    @Test func commandsBecomeAbsolute() {
        let cwd = URL(fileURLWithPath: "/work/project")
        #expect(ACPv2.absolutePath(of: "/opt/x", cwd: cwd, path: "") == "/opt/x")
        #expect(ACPv2.absolutePath(of: "bin/x", cwd: cwd, path: "/bin") == "/work/project/bin/x")
        #expect(ACPv2.absolutePath(of: "sh", cwd: cwd, path: "relative:/nowhere:/bin") == "/bin/sh")
        #expect(ACPv2.absolutePath(of: "blu-no-such-command", cwd: cwd, path: "/bin") == nil)
        #expect(ACPv2.absolutePath(of: "", cwd: cwd, path: "/bin") == nil)
    }
}
