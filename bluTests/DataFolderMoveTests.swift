import Foundation
import Testing
@testable import blu

/// The data folder moved from `VoiceBlobs` to `blu`: tasks and git worktrees must keep working after the move.
@Suite("Data folder move")
struct DataFolderMoveTests {
    @Test func worktreesFollowTheMovedFolder() async throws {
        let base = try makeTempDirectory("blu-move")
        let old = base.appendingPathComponent("VoiceBlobs", isDirectory: true)
        let new = base.appendingPathComponent("blu", isDirectory: true)
        let repo = base.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let git = GitRunner(environment: { ProcessInfo.processInfo.environment })
        for args in [["init", "-q"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                     ["commit", "-q", "--allow-empty", "-m", "init"]] {
            _ = try await git.output(args, in: repo)
        }
        let oldWorktree = old.appendingPathComponent("Worktrees/task", isDirectory: true)
        _ = try await git.output(["worktree", "add", "-q", "-b", "blu/task", oldWorktree.path], in: repo)

        // A database in the old folder with a task working in that worktree.
        let database = try AppDatabase.open(at: old.appendingPathComponent("blobs.sqlite"))
        let store = DatabaseStore(database: database)
        var task = AgentTask(projectId: UUID(), instruction: "x")
        task.workspace = TaskWorkspace(repositoryPath: repo.path, worktreePath: oldWorktree.path,
                                       workingPath: oldWorktree.path, branch: "blu/task", baseCommit: "HEAD")
        try store.upsert(task)

        #expect(AppDatabase.moveLegacyFolder(from: old, to: new))
        #expect(!AppDatabase.moveLegacyFolder(from: old, to: new)) // once
        let moved = try AppDatabase.open(at: new.appendingPathComponent("blobs.sqlite"))
        try AppDatabase.relinkWorktrees(in: moved, from: old, to: new)

        let newWorktree = new.appendingPathComponent("Worktrees/task").path
        let workspace = try #require(try DatabaseStore(database: moved).loadTasks().first?.workspace)
        #expect(workspace.worktreePath == newWorktree)
        #expect(workspace.workingPath == newWorktree)
        let list = try await git.output(["worktree", "list", "--porcelain"], in: repo)
        // git prints resolved paths (/private/var/… for the temporary folder), so compare the tail.
        #expect(list.contains("/blu/Worktrees/task\n"), "\(list)")
        #expect(!list.contains("VoiceBlobs"))
        #expect(!list.contains("prunable"))
        _ = try await git.output(["status", "--short"], in: URL(fileURLWithPath: newWorktree))
    }
}
