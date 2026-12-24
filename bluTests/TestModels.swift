import Foundation
@testable import blu

/// The models live tests, cassettes and evals run on (D40), never a model hardcoded in a test:
/// 1. `BLU_COMMAND_MODEL` / `BLU_VOICE_MODEL` (`scripts/test.sh` passes them through);
/// 2. the model picked in the app's Settings ▸ Models (defaults of the dev app, `art.shaburov.blu.dev`);
/// 3. "automatic" over the app's cached model list (`models.json` in the data folder);
/// 4. the built-in fallback, when the app never loaded a list.
nonisolated enum TestModels {
    static func command() -> String {
        model(.commands, env: "BLU_COMMAND_MODEL") ?? OpenAIModelProvider.fallbackCommandModel
    }

    static func decisions() -> String {
        model(.decisions, env: "BLU_DECISIONS_MODEL") ?? OpenAIModelProvider.fallbackDecisionModel
    }

    static func voice() -> String {
        model(.voice, env: "BLU_VOICE_MODEL") ?? OpenAIModelProvider.fallbackVoiceModel
    }

    private static func model(_ role: ModelRole, env: String) -> String? {
        if let value = ProcessInfo.processInfo.environment[env], !value.isEmpty { return value }
        let defaults = UserDefaults(suiteName: AppIdentity.bundleIdentifier) ?? .standard
        return ModelChoice.effective(role, providers: [OpenAIModelProvider(secrets: InMemorySecretStore(nil)),
                                                       GeminiModelProvider(secrets: InMemorySecretStore(nil))],
                                     cacheURL: ModelCatalog.defaultCacheURL, defaults: defaults)
    }
}
