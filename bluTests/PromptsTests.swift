import Foundation
import Testing
@testable import blu

/// Editable prompts (D38): a person's version in the database, the built-in text from the bundle, merged updates.
struct PromptsTests {
    /// Built-in texts that a test can change, as an app update would.
    nonisolated final class BuiltIn: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [PromptKind: String]
        init(_ texts: [PromptKind: String]) { self.texts = texts }
        func text(_ kind: PromptKind) -> String { lock.withLock { texts[kind] ?? "" } }
        func set(_ kind: PromptKind, _ text: String) { lock.withLock { texts[kind] = text } }
    }

    static let v1 = "Line one.\nLine two.\nLine three.\nLine four.\nLine five.\n"

    func library() throws -> (PromptLibrary, BuiltIn, DatabaseStore) {
        let builtIn = BuiltIn([.commands: Self.v1, .voice: "Voice rules.\n"])
        let store = try DatabaseStore.inMemory()
        return (PromptLibrary(store: store, builtIn: { builtIn.text($0) }), builtIn, store)
    }

    @Test func builtInUntilEditedAndBackAfterReset() throws {
        let (prompts, _, store) = try library()
        #expect(prompts.state(.commands) == .init(text: Self.v1, isCustom: false, needsReview: false, updatedAt: nil))

        let mine = Self.v1.replacingOccurrences(of: "Line two.", with: "Line two, mine.")
        try prompts.save(.commands, text: mine)
        #expect(prompts.rules(.commands) == mine)
        #expect(prompts.state(.commands).isCustom)
        #expect(try store.loadPrompt(.commands)?.baseText == Self.v1)
        #expect(prompts.rules(.voice) == "Voice rules.\n")

        try prompts.reset(.commands)
        #expect(prompts.rules(.commands) == Self.v1)
        #expect(try store.loadPrompt(.commands) == nil)
    }

    @Test func savingTheBuiltInTextOrNothingStoresNothing() throws {
        let (prompts, _, store) = try library()
        try prompts.save(.commands, text: Self.v1 + "\n")
        #expect(try store.loadPrompt(.commands) == nil)
        try prompts.save(.commands, text: "  \n")
        #expect(try store.loadPrompt(.commands) == nil)
    }

    @Test func updatedBuiltInTextIsMergedIntoTheEdit() throws {
        let (prompts, builtIn, _) = try library()
        try prompts.save(.commands, text: Self.v1.replacingOccurrences(of: "Line two.", with: "Line two, mine."))
        // The update changes another line.
        let v2 = Self.v1.replacingOccurrences(of: "Line five.", with: "Line five, improved.")
        builtIn.set(.commands, v2)

        #expect(prompts.applyBuiltInUpdates() == [.commands: .merged])
        let state = prompts.state(.commands)
        #expect(state.text.contains("Line two, mine."))
        #expect(state.text.contains("Line five, improved."))
        #expect(!state.needsReview)
        // Nothing more to do on the next launch.
        #expect(prompts.applyBuiltInUpdates().isEmpty)
    }

    @Test func conflictingUpdateKeepsTheEditAndAsksToLook() throws {
        let (prompts, builtIn, _) = try library()
        let mine = Self.v1.replacingOccurrences(of: "Line two.", with: "Line two, mine.")
        try prompts.save(.commands, text: mine)
        builtIn.set(.commands, Self.v1.replacingOccurrences(of: "Line two.", with: "Line two, theirs."))

        #expect(prompts.applyBuiltInUpdates() == [.commands: .needsReview])
        #expect(prompts.state(.commands) .text == mine)
        #expect(prompts.state(.commands).needsReview)
        #expect(prompts.applyBuiltInUpdates().isEmpty) // flagged once, not every launch

        try prompts.keepOwnVersion(.commands)
        #expect(!prompts.state(.commands).needsReview)
        #expect(prompts.state(.commands).text == mine)
        #expect(prompts.applyBuiltInUpdates().isEmpty)
    }

    @Test func parserUsesTheRulesInEffect() async throws {
        let (prompts, _, _) = try library()
        try prompts.save(.commands, text: "My rules.")
        let model = CommandParsingTests.CannedModel(#"{"intent":"status","project_ids":[],"command":"","conversation":"continue","new_blob_name":null,"question":null}"#)
        let parser = ModelCommandParser(model: model, rules: { prompts.rules(.commands) })
        _ = try await parser.parse("как дела", scene: CommandScene(blobs: [], lastAddressed: nil, clarification: nil, recent: []))
        #expect(model.instructions.hasPrefix("My rules.\n\nSituation:\n"))
    }

    /// The color is named in the voice's language, from the app's catalog, whatever the UI language (D39).
    @Test func voiceEventsAreJSONWithoutEmptyFields() {
        var event = VoiceEvent(.taskCompleted, project: Project(name: "логарифм", color: .cyan), language: "ru")
        event.task = "Обнови Vite"
        event.summary = "Обновил. Поставить тег?"
        #expect(event.json == #"{"color":"голубой","event":"task_completed","project":"логарифм","summary":"Обновил. Поставить тег?","task":"Обнови Vite"}"#)
        var missed = VoiceEvent(.missedWhileVoiceOff)
        missed.events = [VoiceEvent(.emptyCommand)]
        #expect(missed.json == #"{"event":"missed_while_voice_off","events":[{"event":"empty_command"}]}"#)
    }
}
