import CoreGraphics
import Foundation
import Testing
@testable import blu

/// The model-agnostic part of command parsing: prompt, schema, decoding (D32).
@Suite("Command parsing")
struct CommandParsingTests {
    let ledfit = UUID(), loga = UUID(), versionConversation = UUID()

    var scene: CommandScene {
        CommandScene(blobs: [
            .init(id: ledfit, name: "LEDFIT", aliases: ["ледфит"], color: .blue, position: CGPoint(x: 0.9, y: 0.3)),
            .init(id: loga, name: "логарифм", aliases: [], color: .cyan, position: CGPoint(x: 0.85, y: 0.7),
                  lastTask: "обнови версию", lastTaskStatus: "готово",
                  conversations: [.init(id: versionConversation, title: "обнови версию", status: "готово", running: false,
                                        agentQuestion: "Что имелось в виду? 1. тег")],
                  agentQuestion: "Что имелось в виду? 1. тег"),
        ], lastAddressed: (loga, 40), clarification: nil, recent: ["Вы: логарифм, обнови версию"])
    }

    /// A model that always answers the same JSON and records what it was asked.
    final class CannedModel: LanguageModel, @unchecked Sendable {
        let answer: String
        var instructions = ""
        var input = ""
        init(_ answer: String) { self.answer = answer }
        var displayName: String { "canned" }
        func respond(instructions: String, input: String, schemaName: String, schema: String) async throws -> String {
            self.instructions = instructions
            self.input = input
            return answer
        }
    }

    @Test func promptDescribesTheScene() {
        let text = CommandPrompt(scene: scene).instructions
        #expect(text.contains("id p1: «LEDFIT», цвет синий, ещё зовут: ледфит. Место: справа вверху экрана; выше всех"))
        #expect(text.contains("Место: справа внизу экрана; ниже всех"))
        #expect(text.contains("id p2: «логарифм», цвет голубой"))
        #expect(text.contains("- c1: «обнови версию» — готово. Агент ждёт ответа: «Что имелось в виду? 1. тег»"))
        #expect(text.contains("Последнее обращение: p2, 40 с назад."))
        #expect(text.contains("Вы: логарифм, обнови версию"))
    }

    @Test func schemaIsValidJSON() throws {
        let object = try JSONSerialization.jsonObject(with: Data(CommandPrompt.schema.utf8)) as? [String: Any]
        #expect((object?["required"] as? [String])?.count == 6)
    }

    @Test func answersMapBackToProjects() async throws {
        let model = CannedModel(#"{"intent":"instruct","project_ids":["p2","p2","p9"],"command":"Вариант 1","conversation":"continue","new_blob_name":null,"question":null}"#)
        let parsed = try await ModelCommandParser(model: model).parse("логарифму скажи первое", scene: scene)
        #expect(parsed == ParsedCommand(.instruct("Вариант 1"), projectIds: [loga]))
        let fresh = try CommandPrompt(scene: scene).decode(#"{"intent":"instruct","project_ids":["p2"],"command":"добавь README","conversation":"new","new_blob_name":null,"question":null}"#)
        #expect(fresh.startsNewConversation)
        #expect(model.input == "логарифму скажи первое")
    }

    @Test func intentsDecode() throws {
        let prompt = CommandPrompt(scene: scene)
        func intent(_ name: String, command: String = "", blob: String? = nil) throws -> CommandIntent {
            let blobJSON = blob.map { "\"\($0)\"" } ?? "null"
            return try prompt.decode(#"{"intent":"\#(name)","project_ids":[],"command":"\#(command)","new_blob_name":\#(blobJSON),"question":null}"#).intent
        }
        #expect(try intent("refine", command: "слева") == .refine("слева"))
        #expect(try intent("instruct") == .attention) // nothing to do: just called
        #expect(try intent("cancel_task") == .cancelTask)
        #expect(try intent("stop_speaking") == .stopSpeaking)
        #expect(try intent("new_blob", blob: "Магазин") == .newBlob(name: "Магазин"))
        #expect(try intent("something_new") == .unclear)
    }

    @Test func ambiguityKeepsQuestion() throws {
        let parsed = try CommandPrompt(scene: scene).decode(
            #"{"intent":"instruct","project_ids":["p1","p2"],"command":"сделай меню","new_blob_name":null,"question":"LEDFIT или логарифм?"}"#)
        #expect(parsed.projectIds == [ledfit, loga])
        #expect(parsed.question == "LEDFIT или логарифм?")
    }

    @Test func garbageIsAnError() {
        #expect(throws: CommandParseError.self) { try CommandPrompt(scene: scene).decode("не json") }
    }
}

/// The real model on real transcripts. `TEST_RUNNER_BLU_LIVE_PARSER=1`; the key comes from `OPENAI_API_KEY` or `.env`.
@Suite("Command parsing, live")
struct LiveCommandParsingTests {
    nonisolated static var enabled: Bool { ProcessInfo.processInfo.environment["BLU_LIVE_PARSER"] == "1" }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(2)))
    func realTranscripts() async throws {
        let key = try #require(LiveVoice.apiKey(), "Нет ключа: OPENAI_API_KEY или .env")
        let parser = ModelCommandParser(model: OpenAIResponsesModel(model: OpenAIResponsesModel.defaultModel,
                                                                    secrets: InMemorySecretStore(key)))
        let s = CommandParsingTests()
        let scene = s.scene
        func parse(_ text: String) async throws -> ParsedCommand { try await parser.parse(text, scene: scene) }

        let garbled = try await parse("Логарифмы. Эй Не справ Слушай  Дай задачу... обыкновенной... лии... ть... версию. Обнови версию... в... э... этого")
        #expect(garbled.projectIds == [s.loga])
        let answer = try await parse("логарифму скажи первое")
        #expect(answer.projectIds == [s.loga])
        #expect(!answer.startsNewConversation)
        let other = try await parse("логарифм, добавь в README раздел про сборку под Windows")
        #expect(other.projectIds == [s.loga])
        #expect(other.startsNewConversation)
        guard case .instruct = answer.intent else { Issue.record("expected instruct, got \(answer.intent)"); return }
        let place = try await parse("тот, что сверху, что у тебя?")
        #expect(place == ParsedCommand(.status, projectIds: [s.ledfit], question: place.question))
        let hush = try await parse("замолчи")
        #expect(hush.intent == .stopSpeaking)
        let new = try await parse("создай новое пятно магазин")
        #expect(new.intent == .newBlob(name: "магазин") || new.intent == .newBlob(name: "Магазин"))
    }
}
