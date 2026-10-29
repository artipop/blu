import Foundation

/// Fixed palette of blob colors. Each color carries the words used to address it by voice or text.
nonisolated enum BlobColor: String, Codable, Sendable, CaseIterable, Identifiable {
    case blue, red, green, yellow, orange, purple, pink, cyan

    var id: String { rawValue }

    /// The name in the UI language.
    var displayName: String {
        switch self {
        case .blue: String(localized: "Blue")
        case .red: String(localized: "Red")
        case .green: String(localized: "Green")
        case .yellow: String(localized: "Yellow")
        case .orange: String(localized: "Orange")
        case .purple: String(localized: "Purple")
        case .pink: String(localized: "Pink")
        case .cyan: String(localized: "Cyan")
        }
    }

    /// The name in `language` (BCP 47): the voice and the parser get colors in the user's language, which may
    /// differ from the UI's. The English name is the catalog key.
    func name(inLanguage language: String) -> String {
        Localization.string(rawValue.capitalized, language: language)
    }

    /// The name in every language the app has, for names a blob got from its color before the language changed.
    var namesInAllLanguages: Set<String> {
        Set(Bundle.main.localizations.map { name(inLanguage: $0) } + [displayName, rawValue.capitalized])
    }

    /// Linear-ish sRGB components in 0...1.
    var rgb: (red: Double, green: Double, blue: Double) {
        switch self {
        case .blue: (0.22, 0.45, 1.00)
        case .red: (1.00, 0.27, 0.30)
        case .green: (0.20, 0.85, 0.48)
        case .yellow: (1.00, 0.83, 0.20)
        case .orange: (1.00, 0.55, 0.15)
        case .purple: (0.62, 0.36, 1.00)
        case .pink: (1.00, 0.42, 0.75)
        case .cyan: (0.25, 0.85, 0.95)
        }
    }

    /// Russian adjective stems (after "ё" → "е" normalization). Combined with adjective endings.
    var russianStems: [String] {
        switch self {
        case .blue: ["син"]
        case .red: ["красн"]
        case .green: ["зелен"]
        case .yellow: ["желт"]
        case .orange: ["оранжев"]
        case .purple: ["фиолетов", "сиренев"]
        case .pink: ["розов"]
        case .cyan: ["голуб", "бирюзов"]
        }
    }

    /// Whole English words.
    var englishWords: [String] {
        switch self {
        case .blue: ["blue"]
        case .red: ["red"]
        case .green: ["green"]
        case .yellow: ["yellow"]
        case .orange: ["orange"]
        case .purple: ["purple", "violet"]
        case .pink: ["pink"]
        case .cyan: ["cyan", "teal"]
        }
    }
}
