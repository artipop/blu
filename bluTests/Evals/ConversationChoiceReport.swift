import Foundation
@testable import blu

/// The conversation choice part of the scenario eval (D46): over the steps that expect a conversation (a new one or
/// that of an earlier step), how often the parser's own word, the decision model's leader and the final choice were
/// right; and for the decision model, what each ask threshold would do — how often the app would ask, and how often
/// that question falls on a step that would have gone wrong.
nonisolated enum ConversationChoiceReport {
    static let thresholds: [Double] = [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]

    static func render(_ configs: [EvalConfig], samples: [String: [EvalSample]], askMargin: Double) -> String {
        var out = "\n## Conversation choice (D46)\n\n"
        out += "Steps that expect a conversation (a new one or that of an earlier step), one addressee. "
        out += "*parser* — the parser's own `conversation`; *decision* — the decision model's leader (when it was asked: "
        out += "the project had conversations); *final* — where the command went or would have gone; *asked* — the app "
        out += "asked instead, at margin < \(fmt(askMargin)). Parse time is wall clock, both calls included.\n\n"
        out += "| config | steps | parser | decision (asked n) | final | asked | parse p50 / p90 |\n|---|---|---|---|---|---|---|\n"
        for config in configs {
            let all = samples[config.id] ?? []
            let steps = all.filter { $0.metrics[ConversationMetric.parserCorrect] != nil }
            let decided = steps.filter { $0.metrics[ConversationMetric.decided] == 1 }
            let wall = MetricStats(all.compactMap { $0.metrics[ConversationMetric.parseWall] })
            out += "| \(config.id) | \(steps.count) | \(rate(steps, ConversationMetric.parserCorrect)) | "
            out += decided.isEmpty ? "— | " : "\(rate(decided, ConversationMetric.decisionCorrect)) (\(decided.count)) | "
            out += "\(rate(steps, ConversationMetric.finalCorrect)) | "
            out += decided.isEmpty ? "— | " : "\(rate(steps, ConversationMetric.asked)) | "
            out += "\(wall.map { "\(Int($0.median)) / \(Int($0.p90))" } ?? "—") ms |\n"
        }

        for config in configs {
            let decided = (samples[config.id] ?? []).filter { $0.metrics[ConversationMetric.decided] == 1 }
            guard !decided.isEmpty else { continue }
            out += "\n### Ask threshold: \(config.id)\n\n"
            out += "Over the \(decided.count) steps the decision model chose for. *wrong* — its leader was not the "
            out += "expected conversation; *parser wrong* — the parser's own word was not (same trial). A threshold asks "
            out += "when margin (leader − runner-up) is below it.\n\n"
            out += "| threshold | asked | of asked: leader wrong | wrong caught | wrong left | parser wrong caught | right but asked |\n"
            out += "|---|---|---|---|---|---|---|\n"
            let wrong = decided.filter { $0.metrics[ConversationMetric.decisionCorrect] == 0 }
            let parserWrong = decided.filter { $0.metrics[ConversationMetric.parserCorrect] == 0 }
            for threshold in thresholds {
                let asks: (EvalSample) -> Bool = { ($0.metrics[ConversationMetric.margin] ?? 1) < threshold }
                let asked = decided.filter(asks)
                let askedWrong = asked.filter { $0.metrics[ConversationMetric.decisionCorrect] == 0 }
                out += "| \(fmt(threshold)) | \(count(asked.count, decided.count)) | \(count(askedWrong.count, asked.count)) | "
                out += "\(count(askedWrong.count, wrong.count)) | \(wrong.count - askedWrong.count) | "
                out += "\(count(parserWrong.filter(asks).count, parserWrong.count)) | \(asked.count - askedWrong.count) |\n"
            }
            let hard = Dictionary(grouping: decided, by: \.caseId).compactMap { id, group -> String? in
                let margins = group.compactMap { $0.metrics[ConversationMetric.margin] }.sorted()
                let right = group.filter { $0.metrics[ConversationMetric.decisionCorrect] == 1 }.count
                guard right < group.count || (margins.first ?? 1) < 0.5 else { return nil }
                return "- `\(id)` «\(group[0].title)»: leader right \(right)/\(group.count), margins "
                    + margins.map(fmt).joined(separator: ", ")
            }.sorted()
            if !hard.isEmpty { out += "\nClose or wrong steps:\n\n" + hard.joined(separator: "\n") + "\n" }
        }
        return out
    }

    /// Every sample with its metrics, one JSON object per line, next to the run's report (for a closer look).
    static func writeSamples(_ samples: [String: [EvalSample]], next markdown: URL) throws {
        let url = markdown.deletingPathExtension().appendingPathExtension("samples.jsonl")
        var lines: [String] = []
        for (config, list) in samples.sorted(by: { $0.key < $1.key }) {
            for sample in list {
                let object: [String: Any] = ["config": config, "case": sample.caseId, "title": sample.title,
                                             "passed": sample.passed, "known": sample.known ?? NSNull(),
                                             "failing": sample.checks.filter { !$0.passed }.map(\.name),
                                             "output": sample.output ?? NSNull(), "metrics": sample.metrics]
                let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
                lines.append(String(decoding: data, as: UTF8.self))
            }
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private static func rate(_ samples: [EvalSample], _ metric: String) -> String {
        let values = samples.compactMap { $0.metrics[metric] }
        guard !values.isEmpty else { return "—" }
        return count(Int(values.reduce(0, +)), values.count)
    }

    private static func count(_ part: Int, _ whole: Int) -> String {
        whole == 0 ? "0" : "\(part)/\(whole) (\(Int((Double(part) / Double(whole) * 100).rounded()))%)"
    }

    private static func fmt(_ value: Double) -> String { String(format: "%.2f", value) }
}
