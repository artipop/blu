import Foundation

nonisolated enum TextNormalizer {
    /// Lowercases, drops diacritics ("é" → "e"), strips punctuation from the edges.
    static func normalizeWord(_ word: some StringProtocol) -> String {
        let lowered = String(word).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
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
