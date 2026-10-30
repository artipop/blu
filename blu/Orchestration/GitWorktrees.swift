import Foundation

/// Where a task runs: right in the project folder, or in a fresh worktree.
nonisolated enum WorkspacePreparation: Sendable, Equatable {
    /// Work in the main folder. `note` explains why there is no worktree, when one was asked for.
    case direct(note: String?)
    case worktree(TaskWorkspace, note: String?)
}

/// Gives each task its own working copy and tidies it up when the task ends (D29).
nonisolated protocol TaskWorkspaces: Sendable {
    func prepare(project: Project, taskId: UUID, instruction: String) async throws -> WorkspacePreparation
    /// The next task continues in the same worktree: active again, counting changes from the current HEAD.
    func resume(_ workspace: TaskWorkspace) async throws -> TaskWorkspace
    /// Called once when the task ends. Returns the updated workspace and a line for the task's history.
    func finish(_ workspace: TaskWorkspace, status: TaskStatus, instruction: String, taskId: UUID) async
        -> (TaskWorkspace, String?)
    /// Deletes the worktree. The branch stays when it holds commits.
    func remove(_ workspace: TaskWorkspace) async throws -> TaskWorkspace
}

nonisolated struct GitError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// `git worktree` per task: branch `blu/<project>-<task words>-<id>` from the current HEAD of the main folder,
/// checked out under `~/Library/Application Support/blu/Worktrees`. A finished task's changes are
/// committed on that branch. Later tasks of the project continue in the same worktree and agent session until
/// the user removes it (D29).
nonisolated struct GitWorktrees: TaskWorkspaces {
    var root: URL
    var git: GitRunner

    init(root: URL = GitWorktrees.defaultRoot, git: GitRunner = GitRunner()) {
        self.root = root
        self.git = git
    }

    static var defaultRoot: URL {
        AppDatabase.url.deletingLastPathComponent().appendingPathComponent("Worktrees", isDirectory: true)
    }

    // MARK: Prepare

    func prepare(project: Project, taskId: UUID, instruction: String) async throws -> WorkspacePreparation {
        guard project.settings.worktreePerTask, let main = project.rootURL,
              FileManager.default.fileExists(atPath: main.path) // a missing folder is reported by the adapter
        else { return .direct(note: nil) }
        guard let top = try? await git.output(["rev-parse", "--show-toplevel"], in: main) else {
            return .direct(note: String(localized: "The folder isn't a git repository, so there's no worktree: the agent works directly in it"))
        }
        let repository = URL(fileURLWithPath: top, isDirectory: true)
        guard let base = try? await git.output(["rev-parse", "--verify", "HEAD"], in: repository) else {
            return .direct(note: String(localized: "The repository has no commits yet, so there's no worktree: the agent works directly in the folder"))
        }

        let id = String(taskId.uuidString.prefix(6)).lowercased()
        let projectSlug = Self.slug(project.name, maxLength: 24).nonEmpty ?? "project"
        let taskSlug = Self.slug(instruction, maxLength: 32)
        let leaf = [projectSlug, taskSlug, id].filter { !$0.isEmpty }.joined(separator: "-")
        let branch = "blu/" + leaf
        let worktree = root.appendingPathComponent(leaf, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            _ = try await git.output(["worktree", "add", "-b", branch, worktree.path, base], in: repository)
        } catch {
            throw GitError(message: String(localized: "Couldn't create a git worktree: \(error.localizedDescription)"))
        }

        // The main folder may be a subfolder of the repository (monorepo): keep the agent in the same place.
        let resolvedTop = repository.resolvingSymlinksInPath().path
        let resolvedMain = main.resolvingSymlinksInPath().path
        var working = worktree
        if resolvedMain.hasPrefix(resolvedTop + "/") {
            working = worktree.appendingPathComponent(String(resolvedMain.dropFirst(resolvedTop.count + 1)),
                                                      isDirectory: true)
        }

        var note = String(localized: "Working in a separate working copy: branch \(branch)")
        if let dirty = try? await git.output(["status", "--porcelain"], in: repository), !dirty.isEmpty {
            note = String(localized: "Working in a separate working copy: branch \(branch). Uncommitted changes from the main folder aren't included")
        }
        let workspace = TaskWorkspace(repositoryPath: repository.path, worktreePath: worktree.path,
                                      workingPath: working.path, branch: branch, baseCommit: base)
        return .worktree(workspace, note: note)
    }

    // MARK: Finish

    func finish(_ workspace: TaskWorkspace, status: TaskStatus, instruction: String, taskId: UUID) async
        -> (TaskWorkspace, String?) {
        var workspace = workspace
        let worktree = workspace.worktreeURL
        guard FileManager.default.fileExists(atPath: worktree.path) else {
            workspace.state = .removed
            return (workspace, String(localized: "The working copy is already gone: \(worktree.path)"))
        }
        let dirty = ((try? await git.output(["status", "--porcelain"], in: worktree)) ?? "").isEmpty == false
        let commits = await commitCount(workspace)

        if !dirty, commits == 0 {
            // Kept: the next task continues here, in the same agent session (e.g. answering the agent's question).
            workspace.state = .unchanged
            return (workspace, nil)
        }
        guard status == .completed else {
            return (workspace, String(localized: "The working copy is left as it is: \(worktree.path) (branch \(workspace.branch))"))
        }
        if dirty {
            do {
                try await commit(workspace, message: Self.commitMessage(instruction, taskId: taskId))
            } catch {
                return (workspace, String(localized: "Couldn't commit the changes (\(error.localizedDescription)). They're still in \(worktree.path)"))
            }
        }
        workspace.commit = try? await git.output(["rev-parse", "HEAD"], in: worktree)
        workspace.state = .committed
        return (workspace, String(localized: "The changes are committed to the branch \(workspace.branch)"))
    }

    func resume(_ workspace: TaskWorkspace) async throws -> TaskWorkspace {
        guard FileManager.default.fileExists(atPath: workspace.worktreePath) else {
            throw GitError(message: String(localized: "The working copy is missing: \(workspace.worktreePath)"))
        }
        var workspace = workspace
        workspace.baseCommit = try await git.output(["rev-parse", "HEAD"], in: workspace.worktreeURL)
        workspace.state = .active
        workspace.commit = nil
        return workspace
    }

    func remove(_ workspace: TaskWorkspace) async throws -> TaskWorkspace {
        var workspace = workspace
        let repository = URL(fileURLWithPath: workspace.repositoryPath, isDirectory: true)
        if FileManager.default.fileExists(atPath: workspace.worktreePath) {
            _ = try await git.output(["worktree", "remove", "--force", workspace.worktreePath], in: repository)
        }
        // The branch goes only if none of its commits are its own (earlier tasks may have committed there).
        let ref = "refs/heads/" + workspace.branch
        if let own = try? await git.output(["rev-list", "--count", ref, "--not", "--exclude=\(workspace.branch)", "--branches"],
                                           in: repository), own == "0" {
            _ = try? await git.output(["branch", "-D", workspace.branch], in: repository)
        }
        _ = try? await git.output(["worktree", "prune"], in: repository)
        workspace.state = .removed
        return workspace
    }

    // MARK: Helpers

    private func commitCount(_ workspace: TaskWorkspace) async -> Int {
        let output = try? await git.output(["rev-list", "--count", "\(workspace.baseCommit)..HEAD"], in: workspace.worktreeURL)
        return output.flatMap { Int($0) } ?? 0
    }

    /// Commits with the user's git identity; without one configured, as "blu".
    private func commit(_ workspace: TaskWorkspace, message: String) async throws {
        let worktree = workspace.worktreeURL
        _ = try await git.output(["add", "-A"], in: worktree)
        do {
            _ = try await git.output(["commit", "-q", "-m", message], in: worktree)
        } catch {
            let hasIdentity = (try? await git.output(["config", "user.email"], in: worktree))?.isEmpty == false
            guard !hasIdentity else { throw error }
            _ = try await git.output(["-c", "user.name=blu", "-c", "user.email=blu@localhost",
                                      "commit", "-q", "-m", message], in: worktree)
        }
    }

    static func commitMessage(_ instruction: String, taskId: UUID) -> String {
        let firstLine = instruction.split(separator: "\n").first.map(String.init) ?? instruction
        let subject = VoicePrompt.clip(firstLine, 72)
        let body = subject == instruction ? "" : instruction + "\n\n"
        return subject + "\n\n" + body + "blu task \(taskId.uuidString)"
    }

    /// "Make a menu!" → "make-a-menu": Latin letters, digits and dashes, safe for branch names and paths. Other
    /// alphabets are transliterated.
    static func slug(_ text: String, maxLength: Int) -> String {
        let latin = text.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false) ?? text
        var result = ""
        for scalar in latin.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else if scalar == "ʹ" || scalar == "ʺ" || scalar == "'" {
                continue // soft and hard signs
            } else if !result.isEmpty, result.last != "-" {
                result += "-"
            }
        }
        var clipped = String(result.prefix(maxLength))
        while clipped.hasSuffix("-") { clipped.removeLast() }
        return clipped
    }
}

nonisolated private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Runs `git` with the user's login-shell environment, so hooks find their tools (node, etc.).
nonisolated struct GitRunner: Sendable {
    var executable = URL(fileURLWithPath: "/usr/bin/git")
    var environment: @Sendable () async -> [String: String] = { await LoginShell.environment() }

    /// Trimmed stdout. Throws with stderr when git fails.
    func output(_ arguments: [String], in directory: URL) async throws -> String {
        var env = await environment()
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        let executable = executable
        return try await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = ["-C", directory.path] + arguments
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            let out = Pipe()
            let err = Pipe()
            process.standardOutput = out
            process.standardError = err
            try process.run()
            // Read both pipes concurrently so a chatty stderr can't block the process.
            let errorData = Task.detached { err.fileHandleForReading.readDataToEndOfFile() }
            let outputData = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let stderr = String(decoding: await errorData.value, as: UTF8.self)
            let stdout = String(decoding: outputData, as: UTF8.self)
            guard process.terminationStatus == 0 else {
                let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw GitError(message: message.isEmpty ? String(localized: "git \(arguments.first ?? "") exited with code \(process.terminationStatus)") : message)
            }
            return stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}
