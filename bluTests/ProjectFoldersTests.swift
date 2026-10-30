import Foundation
import SQLiteData
import Testing
@testable import blu

/// Project folders in storage and the v1 → v2 migration (D28), task workspaces in storage (D29).
@Suite("Project folders")
struct ProjectFoldersTests {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    @Test func rootURLIsTheFirstFolder() {
        var project = Project(name: "A", color: .blue, rootURL: url("/a"), folders: [url("/b"), url("/a")])
        #expect(project.folders == [url("/a"), url("/b")])
        #expect(project.linkedFolders == [url("/b")])
        project.rootURL = url("/b")
        #expect(project.folders == [url("/b"), url("/a")])
        project.rootURL = nil
        #expect(project.folders == [url("/a")])
    }

    @Test func foldersRoundTripInOrder() throws {
        let store = try DatabaseStore.inMemory()
        var project = Project(name: "A", color: .blue, folders: [url("/main"), url("/linked/one"), url("/linked/two")],
                              createdAt: fixedDate(), updatedAt: fixedDate())
        try store.upsert(project)
        #expect(try store.loadProjects() == [project])

        project.folders = [url("/linked/two"), url("/main")]
        try store.upsert(project)
        #expect(try store.loadProjects().first?.folders == [url("/linked/two"), url("/main")])

        try store.deleteProject(id: project.id)
        let left = try store.database.read { db in try ProjectFolderRecord.fetchAll(db) }
        #expect(left.isEmpty)
    }

    @Test func worktreeSettingDecodesFromOlderJSON() throws {
        let old = try JSONDecoder().decode(ProjectSettings.self, from: Data(#"{"previewCommand":"npm run dev"}"#.utf8))
        #expect(old == ProjectSettings(previewCommand: "npm run dev", worktreePerTask: false))
        let new = try JSONDecoder().decode(ProjectSettings.self, from: JSONEncoder().encode(ProjectSettings(worktreePerTask: true)))
        #expect(new.worktreePerTask)
    }

    @Test func v1FolderBecomesMainFolder() throws {
        let database = try DatabaseQueue()
        try AppDatabase.migrate(database, upTo: AppDatabase.v1)
        let withFolder = UUID(), without = UUID()
        try database.write { db in
            for (id, name) in [(withFolder, "A"), (without, "B")] {
                try db.execute(sql: """
                    INSERT INTO projects (id, name, createdAt, updatedAt) VALUES (?, ?, '2026-10-01 00:00:00.000', '2026-10-01 00:00:00.000')
                    """, arguments: [id.uuidString.lowercased(), name])
            }
            try db.execute(sql: "INSERT INTO project_locations (id, rootPath) VALUES (?, '/Users/me/a')",
                           arguments: [withFolder.uuidString.lowercased()])
            try db.execute(sql: "INSERT INTO project_locations (id, rootPath) VALUES (?, NULL)",
                           arguments: [without.uuidString.lowercased()])
        }
        try AppDatabase.migrate(database)
        let projects = try DatabaseStore(database: database).loadProjects()
        #expect(projects.first { $0.id == withFolder }?.folders == [url("/Users/me/a")])
        #expect(projects.first { $0.id == without }?.folders == [])
    }

    @Test func taskWorkspaceRoundTrip() throws {
        let store = try DatabaseStore.inMemory()
        var task = AgentTask(projectId: UUID(), instruction: "make a menu", status: .completed, createdAt: fixedDate())
        try store.upsert(task)
        #expect(try store.loadTasks().first?.workspace == nil)
        task.workspace = TaskWorkspace(repositoryPath: "/r", worktreePath: "/w", workingPath: "/w/app",
                                       branch: "blu/a-1", baseCommit: "abc", state: .committed, commit: "def")
        try store.upsert(task)
        #expect(try store.loadTasks().first?.workspace == task.workspace)
    }
}

/// `GitWorktrees` against real temporary repositories.
@Suite("Git worktrees")
struct GitWorktreesTests {
    let git = GitRunner(environment: { ProcessInfo.processInfo.environment })

    private func makeRepository(_ name: String = "repo") async throws -> URL {
        let dir = try makeTempDirectory(name)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "test@example.com"],
                     ["config", "user.name", "Test"], ["config", "commit.gpgsign", "false"]] {
            _ = try await git.output(args, in: dir)
        }
        try "hello\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = try await git.output(["add", "-A"], in: dir)
        _ = try await git.output(["commit", "-q", "-m", "init"], in: dir)
        return dir
    }

    private func worktrees() throws -> GitWorktrees {
        GitWorktrees(root: try makeTempDirectory("worktrees"), git: git)
    }

    private func project(_ dir: URL, worktree: Bool = true) -> Project {
        Project(name: "Lantern", color: .blue, rootURL: dir, agentKind: .codex,
                settings: ProjectSettings(worktreePerTask: worktree))
    }

    @Test func slugs() {
        #expect(GitWorktrees.slug("Make a menu!", maxLength: 32) == "make-a-menu")
        #expect(GitWorktrees.slug("  Lantern: fix   the header ", maxLength: 32) == "lantern-fix-the-header")
        #expect(GitWorktrees.slug("Café menü", maxLength: 32) == "cafe-menu")
        // Tasks said in other alphabets are transliterated; the Cyrillic soft and hard signs are dropped.
        #expect(GitWorktrees.slug("подъезд, мышь", maxLength: 32) == "podezd-mys")
        #expect(GitWorktrees.slug("a very long task name for a branch", maxLength: 12) == "a-very-long")
        #expect(GitWorktrees.slug("🙂", maxLength: 12) == "")
    }

    @Test func committedOnItsBranch() async throws {
        let repo = try await makeRepository()
        let worktrees = try worktrees()
        let taskId = UUID()
        guard case .worktree(let workspace, let note) = try await worktrees.prepare(
            project: project(repo), taskId: taskId, instruction: "Make a menu") else {
            Issue.record("expected a worktree"); return
        }
        #expect(workspace.branch.hasPrefix("blu/lantern-make-a-menu-"))
        #expect(note?.contains(workspace.branch) == true)
        #expect(workspace.workingPath == workspace.worktreePath)
        #expect(FileManager.default.fileExists(atPath: workspace.worktreeURL.appendingPathComponent("README.md").path))

        // The agent edits a file in the worktree; the main folder is untouched.
        try "menu\n".write(to: workspace.workingURL.appendingPathComponent("menu.txt"), atomically: true, encoding: .utf8)
        let (done, doneNote) = await worktrees.finish(workspace, status: .completed, instruction: "Make a menu", taskId: taskId)
        #expect(done.state == .committed)
        #expect(doneNote == "The changes are committed to the branch \(workspace.branch)")
        #expect(!FileManager.default.fileExists(atPath: repo.appendingPathComponent("menu.txt").path))
        let files = try await git.output(["show", "--name-only", "--format=%s", workspace.branch], in: repo)
        #expect(files == "Make a menu\n\nmenu.txt")
        #expect(try await git.output(["rev-parse", workspace.branch], in: repo) == done.commit)

        let removed = try await worktrees.remove(done)
        #expect(removed.state == .removed)
        #expect(!FileManager.default.fileExists(atPath: workspace.worktreePath))
        // The branch with the commit stays.
        #expect(try await git.output(["branch", "--list", workspace.branch], in: repo).contains(workspace.branch))
    }

    @Test func nothingChangedKeepsTheWorktreeForTheNextTask() async throws {
        let repo = try await makeRepository()
        let worktrees = try worktrees()
        guard case .worktree(let workspace, _) = try await worktrees.prepare(
            project: project(repo), taskId: UUID(), instruction: "check") else {
            Issue.record("expected a worktree"); return
        }
        let (done, note) = await worktrees.finish(workspace, status: .completed, instruction: "check", taskId: UUID())
        #expect(done.state == .unchanged)
        #expect(note == nil)
        #expect(FileManager.default.fileExists(atPath: workspace.worktreePath))

        // The next task continues there and commits; removing then keeps the branch with that commit.
        var next = try await worktrees.resume(done)
        #expect(next.state == .active)
        try "x\n".write(to: next.workingURL.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        (next, _) = await worktrees.finish(next, status: .completed, instruction: "add x", taskId: UUID())
        #expect(next.state == .committed)
        var third = try await worktrees.resume(next)
        (third, _) = await worktrees.finish(third, status: .completed, instruction: "nothing", taskId: UUID())
        #expect(third.state == .unchanged)
        _ = try await worktrees.remove(third)
        #expect(!FileManager.default.fileExists(atPath: workspace.worktreePath))
        #expect(try await git.output(["branch", "--list", workspace.branch], in: repo).contains(workspace.branch))
    }

    @Test func failedTaskKeepsItsChangesUncommitted() async throws {
        let repo = try await makeRepository()
        let worktrees = try worktrees()
        guard case .worktree(let workspace, _) = try await worktrees.prepare(
            project: project(repo), taskId: UUID(), instruction: "break it") else {
            Issue.record("expected a worktree"); return
        }
        try "half\n".write(to: workspace.workingURL.appendingPathComponent("half.txt"), atomically: true, encoding: .utf8)
        let (done, note) = await worktrees.finish(workspace, status: .failed, instruction: "break it", taskId: UUID())
        #expect(done.state == .active)
        #expect(note?.hasPrefix("The working copy is left") == true)
        #expect(FileManager.default.fileExists(atPath: workspace.workingURL.appendingPathComponent("half.txt").path))

        // Removing it drops the changes and the empty branch.
        _ = try await worktrees.remove(done)
        #expect(try await git.output(["branch", "--list", workspace.branch], in: repo).isEmpty)
    }

    @Test func subfolderOfARepositoryKeepsItsPlace() async throws {
        let repo = try await makeRepository()
        let app = repo.appendingPathComponent("apps/web", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try "x\n".write(to: app.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        _ = try await git.output(["add", "-A"], in: repo)
        _ = try await git.output(["commit", "-q", "-m", "web"], in: repo)
        try "local\n".write(to: repo.appendingPathComponent("dirty.txt"), atomically: true, encoding: .utf8)

        guard case .worktree(let workspace, let note) = try await worktrees().prepare(
            project: project(app), taskId: UUID(), instruction: "x") else {
            Issue.record("expected a worktree"); return
        }
        #expect(workspace.workingPath == workspace.worktreePath + "/apps/web")
        #expect(FileManager.default.fileExists(atPath: workspace.workingURL.appendingPathComponent("index.html").path))
        #expect(note?.contains("Uncommitted changes") == true)
    }

    @Test func noWorktreeWhenOffOrNotARepository() async throws {
        let worktrees = try worktrees()
        let repo = try await makeRepository()
        #expect(try await worktrees.prepare(project: project(repo, worktree: false), taskId: UUID(), instruction: "x")
                == .direct(note: nil))
        let plain = try makeTempDirectory("plain")
        guard case .direct(let note) = try await worktrees.prepare(project: project(plain), taskId: UUID(), instruction: "x")
        else { Issue.record("expected direct"); return }
        #expect(note?.contains("isn't a git repository") == true)
        let empty = try makeTempDirectory("empty-repo")
        _ = try await git.output(["init", "-q"], in: empty)
        guard case .direct(let emptyNote) = try await worktrees.prepare(project: project(empty), taskId: UUID(), instruction: "x")
        else { Issue.record("expected direct"); return }
        #expect(emptyNote?.contains("no commits") == true)
    }
}

/// Linked folders and worktrees through the real ACP adapter (fake agent). Same serialized suite as the other
/// adapter tests: one of them kills every agent process.
extension ACPAgentAdapterTests {
    @Test func linkedFoldersGoToTheSession() async throws {
        let (definition, dir) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.codex, definition: definition)
        defer { Task { await adapter.shutdown() } }
        let one = try makeTempDirectory("linked-one"), two = try makeTempDirectory("linked-two")
        let missing = URL(fileURLWithPath: "/nonexistent/blu-linked", isDirectory: true)

        func run(_ dirs: [URL], session: String? = nil) async throws -> (String, String?) {
            let request = AgentTurnRequest(taskId: UUID(), projectId: UUID(), sessionId: session, workingDirectory: dir,
                                           additionalDirectories: dirs, instruction: "dirs")
            let events = EventCollector.start(adapter.run(request))
            #expect(await events.waitFinished())
            guard case .completed(let summary, _) = await events.last else { Issue.record("expected completed"); return ("", nil) }
            return (summary, await events.sessionId)
        }

        // The main folder and missing folders are not sent.
        let (first, session) = try await run([one, dir, missing, two])
        #expect(first == "dirs=\(one.path),\(two.path);prompt=dirs")
        // Same session, folders changed: the session is loaded again with the new list.
        let (second, sameSession) = try await run([two], session: session)
        #expect(second == "dirs=\(two.path);prompt=dirs")
        #expect(sameSession == session)
    }

    @Test func agentWithoutAdditionalDirectoriesHearsAboutThemInThePrompt() async throws {
        let (definition, dir) = try FakeACPAgent.definition(extraArguments: ["--no-dirs"])
        let adapter = ACPAgentAdapter(.claude, definition: definition)
        defer { Task { await adapter.shutdown() } }
        let one = try makeTempDirectory("linked-one")
        let request = AgentTurnRequest(taskId: UUID(), projectId: UUID(), sessionId: nil, workingDirectory: dir,
                                       additionalDirectories: [one], instruction: "dirs")
        let events = EventCollector.start(adapter.run(request))
        #expect(await events.waitFinished())
        guard case .completed(let summary, _) = await events.last else { Issue.record("expected completed"); return }
        #expect(summary == "dirs=;prompt=Linked project folders: \(one.path)  dirs")
    }

    @MainActor @Test func orchestratorRunsTheTaskInAWorktree() async throws {
        let git = GitRunner(environment: { ProcessInfo.processInfo.environment })
        let repo = try makeTempDirectory("orc-repo")
        for args in [["init", "-q"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"]] {
            _ = try await git.output(args, in: repo)
        }
        try "x\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        _ = try await git.output(["add", "-A"], in: repo)
        _ = try await git.output(["commit", "-q", "-m", "init"], in: repo)

        let (definition, _) = try FakeACPAgent.definition()
        let adapter = ACPAgentAdapter(.codex, definition: definition)
        defer { Task { await adapter.shutdown() } }
        let root = try makeTempDirectory("orc-worktrees")
        let project = Project(name: "Alpha", color: .blue, rootURL: repo, agentKind: .codex,
                              settings: ProjectSettings(worktreePerTask: true))
        let store = try DatabaseStore.inMemory()
        let orchestrator = TaskOrchestrator(store: store, registry: AgentRegistry([adapter]),
                                            workspaces: GitWorktrees(root: root, git: git))
        orchestrator.projectLookup = { $0 == project.id ? project : nil }

        let id = try #require(orchestrator.submit(projectId: project.id, instruction: "cwd").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) {
            orchestrator.tasks[id]?.status == .completed && orchestrator.tasks[id]?.workspace?.state == .unchanged
        })
        let task = try #require(orchestrator.tasks[id])
        let workspace = try #require(task.workspace)
        #expect(task.resultSummary == "cwd=\(workspace.workingPath)")
        #expect(workspace.worktreePath.hasPrefix(root.path))
        #expect(task.transcript.contains { $0.text.hasPrefix("Working in a separate working copy") })
        #expect(try store.loadTasks().first?.workspace?.state == .unchanged)

        // The follow-up ("the first one" after the agent's question) continues in the same worktree and session.
        let next = try #require(orchestrator.submit(projectId: project.id, instruction: "cwd again").taskId)
        #expect(await waitUntil(timeout: .seconds(10)) {
            orchestrator.tasks[next]?.status == .completed && orchestrator.tasks[next]?.workspace?.state == .unchanged
        })
        #expect(orchestrator.tasks[next]?.workspace?.worktreePath == workspace.worktreePath)
        #expect(orchestrator.tasks[next]?.agentSessionId == task.agentSessionId)
        #expect(orchestrator.tasks[next]?.transcript.contains { $0.text.hasPrefix("Continuing in the same working copy") } == true)

        // Unrelated new work: a new worktree and a new agent session.
        let fresh = try #require(orchestrator.submit(projectId: project.id, instruction: "cwd", conversation: .new).taskId)
        #expect(await waitUntil(timeout: .seconds(10)) { orchestrator.tasks[fresh]?.status == .completed })
        #expect(orchestrator.tasks[fresh]?.workspace?.worktreePath != workspace.worktreePath)
        #expect(orchestrator.tasks[fresh]?.agentSessionId != task.agentSessionId)
        #expect(orchestrator.tasks[fresh]?.transcript.contains { $0.text.hasPrefix("A new conversation") } == true)

        orchestrator.removeWorkspace(taskId: next)
        #expect(await waitUntil(timeout: .seconds(10)) {
            orchestrator.tasks[id]?.workspace?.state == .removed && orchestrator.tasks[next]?.workspace?.state == .removed
        })
    }
}

/// MCP servers of a project through the real ACP adapter (D35).
extension ACPAgentAdapterTests {
    @Test func mcpServersGoToTheSessionWithKeychainValues() async throws {
        let (definition, dir) = try FakeACPAgent.definition()
        let project = UUID()
        let secrets = InMemoryMCPSecrets()
        try secrets.setValue("secret-token", project: project, server: "kaiten", name: "KAITEN_TOKEN")
        let adapter = ACPAgentAdapter(.claude, definition: definition, mcpSecrets: secrets)
        defer { Task { await adapter.shutdown() } }
        let kaiten = MCPServerDefinition(id: "kaiten", name: "Kaiten", command: "npx",
                                         arguments: ["-y", "@theyahia/kaiten-mcp@1.0.0"],
                                         environment: ["KAITEN_DOMAIN": "vinokurov"], secrets: ["KAITEN_TOKEN"])

        func run(_ servers: [MCPServerDefinition], session: String? = nil) async throws -> (ACPJSON, String?) {
            let request = AgentTurnRequest(taskId: UUID(), projectId: project, sessionId: session, workingDirectory: dir,
                                           mcpServers: servers, instruction: "mcp")
            let events = EventCollector.start(adapter.run(request))
            #expect(await events.waitFinished())
            guard case .completed(let summary, _) = await events.last else { Issue.record("expected completed"); return (.null, nil) }
            return (try JSONDecoder().decode(ACPJSON.self, from: Data(summary.utf8)), await events.sessionId)
        }

        let (first, session) = try await run([kaiten])
        let server = first.arrayValue?.first
        #expect(server?["name"]?.stringValue == "kaiten")
        #expect(server?["command"]?.stringValue == "npx")
        #expect(server?["args"]?.arrayValue?.compactMap(\.stringValue) == ["-y", "@theyahia/kaiten-mcp@1.0.0"])
        let env = server?["env"]?.arrayValue?.compactMap { pair -> (String, String)? in
            guard let name = pair["name"]?.stringValue, let value = pair["value"]?.stringValue else { return nil }
            return (name, value)
        }
        #expect(env?.map(\.0) == ["KAITEN_DOMAIN", "KAITEN_TOKEN"])
        #expect(env?.map(\.1) == ["vinokurov", "secret-token"])

        // The list changed: the same session is loaded again without the server.
        let (second, same) = try await run([], session: session)
        #expect(second.arrayValue?.isEmpty == true)
        #expect(same == session)
    }

    @Test func mcpDefinitionsDecodeOldAndPartialRows() throws {
        let settings = try JSONDecoder().decode(ProjectSettings.self, from: Data(#"{"worktreePerTask":true}"#.utf8))
        #expect(settings.mcpServers.isEmpty)
        let server = try JSONDecoder().decode(MCPServerDefinition.self, from: Data(#"{"id":"kaiten","command":"kaiten-mcp"}"#.utf8))
        #expect(server.name == "kaiten" && server.isEnabled && server.secrets.isEmpty)
        #expect(ShellWords.split(#"npx -y "a b" 'c'"#) == ["npx", "-y", "a b", "c"])
        #expect(ShellWords.join(["npx", "-y", "a b"]) == #"npx -y "a b""#)
        #expect(MCPServerDefinition.identifier(from: "Kaiten MCP!") == "kaiten-mcp")
    }
}
