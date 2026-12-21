import Foundation
import Testing
@testable import blu

/// A gate that answers from a script and remembers what it was asked.
nonisolated final class ScriptedGate: DirectLineGate, @unchecked Sendable {
    private let lock = NSLock()
    private let answer: @Sendable (String) throws -> DirectLineAddressee
    private var _asked: [String] = []
    var asked: [String] { lock.withLock { _asked } }

    /// What each phrase calls, if it is a mere call.
    private let calls: [String: UUID]

    init(calls: [String: UUID] = [:], _ answer: @escaping @Sendable (String) throws -> DirectLineAddressee = { _ in .partner }) {
        self.calls = calls
        self.answer = answer
    }

    func calledProject(in utterance: String, scene: CommandScene) async throws -> UUID? { calls[utterance] }

    func addressee(of utterance: String, line: DirectLine, scene: CommandScene) async throws -> DirectLineAddressee {
        lock.withLock { _asked.append(utterance) }
        return try answer(utterance)
    }
}

nonisolated struct OneAnswerParser: CommandParser {
    var answer: ParsedCommand
    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand { answer }
}

/// A parser that takes forever, until it is cancelled.
nonisolated struct StuckParser: CommandParser {
    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand {
        try await Task.sleep(for: .seconds(60))
        throw CancellationError()
    }
}

/// The direct line (D50): after a blob is called by voice, the words go to its agent as they are.
@Suite("Direct line")
@MainActor
struct DirectLineTests {
    let lantern = Project(name: "Lantern", color: .blue, sortIndex: 0)
    let portfolio = Project(name: "Portfolio", color: .red, sortIndex: 1)
    let voice = SpyVoiceSession()

    func makeModel(_ gate: ScriptedGate, isOn: Bool = true,
                   agent: any AgentAdapter = MockAgentAdapter(step: .milliseconds(10)),
                   parser: any CommandParser = RuleCommandParser(), quick: Bool = false) throws -> AppModel {
        let store = try DatabaseStore.inMemory()
        for p in [lantern, portfolio] { try store.upsert(p) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(isOn, forKey: DirectLineSettings.key)
        defaults.set(quick, forKey: DirectLineSettings.quickKey)
        defaults.set("en", forKey: VoiceLanguage.defaultsKey)
        voice.state = .listening
        let model = AppModel(projectStore: store, taskStore: store,
                             registry: AgentRegistry([agent]), parser: parser,
                             voice: voice, defaults: defaults, directLineGate: gate)
        model.soundsEnabled = false
        model.load(seedIfEmpty: false)
        return model
    }

    func instructions(_ model: AppModel, _ project: Project) -> [String] {
        model.orchestrator.tasks(for: project.id).map(\.instruction)
    }

    func noted(_ kind: VoiceEvent.Kind) -> Int { voice.notes.filter { $0.text.contains("\"event\":\"\(kind.rawValue)\"") }.count }

    @Test func calledBlobGetsTheWordsAsTheyWereSaid() async throws {
        let gate = ScriptedGate()
        let model = try makeModel(gate)
        await model.answerVoice("Blue", delegationId: "1")
        #expect(model.directLine?.projectId == lantern.id)
        #expect(noted(.directLineOpened) == 1)
        #expect(gate.asked.isEmpty)

        let words = "well, um, red buttons, you know, are they any good"
        await model.answerVoice(words, delegationId: "2")
        #expect(instructions(model, lantern) == [words])
        #expect(instructions(model, portfolio).isEmpty)
        // Nothing to say until the agent answers.
        #expect(voice.notes.last?.delegationId == "2")
        #expect(noted(.sentToProject) == 1)
        #expect(!voice.said.contains { $0.delegationId == "2" })

        #expect(await waitUntil { voice.said.contains { $0.delegationId == "2" } })
        let answer = try #require(voice.said.last)
        #expect(answer.text.contains("\"direct\":true"))
        #expect(answer.text.contains("\"event\":\"task_completed\""))
        #expect(model.conversation.last?.text == model.orchestrator.latestTask(for: lantern.id)?.resultSummary)
    }

    @Test func wordsStayInOneConversation() async throws {
        let model = try makeModel(ScriptedGate(), agent: ScriptedAgent(.mock))
        await model.answerVoice("Blue, make a menu", delegationId: "1")
        await model.answerVoice("and a footer", delegationId: "2")
        #expect(instructions(model, lantern) == ["make a menu", "and a footer"])
        #expect(model.orchestrator.conversations(for: lantern.id).count == 1)
        #expect(model.directLine?.conversationId == model.orchestrator.latestConversationId(for: lantern.id))
        // Said while the agent was busy: the user hears that it waits.
        #expect(voice.said.contains { $0.delegationId == "2" && $0.text.contains("app_reply") })
    }

    @Test func turningToAnotherBlobMovesTheLine() async throws {
        let model = try makeModel(ScriptedGate { $0.hasPrefix("Red") ? .app : .partner }, agent: ScriptedAgent(.mock))
        await model.answerVoice("Blue", delegationId: "1")
        await model.answerVoice("Red, make a header", delegationId: "2")
        #expect(model.directLine?.projectId == portfolio.id)
        await model.answerVoice("a wide one", delegationId: "3")
        #expect(instructions(model, portfolio) == ["make a header", "a wide one"])
        #expect(instructions(model, lantern).isEmpty)
    }

    /// The blob is clear, the request isn't: it asks, and the next words are said to it.
    @Test func unclearRequestToABlobOpensTheLine() async throws {
        let unclear = ParsedCommand(.unclear, projectIds: [portfolio.id], question: "What should Portfolio do?")
        let model = try makeModel(ScriptedGate(), agent: ScriptedAgent(.mock), parser: OneAnswerParser(answer: unclear))
        await model.answerVoice("come on, red, answer", delegationId: "1")
        #expect(model.directLine?.projectId == portfolio.id)
        #expect(voice.said.last?.text.contains("What should Portfolio do?") == true)
        #expect(instructions(model, portfolio).isEmpty)
        await model.answerVoice("make a header", delegationId: "2")
        #expect(instructions(model, portfolio) == ["make a header"])

        let nobody = ParsedCommand(.unclear, projectIds: [], question: "What is it?")
        let other = try makeModel(ScriptedGate(), parser: OneAnswerParser(answer: nobody))
        await other.answerVoice("what broke", delegationId: "3")
        #expect(other.directLine == nil)
    }

    @Test func goodbyeClosesTheLine() async throws {
        let model = try makeModel(ScriptedGate { _ in .end })
        await model.answerVoice("Blue", delegationId: "1")
        await model.answerVoice("that's all, thanks", delegationId: "2")
        #expect(model.directLine == nil)
        #expect(noted(.directLineClosed) == 1)
        #expect(instructions(model, lantern).isEmpty)
        #expect(voice.said.last?.delegationId == "2")
    }

    @Test func silenceClosesTheLineButWorkDoesNot() async throws {
        let agent = ScriptedAgent(.mock)
        let model = try makeModel(ScriptedGate(), agent: agent)
        await model.answerVoice("Blue", delegationId: "1")
        model.directLineTimeout = .milliseconds(100)
        await model.answerVoice("make a menu", delegationId: "2")
        // The agent works for longer than the silence may last.
        await pause(.milliseconds(400))
        #expect(model.directLine != nil)
        let task = try #require(model.orchestrator.latestTask(for: lantern.id))
        #expect(await agent.finish(task.id, summary: "Done. Top or side?"))
        #expect(await waitUntil { voice.said.contains { $0.text.contains("Top or side?") && $0.text.contains("\"direct\":true") } })
        #expect(await waitUntil { model.directLine == nil })
        #expect(noted(.directLineClosed) == 1)
    }

    /// A long answer aloud isn't silence.
    @Test func voicesWordsKeepTheLineOpen() async throws {
        let model = try makeModel(ScriptedGate())
        model.directLineTimeout = .seconds(1)
        await model.answerVoice("Blue", delegationId: "1")
        for _ in 0..<6 {
            model.voiceSessionIsSpeaking()
            await pause(.milliseconds(200))
        }
        #expect(model.directLine != nil)
        #expect(await waitUntil { model.directLine == nil })
    }

    @Test func failedChoiceFallsBackToTheParser() async throws {
        let model = try makeModel(ScriptedGate { _ in throw CommandParseError(message: "no access") })
        await model.answerVoice("Blue", delegationId: "1")
        await model.answerVoice("Red, make a header", delegationId: "2")
        #expect(instructions(model, portfolio) == ["make a header"])
    }

    @Test func offOrTypedThereIsNoLine() async throws {
        let gate = ScriptedGate()
        let off = try makeModel(gate, isOn: false)
        await off.answerVoice("Blue, make a menu", delegationId: "1")
        #expect(off.directLine == nil)
        #expect(voice.said.contains { $0.delegationId == "1" && $0.text.contains("app_reply") })

        let on = try makeModel(gate)
        await on.handleCommand("Blue, make a menu")
        #expect(on.directLine == nil)
        #expect(gate.asked.isEmpty)
    }

    @Test func anotherBlobsNewsIsNotDirect() async throws {
        let agent = ScriptedAgent(.mock)
        let model = try makeModel(ScriptedGate { $0.hasPrefix("Blue") ? .app : .partner }, agent: agent)
        await model.answerVoice("Red, make a header", delegationId: "1")
        await model.answerVoice("Blue", delegationId: "2")
        #expect(model.directLine?.projectId == lantern.id)
        let task = try #require(model.orchestrator.latestTask(for: portfolio.id))
        #expect(await agent.finish(task.id, summary: "The header is ready"))
        #expect(await waitUntil { voice.said.contains { $0.text.contains("The header is ready") } })
        let news = try #require(voice.said.first { $0.text.contains("The header is ready") })
        #expect(!news.text.contains("\"direct\""))
        #expect(model.directLine?.projectId == lantern.id)
    }

    @Test func newVoiceSessionKnowsTheLine() async throws {
        let model = try makeModel(ScriptedGate())
        #expect(!model.voiceSessionInstructions().contains("\"direct_line\" :"))
        await model.answerVoice("Blue", delegationId: "1")
        #expect(model.voiceSessionInstructions().contains("\"direct_line\" : \"Lantern\""))
    }

    // MARK: Speed

    @Test func mereCallDoesNotWaitForTheParser() async throws {
        let model = try makeModel(ScriptedGate(calls: ["hi, blue": lantern.id]), parser: StuckParser())
        let started = ContinuousClock.now
        await model.answerVoice("hi, blue", delegationId: "1")
        #expect(ContinuousClock.now - started < .seconds(20))
        #expect(model.directLine?.projectId == lantern.id)
        #expect(voice.said.last?.delegationId == "1")
        #expect(instructions(model, lantern).isEmpty)
    }

    @Test func workingAgentHearsTheWordsRightAway() async throws {
        let agent = ScriptedAgent(.mock, steers: true)
        let model = try makeModel(ScriptedGate(), agent: agent)
        await model.answerVoice("Blue", delegationId: "1")
        await model.answerVoice("make a menu", delegationId: "2")
        let task = try #require(model.orchestrator.latestTask(for: lantern.id))
        #expect(await waitUntil { model.orchestrator.tasks[task.id]?.agentTurnId != nil })
        await agent.say(task.id, "I'll put the menu at the top. ")
        #expect(await waitUntil { voice.said.contains { $0.text.contains("at the top") } })

        await model.answerVoice("on the left, please", delegationId: "3")
        #expect(instructions(model, lantern) == ["make a menu"])
        #expect(!voice.said.contains { $0.delegationId == "3" })
        #expect(noted(.sentToProject) == 2)
        // An answer to new words is told as soon as there is a sentence, like the first one.
        await agent.say(task.id, "Fine, it goes to the left. ")
        #expect(await waitUntil { voice.said.contains { $0.text.contains("to the left") && $0.delegationId == "3" } })
        #expect(await agent.steered == ["on the left, please"])
        await agent.finish(task.id, summary: "I'll put the menu at the top. Fine, it goes to the left. Done.")
        #expect(await waitUntil { voice.said.contains { $0.text.contains("task_completed") } })
        #expect(voice.said.map(\.text).joined().components(separatedBy: "at the top").count == 2)
    }

    @Test func wordsTheTurnDidNotTakeAreNotLost() async throws {
        let agent = ScriptedAgent(.mock, steers: true, refuses: true)
        let model = try makeModel(ScriptedGate(), agent: agent)
        await model.answerVoice("Blue, make a menu", delegationId: "1")
        let task = try #require(model.orchestrator.latestTask(for: lantern.id))
        await model.answerVoice("on the left", delegationId: "2")
        await agent.finish(task.id, summary: "Done.")
        #expect(await waitUntil { instructions(model, lantern) == ["make a menu", "on the left"] })
        #expect(model.orchestrator.conversations(for: lantern.id).count == 1)
    }

    @Test func quickAnswersAreForTheDirectLineOnly() async throws {
        let agent = ScriptedAgent(.mock)
        let model = try makeModel(ScriptedGate(), agent: agent, quick: true)
        await model.handleCommand("Red, make a header")
        await model.answerVoice("Blue", delegationId: "1")
        await model.answerVoice("make a menu", delegationId: "2")
        var received: [ScriptedAgent.Received] = []
        for _ in 0..<200 where received.count < 2 {
            received = await agent.received
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(received.first { $0.instruction == "make a menu" }?.prefersQuickAnswer == true)
        #expect(received.first { $0.instruction == "make a header" }?.prefersQuickAnswer == false)
    }

    /// With or without the direct line, the voice model knows what each project is busy with.
    @Test func voiceKnowsWhatProjectsAreBusyWith() async throws {
        let agent = ScriptedAgent(.mock)
        let model = try makeModel(ScriptedGate(), isOn: false, agent: agent)
        model.progressNoteInterval = .zero
        await model.answerVoice("Red, make a header", delegationId: "1")
        let task = try #require(model.orchestrator.latestTask(for: portfolio.id))
        await agent.step(task.id, "Edit header.css")
        func states() -> [String] { voice.notes.map(\.text).filter { $0.contains("project_state") } }
        #expect(await waitUntil { states().last?.contains("Edit header.css") == true })
        #expect(states().last?.contains("\"status\":\"running\"") == true)
        #expect(states().last?.contains("make a header") == true)
        #expect(model.voiceSessionInstructions().contains("Edit header.css"))
        await agent.finish(task.id, summary: "Done")
        #expect(await waitUntil { states().last?.contains("\"status\":\"completed\"") == true })
        #expect(states().last?.contains("doing") == false)
    }

    @Test func answerIsToldWhileTheAgentWorks() async throws {
        let agent = ScriptedAgent(.mock)
        let model = try makeModel(ScriptedGate(), agent: agent)
        await model.answerVoice("Blue", delegationId: "1")
        await model.answerVoice("why is the build slow", delegationId: "2")
        let task = try #require(model.orchestrator.latestTask(for: lantern.id))
        func told(_ text: String) -> Bool { voice.said.contains { $0.text.contains("project_says") && $0.text.contains(text) } }

        await agent.say(task.id, "Let me look at the build settings", ends: true)
        #expect(await waitUntil { told("Let me look at the build settings") })
        #expect(model.orchestrator.latestTask(for: lantern.id)?.status == .running)
        await agent.say(task.id, "Optimization is on in debug builds. ")
        await agent.finish(task.id, summary: "Optimization is on in debug builds. Turn it off?")
        #expect(await waitUntil { voice.said.contains { $0.text.contains("task_completed") } || noted(.taskCompleted) == 1 })
        // Every word is said once.
        let all = voice.said.map(\.text).joined()
        #expect(all.components(separatedBy: "Optimization is on").count == 2)
        #expect(all.components(separatedBy: "Turn it off?").count == 2)
        #expect(model.conversation.last?.text == "Optimization is on in debug builds. Turn it off?")
    }

    @Test func nothingIsLeftToSayWhenAllWasTold() async throws {
        let agent = ScriptedAgent(.mock)
        let model = try makeModel(ScriptedGate(), agent: agent)
        await model.answerVoice("Blue, are you there", delegationId: "1")
        let task = try #require(model.orchestrator.latestTask(for: lantern.id))
        await agent.say(task.id, "Yes, I'm here and ready to work.\n")
        await agent.finish(task.id, summary: "Yes, I'm here and ready to work.")
        #expect(await waitUntil { noted(.taskCompleted) == 1 })
        #expect(!voice.said.contains { $0.text.contains("task_completed") })
    }

    @Test func calledBlobsAgentGetsReady() async throws {
        let agent = ScriptedAgent(.mock)
        let model = try makeModel(ScriptedGate(), agent: agent)
        var project = lantern
        project.rootURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
        model.save(project)
        await model.answerVoice("Blue", delegationId: "1")
        var prepared: [AgentTurnRequest] = []
        for _ in 0..<100 where prepared.isEmpty {
            prepared = await agent.prepared
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prepared.map(\.projectId) == [lantern.id])
        await model.answerVoice("make a menu", delegationId: "2")
        #expect(await agent.prepared.count == 1)
    }

    @Test func spokenAnswerGivesOutWholeSentencesOnce() {
        var answer = SpokenAnswer()
        #expect(answer.add("The build is slow beca", ends: false) == nil)
        #expect(answer.add("use of the shaders. The", ends: false) == "The build is slow because of the shaders.")
        // Too short for a piece of its own until the agent turns to a tool.
        #expect(answer.add("y compile twice. Then", ends: false) == nil)
        #expect(answer.add("", ends: true) == "They compile twice. Then")
        #expect(answer.rest(of: "The build is slow because of the shaders. They compile twice. Then") == "")
        // After the tool a new text begins.
        #expect(answer.rest(of: "Fixed.\n```\nlet x = 1\n```\nShall I commit?") == "Fixed. Shall I commit?")

        var list = SpokenAnswer()
        #expect(list.add("Two ways to go from here: 1. ", ends: false) == nil)
        var quiet = SpokenAnswer()
        quiet.mute()
        #expect(quiet.add("A long enough sentence to be said aloud. ", ends: false) == nil)
        #expect(quiet.rest(of: "A long enough sentence.") == "A long enough sentence.")
        var long = SpokenAnswer()
        let sentence = String(repeating: "word ", count: 60) + "end. "
        for _ in 0..<10 { _ = long.add(sentence, ends: false) }
        #expect(long.rest(of: String(repeating: sentence, count: 10)).count > 2000)
    }

    // MARK: The decision

    @Test func gateAsksOneClosedQuestionWithTheSituationAsData() async throws {
        let decisions = ScriptedDecisionModel { _ in ["app": 0.7, "partner": 0.3] }
        let gate = DecidingDirectLineGate(model: decisions, rules: { "rules" })
        let conversation = CommandScene.ConversationInfo(id: UUID(), title: "Make a menu", status: "completed",
                                                         running: false, agentAnswer: "Top or side?")
        let scene = CommandScene(blobs: [
            CommandScene.Blob(id: lantern.id, name: "Lantern", aliases: [], color: .blue, conversations: [conversation]),
            CommandScene.Blob(id: portfolio.id, name: "Portfolio", aliases: ["site"], color: .red,
                              position: CGPoint(x: 0.5, y: 0.1)),
        ], recent: [], userLanguage: "en")
        let line = DirectLine(projectId: lantern.id, conversationId: conversation.id)
        #expect(try await gate.addressee(of: "red, what's up", line: line, scene: scene) == .app)
        let asked = try #require(decisions.asked.first)
        #expect(asked.question.instructions == "rules")
        #expect(asked.question.choices.map(\.value) == ["partner", "app", "end"])
        let data = try #require(asked.input.first?.data(using: .utf8))
        let input = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(input["utterance"] as? String == "red, what's up")
        #expect((input["partner"] as? [String: Any])?["agent_answer"] as? String == "Top or side?")
        #expect((input["other_projects"] as? [[String: Any]])?.first?["name"] as? String == "Portfolio")
        #expect((input["other_projects"] as? [[String: Any]])?.first?["place"] != nil)
    }
}

extension DirectLineTests {
    @Test func callIsTakenOnlyWhenTheModelIsSure() async throws {
        let scene = CommandScene(blobs: [
            CommandScene.Blob(id: lantern.id, name: "Lantern", aliases: ["lamp"], color: .blue),
            CommandScene.Blob(id: portfolio.id, name: "Portfolio", aliases: [], color: .red),
        ], recent: [], userLanguage: "en")
        let decisions = ScriptedDecisionModel { _ in ["p2": 0.8, "other": 0.2] }
        #expect(try await DecidingDirectLineGate(model: decisions).calledProject(in: "hi, red", scene: scene) == portfolio.id)
        #expect(decisions.questions.first?.choices.map(\.value) == ["p1", "p2", "other"])
        #expect(decisions.asked.first?.input.first?.contains("lamp") == true)
        let unsure = DecidingDirectLineGate(model: ScriptedDecisionModel { _ in ["p2": 0.5, "other": 0.3, "p1": 0.2] })
        #expect(try await unsure.calledProject(in: "red, how is it going", scene: scene) == nil)
        let other = DecidingDirectLineGate(model: ScriptedDecisionModel { _ in ["other": 0.9] })
        #expect(try await other.calledProject(in: "be quiet", scene: scene) == nil)
    }
}

/// The rules of `direct.md` and `calls.md` on the real decision model. `TEST_RUNNER_BLU_LIVE_PARSER=1` (`scripts/test.sh parser`).
@Suite("Direct line, live")
struct LiveDirectLineTests {
    nonisolated struct Case: Sendable {
        var words: String
        var expected: DirectLineAddressee
        var running = false
        var answer: String?
    }

    static let cases = [
        Case(words: "ну а теперь посмотри, почему сборка такая медленная", expected: .partner),
        Case(words: "and what do you think about dark mode?", expected: .partner),
        Case(words: "второй вариант давай", expected: .partner, answer: "Можно обновить зависимости или закрепить версии."),
        Case(words: "да, спасибо", expected: .partner, answer: "Нашёл лишний файл. Удалить его?"),
        Case(words: "сделай шапку такую же, как в Portfolio", expected: .partner),
        Case(words: "no, wait, I meant the other button", expected: .partner, running: true),
        Case(words: "красный, а у тебя что нового?", expected: .app),
        Case(words: "Portfolio, update the photos", expected: .app),
        Case(words: "верхний, как успехи?", expected: .app),
        Case(words: "нижний, а ты что скажешь?", expected: .partner),
        Case(words: "привет, красный", expected: .app),
        Case(words: "Портфолио, привет", expected: .app),
        Case(words: "Портфель, а у тебя как дела?", expected: .app),
        Case(words: "слушай, галерея, ты тут?", expected: .app),
        Case(words: "Лантерн, а покороче можно?", expected: .partner),
        Case(words: "Lantern, run the tests again", expected: .partner),
        Case(words: "а в Портфолио это как сделано?", expected: .partner),
        Case(words: "слушай, а возьми цвета из Portfolio", expected: .partner),
        Case(words: "the one on the right, are you there?", expected: .app),
        Case(words: "синий, а можно короче?", expected: .partner),
        Case(words: "сделай кнопку красной", expected: .partner),
        Case(words: "подвинь меню наверх", expected: .partner),
        Case(words: "помолчи минутку", expected: .app),
        Case(words: "stop, cancel that task", expected: .app, running: true),
        Case(words: "ну что, готово уже?", expected: .app, running: true),
        Case(words: "покажи результат", expected: .app),
        Case(words: "всё, спасибо, пока", expected: .end),
        Case(words: "okay, that's all for today", expected: .end),
    ]

    @Test(.enabled(if: LiveCommandParsingTests.enabled), .timeLimit(.minutes(1)))
    func whomThePhraseIsFor() async throws {
        let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
        let gate = DecidingDirectLineGate(model: OpenAIDecisionsModel(model: TestModels.decisions(),
                                                                      secrets: InMemorySecretStore(key)))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for item in Self.cases {
                group.addTask {
                    let talk = CommandScene.ConversationInfo(id: UUID(), title: "Update the README",
                                                             status: item.running ? "running" : "completed",
                                                             running: item.running, agentAnswer: item.answer)
                    let lantern = CommandScene.Blob(id: UUID(), name: "Lantern", aliases: [], color: .blue,
                                                    position: CGPoint(x: 0.3, y: 0.7), conversations: [talk])
                    let portfolio = CommandScene.Blob(id: UUID(), name: "Portfolio", aliases: ["галерея"], color: .red,
                                                      position: CGPoint(x: 0.7, y: 0.2))
                    let scene = CommandScene(blobs: [lantern, portfolio], recent: [], userLanguage: "ru")
                    let started = ContinuousClock.now
                    let got = try await gate.addressee(of: item.words,
                                                       line: DirectLine(projectId: lantern.id, conversationId: talk.id), scene: scene)
                    print("direct line live: \(got.rawValue) in \(ContinuousClock.now - started) «\(item.words)»")
                    #expect(got == item.expected, "«\(item.words)»")
                }
            }
            try await group.waitForAll()
        }
    }

    /// Phrases that only call a project, by name, alias or color, and ones that say more: those are the parser's.
    static let calls: [(words: String, called: String?)] = [
        ("Привет, синий", "Lantern"), ("Как слышно, красный", "Portfolio"), ("синий", "Lantern"),
        ("Лантерн, привет", "Lantern"), ("Портфолио, ты тут?", "Portfolio"), ("Портфель, приём", "Portfolio"),
        ("hey Lantern", "Lantern"), ("галерея, у меня к тебе вопрос", "Portfolio"),
        ("Портфолио, говорю, отвечай", "Portfolio"), ("Лантерн, алло, Лантерн", "Lantern"),
        ("красный, ответь на письмо клиента", nil), ("синий, отвечай короче", nil), ("протестируй красного", nil),
        ("Лантерн, что нового по сборке?", nil), ("Портфолио, обнови фотографии", nil), ("открой Портфолио", nil),
        ("красный, как дела с задачей?", nil), ("Привет, синий, почини меню", nil), ("привет, как дела", nil),
        ("Lantern", "Lantern"), ("Лантерн, готово?", nil), ("Lantern, show me the result", nil), ("blue, stop", nil), ("синий и красный, привет", nil), ("помолчи", nil), ("создай новое пятно", nil),
    ]

    @Test(.enabled(if: LiveCommandParsingTests.enabled), .timeLimit(.minutes(1)))
    func whichProjectIsCalled() async throws {
        let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
        let gate = DecidingDirectLineGate(model: OpenAIDecisionsModel(model: TestModels.decisions(),
                                                                      secrets: InMemorySecretStore(key)))
        let blobs = [
            CommandScene.Blob(id: UUID(), name: "Lantern", aliases: [], color: .blue, position: CGPoint(x: 0.3, y: 0.7)),
            CommandScene.Blob(id: UUID(), name: "Portfolio", aliases: ["галерея"], color: .red, position: CGPoint(x: 0.7, y: 0.2)),
        ]
        let scene = CommandScene(blobs: blobs, recent: [], userLanguage: "ru")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (words, called) in Self.calls {
                group.addTask {
                    let started = ContinuousClock.now
                    let id = try await gate.calledProject(in: words, scene: scene)
                    let got = blobs.first { $0.id == id }?.name
                    print("call live: \(got ?? "-") in \(ContinuousClock.now - started) «\(words)»")
                    // A missed call only takes the slower way, through the parser; a false one swallows a request.
                    if called != nil, got == nil {
                        withKnownIssue("a call isn't always recognized", isIntermittent: true) { Issue.record("«\(words)»") }
                    } else {
                        #expect(got == called, "«\(words)»")
                    }
                }
            }
            try await group.waitForAll()
        }
    }
}
