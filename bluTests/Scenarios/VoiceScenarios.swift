import Foundation
import Testing
@testable import blu

/// Scenarios from real GPT-Live sessions (transcripts from the app log, cleaned of recognition noise but with the
/// same meaning and addressee), with the projects renamed to made-up ones (`Pebble`, `Lantern`) and the tracker to
/// Jira. Each Russian scenario has an English twin with the same projects, steps and expectations (`-en`).
/// Expectations are what should happen, including "the agent gets a clear task". A step marked `known` went wrong in
/// that session and is not fixed yet; when it gets fixed, replay reports it so the mark can go.
nonisolated enum VoiceScenarios {
    static let all: [VoiceScenario] = [myIssues, myIssuesEn, viteAndSprintInParallel, viteAndSprintInParallelEn,
                                       laterAboutTheSprint, laterAboutTheSprintEn, parallelSmoke, parallelSmokeEn,
                                       englishBasics]

    /// 29.10, 14:24–14:30: the user's issues in the tracker through MCP; the agent asks back, the user answers.
    static let myIssues = VoiceScenario(
        name: "my-issues",
        source: "session 29.10 14:24, pid 20335 (phrases cleaned up, names replaced)",
        steps: [
            .say("Пебл, посмотри, какие задачи есть на мне",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["меня|мне"], instructionLacks: ["pebble", "пебл"])),
            // The agent's words as in the session: it asks without a question mark.
            .agentAnswers(step: 0, summary: "Нашёл в Jira 37 открытых задач на тебе. Если нужен конкретный спринт "
                          + "или эпик — скажи название, посмотрю"),
            // An answer to what the agent asked: instruct in the same conversation.
            .say("Те, что в спринте 42",
                 Expect(project: "Pebble", intent: .instruct, conversation: .sameAs(step: 0), instructionHas: ["42"])),
        ])

    static let myIssuesEn = VoiceScenario(
        name: "my-issues-en",
        source: "English twin of my-issues (synthetic)",
        steps: [
            .say("Pebble, check which issues are assigned to me",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["to me|my |mine"], instructionLacks: ["pebble"])),
            .agentAnswers(step: 0, summary: "Found 37 open Jira issues assigned to you. If you need a specific "
                          + "sprint or epic, tell me its name and I'll look"),
            .say("The ones in sprint 42",
                 Expect(project: "Pebble", intent: .instruct, conversation: .sameAs(step: 0), instructionHas: ["42"])),
        ],
        language: "en")

    /// 29.10, 14:37–14:42: a new conversation for Vite, then the sprint while Vite is still running — the user
    /// expected the two to go in parallel.
    static let viteAndSprintInParallel = VoiceScenario(
        name: "vite-and-sprint-in-parallel",
        source: "session 29.10 14:37, pid 25813 (phrases cleaned up, names replaced)",
        steps: [
            .say("Пебл, создай новую задачу в новой сессии и обнови версии вайт",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["vite"], instructionLacks: ["сесси", "новую задачу"])),
            .say("Как там наши задачи двигаются?", Expect(project: "Pebble", intent: .status)),
            .say("А пока посмотри, какие задачи есть в спринте 42",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["42"], instructionLacks: ["а пока"])),
            .say("Это идёт в соседней сессии, параллельно?", Expect(project: "Pebble", intent: .status)),
        ])

    static let viteAndSprintInParallelEn = VoiceScenario(
        name: "vite-and-sprint-in-parallel-en",
        source: "English twin of vite-and-sprint-in-parallel (synthetic)",
        steps: [
            .say("Pebble, create a new task in a new session and update the Vite versions",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["vite"], instructionLacks: ["session", "new task"])),
            .say("How are our tasks coming along?", Expect(project: "Pebble", intent: .status)),
            .say("Meanwhile, check which issues are in sprint 42",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["42"], instructionLacks: ["meanwhile"])),
            .say("Is that running in a separate session, in parallel?", Expect(project: "Pebble", intent: .status)),
        ],
        language: "en")

    /// 29.10, 18:45: back to the sprint after both conversations ended; must continue the sprint one.
    static let laterAboutTheSprint = VoiceScenario(
        name: "later-about-the-sprint",
        source: "session 29.10 18:45, pid 37856 (phrases cleaned up, names replaced)",
        steps: [
            .say("Пебл, обнови версии вайт", Expect(project: "Pebble", conversation: .new, runs: .now)),
            .say("Пебл, отдельно: покажи задачи в спринте 42",
                 Expect(project: "Pebble", conversation: .new, runs: .now, instructionLacks: ["отдельно"])),
            .agentAnswers(step: 0, summary: "Обновил vite 8.0.5 → 8.3.5 и @vitejs/plugin-vue, сборка проходит."),
            .agentAnswers(step: 1, summary: "В спринте 42 — 26 задач: 9 в To Do, 12 в In Progress, 5 в Review. "
                          + "Показать какие-то подробнее?"),
            .say("Голубой, покажи задачи спринта 42 по исполнителям",
                 Expect(project: "Pebble", intent: .instruct, conversation: .sameAs(step: 1))),
        ])

    static let laterAboutTheSprintEn = VoiceScenario(
        name: "later-about-the-sprint-en",
        source: "English twin of later-about-the-sprint (synthetic)",
        steps: [
            .say("Pebble, update the Vite versions", Expect(project: "Pebble", conversation: .new, runs: .now)),
            .say("Pebble, separately: show the issues in sprint 42",
                 Expect(project: "Pebble", conversation: .new, runs: .now, instructionLacks: ["separately"])),
            .agentAnswers(step: 0, summary: "Updated vite 8.0.5 → 8.3.5 and @vitejs/plugin-vue, the build passes."),
            .agentAnswers(step: 1, summary: "Sprint 42 has 26 issues: 9 To Do, 12 In Progress, 5 In Review. "
                          + "Want details on any of them?"),
            .say("Cyan, show the sprint 42 issues by assignee",
                 Expect(project: "Pebble", intent: .instruct, conversation: .sameAs(step: 1))),
        ],
        language: "en")

    /// Two independent jobs, one after the other: both must run at once in their own worktrees. With
    /// `BLU_LIVE_CLAUDE=1` this one runs with the real Claude (two tiny files in a throwaway repository).
    static let parallelSmoke = VoiceScenario(
        name: "parallel-smoke",
        source: "synthetic, for the live Claude",
        steps: [
            .say("пебл, создай файл alpha.txt со словом альфа",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now, instructionHas: ["alpha.txt"])),
            .say("пебл, параллельно и отдельно от этого: создай файл beta.txt со словом бета",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now, instructionHas: ["beta.txt"])),
        ],
        realAgent: true)

    static let parallelSmokeEn = VoiceScenario(
        name: "parallel-smoke-en",
        source: "English twin of parallel-smoke (synthetic)",
        steps: [
            .say("pebble, create a file alpha.txt with the word alpha",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now, instructionHas: ["alpha.txt"])),
            .say("pebble, in parallel and separately from that: create a file beta.txt with the word beta",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now, instructionHas: ["beta.txt"])),
        ],
        language: "en")

    /// The projects addressed in English by color and name (D39): synthetic, to check the rules and the context
    /// outside Russian. Replace with real phrases once there are English sessions.
    static let englishBasics = VoiceScenario(
        name: "english-basics",
        source: "synthetic: English phrases",
        steps: [
            .say("Cyan, update the Vite version",
                 Expect(project: "Pebble", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["vite"], instructionLacks: ["cyan"])),
            .say("How is it going?", Expect(project: "Pebble", intent: .status)),
            .say("Lantern, separately: add a section about running the tests to the README",
                 Expect(project: "Lantern", intent: .instruct, conversation: .new, runs: .now,
                        instructionHas: ["readme"], instructionLacks: ["lantern", "separately"])),
            .say("Blue, cancel that", Expect(project: "Lantern", intent: .cancelTask)),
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
            languageModel = CassetteModel(live: OpenAIResponsesModel(model: TestModels.command(),
                                                                    secrets: InMemorySecretStore(key)))
        } else {
            let cassette = try #require(Cassette.load(scenario.name),
                                        "No cassette \(scenario.name).json: record it with scripts/test.sh record")
            languageModel = CassetteModel(replaying: cassette)
        }
        let harness = try await ScenarioHarness(languageModel: languageModel, agent: nil, language: scenario.language)
        await harness.runAsTest(scenario, live: live)

        if ScenarioProfile.record {
            let stamp = ISO8601DateFormatter().string(from: Date())
            try Cassette(scenario: scenario.name, model: TestModels.command(), recordedAt: stamp,
                         entries: languageModel.recorded).save()
        }
    }

    /// `BLU_LIVE_CLAUDE=1`: the `realAgent` scenarios with Claude over ACP, then both jobs must finish.
    @Test(.enabled(if: ScenarioProfile.liveClaude), .timeLimit(.minutes(5)),
          arguments: VoiceScenarios.all.filter(\.realAgent))
    func scenarioWithClaude(_ scenario: VoiceScenario) async throws {
        let languageModel: CassetteModel
        if ScenarioProfile.liveParser, let key = LiveVoice.apiKey() {
            languageModel = CassetteModel(live: OpenAIResponsesModel(model: TestModels.command(),
                                                                    secrets: InMemorySecretStore(key)))
        } else {
            languageModel = CassetteModel(replaying: try #require(Cassette.load(scenario.name)))
        }
        let claude = ACPAgentAdapter(.claude)
        defer { Task { await claude.shutdown() } }
        let harness = try await ScenarioHarness(languageModel: languageModel, agent: claude, language: scenario.language)
        await harness.runAsTest(scenario, live: true)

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
