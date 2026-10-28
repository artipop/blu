import AppKit
import Foundation
import Observation
import SQLiteData

/// One line of the conversation strip: what the user said and how the system answered.
nonisolated struct ConversationLine: Identifiable, Sendable, Hashable {
    nonisolated enum Speaker: Sendable, Hashable { case user, system, project(UUID) }
    let id = UUID()
    var at: Date
    var speaker: Speaker
    var text: String
}

/// Waiting for the user to pick one of several matching projects.
nonisolated struct PendingClarification: Sendable, Equatable {
    var candidates: [UUID]
    var command: String
    var term: String
}

/// Composition root and UI state. Routes text commands, keeps blob states. Agent processes live in the adapters.
@MainActor
@Observable
final class AppModel {
    private(set) var projects: [Project] = []
    private(set) var blobStates: [UUID: BlobState] = [:]
    /// When each blob was last addressed — drives the instant visual reaction.
    private(set) var addressedAt: [UUID: Date] = [:]
    private(set) var conversation: [ConversationLine] = []
    private(set) var clarification: PendingClarification?
    var expandedProjectId: UUID?
    private(set) var storageError: String?
    private(set) var syncStatus: CloudSync.Status = .disabled("не запущен")

    var reduceMotion: Bool { didSet { defaults.set(reduceMotion, forKey: "reduceMotion") } }
    var soundsEnabled: Bool { didSet { defaults.set(soundsEnabled, forKey: "soundsEnabled") } }

    let orchestrator: TaskOrchestrator
    let voice: VoiceSession

    @ObservationIgnored private let projectStore: ProjectStore
    @ObservationIgnored private let router = ProjectRouter()
    @ObservationIgnored private var context: AddressContext?
    @ObservationIgnored private var settleTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var syncEngine: SyncEngine?
    /// How long an addressed blob stays "listening" without a task.
    @ObservationIgnored var settleDelay: Duration = .seconds(2.5)

    init(projectStore: ProjectStore, taskStore: TaskStore, registry: AgentRegistry,
         voice: VoiceSession = UnavailableVoiceSession(), defaults: UserDefaults = .standard) {
        self.projectStore = projectStore
        self.voice = voice
        self.defaults = defaults
        self.reduceMotion = defaults.bool(forKey: "reduceMotion")
        self.soundsEnabled = defaults.object(forKey: "soundsEnabled") as? Bool ?? true
        self.orchestrator = TaskOrchestrator(store: taskStore, registry: registry)
        orchestrator.projectLookup = { [weak self] id in self?.projects.first { $0.id == id } }
        orchestrator.onBlobEvent = { [weak self] id, event in self?.apply(event, to: id) }
        orchestrator.onError = { [weak self] message in self?.storageError = message }
    }

    /// Opens the database on disk, starts sync when iCloud is configured, restores state.
    static func live() -> AppModel {
        let registry = AgentRegistry([MockAgentAdapter(), ACPAgentAdapter(.codex), ACPAgentAdapter(.claude)])
        // Agent processes are children of the app: stop them on quit so none is left behind.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: nil) { _ in ACPProcessRegistry.shared.terminateAll() }
        do {
            let database = try AppDatabase.open()
            let store = DatabaseStore(database: database)
            let model = AppModel(projectStore: store, taskStore: store, registry: registry)
            let (engine, status) = CloudSync.makeEngine(for: database)
            model.syncEngine = engine
            model.syncStatus = status
            model.load(seedIfEmpty: true)
            return model
        } catch {
            let store = try! DatabaseStore.inMemory()
            let model = AppModel(projectStore: store, taskStore: store, registry: registry)
            model.storageError = "База недоступна, данные не сохранятся: \(error.localizedDescription)"
            model.load(seedIfEmpty: true)
            return model
        }
    }

    func load(seedIfEmpty: Bool) {
        do {
            projects = try projectStore.loadProjects()
            if projects.isEmpty, seedIfEmpty, !defaults.bool(forKey: "didSeedProjects") {
                for project in Self.seedProjects() { try projectStore.upsert(project) }
                defaults.set(true, forKey: "didSeedProjects")
                projects = try projectStore.loadProjects()
            }
        } catch {
            storageError = "Не удалось загрузить проекты: \(error.localizedDescription)"
        }
        orchestrator.restore()
        for project in projects {
            blobStates[project.id] = restoredState(for: project.id)
        }
    }

    static func seedProjects() -> [Project] {
        [
            Project(name: "LEDFIT", color: .blue, aliases: ["ледфит", "лед фит"], sortIndex: 0),
            Project(name: "Портфолио", color: .red, aliases: ["сайт"], sortIndex: 1),
            Project(name: "Бот", color: .green, aliases: ["телеграм бот"], sortIndex: 2),
            Project(name: "Блог", color: .yellow, aliases: [], sortIndex: 3),
            Project(name: "Лендинг", color: .purple, aliases: ["промо"], sortIndex: 4),
        ]
    }

    // MARK: Projects

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    func blobState(_ id: UUID) -> BlobState { blobStates[id] ?? .idle }

    func save(_ project: Project) {
        var project = project
        project.updatedAt = Date()
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            project.sortIndex = (projects.map(\.sortIndex).max() ?? -1) + 1
            projects.append(project)
            blobStates[project.id] = .idle
        }
        do { try projectStore.upsert(project) } catch {
            storageError = "Не удалось сохранить проект: \(error.localizedDescription)"
        }
    }

    func delete(_ projectId: UUID) {
        orchestrator.cancel(projectId: projectId)
        projects.removeAll { $0.id == projectId }
        blobStates[projectId] = nil
        if expandedProjectId == projectId { expandedProjectId = nil }
        do { try projectStore.deleteProject(id: projectId) } catch {
            storageError = "Не удалось удалить проект: \(error.localizedDescription)"
        }
    }

    /// Names, aliases and colors that would make addressing ambiguous.
    func conflicts(for project: Project) -> [String] {
        var result: [String] = []
        let terms = Set(([project.name] + project.aliases).map(TextNormalizer.normalizePhrase).filter { !$0.isEmpty })
        for other in projects where other.id != project.id {
            let otherTerms = Set(([other.name] + other.aliases).map(TextNormalizer.normalizePhrase))
            for term in terms.intersection(otherTerms) { result.append("«\(term)» уже используется в «\(other.name)»") }
            if other.color == project.color {
                result.append("Цвет «\(project.color.displayName)» уже у «\(other.name)» — по цвету будет переспрашивать")
            }
        }
        return result
    }

    // MARK: Commands

    /// Entry point for text commands (and later, for delegated voice commands).
    func handleCommand(_ text: String, utteranceId: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        say(.user, text)

        // An answer to a clarification question: "синий" or the project's name.
        if let pending = clarification {
            let candidates = projects.filter { pending.candidates.contains($0.id) }
            switch router.route(text, projects: candidates) {
            case .routed(let id, let rest, _):
                clarification = nil
                execute(projectId: id, command: rest.isEmpty ? pending.command : rest, utteranceId: utteranceId)
                return
            case .ambiguous:
                // The answer did not narrow it down (e.g. the same color again): keep the question and the command.
                let names = pending.candidates.compactMap { project($0)?.name }.joined(separator: " или ")
                say(.system, "Всё ещё не ясно: \(names)? Назовите проект по имени")
                return
            default:
                break
            }
        }

        switch router.route(text, projects: projects, context: context) {
        case .empty:
            return
        case .unaddressed:
            say(.system, "Не понял, к какому проекту это. Начните с имени или цвета: «Синий, …»")
        case .ambiguous(let candidates, let command, let term):
            clarification = PendingClarification(candidates: candidates, command: command, term: term)
            let names = candidates.compactMap { project($0)?.name }.joined(separator: " или ")
            say(.system, "«\(term)» — это \(names)?")
        case .routed(let id, let command, _):
            clarification = nil
            execute(projectId: id, command: command, utteranceId: utteranceId)
        }
    }

    func resolveClarification(with projectId: UUID) {
        guard let pending = clarification, pending.candidates.contains(projectId) else { return }
        clarification = nil
        execute(projectId: projectId, command: pending.command, utteranceId: nil)
    }

    func dismissClarification() { clarification = nil }

    private func execute(projectId: UUID, command: String, utteranceId: String?) {
        guard let project = project(projectId) else { return }
        context = AddressContext(projectId: projectId, at: Date())
        address(projectId)

        switch CommandInterpreter.interpret(command) {
        case .attention:
            say(.project(projectId), "Слушаю")
        case .instruct(let instruction):
            report(projectId, orchestrator.submit(projectId: projectId, instruction: instruction, utteranceId: utteranceId))
        case .refine(let refinement):
            report(projectId, orchestrator.refine(projectId: projectId, text: refinement, utteranceId: utteranceId))
        case .cancelTask:
            if orchestrator.cancel(projectId: projectId) != nil {
                say(.project(projectId), "Останавливаю задачу")
            } else {
                say(.project(projectId), "Сейчас нечего останавливать")
            }
        case .stopSpeaking:
            voice.stopSpeaking()
            say(.project(projectId), "Молчу. Работа продолжается")
        case .showResult:
            open(projectId)
        case .collapse:
            if expandedProjectId == projectId { expandedProjectId = nil }
        case .status:
            say(.project(projectId), statusText(for: project))
        }
    }

    private func report(_ projectId: UUID, _ outcome: SubmitOutcome) {
        switch outcome {
        case .started:
            acknowledge(projectId)
            say(.project(projectId), Self.startedMessage(for: project(projectId)?.agentKind ?? .mock))
        case .queued:
            acknowledge(projectId)
            say(.project(projectId), "Принял. Поставил в очередь после текущей задачи")
        case .refined(_, let revision):
            acknowledge(projectId)
            say(.project(projectId), "Учёл уточнение (ревизия \(revision))")
        case .duplicate:
            say(.project(projectId), "Эта команда уже принята")
        case .rejected(let reason):
            say(.project(projectId), reason)
            apply(.settle, to: projectId)
        }
    }

    static func startedMessage(for kind: AgentKind) -> String {
        switch kind {
        case .mock: "Принял, начинаю (mock-агент, тестовый режим)"
        case .codex, .claude: "Принял, передал \(kind.displayName)"
        case .none: "Принял"
        }
    }

    func statusText(for project: Project) -> String {
        guard let task = orchestrator.latestTask(for: project.id) else { return "Задач пока не было" }
        switch task.status {
        case .running: return "Работаю над «\(task.instruction)» (ревизия \(task.revision))"
        case .needsApproval: return "Жду разрешения для «\(task.instruction)»"
        case .queued: return "«\(task.instruction)» в очереди"
        case .completed: return "Готово: «\(task.instruction)». Скажите «покажи результат»"
        case .failed: return "Ошибка в «\(task.instruction)»: \(task.error ?? "без описания")"
        case .cancelled: return "Последняя задача отменена"
        case .draft: return "Черновик задачи"
        }
    }

    // MARK: Blob states

    func open(_ projectId: UUID) {
        expandedProjectId = projectId
        apply(.resultOpened, to: projectId)
    }

    func collapse() { expandedProjectId = nil }

    private func address(_ projectId: UUID) {
        addressedAt[projectId] = Date()
        apply(.addressed, to: projectId)
        if soundsEnabled { NSSound(named: "Pop")?.play() }
        scheduleSettle(projectId)
    }

    private func acknowledge(_ projectId: UUID) {
        apply(.acknowledged, to: projectId)
        scheduleSettle(projectId)
    }

    private func scheduleSettle(_ projectId: UUID) {
        settleTasks[projectId]?.cancel()
        let delay = settleDelay
        settleTasks[projectId] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.apply(.settle, to: projectId)
        }
    }

    func apply(_ event: BlobEvent, to projectId: UUID) {
        blobStates[projectId] = BlobStateMachine.reduce(blobState(projectId), event)
        switch event {
        case .taskCompleted: say(.project(projectId), "Готово. Скажите «покажи результат»")
        case .taskFailed: say(.project(projectId), "Задача завершилась ошибкой")
        case .approvalRequested: say(.project(projectId), "Нужно ваше разрешение")
        default: break
        }
    }

    private func restoredState(for projectId: UUID) -> BlobState {
        switch orchestrator.activeTask(for: projectId)?.status ?? orchestrator.latestTask(for: projectId)?.status {
        case .running, .queued: .working
        case .needsApproval: .needsApproval
        default: .idle
        }
    }

    private func say(_ speaker: ConversationLine.Speaker, _ text: String) {
        conversation.append(ConversationLine(at: Date(), speaker: speaker, text: text))
        if conversation.count > 200 { conversation.removeFirst(conversation.count - 200) }
    }
}
