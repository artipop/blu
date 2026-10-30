import Foundation
@testable import blu

/// Evals (D40): run cases many times against one or more configurations and measure — the share of passes, which
/// checks fail, latency, tokens, price — then compare with a reference, the accepted baseline and the previous run.
/// An eval measures and never fits anything: prompts change only by general rules (AGENTS.md).
///
/// This file knows nothing about parsing or voice: a suite turns one trial into `EvalSample`s, everything else
/// (aggregation, comparison, the regression gate, the JSON and markdown reports) is shared. A voice-provider suite
/// (ROADMAP 10) plugs in the same way: `subject` is the provider and its model, the prompt is a `voice.md` variant,
/// a case is a spoken phrase, checks are "understood the words" / "delegated", metrics are `EvalMetric.firstAudio`,
/// `EvalMetric.bargeIn`, `EvalMetric.cost`.

/// What a suite runs against: a model (or a voice provider) and a version of the prompt.
nonisolated struct EvalConfig: Codable, Sendable, Hashable {
    /// The model or provider, e.g. `gpt-4.1-mini`.
    var subject: String
    var prompt: PromptVariant
    /// Matches configurations between runs: the subject and the prompt's label (not its text: a changed text under
    /// the same label is exactly what a comparison is for).
    var id: String

    init(subject: String, prompt: PromptVariant) {
        self.subject = subject
        self.prompt = prompt
        id = "\(subject) · \(prompt.label)"
    }
}

/// A prompt version: the built-in texts or a folder laid out like `BLU_PROMPTS_DIR` (`commands.md`, `voice.md`).
nonisolated struct PromptVariant: Codable, Sendable, Hashable {
    /// `builtin`, or the folder's name.
    var label: String
    var directory: String?
    /// A short hash of the texts used, to see whether the prompt changed between runs.
    var hash: String
}

/// Metric names shared by suites. Lower is better for all of them.
nonisolated enum EvalMetric {
    /// Model time for a parse (all calls of the step), milliseconds.
    static let latency = "latency_ms"
    static let inputTokens = "input_tokens"
    static let cachedInputTokens = "cached_input_tokens"
    static let outputTokens = "output_tokens"
    static let cost = "cost_usd"
    /// Calls the provider failed (HTTP errors, timeouts): counted apart, so an outage doesn't read as a bad prompt.
    static let providerErrors = "provider_errors"
    /// Voice providers: from the end of the user's speech to the first sound of the answer, milliseconds.
    static let firstAudio = "first_audio_ms"
    /// Voice providers: from the user's barge-in to silence, milliseconds.
    static let bargeIn = "barge_in_ms"
}

/// One trial of one case.
nonisolated struct EvalSample: Sendable {
    /// Stable between runs, e.g. `kaiten-tasks#0`.
    var caseId: String
    /// The scenario (or another grouping).
    var group: String
    /// What was said.
    var title: String
    /// The case is a known issue: it still has a pass rate, it just doesn't hide.
    var known: String?
    var checks: [StepCheck]
    var metrics: [String: Double] = [:]
    /// What came out (the task text the agent got), to see failures without rerunning.
    var output: String?

    var passed: Bool { checks.allSatisfy(\.passed) }
}

nonisolated struct MetricStats: Codable, Sendable, Equatable {
    var count: Int
    var median: Double
    var p90: Double
    var mean: Double
    var total: Double

    init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        count = sorted.count
        let mid = sorted.count / 2
        median = sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
        // Nearest rank.
        p90 = sorted[max(0, Int((0.9 * Double(sorted.count)).rounded(.up)) - 1)]
        total = sorted.reduce(0, +)
        mean = total / Double(sorted.count)
    }

    static func of(_ samples: [EvalSample]) -> [String: MetricStats] {
        let names = Set(samples.flatMap(\.metrics.keys))
        var result: [String: MetricStats] = [:]
        for name in names { result[name] = MetricStats(samples.compactMap { $0.metrics[name] }) }
        return result
    }
}

nonisolated struct CaseResult: Codable, Sendable {
    var id: String
    var group: String
    var title: String
    var known: String?
    var trials: Int
    var passed: Int
    var rate: Double
    /// Check name → how many trials it failed in.
    var failingChecks: [String: Int]
    /// Distinct problems and outputs, a few of each.
    var problems: [String]
    var outputs: [String]
    var metrics: [String: MetricStats]
}

/// The 95% Wilson interval of a pass rate.
nonisolated func wilsonInterval(passed: Int, of count: Int) -> (low: Double, high: Double)? {
    guard count > 0 else { return nil }
    let n = Double(count), p = Double(passed) / n, z = 1.96
    let center = (p + z * z / (2 * n)) / (1 + z * z / n)
    let margin = z * (p * (1 - p) / n + z * z / (4 * n * n)).squareRoot() / (1 + z * z / n)
    return (max(0, center - margin), min(1, center + margin))
}

nonisolated struct ConfigSummary: Codable, Sendable {
    var samples: Int
    var passed: Int
    /// Over every case, known ones included: the number the regression gate looks at.
    var rate: Double
    var rateWithoutKnown: Double?
    var knownRate: Double?
    var failingChecks: [String: Int]
    var metrics: [String: MetricStats]
}

nonisolated struct ConfigResult: Codable, Sendable {
    var config: EvalConfig
    var summary: ConfigSummary
    var cases: [CaseResult]

    init(config: EvalConfig, samples: [EvalSample]) {
        self.config = config
        var order: [String] = []
        var byCase: [String: [EvalSample]] = [:]
        for sample in samples {
            if byCase[sample.caseId] == nil { order.append(sample.caseId) }
            byCase[sample.caseId, default: []].append(sample)
        }
        cases = order.map { id in
            let trials = byCase[id]!
            let passed = trials.filter(\.passed).count
            return CaseResult(id: id, group: trials[0].group, title: trials[0].title, known: trials[0].known,
                              trials: trials.count, passed: passed, rate: Double(passed) / Double(trials.count),
                              failingChecks: Self.failing(trials),
                              problems: Self.distinct(trials.flatMap { $0.checks.compactMap(\.problem) }, limit: 3),
                              outputs: Self.distinct(trials.compactMap(\.output), limit: 3),
                              metrics: MetricStats.of(trials))
        }
        let known = samples.filter { $0.known != nil }
        let plain = samples.filter { $0.known == nil }
        summary = ConfigSummary(samples: samples.count, passed: samples.filter(\.passed).count,
                                rate: Self.rate(samples) ?? 0, rateWithoutKnown: Self.rate(plain),
                                knownRate: Self.rate(known), failingChecks: Self.failing(samples),
                                metrics: MetricStats.of(samples))
    }

    private static func rate(_ samples: [EvalSample]) -> Double? {
        samples.isEmpty ? nil : Double(samples.filter(\.passed).count) / Double(samples.count)
    }

    private static func failing(_ samples: [EvalSample]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for sample in samples {
            for name in Set(sample.checks.filter { !$0.passed }.map(\.name)) { counts[name, default: 0] += 1 }
        }
        return counts
    }

    private static func distinct(_ values: [String], limit: Int) -> [String] {
        var seen: [String] = []
        for value in values where !seen.contains(value) {
            seen.append(value)
            if seen.count == limit { break }
        }
        return seen
    }
}

nonisolated struct EvalReport: Codable, Sendable {
    var schema = 1
    var suite: String
    var startedAt: String
    var trials: Int
    var configs: [ConfigResult]

    func config(_ id: String) -> ConfigResult? { configs.first { $0.config.id == id } }
}

// MARK: Comparison

nonisolated struct EvalComparison: Sendable {
    struct Change: Sendable {
        var caseId: String
        var title: String
        var before: Double
        var after: Double
    }

    /// "reference", "baseline", "previous run".
    var against: String
    var baseConfig: EvalConfig
    var config: EvalConfig
    var before: Double
    var after: Double
    /// Samples behind each rate.
    var beforeCount: Int
    var afterCount: Int
    var better: [Change]
    var worse: [Change]

    var delta: Double { after - before }

    /// How many standard errors the drop is (a two-proportion z-test, pooled): above 1.645 it is unlikely to be
    /// noise (one-sided, p < 0.05). Positive for a drop.
    var dropZ: Double {
        guard beforeCount > 0, afterCount > 0 else { return 0 }
        let pooled = (before * Double(beforeCount) + after * Double(afterCount)) / Double(beforeCount + afterCount)
        let variance = pooled * (1 - pooled) * (1 / Double(beforeCount) + 1 / Double(afterCount))
        guard variance > 0 else { return before > after ? .infinity : 0 }
        return (before - after) / variance.squareRoot()
    }

    init(_ new: ConfigResult, against old: ConfigResult, name: String) {
        against = name
        baseConfig = old.config
        config = new.config
        before = old.summary.rate
        after = new.summary.rate
        beforeCount = old.summary.samples
        afterCount = new.summary.samples
        let changes = new.cases.compactMap { item -> Change? in
            guard let was = old.cases.first(where: { $0.id == item.id }), was.rate != item.rate else { return nil }
            return Change(caseId: item.id, title: item.title, before: was.rate, after: item.rate)
        }
        better = changes.filter { $0.after > $0.before }.sorted { $0.after - $0.before > $1.after - $1.before }
        worse = changes.filter { $0.after < $0.before }.sorted { $0.before - $0.after > $1.before - $1.after }
    }

    /// The pass rate fell by more than `maxDrop` (a share, 0.05 = five points).
    func droppedOver(_ maxDrop: Double) -> Bool { before - after > maxDrop + 1e-9 }

    /// A regression: the drop is over `maxDrop` and is not noise. With 75 samples two runs of the same thing differ
    /// by about ±5 points, so a bare threshold would fail every sixth run for nothing.
    func regressed(maxDrop: Double) -> Bool { droppedOver(maxDrop) && dropZ > 1.645 }
}

/// Every comparison of a run: each configuration against the run's first one (a prompt variant or another model
/// against the reference), against the accepted baseline and against the previous run.
nonisolated func evalComparisons(_ report: EvalReport, baseline: EvalReport?, previous: EvalReport?) -> [EvalComparison] {
    var result: [EvalComparison] = []
    if let reference = report.configs.first {
        for config in report.configs.dropFirst() {
            result.append(EvalComparison(config, against: reference, name: "reference"))
        }
    }
    for (name, old) in [("baseline", baseline), ("previous run", previous)] {
        guard let old else { continue }
        for (index, config) in report.configs.enumerated() {
            // The same model and prompt label; for the run's reference, else the old reference: a new default
            // model is still compared with what it replaces.
            let base = old.config(config.config.id) ?? (index == 0 ? old.configs.first : nil)
            if let base { result.append(EvalComparison(config, against: base, name: name)) }
        }
    }
    return result
}

/// The comparisons that fail the profile: against the reference and the baseline. The previous run may have been
/// an experiment, so it is reported, not enforced.
nonisolated func evalRegressions(_ comparisons: [EvalComparison], maxDrop: Double) -> [EvalComparison] {
    comparisons.filter { $0.against != "previous run" && $0.regressed(maxDrop: maxDrop) }
}

// MARK: Files

/// `evals/` in the repository: `runs/` (git-ignored, every run), `baseline.json` and `baseline.md` (committed, the
/// accepted state that changes only on purpose), `prices.json`.
nonisolated struct EvalStore {
    var root: URL
    var runs: URL { root.appendingPathComponent("runs", isDirectory: true) }

    func baseline(_ suite: String) -> EvalReport? { load(root.appendingPathComponent("\(suite)-baseline.json")) }

    func previousRun(_ suite: String) -> EvalReport? {
        let files = (try? FileManager.default.contentsOfDirectory(at: runs, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix(suite + "-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.last.flatMap(load)
    }

    /// Writes the run; returns the markdown file.
    @discardableResult
    func write(_ report: EvalReport, markdown: String) throws -> URL {
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        let name = "\(report.suite)-\(report.startedAt.replacingOccurrences(of: ":", with: ""))"
        try Self.encode(report).write(to: runs.appendingPathComponent(name + ".json"))
        let md = runs.appendingPathComponent(name + ".md")
        try markdown.write(to: md, atomically: true, encoding: .utf8)
        return md
    }

    func accept(_ report: EvalReport, markdown: String) throws {
        try Self.encode(report).write(to: root.appendingPathComponent("\(report.suite)-baseline.json"))
        try markdown.write(to: root.appendingPathComponent("\(report.suite)-baseline.md"), atomically: true, encoding: .utf8)
    }

    private func load(_ url: URL) -> EvalReport? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(EvalReport.self, from: data)
    }

    static func encode(_ report: EvalReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(report)
    }
}

/// Prices per million tokens, from `evals/prices.json`; a model missing there has no cost in the report.
nonisolated struct EvalPrices: Codable, Sendable {
    struct Price: Codable, Sendable {
        var input: Double
        var cachedInput: Double?
        var output: Double
    }
    var asOf: String?
    var models: [String: Price]

    static func load(_ url: URL) -> EvalPrices {
        guard let data = try? Data(contentsOf: url),
              let prices = try? JSONDecoder().decode(EvalPrices.self, from: data) else { return EvalPrices(models: [:]) }
        return prices
    }

    /// An exact name, else a dated snapshot of a known one (`gpt-4.1-mini-2025-04-14`).
    func price(_ model: String) -> Price? {
        if let price = models[model] { return price }
        return models.first { key, _ in
            model.hasPrefix(key + "-") && model.dropFirst(key.count + 1).first?.isNumber == true
        }?.value
    }

    func cost(_ usage: ModelUsage, model: String) -> Double? {
        guard let price = price(model) else { return nil }
        let cached = Double(usage.cachedInputTokens)
        let fresh = Double(usage.inputTokens) - cached
        let input: Double = fresh * price.input + cached * (price.cachedInput ?? price.input)
        let output: Double = Double(usage.outputTokens) * price.output
        return (input + output) / 1_000_000
    }
}

// MARK: Markdown

nonisolated enum EvalMarkdown {
    static func render(_ report: EvalReport, comparisons: [EvalComparison], maxDrop: Double) -> String {
        var lines = ["# Eval: \(report.suite) — \(report.startedAt)", "",
                     "\(report.trials) runs per scenario. Pass = every check of the step passed. Known steps count too. "
                     + "[low–high] is the 95% interval of the pass rate.",
                     "", "## Summary", "",
                     "| config | prompt | pass | without known | known | checks failing | provider errors | latency p50 / p90 | tokens in (cached) / out | cost |",
                     "|---|---|---|---|---|---|---|---|---|---|"]
        for result in report.configs {
            let s = result.summary
            let tokens = "\(int(s.metrics[EvalMetric.inputTokens]?.total)) (\(int(s.metrics[EvalMetric.cachedInputTokens]?.total))) / \(int(s.metrics[EvalMetric.outputTokens]?.total))"
            lines.append("| \(result.config.subject) | \(result.config.prompt.label) `\(result.config.prompt.hash)` | "
                         + "\(percent(s.rate)) \(interval(s.passed, s.samples)) (\(s.passed)/\(s.samples)) | \(percent(s.rateWithoutKnown)) | \(percent(s.knownRate)) | "
                         + "\(checks(s.failingChecks)) | \(int(s.metrics[EvalMetric.providerErrors]?.total ?? 0)) | "
                         + "\(ms(s.metrics[EvalMetric.latency])) | \(tokens) | \(usd(s.metrics[EvalMetric.cost]?.total)) |")
        }

        if !comparisons.isEmpty {
            lines += ["", "## Changes", ""]
            for c in comparisons {
                let flag = c.against != "previous run" && c.regressed(maxDrop: maxDrop) ? " **— regression**"
                    : c.droppedOver(maxDrop) ? String(format: " — a drop, but within noise (z %.1f)", c.dropZ) : ""
                let base = c.against == "reference" ? c.baseConfig.id
                    : "\(c.against) \(c.baseConfig.id) `\(c.baseConfig.prompt.hash)`"
                lines.append("- **\(c.config.id)** vs \(base): \(percent(c.before)) → \(percent(c.after)) (\(points(c.delta)))\(flag)")
                for change in c.better { lines.append("  - better: `\(change.caseId)` «\(change.title)» \(percent(change.before)) → \(percent(change.after))") }
                for change in c.worse { lines.append("  - worse: `\(change.caseId)` «\(change.title)» \(percent(change.before)) → \(percent(change.after))") }
            }
        }

        for result in report.configs {
            lines += ["", "## Steps: \(result.config.id)", "",
                      "| step | phrase | pass | failing checks | latency p50 / p90 | cost / step |", "|---|---|---|---|---|---|"]
            for item in result.cases {
                let known = item.known.map { " *(known: \(cell($0)))*" } ?? ""
                lines.append("| `\(item.id)` | \(cell(item.title))\(known) | \(percent(item.rate)) (\(item.passed)/\(item.trials)) | "
                             + "\(checks(item.failingChecks)) | \(ms(item.metrics[EvalMetric.latency])) | \(usd(item.metrics[EvalMetric.cost]?.mean)) |")
            }
            let failing = result.cases.filter { $0.rate < 1 }
            if !failing.isEmpty {
                lines += ["", "Failures:", ""]
                for item in failing {
                    lines.append("- `\(item.id)`: " + item.problems.map(cell).joined(separator: "; "))
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.0f%%", value * 100)
    }

    static func interval(_ passed: Int, _ count: Int) -> String {
        guard let (low, high) = wilsonInterval(passed: passed, of: count) else { return "" }
        return String(format: "[%.0f–%.0f]", low * 100, high * 100)
    }

    static func points(_ delta: Double) -> String { String(format: "%+.1f pp", delta * 100) }

    static func ms(_ stats: MetricStats?) -> String {
        guard let stats else { return "—" }
        return String(format: "%.0f / %.0f ms", stats.median, stats.p90)
    }

    static func usd(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value < 0.01 ? String(format: "$%.5f", value) : String(format: "$%.3f", value)
    }

    static func int(_ value: Double?) -> String { value.map { String(Int($0)) } ?? "—" }

    static func checks(_ counts: [String: Int]) -> String {
        counts.isEmpty ? "—" : counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\(cell($0.key)) ×\($0.value)" }.joined(separator: ", ")
    }

    static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }
}
