import Foundation
import Testing
@testable import blu

/// "Always allow requests like this" (D36).
struct ApprovalRulesTests {
    @Test func similarKeysGroupRequests() {
        let mcp = ApprovalSubject(tool: "mcp__kaiten__kaiten_list_spaces", kind: "other", title: "mcp__kaiten__kaiten_list_spaces")
        #expect(mcp.mcpServer == "kaiten")
        #expect(mcp.similarKey == "mcp:mcp__kaiten__kaiten_list_spaces")
        #expect(ApprovalSubject.describe(similarKey: mcp.similarKey) == "kaiten kaiten_list_spaces")
        #expect(ApprovalSubject(kind: "other", title: "Tool: kaiten/list_spaces").mcpServer == "kaiten")
        #expect(ApprovalSubject(tool: "Bash", kind: "execute", title: "`git status`").similarKey == "execute:git")
        #expect(ApprovalSubject(tool: "Bash", kind: "execute", title: "cd /x && npm test").similarKey == "execute:npm")
        #expect(ApprovalSubject(tool: "Edit", kind: "edit", title: "Edit a.txt").similarKey == "files")
    }

    @Test func rulesAllowOnlyWhatTheyCover() {
        let root = URL(fileURLWithPath: "/tmp/proj", isDirectory: true)
        var rules = ApprovalRules()
        let edit = ApprovalSubject(kind: "edit", paths: ["/tmp/proj/a.txt"])
        let outside = ApprovalSubject(kind: "edit", paths: ["/tmp/other/a.txt"])
        let sibling = ApprovalSubject(kind: "edit", paths: ["/tmp/project2/a.txt"])
        let kaiten = ApprovalSubject(tool: "mcp__kaiten__kaiten_create_card", kind: "other")
        #expect(rules.allows(edit, folders: [root]) == nil)

        rules.add(.similar("files"))
        #expect(rules.allows(edit, folders: [root]) != nil)
        #expect(rules.allows(outside, folders: [root]) == nil)
        #expect(rules.allows(sibling, folders: [root]) == nil)
        #expect(rules.allows(kaiten, folders: [root]) == nil)

        rules.add(.mcpServer("kaiten"))
        #expect(rules.allows(kaiten, folders: [root]) != nil)

        rules.add(.everything)
        #expect(rules.allows(outside, folders: [root]) != nil)
    }

    @Test func oldSettingsDecodeWithoutRules() throws {
        let settings = try JSONDecoder().decode(ProjectSettings.self, from: Data(#"{"worktreePerTask":true}"#.utf8))
        #expect(settings.approvals.isEmpty)
    }
}

extension ACPAgentAdapterTests {
    /// "Always" on the card saves the rule; the next request like it is answered without asking.
    @MainActor @Test func alwaysAllowAnswersTheNextSimilarRequest() async throws {
        let (definition, dir) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.claude, definition: definition)
        defer { Task { await adapter.shutdown() } }
        var p = Project(name: "Альфа", color: .blue, rootURL: dir, agentKind: .claude)
        let h = try OrchestratorHarness(projects: [p], adapters: [adapter])
        h.orchestrator.projectLookup = { _ in p }

        let t1 = try #require(h.orchestrator.submit(projectId: p.id, instruction: "permission kaitencall").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(t1) == .needsApproval })
        let request = try #require(h.orchestrator.pendingApprovals[t1])
        #expect(request.canAlwaysAllow)
        #expect(request.subject?.mcpServer == "kaiten")
        p.settings.approvals.add(.mcpServer("kaiten"))
        h.orchestrator.applyApprovalRules(projectId: p.id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(t1) == .completed })

        let t2 = try #require(h.orchestrator.submit(projectId: p.id, instruction: "permission kaitencall").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(t2) == .completed })
        #expect(h.task(t2)?.transcript.contains { $0.text.hasPrefix("Разрешено автоматически") } == true)

        // Edits: only with a rule, and only inside the project folder (the fake edits `<cwd>/a.txt`).
        p.settings.approvals.add(.similar("files"))
        let t3 = try #require(h.orchestrator.submit(projectId: p.id, instruction: "permission").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(t3) == .completed })
    }
}
