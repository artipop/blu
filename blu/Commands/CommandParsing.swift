import CoreGraphics
import Foundation

/// What the user wants (D32).
nonisolated enum CommandIntent: Sendable, Equatable {
    /// The blob was only called.
    case attention
    /// New work for the agent.
    case instruct(String)
    /// Correction of the current task ("нет, поменяй боковую панель").
    case refine(String)
    /// Explicit cancellation of the running task.
    case cancelTask
    /// Stop voice output. Never cancels agent work.
    case stopSpeaking
    case showResult
    case collapse
    case status
    /// "Новое пятно", "создай проект Магазин". The name may be empty.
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
/// statuses: never source code (ТЗ §12).
nonisolated struct CommandScene: Sendable, Equatable {
    nonisolated struct Blob: Sendable, Equatable {
        var id: UUID
        var name: String
        var aliases: [String]
        var color: BlobColor
        /// Position on screen, 0...1 from the left and from the top; nil when unknown.
        var position: CGPoint?
        var lastTask: String?
        var lastTaskStatus: String?
        /// The project's agent conversations, oldest first; the last one is where the user was last.
        var conversations: [ConversationInfo] = []
        /// The end of the agent's last answer when it asked the user something.
        var agentQuestion: String?
    }

    nonisolated struct ConversationInfo: Sendable, Equatable {
        var id: UUID
        var title: String
        var status: String
        var running: Bool
        var agentQuestion: String?
    }

    var blobs: [Blob]
    /// The previous addressee and how long ago it was addressed.
    var lastAddressed: (id: UUID, secondsAgo: Int)?
    /// The app asked "X или Y?" and is waiting for the answer.
    var clarification: (candidates: [UUID], command: String)?
    /// Last lines of the conversation, oldest first ("Вы: …", "LEDFIT: …").
    var recent: [String]

    static func == (a: CommandScene, b: CommandScene) -> Bool {
        a.blobs == b.blobs && a.lastAddressed?.id == b.lastAddressed?.id
            && a.lastAddressed?.secondsAgo == b.lastAddressed?.secondsAgo
            && a.clarification?.candidates == b.clarification?.candidates
            && a.clarification?.command == b.clarification?.command && a.recent == b.recent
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
}

nonisolated struct CommandParseError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// `CommandParser` over any `LanguageModel`: builds the prompt, asks for JSON by schema, maps it back.
nonisolated struct ModelCommandParser: CommandParser {
    var model: any LanguageModel

    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand {
        let prompt = CommandPrompt(scene: scene)
        let json = try await model.respond(instructions: prompt.instructions, input: utterance,
                                           schemaName: "blob_command", schema: CommandPrompt.schema)
        return try prompt.decode(json)
    }
}

/// The prompt, the schema and the decoding shared by every model backend. Projects get short ids (p1, p2…).
nonisolated struct CommandPrompt: Sendable {
    let scene: CommandScene
    private let ids: [String: UUID]
    private let conversationIds: [String: UUID]

    init(scene: CommandScene) {
        self.scene = scene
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

    var instructions: String {
        var lines = [
            "Ты разбираешь реплику пользователя приложения Voice Blobs. Проекты показаны цветными пятнами на экране, к ним обращаются голосом или текстом: по имени (в любом падеже, с оговорками), псевдониму, цвету или месту на экране («левый верхний», «тот, что справа»).",
            "Реплика — часто расшифровка речи: в ней бывают обрывки, повторы, слова-паразиты и ошибки распознавания. Не выдумывай того, чего не было сказано.",
            "",
            "Проекты:",
        ]
        if scene.blobs.isEmpty { lines.append("- нет ни одного проекта") }
        for blob in scene.blobs {
            var line = "- id \(shortId(blob.id) ?? "?"): «\(blob.name)», цвет \(blob.color.displayName.lowercased())"
            if !blob.aliases.isEmpty { line += ", ещё зовут: " + blob.aliases.joined(separator: ", ") }
            if let place = placeDescription(blob.id) { line += ". Место: \(place)" }
            if let task = blob.lastTask {
                line += ". Последняя задача: «\(task)»" + (blob.lastTaskStatus.map { " — \($0)" } ?? "")
            }
            if let question = blob.agentQuestion, blob.conversations.isEmpty { line += ". Агент ждёт ответа: «\(question)»" }
            if !blob.conversations.isEmpty {
                line += ". Разговоры с агентом (последний — текущий):"
                for c in blob.conversations {
                    var item = "\n    - \(conversationIds.first { $0.value == c.id }?.key ?? "?"): «\(c.title)» — \(c.status)"
                    if c.running { item += ", идёт сейчас" }
                    if let q = c.agentQuestion { item += ". Агент ждёт ответа: «\(q)»" }
                    line += item
                }
            }
            lines.append(line)
        }
        lines.append("")
        if let last = scene.lastAddressed, let id = shortId(last.id) {
            lines.append("Последнее обращение: \(id), \(last.secondsAgo) с назад.")
        }
        if let pending = scene.clarification {
            let ids = pending.candidates.compactMap(shortId).joined(separator: ", ")
            lines.append("Приложение переспросило, кого имели в виду: \(ids). Команда ждёт: «\(pending.command)». Реплика, скорее всего, ответ на этот вопрос; если выбран проект, верни отложенную команду.")
        }
        if !scene.recent.isEmpty {
            lines.append("Недавний разговор:")
            lines += scene.recent.map { "  \($0)" }
        }
        lines += [
            "",
            "Ответ:",
            "- project_ids: один id, если адресат ясен; несколько, если подходят несколько и выбрать нельзя; пусто, если адресат не ясен. Без явного адресата бери последнее обращение, если оно было не больше 90 с назад. Сам не выбирай наугад.",
            "- Место на экране: у каждого пятна указано, где оно и какое оно среди остальных («выше всех», «правее всех»). «Верхний», «тот, что сверху» — пятно выше всех; «правый» — правее всех и так далее. Если подходит ровно одно пятно, это адресат.",
            "- intent: instruct — новая работа для агента; refine — уточнение или исправление текущей задачи («нет, …»); cancel_task — только явная отмена задачи («останови задачу», «отмени»); stop_speaking — «замолчи», «стоп», «тихо» (это не отмена задачи); show_result; collapse — «сверни», «закрой»; status — вопрос пользователя о состоянии работы самого агента в проекте: идёт ли, готово ли, чем занят, как идут его задачи и разговоры («что у тебя», «как дела»). Просьба к агенту что-то посмотреть, найти, показать или выяснить — это instruct, даже если она звучит как вопрос («посмотри, какие ветки есть в репозитории» — instruct); attention — проект только позвали; new_blob — создать новое пятно или проект (имя, если сказано, в new_blob_name); unclear — непонятно, что делать.",
            "- Ответ на вопрос агента («первое», «да, давай») — instruct тому проекту, формулировка понятная агенту без контекста разговора (например «Вариант 1: поставить тег 0.7.64»).",
            "- conversation (для instruct, refine, cancel_task, status): к какому разговору с агентом относится реплика. continue — к текущему (последнему): отвечает на вопрос агента («первое», «да», «тег»), уточняет или продолжает ту же работу («ещё», «и тесты к этому», «теперь то же для…»). id разговора (c1, c2…) — если реплика продолжает или касается другого, более старого разговора («вернись к версии», «что с README?», «отмени README»). new — новая работа про другое: другая часть проекта, другая цель, не отвечает ни на один вопрос агента (например, разговор про версию, а просят README — это new). Если у проекта ещё не было задач — new. Явная просьба вести работу отдельно или параллельно с текущей — new, даже если другая работа ещё идёт. Пример: агент чинит вход в приложение, а пользователь говорит «а пока, отдельно, проверь, какие зависимости устарели» — new. Не путай «тот же проект» с «той же работой»: новая просьба к тому же проекту на другую тему — это new, а не continue. Для остальных intent — continue.",
            "- command: задача для агента — так, как её написал бы аккуратный человек: ясная, законченная, понятная без контекста голосового разговора. Повелительное наклонение («Обнови…», «Покажи…»); вопрос к агенту — понятным вопросом. Убери обращение, слова-паразиты, оговорки, повторы и обрывки. Убери слова о том, как запускать работу (новая задача, сессия, разговор, «отдельно», «параллельно»): это решает conversation, а не агент. Пример: «создай новую задачу в новой сессии и почини форму входа» → command «Почини форму входа». Исправь очевидные ошибки распознавания, в том числе названия инструментов и технологий, записанные по-русски на слух. Если из недавнего разговора или задач проекта ясно, о чём речь (сервис, доска, файл), добавь это. Сохрани все уточнения из сказанного: чьё, где, какое, сколько, за какой срок — убирать можно только шум. Не упоминай проект: агент уже работает в его папке. Ничего не выдумывай сверх сказанного. Для intent без текста — пустая строка.",
            "- question: короткий вопрос пользователю по-русски, если project_ids пусто или их несколько, или intent unclear; иначе null.",
        ]
        return lines.joined(separator: "\n")
    }

    /// "справа вверху экрана; выше всех, правее всех" — the place in words, relative to the screen and the other
    /// blobs. Neighbours closer than `margin` along an axis are a tie, so neither is "выше всех".
    func placeDescription(_ id: UUID, margin: CGFloat = 0.06) -> String? {
        guard let p = scene.blobs.first(where: { $0.id == id })?.position else { return nil }
        let horizontal = p.x < 1.0 / 3 ? "слева" : p.x > 2.0 / 3 ? "справа" : "по центру"
        let vertical = p.y < 1.0 / 3 ? "вверху" : p.y > 2.0 / 3 ? "внизу" : "посередине по высоте"
        var parts = ["\(horizontal) \(vertical) экрана"]
        let others = scene.blobs.filter { $0.id != id }.compactMap(\.position)
        if !others.isEmpty {
            var extremes: [String] = []
            if others.allSatisfy({ $0.y - p.y > margin }) { extremes.append("выше всех") }
            if others.allSatisfy({ p.y - $0.y > margin }) { extremes.append("ниже всех") }
            if others.allSatisfy({ $0.x - p.x > margin }) { extremes.append("левее всех") }
            if others.allSatisfy({ p.x - $0.x > margin }) { extremes.append("правее всех") }
            if !extremes.isEmpty { parts.append(extremes.joined(separator: ", ")) }
        }
        return parts.joined(separator: "; ")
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
            throw CommandParseError(message: "Модель ответила не по схеме: \(VoicePrompt.clip(json, 120))")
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
