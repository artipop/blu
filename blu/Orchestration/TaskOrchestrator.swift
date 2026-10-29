import Foundation
import Observation

nonisolated enum SubmitOutcome: Sendable, Equatable {
    case started(UUID)
    case queued(UUID)
    case refined(UUID, revision: Int)
    case duplicate
    case rejected(String)
}

/// Creates, runs, refines, cancels and restores tasks. Owns no UI and no audio.
/// At most one file-editing task per project runs at a time; others wait in the queue.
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
    @ObservationIgnored var onError: (String) -> Void = { _ in }

    @ObservationIgnored private let store: TaskStore
    @ObservationIgnored private let registry: AgentRegistry
    @ObservationIgnored private let workspaces: (any TaskWorkspaces)?
    /// Tasks whose worktree is being committed or removed right now.
    private var finalizing: Set<UUID> = []
    @ObservationIgnored private var runners: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var queuedRefinements: [UUID: [String]] = [:]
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

    func activeTask(for projectId: UUID) -> AgentTask? {
        tasks(for: projectId).last { $0.status.isActive }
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
                    task.error = "Прервано перезапуском приложения"
                    task.finishedAt = now()
                    persist(task)
                }
                tasks[task.id] = task
                artifacts[task.id] = (try? store.loadArtifacts(taskId: task.id)) ?? []
            }
        } catch {
            onError("Не удалось загрузить задачи: \(error.localizedDescription)")
        }
        let projectsWithQueue = Set(tasks.values.filter { $0.status == .queued }.map(\.projectId))
        for projectId in projectsWithQueue { startNextIfIdle(projectId) }
    }

    // MARK: Commands

    @discardableResult
    func submit(projectId: UUID, instruction: String, utteranceId: String? = nil) -> SubmitOutcome {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .rejected("Пустая команда") }
        if isDuplicate(utteranceId) { return .duplicate }
        guard let project = projectLookup(projectId) else { return .rejected("Проект не найден") }
        guard project.agentKind != .none else { return .rejected("К проекту не подключён агент") }
        guard registry.adapter(for: project.agentKind) != nil else {
            return .rejected("\(project.agentKind.displayName) ещё не подключён в этой версии")
        }

        // Same instruction repeated within a short window (e.g. a re-sent transcript fragment).
        let normalized = TextNormalizer.normalizePhrase(text)
        if tasks(for: projectId).contains(where: {
            !$0.status.isTerminal && TextNormalizer.normalizePhrase($0.instruction) == normalized
                && now().timeIntervalSince($0.createdAt) < duplicateWindow
        }) {
            return .duplicate
        }

        var task = AgentTask(projectId: projectId, instruction: text, status: .queued, createdAt: now())
        task.transcript.append(TranscriptEntry(at: now(), role: .user, text: text))
        tasks[task.id] = task
        persist(task)

        if activeTask(for: projectId) == nil, firstQueued(projectId)?.id == task.id {
            start(task.id)
            return .started(task.id)
        }
        return .queued(task.id)
    }

    /// Applies a clarification to the current task. Steers the running turn when the adapter supports it,
    /// otherwise keeps it for the agent. Never creates a duplicate task.
    @discardableResult
    func refine(projectId: UUID, text: String, utteranceId: String? = nil) -> SubmitOutcome {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .rejected("Пустое уточнение") }
        if isDuplicate(utteranceId) { return .duplicate }

        let target = activeTask(for: projectId) ?? tasks(for: projectId).last { $0.status == .queued }
        guard var task = target else {
            return submit(projectId: projectId, instruction: text)
        }
        if let last = task.transcript.last, last.role == .user,
           TextNormalizer.normalizePhrase(last.text) == TextNormalizer.normalizePhrase("Уточнение: " + text) {
            return .duplicate
        }

        task.revision += 1
        task.transcript.append(TranscriptEntry(at: now(), role: .user, text: "Уточнение: " + text))
        if task.status == .queued {
            task.instruction += "\nУточнение: " + text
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
                    self.queuedRefinements[taskId, default: []].append(text)
                    self.appendTranscript(taskId, .system, "Уточнение сохранено в очередь: \(error.localizedDescription)")
                }
            }
        } else {
            queuedRefinements[taskId, default: []].append(text)
            let canSteer = adapter(for: task)?.capabilities.supportsSteering == true
            appendTranscript(taskId, .system, canSteer
                ? "Уточнение будет передано агенту, как только начнётся ход"
                : "Агент не поддерживает уточнение на ходу — уточнение сохранено в очередь")
        }
        return .refined(taskId, revision: revision)
    }

    /// Explicit cancellation. Cancels the active task, or the oldest queued one if nothing runs.
    @discardableResult
    func cancel(projectId: UUID) -> UUID? {
        if let task = activeTask(for: projectId) {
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
        if let queued = firstQueued(projectId) {
            finish(queued.id, status: .cancelled, error: nil)
            return queued.id
        }
        return nil
    }

    func respondToApproval(taskId: UUID, decision: ApprovalDecision) {
        guard let request = pendingApprovals.removeValue(forKey: taskId),
              var task = tasks[taskId], task.status == .needsApproval,
              let adapter = adapter(for: task), let turnId = task.agentTurnId
        else { return }
        task.status = .running
        task.transcript.append(TranscriptEntry(at: now(), role: .user,
                                               text: decision == .approve ? "Разрешено" : "Отклонено"))
        update(task)
        onBlobEvent(task.projectId, .approvalResolved)
        Task { await adapter.respond(turnId: turnId, approvalId: request.id, decision: decision) }
    }

    // MARK: Running

    private func start(_ taskId: UUID) {
        guard var task = tasks[taskId], let adapter = adapter(for: task) else { return }
        let project = projectLookup(task.projectId)
        // Worktrees are for real agents only: the mock never touches files (D8).
        let workspaces = project?.settings.worktreePerTask == true && !adapter.capabilities.isMock ? workspaces : nil
        task.status = .running
        task.startedAt = now()
        // A worktree is a new cwd every time, so the agent session can't be carried over (D29).
        task.agentSessionId = workspaces == nil ? lastSessionId(for: task.projectId) : nil
        update(task)
        onBlobEvent(task.projectId, .taskStarted)

        runners[taskId] = Task { [weak self] in
            var workingDirectory = project?.rootURL
            if let workspaces, let project {
                do {
                    switch try await workspaces.prepare(project: project, taskId: taskId, instruction: task.instruction) {
                    case .direct(let note):
                        if let note { self?.appendTranscript(taskId, .system, note) }
                    case .worktree(let workspace, let note):
                        self?.attach(workspace, note: note, to: taskId)
                        workingDirectory = workspace.workingURL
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
                                           instruction: instruction)
            for await event in adapter.run(request) {
                self?.handle(event, taskId: taskId)
            }
            self?.runners[taskId] = nil
        }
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

    /// Deletes the worktree of a finished task (the branch stays if it holds commits).
    func removeWorkspace(taskId: UUID) {
        guard let workspaces, let task = tasks[taskId], task.status.isTerminal,
              let workspace = task.workspace, workspace.state != .removed, finalizing.insert(taskId).inserted
        else { return }
        Task {
            do {
                let updated = try await workspaces.remove(workspace)
                self.setWorkspace(updated, note: "Рабочая копия удалена", for: taskId)
            } catch {
                self.appendTranscript(taskId, .system, "Не удалось удалить рабочую копию: \(error.localizedDescription)")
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
        case .steered:
            break
        case .approvalRequested(let request):
            task.status = .needsApproval
            task.transcript.append(TranscriptEntry(at: now(), role: .agent, text: request.summary))
            update(task)
            pendingApprovals[taskId] = request
            onBlobEvent(task.projectId, .approvalRequested)
        case .completed(let summary, let drafts):
            task.resultSummary = summary
            tasks[taskId] = task
            let saved = drafts.map {
                Artifact(taskId: taskId, projectId: task.projectId, type: $0.type, uri: $0.uri,
                         metadata: $0.metadata, createdAt: now())
            }
            for artifact in saved {
                do { try store.insert(artifact) } catch { onError("Не удалось сохранить артефакт: \(error.localizedDescription)") }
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
        queuedRefinements[taskId] = nil
        finalizeWorkspace(taskId)
        if wasActive {
            switch status {
            case .completed: onBlobEvent(task.projectId, .taskCompleted)
            case .failed: onBlobEvent(task.projectId, .taskFailed)
            default: onBlobEvent(task.projectId, .taskCancelled)
            }
        }
        startNextIfIdle(task.projectId)
    }

    private func startNextIfIdle(_ projectId: UUID) {
        guard activeTask(for: projectId) == nil, let next = firstQueued(projectId) else { return }
        start(next.id)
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
                try? await adapter.steer(turnId: turnId, revision: revision, instruction: text)
            }
        }
    }

    // MARK: Helpers

    private func firstQueued(_ projectId: UUID) -> AgentTask? {
        tasks(for: projectId).first { $0.status == .queued }
    }

    private func lastSessionId(for projectId: UUID) -> String? {
        tasks(for: projectId).last { $0.agentSessionId != nil }?.agentSessionId
    }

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
        do { try store.upsert(task) } catch { onError("Не удалось сохранить задачу: \(error.localizedDescription)") }
    }
}
