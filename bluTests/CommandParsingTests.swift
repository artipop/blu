import CoreGraphics
import Foundation
import Testing
@testable import blu

/// The model-agnostic part of command parsing: prompt, schema, decoding (D32).
@Suite("Command parsing")
struct CommandParsingTests {
    let lantern = UUID(), pebble = UUID(), versionConversation = UUID()

    var scene: CommandScene {
        CommandScene(blobs: [
            .init(id: lantern, name: "Lantern", aliases: ["lamp"], color: .blue, position: CGPoint(x: 0.9, y: 0.3)),
            .init(id: pebble, name: "Pebble", aliases: [], color: .cyan, position: CGPoint(x: 0.85, y: 0.7),
                  lastTask: "update the version", lastTaskStatus: "done",
                  conversations: [.init(id: versionConversation, title: "update the version", status: "done", running: false,
                                        agentAnswer: "Which one did you mean? 1. tagging")],
                  agentAnswer: "Which one did you mean? 1. tagging"),
        ], lastAddressed: (pebble, 40), clarification: nil, recent: [.init(speaker: "user", text: "Pebble, update the version")], userLanguage: "en-US")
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

    /// The rules come first, then the situation as JSON: nothing in natural language from code (D38).
    @Test func promptDescribesTheScene() throws {
        let prompt = CommandPrompt(scene: scene, rules: "RULES")
        #expect(prompt.instructions.hasPrefix("RULES\n\nSituation:\n{"))
        let context = try #require(try JSONSerialization.jsonObject(with: Data(prompt.contextJSON.utf8)) as? [String: Any])
        #expect(context["user_language"] as? String == "en-US")
        let projects = try #require(context["projects"] as? [[String: Any]])
        #expect(projects[0]["id"] as? String == "p1")
        #expect(projects[0]["name"] as? String == "Lantern")
        #expect(projects[0]["color"] as? String == "blue")
        #expect(projects[0]["color_in_user_language"] as? String == "blue")
        #expect(projects[0]["aliases"] as? [String] == ["lamp"])
        let place = try #require(projects[0]["place"] as? [String: Any])
        #expect(place["side"] as? String == "right" && place["height"] as? String == "top")
        #expect(place["outermost"] as? [String] == ["topmost"])
        #expect((projects[1]["place"] as? [String: Any])?["outermost"] as? [String] == ["bottommost"])
        let conversation = try #require((projects[1]["conversations"] as? [[String: Any]])?.first)
        #expect(conversation["id"] as? String == "c1")
        #expect(conversation["agent_answer"] as? String == "Which one did you mean? 1. tagging")
        #expect((context["last_addressed"] as? [String: Any])?["seconds_ago"] as? Int == 40)
        #expect((context["recent"] as? [[String: String]])?.first?["text"] == "Pebble, update the version")
    }

    @Test func builtInRulesAreInTheBundle() {
        #expect(BuiltInPrompts.text(.commands).contains("project_ids"))
        #expect(BuiltInPrompts.text(.voice).contains("task_completed"))
        #expect(CommandPrompt(scene: scene).instructions.contains("project_ids"))
    }

    @Test func schemaIsValidJSON() throws {
        let object = try JSONSerialization.jsonObject(with: Data(CommandPrompt.schema.utf8)) as? [String: Any]
        #expect((object?["required"] as? [String])?.count == 6)
    }

    @Test func answersMapBackToProjects() async throws {
        let model = CannedModel(#"{"intent":"instruct","project_ids":["p2","p2","p9"],"command":"Option 1","conversation":"continue","new_blob_name":null,"question":null}"#)
        let parsed = try await ModelCommandParser(model: model).parse("tell Pebble to go with the first one", scene: scene)
        #expect(parsed == ParsedCommand(.instruct("Option 1"), projectIds: [pebble]))
        let fresh = try CommandPrompt(scene: scene).decode(#"{"intent":"instruct","project_ids":["p2"],"command":"add a README","conversation":"new","new_blob_name":null,"question":null}"#)
        #expect(fresh.startsNewConversation)
        #expect(model.input == "tell Pebble to go with the first one")
    }

    @Test func intentsDecode() throws {
        let prompt = CommandPrompt(scene: scene)
        func intent(_ name: String, command: String = "", blob: String? = nil) throws -> CommandIntent {
            let blobJSON = blob.map { "\"\($0)\"" } ?? "null"
            return try prompt.decode(#"{"intent":"\#(name)","project_ids":[],"command":"\#(command)","new_blob_name":\#(blobJSON),"question":null}"#).intent
        }
        #expect(try intent("refine", command: "on the left") == .refine("on the left"))
        #expect(try intent("instruct") == .attention) // nothing to do: just called
        #expect(try intent("cancel_task") == .cancelTask)
        #expect(try intent("stop_speaking") == .stopSpeaking)
        #expect(try intent("new_blob", blob: "Shop") == .newBlob(name: "Shop"))
        #expect(try intent("something_new") == .unclear)
    }

    @Test func ambiguityKeepsQuestion() throws {
        let parsed = try CommandPrompt(scene: scene).decode(
            #"{"intent":"instruct","project_ids":["p1","p2"],"command":"make a menu","new_blob_name":null,"question":"Lantern or Pebble?"}"#)
        #expect(parsed.projectIds == [lantern, pebble])
        #expect(parsed.question == "Lantern or Pebble?")
    }

    @Test func garbageIsAnError() {
        #expect(throws: CommandParseError.self) { try CommandPrompt(scene: scene).decode("not json") }
    }
}

/// The real model on real transcripts. `TEST_RUNNER_BLU_LIVE_PARSER=1`; the key comes from `OPENAI_API_KEY` or `.env`.
@Suite("Command parsing, live")
struct LiveCommandParsingTests {
    nonisolated static var enabled: Bool { ProcessInfo.processInfo.environment["BLU_LIVE_PARSER"] == "1" }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(2)))
    func realTranscripts() async throws {
        let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
        let parser = ModelCommandParser(model: OpenAIResponsesModel(model: TestModels.command(),
                                                                    secrets: InMemorySecretStore(key)))
        let s = CommandParsingTests()
        let scene = s.scene
        func parse(_ text: String) async throws -> ParsedCommand { try await parser.parse(text, scene: scene) }

        let garbled = try await parse("Pebbles. Hey Can't han Listen  Give a task... a regular... up... date... the version. Update the version... in... uh... this one")
        #expect(garbled.projectIds == [s.pebble])
        let answer = try await parse("tell Pebble to go with the first one")
        #expect(answer.projectIds == [s.pebble])
        #expect(!answer.startsNewConversation)
        let other = try await parse("Pebble, add a section on building for Windows to the README")
        #expect(other.projectIds == [s.pebble])
        #expect(other.startsNewConversation)
        guard case .instruct = answer.intent else { Issue.record("expected instruct, got \(answer.intent)"); return }
        let place = try await parse("the one at the top, how's it going?")
        // The conversation of a status question doesn't change what is reported, so it isn't checked.
        #expect(place.intent == .status)
        #expect(place.projectIds == [s.lantern])
        let hush = try await parse("be quiet")
        #expect(hush.intent == .stopSpeaking)
        let new = try await parse("create a new blob called shop")
        #expect(new.intent == .newBlob(name: "shop") || new.intent == .newBlob(name: "Shop"))
    }
}
