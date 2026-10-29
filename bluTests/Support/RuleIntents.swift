import Foundation
@testable import blu

/// Test double: the rule-based intents the app used before the LLM parser (D32).
nonisolated enum RuleIntents {
    static func interpret(_ command: String) -> CommandIntent {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = TextNormalizer.normalizePhrase(text)
        if n.isEmpty { return .attention }

        let cancelPhrases = ["останови задачу", "отмени задачу", "отмена задачи", "прекрати задачу",
                             "останови работу", "cancel task", "stop task"]
        if cancelPhrases.contains(where: { n.contains($0) }) || n == "отмена" || n == "отмени" {
            return .cancelTask
        }

        let silence = ["замолчи", "помолчи", "тихо", "хватит говорить", "shut up", "be quiet", "стоп", "стой"]
        if silence.contains(n) { return .stopSpeaking }

        let show = ["покажи результат", "покажи что получилось", "покажи", "show result", "show"]
        if show.contains(n) || n.hasPrefix("покажи результат") { return .showResult }

        let collapse = ["сверни", "свернись", "закрой", "collapse", "close"]
        if collapse.contains(n) { return .collapse }

        let status = ["что у тебя", "как дела", "статус", "status", "как там", "что с задачей", "ты как"]
        if status.contains(where: { n.hasPrefix($0) }) { return .status }

        let refinePrefixes = ["нет", "стой", "стоп", "погоди", "подожди", "я имел в виду", "я имела в виду",
                              "точнее", "уточняю", "уточнение", "no", "wait", "i meant", "actually"]
        let firstWords = n.split(separator: " ")
        for prefix in refinePrefixes {
            let pw = prefix.split(separator: " ")
            if firstWords.count > pw.count, Array(firstWords.prefix(pw.count)) == pw {
                return .refine(stripRefinePrefix(text, refinePrefixes))
            }
        }
        return .instruct(text)
    }

    /// "Стой, я имел в виду боковую панель" → "боковую панель".
    private static func stripRefinePrefix(_ text: String, _ prefixes: [String]) -> String {
        var rest = text
        var changed = true
        while changed {
            changed = false
            let trimmed = rest.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.:;!—–-")))
            let lowered = trimmed.lowercased()
            for p in prefixes.sorted(by: { $0.count > $1.count }) where lowered.hasPrefix(p) {
                let after = trimmed.dropFirst(p.count)
                if after.first.map({ $0.isLetter }) == true { continue } // "нету" is not "нет"
                rest = String(after)
                changed = true
                break
            }
            if !changed { rest = trimmed }
        }
        return rest.isEmpty ? text : rest
    }
}
