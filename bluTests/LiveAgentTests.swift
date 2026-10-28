import Foundation
import Testing
@testable import blu

/// Smoke tests against the real installed agents. Off by default: they need `codex-acp` / `claude-agent-acp`,
/// a login and network, and they spend quota. Run with
/// `TEST_RUNNER_BLU_LIVE_AGENTS=1 xcodebuild test …` (add `TEST_RUNNER_BLU_LIVE_CLAUDE=1` for Claude).
nonisolated enum LiveAgents {
    static var enabled: Bool { ProcessInfo.processInfo.environment["BLU_LIVE_AGENTS"] == "1" }
    static var claudeEnabled: Bool { ProcessInfo.processInfo.environment["BLU_LIVE_CLAUDE"] == "1" }

    /// `BLU_E2E_DIR` (if set) or a temp dir, with two small projects `e2e-a` and `e2e-b`.
    static func e2eProjects() throws -> (URL, URL) {
        let base = try ProcessInfo.processInfo.environment["BLU_E2E_DIR"].map { URL(fileURLWithPath: $0) }
            ?? makeTempDirectory("blu-e2e")
        let a = base.appendingPathComponent("e2e-a", isDirectory: true)
        let b = base.appendingPathComponent("e2e-b", isDirectory: true)
        for (dir, readme) in [(a, "# Проект Альфа\n\nЭто калькулятор налогов для фрилансеров, написанный на Rust.\n"),
                              (b, "# Проект Бета\n\nЭто телеграм-бот для заказа пиццы, написанный на Python.\n")] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try readme.write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        }
        return (a, b)
    }
}

extension ACPAgentAdapterTests {
    @Test(.enabled(if: LiveAgents.enabled), .timeLimit(.minutes(3)))
    func liveCodexAnswersOK() async throws {
        try await smoke(.codex)
    }

    @Test(.enabled(if: LiveAgents.claudeEnabled), .timeLimit(.minutes(3)))
    func liveClaudeAnswersOK() async throws {
        try await smoke(.claude)
    }

    private func smoke(_ kind: AgentKind) async throws {
        let adapter = ACPAgentAdapter(kind)
        defer { Task { await adapter.shutdown() } }
        let dir = try makeTempDirectory("blu-live-\(kind.rawValue)")
        let events = EventCollector.start(adapter.run(AgentTurnRequest(
            taskId: UUID(), projectId: UUID(), sessionId: nil, workingDirectory: dir,
            instruction: "Ответь одним словом OK. Не создавай и не меняй файлы.")))
        #expect(await events.waitFinished(timeout: .seconds(150)))
        let last = await events.last
        print("live \(kind.rawValue) progress:", await events.progress)
        print("live \(kind.rawValue) result:", String(describing: last))
        guard case .completed(let summary, _) = last else {
            Issue.record("expected completed, got \(String(describing: last))")
            return
        }
        #expect(!summary.isEmpty)
        #expect(summary.uppercased().contains("OK"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty, "no files created")
    }

    /// Stage 2 acceptance: tasks in two projects run independently and both return real results.
    @MainActor
    @Test(.enabled(if: LiveAgents.enabled), .timeLimit(.minutes(4)))
    func liveTwoProjectsInParallel() async throws {
        let (dirA, dirB) = try LiveAgents.e2eProjects()
        let adapter = ACPAgentAdapter(.codex)
        defer { Task { await adapter.shutdown() } }
        let a = Project(name: "Альфа", color: .blue, rootURL: dirA, agentKind: .codex)
        let b = Project(name: "Бета", color: .red, rootURL: dirB, agentKind: .codex)
        let h = try OrchestratorHarness(projects: [a, b], adapters: [adapter])
        let question = "Прочитай README.md в текущей папке и ответь одной фразой по-русски: что это за проект? "
            + "Не создавай и не меняй файлы."
        let ta = try #require(h.orchestrator.submit(projectId: a.id, instruction: question).taskId)
        let tb = try #require(h.orchestrator.submit(projectId: b.id, instruction: question).taskId)
        #expect(h.status(ta) == .running && h.status(tb) == .running)

        let done = await waitUntil(timeout: .seconds(200)) {
            [ta, tb].allSatisfy { h.status($0)?.isTerminal == true || h.status($0) == .needsApproval }
        }
        #expect(done)
        for id in [ta, tb] {
            let task = try #require(h.task(id))
            print("live e2e \(task.projectId == a.id ? "A" : "B"): \(task.status) — \(task.resultSummary ?? task.error ?? "")")
            print("  transcript:", task.transcript.map(\.text))
        }
        #expect(h.status(ta) == .completed)
        #expect(h.status(tb) == .completed)
        let summaryA = h.task(ta)?.resultSummary?.lowercased() ?? ""
        let summaryB = h.task(tb)?.resultSummary?.lowercased() ?? ""
        #expect(summaryA.contains("налог") || summaryA.contains("калькулятор"))
        #expect(summaryB.contains("пицц") || summaryB.contains("бот"))
        #expect(h.task(ta)?.agentSessionId != h.task(tb)?.agentSessionId)
    }
}
