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
                             registry: AgentRegistry([MockAgentAdapter(step: .milliseconds(10))]), parser: RuleCommandParser(),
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
        await model.handleCommand("Синий, сделай меню")

        let task = try #require(model.orchestrator.latestTask(for: ledfit.id))
        #expect(task.instruction == "сделай меню")
        #expect(task.status == .running)
        #expect(model.blobState(ledfit.id) == .working)
        #expect(model.orchestrator.latestTask(for: portfolio.id) == nil)
        #expect(model.blobState(portfolio.id) == .idle)

        #expect(await waitUntil { model.blobState(ledfit.id) == .resultReady })
        #expect(latestStatus(model, ledfit.id) == .completed)

        // Calling the blob does not erase the unseen result.
        await model.handleCommand("Синий, что у тебя?")
        #expect(model.blobState(ledfit.id) == .resultReady)

        await model.handleCommand("LEDFIT, покажи результат")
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

        await model.handleCommand("Нижний, сделай футер")
        #expect(model.orchestrator.latestTask(for: portfolio.id)?.instruction == "сделай футер")

        await model.handleCommand("Синий, сделай меню")
        #expect(model.clarification?.candidates == [ledfit.id, blog.id])
        await model.handleCommand("правый")
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "сделай меню")
        #expect(model.orchestrator.latestTask(for: ledfit.id) == nil)
    }

    // MARK: New blobs (D31)

    @Test func newBlobGetsAFreeColorAndItsName() throws {
        let model = try makeModel()
        var created: [UUID] = []
        model.onBlobCreated = { created.append($0) }
        let first = model.createBlob()
        #expect(first.color == .green) // blue and red are taken
        #expect(first.name == "Зелёный")
        #expect(AppModel.hasTemporaryName(first))
        #expect(first.settings.worktreePerTask)
        #expect(created == [first.id])
        #expect(model.project(first.id) != nil)
        #expect(model.blobState(first.id) == .idle)
    }

    @Test func freshColorPrefersUnusedThenLeastUsed() {
        #expect(AppModel.freshColor(used: []) == .blue)
        #expect(AppModel.freshColor(used: [.blue, .green]) == .red)
        #expect(AppModel.freshColor(used: BlobColor.allCases + [.blue]) == .red)
    }

    @Test func temporaryNamesAreRecognized() {
        #expect(AppModel.hasTemporaryName(Project(name: "Оранжевый", color: .orange)))
        #expect(AppModel.hasTemporaryName(Project(name: "Оранжевый 3", color: .orange)))
        #expect(!AppModel.hasTemporaryName(Project(name: "Оранжевый сайт", color: .orange)))
        #expect(!AppModel.hasTemporaryName(Project(name: "Синий", color: .orange)))
    }

    @Test func newBlobByCommand() async throws {
        let model = try makeModel()
        await model.handleCommand("Создай проект Магазин")
        let shop = try #require(model.projects.first { $0.name == "Магазин" })
        #expect(shop.color == .green)
        #expect(model.orchestrator.latestTask(for: shop.id) == nil)
        // Addressable right away, by its color too.
        await model.handleCommand("Зелёный, что у тебя?")
        #expect(model.conversation.last?.speaker == .project(shop.id))
    }

    @Test func droppedFoldersBecomeMainThenLinked() throws {
        let model = try makeModel()
        let blob = model.createBlob()
        let site = URL(fileURLWithPath: "/tmp/blu/my-site", isDirectory: true)
        let api = URL(fileURLWithPath: "/tmp/blu/api", isDirectory: true)
        model.addFolder(site, to: blob.id)
        #expect(model.project(blob.id)?.rootURL == site)
        #expect(model.project(blob.id)?.name == "my-site") // the temporary name gave way to the folder's
        model.addFolder(api, to: blob.id)
        model.addFolder(api, to: blob.id)
        #expect(model.project(blob.id)?.folders == [site, api])
        #expect(model.project(blob.id)?.name == "my-site")

        // A real name stays.
        model.addFolder(site, to: ledfit.id)
        #expect(model.project(ledfit.id)?.name == "LEDFIT")
    }

    @Test func contextCarriesToNextCommand() async throws {
        let model = try makeModel()
        await model.handleCommand("Красный")
        await model.handleCommand("сделай меню")
        #expect(model.orchestrator.latestTask(for: portfolio.id)?.instruction == "сделай меню")
    }

    @Test func unaddressedCommandDoesNothing() async throws {
        let model = try makeModel()
        await model.handleCommand("сделай меню")
        #expect(model.orchestrator.tasks.isEmpty)
        #expect(model.conversation.last?.speaker == .system)
    }

    @Test func ambiguousCommandAsksAndResolves() async throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        await model.handleCommand("Синий, сделай меню")

        let pending = try #require(model.clarification)
        #expect(Set(pending.candidates) == [ledfit.id, blog.id])
        #expect(pending.intent == .instruct("сделай меню"))
        #expect(model.orchestrator.tasks.isEmpty)

        model.resolveClarification(with: blog.id)
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "сделай меню")
        #expect(model.orchestrator.latestTask(for: ledfit.id) == nil)
        #expect(await waitUntil { latestStatus(model, blog.id) == .completed })
    }

    @Test func ambiguousCommandResolvedByName() async throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        await model.handleCommand("Синий, сделай меню")
        #expect(model.clarification != nil)
        await model.handleCommand("Блог")
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "сделай меню")
        #expect(model.orchestrator.latestTask(for: ledfit.id) == nil)
    }

    @Test func sameColorAnswerKeepsClarificationAndCommand() async throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        await model.handleCommand("Синий, сделай меню")
        await model.handleCommand("синий")
        #expect(model.clarification?.intent == .instruct("сделай меню"))
        #expect(model.orchestrator.tasks.isEmpty)
        model.resolveClarification(with: blog.id)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "сделай меню")
    }

    @Test func resolveClarificationIgnoresNonCandidate() async throws {
        let blog = Project(name: "Блог", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [ledfit, portfolio, blog])
        await model.handleCommand("Синий, сделай меню")
        model.resolveClarification(with: portfolio.id)
        #expect(model.clarification != nil)
        #expect(model.orchestrator.tasks.isEmpty)
    }

    @Test func silenceNeverCancelsRunningTask() async throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice: voice)
        await model.handleCommand("Синий, удали старые файлы")
        let id = try #require(model.orchestrator.latestTask(for: ledfit.id)?.id)
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .needsApproval })

        await model.handleCommand("Синий, замолчи")
        await model.handleCommand("Синий, стоп")
        #expect(voice.stopSpeakingCount == 2)
        #expect(model.orchestrator.tasks[id]?.status == .needsApproval)
        #expect(model.blobState(ledfit.id) == .needsApproval)

        model.orchestrator.respondToApproval(taskId: id, decision: .approve)
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .completed })
        #expect(model.blobState(ledfit.id) == .resultReady)
    }

    @Test func updatesWhileVoiceIsOffAreToldWhenItStarts() async throws {
        let voice = SpyVoiceSession() // off
        let model = try makeModel(voice: voice)
        await model.handleCommand("Синий, сделай меню")
        let id = try #require(model.orchestrator.latestTask(for: ledfit.id)?.id)
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .completed })
        #expect(voice.said.isEmpty)
        #expect(model.unspokenUpdates.count == 1)

        await voice.start()
        model.voiceSessionDidStart()
        let told = try #require(voice.said.last?.text)
        #expect(told.contains(#""event":"missed_while_voice_off""#))
        #expect(told.contains(#""event":"task_completed""#))
        #expect(model.unspokenUpdates.isEmpty)
    }

    @Test func silenceRightAfterStartKeepsTaskRunning() async throws {
        let model = try makeModel()
        await model.handleCommand("Синий, сделай меню")
        await model.handleCommand("Синий, замолчи")
        let task = try #require(model.orchestrator.latestTask(for: ledfit.id))
        #expect(task.status == .running)
        #expect(await waitUntil { model.orchestrator.tasks[task.id]?.status == .completed })
    }

    @Test func explicitCancelStopsTask() async throws {
        let model = try makeModel()
        await model.handleCommand("Синий, удали старые файлы")
        await model.handleCommand("Красный, сделай меню")
        let blueTask = try #require(model.orchestrator.latestTask(for: ledfit.id)?.id)
        let redTask = try #require(model.orchestrator.latestTask(for: portfolio.id)?.id)
        #expect(await waitUntil { model.orchestrator.tasks[blueTask]?.status == .needsApproval })

        await model.handleCommand("Синий, останови задачу")
        #expect(model.orchestrator.tasks[blueTask]?.status == .cancelled)
        #expect(model.blobState(ledfit.id) == .idle || model.blobState(ledfit.id) == .addressed
                || model.blobState(ledfit.id) == .acknowledging)
        #expect(await waitUntil { model.orchestrator.tasks[redTask]?.status == .completed })
        #expect(model.orchestrator.tasks[blueTask]?.status == .cancelled)
    }

    @Test func refineThroughCommand() async throws {
        let model = try makeModel()
        await model.handleCommand("Синий, удали лишнее")
        let id = try #require(model.orchestrator.latestTask(for: ledfit.id)?.id)
        await model.handleCommand("Синий, нет, поменяй боковую панель")
        #expect(model.orchestrator.tasks.count == 1)
        #expect(model.orchestrator.tasks[id]?.revision == 2)
        #expect(model.orchestrator.tasks[id]?.transcript.contains { $0.text == "Уточнение: поменяй боковую панель" } == true)
    }

    @Test func textCommandsWorkWithVoiceUnavailable() async throws {
        let model = try makeModel()
        #expect(model.voice.state == .off)
        #expect(model.voice.unavailableReason != nil)
        await model.handleCommand("ледфит, сделай меню")
        #expect(await waitUntil { latestStatus(model, ledfit.id) == .completed })
    }

    @Test func addressOnlyShowsAttentionAndSettles() async throws {
        let model = try makeModel()
        model.settleDelay = .milliseconds(20)
        await model.handleCommand("Синий")
        #expect(model.blobState(ledfit.id) == .addressed)
        #expect(model.orchestrator.tasks.isEmpty)
        #expect(await waitUntil { model.blobState(ledfit.id) == .idle })
    }
}
