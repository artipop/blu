import CoreGraphics
import Foundation

nonisolated enum RouteMatchKind: String, Sendable, Equatable {
    case name, alias, color, position, context
}

nonisolated struct AddressContext: Sendable, Equatable {
    var projectId: UUID
    var at: Date
}

nonisolated enum RouteResult: Sendable, Equatable {
    /// `command` is the text after the addressee; may be empty when the user only called the blob.
    case routed(projectId: UUID, command: String, via: RouteMatchKind)
    /// Several projects match the addressee; the user must clarify. Never pick one at random.
    case ambiguous(candidates: [UUID], command: String, term: String)
    /// No addressee and no fresh context.
    case unaddressed(command: String)
    case empty
}

/// Determines which project an utterance is addressed to.
nonisolated struct ProjectRouter: Sendable {
    /// How long the previous addressee stays implicit.
    var contextWindow: TimeInterval = 90
    /// Words that may precede the addressee ("эй, синий").
    var fillerWords: Set<String> = ["эй", "hey", "ok", "окей", "слушай", "так", "ну"]
    /// Longest multi-word name/alias considered.
    var maxNameWords = 4

    init(contextWindow: TimeInterval = 90) {
        self.contextWindow = contextWindow
    }

    /// `positions` are blob centers on screen (points, y down), for "левый верхний, …" (D30).
    func route(_ text: String, projects: [Project], context: AddressContext? = nil,
               positions: [UUID: CGPoint] = [:], now: Date = Date()) -> RouteResult {
        let rawWords = TextNormalizer.words(text)
        guard !rawWords.isEmpty else { return .empty }

        var start = 0
        while start < rawWords.count - 1, fillerWords.contains(TextNormalizer.normalizeWord(rawWords[start])) {
            start += 1
        }
        let words = Array(rawWords[start...])
        let normalized = words.map { TextNormalizer.normalizeWord($0) }

        // 1. Exact name / alias, longest phrase first.
        for n in stride(from: min(maxNameWords, words.count), through: 1, by: -1) {
            let phrase = normalized[0..<n].joined(separator: " ")
            guard !phrase.isEmpty else { continue }
            var hits: [(UUID, RouteMatchKind)] = []
            for p in projects {
                if TextNormalizer.normalizePhrase(p.name) == phrase {
                    hits.append((p.id, .name))
                } else if p.aliases.contains(where: { TextNormalizer.normalizePhrase($0) == phrase }) {
                    hits.append((p.id, .alias))
                }
            }
            if !hits.isEmpty {
                return result(hits, command: remainder(text, afterWords: start + n), term: phrase)
            }
        }

        // 2. Position on screen, possibly with a color: "левый верхний", "тот, что справа", "синий справа".
        if let address = PositionLexicon.parseAddress(words) {
            let pool = projects.filter { address.color == nil || $0.color == address.color }
            let placed = positions.filter { id, _ in pool.contains { $0.id == id } }
            let best = address.position.best(among: placed)
            if !best.isEmpty {
                let ordered = pool.map(\.id).filter(best.contains)
                return result(ordered.map { ($0, RouteMatchKind.position) },
                              command: remainder(text, afterWords: start + address.wordCount), term: address.term)
            }
        }

        // 3. Color word.
        if let color = ColorLexicon.color(for: String(words[0])) {
            let hits = projects.filter { $0.color == color }.map { ($0.id, RouteMatchKind.color) }
            if !hits.isEmpty {
                return result(hits, command: remainder(text, afterWords: start + 1), term: normalized[0])
            }
        }

        // 4. Fresh context from the previous address.
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let context, now.timeIntervalSince(context.at) <= contextWindow,
           projects.contains(where: { $0.id == context.projectId }) {
            return .routed(projectId: context.projectId, command: command, via: .context)
        }
        return .unaddressed(command: command)
    }

    private func result(_ hits: [(UUID, RouteMatchKind)], command: String, term: String) -> RouteResult {
        var seen = Set<UUID>()
        let unique = hits.filter { seen.insert($0.0).inserted }
        if unique.count == 1 {
            return .routed(projectId: unique[0].0, command: command, via: unique[0].1)
        }
        return .ambiguous(candidates: unique.map(\.0), command: command, term: term)
    }

    /// Original text after the first `count` words, with leading punctuation removed.
    private func remainder(_ text: String, afterWords count: Int) -> String {
        var index = text.startIndex
        var seen = 0
        var inWord = false
        while index < text.endIndex {
            let ch = text[index]
            if ch.isWhitespace {
                if inWord { seen += 1; inWord = false; if seen == count { break } }
            } else {
                inWord = true
            }
            index = text.index(after: index)
        }
        if inWord { return "" } // the address consumed the whole text
        let rest = text[index...]
        return rest.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",:;.!—–-")))
    }
}
