import AppKit
import Foundation
import Observation
import os
import SQLiteData

nonisolated let commandLog = Logger(subsystem: AppIdentity.logSubsystem, category: "commands")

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
    /// What to do once the project is known.
    var intent: CommandIntent
}

/// The app asked which conversation of a project was meant (D46): the command waits for the answer.
nonisolated struct PendingConversationChoice: Sendable, Equatable {
    var projectId: UUID
    var intent: CommandIntent
    var utteranceId: String?
    var options: [ConversationTarget]
    var asked: String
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
    /// Lives for one utterance: the next one either answers it or is a command of its own.
    private(set) var conversationChoice: PendingConversationChoice?
    /// The project the user is talking to directly by voice (D50).
    private(set) var directLine: DirectLine?
    var expandedProjectId: UUID?
    private(set) var storageError: String?
    private(set) var syncStatus: CloudSync.Status = .disabled(String(localized: "not started"))

    var reduceMotion: Bool { didSet { defaults.set(reduceMotion, forKey: "reduceMotion") } }
    var soundsEnabled: Bool { didSet { defaults.set(soundsEnabled, forKey: "soundsEnabled") } }

    let orchestrator: TaskOrchestrator
    let voice: VoiceSession

    /// Commands being parsed right now (shown as "…" in the UI).
    private(set) var parsingCount = 0

    @ObservationIgnored private let projectStore: ProjectStore
    @ObservationIgnored private let parser: any CommandParser
    @ObservationIgnored private var context: AddressContext?
    @ObservationIgnored private var settleTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var syncEngine: SyncEngine?
    /// How long an addressed blob stays "listening" without a task.
    @ObservationIgnored var settleDelay: Duration = .seconds(2.5)
    /// The voice request (delegation id) that last addressed each project: its results are reported under it.
    @ObservationIgnored private var voiceRequests: [UUID: String] = [:]
    /// Where the blobs are on screen right now: centers as fractions of the screen (0…1 from the left and from the
    /// top), for "top left, …" (D30).
    /// Floating windows take precedence over the main window's canvas.
    @ObservationIgnored var floatingPositions: (() -> [UUID: CGPoint])?
    @ObservationIgnored var canvasPositions: (() -> [UUID: CGPoint])?
    /// A blob was just created (menu, text or voice): the UI shows it and its quick setup (D31).
    @ObservationIgnored var onBlobCreated: ((UUID) -> Void)?
    /// Set while a command asked the voice to be quiet: the answer is then not spoken.
    @ObservationIgnored private var silenced = false
    /// Tells whom the words said on a direct line are for; nil: there are no direct lines.
    @ObservationIgnored private let directLineGate: (any DirectLineGate)?
    /// How long both sides may be silent before a direct line closes. The agent's work doesn't count as silence.
    @ObservationIgnored var directLineTimeout: Duration = .seconds(120)
    @ObservationIgnored private var directLineTimer: Task<Void, Never>?
    /// Voice requests whose words went to the agent on a direct line: nothing to say until it answers.
    @ObservationIgnored private var sentDirectly: Set<String> = []
    /// Answers being told on a direct line while their agents still work, by task.
    @ObservationIgnored private var spokenAnswers: [UUID: SpokenAnswer] = [:]
    /// What the voice model was last told each project is busy with.
    @ObservationIgnored private var notedStates: [UUID: (event: VoiceEvent, at: ContinuousClock.Instant)] = [:]
    /// The steps of an agent at work are told to the voice model no more often than this.
    @ObservationIgnored var progressNoteInterval: Duration = .seconds(10)
    /// Task updates that came while the voice was off: told when it is on again.
    @ObservationIgnored private(set) var unspokenUpdates: [VoiceEvent] = []
    /// The editable prompts (D38): a person's version from the database, else the built-in text.
    @ObservationIgnored let prompts: PromptLibrary
    /// What happened to edited prompts when the built-in texts changed with an update (shown in settings).
    var promptUpdates: [PromptKind: PromptLibrary.UpdateOutcome] = [:]
    /// Keychain values of the projects' MCP servers (D35).
    @ObservationIgnored var mcpSecrets: any MCPSecrets = KeychainMCPSecrets.shared

    init(projectStore: ProjectStore, taskStore: TaskStore, registry: AgentRegistry, parser: any CommandParser,
         workspaces: (any TaskWorkspaces)? = nil,
         voice: VoiceSession = UnavailableVoiceSession(), defaults: UserDefaults = .standard,
         prompts: PromptLibrary = PromptLibrary(), directLineGate: (any DirectLineGate)? = nil) {
        self.projectStore = projectStore
        self.prompts = prompts
        self.parser = parser
        self.directLineGate = directLineGate
        self.voice = voice
        self.defaults = defaults
        self.reduceMotion = defaults.bool(forKey: "reduceMotion")
        self.soundsEnabled = defaults.object(forKey: "soundsEnabled") as? Bool ?? true
        self.orchestrator = TaskOrchestrator(store: taskStore, registry: registry, workspaces: workspaces)
        orchestrator.projectLookup = { [weak self] id in self?.projects.first { $0.id == id } }
        orchestrator.onBlobEvent = { [weak self] id, event in self?.apply(event, to: id) }
        orchestrator.onAgentWords = { [weak self] task, words, ends in self?.tellAloud(task, words, ends: ends) }
        orchestrator.onProgress = { [weak self] in self?.noteProgress($0) }
        orchestrator.onError = { [weak self] message in self?.storageError = message }
        voice.delegate = self
    }

    /// Opens the database on disk, starts sync when iCloud is configured, restores state.
    static func live(voice: VoiceSession, parser: any CommandParser, prompts: PromptLibrary,
                     directLineGate: any DirectLineGate) -> AppModel {
        let registry = AgentRegistry([MockAgentAdapter(), ACPAgentAdapter(.codex), ACPAgentAdapter(.claude)])
        // Agent processes are children of the app: stop them on quit so none is left behind.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: nil) { _ in ACPProcessRegistry.shared.terminateAll() }
        do {
            let database = try AppDatabase.open()
            let store = DatabaseStore(database: database)
            prompts.attach(store)
            let model = AppModel(projectStore: store, taskStore: store, registry: registry, parser: parser,
                                 workspaces: GitWorktrees(), voice: voice, prompts: prompts,
                                 directLineGate: directLineGate)
            model.promptUpdates = prompts.applyBuiltInUpdates()
            let (engine, status) = CloudSync.makeEngine(for: database)
            model.syncEngine = engine
            model.syncStatus = status
            model.load(seedIfEmpty: true)
            return model
        } catch {
            let store = try! DatabaseStore.inMemory()
            prompts.attach(store)
            let model = AppModel(projectStore: store, taskStore: store, registry: registry, parser: parser,
                                 workspaces: GitWorktrees(), voice: voice, prompts: prompts,
                                 directLineGate: directLineGate)
            model.storageError = String(localized: "The database is unavailable, data won't be saved: \(error.localizedDescription)")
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
            storageError = String(localized: "Couldn't load the projects: \(error.localizedDescription)")
        }
        orchestrator.restore()
        for project in projects {
            blobStates[project.id] = restoredState(for: project.id)
        }
    }

    static func seedProjects() -> [Project] {
        [
            Project(name: "Lantern", color: .blue, sortIndex: 0),
            Project(name: "Portfolio", color: .red, aliases: ["site"], sortIndex: 1),
            Project(name: "Bot", color: .green, aliases: ["telegram bot"], sortIndex: 2),
            Project(name: "Blog", color: .yellow, aliases: [], sortIndex: 3),
            Project(name: "Landing", color: .purple, aliases: ["promo"], sortIndex: 4),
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
            storageError = String(localized: "Couldn't save the project: \(error.localizedDescription)")
        }
        voice.note(projectListNote(), delegationId: nil)
    }

    /// "Always allow" on an approval card: the rule goes into the project, the request is answered, and other
    /// waiting requests of the project that the rule now covers are answered too (D36).
    func allowAlways(taskId: UUID, scope: ApprovalRules.Scope) {
        guard let task = orchestrator.tasks[taskId], var project = project(task.projectId) else { return }
        project.settings.approvals.add(scope)
        save(project)
        let agentRemembers = orchestrator.pendingApprovals[taskId]?.canAlwaysAllow == true
        orchestrator.respondToApproval(taskId: taskId, decision: agentRemembers ? .approveAlways : .approve)
        orchestrator.applyApprovalRules(projectId: project.id)
    }

    /// Writes the MCP values typed in the project editor (`typed[server][name]`) and removes the Keychain items of
    /// servers and secret names the project no longer has.
    func updateMCPSecrets(project: Project, previous: [MCPServerDefinition], typed: [String: [String: String]]) {
        let kept = Set(project.settings.mcpServers.flatMap { server in server.secrets.map { "\(server.id)/\($0)" } })
        do {
            for server in previous {
                for name in server.secrets where !kept.contains("\(server.id)/\(name)") {
                    try mcpSecrets.setValue(nil, project: project.id, server: server.id, name: name)
                }
            }
            for server in project.settings.mcpServers {
                for name in server.secrets {
                    if let value = typed[server.id]?[name], !value.isEmpty {
                        try mcpSecrets.setValue(value, project: project.id, server: server.id, name: name)
                    }
                }
            }
        } catch {
            storageError = String(localized: "Couldn't save the MCP key: \(error.localizedDescription)")
        }
    }

    func delete(_ projectId: UUID) {
        if let project = projects.first(where: { $0.id == projectId }) {
            var emptied = project
            emptied.settings.mcpServers = []
            updateMCPSecrets(project: emptied, previous: project.settings.mcpServers, typed: [:])
        }
        orchestrator.cancel(projectId: projectId)
        if directLine?.projectId == projectId { closeDirectLine() }
        projects.removeAll { $0.id == projectId }
        blobStates[projectId] = nil
        if expandedProjectId == projectId { expandedProjectId = nil }
        do { try projectStore.deleteProject(id: projectId) } catch {
            storageError = String(localized: "Couldn't delete the project: \(error.localizedDescription)")
        }
        voiceRequests[projectId] = nil
        voice.note(projectListNote(), delegationId: nil)
    }

    // MARK: New blobs (D31)

    /// Creates a project as a blob right away: a free color and the color as its temporary name.
    /// The agent is the one of the latest project with a real agent, else the mock. Worktrees are on.
    @discardableResult
    func createBlob(named name: String? = nil) -> Project {
        let color = Self.freshColor(used: projects.map(\.color))
        let taken = Set(projects.map { TextNormalizer.normalizePhrase($0.name) })
        var autoName = color.displayName
        var n = 2
        while taken.contains(TextNormalizer.normalizePhrase(autoName)) {
            autoName = "\(color.displayName) \(n)"
            n += 1
        }
        let agent = projects.filter(\.agentKind.isRealAgent).max { $0.createdAt < $1.createdAt }?.agentKind ?? .mock
        let given = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let project = Project(name: given.isEmpty ? autoName : given, color: color, agentKind: agent,
                              settings: ProjectSettings(worktreePerTask: true))
        save(project)
        onBlobCreated?(project.id)
        return project
    }

    /// The first palette color no blob has; when all are taken, the least used one.
    static func freshColor(used: [BlobColor]) -> BlobColor {
        let counts = Dictionary(used.map { ($0, 1) }, uniquingKeysWith: +)
        return BlobColor.allCases.min { counts[$0, default: 0] < counts[$1, default: 0] } ?? .blue
    }

    /// Whether the name is still the one the blob got from its color ("Orange", "Orange 2"), in any of the app's
    /// languages: the blob may have been named before the language changed.
    static func hasTemporaryName(_ project: Project) -> Bool {
        project.color.namesInAllLanguages.contains { base in
            guard project.name.hasPrefix(base) else { return false }
            let rest = project.name.dropFirst(base.count)
            return rest.isEmpty || (rest.first == " " && Int(rest.dropFirst()) != nil)
        }
    }

    /// A folder dropped on a blob: the main folder if there is none yet, otherwise a linked one. A blob with
    /// a temporary name takes the folder's name.
    func addFolder(_ url: URL, to projectId: UUID) {
        guard var project = project(projectId) else { return }
        let url = url.standardizedFileURL
        guard !project.folders.contains(where: { $0.standardizedFileURL == url }) else {
            say(.project(projectId), String(localized: "This folder is already in the project"))
            return
        }
        if project.rootURL == nil {
            project.rootURL = url
            if Self.hasTemporaryName(project) { project.name = url.lastPathComponent }
            save(project)
            say(.project(projectId), String(localized: "Working in the folder “\(url.lastPathComponent)”"))
        } else {
            project.folders.append(url)
            save(project)
            say(.project(projectId), String(localized: "Linked folder “\(url.lastPathComponent)” added"))
        }
    }

    private func projectListNote() -> VoiceEvent {
        var event = VoiceEvent(.projectsChanged)
        let language = VoiceLanguage.current(defaults)
        event.projects = projects.map { .init(name: $0.name, color: $0.color.name(inLanguage: language).lowercased()) }
        return event
    }

    /// Names, aliases and colors that would make addressing ambiguous.
    func conflicts(for project: Project) -> [String] {
        var result: [String] = []
        let terms = Set(([project.name] + project.aliases).map(TextNormalizer.normalizePhrase).filter { !$0.isEmpty })
        for other in projects where other.id != project.id {
            let otherTerms = Set(([other.name] + other.aliases).map(TextNormalizer.normalizePhrase))
            for term in terms.intersection(otherTerms) { result.append(String(localized: "“\(term)” is already used by “\(other.name)”")) }
            if other.color == project.color {
                result.append(String(localized: "“\(other.name)” is \(project.color.displayName.lowercased()) too, so addressing by color will ask which one"))
            }
        }
        return result
    }

    // MARK: Commands

    /// Typed commands: parsed in the background, the field is free at once.
    func submitCommand(_ text: String) {
        Task { await handleCommand(text) }
    }

    /// Entry point for typed and delegated voice commands. The parser (an LLM, D32) decides who is addressed and
    /// what to do; this only checks the answer against the real projects and acts on it.
    func handleCommand(_ text: String, utteranceId: String? = nil) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let scene = commandScene()
        say(.user, text)
        parsingCount += 1
        defer { parsingCount -= 1 }
        if let utteranceId, await handledOnDirectLine(text, utteranceId: utteranceId, scene: scene) { return }
        let parsed: ParsedCommand
        let pendingChoice = conversationChoice
        conversationChoice = nil
        do {
            let isCallPossible = utteranceId?.hasPrefix(Self.voicePrefix) == true && pendingChoice == nil && clarification == nil
            switch try await understand(text, scene: scene, isCallPossible: isCallPossible) {
            case .call(let id):
                commandLog.notice("called «\(text, privacy: .public)» → \(self.project(id)?.name ?? "-", privacy: .public)")
                execute(projectId: id, intent: .attention, utteranceId: utteranceId)
                return
            case .command(let command):
                parsed = command
            }
        } catch {
            say(.system, String(localized: "Couldn't parse the command: \(error.localizedDescription)"))
            return
        }
        let names = parsed.projectIds.compactMap { project($0)?.name }.joined(separator: ", ")
        commandLog.notice("parsed «\(text, privacy: .public)» → \(String(describing: parsed.intent), privacy: .public) [\(names, privacy: .public)]")
        if let decision = parsed.decision {
            let options = decision.options.map { "\($0.target)=\(String(format: "%.2f", $0.probability))" }.joined(separator: " ")
            // `differs`: the parser alone would have gone elsewhere — what to look at in real sessions (D46).
            let differs = decision.best.map { sameConversation($0, decision.parserTarget, projectId: parsed.projectIds.first) } == false
            commandLog.notice("conversation\(differs ? " differs" : "", privacy: .public): parser \(String(describing: decision.parserTarget), privacy: .public), decision \(options, privacy: .public)\(decision.asked ? " → ask" : "", privacy: .public)")
        }
        if parsed.answersConversationQuestion, let pending = pendingChoice, parsed.projectIds == [pending.projectId] {
            execute(projectId: pending.projectId, intent: pending.intent, utteranceId: pending.utteranceId,
                    conversation: parsed.conversation)
            return
        }
        perform(parsed, utteranceId: utteranceId)
    }

    private nonisolated enum Understood: Sendable {
        case call(UUID)
        case command(ParsedCommand)
    }

    /// The parser's answer, or just the project the words call: a closed question tells that sooner, and a call is
    /// what a talk on a direct line begins with. Both are asked at once, so nothing waits for the other.
    private func understand(_ text: String, scene: CommandScene, isCallPossible: Bool) async throws -> Understood {
        let parser = parser
        guard isCallPossible, let directLineGate, DirectLineSettings.isOn(defaults) else {
            return .command(try await parser.parse(text, scene: scene))
        }
        return try await withThrowingTaskGroup(of: Understood?.self) { group in
            group.addTask { .command(try await parser.parse(text, scene: scene)) }
            group.addTask {
                // Without an answer the parser's one is as good.
                guard let id = try? await directLineGate.calledProject(in: text, scene: scene) else { return nil }
                return .call(id)
            }
            defer { group.cancelAll() }
            while let first = try await group.next() {
                if let first { return first }
            }
            throw CancellationError()
        }
    }

    // MARK: Direct line (D50)

    /// Words said while a direct line is open: the agent gets them as they are, unless they are not for it.
    /// False: a command for the parser, as without a line.
    private func handledOnDirectLine(_ text: String, utteranceId: String, scene: CommandScene) async -> Bool {
        guard let line = directLine, let directLineGate, utteranceId.hasPrefix(Self.voicePrefix) else { return false }
        guard DirectLineSettings.isOn(defaults) else {
            closeDirectLine()
            return false
        }
        // The app has just asked the user something: the parser knows the question.
        guard clarification == nil, conversationChoice == nil else { return false }
        // The user is talking: the line must not close while the model thinks.
        directLineTimer?.cancel()
        defer { keepDirectLine() }
        let addressee: DirectLineAddressee
        do {
            addressee = try await directLineGate.addressee(of: text, line: line, scene: scene)
        } catch {
            commandLog.error("direct line: the choice failed, the parser takes over: \(error.localizedDescription, privacy: .public)")
            return false
        }
        commandLog.notice("direct line «\(text, privacy: .public)» → \(addressee.rawValue, privacy: .public)")
        // Another phrase may have closed or moved the line meanwhile.
        guard directLine?.projectId == line.projectId else { return false }
        switch addressee {
        case .partner:
            let conversation: ConversationTarget = directLine?.conversationId.map { .existing($0) } ?? .latest
            // An agent at work hears the words right away if it can; otherwise they wait for their turn.
            let joins = orchestrator.canSteer(projectId: line.projectId, conversation: conversation)
            execute(projectId: line.projectId, intent: joins ? .refine(text) : .instruct(text), utteranceId: utteranceId,
                    conversation: conversation)
            return true
        case .end:
            closeDirectLine()
            say(.project(line.projectId), String(localized: "Okay, call me if you need me"))
            return true
        case .app:
            return false
        }
    }

    /// Opens the line to the project the user has just addressed by voice, or moves it there.
    private func openDirectLine(_ projectId: UUID, conversation: ConversationTarget) {
        guard directLineGate != nil, DirectLineSettings.isOn(defaults), let project = project(projectId) else { return }
        let conversationId: UUID? = switch conversation {
        case .existing(let id): id
        case .latest: orchestrator.latestConversationId(for: projectId)
        case .new: nil
        }
        if directLine?.projectId != projectId {
            voice.note(VoiceEvent(.directLineOpened, project: project, language: VoiceLanguage.current(defaults)))
        }
        directLine = DirectLine(projectId: projectId, conversationId: conversationId)
        keepDirectLine()
    }

    private func closeDirectLine() {
        directLineTimer?.cancel()
        directLineTimer = nil
        guard let line = directLine else { return }
        directLine = nil
        voice.note(VoiceEvent(.directLineClosed, project: project(line.projectId), language: VoiceLanguage.current(defaults)))
    }

    /// Someone has just spoken: the silence is counted anew. While the agent works the line stays open, and the end
    /// of the work starts the count.
    private func keepDirectLine() {
        directLineTimer?.cancel()
        guard directLine != nil else { return }
        let timeout = directLineTimeout
        directLineTimer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, let line = self.directLine else { return }
            guard !self.orchestrator.conversations(for: line.projectId).contains(where: \.hasWork) else { return }
            self.closeDirectLine()
        }
    }

    /// The next words of the project on the line: said at once, without waiting for the end of its work.
    private func tellAloud(_ task: AgentTask, _ words: String, ends: Bool) {
        guard isOnDirectLine(task), voice.state.isActive, let project = project(task.projectId),
              let piece = spokenAnswers[task.id, default: SpokenAnswer()].add(words, ends: ends) else { return }
        var event = VoiceEvent(.projectSays, project: project, language: VoiceLanguage.current(defaults))
        event.direct = true
        event.text = piece
        voice.say(event, delegationId: voiceRequests[task.projectId])
    }

    /// Whether the task belongs to the conversation the user is in right now.
    private func isOnDirectLine(_ task: AgentTask) -> Bool {
        guard let line = directLine, line.projectId == task.projectId else { return false }
        return line.conversationId == nil || line.conversationId == task.conversationId
    }

    private func perform(_ parsed: ParsedCommand, utteranceId: String?) {
        let ids = parsed.projectIds.filter { project($0) != nil }
        switch parsed.intent {
        case .newBlob(let name):
            clarification = nil
            let created = createBlob(named: name)
            say(.project(created.id), Self.hasTemporaryName(created)
                ? String(localized: "I'm a new blob, “\(created.name)”. Drop a project folder on me")
                : String(localized: "I'm “\(created.name)”. Drop a project folder on me"))
            return
        case .stopSpeaking where ids.count != 1:
            // "Be quiet" on its own is for the voice, whoever is talking. It never cancels a task.
            silenceVoice()
            say(.system, String(localized: "Okay, I'll be quiet. The work goes on"))
            return
        case .unclear:
            let question = parsed.question ?? String(localized: "Sorry, I didn't catch what to do")
            // Whom the user has turned to is clear, only not what for: the blob asks itself, and the answer is said to it.
            if ids.count == 1, let utteranceId, utteranceId.hasPrefix(Self.voicePrefix), directLineGate != nil,
               DirectLineSettings.isOn(defaults) {
                clarification = nil
                execute(projectId: ids[0], intent: .unclear, utteranceId: utteranceId, conversation: parsed.conversation,
                        question: question)
            } else {
                say(.system, question)
            }
            return
        default:
            break
        }

        if ids.count > 1 {
            // Several projects fit: ask, never pick one. A bare answer keeps the command that waits.
            let intent = parsed.intent == .attention ? (clarification?.intent ?? .attention) : parsed.intent
            clarification = PendingClarification(candidates: ids, intent: intent)
            let names = ids.compactMap { project($0)?.name }.formatted(.list(type: .or))
            say(.system, parsed.question ?? String(localized: "Is it \(names)?"))
            return
        }
        guard let id = ids.first else {
            say(.system, parsed.question
                ?? String(localized: "Which project is this for? Say its name, its color or where it is on the screen"))
            return
        }
        var intent = parsed.intent
        if intent == .attention, let pending = clarification, pending.candidates.contains(id) { intent = pending.intent }
        clarification = nil
        if parsed.conversationOptions.count > 1 {
            askConversation(projectId: id, intent: intent, utteranceId: utteranceId, options: parsed.conversationOptions)
            return
        }
        execute(projectId: id, intent: intent, utteranceId: utteranceId, conversation: parsed.conversation)
    }

    /// "Be quiet": what the agents go on saying while they work isn't told aloud either.
    private func silenceVoice() {
        voice.stopSpeaking()
        silenced = true
        for id in spokenAnswers.keys { spokenAnswers[id]?.mute() }
    }

    /// Whether two targets lead to the same conversation (`latest` is the project's latest one).
    private func sameConversation(_ a: ConversationTarget, _ b: ConversationTarget, projectId: UUID?) -> Bool {
        func resolved(_ target: ConversationTarget) -> UUID? {
            switch target {
            case .new: nil
            case .latest: projectId.flatMap { orchestrator.latestConversationId(for: $0) }
            case .existing(let id): id
            }
        }
        return resolved(a) == resolved(b)
    }

    /// Two conversations are equally likely (D46): ask which one, and keep the command until the answer.
    private func askConversation(projectId: UUID, intent: CommandIntent, utteranceId: String?,
                                 options: [ConversationTarget]) {
        let names = options.map { target -> String in
            switch target {
            case .existing(let id): String(localized: "“\(orchestrator.conversation(id)?.title ?? "")”")
            case .new, .latest: String(localized: "a new conversation")
            }
        }
        let asked = String(localized: "Is it about \(names.formatted(.list(type: .or)))?")
        context = AddressContext(projectId: projectId, at: Date())
        conversationChoice = PendingConversationChoice(projectId: projectId, intent: intent, utteranceId: utteranceId,
                                                       options: options, asked: asked)
        say(.project(projectId), asked)
    }

    func blobPositions() -> [UUID: CGPoint] {
        (floatingPositions ?? canvasPositions)?() ?? [:]
    }

    func resolveClarification(with projectId: UUID) {
        guard let pending = clarification, pending.candidates.contains(projectId) else { return }
        clarification = nil
        execute(projectId: projectId, intent: pending.intent, utteranceId: nil)
    }

    func dismissClarification() { clarification = nil }

    /// What the parser is told about the screen and the conversation.
    func commandScene(now: Date = Date()) -> CommandScene {
        let positions = blobPositions()
        let blobs = projects.sorted { $0.sortIndex < $1.sortIndex }.map { project -> CommandScene.Blob in
            let task = orchestrator.latestTask(for: project.id)
            return CommandScene.Blob(id: project.id, name: project.name, aliases: project.aliases, color: project.color,
                                     position: positions[project.id],
                                     lastTask: task.map { VoicePrompt.clip($0.instruction, 100) },
                                     lastTaskStatus: task?.status.rawValue,
                                     conversations: orchestrator.conversations(for: project.id).suffix(6).map {
                                         CommandScene.ConversationInfo(
                                             id: $0.id, title: $0.title,
                                             status: $0.latest?.status.rawValue ?? "",
                                             running: $0.active != nil,
                                             agentAnswer: $0.latest.flatMap(Self.agentAnswer),
                                             lastTask: $0.tasks.count > 1 ? $0.latest.map { VoicePrompt.clip($0.instruction, 100) } : nil,
                                             waitingFor: $0.active.flatMap { orchestrator.pendingApprovals[$0.id]?.summary })
                                     },
                                     agentAnswer: task.flatMap(Self.agentAnswer))
        }
        let last = context.flatMap { ctx -> (id: UUID, secondsAgo: Int)? in
            let ago = Int(now.timeIntervalSince(ctx.at))
            return ago <= 600 ? (ctx.projectId, ago) : nil
        }
        let recent = conversation.suffix(6).map { line -> CommandScene.Line in
            switch line.speaker {
            case .user: CommandScene.Line(speaker: "user", text: line.text)
            case .system: CommandScene.Line(speaker: "app", text: line.text)
            case .project(let id): CommandScene.Line(speaker: project(id)?.name ?? "project", text: line.text)
            }
        }
        var scene = CommandScene(blobs: blobs, lastAddressed: last,
                                 clarification: clarification.map { ($0.candidates, Self.describe($0.intent)) },
                                 recent: recent, userLanguage: VoiceLanguage.current(defaults))
        scene.conversationQuestion = conversationChoice.map {
            CommandScene.ConversationQuestion(projectId: $0.projectId, options: $0.options, asked: $0.asked,
                                              command: Self.describe($0.intent))
        }
        return scene
    }

    /// A finished task's answer for the parser: whether it asks the user something is the model's call (the rules),
    /// never the code's — no looking for "?" (AGENTS.md).
    static func agentAnswer(_ task: AgentTask) -> String? {
        guard task.status == .completed, let summary = task.resultSummary else { return nil }
        let text = VoicePrompt.speakableEnds(summary, limit: 400)
        return text.isEmpty ? nil : text
    }

    /// The waiting command as data for the parser (D38): English, never localized.
    private static func describe(_ intent: CommandIntent) -> String {
        switch intent {
        case .instruct(let text): "task: \(text)"
        case .refine(let text): "refinement: \(text)"
        case .cancelTask: "cancel the task"
        case .stopSpeaking: "be quiet"
        case .showResult: "show the result"
        case .collapse: "collapse"
        case .status: "status"
        case .attention: "just called"
        case .newBlob: "new blob"
        case .unclear: "unclear"
        }
    }

    /// `question`: what the blob asks back when it isn't clear what the user wants from it.
    private func execute(projectId: UUID, intent: CommandIntent, utteranceId: String?,
                         conversation: ConversationTarget = .latest, question: String? = nil) {
        guard let project = project(projectId) else { return }
        context = AddressContext(projectId: projectId, at: Date())
        if let utteranceId, utteranceId.hasPrefix(Self.voicePrefix) {
            voiceRequests[projectId] = String(utteranceId.dropFirst(Self.voicePrefix.count))
        }
        address(projectId)
        let isVoice = utteranceId?.hasPrefix(Self.voicePrefix) == true
        if isVoice, intent != .stopSpeaking, intent != .collapse {
            let isNew = directLine?.projectId != projectId
            openDirectLine(projectId, conversation: conversation)
            // A task gets its agent ready by itself; a mere call is the moment to do it beforehand.
            if isNew, directLine != nil, orchestrator.activeTasks(for: projectId).isEmpty {
                switch intent {
                case .instruct, .refine: break
                default: orchestrator.prepare(projectId: projectId, conversation: conversation)
                }
            }
        }

        switch intent {
        case .attention, .newBlob, .unclear:
            say(.project(projectId), question ?? String(localized: "Listening"))
        case .instruct(let instruction):
            let quick = isVoice && directLine?.projectId == projectId && DirectLineSettings.isQuick(defaults)
            report(projectId, orchestrator.submit(projectId: projectId, instruction: instruction, utteranceId: utteranceId,
                                                  conversation: conversation, quick: quick),
                   utteranceId: isVoice ? utteranceId : nil)
        case .refine(let refinement):
            report(projectId, orchestrator.refine(projectId: projectId, text: refinement, utteranceId: utteranceId,
                                                  conversation: conversation), utteranceId: isVoice ? utteranceId : nil)
        case .cancelTask:
            if orchestrator.cancel(projectId: projectId, conversation: conversation) != nil {
                say(.project(projectId), String(localized: "Stopping the task"))
            } else {
                say(.project(projectId), String(localized: "Nothing to stop right now"))
            }
        case .stopSpeaking:
            silenceVoice()
            say(.project(projectId), String(localized: "Okay, I'll be quiet. The work goes on"))
        case .showResult:
            open(projectId)
        case .collapse:
            if expandedProjectId == projectId { expandedProjectId = nil }
        case .status:
            if case .existing(let id) = conversation, let c = orchestrator.conversation(id), let task = c.latest {
                say(.project(projectId), String(localized: "“\(c.title)”: \(statusText(task))"))
            } else {
                say(.project(projectId), statusText(for: project))
            }
        }
    }

    /// `utteranceId`: the voice request the task came from, nil for a typed one.
    private func report(_ projectId: UUID, _ outcome: SubmitOutcome, utteranceId: String?) {
        if utteranceId != nil, directLine?.projectId == projectId {
            switch outcome {
            case .started(let id), .queued(let id), .refined(let id, _):
                directLine?.conversationId = orchestrator.tasks[id]?.conversationId
            case .duplicate, .rejected: break
            }
        }
        noteState(projectId)
        switch outcome {
        case .started:
            acknowledge(projectId)
            if let utteranceId, directLine?.projectId == projectId {
                sentDirectly.insert(utteranceId)
                return
            }
            say(.project(projectId), Self.startedMessage(for: project(projectId)?.agentKind ?? .mock))
        case .queued:
            acknowledge(projectId)
            say(.project(projectId), String(localized: "Got it. It'll start after the current task"))
        case .refined(let id, let revision):
            acknowledge(projectId)
            if let utteranceId, let task = orchestrator.tasks[id], isOnDirectLine(task),
               orchestrator.canSteer(projectId: projectId, conversation: .existing(task.conversationId)) {
                spokenAnswers[id]?.userSpoke()
                sentDirectly.insert(utteranceId)
                return
            }
            say(.project(projectId), String(localized: "Got the correction (revision \(revision))"))
        case .duplicate:
            say(.project(projectId), String(localized: "Already got that one"))
        case .rejected(let reason):
            say(.project(projectId), reason)
            apply(.settle, to: projectId)
        }
    }

    static func startedMessage(for kind: AgentKind) -> String {
        switch kind {
        case .mock: String(localized: "Got it, starting (mock agent, test mode)")
        case .codex, .claude: String(localized: "Got it, handing it to \(kind.displayName)")
        case .none: String(localized: "Got it")
        }
    }

    func statusText(for project: Project) -> String {
        guard let task = orchestrator.latestTask(for: project.id) else { return String(localized: "No tasks yet") }
        // Several conversations at work: one line each.
        let busy = orchestrator.conversations(for: project.id).filter(\.hasWork)
        if busy.count > 1 {
            let lines = busy.map { conversation in
                let status = (conversation.active?.status ?? .queued).displayName
                return String(localized: "“\(conversation.title)”: \(status)")
            }
            return String(localized: "Conversations in progress: \(lines.joined(separator: "; "))")
        }
        return statusText(task)
    }

    func statusText(_ task: AgentTask) -> String {
        switch task.status {
        case .running: return String(localized: "Working on “\(task.instruction)” (revision \(task.revision))")
        case .needsApproval: return String(localized: "Waiting for permission for “\(task.instruction)”")
        case .queued: return String(localized: "“\(task.instruction)” is queued")
        case .completed: return String(localized: "Done: “\(task.instruction)”. Say “show the result”")
        case .failed:
            let error = task.error ?? String(localized: "no details")
            return String(localized: "Error in “\(task.instruction)”: \(error)")
        case .cancelled: return String(localized: "The last task was cancelled")
        case .draft: return String(localized: "Task draft")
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
        if soundsEnabled { LocalSounds.upup.play() }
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
        var next = BlobStateMachine.reduce(blobState(projectId), event)
        // Another conversation of the project is still at work: the blob keeps showing it.
        switch event {
        case .taskCompleted, .taskFailed, .taskCancelled, .approvalResolved:
            let running = orchestrator.activeTasks(for: projectId)
            if running.contains(where: { $0.status == .needsApproval }) { next = .needsApproval }
            else if !running.isEmpty { next = .working }
        default: break
        }
        blobStates[projectId] = next
        switch event {
        case .taskCompleted, .taskFailed, .taskCancelled, .approvalRequested, .approvalResolved:
            if directLine?.projectId == projectId { keepDirectLine() }
        default: break
        }
        switch event {
        case .taskCompleted:
            // On a direct line the project answers with its own words, not with "done".
            let answer = lastFinished(projectId, .completed).flatMap { isOnDirectLine($0) ? $0.resultSummary : nil }
                .map { VoicePrompt.speakableEnds($0, limit: 600) } ?? ""
            say(.project(projectId), answer.isEmpty ? String(localized: "Done. Say “show the result”") : answer)
            speakTaskUpdate(projectId, .taskCompleted)
        case .taskFailed:
            say(.project(projectId), String(localized: "The task failed"))
            speakTaskUpdate(projectId, .taskFailed)
        case .approvalRequested:
            say(.project(projectId), String(localized: "I need your permission"))
            speakTaskUpdate(projectId, .approvalNeeded)
        default: break
        }
        switch event {
        case .taskCompleted, .taskFailed, .taskCancelled, .approvalRequested, .approvalResolved: noteState(projectId)
        default: break
        }
        spokenAnswers = spokenAnswers.filter { orchestrator.tasks[$0.key]?.status.isTerminal == false }
    }

    /// Keeps the voice model aware of what the project is busy with, so that it can say something true at once instead
    /// of "one moment" while the app or the agent is still thinking.
    private func noteState(_ projectId: UUID) {
        guard voice.state.isActive, let project = project(projectId),
              let task = orchestrator.activeTask(for: projectId) ?? orchestrator.latestTask(for: projectId) else { return }
        var event = VoiceEvent(.projectState, project: project, language: VoiceLanguage.current(defaults))
        event.task = VoicePrompt.clip(task.instruction, 80)
        event.status = task.status.rawValue
        event.doing = VoicePrompt.doing(task)
        guard notedStates[projectId]?.event != event else { return }
        notedStates[projectId] = (event, .now)
        voice.note(event)
    }

    private func noteProgress(_ task: AgentTask) {
        if let last = notedStates[task.projectId]?.at, ContinuousClock.now - last < progressNoteInterval { return }
        noteState(task.projectId)
    }

    /// With parallel conversations the task that has just ended isn't necessarily the latest one.
    private func lastFinished(_ projectId: UUID, _ status: TaskStatus) -> AgentTask? {
        orchestrator.tasks(for: projectId).filter { $0.status == status }
            .max { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }
    }

    /// Tells the voice model about a finished task or a needed approval, as an event: short, verified, no code.
    private func speakTaskUpdate(_ projectId: UUID, _ kind: VoiceEvent.Kind) {
        guard let project = project(projectId) else { return }
        let all = orchestrator.tasks(for: projectId)
        let task: AgentTask? = switch kind {
        case .taskCompleted: lastFinished(projectId, .completed)
        case .taskFailed: lastFinished(projectId, .failed)
        default: all.last { $0.status == .needsApproval } ?? all.last
        }
        var event = VoiceEvent(kind, project: project, language: VoiceLanguage.current(defaults))
        if let task {
            let direct = isOnDirectLine(task)
            if direct { event.direct = true }
            event.task = VoicePrompt.clip(task.instruction, 80)
            if orchestrator.conversations(for: projectId).count > 1 {
                event.conversation = orchestrator.conversation(task.conversationId)?.title
            }
            switch kind {
            case .taskCompleted:
                // The voice judges from the summary whether the agent is waiting for an answer (voice.md).
                var answer = task.resultSummary ?? ""
                if direct, let spoken = spokenAnswers[task.id], spoken.hasSpoken {
                    answer = spoken.rest(of: answer)
                    if answer.isEmpty {
                        // All of it has been said while the agent was working.
                        voice.note(event, delegationId: voiceRequests[projectId])
                        return
                    }
                }
                let summary = VoicePrompt.speakableEnds(answer, limit: direct ? 900 : 600)
                if !summary.isEmpty { event.summary = summary }
            case .taskFailed:
                event.error = task.error.map { VoicePrompt.clip($0, 160) }
            case .approvalNeeded:
                event.asks = orchestrator.pendingApprovals[task.id]
                    .map { VoicePrompt.clip($0.summary.components(separatedBy: "\n").first ?? $0.summary, 100) }
            default: break
            }
        }
        guard voice.state.isActive else {
            unspokenUpdates = Array((unspokenUpdates + [event]).suffix(5))
            return
        }
        voice.say(event, delegationId: voiceRequests[projectId])
    }

    private func restoredState(for projectId: UUID) -> BlobState {
        switch orchestrator.activeTask(for: projectId)?.status ?? orchestrator.latestTask(for: projectId)?.status {
        case .running, .queued: .working
        case .needsApproval: .needsApproval
        default: .idle
        }
    }

    // MARK: Voice

    /// Voice requests are tagged so they never collide with ids of typed commands.
    static let voicePrefix = "voice:"

    private func say(_ speaker: ConversationLine.Speaker, _ text: String) {
        conversation.append(ConversationLine(at: Date(), speaker: speaker, text: text))
        if conversation.count > 200 { conversation.removeFirst(conversation.count - 200) }
    }
}

extension AppModel: VoiceSessionDelegate {
    /// The voice model handed over the user's words: route them exactly like a typed command, then answer by voice
    /// with what the blobs said. Repeated delegation ids are deduplicated by the orchestrator.
    func voiceSession(didDelegate delegationId: String, transcript: String) {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            voice.say(VoiceEvent(.emptyCommand), delegationId: delegationId)
            return
        }
        Task { await self.answerVoice(text, delegationId: delegationId) }
    }

    /// Routes the delegated words like a typed command, then answers by voice with what the blobs said.
    func answerVoice(_ text: String, delegationId: String) async {
        let before = conversation.count
        silenced = false
        let utteranceId = Self.voicePrefix + delegationId
        await handleCommand(text, utteranceId: utteranceId)
        let sent = sentDirectly.remove(utteranceId) != nil
        if silenced {
            silenced = false
            voice.note(VoiceEvent(.userSilenced), delegationId: delegationId)
            return
        }
        if sent, let line = directLine, let project = project(line.projectId) {
            voice.note(VoiceEvent(.sentToProject, project: project, language: VoiceLanguage.current(defaults)),
                       delegationId: delegationId)
            return
        }
        let answers = conversation.suffix(from: min(before, conversation.count)).compactMap { line -> String? in
            switch line.speaker {
            case .user: nil
            case .system: line.text
            case .project(let id): "\(project(id)?.name ?? String(localized: "Project")): \(line.text)"
            }
        }
        var event = VoiceEvent(.appReply)
        event.reply = answers.isEmpty ? nil : answers.joined(separator: ". ")
        voiceLog.notice("routed «\(text, privacy: .public)» → \(event.reply ?? "-", privacy: .public)")
        voice.say(event, delegationId: delegationId)
    }

    func voiceSessionDidStart() {
        guard !unspokenUpdates.isEmpty else { return }
        var event = VoiceEvent(.missedWhileVoiceOff)
        event.events = unspokenUpdates
        unspokenUpdates = []
        voice.say(event)
    }

    func voiceSessionIsSpeaking() { keepDirectLine() }

    func voiceSessionInstructions() -> String {
        var latest: [UUID: AgentTask] = [:]
        for project in projects {
            latest[project.id] = orchestrator.activeTask(for: project.id) ?? orchestrator.latestTask(for: project.id)
        }
        notedStates = [:]
        return VoicePrompt.instructions(projects: projects, tasks: latest, rules: prompts.rules(.voice),
                                        userLanguage: VoiceLanguage.current(defaults),
                                        directLine: directLine?.projectId)
    }
}
