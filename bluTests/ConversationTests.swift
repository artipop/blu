import CoreGraphics
import Foundation
import SQLiteData
import Testing
@testable import blu

/// Several agent conversations per project (D34), through the real ACP adapter and a fake agent.
extension ACPAgentAdapterTests {
    @MainActor
    private func makeRepo(_ git: GitRunner) async throws -> URL {
        let repo = try makeTempDirectory("conv-repo")
        for args in [["init", "-q"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"]] {
            _ = try await git.output(args, in: repo)
        }
        try "x\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = try await git.output(["add", "-A"], in: repo)
        _ = try await git.output(["commit", "-q", "-m", "init"], in: repo)
        return repo
    }

    @MainActor @Test func conversationsRunInParallelInAGitRepository() async throws {
        let git = GitRunner(environment: { ProcessInfo.processInfo.environment })
        let repo = try await makeRepo(git)
        let (definition, _) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.codex, definition: definition)
        defer { Task { await adapter.shutdown() } }
        let project = Project(name: "Альфа", color: .blue, rootURL: repo, agentKind: .codex,
                              settings: ProjectSettings(worktreePerTask: true))
        let orchestrator = TaskOrchestrator(store: try DatabaseStore.inMemory(), registry: AgentRegistry([adapter]),
                                            workspaces: GitWorktrees(root: try makeTempDirectory("conv-wt"), git: git))
        orchestrator.projectLookup = { $0 == project.id ? project : nil }

        let first = try #require(orchestrator.submit(projectId: project.id, instruction: "wait one", conversation: .new).taskId)
        let second = try #require(orchestrator.submit(projectId: project.id, instruction: "wait two", conversation: .new).taskId)
        #expect(await waitUntil(timeout: .seconds(10)) {
            orchestrator.tasks[first]?.agentTurnId != nil && orchestrator.tasks[second]?.agentTurnId != nil
        })
        #expect(orchestrator.activeTasks(for: project.id).count == 2)
        #expect(orchestrator.conversations(for: project.id).count == 2)
        let a = try #require(orchestrator.tasks[first]), b = try #require(orchestrator.tasks[second])
        #expect(a.workspace?.worktreePath != b.workspace?.worktreePath)
        #expect(a.agentSessionId != b.agentSessionId)

        // A follow-up in the first conversation waits for it, not for the other one.
        let followUp = try #require(orchestrator.submit(projectId: project.id, instruction: "cwd",
                                                        conversation: .existing(a.conversationId)).taskId)
        #expect(orchestrator.tasks[followUp]?.status == .queued)

        // Cancelling one conversation leaves the other running; its queued follow-up starts.
        orchestrator.cancel(projectId: project.id, conversation: .existing(a.conversationId))
        #expect(orchestrator.tasks[first]?.status == .cancelled)
        #expect(orchestrator.tasks[second]?.status.isActive == true)
        #expect(await waitUntil(timeout: .seconds(10)) { orchestrator.tasks[followUp]?.status == .completed })
        let done = try #require(orchestrator.tasks[followUp])
        #expect(done.agentSessionId == a.agentSessionId)
        #expect(done.resultSummary == "cwd=\(a.workspace?.workingPath ?? "?")")
        orchestrator.cancel(projectId: project.id, conversation: .existing(b.conversationId))
    }

    @MainActor @Test func plainFolderRunsOneTaskAtATime() async throws {
        let folder = try makeTempDirectory("conv-plain")
        let (definition, _) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.claude, definition: definition)
        defer { Task { await adapter.shutdown() } }
        let project = Project(name: "Бета", color: .red, rootURL: folder, agentKind: .claude,
                              settings: ProjectSettings(worktreePerTask: true))
        let git = GitRunner(environment: { ProcessInfo.processInfo.environment })
        let orchestrator = TaskOrchestrator(store: try DatabaseStore.inMemory(), registry: AgentRegistry([adapter]),
                                            workspaces: GitWorktrees(root: try makeTempDirectory("conv-wt2"), git: git))
        orchestrator.projectLookup = { $0 == project.id ? project : nil }

        let first = try #require(orchestrator.submit(projectId: project.id, instruction: "wait", conversation: .new).taskId)
        let second = try #require(orchestrator.submit(projectId: project.id, instruction: "cwd", conversation: .new).taskId)
        #expect(orchestrator.tasks[second]?.status == .queued)
        #expect(await waitUntil(timeout: .seconds(10)) { orchestrator.tasks[first]?.agentTurnId != nil })
        #expect(orchestrator.tasks[second]?.status == .queued)
        orchestrator.cancel(projectId: project.id)
        #expect(await waitUntil(timeout: .seconds(10)) { orchestrator.tasks[second]?.status == .completed })
        #expect(orchestrator.tasks[second]?.resultSummary == "cwd=\(folder.path)")
        // A new conversation in the plain folder still gets its own agent session.
        #expect(orchestrator.tasks[second]?.agentSessionId != orchestrator.tasks[first]?.agentSessionId)
    }

    @MainActor @Test func returningToAnOlderConversationReusesItsSession() async throws {
        let folder = try makeTempDirectory("conv-return")
        let (definition, _) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.codex, definition: definition)
        defer { Task { await adapter.shutdown() } }
        let project = Project(name: "Гамма", color: .green, rootURL: folder, agentKind: .codex)
        let h = try OrchestratorHarness(projects: [project], adapters: [adapter])

        let version = try #require(h.orchestrator.submit(projectId: project.id, instruction: "cwd версия").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(version) == .completed })
        let readme = try #require(h.orchestrator.submit(projectId: project.id, instruction: "cwd readme", conversation: .new).taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(readme) == .completed })
        #expect(h.task(readme)?.agentSessionId != h.task(version)?.agentSessionId)

        let back = try #require(h.orchestrator.submit(
            projectId: project.id, instruction: "cwd первое", conversation: .existing(h.task(version)!.conversationId)).taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { h.status(back) == .completed })
        #expect(h.task(back)?.agentSessionId == h.task(version)?.agentSessionId)
        #expect(h.task(back)?.conversationId == h.task(version)?.conversationId)
        // `.latest` now means the conversation returned to.
        #expect(h.orchestrator.latestConversationId(for: project.id) == h.task(version)?.conversationId)
    }
}

@Suite("Conversations")
struct ConversationStorageTests {
    @Test func v3GroupsTasksBySession() throws {
        let database = try DatabaseQueue()
        try AppDatabase.migrate(database, upTo: "v2 project folders, task workspaces")
        let project = UUID().uuidString.lowercased()
        let ids = (0..<3).map { _ in UUID().uuidString.lowercased() }
        try database.write { db in
            for (id, session) in zip(ids, ["s1", "s1", nil]) {
                try db.execute(sql: """
                    INSERT INTO tasks (id, projectID, agentSessionID, status, createdAt) VALUES (?, ?, ?, 'completed', '2026-10-01 00:00:00.000')
                    """, arguments: [id, project, session])
            }
        }
        try AppDatabase.migrate(database)
        let tasks = try DatabaseStore(database: database).loadTasks()
        let byId = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id.uuidString.lowercased(), $0.conversationId) })
        #expect(byId[ids[0]] == byId[ids[1]])
        #expect(byId[ids[2]] != byId[ids[0]])
        #expect(byId[ids[2]]?.uuidString.lowercased() == ids[2])
    }

    @Test func parserTargetsConversations() throws {
        let p = UUID(), version = UUID(), readme = UUID()
        let scene = CommandScene(blobs: [.init(id: p, name: "логарифм", aliases: [], color: .cyan, position: nil,
                                               conversations: [
                                                .init(id: version, title: "обнови версию", status: "готово", running: false,
                                                      agentQuestion: "Что имелось в виду? 1. тег"),
                                                .init(id: readme, title: "README", status: "выполняется", running: true)])],
                                 lastAddressed: nil, clarification: nil, recent: [])
        let prompt = CommandPrompt(scene: scene)
        #expect(prompt.contextJSON.contains(#""id" : "c1""#))
        #expect(prompt.contextJSON.contains(#""agent_question" : "Что имелось в виду? 1. тег""#))
        #expect(prompt.contextJSON.contains(#""running" : true"#))
        func target(_ value: String) throws -> ConversationTarget {
            try prompt.decode(#"{"intent":"instruct","project_ids":["p1"],"command":"x","conversation":"\#(value)","new_blob_name":null,"question":null}"#).conversation
        }
        #expect(try target("c1") == .existing(version))
        #expect(try target("C2") == .existing(readme))
        #expect(try target("new") == .new)
        #expect(try target("continue") == .latest)
        #expect(try target("c9") == .latest)
    }
}

extension LiveCommandParsingTests {
    @Test(.enabled(if: LiveCommandParsingTests.enabled), .timeLimit(.minutes(2)))
    func returnsToAnOlderConversation() async throws {
        let key = try #require(LiveVoice.apiKey(), "Нет ключа: OPENAI_API_KEY или .env")
        let parser = ModelCommandParser(model: OpenAIResponsesModel(model: OpenAIResponsesModel.defaultModel,
                                                                    secrets: InMemorySecretStore(key)))
        let p = UUID(), version = UUID(), readme = UUID()
        let scene = CommandScene(blobs: [.init(id: p, name: "логарифм", aliases: [], color: .cyan, position: nil,
                                               lastTask: "добавь в README раздел про сборку", lastTaskStatus: "выполняется",
                                               conversations: [
                                                .init(id: version, title: "обнови версию", status: "готово", running: false,
                                                      agentQuestion: "Что имелось в виду? 1. поставить тег 0.7.64; 2. обновить objc2"),
                                                .init(id: readme, title: "добавь в README раздел про сборку", status: "выполняется",
                                                      running: true)])],
                                 lastAddressed: (p, 20), clarification: nil, recent: [])
        let back = try await parser.parse("логарифм, по версии — давай первое, ставь тег", scene: scene)
        #expect(back.projectIds == [p])
        #expect(back.conversation == .existing(version))
        let more = try await parser.parse("и добавь туда ещё про Linux", scene: scene)
        #expect(more.conversation == .latest)
        let cancel = try await parser.parse("логарифм, отмени README", scene: scene)
        #expect(cancel.intent == .cancelTask)
        #expect(cancel.conversation == .existing(readme) || cancel.conversation == .latest)
    }
}

@Suite("Git detection")
struct GitDetectionTests {
    @Test func plainFolderAndRootAreNotRepositories() throws {
        #expect(!TaskOrchestrator.isInsideGitRepository(try makeTempDirectory("plain")))
        #expect(!TaskOrchestrator.isInsideGitRepository(URL(fileURLWithPath: "/")))
        let repo = try makeTempDirectory("withgit")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git/x/../"), withIntermediateDirectories: true)
        let sub = repo.appendingPathComponent("apps/web", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        #expect(TaskOrchestrator.isInsideGitRepository(sub))
    }
}
