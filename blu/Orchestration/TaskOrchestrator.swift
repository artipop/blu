import Foundation
import Observation

/// Which agent conversation of a project a command is for (D34).
nonisolated enum ConversationTarget: Sendable, Equatable, Hashable {
    /// The one the user was last working in.
    case latest
    /// A fresh conversation: new agent session, and a new worktree when worktrees are on.
    case new
    case existing(UUID)
}

/// Tasks of one agent conversation, oldest first.
nonisolated struct Conversation: Identifiable, Sendable, Equatable {
    var id: UUID
    var projectId: UUID
    var tasks: [AgentTask]

    var title: String { tasks.first.map { VoicePrompt.clip($0.instruction.components(separatedBy: "\n")[0], 60) } ?? "" }
    var latest: AgentTask? { tasks.last }
    var active: AgentTask? { tasks.last { $0.status.isActive } }
    var hasWork: Bool { tasks.contains { !$0.status.isTerminal } }
    var lastActivity: Date { tasks.map { $0.finishedAt ?? $0.startedAt ?? $0.createdAt }.max() ?? .distantPast }
    var workspace: TaskWorkspace? { tasks.last { $0.workspace != nil }?.workspace }
}

nonisolated enum SubmitOutcome: Sendable, Equatable {
    case started(UUID)
    case queued(UUID)
    case refined(UUID, revision: Int)
    case duplicate
    case rejected(String)
}

/// Creates, runs, refines, cancels and restores tasks. Owns no UI and no audio.
///
/// Tasks belong to agent conversations (D34). A conversation runs one task at a time. With a worktree per
/// conversation, several conversations of a project run in parallel; without one they would edit the same
/// folder, so the project then runs one task at a time and the rest wait in the queue (D10).
@MainActor
@Observable
final class TaskOrchestrator {
    private(set) var tasks: [UUID: AgentTask] = [:]
    /// Approval currently awaited per task.
    private(set) var pendingApprovals: [UUID: ApprovalRequest] = [:]
    private(set) var artifacts: [UUID: [Artifact]] = [:]

    /// Blob events produced from confirmed task events.
    @ObservationIgnored var onBlobEvent: (UUID, BlobEvent) -> Void = { _, _ in }
    @ObservationIgnored var projectLookup: (UUID) -> Project? = { _ in nil }
    /// Reported storage errors (shown in UI). Tasks keep running in memory.
    @ObservationIgnored var onProgress: (AgentTask) -> Void = { _ in }
    /// What an agent says while it works, raw, as it streams in; true: it stopped talking to do something else.
    @ObservationIgnored var onAgentWords: (AgentTask, String, Bool) -> Void = { _, _, _ in }
    @ObservationIgnored var onError: (String) -> Void = { _ in }

    @ObservationIgnored private let store: TaskStore
    @ObservationIgnored private let registry: AgentRegistry
    @ObservationIgnored private let workspaces: (any TaskWorkspaces)?
    /// Tasks whose worktree is being committed or removed right now.
    private var finalizing: Set<UUID> = []
    @ObservationIgnored private var runners: [UUID: Task<Void, Never>] = [:]
    /// Refinements the agent couldn't take in yet, by task.
    @ObservationIgnored private var queuedRefinements: [UUID: [String]] = [:]
    /// Tasks whose answer the user is waiting for in a conversation.
    @ObservationIgnored private var quickTasks: Set<UUID> = []
    @ObservationIgnored private var seenUtterances: Set<String> = []
    @ObservationIgnored private let duplicateWindow: TimeInterval
    @ObservationIgnored private let now: () -> Date

    init(store: TaskStore, registry: AgentRegistry, workspaces: (any TaskWorkspaces)? = nil,
         duplicateWindow: TimeInterval = 5, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.registry = registry
        self.workspaces = workspaces
        self.duplicateWindow = duplicateWindow
        self.now = now
    }

    // MARK: Queries

    func tasks(for projectId: UUID) -> [AgentTask] {
        tasks.values.filter { $0.projectId == projectId }.sorted { $0.createdAt < $1.createdAt }
    }

    /// The most recently started running task of the project.
    func activeTask(for projectId: UUID) -> AgentTask? {
        activeTasks(for: projectId).last
    }

    func activeTasks(for projectId: UUID) -> [AgentTask] {
        tasks(for: projectId).filter(\.status.isActive).sorted { ($0.startedAt ?? $0.createdAt) < ($1.startedAt ?? $1.createdAt) }
    }

    /// The project's conversations, most recently active last.
    func conversations(for projectId: UUID) -> [Conversation] {
        Dictionary(grouping: tasks(for: projectId), by: \.conversationId)
            .map { Conversation(id: $0.key, projectId: projectId, tasks: $0.value.sorted { $0.createdAt < $1.createdAt }) }
            .sorted { $0.lastActivity < $1.lastActivity }
    }

    func conversation(_ id: UUID) -> Conversation? {
        let list = tasks.values.filter { $0.conversationId == id }.sorted { $0.createdAt < $1.createdAt }
        guard let first = list.first else { return nil }
        return Conversation(id: id, projectId: first.projectId, tasks: list)
    }

    /// The conversation the user was last working in: the latest task's.
    func latestConversationId(for projectId: UUID) -> UUID? {
        tasks(for: projectId).last?.conversationId
    }

    private func resolve(_ target: ConversationTarget, in projectId: UUID) -> UUID? {
        switch target {
        case .new: nil
        case .latest: latestConversationId(for: projectId)
        case .existing(let id): conversation(id)?.projectId == projectId ? id : latestConversationId(for: projectId)
        }
    }

    func latestTask(for projectId: UUID) -> AgentTask? {
        tasks(for: projectId).last
    }

    // MARK: Restore

    /// Loads tasks from storage. Tasks that were running when the app quit cannot be resumed by the
    /// current adapters and are marked as interrupted; queued tasks are started again.
    func restore() {
        do {
            for var task in try store.loadTasks() {
                if task.status.isActive {
                    task.status = .failed
                    task.error = String(localized: "Interrupted by an app restart")
                    task.finishedAt = now()
                    persist(task)
                }
                tasks[task.id] = task
                artifacts[task.id] = (try? store.loadArtifacts(taskId: task.id)) ?? []
            }
        } catch {
            onError(String(localized: "Couldn't load the tasks: \(error.localizedDescription)"))
        }
        let projectsWithQueue = Set(tasks.values.filter { $0.status == .queued }.map(\.projectId))
        for projectId in projectsWithQueue { startQueued(projectId) }
    }

    // MARK: Commands

    /// `conversation`: `.latest` continues the conversation the user was last in, `.new` starts a fresh agent
    /// session (and worktree), `.existing` returns to an older one (D33, D34).
    /// `quick`: the user is waiting for the answer in a conversation.
    @discardableResult
    func submit(projectId: UUID, instruction: String, utteranceId: String? = nil,
                conversation target: ConversationTarget = .latest, quick: Bool = false) -> SubmitOutcome {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .rejected(String(localized: "Empty command")) }
        if isDuplicate(utteranceId) { return .duplicate }
        guard let project = projectLookup(projectId) else { return .rejected(String(localized: "Project not found")) }
        guard project.agentKind != .none else { return .rejected(String(localized: "The project has no agent")) }
        guard registry.adapter(for: project.agentKind) != nil else {
            return .rejected(String(localized: "\(project.agentKind.displayName) isn't available in this version yet"))
        }

        // Same instruction repeated within a short window (e.g. a re-sent transcript fragment).
        let normalized = TextNormalizer.normalizePhrase(text)
        if tasks(for: projectId).contains(where: {
            !$0.status.isTerminal && TextNormalizer.normalizePhrase($0.instruction) == normalized
                && now().timeIntervalSince($0.createdAt) < duplicateWindow
        }) {
            return .duplicate
        }

        let conversationId = resolve(target, in: projectId)
        var task = AgentTask(projectId: projectId, conversationId: conversationId, instruction: text, status: .queued,
                             createdAt: now())
        task.transcript.append(TranscriptEntry(at: now(), role: .user, text: text))
        tasks[task.id] = task
        if quick { quickTasks.insert(task.id) }
        persist(task)

        startQueued(projectId)
        return tasks[task.id]?.status == .queued ? .queued(task.id) : .started(task.id)
    }

    /// Applies a clarification to the current task. Steers the running turn when the adapter supports it,
    /// otherwise keeps it for the agent. Never creates a duplicate task.
    @discardableResult
    func refine(projectId: UUID, text: String, utteranceId: String? = nil,
                conversation: ConversationTarget = .latest) -> SubmitOutcome {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .rejected(String(localized: "Empty refinement")) }
        if isDuplicate(utteranceId) { return .duplicate }

        guard var task = pendingTask(projectId, conversation) else {
            return submit(projectId: projectId, instruction: text, conversation: conversation)
        }
        if let last = task.transcript.last, last.role == .user,
           TextNormalizer.normalizePhrase(last.text) == TextNormalizer.normalizePhrase(Self.refinementLine(text)) {
            return .duplicate
        }

        task.revision += 1
        task.transcript.append(TranscriptEntry(at: now(), role: .user, text: Self.refinementLine(text)))
        if task.status == .queued {
            // The instruction goes to the agent: data in English, like everything the models read (D38).
            task.instruction += "\nRefinement: " + text
            update(task)
            return .refined(task.id, revision: task.revision)
        }
        update(task)

        let revision = task.revision
        let taskId = task.id
        if let adapter = adapter(for: task), adapter.capabilities.supportsSteering, let turnId = task.agentTurnId {
            Task {
                do {
                    try await adapter.steer(turnId: turnId, revision: revision, instruction: text)
                } catch {
                    self.appendTranscript(taskId, .system, String(localized: "The refinement is queued: \(error.localizedDescription)"))
                    self.keepForLater(text, taskId: taskId)
                }
            }
        } else {
            queuedRefinements[taskId, default: []].append(text)
            let canSteer = adapter(for: task)?.capabilities.supportsSteering == true
            appendTranscript(taskId, .system, canSteer
                ? String(localized: "The refinement will go to the agent as soon as its turn starts")
                : String(localized: "The agent can't take refinements mid-turn: the refinement is queued"))
        }
        return .refined(taskId, revision: revision)
    }

    /// The agent is at work in the conversation and can take in more of the user's words right away.
    func canSteer(projectId: UUID, conversation target: ConversationTarget) -> Bool {
        guard let task = pendingTask(projectId, target), task.status.isActive else { return false }
        return adapter(for: task)?.capabilities.supportsSteering == true
    }

    /// Words the running turn didn't take: they wait for its end and then go on as the conversation's next task.
    private func keepForLater(_ text: String, taskId: UUID) {
        guard let task = tasks[taskId] else { return }
        if !task.status.isTerminal {
            queuedRefinements[taskId, default: []].append(text)
        } else if task.status == .completed {
            submit(projectId: task.projectId, instruction: text, conversation: .existing(task.conversationId))
        }
    }

    /// How a refinement reads in the task's transcript.
    static func refinementLine(_ text: String) -> String { String(localized: "Refinement: \(text)") }

    /// The running task of the conversation (or the most recently started one in the project), else its queued one.
    private func pendingTask(_ projectId: UUID, _ target: ConversationTarget) -> AgentTask? {
        let list: [AgentTask]
        switch target {
        case .latest, .new:
            if let active = activeTask(for: projectId) { return active }
            list = tasks(for: projectId)
        case .existing(let id):
            list = tasks(for: projectId).filter { $0.conversationId == id }
        }
        return list.last { $0.status.isActive } ?? list.last { $0.status == .queued }
    }

    /// Explicit cancellation. Cancels the running task of the conversation (by default the most recently started
    /// one of the project), or the oldest queued one if nothing runs.
    @discardableResult
    func cancel(projectId: UUID, conversation target: ConversationTarget = .latest) -> UUID? {
        let scope: [AgentTask] = if case .existing(let id) = target {
            tasks(for: projectId).filter { $0.conversationId == id }
        } else {
            tasks(for: projectId)
        }
        let running = scope.filter(\.status.isActive).max { ($0.startedAt ?? $0.createdAt) < ($1.startedAt ?? $1.createdAt) }
        if let task = running {
            let adapter = adapter(for: task)
            let turnId = task.agentTurnId
            finish(task.id, status: .cancelled, error: nil)
            if let adapter, let turnId {
                Task { await adapter.interrupt(turnId: turnId) }
            } else {
                runners[task.id]?.cancel()
            }
            return task.id
        }
        if let queued = scope.first(where: { $0.status == .queued }) {
            finish(queued.id, status: .cancelled, error: nil)
            return queued.id
        }
        return nil
    }

    /// Why a project rule allows the request, or nil when the user decides. File edits count only inside the
    /// task's working copy and the project's folders.
    private func autoApproval(_ request: ApprovalRequest, task: AgentTask) -> String? {
        guard let subject = request.subject, let project = projectLookup(task.projectId) else { return nil }
        let folders = (task.workspace.map { [$0.workingURL] } ?? []) + project.folders
        return project.settings.approvals.allows(subject, folders: folders)
    }

    /// After the rules changed: answers the waiting requests of the project that they now cover.
    func applyApprovalRules(projectId: UUID) {
        for (taskId, request) in pendingApprovals {
            guard let task = tasks[taskId], task.projectId == projectId, autoApproval(request, task: task) != nil
            else { continue }
            respondToApproval(taskId: taskId, decision: .approve)
        }
    }

    func respondToApproval(taskId: UUID, decision: ApprovalDecision) {
        guard let request = pendingApprovals.removeValue(forKey: taskId),
              var task = tasks[taskId], task.status == .needsApproval,
              let adapter = adapter(for: task), let turnId = task.agentTurnId
        else { return }
        task.status = .running
        task.transcript.append(TranscriptEntry(at: now(), role: .user,
                                               text: decision == .deny ? String(localized: "Denied") : String(localized: "Allowed")))
        update(task)
        onBlobEvent(task.projectId, .approvalResolved)
        Task { await adapter.respond(turnId: turnId, approvalId: request.id, decision: decision) }
    }

    // MARK: Running

    private func start(_ taskId: UUID) {
        guard var task = tasks[taskId], let adapter = adapter(for: task) else { return }
        let project = projectLookup(task.projectId)
        let workspaces = usesWorktrees(task) ? workspaces : nil
        task.status = .running
        task.startedAt = now()
        // The conversation's agent session and worktree carry on; a new conversation starts both afresh.
        let earlier = tasks.values.filter { $0.conversationId == task.conversationId && $0.id != taskId }
        let current = workspaces == nil ? nil : currentWorkspace(in: task.conversationId)
        let sessionId = agentSession(of: earlier)
        task.agentSessionId = workspaces != nil && current == nil ? nil : sessionId
        if earlier.isEmpty, tasks(for: task.projectId).contains(where: { $0.id != taskId && $0.agentSessionId != nil }) {
            let parallel = activeTasks(for: task.projectId).filter { $0.id != taskId }.count
            task.transcript.append(TranscriptEntry(at: now(), role: .system, text: parallel > 0
                ? String(localized: "A new conversation with the agent, in parallel with others (\(parallel))")
                : String(localized: "A new conversation with the agent")))
        }
        update(task)
        onBlobEvent(task.projectId, .taskStarted)

        runners[taskId] = Task { [weak self] in
            var workingDirectory = project?.rootURL
            if let workspaces, let project {
                do {
                    if let current, let resumed = try? await workspaces.resume(current) {
                        self?.attach(resumed, note: String(localized: "Continuing in the same working copy: branch \(resumed.branch)"), to: taskId)
                        workingDirectory = resumed.workingURL
                    } else {
                        switch try await workspaces.prepare(project: project, taskId: taskId, instruction: task.instruction) {
                        case .direct(let note):
                            if let note { self?.appendTranscript(taskId, .system, note) }
                        case .worktree(let workspace, let note):
                            self?.attach(workspace, note: note, to: taskId)
                            workingDirectory = workspace.workingURL
                        }
                    }
                } catch {
                    self?.finish(taskId, status: .failed, error: error.localizedDescription)
                    return
                }
            }
            // Cancelled while the worktree was being made.
            guard let instruction = self?.tasks[taskId].flatMap({ $0.status.isTerminal ? nil : $0.instruction })
            else { return }

            let request = AgentTurnRequest(taskId: taskId, projectId: task.projectId, sessionId: task.agentSessionId,
                                           workingDirectory: workingDirectory,
                                           additionalDirectories: project?.linkedFolders ?? [],
                                           mcpServers: project?.settings.mcpServers.filter(\.isEnabled) ?? [],
                                           instruction: instruction,
                                           prefersQuickAnswer: self?.quickTasks.contains(taskId) == true)
            for await event in adapter.run(request) {
                self?.handle(event, taskId: taskId)
            }
            self?.runners[taskId] = nil
        }
    }

    private func agentSession(of tasks: some Sequence<AgentTask>) -> String? {
        tasks.filter { $0.agentSessionId != nil }.max { $0.createdAt < $1.createdAt }?.agentSessionId
    }

    /// The user has turned to the project and is about to ask for something: its agent gets ready in the background,
    /// in the session the next task will use (D50). A worktree isn't made beforehand, only a kept one is reused.
    func prepare(projectId: UUID, conversation target: ConversationTarget = .latest) {
        guard let project = projectLookup(projectId), let adapter = registry.adapter(for: project.agentKind),
              let root = project.rootURL else { return }
        let conversationId = resolve(target, in: projectId)
        let earlier = tasks.values.filter { $0.conversationId == conversationId }
        guard !earlier.contains(where: \.status.isActive) else { return }
        var directory = root
        var sessionId = agentSession(of: earlier)
        if usesWorktrees(project, adapter) {
            if let current = conversationId.flatMap(currentWorkspace) { directory = current.workingURL } else { sessionId = nil }
        }
        let request = AgentTurnRequest(taskId: UUID(), projectId: projectId, sessionId: sessionId,
                                       workingDirectory: directory, additionalDirectories: project.linkedFolders,
                                       mcpServers: project.settings.mcpServers.filter(\.isEnabled), instruction: "")
        Task { await adapter.prepare(request) }
    }

    private func attach(_ workspace: TaskWorkspace, note: String?, to taskId: UUID) {
        guard var task = tasks[taskId] else { return }
        task.workspace = workspace
        if let note { task.transcript.append(TranscriptEntry(at: now(), role: .system, text: note)) }
        update(task)
        if task.status.isTerminal { finalizeWorkspace(taskId) }
    }

    /// Commits or tidies the task's worktree once the task has ended.
    private func finalizeWorkspace(_ taskId: UUID) {
        guard let workspaces, let task = tasks[taskId], task.status.isTerminal,
              let workspace = task.workspace, workspace.state == .active, finalizing.insert(taskId).inserted
        else { return }
        Task {
            let (updated, note) = await workspaces.finish(workspace, status: task.status, instruction: task.instruction,
                                                          taskId: taskId)
            self.finalizing.remove(taskId)
            self.setWorkspace(updated, note: note, for: taskId)
        }
    }

    /// Worktrees are for real agents only (the mock never touches files, D8) and only in git repositories: a plain
    /// folder is worked in directly, one task of the project at a time — in effect a lock on the folder.
    private func usesWorktrees(_ task: AgentTask) -> Bool {
        guard let project = projectLookup(task.projectId), let adapter = adapter(for: task) else { return false }
        return usesWorktrees(project, adapter)
    }

    private func usesWorktrees(_ project: Project, _ adapter: any AgentAdapter) -> Bool {
        guard workspaces != nil, project.settings.worktreePerTask,
              let root = project.rootURL, Self.isInsideGitRepository(root) else { return false }
        return !adapter.capabilities.isMock
    }

    /// `.git` (a folder, or a file in worktrees and submodules) in the folder or any parent.
    nonisolated static func isInsideGitRepository(_ url: URL) -> Bool {
        var components = url.standardizedFileURL.pathComponents // ["/", "Users", …]
        while !components.isEmpty {
            let path = NSString.path(withComponents: components + [".git"])
            if FileManager.default.fileExists(atPath: path) { return true }
            components.removeLast()
        }
        return false
    }

    /// The worktree the conversation's tasks continue in: the latest one that wasn't removed.
    private func currentWorkspace(in conversationId: UUID) -> TaskWorkspace? {
        guard let workspace = conversation(conversationId)?.workspace,
              workspace.state != .removed, FileManager.default.fileExists(atPath: workspace.worktreePath)
        else { return nil }
        return workspace
    }

    /// Deletes the worktree of a finished task (the branch stays if it holds commits).
    func removeWorkspace(taskId: UUID) {
        guard let workspaces, let task = tasks[taskId], task.status.isTerminal,
              let workspace = task.workspace, workspace.state != .removed, finalizing.insert(taskId).inserted
        else { return }
        Task {
            do {
                let updated = try await workspaces.remove(workspace)
                self.setWorkspace(updated, note: String(localized: "The working copy was removed"), for: taskId)
                // Earlier tasks that ran in the same worktree show it as gone too.
                for other in self.tasks.values where other.id != taskId
                    && other.workspace?.worktreePath == workspace.worktreePath && other.workspace?.state != .removed {
                    var gone = other.workspace!
                    gone.state = .removed
                    self.setWorkspace(gone, note: nil, for: other.id)
                }
            } catch {
                self.appendTranscript(taskId, .system, String(localized: "Couldn't remove the working copy: \(error.localizedDescription)"))
            }
            self.finalizing.remove(taskId)
        }
    }

    private func setWorkspace(_ workspace: TaskWorkspace, note: String?, for taskId: UUID) {
        guard var task = tasks[taskId] else { return }
        task.workspace = workspace
        if let note { task.transcript.append(TranscriptEntry(at: now(), role: .system, text: note)) }
        update(task)
    }

    /// True while a worktree of the task is being committed or removed.
    func isFinalizingWorkspace(_ taskId: UUID) -> Bool { finalizing.contains(taskId) }

    private func handle(_ event: AgentEvent, taskId: UUID) {
        guard var task = tasks[taskId] else { return }
        // Cancelled before the agent reported its turn: stop the turn as soon as it is known.
        if task.status == .cancelled, case .turnStarted(let turnId) = event, let adapter = adapter(for: task) {
            Task { await adapter.interrupt(turnId: turnId) }
            return
        }
        // Other events for a task that already ended are ignored.
        guard !task.status.isTerminal else { return }
        switch event {
        case .sessionReady(let sessionId):
            task.agentSessionId = sessionId
            update(task)
        case .turnStarted(let turnId):
            task.agentTurnId = turnId
            update(task)
            flushQueuedRefinements(task)
        case .progress(let text):
            appendTranscript(taskId, .agent, text)
            if let task = tasks[taskId] { onProgress(task) }
        case .words(let text, let ends):
            onAgentWords(task, text, ends)
        case .steered:
            break
        case .approvalRequested(let request):
            if let reason = autoApproval(request, task: task), let adapter = adapter(for: task),
               let turnId = task.agentTurnId {
                // A project rule covers it: answer without bothering anyone (D36).
                let what = request.subject.map { ToolNames.display($0.tool ?? $0.title ?? $0.kind ?? "") } ?? ""
                task.transcript.append(TranscriptEntry(at: now(), role: .system,
                                                       text: String(localized: "Allowed automatically (\(reason)): \(what)")))
                update(task)
                Task { await adapter.respond(turnId: turnId, approvalId: request.id, decision: .approve) }
                return
            }
            task.status = .needsApproval
            task.transcript.append(TranscriptEntry(at: now(), role: .agent, text: request.summary))
            update(task)
            pendingApprovals[taskId] = request
            onBlobEvent(task.projectId, .approvalRequested)
        case .approvalWithdrawn(let approvalId):
            guard pendingApprovals[taskId]?.id == approvalId else { return }
            pendingApprovals[taskId] = nil
            task.status = .running
            task.transcript.append(TranscriptEntry(at: now(), role: .system,
                                                   text: String(localized: "The agent no longer needs this permission")))
            update(task)
            onBlobEvent(task.projectId, .approvalResolved)
        case .completed(let summary, let drafts):
            task.resultSummary = summary
            tasks[taskId] = task
            let saved = drafts.map {
                Artifact(taskId: taskId, projectId: task.projectId, type: $0.type, uri: $0.uri,
                         metadata: $0.metadata, createdAt: now())
            }
            for artifact in saved {
                do { try store.insert(artifact) } catch { onError(String(localized: "Couldn't save the artifact: \(error.localizedDescription)")) }
            }
            artifacts[taskId, default: []].append(contentsOf: saved)
            finish(taskId, status: .completed, error: nil)
        case .failed(let message):
            finish(taskId, status: .failed, error: message)
        case .cancelled:
            finish(taskId, status: .cancelled, error: nil)
        }
    }

    private func finish(_ taskId: UUID, status: TaskStatus, error: String?) {
        guard var task = tasks[taskId], !task.status.isTerminal else { return }
        let wasActive = task.status.isActive
        task.status = status
        task.error = error
        task.finishedAt = now()
        update(task)
        pendingApprovals[taskId] = nil
        quickTasks.remove(taskId)
        let missed = queuedRefinements.removeValue(forKey: taskId) ?? []
        finalizeWorkspace(taskId)
        if wasActive {
            switch status {
            case .completed: onBlobEvent(task.projectId, .taskCompleted)
            case .failed: onBlobEvent(task.projectId, .taskFailed)
            default: onBlobEvent(task.projectId, .taskCancelled)
            }
        }
        if !missed.isEmpty, status == .completed { keepForLater(missed.joined(separator: "\n"), taskId: taskId) }
        startQueued(task.projectId)
    }

    /// Starts every queued task that may run now: one per conversation in parallel with worktrees, otherwise one
    /// per project. Queue order is kept within each conversation.
    private func startQueued(_ projectId: UUID) {
        for task in tasks(for: projectId) where task.status == .queued {
            let busy = tasks(for: projectId).filter(\.status.isActive)
            let blocked = usesWorktrees(task)
                ? busy.contains { $0.conversationId == task.conversationId }
                : !busy.isEmpty
            let earlierQueued = tasks(for: projectId).contains {
                $0.status == .queued && $0.createdAt < task.createdAt
                    && (!usesWorktrees(task) || $0.conversationId == task.conversationId)
            }
            if !blocked, !earlierQueued { start(task.id) }
        }
    }

    private func flushQueuedRefinements(_ task: AgentTask) {
        guard let pending = queuedRefinements[task.id], !pending.isEmpty,
              let adapter = adapter(for: task), adapter.capabilities.supportsSteering,
              let turnId = task.agentTurnId
        else { return }
        queuedRefinements[task.id] = nil
        let revision = task.revision
        Task {
            for text in pending {
                do {
                    try await adapter.steer(turnId: turnId, revision: revision, instruction: text)
                } catch {
                    self.keepForLater(text, taskId: task.id)
                }
            }
        }
    }

    // MARK: Helpers

    private func adapter(for task: AgentTask) -> (any AgentAdapter)? {
        guard let kind = projectLookup(task.projectId)?.agentKind else { return nil }
        return registry.adapter(for: kind)
    }

    private func isDuplicate(_ utteranceId: String?) -> Bool {
        guard let utteranceId else { return false }
        return !seenUtterances.insert(utteranceId).inserted
    }

    private func appendTranscript(_ taskId: UUID, _ role: TranscriptEntry.Role, _ text: String) {
        guard var task = tasks[taskId] else { return }
        task.transcript.append(TranscriptEntry(at: now(), role: role, text: text))
        update(task)
    }

    private func update(_ task: AgentTask) {
        tasks[task.id] = task
        persist(task)
    }

    private func persist(_ task: AgentTask) {
        do { try store.upsert(task) } catch { onError(String(localized: "Couldn't save the task: \(error.localizedDescription)")) }
    }
}
