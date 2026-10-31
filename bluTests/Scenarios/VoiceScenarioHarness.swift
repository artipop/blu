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
    /// Words the task text must have (case-insensitive substrings); "a|b" is either of them, for the same
    /// meaning in other words ("to me|my ").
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

/// One check of a step: its name (the same on every run, for evals) and what went wrong.
nonisolated struct StepCheck: Sendable {
    var name: String
    var passed: Bool
    var problem: String?
}

/// What a `say` step did, check by check.
nonisolated struct StepOutcome: Sendable {
    var step: Int
    var words: String
    var known: String?
    var checks: [StepCheck]
    /// The task text the agent got, if a task was created.
    var instruction: String?
    var metrics: [String: Double] = [:]

    var passed: Bool { checks.allSatisfy(\.passed) }
    var problems: [String] { checks.compactMap(\.problem) }

    /// As a test: failures are issues; on a `known` step, known issues, and in replay a fixed `known` step
    /// fails with "known issue was not recorded" — time to drop the mark.
    func report(live: Bool) {
        let label = "step \(step) “\(words)”"
        guard !passed else {
            if let known, !live { withKnownIssue(Comment(rawValue: "\(label): \(known)")) {} }
            return
        }
        let message = Comment(rawValue: "\(label): " + problems.joined(separator: "; "))
        if let known {
            withKnownIssue(Comment(rawValue: known), isIntermittent: live) { Issue.record(message) }
        } else {
            Issue.record(message)
        }
    }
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

/// Remembers the last parse so a step can be checked against it, and how long it took from end to end (calls that
/// run at once count once).
nonisolated final class RecordingParser: CommandParser, @unchecked Sendable {
    private let base: any CommandParser
    private let lock = NSLock()
    private var parsed: ParsedCommand?
    private var milliseconds: Double?

    init(_ base: any CommandParser) { self.base = base }

    var last: ParsedCommand? { lock.withLock { parsed } }
    var lastMilliseconds: Double? { lock.withLock { milliseconds } }
    func reset() { lock.withLock { parsed = nil; milliseconds = nil } }

    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand {
        let clock = ContinuousClock()
        let start = clock.now
        let result = try await base.parse(utterance, scene: scene)
        let (seconds, attoseconds) = (clock.now - start).components
        lock.withLock {
            parsed = result
            milliseconds = Double(seconds) * 1000 + Double(attoseconds) / 1e15
        }
        return result
    }
}

/// Per-step metrics of the conversation choice (D46), 0 or 1 unless said otherwise; evals average them.
nonisolated enum ConversationMetric {
    /// From the utterance to the parsed command, wall clock.
    static let parseWall = "parse_wall_ms"
    /// The conversation the parser's own field named was the expected one.
    static let parserCorrect = "conv_parser_correct"
    /// The conversation the command went to (or would have, when the app asked) was the expected one.
    static let finalCorrect = "conv_final_correct"
    /// A decision model was asked; then its likeliest option was the expected one, and its margin and confidence.
    static let decided = "conv_decided"
    static let decisionCorrect = "conv_decision_correct"
    static let margin = "conv_margin"
    static let confidence = "conv_confidence"
    /// The app asked the user instead of acting.
    static let asked = "conv_asked"
}

// MARK: Running

/// Two made-up projects like the ones of the real sessions: `Pebble` (Claude, a git repository, a worktree per
/// conversation, cyan) and `Lantern` (a plain folder, blue), with fixed ids so the prompt is the same on every run.
@MainActor
final class ScenarioHarness {
    let model: AppModel
    let voice = SpyVoiceSession()
    let parser: RecordingParser
    let scripted: ScriptedAgent?
    let projects: [Project]
    private(set) var stepTasks: [Int: UUID] = [:]
    /// Called after every `say` step; evals put the step's latency and tokens here.
    var measureStep: (() -> [String: Double])?
    private var setupProblems: [String] = []

    init(languageModel: any LanguageModel, agent: (any AgentAdapter)?, language: String,
         rules: @escaping @Sendable () -> String = { BuiltInPrompts.text(.commands) },
         conversationChoice: (model: any DecisionModel, settings: ConversationChoiceSettings,
                              rules: @Sendable () -> String)? = nil) async throws {
        let base = try makeTempDirectory("blu-scenario")
        let pebbleFolder = base.appendingPathComponent("pebble", isDirectory: true)
        let lanternFolder = base.appendingPathComponent("lantern", isDirectory: true)
        for dir in [pebbleFolder, lanternFolder] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        try "# Pebble\n\nA web app on Vue and Vite.\n".write(to: pebbleFolder.appendingPathComponent("README.md"),
                                                                     atomically: true, encoding: .utf8)
        let git = GitRunner(environment: { ProcessInfo.processInfo.environment })
        for args in [["init", "-q"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                     ["add", "-A"], ["commit", "-q", "-m", "init"]] {
            _ = try await git.output(args, in: pebbleFolder)
        }

        let kind: AgentKind = agent?.kind ?? .claude
        var pebble = Project(id: UUID(uuidString: "70ED5AFF-F6F7-42D8-81F1-0CB378D899D6")!, name: "Pebble",
                               color: .cyan, rootURL: pebbleFolder, agentKind: kind,
                               settings: ProjectSettings(worktreePerTask: true), sortIndex: 1)
        // A real agent must not stop the scenario to ask: everything is allowed in the throwaway repository.
        if agent != nil { pebble.settings.approvals.allowAll = true }
        let lantern = Project(id: UUID(uuidString: "5AB1C61F-7187-4D4D-B9E9-2E81053B2AF9")!, name: "Lantern",
                               color: .blue, rootURL: lanternFolder, agentKind: kind,
                               sortIndex: 0)
        projects = [lantern, pebble]

        let scripted = agent == nil ? ScriptedAgent(kind) : nil
        self.scripted = scripted
        let commandParser = ModelCommandParser(model: languageModel, rules: rules)
        if let choice = conversationChoice {
            let settings = choice.settings
            parser = RecordingParser(DecidingCommandParser(parser: commandParser, model: choice.model,
                                                           rules: choice.rules, settings: { settings }))
        } else {
            parser = RecordingParser(commandParser)
        }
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

    /// Runs every step; `say` steps come back with their checks, in order.
    @discardableResult
    func run(_ scenario: VoiceScenario) async -> [StepOutcome] {
        var outcomes: [StepOutcome] = []
        for (index, step) in scenario.steps.enumerated() {
            switch step {
            case .say(let words, let expect):
                var outcome = await say(words, expect: expect, step: index)
                outcome.metrics.merge(measureStep?() ?? [:]) { a, _ in a }
                // A scripted step before this one failed: the situation is not the scenario's, say so here.
                for problem in setupProblems { outcome.checks.append(StepCheck(name: "setup", passed: false, problem: problem)) }
                setupProblems = []
                outcomes.append(outcome)
            case .agentAnswers(let step, let summary):
                guard let scripted else { continue }
                // The agent gets a task only after the orchestrator has prepared its folder (a worktree): wait for
                // that, or the answer would go nowhere and the next steps would see the task still running.
                let answered: Bool
                if let taskId = stepTasks[step], await scripted.finish(taskId, summary: summary) {
                    answered = await waitUntil(timeout: .seconds(5)) {
                        self.model.orchestrator.tasks[taskId]?.status.isTerminal == true
                    }
                } else {
                    answered = false
                }
                if !answered { setupProblems.append("the agent's answer to step \(step) didn't land") }
                // Conversations are ordered by their last activity: keep that order the same on every run.
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return outcomes
    }

    /// Runs the scenario as a test: failed checks become issues, `known` steps known issues.
    func runAsTest(_ scenario: VoiceScenario, live: Bool) async {
        for outcome in await run(scenario) { outcome.report(live: live) }
    }

    private func say(_ words: String, expect: Expect, step: Int) async -> StepOutcome {
        let before = Set(model.orchestrator.tasks.keys)
        let conversationsBefore = Set(model.orchestrator.tasks.values.map(\.conversationId))
        let latestBefore = Dictionary(uniqueKeysWithValues: projects.map {
            ($0.id, model.orchestrator.latestConversationId(for: $0.id))
        })
        // The conversation the step expects: nil for a new one.
        let expectedConversation: UUID?? = switch expect.conversation {
        case .new?: .some(nil)
        case .sameAs(let other)?: .some(stepTasks[other].flatMap { model.orchestrator.tasks[$0]?.conversationId })
        case nil: .none
        }
        parser.reset()
        await model.answerVoice(words, delegationId: "step\(step)")
        let parsed = parser.last
        let created = model.orchestrator.tasks.values.filter { !before.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }
        let task = created.last
        if let task { stepTasks[step] = task.id }

        var checks: [StepCheck] = []
        func check(_ name: String, _ passed: Bool, _ problem: @autoclosure () -> String) {
            checks.append(StepCheck(name: name, passed: passed, problem: passed ? nil : problem()))
        }
        check("parsed", parsed != nil, "parsing failed (answer: \(self.voice.said.last?.text ?? "—"))")
        if let name = expect.project {
            let id = project(named: name)?.id
            let got = parsed?.projectIds.compactMap { pid in projects.first { $0.id == pid }?.name } ?? []
            check("project", parsed?.projectIds == [id].compactMap({ $0 }), "addressee \(got), expected [\(name)]")
        }
        if let intent = expect.intent, let parsed {
            check("intent", Self.kind(parsed.intent) == intent, "intent \(parsed.intent), expected \(intent.rawValue)")
        }
        let needsTask = expect.conversation != nil || expect.runs != nil || !expect.instructionHas.isEmpty || !expect.instructionLacks.isEmpty
        if needsTask { check("task", task != nil, "no task was created") }
        if let task {
            let instruction = task.instruction.lowercased()
            for word in expect.instructionHas {
                let any = word.lowercased().split(separator: "|").contains { instruction.contains($0) }
                check("has “\(word)”", any, "the task “\(task.instruction)” lacks “\(word)”")
            }
            for word in expect.instructionLacks {
                check("lacks “\(word)”", !instruction.contains(word.lowercased()), "the task “\(task.instruction)” has an extra “\(word)”")
            }
            switch expect.conversation {
            case .new?:
                check("conversation", !conversationsBefore.contains(task.conversationId),
                      "an old conversation went on, expected a new one")
            case .sameAs(let other)?:
                let otherConversation = stepTasks[other].flatMap { model.orchestrator.tasks[$0]?.conversationId }
                check("conversation", task.conversationId == otherConversation,
                      "another conversation, expected the one of step \(other)")
            case nil: break
            }
            switch expect.runs {
            case .now?:
                let started = await waitUntil(timeout: .seconds(10)) {
                    let status = self.model.orchestrator.tasks[task.id]?.status
                    return status == .running || status == .needsApproval || status?.isTerminal == true
                }
                check("runs", started, "the task waits in the queue, expected a parallel start")
            case .queued?:
                try? await Task.sleep(for: .milliseconds(300))
                check("runs", model.orchestrator.tasks[task.id]?.status == .queued, "the task is not queued")
            case nil: break
            }
        }
        var metrics: [String: Double] = [:]
        if let ms = parser.lastMilliseconds { metrics[ConversationMetric.parseWall] = ms }
        if let parsed, let expected = expectedConversation, let projectId = parsed.projectIds.first,
           parsed.projectIds.count == 1 {
            func correct(_ target: ConversationTarget) -> Double {
                let got: UUID? = switch target {
                case .new: nil
                case .latest: latestBefore[projectId] ?? nil
                case .existing(let id): id
                }
                return got == expected ? 1 : 0
            }
            metrics[ConversationMetric.parserCorrect] = correct(parsed.decision?.parserTarget ?? parsed.conversation)
            metrics[ConversationMetric.finalCorrect] = correct(parsed.conversation)
            if let decision = parsed.decision, let best = decision.best {
                metrics[ConversationMetric.decided] = 1
                metrics[ConversationMetric.decisionCorrect] = correct(best)
                metrics[ConversationMetric.margin] = decision.margin
                if let confidence = decision.confidence { metrics[ConversationMetric.confidence] = confidence }
                metrics[ConversationMetric.asked] = decision.asked ? 1 : 0
            }
        }
        return StepOutcome(step: step, words: words, known: expect.known, checks: checks,
                           instruction: task?.instruction, metrics: metrics)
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
