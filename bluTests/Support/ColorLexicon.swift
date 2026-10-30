import Foundation
@testable import blu

/// Matches Russian color adjectives in any case/gender/number ("синий", "синяя", "синему", "синенький").
nonisolated enum ColorLexicon {
    private static let adjectiveEndings: Set<String> = [
        "ий", "ый", "ой", "ая", "яя", "ое", "ее", "ие", "ые",
        "его", "ого", "ему", "ому", "им", "ым", "ей", "ую", "юю", "их", "ых", "ими", "ыми", "ем", "ом",
    ]
    private static let diminutive = ["еньк", "оньк"]
    private static let diminutiveEndings: Set<String> = ["ий", "ая", "ое", "ие", "ого", "ому", "им", "ой", "ую"]

    static func color(for word: String) -> BlobColor? {
        let w = TextNormalizer.normalizeWord(word)
        guard !w.isEmpty else { return nil }
        return BlobColor.allCases.first { matches(w, $0) }
    }

    static func matches(_ word: String, _ color: BlobColor) -> Bool {
        if color.englishWords.contains(word) { return true }
        for stem in color.russianStems where word.hasPrefix(stem) {
            let rest = String(word.dropFirst(stem.count))
            if adjectiveEndings.contains(rest) { return true }
            // "син" + "ий"/"яя" variants handled above; "голуб" + "ой"; diminutives: "син"+"еньк"+"ий".
            for d in diminutive where rest.hasPrefix(d) {
                if diminutiveEndings.contains(String(rest.dropFirst(d.count))) { return true }
            }
        }
        return false
    }
}

/// Only for the offline rule parser of the tests: the app understands colors through the model (AGENTS.md).
nonisolated extension BlobColor {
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
