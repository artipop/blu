import Foundation
import Testing
@testable import blu

/// Scenarios from real GPT-Live sessions (transcripts from the app log, cleaned of recognition noise but with the
/// same meaning and addressee). Expectations are what should happen, including "the agent gets a clear task". A step marked
/// `known` went wrong in that session and is not fixed yet; when it gets fixed, replay reports it so the mark can go.
nonisolated enum VoiceScenarios {
    static let all: [VoiceScenario] = [kaitenTasks, viteAndBoardInParallel, laterAboutSprints, parallelSmoke, englishBasics]

    /// 29.10, 14:24–14:30: tasks in Kaiten through the new MCP, the agent asks back, the user answers.
    static let kaitenTasks = VoiceScenario(
        name: "kaiten-tasks",
        source: "session 29.10 14:24, pid 20335 (phrases cleaned up)",
        steps: [
            .say("Логарифм, посмотри, какие задачи есть на мне",
                 Expect(project: "логарифм", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["меня"], instructionLacks: ["логарифм"],
                        known: "“на мне” is lost when the wording is cleaned up")),
            .agentAnswers(step: 0, summary: "Нашёл 199 активных карточек на тебе в Kaiten. Если нужна конкретная "
                          + "доска или эпик — скажи название, посмотрю"),
            .say("Те, что на доске спринты 2026",
                 Expect(project: "логарифм", intent: .instruct, conversation: .sameAs(step: 0), instructionHas: ["2026"])),
        ])

    /// 29.10, 14:37–14:42: a new conversation for Vite, then the Kaiten board while Vite is still running —
    /// the user expected the two to go in parallel.
    static let viteAndBoardInParallel = VoiceScenario(
        name: "vite-and-board-in-parallel",
        source: "session 29.10 14:37, pid 25813 (phrases cleaned up)",
        steps: [
            .say("Логарифм, создай новую задачу в новой сессии и обнови версии вайт",
                 Expect(project: "логарифм", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["vite"], instructionLacks: ["сесси", "новую задачу"],
                        known: "“вайт” is not recognized as Vite: the parsing model doesn't know the project's stack")),
            .say("Как там наши задачи двигаются?", Expect(project: "логарифм", intent: .status)),
            .say("А пока посмотри, какие карточки есть на доске 2026",
                 Expect(project: "логарифм", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["2026"], instructionLacks: ["а пока"],
                        known: "“а пока …” without “отдельно” continues the current conversation and gets queued")),
            .say("Это идёт в соседней сессии, параллельно?", Expect(project: "логарифм", intent: .status)),
        ])

    /// 29.10, 18:45: back to the Kaiten sprints after both conversations ended; must continue the Kaiten one.
    static let laterAboutSprints = VoiceScenario(
        name: "later-about-sprints",
        source: "session 29.10 18:45, pid 37856 (phrases cleaned up)",
        steps: [
            .say("Логарифм, обнови версии вайт", Expect(project: "логарифм", conversation: .new, runs: .now)),
            .say("Логарифм, отдельно: покажи карточки на доске спринты 2026",
                 Expect(project: "логарифм", conversation: .new, runs: .now, instructionLacks: ["отдельно"])),
            .agentAnswers(step: 0, summary: "Обновил vite 8.0.5 → 8.3.5 и @vitejs/plugin-vue, сборка проходит."),
            .agentAnswers(step: 1, summary: "На доске «Спринты 2026» 126 карточек: Backlog, «Отложить до октября», "
                          + "«Баги. Актуально на 14.10.26». Показать какой-то спринт подробнее?"),
            .say("Голубой, покажи карточки по спринтам 2026 года",
                 Expect(project: "логарифм", intent: .instruct, conversation: .sameAs(step: 1))),
        ])

    /// Two independent jobs, one after the other: both must run at once in their own worktrees. With
    /// `BLU_LIVE_CLAUDE=1` this one runs with the real Claude (two tiny files in a throwaway repository).
    static let parallelSmoke = VoiceScenario(
        name: "parallel-smoke",
        source: "synthetic, for the live Claude",
        steps: [
            .say("логарифм, создай файл alpha.txt со словом альфа",
                 Expect(project: "логарифм", intent: .instruct, conversation: .new, runs: .now, instructionHas: ["alpha.txt"])),
            .say("логарифм, параллельно и отдельно от этого: создай файл beta.txt со словом бета",
                 Expect(project: "логарифм", intent: .instruct, conversation: .new, runs: .now, instructionHas: ["beta.txt"])),
        ],
        realAgent: true)

    /// The same projects addressed in English by color and name, with English as the voice language (D39). No
    /// English sessions in the log yet: synthetic, to check the rules and the context outside Russian. Replace with
    /// real phrases once there are some.
    static let englishBasics = VoiceScenario(
        name: "english-basics",
        source: "synthetic: English phrases",
        steps: [
            .say("Cyan, update the Vite version",
                 Expect(project: "логарифм", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["vite"], instructionLacks: ["cyan"])),
            .say("How is it going?", Expect(project: "логарифм", intent: .status)),
            .say("Leadheat, separately: add a section about running the tests to the README",
                 Expect(project: "leadheat", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["readme"], instructionLacks: ["leadheat", "separately"])),
            .say("Blue, cancel that", Expect(project: "leadheat", intent: .cancelTask)),
        ],
        language: "en")
}

@Suite("Voice scenarios", .serialized)
@MainActor
struct VoiceScenarioTests {
    /// Default profile: replay. `BLU_LIVE_PARSER=1`: the real model; `BLU_RECORD=1`: and rewrite the cassette.
    @Test(arguments: VoiceScenarios.all)
    func scenario(_ scenario: VoiceScenario) async throws {
        let live = ScenarioProfile.liveParser
        let languageModel: CassetteModel
        if live {
            let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
            languageModel = CassetteModel(live: OpenAIResponsesModel(model: OpenAIResponsesModel.defaultModel,
                                                                    secrets: InMemorySecretStore(key)))
        } else {
            let cassette = try #require(Cassette.load(scenario.name),
                                        "No cassette \(scenario.name).json: record it with scripts/test.sh record")
            languageModel = CassetteModel(replaying: cassette)
        }
        let harness = try await ScenarioHarness(languageModel: languageModel, agent: nil, language: scenario.language)
        await harness.run(scenario, live: live)

        if ScenarioProfile.record {
            let stamp = ISO8601DateFormatter().string(from: Date())
            try Cassette(scenario: scenario.name, model: OpenAIResponsesModel.defaultModel, recordedAt: stamp,
                         entries: languageModel.recorded).save()
        }
    }

    /// `BLU_LIVE_CLAUDE=1`: the `realAgent` scenarios with Claude over ACP, then both jobs must finish.
    @Test(.enabled(if: ScenarioProfile.liveClaude), .timeLimit(.minutes(5)),
          arguments: VoiceScenarios.all.filter(\.realAgent))
    func scenarioWithClaude(_ scenario: VoiceScenario) async throws {
        let languageModel: CassetteModel
        if ScenarioProfile.liveParser, let key = LiveVoice.apiKey() {
            languageModel = CassetteModel(live: OpenAIResponsesModel(model: OpenAIResponsesModel.defaultModel,
                                                                    secrets: InMemorySecretStore(key)))
        } else {
            languageModel = CassetteModel(replaying: try #require(Cassette.load(scenario.name)))
        }
        let claude = ACPAgentAdapter(.claude)
        defer { Task { await claude.shutdown() } }
        let harness = try await ScenarioHarness(languageModel: languageModel, agent: claude, language: scenario.language)
        await harness.run(scenario, live: true)

        let orchestrator = harness.model.orchestrator
        let finished = await waitUntil(timeout: .seconds(240)) {
            !orchestrator.tasks.isEmpty && orchestrator.tasks.values.allSatisfy { $0.status.isTerminal }
        }
        #expect(finished, "the tasks didn't finish in 4 minutes")
        for task in orchestrator.tasks.values {
            #expect(task.status == .completed, "«\(task.instruction)»: \(task.status) \(task.error ?? "")")
        }
        let folders = Set(orchestrator.tasks.values.compactMap { $0.workspace?.workingPath })
        #expect(folders.count == orchestrator.tasks.count, "parallel conversations must have their own worktrees")
    }
}
