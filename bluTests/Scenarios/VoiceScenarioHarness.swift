import Foundation
import Testing
@testable import blu

/// Voice scenarios: real GPT-Live transcripts go into `AppModel` the way the voice session hands them over
/// (`answerVoice`), through the real prompt and parser, into the orchestrator and an agent.
///
/// Profiles (environment, `TEST_RUNNER_` prefix through xcodebuild; see `scripts/test.sh`):
/// - default — the language model's answers are replayed from `Cassettes/<scenario>.json`: offline, a second;
/// - `BLU_LIVE_PARSER=1` — the real model (key from `OPENAI_API_KEY` or `.env`);
/// - `BLU_LIVE_PARSER=1 BLU_RECORD=1` — the real model, and its answers rewrite the cassettes;
/// - `BLU_LIVE_CLAUDE=1` — scenarios marked `realAgent` run with Claude over ACP instead of the scripted agent.
nonisolated enum ScenarioProfile {
    static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var liveParser: Bool { env["BLU_LIVE_PARSER"] == "1" || record }
    static var record: Bool { env["BLU_RECORD"] == "1" }
    static var liveClaude: Bool { env["BLU_LIVE_CLAUDE"] == "1" }

    static let cassettes = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Cassettes", isDirectory: true)
}

// MARK: Scenario description

/// What a step is expected to do. Only the fields that are set are checked.
nonisolated struct Expect: Sendable {
    enum Intent: String, Sendable { case attention, instruct, refine, cancelTask, stopSpeaking, showResult, collapse, status, newBlob, unclear }
    enum Conversation: Sendable {
        /// A fresh agent conversation (a new session, its own worktree).
        case new
        /// The conversation of the task started at step `n` (0-based).
        case sameAs(step: Int)
    }
    enum Run: Sendable {
        /// Starts right away, in parallel with whatever else the project is doing.
        case now
        /// Waits for another task of the same conversation.
        case queued
    }

    var project: String?
    var intent: Intent?
    var conversation: Conversation?
    var runs: Run?
    var instructionHas: [String] = []
    var instructionLacks: [String] = []
    /// Seen going wrong in a real session and not fixed yet: the step's failures are reported as a known issue.
    var known: String?
}

nonisolated enum ScenarioStep: Sendable {
    /// What the user said, as GPT-Live transcribed it.
    case say(String, Expect)
    /// The agent finishes the task started at step `n` with this answer.
    case agentAnswers(step: Int, summary: String)
}

nonisolated struct VoiceScenario: Sendable, CustomTestStringConvertible {
    var name: String
    /// Where the words come from (a session in the log).
    var source: String
    var steps: [ScenarioStep]
    /// Run with the real Claude in the `BLU_LIVE_CLAUDE` profile (cheap, harmless instructions only).
    var realAgent = false
    /// The voice and command language of the user who spoke (D39); the UI language of tests is English.
    var language = "ru"

    var testDescription: String { name }
}

// MARK: Cassettes

/// The language model's answers for one scenario, in order.
nonisolated struct Cassette: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var utterance: String
        var response: String
    }
    var scenario: String
    var model: String
    var recordedAt: String
    var entries: [Entry]

    static func url(_ scenario: String) -> URL {
        ScenarioProfile.cassettes.appendingPathComponent("\(scenario).json")
    }

    static func load(_ scenario: String) -> Cassette? {
        guard let data = try? Data(contentsOf: url(scenario)) else { return nil }
        return try? JSONDecoder().decode(Cassette.self, from: data)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: ScenarioProfile.cassettes, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: Cassette.url(scenario))
    }
}

/// Replays a cassette, or asks the real model and remembers what it said.
nonisolated final class CassetteModel: LanguageModel, @unchecked Sendable {
    private let lock = NSLock()
    private let live: (any LanguageModel)?
    private var replay: [Cassette.Entry]
    private(set) var recorded: [Cassette.Entry] = []

    init(replaying cassette: Cassette) { live = nil; replay = cassette.entries }
    init(live model: any LanguageModel) { live = model; replay = [] }

    var displayName: String { live?.displayName ?? "cassette" }

    func respond(instructions: String, input: String, schemaName: String, schema: String) async throws -> String {
        if let live {
            let response = try await live.respond(instructions: instructions, input: input, schemaName: schemaName, schema: schema)
            lock.withLock { recorded.append(.init(utterance: input, response: response)) }
            return response
        }
        return try lock.withLock {
            guard !replay.isEmpty else { throw CommandParseError(message: "The cassette ran out at “\(input)”: record it again (scripts/test.sh record)") }
            let entry = replay.removeFirst()
            guard entry.utterance == input else {
                throw CommandParseError(message: "The cassette is about something else: expected “\(entry.utterance)”, got “\(input)”. Record it again (scripts/test.sh record)")
            }
            return entry.response
        }
    }
}

/// Remembers the last parse so a step can be checked against it.
nonisolated final class RecordingParser: CommandParser, @unchecked Sendable {
    private let base: any CommandParser
    private let lock = NSLock()
    private var parsed: ParsedCommand?

    init(_ base: any CommandParser) { self.base = base }

    var last: ParsedCommand? { lock.withLock { parsed } }
    func reset() { lock.withLock { parsed = nil } }

    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand {
        let result = try await base.parse(utterance, scene: scene)
        lock.withLock { parsed = result }
        return result
    }
}

// MARK: Running

/// The projects of the real sessions: `логарифм` (Claude, a git repository, a worktree per conversation) and
/// `leadheat` (a plain folder), with fixed ids so the prompt is the same on every run.
@MainActor
final class ScenarioHarness {
    let model: AppModel
    let voice = SpyVoiceSession()
    let parser: RecordingParser
    let scripted: ScriptedAgent?
    let projects: [Project]
    private(set) var stepTasks: [Int: UUID] = [:]

    init(languageModel: any LanguageModel, agent: (any AgentAdapter)?, language: String) async throws {
        let base = try makeTempDirectory("blu-scenario")
        let loga = base.appendingPathComponent("loga", isDirectory: true)
        let lead = base.appendingPathComponent("leadheat", isDirectory: true)
        for dir in [loga, lead] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try "# Логарифм\n\nВеб-приложение на Vue и Vite.\n".write(to: loga.appendingPathComponent("README.md"),
                                                                     atomically: true, encoding: .utf8)
        let git = GitRunner(environment: { ProcessInfo.processInfo.environment })
        for args in [["init", "-q"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                     ["add", "-A"], ["commit", "-q", "-m", "init"]] {
            _ = try await git.output(args, in: loga)
        }

        let kind: AgentKind = agent?.kind ?? .claude
        var logarifm = Project(id: UUID(uuidString: "70ED5AFF-F6F7-42D8-81F1-0CB378D899D6")!, name: "логарифм",
                               color: .cyan, rootURL: loga, agentKind: kind,
                               settings: ProjectSettings(worktreePerTask: true), sortIndex: 1)
        // A real agent must not stop the scenario to ask: everything is allowed in the throwaway repository.
        if agent != nil { logarifm.settings.approvals.allowAll = true }
        let leadheat = Project(id: UUID(uuidString: "5AB1C61F-7187-4D4D-B9E9-2E81053B2AF9")!, name: "leadheat",
                               color: .blue, aliases: ["ледфит", "лед фит"], rootURL: lead, agentKind: kind,
                               sortIndex: 0)
        projects = [leadheat, logarifm]

        let scripted = agent == nil ? ScriptedAgent(kind) : nil
        self.scripted = scripted
        parser = RecordingParser(ModelCommandParser(model: languageModel))
        let store = try DatabaseStore.inMemory()
        for p in projects { try store.upsert(p) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(language, forKey: VoiceLanguage.defaultsKey)
        model = AppModel(projectStore: store, taskStore: store,
                         registry: AgentRegistry([(agent ?? scripted)!]), parser: parser,
                         workspaces: GitWorktrees(root: base.appendingPathComponent("Worktrees", isDirectory: true)),
                         voice: voice, defaults: defaults)
        model.soundsEnabled = false
        model.load(seedIfEmpty: false)
        await voice.start()
    }

    func project(named name: String) -> Project? { projects.first { $0.name == name } }

    func run(_ scenario: VoiceScenario, live: Bool) async {
        for (index, step) in scenario.steps.enumerated() {
            switch step {
            case .say(let words, let expect):
                await say(words, expect: expect, step: index, live: live)
            case .agentAnswers(let step, let summary):
                guard let taskId = stepTasks[step], let scripted else { continue }
                await scripted.finish(taskId, summary: summary)
                _ = await waitUntil(timeout: .seconds(5)) { self.model.orchestrator.tasks[taskId]?.status.isTerminal == true }
                // Conversations are ordered by their last activity: keep that order the same on every run.
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private func say(_ words: String, expect: Expect, step: Int, live: Bool) async {
        let before = Set(model.orchestrator.tasks.keys)
        let conversationsBefore = Set(model.orchestrator.tasks.values.map(\.conversationId))
        parser.reset()
        await model.answerVoice(words, delegationId: "step\(step)")
        let parsed = parser.last
        let created = model.orchestrator.tasks.values.filter { !before.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }
        let task = created.last
        if let task { stepTasks[step] = task.id }

        var problems: [String] = []
        let label = "step \(step) “\(words)”"
        if parsed == nil { problems.append("parsing failed (answer: \(voice.said.last?.text ?? "—"))") }
        if let name = expect.project {
            let id = project(named: name)?.id
            let got = parsed?.projectIds.compactMap { pid in projects.first { $0.id == pid }?.name } ?? []
            if parsed?.projectIds != [id].compactMap({ $0 }) { problems.append("addressee \(got), expected [\(name)]") }
        }
        if let intent = expect.intent, let parsed, Self.kind(parsed.intent) != intent {
            problems.append("intent \(parsed.intent), expected \(intent.rawValue)")
        }
        let needsTask = expect.conversation != nil || expect.runs != nil || !expect.instructionHas.isEmpty || !expect.instructionLacks.isEmpty
        if needsTask, task == nil { problems.append("no task was created") }
        if let task {
            let instruction = task.instruction.lowercased()
            for word in expect.instructionHas where !instruction.contains(word.lowercased()) {
                problems.append("the task “\(task.instruction)” lacks “\(word)”")
            }
            for word in expect.instructionLacks where instruction.contains(word.lowercased()) {
                problems.append("the task “\(task.instruction)” has an extra “\(word)”")
            }
            switch expect.conversation {
            case .new?:
                if conversationsBefore.contains(task.conversationId) { problems.append("an old conversation went on, expected a new one") }
            case .sameAs(let other)?:
                let otherConversation = stepTasks[other].flatMap { model.orchestrator.tasks[$0]?.conversationId }
                if task.conversationId != otherConversation { problems.append("another conversation, expected the one of step \(other)") }
            case nil: break
            }
            switch expect.runs {
            case .now?:
                let started = await waitUntil(timeout: .seconds(10)) {
                    let status = self.model.orchestrator.tasks[task.id]?.status
                    return status == .running || status == .needsApproval || status?.isTerminal == true
                }
                if !started { problems.append("the task waits in the queue, expected a parallel start") }
            case .queued?:
                try? await Task.sleep(for: .milliseconds(300))
                if model.orchestrator.tasks[task.id]?.status != .queued { problems.append("the task is not queued") }
            case nil: break
            }
        }
        guard !problems.isEmpty else {
            // Fixed: in replay this fails with "known issue was not recorded" — time to drop `known`.
            if let known = expect.known, !live { withKnownIssue(Comment(rawValue: "\(label): \(known)")) {} }
            return
        }
        let message = Comment(rawValue: "\(label): " + problems.joined(separator: "; "))
        if let known = expect.known {
            withKnownIssue(Comment(rawValue: known), isIntermittent: live) { Issue.record(message) }
        } else {
            Issue.record(message)
        }
    }

    static func kind(_ intent: CommandIntent) -> Expect.Intent {
        switch intent {
        case .attention: .attention
        case .instruct: .instruct
        case .refine: .refine
        case .cancelTask: .cancelTask
        case .stopSpeaking: .stopSpeaking
        case .showResult: .showResult
        case .collapse: .collapse
        case .status: .status
        case .newBlob: .newBlob
        case .unclear: .unclear
        }
    }
}
