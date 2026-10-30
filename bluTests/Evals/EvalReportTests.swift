import Foundation
import Testing
@testable import blu

/// The eval bookkeeping, offline: aggregation, percentiles, comparisons, the regression gate, prices, files.
@Suite("Eval reports")
struct EvalReportTests {
    static let builtin = PromptVariant(label: "builtin", directory: nil, hash: "aaaa")
    static let variant = PromptVariant(label: "shorter", directory: "evals/prompts/shorter", hash: "bbbb")

    static func sample(_ id: String, _ passed: Bool, known: String? = nil, latency: Double = 100,
                       failing: String = "intent") -> EvalSample {
        EvalSample(caseId: id, group: "s", title: "phrase \(id)", known: known,
                   checks: [StepCheck(name: "parsed", passed: true),
                            StepCheck(name: failing, passed: passed, problem: passed ? nil : "\(failing) is wrong")],
                   metrics: [EvalMetric.latency: latency, EvalMetric.cost: 0.001])
    }

    @Test func aggregatesCasesAndKnownSeparately() {
        let samples = [Self.sample("s#0", true), Self.sample("s#1", false, known: "x"),
                       Self.sample("s#0", false), Self.sample("s#1", true, known: "x")]
        let result = ConfigResult(config: EvalConfig(subject: "m", prompt: Self.builtin), samples: samples)
        #expect(result.cases.map(\.id) == ["s#0", "s#1"])
        #expect(result.cases[0].rate == 0.5)
        #expect(result.cases[0].failingChecks == ["intent": 1])
        #expect(result.cases[1].known == "x")
        #expect(result.summary.rate == 0.5)
        #expect(result.summary.rateWithoutKnown == 0.5)
        #expect(result.summary.knownRate == 0.5)
        #expect(result.summary.metrics[EvalMetric.cost]?.total == 0.004)
    }

    @Test func medianAndNearestRankP90() throws {
        let stats = try #require(MetricStats((1...10).map(Double.init)))
        #expect(stats.median == 5.5)
        #expect(stats.p90 == 9)
        let one = try #require(MetricStats([42]))
        #expect(one.median == 42 && one.p90 == 42)
        #expect(MetricStats([]) == nil)
    }

    @Test func comparesAgainstReferenceBaselineAndPrevious() {
        let reference = ConfigResult(config: EvalConfig(subject: "m", prompt: Self.builtin),
                                     samples: [Self.sample("s#0", true), Self.sample("s#1", true)])
        let worse = ConfigResult(config: EvalConfig(subject: "m", prompt: Self.variant),
                                 samples: [Self.sample("s#0", true), Self.sample("s#1", false)])
        let report = EvalReport(suite: "s", startedAt: "now", trials: 1, configs: [reference, worse])
        let old = EvalReport(suite: "s", startedAt: "before", trials: 1, configs: [worse])
        let comparisons = evalComparisons(report, baseline: nil, previous: old)

        let againstReference = comparisons.filter { $0.against == "reference" }
        #expect(againstReference.count == 1)
        #expect(againstReference[0].worse.map(\.caseId) == ["s#1"])
        #expect(againstReference[0].regressed(maxDrop: 0.05))
        #expect(!againstReference[0].regressed(maxDrop: 0.5))
        // The previous run is reported, never enforced.
        #expect(comparisons.contains { $0.against == "previous run" })
        #expect(evalRegressions(comparisons, maxDrop: 0.05).map(\.against) == ["reference"])

        let markdown = EvalMarkdown.render(report, comparisons: comparisons, maxDrop: 0.05)
        #expect(markdown.contains("**— regression**"))
        #expect(markdown.contains("worse: `s#1`"))
    }

    @Test func aNewDefaultModelIsComparedWithTheOldReference() {
        let old = ConfigResult(config: EvalConfig(subject: "old-model", prompt: Self.builtin),
                               samples: [Self.sample("s#0", true)])
        let new = ConfigResult(config: EvalConfig(subject: "new-model", prompt: Self.builtin),
                               samples: [Self.sample("s#0", false)])
        let comparisons = evalComparisons(EvalReport(suite: "s", startedAt: "now", trials: 1, configs: [new]),
                                          baseline: EvalReport(suite: "s", startedAt: "b", trials: 1, configs: [old]),
                                          previous: nil)
        #expect(comparisons.map(\.against) == ["baseline"])
        #expect(evalRegressions(comparisons, maxDrop: 0.05).count == 1)
    }

    @Test func pricesUseCachedRateAndPrefixes() throws {
        let prices = EvalPrices(models: ["gpt-x": .init(input: 1, cachedInput: 0.25, output: 4)])
        let usage = ModelUsage(inputTokens: 1_000_000, cachedInputTokens: 400_000, outputTokens: 100_000)
        let cost = try #require(prices.cost(usage, model: "gpt-x-2026-01-01"))
        #expect(abs(cost - (0.6 + 0.1 + 0.4)) < 1e-9)
        #expect(prices.cost(usage, model: "other") == nil)
        #expect(prices.cost(usage, model: "gpt-x-mini") == nil)
    }

    @Test func pricesFileParses() {
        let prices = EvalPrices.load(EvalSettings.evals.appendingPathComponent("prices.json"))
        #expect(!prices.models.isEmpty)
    }

    @Test func storeFindsPreviousRunAndBaseline() throws {
        let root = try makeTempDirectory("blu-evals")
        let store = EvalStore(root: root)
        let result = ConfigResult(config: EvalConfig(subject: "m", prompt: Self.builtin), samples: [Self.sample("s#0", true)])
        for stamp in ["2026-10-29T10:00:00Z", "2026-10-29T11:00:00Z"] {
            try store.write(EvalReport(suite: "s", startedAt: stamp, trials: 1, configs: [result]), markdown: "")
        }
        #expect(store.previousRun("s")?.startedAt == "2026-10-29T11:00:00Z")
        #expect(store.baseline("s") == nil)
        try store.accept(EvalReport(suite: "s", startedAt: "b", trials: 1, configs: [result]), markdown: "# b")
        #expect(store.baseline("s")?.config("m · builtin") != nil)
    }

    @Test func openAIUsageIsRead() {
        let usage = OpenAIResponsesModel.usage(["input_tokens": 1200, "output_tokens": 40,
                                                "input_tokens_details": ["cached_tokens": 1024],
                                                "output_tokens_details": ["reasoning_tokens": 8]])
        #expect(usage == ModelUsage(inputTokens: 1200, cachedInputTokens: 1024, outputTokens: 40, reasoningTokens: 8))
    }
}
