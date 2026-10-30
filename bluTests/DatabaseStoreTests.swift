import Foundation
import Testing
@testable import blu

@Suite("DatabaseStore")
struct DatabaseStoreTests {
    static func sampleProject(sortIndex: Int = 0, name: String = "Lantern") -> Project {
        Project(name: name, color: .purple, aliases: ["lamp", "the lamp"],
                rootURL: URL(fileURLWithPath: "/tmp/blu-tests/lantern", isDirectory: true),
                agentKind: .codex,
                settings: ProjectSettings(previewCommand: "npm run dev", previewURL: "http://localhost:3000"),
                sortIndex: sortIndex, createdAt: fixedDate(), updatedAt: fixedDate(60))
    }

    static func sampleTask(projectId: UUID) -> AgentTask {
        AgentTask(projectId: projectId, agentSessionId: "s-1", agentTurnId: "t-1", revision: 3,
                  instruction: "make a menu\nRefinement: on the left",
                  transcript: [TranscriptEntry(at: fixedDate(1), role: .user, text: "make a menu"),
                               TranscriptEntry(at: fixedDate(2), role: .agent, text: "[mock] reading the task"),
                               TranscriptEntry(at: fixedDate(3), role: .system, text: "ok")],
                  status: .completed, createdAt: fixedDate(1), startedAt: fixedDate(2), finishedAt: fixedDate(10),
                  resultSummary: "Done", error: nil)
    }

    @Test func projectRoundTrip() throws {
        let store = try DatabaseStore.inMemory()
        let project = Self.sampleProject()
        try store.upsert(project)
        #expect(try store.loadProjects() == [project])
    }

    @Test func projectWithoutRootURL() throws {
        let store = try DatabaseStore.inMemory()
        let project = Project(name: "Bot", color: .green, createdAt: fixedDate(), updatedAt: fixedDate())
        try store.upsert(project)
        let loaded = try store.loadProjects()
        #expect(loaded == [project])
        #expect(loaded.first?.rootURL == nil)
    }

    @Test func projectUpdate() throws {
        let store = try DatabaseStore.inMemory()
        var project = Self.sampleProject()
        try store.upsert(project)
        project.name = "Lantern 2"
        project.color = .cyan
        project.aliases = ["second"]
        project.rootURL = nil
        project.settings.previewURL = nil
        project.updatedAt = fixedDate(120)
        try store.upsert(project)
        #expect(try store.loadProjects() == [project])
    }

    @Test func projectsOrderedBySortIndex() throws {
        let store = try DatabaseStore.inMemory()
        let c = Self.sampleProject(sortIndex: 2, name: "C")
        let a = Self.sampleProject(sortIndex: 0, name: "A")
        let b = Self.sampleProject(sortIndex: 1, name: "B")
        for p in [c, a, b] { try store.upsert(p) }
        #expect(try store.loadProjects().map(\.name) == ["A", "B", "C"])
    }

    @Test func deleteProjectRemovesTasksAndArtifacts() throws {
        let store = try DatabaseStore.inMemory()
        let doomed = Self.sampleProject(sortIndex: 0, name: "doomed")
        let kept = Self.sampleProject(sortIndex: 1, name: "kept")
        try store.upsert(doomed)
        try store.upsert(kept)
        let doomedTask = Self.sampleTask(projectId: doomed.id)
        let keptTask = Self.sampleTask(projectId: kept.id)
        try store.upsert(doomedTask)
        try store.upsert(keptTask)
        try store.insert(Artifact(taskId: doomedTask.id, projectId: doomed.id, type: .text, uri: "x", createdAt: fixedDate()))
        try store.insert(Artifact(taskId: keptTask.id, projectId: kept.id, type: .text, uri: "y", createdAt: fixedDate()))

        try store.deleteProject(id: doomed.id)

        #expect(try store.loadProjects().map(\.id) == [kept.id])
        #expect(try store.loadTasks().map(\.id) == [keptTask.id])
        #expect(try store.loadArtifacts(taskId: doomedTask.id).isEmpty)
        #expect(try store.loadArtifacts(taskId: keptTask.id).count == 1)
    }

    @Test func taskRoundTrip() throws {
        let store = try DatabaseStore.inMemory()
        let task = Self.sampleTask(projectId: UUID())
        try store.upsert(task)
        #expect(try store.loadTasks() == [task])
    }

    @Test func taskWithNilOptionalsAndUpdate() throws {
        let store = try DatabaseStore.inMemory()
        var task = AgentTask(projectId: UUID(), instruction: "do it", status: .queued, createdAt: fixedDate())
        try store.upsert(task)
        #expect(try store.loadTasks() == [task])

        task.status = .failed
        task.error = "Interrupted"
        task.finishedAt = fixedDate(5)
        try store.upsert(task)
        #expect(try store.loadTasks() == [task])
    }

    @Test func tasksOrderedByCreation() throws {
        let store = try DatabaseStore.inMemory()
        let p = UUID()
        let late = AgentTask(projectId: p, instruction: "2", status: .queued, createdAt: fixedDate(10))
        let early = AgentTask(projectId: p, instruction: "1", status: .queued, createdAt: fixedDate(1))
        try store.upsert(late)
        try store.upsert(early)
        #expect(try store.loadTasks().map(\.instruction) == ["1", "2"])
    }

    @Test func artifactRoundTrip() throws {
        let store = try DatabaseStore.inMemory()
        let taskId = UUID()
        let a1 = Artifact(taskId: taskId, projectId: UUID(), type: .text, uri: "mock://t/summary",
                          metadata: ["title": "Summary", "body": "text\non two lines"], createdAt: fixedDate(1))
        let a2 = Artifact(taskId: taskId, projectId: a1.projectId, type: .webPreview, uri: "http://localhost:3000",
                          createdAt: fixedDate(2))
        let other = Artifact(taskId: UUID(), projectId: a1.projectId, type: .diff, uri: "z", createdAt: fixedDate())
        try store.insert(a2)
        try store.insert(other)
        try store.insert(a1)
        #expect(try store.loadArtifacts(taskId: taskId) == [a1, a2])
    }

    @Test func persistsAcrossReopen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("blu-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("blobs.sqlite")

        let project = Self.sampleProject()
        let task = Self.sampleTask(projectId: project.id)
        let artifact = Artifact(taskId: task.id, projectId: project.id, type: .text, uri: "u",
                                metadata: ["body": "b"], createdAt: fixedDate())
        do {
            let store = DatabaseStore(database: try AppDatabase.open(at: url))
            try store.upsert(project)
            try store.upsert(task)
            try store.insert(artifact)
        }
        #expect(FileManager.default.fileExists(atPath: url.path))

        let reopened = DatabaseStore(database: try AppDatabase.open(at: url))
        #expect(try reopened.loadProjects() == [project])
        #expect(try reopened.loadTasks() == [task])
        #expect(try reopened.loadArtifacts(taskId: task.id) == [artifact])
    }
}
