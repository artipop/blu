import CryptoKit
import Foundation
import Testing
@testable import blu

/// The eval of the voice scenarios (D41): every scenario runs `BLU_EVAL_RUNS` times through the real parser on each
/// model × prompt version, with the scripted agent, exactly like `VoiceScenarioTests` — the checks are the same
/// app-level ones (addressee, intent, task text, new conversation, parallel start), they just get counted.
///
/// Settings (environment, `TEST_RUNNER_` prefix through xcodebuild; `scripts/test.sh eval` sets them):
/// - `BLU_EVAL=1` — on; it spends OpenAI quota;
/// - `BLU_EVAL_RUNS` — trials per scenario, 5 by default;
/// - `BLU_EVAL_MODELS` — comma-separated models; the first one is the reference;
/// - `BLU_EVAL_PROMPTS` — comma-separated prompt versions: `builtin` or a folder with `commands.md` (laid out like
///   `BLU_PROMPTS_DIR`; relative to the repository). The first one is the reference;
/// - `BLU_EVAL_SCENARIOS` — only these scenarios (comma-separated names);
/// - `BLU_EVAL_MAX_DROP` — the allowed drop of the pass rate against the reference and the baseline, 0.05;
/// - `BLU_EVAL_PARALLEL` — trials running at once, 4;
/// - `BLU_EVAL_ACCEPT=1` — the run becomes the baseline (`evals/scenarios-baseline.json`);
/// - `BLU_EVAL_CHOOSERS` — how the conversation is chosen (D46): `parser`, `afterParse`, `concurrent`
///   (`ConversationChooserMode`), comma-separated; `parser` by default. The decision model is
///   `TestModels.decisions()`, its rules `conversation.md` of the prompt version;
/// - `BLU_EVAL_ASK_MARGIN` — the decision model's margin under which the app asks (the app's default otherwise).
nonisolated enum EvalSettings {
    static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var enabled: Bool { env["BLU_EVAL"] == "1" }
    static var runs: Int { env["BLU_EVAL_RUNS"].flatMap(Int.init).map { max(1, $0) } ?? 5 }
    static var parallel: Int { env["BLU_EVAL_PARALLEL"].flatMap(Int.init).map { max(1, $0) } ?? 4 }
    static var maxDrop: Double { env["BLU_EVAL_MAX_DROP"].flatMap(Double.init) ?? 0.05 }
    static var accept: Bool { env["BLU_EVAL_ACCEPT"] == "1" }
    static var defaultModels: [String] { [TestModels.command()] }
    static var models: [String] { list("BLU_EVAL_MODELS") ?? defaultModels }
    static var prompts: [String] { list("BLU_EVAL_PROMPTS") ?? ["builtin"] }
    static var scenarios: [String]? { list("BLU_EVAL_SCENARIOS") }
    static var choosers: [ConversationChooserMode] {
        get throws {
            try (list("BLU_EVAL_CHOOSERS") ?? ["parser"]).map { name in
                guard let mode = ConversationChooserMode(rawValue: name) else {
                    throw CommandParseError(message: "No conversation chooser \(name): \(ConversationChooserMode.allCases.map(\.rawValue))")
                }
                return mode
            }
        }
    }
    static var askMargin: Double {
        env["BLU_EVAL_ASK_MARGIN"].flatMap(Double.init) ?? ConversationChoiceSettings.defaultAskMargin
    }

    static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static var evals: URL { repository.appendingPathComponent("evals", isDirectory: true) }

    private static func list(_ name: String) -> [String]? {
        let items = (env[name] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return items.isEmpty ? nil : items
    }

    /// The rules of the conversation choice of a prompt version: its `conversation.md`, else the built-in one.
    static func conversationRules(_ variant: PromptVariant) -> String {
        if let directory = variant.directory {
            let folder = directory.hasPrefix("/") ? URL(fileURLWithPath: directory, isDirectory: true)
                : repository.appendingPathComponent(directory, isDirectory: true)
            if let text = try? String(contentsOf: folder.appendingPathComponent(PromptKind.conversation.fileName),
                                      encoding: .utf8) { return text }
        }
        return BuiltInPrompts.text(.conversation)
    }

    /// `builtin` or a folder with `commands.md`: the variant and its rules text.
    static func prompt(_ spec: String) throws -> (PromptVariant, String) {
        if spec == "builtin" {
            let text = BuiltInPrompts.text(.commands)
            return (PromptVariant(label: "builtin", directory: nil, hash: hash(text)), text)
        }
        let folder = spec.hasPrefix("/") ? URL(fileURLWithPath: spec, isDirectory: true)
            : repository.appendingPathComponent(spec, isDirectory: true)
        let file = folder.appendingPathComponent(PromptKind.commands.fileName)
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw CommandParseError(message: "No prompt variant at \(file.path)")
        }
        return (PromptVariant(label: folder.lastPathComponent, directory: spec, hash: hash(text)), text)
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

/// Wraps a model and remembers how long each call took and what it cost.
nonisolated final class MeteredModel: LanguageModel, @unchecked Sendable {
    private struct Call {
        var milliseconds: Double
        var usage: ModelUsage?
        var failed = false
        /// The model of the call, for its price: the command model, or a decision model (D46).
        var model: String? = nil
    }

    private let base: any LanguageModel
    private let model: String
    private let prices: EvalPrices
    private let lock = NSLock()
    private var calls: [Call] = []

    init(_ base: any LanguageModel, model: String, prices: EvalPrices) {
        self.base = base
        self.model = model
        self.prices = prices
    }

    var displayName: String { base.displayName }

    func respond(instructions: String, input: String, schemaName: String, schema: String) async throws -> String {
        try await respondWithUsage(instructions: instructions, input: input, schemaName: schemaName, schema: schema).text
    }

    /// A network failure, a rate limit or a server error is retried (up to `retries` times, with a pause): the eval
    /// measures the model and the prompt, not the network. Every failed call is still counted.
    func respondWithUsage(instructions: String, input: String, schemaName: String, schema: String) async throws -> LanguageModelReply {
        let clock = ContinuousClock()
        var attempt = 0
        while true {
            let start = clock.now
            do {
                let reply = try await base.respondWithUsage(instructions: instructions, input: input, schemaName: schemaName, schema: schema)
                record(Call(milliseconds: Self.ms(clock.now - start), usage: reply.usage))
                return reply
            } catch {
                record(Call(milliseconds: Self.ms(clock.now - start), usage: nil, failed: true))
                guard attempt < retries, Self.isTransient(error) else { throw error }
                attempt += 1
                try? await Task.sleep(for: .seconds(attempt))
            }
        }
    }

    var retries = 2

    static func isTransient(_ error: any Error) -> Bool {
        if error is URLError { return true }
        guard let status = (error as? CommandParseError)?.statusCode else { return false }
        return status == 408 || status == 429 || status >= 500
    }

    private func record(_ call: Call) { lock.withLock { calls.append(call) } }

    /// A decision model whose calls count in the same step (latency, tokens, price, provider errors).
    func decisions(_ base: any DecisionModel, model: String) -> any DecisionModel {
        MeteredDecisionModel(base: base, model: model, meter: self)
    }

    private struct MeteredDecisionModel: DecisionModel, @unchecked Sendable {
        let base: any DecisionModel
        let model: String
        let meter: MeteredModel
        var displayName: String { base.displayName }

        func decide(input: [String], questions: [DecisionQuestion]) async throws -> DecisionReply {
            let clock = ContinuousClock()
            var attempt = 0
            while true {
                let start = clock.now
                do {
                    let reply = try await base.decide(input: input, questions: questions)
                    meter.record(Call(milliseconds: MeteredModel.ms(clock.now - start), usage: reply.usage, model: model))
                    return reply
                } catch {
                    meter.record(Call(milliseconds: MeteredModel.ms(clock.now - start), usage: nil, failed: true, model: model))
                    guard attempt < meter.retries, MeteredModel.isTransient(error) else { throw error }
                    attempt += 1
                    try? await Task.sleep(for: .seconds(attempt))
                }
            }
        }
    }

    /// The calls since the last time, summed: what one step cost.
    func takeMetrics() -> [String: Double] {
        let taken = lock.withLock { () -> [Call] in defer { calls = [] }; return calls }
        guard !taken.isEmpty else { return [:] }
        var metrics = [EvalMetric.providerErrors: Double(taken.filter(\.failed).count)]
        // Latency of answered calls only: a timeout says nothing about the model.
        let answered = taken.filter { !$0.failed }
        if !answered.isEmpty { metrics[EvalMetric.latency] = answered.map(\.milliseconds).reduce(0, +) }
        let usages = taken.compactMap(\.usage)
        guard !usages.isEmpty else { return metrics }
        let usage = usages.reduce(into: ModelUsage()) { sum, u in
            sum.inputTokens += u.inputTokens
            sum.cachedInputTokens += u.cachedInputTokens
            sum.outputTokens += u.outputTokens
            sum.reasoningTokens += u.reasoningTokens
        }
        metrics[EvalMetric.inputTokens] = Double(usage.inputTokens)
        metrics[EvalMetric.cachedInputTokens] = Double(usage.cachedInputTokens)
        metrics[EvalMetric.outputTokens] = Double(usage.outputTokens)
        let costs = taken.compactMap { call in call.usage.map { prices.cost($0, model: call.model ?? model) } }
        if !costs.isEmpty, costs.allSatisfy({ $0 != nil }) { metrics[EvalMetric.cost] = costs.compactMap { $0 }.reduce(0, +) }
        return metrics
    }

    fileprivate static func ms(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }
}

@MainActor
enum EvalRunner {
    /// Runs `count` trials, at most `parallel` at once, and returns their samples in trial order.
    static func trials(_ count: Int, parallel: Int,
                       _ body: @escaping @MainActor @Sendable (Int) async -> [EvalSample]) async -> [EvalSample] {
        let results = await withTaskGroup(of: (Int, [EvalSample]).self, returning: [Int: [EvalSample]].self) { group in
            var results: [Int: [EvalSample]] = [:]
            var running = 0
            for trial in 0..<count {
                if running == parallel, let finished = await group.next() {
                    results[finished.0] = finished.1
                    running -= 1
                }
                group.addTask { (trial, await body(trial)) }
                running += 1
            }
            while let finished = await group.next() { results[finished.0] = finished.1 }
            return results
        }
        return (0..<count).flatMap { results[$0] ?? [] }
    }

    /// One trial of one scenario: its `say` steps as samples.
    static func scenarioTrial(_ scenario: VoiceScenario, model: MeteredModel, rules: String,
                              conversationChoice: (model: any DecisionModel, settings: ConversationChoiceSettings,
                                                   rules: @Sendable () -> String)? = nil) async -> [EvalSample] {
        do {
            let harness = try await ScenarioHarness(languageModel: model, agent: nil, language: scenario.language,
                                                    rules: { rules }, conversationChoice: conversationChoice)
            harness.measureStep = { model.takeMetrics() }
            return await harness.run(scenario).map { outcome in
                EvalSample(caseId: "\(scenario.name)#\(outcome.step)", group: scenario.name, title: outcome.words,
                           known: outcome.known, checks: outcome.checks, metrics: outcome.metrics,
                           output: outcome.instruction)
            }
        } catch {
            // The harness itself failed: every step of the scenario counts as failed.
            return scenario.steps.enumerated().compactMap { index, step in
                guard case .say(let words, let expect) = step else { return nil }
                return EvalSample(caseId: "\(scenario.name)#\(index)", group: scenario.name, title: words,
                                  known: expect.known,
                                  checks: [StepCheck(name: "harness", passed: false, problem: "\(error)")])
            }
        }
    }
}

@Suite("Evals", .serialized)
@MainActor
struct ScenarioEvalTests {
    @Test(.enabled(if: EvalSettings.enabled), .timeLimit(.minutes(60)))
    func scenarios() async throws {
        let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
        let prices = EvalPrices.load(EvalSettings.evals.appendingPathComponent("prices.json"))
        var scenarios = VoiceScenarios.all
        if let only = EvalSettings.scenarios {
            scenarios = scenarios.filter { only.contains($0.name) }
            try #require(!scenarios.isEmpty, "No scenarios named \(only)")
        }
        let prompts = try EvalSettings.prompts.map(EvalSettings.prompt)
        let choosers = try EvalSettings.choosers
        let decisionModel = TestModels.decisions()
        let askMargin = EvalSettings.askMargin
        let runs = EvalSettings.runs
        let started = ISO8601DateFormatter().string(from: Date())

        var results: [ConfigResult] = []
        var rawSamples: [String: [EvalSample]] = [:]
        for model in EvalSettings.models {
            for (variant, rules) in prompts {
              for chooser in choosers {
                let conversationRules = EvalSettings.conversationRules(variant)
                var promptVariant = variant
                var subject = model
                if chooser != .parser {
                    // The decision model and its rules are part of what is measured.
                    subject += " + \(decisionModel) \(chooser.rawValue)"
                    promptVariant.hash = EvalSettings.hash(rules + conversationRules)
                }
                let config = EvalConfig(subject: subject, prompt: promptVariant)
                let settings = ConversationChoiceSettings(mode: chooser, askMargin: askMargin)
                let samples = await EvalRunner.trials(runs, parallel: EvalSettings.parallel) { _ in
                    let metered = MeteredModel(OpenAIResponsesModel(model: model, secrets: InMemorySecretStore(key)),
                                               model: model, prices: prices)
                    let choice: (model: any DecisionModel, settings: ConversationChoiceSettings,
                                 rules: @Sendable () -> String)? = chooser == .parser ? nil
                        : (metered.decisions(OpenAIDecisionsModel(model: decisionModel, secrets: InMemorySecretStore(key)),
                                             model: decisionModel), settings, { conversationRules })
                    var samples: [EvalSample] = []
                    for scenario in scenarios {
                        samples += await EvalRunner.scenarioTrial(scenario, model: metered, rules: rules,
                                                                  conversationChoice: choice)
                    }
                    return samples
                }
                rawSamples[config.id] = samples
                results.append(ConfigResult(config: config, samples: samples))
              }
            }
        }

        let suite = "scenarios"
        let store = EvalStore(root: EvalSettings.evals)
        let report = EvalReport(suite: suite, startedAt: started, trials: runs, configs: results)
        let comparisons = evalComparisons(report, baseline: store.baseline(suite), previous: store.previousRun(suite))
        var markdown = EvalMarkdown.render(report, comparisons: comparisons, maxDrop: EvalSettings.maxDrop)
        markdown += ConversationChoiceReport.render(results.map(\.config), samples: rawSamples, askMargin: askMargin)
        let file = try store.write(report, markdown: markdown)
        try ConversationChoiceReport.writeSamples(rawSamples, next: file)
        if EvalSettings.accept { try store.accept(report, markdown: markdown) }
        print("Eval report: \(file.path)\n\(markdown)")

        for regression in evalRegressions(comparisons, maxDrop: EvalSettings.maxDrop) {
            Issue.record(Comment(rawValue: "Regression: \(regression.config.id) vs \(regression.against) "
                                 + "\(regression.baseConfig.id): \(EvalMarkdown.percent(regression.before)) → "
                                 + "\(EvalMarkdown.percent(regression.after)), allowed drop "
                                 + "\(EvalMarkdown.percent(EvalSettings.maxDrop))"))
        }
    }
}
