import Foundation
import Testing
@testable import blu

@Suite("AppModel")
@MainActor
struct AppModelTests {
    let lantern = Project(name: "Lantern", color: .blue, aliases: ["lamp"], sortIndex: 0)
    let portfolio = Project(name: "Portfolio", color: .red, sortIndex: 1)

    func makeModel(projects: [Project]? = nil, voice: VoiceSession = UnavailableVoiceSession()) throws -> AppModel {
        let store = try DatabaseStore.inMemory()
        for p in projects ?? [lantern, portfolio] { try store.upsert(p) }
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
        #expect(model.blobState(lantern.id) == .idle)
        await model.handleCommand("Blue, make a menu")

        let task = try #require(model.orchestrator.latestTask(for: lantern.id))
        #expect(task.instruction == "make a menu")
        #expect(task.status == .running)
        #expect(model.blobState(lantern.id) == .working)
        #expect(model.orchestrator.latestTask(for: portfolio.id) == nil)
        #expect(model.blobState(portfolio.id) == .idle)

        #expect(await waitUntil { model.blobState(lantern.id) == .resultReady })
        #expect(latestStatus(model, lantern.id) == .completed)

        // Calling the blob does not erase the unseen result.
        await model.handleCommand("Blue, how's it going?")
        #expect(model.blobState(lantern.id) == .resultReady)

        await model.handleCommand("Lantern, show the result")
        #expect(model.expandedProjectId == lantern.id)
        #expect(model.blobState(lantern.id) == .idle)
    }

    @Test func blobsAddressedByPositionAndClarifiedByPosition() async throws {
        let blog = Project(name: "Blog", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [lantern, portfolio, blog])
        // Floating windows win over the main window's canvas.
        model.canvasPositions = { [:] }
        model.floatingPositions = { [lantern.id: CGPoint(x: 100, y: 100), portfolio.id: CGPoint(x: 500, y: 600),
                                     blog.id: CGPoint(x: 900, y: 100)] }

        await model.handleCommand("The bottom one, make a footer")
        #expect(model.orchestrator.latestTask(for: portfolio.id)?.instruction == "make a footer")

        await model.handleCommand("Blue, make a menu")
        #expect(model.clarification?.candidates == [lantern.id, blog.id])
        await model.handleCommand("the right one")
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "make a menu")
        #expect(model.orchestrator.latestTask(for: lantern.id) == nil)
    }

    // MARK: New blobs (D31)

    @Test func newBlobGetsAFreeColorAndItsName() throws {
        let model = try makeModel()
        var created: [UUID] = []
        model.onBlobCreated = { created.append($0) }
        let first = model.createBlob()
        #expect(first.color == .green) // blue and red are taken
        #expect(first.name == "Green")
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
        #expect(AppModel.hasTemporaryName(Project(name: "Orange", color: .orange)))
        #expect(AppModel.hasTemporaryName(Project(name: "Orange 3", color: .orange)))
        #expect(!AppModel.hasTemporaryName(Project(name: "Orange site", color: .orange)))
        #expect(!AppModel.hasTemporaryName(Project(name: "Blue", color: .orange)))
    }

    @Test func newBlobByCommand() async throws {
        let model = try makeModel()
        await model.handleCommand("Create a project called Shop")
        let shop = try #require(model.projects.first { $0.name == "Shop" })
        #expect(shop.color == .green)
        #expect(model.orchestrator.latestTask(for: shop.id) == nil)
        // Addressable right away, by its color too.
        await model.handleCommand("Green, how's it going?")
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
        model.addFolder(site, to: lantern.id)
        #expect(model.project(lantern.id)?.name == "Lantern")
    }

    @Test func contextCarriesToNextCommand() async throws {
        let model = try makeModel()
        await model.handleCommand("Red")
        await model.handleCommand("make a menu")
        #expect(model.orchestrator.latestTask(for: portfolio.id)?.instruction == "make a menu")
    }

    @Test func unaddressedCommandDoesNothing() async throws {
        let model = try makeModel()
        await model.handleCommand("make a menu")
        #expect(model.orchestrator.tasks.isEmpty)
        #expect(model.conversation.last?.speaker == .system)
    }

    @Test func ambiguousCommandAsksAndResolves() async throws {
        let blog = Project(name: "Blog", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [lantern, portfolio, blog])
        await model.handleCommand("Blue, make a menu")

        let pending = try #require(model.clarification)
        #expect(Set(pending.candidates) == [lantern.id, blog.id])
        #expect(pending.intent == .instruct("make a menu"))
        #expect(model.orchestrator.tasks.isEmpty)

        model.resolveClarification(with: blog.id)
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "make a menu")
        #expect(model.orchestrator.latestTask(for: lantern.id) == nil)
        #expect(await waitUntil { latestStatus(model, blog.id) == .completed })
    }

    @Test func ambiguousCommandResolvedByName() async throws {
        let blog = Project(name: "Blog", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [lantern, portfolio, blog])
        await model.handleCommand("Blue, make a menu")
        #expect(model.clarification != nil)
        await model.handleCommand("Blog")
        #expect(model.clarification == nil)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "make a menu")
        #expect(model.orchestrator.latestTask(for: lantern.id) == nil)
    }

    @Test func sameColorAnswerKeepsClarificationAndCommand() async throws {
        let blog = Project(name: "Blog", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [lantern, portfolio, blog])
        await model.handleCommand("Blue, make a menu")
        await model.handleCommand("blue")
        #expect(model.clarification?.intent == .instruct("make a menu"))
        #expect(model.orchestrator.tasks.isEmpty)
        model.resolveClarification(with: blog.id)
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "make a menu")
    }

    @Test func resolveClarificationIgnoresNonCandidate() async throws {
        let blog = Project(name: "Blog", color: .blue, sortIndex: 2)
        let model = try makeModel(projects: [lantern, portfolio, blog])
        await model.handleCommand("Blue, make a menu")
        model.resolveClarification(with: portfolio.id)
        #expect(model.clarification != nil)
        #expect(model.orchestrator.tasks.isEmpty)
    }

    @Test func silenceNeverCancelsRunningTask() async throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice: voice)
        await model.handleCommand("Blue, delete the old files")
        let id = try #require(model.orchestrator.latestTask(for: lantern.id)?.id)
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .needsApproval })

        await model.handleCommand("Blue, be quiet")
        await model.handleCommand("Blue, stop")
        #expect(voice.stopSpeakingCount == 2)
        #expect(model.orchestrator.tasks[id]?.status == .needsApproval)
        #expect(model.blobState(lantern.id) == .needsApproval)

        model.orchestrator.respondToApproval(taskId: id, decision: .approve)
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .completed })
        #expect(model.blobState(lantern.id) == .resultReady)
    }

    @Test func updatesWhileVoiceIsOffAreToldWhenItStarts() async throws {
        let voice = SpyVoiceSession() // off
        let model = try makeModel(voice: voice)
        await model.handleCommand("Blue, make a menu")
        let id = try #require(model.orchestrator.latestTask(for: lantern.id)?.id)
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
        await model.handleCommand("Blue, make a menu")
        await model.handleCommand("Blue, be quiet")
        let task = try #require(model.orchestrator.latestTask(for: lantern.id))
        #expect(task.status == .running)
        #expect(await waitUntil { model.orchestrator.tasks[task.id]?.status == .completed })
    }

    @Test func explicitCancelStopsTask() async throws {
        let model = try makeModel()
        await model.handleCommand("Blue, delete the old files")
        await model.handleCommand("Red, make a menu")
        let blueTask = try #require(model.orchestrator.latestTask(for: lantern.id)?.id)
        let redTask = try #require(model.orchestrator.latestTask(for: portfolio.id)?.id)
        #expect(await waitUntil { model.orchestrator.tasks[blueTask]?.status == .needsApproval })

        await model.handleCommand("Blue, cancel the task")
        #expect(model.orchestrator.tasks[blueTask]?.status == .cancelled)
        #expect(model.blobState(lantern.id) == .idle || model.blobState(lantern.id) == .addressed
                || model.blobState(lantern.id) == .acknowledging)
        #expect(await waitUntil { model.orchestrator.tasks[redTask]?.status == .completed })
        #expect(model.orchestrator.tasks[blueTask]?.status == .cancelled)
    }

    @Test func refineThroughCommand() async throws {
        let model = try makeModel()
        await model.handleCommand("Blue, delete the unused files")
        let id = try #require(model.orchestrator.latestTask(for: lantern.id)?.id)
        await model.handleCommand("Blue, no, I meant the sidebar")
        #expect(model.orchestrator.tasks.count == 1)
        #expect(model.orchestrator.tasks[id]?.revision == 2)
        #expect(model.orchestrator.tasks[id]?.transcript.contains { $0.text == "Refinement: the sidebar" } == true)
    }

    @Test func textCommandsWorkWithVoiceUnavailable() async throws {
        let model = try makeModel()
        #expect(model.voice.state == .off)
        #expect(model.voice.unavailableReason != nil)
        await model.handleCommand("lamp, make a menu")
        #expect(await waitUntil { latestStatus(model, lantern.id) == .completed })
    }

    @Test func addressOnlyShowsAttentionAndSettles() async throws {
        let model = try makeModel()
        model.settleDelay = .milliseconds(20)
        await model.handleCommand("Blue")
        #expect(model.blobState(lantern.id) == .addressed)
        #expect(model.orchestrator.tasks.isEmpty)
        #expect(await waitUntil { model.blobState(lantern.id) == .idle })
    }
}
