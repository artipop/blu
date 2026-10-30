import Foundation
import Testing
@testable import blu

/// English UI by default, Russian as a localization, and a voice language of its own (D39).
@MainActor
@Suite("Localization")
struct LocalizationTests {
    func makeModel(_ defaults: UserDefaults) throws -> AppModel {
        let store = try DatabaseStore.inMemory()
        let model = AppModel(projectStore: store, taskStore: store, registry: AgentRegistry([]), parser: RuleCommandParser(),
                             defaults: defaults)
        model.load(seedIfEmpty: false)
        return model
    }

    @Test func voiceLanguageIsTheSystemOneUntilPicked() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        #expect(VoiceLanguage.setting(defaults) == nil)
        #expect(VoiceLanguage.current(defaults) == VoiceLanguage.system)
        defaults.set("", forKey: VoiceLanguage.defaultsKey)
        #expect(VoiceLanguage.setting(defaults) == nil)
        defaults.set("de", forKey: VoiceLanguage.defaultsKey)
        #expect(VoiceLanguage.current(defaults) == "de")
    }

    @Test func pickedLanguageReachesTheParser() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set("ru", forKey: VoiceLanguage.defaultsKey)
        let model = try makeModel(defaults)
        #expect(model.commandScene().userLanguage == "ru")
    }

    /// The UI is English in tests, the data for the models follows the voice language.
    @Test func colorsInTheUIAndInTheVoiceLanguage() {
        #expect(BlobColor.green.displayName == "Green")
        #expect(BlobColor.green.name(inLanguage: "ru") == "Зелёный")
        #expect(BlobColor.green.name(inLanguage: "ru-RU") == "Зелёный")
        #expect(BlobColor.green.name(inLanguage: "en") == "Green")
        // A language the app has no localization for: the English name.
        #expect(BlobColor.green.name(inLanguage: "sw") == "Green")
        #expect(VoiceEvent(.taskCompleted, project: Project(name: "Pebble", color: .cyan), language: "ru").json
                == #"{"color":"голубой","event":"task_completed","project":"Pebble"}"#)
    }

    /// A blob named after its color before the language changed is still temporary.
    @Test func temporaryNamesInAnyLanguage() {
        #expect(AppModel.hasTemporaryName(Project(name: "Green 2", color: .green)))
        #expect(AppModel.hasTemporaryName(Project(name: "Зелёный", color: .green)))
        #expect(AppModel.hasTemporaryName(Project(name: "Зелёный 3", color: .green)))
        #expect(!AppModel.hasTemporaryName(Project(name: "Зелёный сад", color: .green)))
        #expect(!AppModel.hasTemporaryName(Project(name: "Синий", color: .green)))
    }

    /// The Russian catalog is in the app, with positional arguments where the words swap places.
    @Test func russianIsALocalization() {
        #expect(Localization.string("Got it", language: "ru") == "Принял")
        let format = Localization.string("Error in “%@”: %@", language: "ru")
        #expect(String(format: format, "меню", "нет сети") == "Ошибка в «меню»: нет сети")
    }
}
