import CoreGraphics
import Foundation

/// What the user wants (D32).
nonisolated enum CommandIntent: Sendable, Equatable {
    /// The blob was only called.
    case attention
    /// New work for the agent.
    case instruct(String)
    /// Correction of the current task ("no, change the sidebar instead").
    case refine(String)
    /// Explicit cancellation of the running task.
    case cancelTask
    /// Stop voice output. Never cancels agent work.
    case stopSpeaking
    case showResult
    case collapse
    case status
    /// "A new blob", "create a project Shop". The name may be empty.
    case newBlob(name: String)
    /// Not a command the app can act on: `ParsedCommand.question` says what to ask.
    case unclear
}

/// The project addressed last, and when.
nonisolated struct AddressContext: Sendable, Equatable {
    var projectId: UUID
    var at: Date
}

/// The parser's answer: what to do, and to whom.
nonisolated struct ParsedCommand: Sendable, Equatable {
    var intent: CommandIntent
    /// One id: the addressee. Several: ambiguous, ask. None: nobody (or the command is not for a project).
    var projectIds: [UUID]
    /// A short question for the user when the addressee or the command is unclear.
    var question: String?
    /// Which agent conversation of the project: the latest, a new one, or an older one to return to (D33, D34).
    var conversation: ConversationTarget
    /// How the conversation was chosen by a decision model, when one was asked (D46).
    var decision: ConversationDecision?
    /// The conversation is a close call between these: ask the user before doing anything (D46).
    var conversationOptions: [ConversationTarget] = []
    /// The utterance answers the app's question which conversation was meant: `conversation` is the answer.
    var answersConversationQuestion = false

    init(_ intent: CommandIntent, projectIds: [UUID] = [], question: String? = nil,
         conversation: ConversationTarget = .latest) {
        self.intent = intent
        self.projectIds = projectIds
        self.question = question
        self.conversation = conversation
    }

    var startsNewConversation: Bool { conversation == .new }
}

/// Everything the parser may know about the screen and the conversation. Only names, colors, places and short
/// statuses: never source code (spec §12).
nonisolated struct CommandScene: Sendable, Equatable {
    nonisolated struct Blob: Sendable, Equatable {
        var id: UUID
        var name: String
        var aliases: [String]
        var color: BlobColor
        /// Position on screen, 0...1 from the left and from the top; nil when unknown.
        var position: CGPoint?
        var lastTask: String?
        /// `TaskStatus` raw value.
        var lastTaskStatus: String?
        /// The project's agent conversations, oldest first; the last one is where the user was last.
        var conversations: [ConversationInfo] = []
        /// The agent's last answer (both ends of it when long) when its last task finished; the model judges whether
        /// it asks the user something.
        var agentAnswer: String?
    }

    nonisolated struct ConversationInfo: Sendable, Equatable {
        var id: UUID
        var title: String
        /// `TaskStatus` raw value.
        var status: String
        var running: Bool
        /// The agent's last answer in this conversation when its last task finished.
        var agentAnswer: String?
        /// The latest task's text, when there is more than one task (the title is the first one).
        var lastTask: String?
        /// What the agent asks permission for right now.
        var waitingFor: String?
    }

    /// The app asked which conversation of a project was meant and holds the command (D46).
    nonisolated struct ConversationQuestion: Sendable, Equatable {
        var projectId: UUID
        var options: [ConversationTarget]
        /// What the app asked, as the user heard it.
        var asked: String
        /// The waiting command, as data (English).
        var command: String
    }

    var blobs: [Blob]
    /// The previous addressee and how long ago it was addressed.
    var lastAddressed: (id: UUID, secondsAgo: Int)?
    /// The app asked "X or Y?" and is waiting for the answer.
    var clarification: (candidates: [UUID], command: String)?
    /// Last lines of the conversation, oldest first.
    var recent: [Line]
    /// The voice and command language (BCP 47, D39), for questions when the utterance doesn't show it.
    var userLanguage: String = VoiceLanguage.current()
    var conversationQuestion: ConversationQuestion?

    nonisolated struct Line: Sendable, Equatable {
        /// "user", "app", or the project's name.
        var speaker: String
        var text: String
    }

    static func == (a: CommandScene, b: CommandScene) -> Bool {
        a.blobs == b.blobs && a.lastAddressed?.id == b.lastAddressed?.id
            && a.lastAddressed?.secondsAgo == b.lastAddressed?.secondsAgo
            && a.clarification?.candidates == b.clarification?.candidates
            && a.clarification?.command == b.clarification?.command && a.recent == b.recent
            && a.userLanguage == b.userLanguage && a.conversationQuestion == b.conversationQuestion
    }
}

/// Turns an utterance into a command. Implementations are swappable: a hosted LLM now, an on-device model later.
nonisolated protocol CommandParser: Sendable {
    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand
}

/// A language model that answers with JSON matching a schema. The only thing a new model backend implements.
nonisolated protocol LanguageModel: Sendable {
    var displayName: String { get }
    /// `schema` is a JSON Schema document (strict: every property required, no extra properties).
    func respond(instructions: String, input: String, schemaName: String, schema: String) async throws -> String
    /// The same answer with what it cost, when the backend reports it (evals measure tokens and price).
    func respondWithUsage(instructions: String, input: String, schemaName: String, schema: String) async throws -> LanguageModelReply
}

extension LanguageModel {
    func respondWithUsage(instructions: String, input: String, schemaName: String, schema: String) async throws -> LanguageModelReply {
        LanguageModelReply(text: try await respond(instructions: instructions, input: input, schemaName: schemaName, schema: schema))
    }
}

/// Tokens of one model call, as the provider counts them.
nonisolated struct ModelUsage: Sendable, Equatable, Codable {
    var inputTokens = 0
    /// Part of `inputTokens` served from the provider's prompt cache (cheaper).
    var cachedInputTokens = 0
    var outputTokens = 0
    /// Part of `outputTokens` spent on reasoning.
    var reasoningTokens = 0
}

nonisolated struct LanguageModelReply: Sendable {
    var text: String
    var usage: ModelUsage?
}

nonisolated struct CommandParseError: Error, LocalizedError {
    var message: String
    /// The provider's HTTP status, when the error is an HTTP answer.
    var statusCode: Int? = nil
    var errorDescription: String? { message }
}

/// `CommandParser` over any `LanguageModel`: builds the prompt, asks for JSON by schema, maps it back.
nonisolated struct ModelCommandParser: CommandParser {
    var model: any LanguageModel
    /// The rules in effect (a person's version or the built-in one), read for every utterance.
    var rules: @Sendable () -> String = { BuiltInPrompts.text(.commands) }

    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand {
        let prompt = CommandPrompt(scene: scene, rules: rules())
        let json = try await model.respond(instructions: prompt.instructions, input: utterance,
                                           schemaName: "blob_command", schema: CommandPrompt.schema)
        return try prompt.decode(json)
    }
}

/// The prompt, the schema and the decoding shared by every model backend. Projects get short ids (p1, p2…).
nonisolated struct CommandPrompt: Sendable {
    let scene: CommandScene
    let rules: String
    private let ids: [String: UUID]
    private let conversationIds: [String: UUID]

    init(scene: CommandScene, rules: String = BuiltInPrompts.text(.commands)) {
        self.scene = scene
        self.rules = rules
        var ids: [String: UUID] = [:]
        for (index, blob) in scene.blobs.enumerated() { ids["p\(index + 1)"] = blob.id }
        self.ids = ids
        var conversationIds: [String: UUID] = [:]
        for conversation in scene.blobs.flatMap(\.conversations) {
            conversationIds["c\(conversationIds.count + 1)"] = conversation.id
        }
        self.conversationIds = conversationIds
    }

    private func shortId(_ id: UUID) -> String? { ids.first { $0.value == id }?.key }

    static let intents = ["instruct", "refine", "cancel_task", "stop_speaking", "show_result", "collapse", "status",
                          "attention", "new_blob", "unclear"]

    static var schema: String {
        let intentList = intents.map { "\"\($0)\"" }.joined(separator: ",")
        return """
            {"type":"object","additionalProperties":false,
             "required":["intent","project_ids","command","conversation","new_blob_name","question"],
             "properties":{
               "intent":{"type":"string","enum":[\(intentList)]},
               "project_ids":{"type":"array","items":{"type":"string"}},
               "command":{"type":"string"},
               "conversation":{"type":"string"},
               "new_blob_name":{"type":["string","null"]},
               "question":{"type":["string","null"]}}}
            """
    }

    /// The rules, then the situation as JSON. No natural language comes from code: the rules are the only text.
    var instructions: String {
        rules.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\nSituation:\n" + contextJSON
    }

    var contextJSON: String {
        let projects: [[String: Any]] = scene.blobs.map { blob in
            var item: [String: Any] = ["id": shortId(blob.id) ?? "?", "name": blob.name,
                                       "color": blob.color.rawValue,
                                       "color_in_user_language": blob.color.name(inLanguage: scene.userLanguage).lowercased()]
            if !blob.aliases.isEmpty { item["aliases"] = blob.aliases }
            if let place = place(blob.id) { item["place"] = place }
            if let task = blob.lastTask {
                item["last_task"] = ["text": task, "status": blob.lastTaskStatus ?? ""] as [String: Any]
            }
            if blob.conversations.isEmpty, let answer = blob.agentAnswer { item["agent_answer"] = answer }
            if !blob.conversations.isEmpty {
                item["conversations"] = blob.conversations.map { c -> [String: Any] in
                    var conversation: [String: Any] = ["id": conversationIds.first { $0.value == c.id }?.key ?? "?",
                                                       "title": c.title, "status": c.status, "running": c.running]
                    if let answer = c.agentAnswer { conversation["agent_answer"] = answer }
                    return conversation
                }
            }
            return item
        }
        var context: [String: Any] = ["projects": projects, "user_language": scene.userLanguage]
        if let last = scene.lastAddressed, let id = shortId(last.id) {
            context["last_addressed"] = ["id": id, "seconds_ago": last.secondsAgo] as [String: Any]
        }
        if let pending = scene.clarification {
            context["clarification"] = ["candidates": pending.candidates.compactMap(shortId),
                                        "pending_command": pending.command] as [String: Any]
        }
        if !scene.recent.isEmpty {
            context["recent"] = scene.recent.map { ["speaker": $0.speaker, "text": $0.text] }
        }
        return Self.json(context)
    }

    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Where the blob is: coordinates, the side and height in words, and whether it is the outermost one.
    /// Neighbours closer than `margin` along an axis are a tie, so neither is "topmost".
    func place(_ id: UUID, margin: CGFloat = 0.06) -> [String: Any]? {
        guard let p = scene.blobs.first(where: { $0.id == id })?.position else { return nil }
        let horizontal = p.x < 1.0 / 3 ? "left" : p.x > 2.0 / 3 ? "right" : "center"
        let vertical = p.y < 1.0 / 3 ? "top" : p.y > 2.0 / 3 ? "bottom" : "middle"
        var place: [String: Any] = ["x": (p.x * 100).rounded() / 100, "y": (p.y * 100).rounded() / 100,
                                    "side": horizontal, "height": vertical]
        let others = scene.blobs.filter { $0.id != id }.compactMap(\.position)
        if !others.isEmpty {
            var extremes: [String] = []
            if others.allSatisfy({ $0.y - p.y > margin }) { extremes.append("topmost") }
            if others.allSatisfy({ p.y - $0.y > margin }) { extremes.append("bottommost") }
            if others.allSatisfy({ $0.x - p.x > margin }) { extremes.append("leftmost") }
            if others.allSatisfy({ p.x - $0.x > margin }) { extremes.append("rightmost") }
            if !extremes.isEmpty { place["outermost"] = extremes }
        }
        return place
    }

    private func conversationTarget(_ value: String?) -> ConversationTarget {
        guard let value = value?.trimmingCharacters(in: .whitespaces).lowercased() else { return .latest }
        if value == "new" { return .new }
        if let id = conversationIds[value] { return .existing(id) }
        return .latest
    }

    private struct Answer: Decodable {
        var intent: String
        var project_ids: [String]
        var command: String
        var conversation: String?
        var new_blob_name: String?
        var question: String?
    }

    func decode(_ json: String) throws -> ParsedCommand {
        let answer: Answer
        do {
            answer = try JSONDecoder().decode(Answer.self, from: Data(json.utf8))
        } catch {
            throw CommandParseError(message: String(localized: "The model's answer doesn't match the schema: \(VoicePrompt.clip(json, 120))"))
        }
        var seen = Set<UUID>()
        let projectIds = answer.project_ids.compactMap { ids[$0] }.filter { seen.insert($0).inserted }
        let command = answer.command.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = answer.question?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let intent: CommandIntent
        switch answer.intent {
        case "instruct": intent = command.isEmpty ? .attention : .instruct(command)
        case "refine": intent = command.isEmpty ? .attention : .refine(command)
        case "cancel_task": intent = .cancelTask
        case "stop_speaking": intent = .stopSpeaking
        case "show_result": intent = .showResult
        case "collapse": intent = .collapse
        case "status": intent = .status
        case "attention": intent = .attention
        case "new_blob": intent = .newBlob(name: answer.new_blob_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        default: intent = .unclear
        }
        return ParsedCommand(intent, projectIds: projectIds, question: question,
                             conversation: conversationTarget(answer.conversation))
    }
}

nonisolated private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
