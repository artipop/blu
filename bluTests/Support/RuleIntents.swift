import Foundation
@testable import blu

/// Test double: the rule-based intents the app used before the LLM parser (D32).
nonisolated enum RuleIntents {
    static func interpret(_ command: String) -> CommandIntent {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = TextNormalizer.normalizePhrase(text)
        if n.isEmpty { return .attention }

        let cancelPhrases = ["cancel the task", "stop the task", "cancel task", "stop task"]
        if cancelPhrases.contains(where: { n.contains($0) }) || n == "cancel" { return .cancelTask }

        let silence = ["be quiet", "shut up", "hush", "quiet", "stop"]
        if silence.contains(n) { return .stopSpeaking }

        let show = ["show the result", "show result", "show me", "show"]
        if show.contains(n) || n.hasPrefix("show the result") { return .showResult }

        let collapse = ["collapse", "close"]
        if collapse.contains(n) { return .collapse }

        let status = ["status", "how's it going", "how is it going", "how are things"]
        if status.contains(where: { n.hasPrefix($0) }) { return .status }

        let refinePrefixes = ["no", "wait", "stop", "i meant", "actually"]
        let firstWords = n.split(separator: " ")
        for prefix in refinePrefixes {
            let pw = prefix.split(separator: " ")
            if firstWords.count > pw.count, Array(firstWords.prefix(pw.count)) == pw {
                return .refine(stripRefinePrefix(text, refinePrefixes))
            }
        }
        return .instruct(text)
    }

    /// "Wait, I meant the sidebar" → "the sidebar".
    private static func stripRefinePrefix(_ text: String, _ prefixes: [String]) -> String {
        var rest = text
        var changed = true
        while changed {
            changed = false
            let trimmed = rest.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.:;!—–-")))
            let lowered = trimmed.lowercased()
            for p in prefixes.sorted(by: { $0.count > $1.count }) where lowered.hasPrefix(p) {
                let after = trimmed.dropFirst(p.count)
                if after.first.map({ $0.isLetter }) == true { continue } // "nothing" is not "no"
                rest = String(after)
                changed = true
                break
            }
            if !changed { rest = trimmed }
        }
        return rest.isEmpty ? text : rest
    }
}
