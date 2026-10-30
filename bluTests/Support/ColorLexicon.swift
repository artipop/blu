import Foundation
@testable import blu

/// Color words for the offline rule parser of the tests: the app understands colors through the model (AGENTS.md).
nonisolated enum ColorLexicon {
    static func color(for word: String) -> BlobColor? {
        let w = TextNormalizer.normalizeWord(word)
        guard !w.isEmpty else { return nil }
        return BlobColor.allCases.first { $0.englishWords.contains(w) }
    }
}

nonisolated extension BlobColor {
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
