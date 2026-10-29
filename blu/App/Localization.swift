import Foundation

/// The language the voice speaks and commands are expected in (D39): the system's preferred language or one the
/// user picked in Settings ▸ Voice. It goes to the models as `user_language`; the UI follows the system.
nonisolated enum VoiceLanguage {
    static let defaultsKey = "voiceLanguage"

    /// Languages offered in Settings besides "Same as system". The prompts are in English and work in any
    /// language the models speak; this is only a short list to pick from.
    static let choices = ["en", "ru", "uk", "de", "fr", "es", "it", "pt", "pl", "tr", "ja", "ko", "zh-Hans"]

    /// The picked language, or nil for "Same as system".
    static func setting(_ defaults: UserDefaults = .standard) -> String? {
        guard let value = defaults.string(forKey: defaultsKey), !value.isEmpty else { return nil }
        return value
    }

    /// BCP 47 code of the language in effect.
    static func current(_ defaults: UserDefaults = .standard) -> String {
        setting(defaults) ?? system
    }

    static var system: String { Locale.preferredLanguages.first ?? "en" }

    /// "Русский", "English": the language's own name.
    static func nativeName(_ code: String) -> String {
        Locale(identifier: code).localizedString(forIdentifier: code)?.localizedCapitalized ?? code
    }
}

/// Strings of the app's catalog in a language other than the UI's: for data the models read in the user's
/// language (color names), when the voice language differs from the system one.
nonisolated enum Localization {
    /// `key` is the English source text. Falls back to it when the app has no such localization.
    static func string(_ key: String, language: String) -> String {
        guard let bundle = bundle(for: language) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    private static func bundle(for language: String) -> Bundle? {
        let base = Locale(identifier: language).language.languageCode?.identifier
        for candidate in [language, base].compactMap({ $0 }) {
            if let path = Bundle.main.path(forResource: candidate, ofType: "lproj"), let bundle = Bundle(path: path) {
                return bundle
            }
        }
        return nil
    }
}
