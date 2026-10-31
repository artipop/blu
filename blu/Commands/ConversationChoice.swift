import Foundation
import os

nonisolated private let choiceLog = Logger(subsystem: AppIdentity.logSubsystem, category: "commands")

/// How the agent conversation of a command is chosen (D46).
nonisolated enum ConversationChooserMode: String, CaseIterable, Sendable {
    /// The parser's own `conversation` field, one word without a probability.
    case parser
    /// The parser first, then a decision model over the conversations of the project it picked.
    case afterParse
    /// The parser and a decision model at the same time; the model chooses among the conversations of every project,
    /// and the parser's project picks which of them count.
    case concurrent
}

/// The conversation choice settings, in `UserDefaults` (Settings ▸ Models).
nonisolated struct ConversationChoiceSettings: Sendable, Equatable {
    var mode: ConversationChooserMode = .parser
    /// Ask the user when the two likeliest conversations are closer than this in probability; 0 never asks.
    var askMargin: Double = Self.defaultAskMargin

    /// Chosen by evals (`scripts/test.sh eval --choosers …`, D46): in `concurrent` mode no step had a margin under it.
    static let defaultAskMargin = 0.1
    static let modeKey = "conversationChooser"
    static let askMarginKey = "conversationAskMargin"

    static func current(_ defaults: UserDefaults = .standard) -> ConversationChoiceSettings {
        let mode = defaults.string(forKey: modeKey).flatMap(ConversationChooserMode.init(rawValue:)) ?? .parser
        let margin = defaults.object(forKey: askMarginKey) == nil ? defaultAskMargin : defaults.double(forKey: askMarginKey)
        return ConversationChoiceSettings(mode: mode, askMargin: min(max(margin, 0), 1))
    }
}

/// What a decision model said about the conversation, kept on the command for the app, the log and evals.
nonisolated struct ConversationDecision: Sendable, Equatable {
    nonisolated struct Option: Sendable, Equatable {
        var target: ConversationTarget
        var probability: Double
    }

    /// The addressed project's options, likeliest first, probabilities summing to 1.
    var options: [Option]
    /// The provider's confidence, when it reports one.
    var confidence: Double?
    /// What the parser itself answered.
    var parserTarget: ConversationTarget
    /// The two likeliest options were too close: the app asks.
    var asked = false

    var best: ConversationTarget? { options.first?.target }
    /// How far the likeliest option is ahead of the next one; 1 with a single option.
    var margin: Double {
        guard let first = options.first else { return 0 }
        return first.probability - (options.dropFirst().first?.probability ?? 0)
    }
}

/// `CommandParser` that leaves the conversation to a decision model (D46): a choice question whose options are the
/// project's conversations and a new one, each described by its data. A clear leader is taken; a close call becomes
/// a question to the user. Everything else — addressee, intent, the task text — is the wrapped parser's.
nonisolated struct DecidingCommandParser: CommandParser {
    var parser: any CommandParser
    var model: any DecisionModel
    var rules: @Sendable () -> String = { BuiltInPrompts.text(.conversation) }
    var settings: @Sendable () -> ConversationChoiceSettings

    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand {
        if let pending = scene.conversationQuestion, let answer = await answer(utterance, to: pending, scene: scene) {
            return answer
        }
        let settings = settings()
        switch settings.mode {
        case .parser:
            return try await parser.parse(utterance, scene: scene)
        case .afterParse:
            var parsed = try await parser.parse(utterance, scene: scene)
            guard let blob = Self.addressed(parsed, scene), let kind = Self.kind(parsed.intent) else { return parsed }
            if blob.conversations.isEmpty {
                // Nothing to choose from: new work starts a conversation, no question asked.
                if kind == .work { parsed.conversation = .new }
                return parsed
            }
            let question = ConversationChoiceQuestion(scene: scene, blobs: [blob], intent: parsed.intent,
                                                      rules: rules())
            guard question.needsAsking(for: blob.id, kind: kind) else { return parsed }
            do {
                let reply = try await model.decide(input: question.input(utterance), questions: [question.question])
                apply(question.decision(reply, projectId: blob.id, kind: kind, parserTarget: parsed.conversation),
                      to: &parsed, settings: settings)
            } catch {
                choiceLog.error("conversation choice failed, the parser's stays: \(error.localizedDescription, privacy: .public)")
            }
            return parsed
        case .concurrent:
            let blobs = scene.blobs.filter { !$0.conversations.isEmpty }
            let question = ConversationChoiceQuestion(scene: scene, blobs: blobs, intent: nil, rules: rules())
            let model = model, input = question.input(utterance), choice = question.question
            async let deciding = Self.attempt(skip: blobs.isEmpty) {
                try await model.decide(input: input, questions: [choice])
            }
            var parsed = try await parser.parse(utterance, scene: scene)
            let reply = await deciding
            guard let blob = Self.addressed(parsed, scene), let kind = Self.kind(parsed.intent) else { return parsed }
            if blob.conversations.isEmpty {
                if kind == .work { parsed.conversation = .new }
                return parsed
            }
            guard question.needsAsking(for: blob.id, kind: kind) else { return parsed }
            switch reply {
            case .success(let reply)?:
                apply(question.decision(reply, projectId: blob.id, kind: kind, parserTarget: parsed.conversation),
                      to: &parsed, settings: settings)
            case .failure(let error)?:
                choiceLog.error("conversation choice failed, the parser's stays: \(error.localizedDescription, privacy: .public)")
            case nil:
                break
            }
            return parsed
        }
    }

    private func apply(_ decision: ConversationDecision?, to parsed: inout ParsedCommand,
                       settings: ConversationChoiceSettings) {
        guard var decision, let best = decision.best else { return }
        parsed.conversation = best
        if decision.options.count > 1, decision.margin < settings.askMargin {
            decision.asked = true
            parsed.conversationOptions = decision.options.prefix(2).map(\.target)
        }
        parsed.decision = decision
    }

    /// The reply to "which conversation?": the option it picks, or nil when it is something else (parsed as usual).
    private func answer(_ utterance: String, to pending: CommandScene.ConversationQuestion,
                        scene: CommandScene) async -> ParsedCommand? {
        guard let blob = scene.blobs.first(where: { $0.id == pending.projectId }) else { return nil }
        let question = ConversationChoiceQuestion(scene: scene, blobs: [blob], intent: nil, rules: rules())
        guard let resolution = question.resolution(pending) else { return nil }
        do {
            let reply = try await model.decide(input: question.input(utterance, asked: pending),
                                               questions: [resolution.question])
            guard let value = reply.answers.first?.choice, let target = resolution.targets[value] else { return nil }
            var parsed = ParsedCommand(.attention, projectIds: [pending.projectId], conversation: target)
            parsed.answersConversationQuestion = true
            return parsed
        } catch {
            choiceLog.error("conversation answer failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func attempt(skip: Bool, _ body: @Sendable () async throws -> DecisionReply) async
        -> Result<DecisionReply, any Error>? {
        guard !skip else { return nil }
        do { return .success(try await body()) } catch { return .failure(error) }
    }

    /// The one project the command is for, if it is one.
    static func addressed(_ parsed: ParsedCommand, _ scene: CommandScene) -> CommandScene.Blob? {
        guard parsed.projectIds.count == 1 else { return nil }
        return scene.blobs.first { $0.id == parsed.projectIds[0] }
    }

    enum Kind { case work, existing }

    /// Work may go to a new conversation; a status question or a cancellation only to an existing one.
    static func kind(_ intent: CommandIntent) -> Kind? {
        switch intent {
        case .instruct, .refine: .work
        case .cancelTask, .status: .existing
        default: nil
        }
    }
}

/// The choice question and its data: conversations get the parser's short ids (c1, c2…), new ones `new` (one project)
/// or `new:p1` (several). Descriptions are JSON data; the rules are the only text (D38).
nonisolated struct ConversationChoiceQuestion: Sendable {
    let scene: CommandScene
    let blobs: [CommandScene.Blob]
    let intent: CommandIntent?
    let rules: String
    private let values: [(value: String, projectId: UUID, target: ConversationTarget)]

    static let other = "other"

    init(scene: CommandScene, blobs: [CommandScene.Blob], intent: CommandIntent?, rules: String) {
        self.scene = scene
        self.blobs = blobs
        self.intent = intent
        self.rules = rules
        var values: [(String, UUID, ConversationTarget)] = []
        var number = 0
        for blob in scene.blobs {
            let projectIndex = (scene.blobs.firstIndex { $0.id == blob.id } ?? 0) + 1
            let included = blobs.contains { $0.id == blob.id }
            for conversation in blob.conversations {
                number += 1
                if included { values.append(("c\(number)", blob.id, .existing(conversation.id))) }
            }
            if included { values.append((blobs.count == 1 ? "new" : "new:p\(projectIndex)", blob.id, .new)) }
        }
        self.values = values
    }

    var question: DecisionQuestion {
        DecisionQuestion(name: "conversation", instructions: rules,
                         choices: values.map { DecisionChoice(value: $0.value, description: description($0.projectId, $0.target)) })
    }

    /// Whether there is a choice at all: work always has one (a conversation or a new one); a status question or a
    /// cancellation only with several conversations.
    func needsAsking(for projectId: UUID, kind: DecidingCommandParser.Kind) -> Bool {
        let existing = values.filter { $0.projectId == projectId && $0.target != .new }.count
        return kind == .work ? existing > 0 : existing > 1
    }

    private func description(_ projectId: UUID, _ target: ConversationTarget) -> String {
        let blob = scene.blobs.first { $0.id == projectId }
        var item: [String: Any] = ["project": blob?.name ?? ""]
        switch target {
        case .existing(let id):
            guard let c = blob?.conversations.first(where: { $0.id == id }) else { break }
            item["first_task"] = c.title
            item["status"] = c.status
            item["running"] = c.running
            if let task = c.lastTask { item["latest_task"] = task }
            if let answer = c.agentAnswer { item["agent_answer"] = answer }
            if let waiting = c.waitingFor { item["waiting_for"] = waiting }
        case .new, .latest:
            item["new_conversation"] = true
        }
        return Self.json(item)
    }

    /// The user's side: the utterance, the addressee (or every project) and the recent lines, as one JSON message.
    func input(_ utterance: String, asked: CommandScene.ConversationQuestion? = nil) -> [String] {
        var context: [String: Any] = ["utterance": utterance]
        if blobs.count == 1, let blob = blobs.first {
            context["project"] = blob.name
        } else {
            context["projects"] = scene.blobs.map { blob -> [String: Any] in
                var item: [String: Any] = ["name": blob.name, "color": blob.color.name(inLanguage: scene.userLanguage).lowercased()]
                if !blob.aliases.isEmpty { item["aliases"] = blob.aliases }
                return item
            }
            if let last = scene.lastAddressed, let blob = scene.blobs.first(where: { $0.id == last.id }) {
                context["last_addressed"] = ["project": blob.name, "seconds_ago": last.secondsAgo] as [String: Any]
            }
        }
        if let intent { context["intent"] = Self.intentName(intent) }
        if let asked { context["asked"] = ["question": asked.asked, "waiting_command": asked.command] }
        if !scene.recent.isEmpty { context["recent"] = scene.recent.map { ["speaker": $0.speaker, "text": $0.text] } }
        return [Self.json(context)]
    }

    /// The options of a pending question plus `other`, and what each value means.
    func resolution(_ pending: CommandScene.ConversationQuestion) -> (question: DecisionQuestion, targets: [String: ConversationTarget])? {
        let options = values.filter { value in pending.options.contains(value.target) && value.projectId == pending.projectId }
        guard options.count >= 2 else { return nil }
        var choices = options.map { DecisionChoice(value: $0.value, description: description($0.projectId, $0.target)) }
        choices.append(DecisionChoice(value: Self.other, description: Self.json(["not_an_answer": true])))
        let targets = Dictionary(options.map { ($0.value, $0.target) }, uniquingKeysWith: { a, _ in a })
        return (DecisionQuestion(name: "conversation_answer", instructions: rules, choices: choices), targets)
    }

    /// The answer for one project: its options renormalized, likeliest first. A status question or a cancellation
    /// never goes to a new conversation.
    func decision(_ reply: DecisionReply, projectId: UUID, kind: DecidingCommandParser.Kind,
                  parserTarget: ConversationTarget) -> ConversationDecision? {
        guard let answer = reply.answers.first, !answer.refused else { return nil }
        let probability = Dictionary(answer.probabilities.map { ($0.value, $0.probability) }, uniquingKeysWith: { a, _ in a })
        var options = values.filter { $0.projectId == projectId && (kind == .work || $0.target != .new) }
            .map { ConversationDecision.Option(target: $0.target, probability: probability[$0.value] ?? 0) }
        let total = options.map(\.probability).reduce(0, +)
        guard total > 0 else { return nil }
        for index in options.indices { options[index].probability /= total }
        options.sort { $0.probability > $1.probability }
        return ConversationDecision(options: options, confidence: answer.confidence, parserTarget: parserTarget)
    }

    static func intentName(_ intent: CommandIntent) -> String {
        switch intent {
        case .instruct: "instruct"
        case .refine: "refine"
        case .cancelTask: "cancel_task"
        case .status: "status"
        default: "other"
        }
    }

    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
