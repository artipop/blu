import CoreGraphics
import Foundation
@testable import blu

/// Where on screen the user points: "левый верхний", "тот, что справа", "средний" (D30).
nonisolated struct PositionQuery: Sendable, Equatable {
    nonisolated enum Horizontal: Sendable, Equatable { case left, right, center }
    nonisolated enum Vertical: Sendable, Equatable { case top, bottom, center }

    var horizontal: Horizontal?
    var vertical: Vertical?

    var isEmpty: Bool { horizontal == nil && vertical == nil }

    /// Blobs closest to the place named. One id is a clear answer; several mean "too close to tell".
    /// `positions` are blob centers in points, y growing downwards. `tolerance` is how much closer (in points)
    /// the winner must be than the next one.
    func best(among positions: [UUID: CGPoint], tolerance: CGFloat = 50) -> [UUID] {
        guard !positions.isEmpty, !isEmpty else { return [] }
        let xs = positions.values.map(\.x), ys = positions.values.map(\.y)
        let mid = CGPoint(x: xs.reduce(0, +) / CGFloat(xs.count), y: ys.reduce(0, +) / CGFloat(ys.count))
        // "Средний" alone means the middle on both axes; "верхний средний" means the middle of the top row.
        let h = horizontal ?? (vertical == .center ? .center : nil)
        let v = vertical ?? (horizontal == .center ? .center : nil)

        func score(_ p: CGPoint) -> CGFloat {
            var s: CGFloat = 0
            switch h {
            case .left: s -= p.x
            case .right: s += p.x
            case .center: s -= abs(p.x - mid.x)
            case nil: break
            }
            switch v {
            case .top: s -= p.y
            case .bottom: s += p.y
            case .center: s -= abs(p.y - mid.y)
            case nil: break
            }
            return s
        }
        let scored = positions.map { ($0.key, score($0.value)) }.sorted { $0.1 > $1.1 }
        let top = scored[0].1
        return scored.filter { top - $0.1 < tolerance }.map(\.0)
    }
}

/// Words for blob positions, and the parser for an address made of them.
nonisolated enum PositionLexicon {
    /// An address at the start of an utterance: an optional color plus a position.
    nonisolated struct Address: Sendable, Equatable {
        var color: BlobColor?
        var position: PositionQuery
        /// Words the address took, from the start of the utterance.
        var wordCount: Int
        /// The address as said, normalized ("тот что справа"): used in clarification questions.
        var term: String
    }

    /// Parses "левый верхний, …", "тот, что справа, …", "синий справа, …", "правый синий: …".
    ///
    /// A position is only taken as an address when it can't be part of the command: it is marked ("тот, что…",
    /// "пятно…") or closed by punctuation or the end of the text. So "верхнее меню поменяй" stays a command.
    static func parseAddress(_ words: [Substring]) -> Address? {
        var color: BlobColor?
        var query = PositionQuery()
        var marked = false
        var sawPosition = false
        var consumed = 0
        var closed = false
        var termWords: [String] = []

        var index = 0
        while index < words.count, index < 8 {
            let raw = words[index]
            let word = TextNormalizer.normalizeWord(raw)
            if word.isEmpty { // a lone dash or other punctuation after the address
                if sawPosition { closed = true; consumed = index + 1 }
                break
            }
            var recognized = true
            if let h = horizontal(word) {
                guard query.horizontal == nil || query.horizontal == h else { return nil }
                query.horizontal = h
                sawPosition = true
            } else if let v = vertical(word) {
                guard query.vertical == nil || query.vertical == v else { return nil }
                query.vertical = v
                sawPosition = true
            } else if isCenter(word) {
                // "средний справа": the center is on the other axis.
                if query.vertical == nil { query.vertical = .center } else if query.horizontal == nil { query.horizontal = .center }
                sawPosition = true
            } else if color == nil, let c = ColorLexicon.color(for: word) {
                color = c
            } else if markers.contains(word) || isModifier(word) {
                if markers.contains(word) { marked = true }
            } else if connectors.contains(word), index + 1 < words.count {
                // "в центре", "по центру", "слева и сверху": only between position words.
                let next = TextNormalizer.normalizeWord(words[index + 1])
                recognized = horizontal(next) != nil || vertical(next) != nil || isCenter(next)
            } else {
                recognized = false
            }
            guard recognized else { break }
            termWords.append(word)
            index += 1
            if sawPosition {
                consumed = index
                if endsWithDelimiter(raw) { closed = true; break }
            }
            if index == words.count, sawPosition { closed = true }
        }
        guard sawPosition, closed || marked else { return nil }
        let term = termWords.prefix(consumed).joined(separator: " ")
        return Address(color: color, position: query, wordCount: consumed, term: term)
    }

    // MARK: Words

    private static let markers: Set<String> = [
        "тот", "та", "то", "те", "что", "который", "которая", "которое", "которые",
        "пятно", "пятнышко", "шар", "шарик", "кружок", "блоб",
        "the", "one", "that", "which", "is", "blob",
    ]
    private static let connectors: Set<String> = ["в", "во", "на", "по", "и", "at", "in", "on", "and"]
    private static let hardEndings: Set<String> = ["ый", "ая", "ое", "ые", "ого", "ому", "ым", "ом", "ую", "ой", "ых", "ыми"]
    private static let softEndings: Set<String> = ["ий", "яя", "ее", "ие", "его", "ему", "им", "ем", "юю", "ей", "их", "ими"]

    private static func adjective(_ word: String, stem: String, endings: Set<String>) -> Bool {
        word.hasPrefix(stem) && endings.contains(String(word.dropFirst(stem.count)))
    }

    private static func isModifier(_ word: String) -> Bool {
        adjective(word, stem: "сам", endings: hardEndings) || adjective(word, stem: "крайн", endings: softEndings)
            || ["most", "far", "very"].contains(word)
    }

    static func horizontal(_ word: String) -> PositionQuery.Horizontal? {
        if adjective(word, stem: "лев", endings: hardEndings) || ["слева", "налево", "левее", "left", "leftmost"].contains(word) {
            return .left
        }
        if adjective(word, stem: "прав", endings: hardEndings) || ["справа", "направо", "правее", "right", "rightmost"].contains(word) {
            return .right
        }
        return nil
    }

    static func vertical(_ word: String) -> PositionQuery.Vertical? {
        if adjective(word, stem: "верхн", endings: softEndings)
            || ["сверху", "вверху", "наверху", "выше", "top", "upper", "topmost"].contains(word) {
            return .top
        }
        if adjective(word, stem: "нижн", endings: softEndings)
            || ["снизу", "внизу", "ниже", "bottom", "lower", "bottommost"].contains(word) {
            return .bottom
        }
        return nil
    }

    static func isCenter(_ word: String) -> Bool {
        adjective(word, stem: "средн", endings: softEndings) || adjective(word, stem: "центральн", endings: hardEndings)
            || ["посередине", "посредине", "посерединке", "центр", "центре", "центру", "середине",
                "middle", "center", "centre", "central"].contains(word)
    }

    private static func endsWithDelimiter(_ raw: Substring) -> Bool {
        guard let last = raw.last else { return false }
        return ",:;.!?—–-".contains(last)
    }
}
