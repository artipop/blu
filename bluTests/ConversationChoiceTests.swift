import Foundation
import Testing
@testable import blu

/// A decision model that answers from a script and remembers what it was asked.
nonisolated final class ScriptedDecisionModel: DecisionModel, @unchecked Sendable {
    private let lock = NSLock()
    private let answer: @Sendable (DecisionQuestion) -> [String: Double]
    private(set) var asked: [(input: [String], question: DecisionQuestion)] = []

    /// `answer` gives the probability of each value; the likeliest is the choice.
    init(_ answer: @escaping @Sendable (DecisionQuestion) -> [String: Double]) { self.answer = answer }

    var displayName: String { "scripted" }
    var calls: Int { lock.withLock { asked.count } }
    var questions: [DecisionQuestion] { lock.withLock { asked.map(\.question) } }

    func decide(input: [String], questions: [DecisionQuestion]) async throws -> DecisionReply {
        lock.withLock { for q in questions { asked.append((input, q)) } }
        return DecisionReply(answers: questions.map { question in
            let p = answer(question)
            let probabilities = question.choices.map { DecisionAnswer.Probability(value: $0.value, probability: p[$0.value] ?? 0) }
            return DecisionAnswer(name: question.name, choice: probabilities.max { $0.probability < $1.probability }?.value,
                                  probabilities: probabilities, confidence: nil)
        }, usage: nil)
    }
}

/// A parser that always answers the same command for the first project.
nonisolated struct FixedParser: CommandParser {
    var intent: CommandIntent
    var conversation: ConversationTarget = .latest
    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand {
        ParsedCommand(intent, projectIds: [scene.blobs[0].id], conversation: conversation)
    }
}

@Suite("Conversation choice")
struct ConversationChoiceTests {
    let projectId = UUID()
    let first = UUID(), second = UUID()

    func scene(conversations: Int) -> CommandScene {
        let infos = [(first, "Fix the login form"), (second, "Write the release notes")].prefix(conversations).map {
            CommandScene.ConversationInfo(id: $0.0, title: $0.1, status: "completed", running: false)
        }
        return CommandScene(blobs: [CommandScene.Blob(id: projectId, name: "Shop", aliases: [], color: .green,
                                                      conversations: Array(infos))],
                            recent: [CommandScene.Line(speaker: "user", text: "earlier words")])
    }

    func parser(_ intent: CommandIntent, _ model: ScriptedDecisionModel, margin: Double = 0.3,
                mode: ConversationChooserMode = .afterParse) -> DecidingCommandParser {
        DecidingCommandParser(parser: FixedParser(intent: intent), model: model, rules: { "rules" },
                              settings: { ConversationChoiceSettings(mode: mode, askMargin: margin) })
    }

    @Test func decodesTheDecisionsAnswer() throws {
        let json = #"[{"type":"choice","name":"conversation","choice":"new","probabilities":[{"value":"c1","probability":0.2},{"value":"new","probability":0.8}],"confidence":0.6},{"type":"refusal","name":"other"}]"#
        let answers = OpenAIDecisionsModel.answers(try JSONSerialization.jsonObject(with: Data(json.utf8)))
        #expect(answers.count == 2)
        #expect(answers[0].choice == "new")
        #expect(answers[0].probabilities == [.init(value: "c1", probability: 0.2), .init(value: "new", probability: 0.8)])
        #expect(answers[0].confidence == 0.6)
        #expect(answers[1].refused)
    }

    @Test func noConversationsMeansNewWithoutAsking() async throws {
        let model = ScriptedDecisionModel { _ in [:] }
        let parsed = try await parser(.instruct("Add a cart"), model).parse("add a cart", scene: scene(conversations: 0))
        #expect(parsed.conversation == .new)
        #expect(model.calls == 0)
    }

    @Test func clearLeaderIsTaken() async throws {
        let model = ScriptedDecisionModel { _ in ["c1": 0.1, "c2": 0.85, "new": 0.05] }
        let parsed = try await parser(.instruct("Add a section"), model).parse("add a section", scene: scene(conversations: 2))
        #expect(parsed.conversation == .existing(second))
        #expect(parsed.conversationOptions.isEmpty)
        #expect(parsed.decision?.parserTarget == .latest)
        let question = try #require(model.questions.first)
        #expect(question.choices.map(\.value) == ["c1", "c2", "new"])
        #expect(question.instructions == "rules")
        // Descriptions and input are JSON data.
        #expect(try JSONSerialization.jsonObject(with: Data((question.choices[0].description ?? "").utf8)) is [String: Any])
    }

    @Test func closeCallAsksBetweenTheTwoLikeliest() async throws {
        let model = ScriptedDecisionModel { _ in ["c1": 0.45, "new": 0.40, "c2": 0.15] }
        let parsed = try await parser(.instruct("Check the prices"), model).parse("check the prices", scene: scene(conversations: 2))
        #expect(parsed.conversationOptions == [.existing(first), .new])
        #expect(parsed.decision?.asked == true)
        // Zero never asks.
        let never = try await parser(.instruct("Check the prices"), model, margin: 0).parse("check the prices", scene: scene(conversations: 2))
        #expect(never.conversationOptions.isEmpty)
        #expect(never.conversation == .existing(first))
    }

    @Test func statusNeverGoesToANewConversation() async throws {
        let model = ScriptedDecisionModel { _ in ["c1": 0.3, "c2": 0.1, "new": 0.6] }
        let parsed = try await parser(.status, model).parse("how is it going", scene: scene(conversations: 2))
        #expect(parsed.conversation == .existing(first))
        #expect(parsed.decision?.options.map(\.target) == [.existing(first), .existing(second)])
        #expect(abs((parsed.decision?.options.first?.probability ?? 0) - 0.75) < 1e-9)
        // With one conversation there is nothing to choose.
        _ = try await parser(.status, model).parse("how is it going", scene: scene(conversations: 1))
        #expect(model.calls == 1)
    }

    @Test func concurrentModeKeepsTheParsersProject() async throws {
        let other = UUID(), otherConversation = UUID()
        var scene = scene(conversations: 1)
        scene.blobs.append(CommandScene.Blob(id: other, name: "Blog", aliases: [], color: .red,
                                             conversations: [.init(id: otherConversation, title: "Draft a post",
                                                                   status: "running", running: true)]))
        let model = ScriptedDecisionModel { _ in ["c1": 0.2, "new:p1": 0.1, "c2": 0.7, "new:p2": 0.0] }
        let parsed = try await parser(.instruct("Rename the button"), model, mode: .concurrent).parse("rename it", scene: scene)
        #expect(model.questions.first?.choices.map(\.value) == ["c1", "new:p1", "c2", "new:p2"])
        // Blog's conversation is likelier, but the parser addressed Shop: only Shop's options count.
        #expect(parsed.conversation == .existing(first))
        #expect(parsed.conversationOptions.isEmpty)
    }

    @Test func answerToTheQuestionPicksAnOption() async throws {
        var scene = scene(conversations: 2)
        scene.conversationQuestion = .init(projectId: projectId, options: [.existing(first), .new],
                                           asked: "Is it about “Fix the login form” or a new conversation?",
                                           command: "task: Check the prices")
        let model = ScriptedDecisionModel { q in q.name == "conversation_answer" ? ["new": 0.9, "c1": 0.05, "other": 0.05] : [:] }
        let parsed = try await parser(.instruct("unused"), model).parse("a new one", scene: scene)
        #expect(parsed.answersConversationQuestion)
        #expect(parsed.conversation == .new)
        #expect(model.questions.first?.choices.map(\.value) == ["c1", "new", "other"])

        // Not an answer: parsed as a command of its own.
        let unrelated = ScriptedDecisionModel { q in q.name == "conversation_answer" ? ["other": 1] : ["c2": 1] }
        let command = try await parser(.instruct("Delete the logs"), unrelated).parse("delete the logs", scene: scene)
        #expect(!command.answersConversationQuestion)
        #expect(command.intent == .instruct("Delete the logs"))
        #expect(command.conversation == .existing(second))
    }

    @Test func settingsComeFromDefaults() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        #expect(ConversationChoiceSettings.current(defaults) == ConversationChoiceSettings())
        defaults.set("concurrent", forKey: ConversationChoiceSettings.modeKey)
        defaults.set(0.15, forKey: ConversationChoiceSettings.askMarginKey)
        #expect(ConversationChoiceSettings.current(defaults) == ConversationChoiceSettings(mode: .concurrent, askMargin: 0.15))
    }

    @Test func decisionModelsAreListedByName() {
        #expect(OpenAIModelProvider.supports(OpenAIModelProvider.fallbackDecisionModel, .decisions))
        #expect(!OpenAIModelProvider.supports(OpenAIModelProvider.fallbackCommandModel, .decisions))
    }
}

@Suite("Conversation choice in the app")
@MainActor
struct ConversationChoiceAppTests {
    @Test func closeCallIsAskedAndTheAnswerRunsTheWaitingCommand() async throws {
        let lantern = Project(name: "Lantern", color: .blue, sortIndex: 0)
        let store = try DatabaseStore.inMemory()
        try store.upsert(lantern)
        let decisions = ScriptedDecisionModel { q in
            q.name == "conversation_answer" ? ["new": 0.9, "other": 0.1] : ["c1": 0.5, "new": 0.5]
        }
        let parser = DecidingCommandParser(parser: RuleCommandParser(), model: decisions, rules: { "rules" },
                                           settings: { ConversationChoiceSettings(mode: .afterParse, askMargin: 0.3) })
        let model = AppModel(projectStore: store, taskStore: store,
                             registry: AgentRegistry([MockAgentAdapter(step: .milliseconds(10))]), parser: parser,
                             voice: UnavailableVoiceSession(), defaults: UserDefaults(suiteName: UUID().uuidString)!)
        model.soundsEnabled = false
        model.load(seedIfEmpty: false)

        await model.handleCommand("Blue, make a menu")
        #expect(decisions.calls == 0)
        #expect(await waitUntil { model.orchestrator.latestTask(for: lantern.id)?.status == .completed })

        await model.handleCommand("Blue, add a footer")
        #expect(model.orchestrator.tasks.count == 1)
        #expect(model.conversationChoice?.options.count == 2)

        await model.handleCommand("a new one")
        #expect(model.conversationChoice == nil)
        let conversations = model.orchestrator.conversations(for: lantern.id)
        #expect(conversations.count == 2)
        #expect(model.orchestrator.latestTask(for: lantern.id)?.instruction == "add a footer")
    }
}
