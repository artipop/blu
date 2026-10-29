import Foundation
import Testing
@testable import blu

@Suite("AppModel")
@MainActor
struct AppModelTests {
    let ledfit = Project(name: "LEDFIT", color: .blue, aliases: ["ледфит"], sortIndex: 0)
    let portfolio = Project(name: "Портфолио", color: .red, sortIndex: 1)

    func makeModel(projects: [Project]? = nil, voice: VoiceSession = UnavailableVoiceSession()) throws -> AppModel {
        let store = try DatabaseStore.inMemory()
        for p in projects ?? [ledfit, portfolio] { try store.upsert(p) }
        let model = AppModel(projectStore: store, taskStore: store,
                             registry: AgentRegistry([MockAgentAdapter(step: .milliseconds(10))]),
                             voice: voice, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        model.soundsEnabled = false
        model.load(seedIfEmpty: false)
        return model
    }

    func latestStatus(_ model: AppModel, _ projectId: UUID) -> TaskStatus? {
        model.orchestrator.latestTask(for: projectId)?.status
    }

    @Test func colorCommandStartsTaskAndBlobReachesResult() async throws {
        let model = try makeModel()
        model.settleDelay = .milliseconds(20)
        #expect(model.blobState(ledfit.id) == .idle)
        model.handleCommand("Синий, сделай меню")

        let task = try #require(model.orchestrator.latestTask(for: ledfit.id))
        #expect(task.instruction == "сделай меню")
        #expect(task.status == .running)
        #expect(model.blobState(ledfit.id) == .working)
        #expect(model.orchestrator.latestTask(for: portfolio.id) == nil)
        #expect(model.blobState(portfolio.id) == .idle)

        #expect(await waitUntil { model.blobState(ledfit.id) == .resultReady })
        #expect(latestStatus(model, ledfit.id) == .completed)

        // Calling the blob does not erase the unseen result.
        model.handleCommand("Синий, что у тебя?")
        #expect(model.blobState(ledfit.id) == .resultReady)

        model.handleCommand("LEDFIT, покажи результат")
        #expect(model.expandedProjectId == ledfit.id)
        #expect(model.blobState(ledfit.id) == .idle)
    }

    @Test func blobsAddressedByPositionAndClarifiedByPosition() async throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        // Floating windows win over the main window's canvas.
        model.canvasPositions = { [:] }
        model.floatingPositions = { [ledfit.id: CGPoint(x: 100, y: 100), portfolio.id: CGPoint(x: 500, y: 600),
                                     blog.id: CGPoint(x: 900, y: 100)] }

        model.handleCommand("Нижний, сделай футер")
        #expect(model.orchestrator.latestTask(for: portfolio.id)?.instruction == "сделай футер")

        model.handleCommand("Синий, сделай меню")
        #expect(model.clarification?.candidates == [ledfit.id, blog.id])
        model.handleCommand("правый")
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "сделай меню")
        #expect(model.orchestrator.latestTask(for: ledfit.id) == nil)
    }

    @Test func contextCarriesToNextCommand() async throws {
        let model = try makeModel()
        model.handleCommand("Красный")
        model.handleCommand("сделай меню")
        #expect(model.orchestrator.latestTask(for: portfolio.id)?.instruction == "сделай меню")
    }

    @Test func unaddressedCommandDoesNothing() throws {
        let model = try makeModel()
        model.handleCommand("сделай меню")
        #expect(model.orchestrator.tasks.isEmpty)
        #expect(model.conversation.last?.speaker == .system)
    }

    @Test func ambiguousCommandAsksAndResolves() async throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        model.handleCommand("Синий, сделай меню")

        let pending = try #require(model.clarification)
        #expect(Set(pending.candidates) == [ledfit.id, blog.id])
        #expect(pending.command == "сделай меню")
        #expect(model.orchestrator.tasks.isEmpty)

        model.resolveClarification(with: blog.id)
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "сделай меню")
        #expect(model.orchestrator.latestTask(for: ledfit.id) == nil)
        #expect(await waitUntil { latestStatus(model, blog.id) == .completed })
    }

    @Test func ambiguousCommandResolvedByName() throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        model.handleCommand("Синий, сделай меню")
        #expect(model.clarification != nil)
        model.handleCommand("Блог")
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "сделай меню")
        #expect(model.orchestrator.latestTask(for: ledfit.id) == nil)
    }

    @Test func sameColorAnswerKeepsClarificationAndCommand() throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        model.handleCommand("Синий, сделай меню")
        model.handleCommand("синий")
        #expect(model.clarification?.command == "сделай меню")
        #expect(model.orchestrator.tasks.isEmpty)
        model.resolveClarification(with: blog.id)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "сделай меню")
    }

    @Test func resolveClarificationIgnoresNonCandidate() throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        model.handleCommand("Синий, сделай меню")
        model.resolveClarification(with: portfolio.id)
        #expect(model.clarification != nil)
        #expect(model.orchestrator.tasks.isEmpty)
    }

    @Test func silenceNeverCancelsRunningTask() async throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice: voice)
        model.handleCommand("Синий, удали старые файлы")
        let id = try #require(model.orchestrator.latestTask(for: ledfit.id)?.id)
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .needsApproval })

        model.handleCommand("Синий, замолчи")
        model.handleCommand("Синий, стоп")
        #expect(voice.stopSpeakingCount == 2)
        #expect(model.orchestrator.tasks[id]?.status == .needsApproval)
        #expect(model.blobState(ledfit.id) == .needsApproval)

        model.orchestrator.respondToApproval(taskId: id, decision: .approve)
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .completed })
        #expect(model.blobState(ledfit.id) == .resultReady)
    }

    @Test func silenceRightAfterStartKeepsTaskRunning() async throws {
        let model = try makeModel()
        model.handleCommand("Синий, сделай меню")
        model.handleCommand("Синий, замолчи")
        let task = try #require(model.orchestrator.latestTask(for: ledfit.id))
        #expect(task.status == .running)
        #expect(await waitUntil { model.orchestrator.tasks[task.id]?.status == .completed })
    }

    @Test func explicitCancelStopsTask() async throws {
        let model = try makeModel()
        model.handleCommand("Синий, удали старые файлы")
        model.handleCommand("Красный, сделай меню")
        let blueTask = try #require(model.orchestrator.latestTask(for: ledfit.id)?.id)
        let redTask = try #require(model.orchestrator.latestTask(for: portfolio.id)?.id)
        #expect(await waitUntil { model.orchestrator.tasks[blueTask]?.status == .needsApproval })

        model.handleCommand("Синий, останови задачу")
        #expect(model.orchestrator.tasks[blueTask]?.status == .cancelled)
        #expect(model.blobState(ledfit.id) == .idle || model.blobState(ledfit.id) == .addressed
                || model.blobState(ledfit.id) == .acknowledging)
        #expect(await waitUntil { model.orchestrator.tasks[redTask]?.status == .completed })
        #expect(model.orchestrator.tasks[blueTask]?.status == .cancelled)
    }

    @Test func refineThroughCommand() async throws {
        let model = try makeModel()
        model.handleCommand("Синий, удали лишнее")
        let id = try #require(model.orchestrator.latestTask(for: ledfit.id)?.id)
        model.handleCommand("Синий, нет, поменяй боковую панель")
        #expect(model.orchestrator.tasks.count == 1)
        #expect(model.orchestrator.tasks[id]?.revision == 2)
        #expect(model.orchestrator.tasks[id]?.transcript.contains { $0.text == "Уточнение: поменяй боковую панель" } == true)
    }

    @Test func textCommandsWorkWithVoiceUnavailable() async throws {
        let model = try makeModel()
        #expect(model.voice.state == .off)
        #expect(model.voice.unavailableReason != nil)
        model.handleCommand("ледфит, сделай меню")
        #expect(await waitUntil { latestStatus(model, ledfit.id) == .completed })
    }

    @Test func addressOnlyShowsAttentionAndSettles() async throws {
        let model = try makeModel()
        model.settleDelay = .milliseconds(20)
        model.handleCommand("Синий")
        #expect(model.blobState(ledfit.id) == .addressed)
        #expect(model.orchestrator.tasks.isEmpty)
        #expect(await waitUntil { model.blobState(ledfit.id) == .idle })
    }
}
