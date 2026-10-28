import Foundation

nonisolated enum TextNormalizer {
    /// Lowercases, folds "ё" → "е", strips punctuation from the edges.
    static func normalizeWord(_ word: some StringProtocol) -> String {
        let lowered = word.lowercased().replacingOccurrences(of: "ё", with: "е")
        return lowered.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols).union(.whitespaces))
    }

    /// Normalizes a phrase into space-separated normalized words.
    static func normalizePhrase(_ phrase: String) -> String {
        words(phrase).map(normalizeWord).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func words(_ text: String) -> [Substring] {
        text.split(whereSeparator: { $0.isWhitespace })
    }
}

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
