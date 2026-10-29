import Foundation

/// The git worktree a task ran in (D29). Lives on this Mac only, like the task itself.
nonisolated struct TaskWorkspace: Codable, Sendable, Hashable {
    nonisolated enum State: String, Codable, Sendable {
        /// The agent is working, or the task ended and its changes are left uncommitted.
        case active
        /// The task's changes are committed on `branch`; the worktree is still on disk.
        case committed
        /// The task ended without changes; the worktree stays for the next task.
        case unchanged
        /// The worktree is gone. The branch stays if it holds commits.
        case removed
    }

    /// Top level of the repository the worktree belongs to.
    var repositoryPath: String
    /// The worktree's own top level.
    var worktreePath: String
    /// Where the agent works inside the worktree: the main folder may sit deeper than the repository root.
    var workingPath: String
    var branch: String
    /// Commit the branch was created from.
    var baseCommit: String
    var state: State = .active
    /// Head of `branch` after the task's changes were committed.
    var commit: String?

    var workingURL: URL { URL(fileURLWithPath: workingPath, isDirectory: true) }
    var worktreeURL: URL { URL(fileURLWithPath: worktreePath, isDirectory: true) }
}
