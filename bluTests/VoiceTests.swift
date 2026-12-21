import Foundation
import Testing
@testable import blu

// MARK: Fakes

/// Scripted voice socket: records what the app sends, delivers what the test pushes.
nonisolated final class FakeLiveTransport: LiveTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [String] = []
    private let stream: AsyncThrowingStream<String, Error>
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    nonisolated(unsafe) private var iterator: AsyncThrowingStream<String, Error>.AsyncIterator

    init() {
        (stream, continuation) = AsyncThrowingStream.makeStream()
        iterator = stream.makeAsyncIterator()
    }

    var sent: [String] { lock.withLock { _sent } }
    /// Sent events of one type, decoded.
    func sent(_ type: String) -> [[String: Any]] {
        sent.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { ($0["type"] ?? $0["event_type"]) as? String == type }
    }

    func connect() async throws {}
    func send(_ text: String) async throws { lock.withLock { _sent.append(text) } }
    func receive() async throws -> String {
        guard let next = try await iterator.next() else { throw URLError(.networkConnectionLost) }
        return next
    }
    func close() { continuation.finish() }

    func push(_ event: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: event)
        continuation.yield(String(decoding: data, as: UTF8.self))
    }
    func drop(_ error: any Error = URLError(.networkConnectionLost)) { continuation.finish(throwing: error) }
}

@MainActor
final class FakeVoiceAudio: VoiceAudio {
    var onInput: (@Sendable (Data) -> Void)?
    var onPlaybackIdle: (() -> Void)?
    private(set) var isPlaying = false
    private(set) var started = false
    private(set) var inputSampleRate: Double?
    private(set) var played: [Data] = []
    private(set) var flushCount = 0

    func start(inputSampleRate: Double) throws {
        started = true
        self.inputSampleRate = inputSampleRate
    }
    func stop() { started = false; isPlaying = false }
    func play(_ pcm: Data) { played.append(pcm); isPlaying = true }
    func flush() { flushCount += 1; isPlaying = false }
    func finishPlayback() { isPlaying = false; onPlaybackIdle?() }
    func capture(_ data: Data) { onInput?(data) }
}

@MainActor
final class RecordingVoiceDelegate: VoiceSessionDelegate {
    private(set) var delegations: [(id: String, transcript: String)] = []
    func voiceSession(didDelegate delegationId: String, transcript: String) {
        delegations.append((delegationId, transcript))
    }
    func voiceSessionInstructions() -> String { "test instructions" }
}

// MARK: Protocol

@Suite("GPT-Live protocol")
struct LiveProtocolTests {
    @Test func decodesRealEvents() {
        // Shapes recorded from a live GPT-Live session.
        #expect(LiveProtocol.decode(#"{"event_id":"e","type":"session.started","client_event_id":"start1","session":{"id":"live_u0_x","model":"gpt-live-1"}}"#)
                == .started(sessionId: "live_u0_x"))
        #expect(LiveProtocol.decode(#"{"type":"session.input_transcript.delta","start_ms":2400,"end_ms":2600,"delta":" Blue","event_id":"e"}"#)
                == .inputTranscript(LiveTranscriptFragment(text: " Blue", startMs: 2400, endMs: 2600)))
        #expect(LiveProtocol.decode(#"{"type":"session.delegation.created","offset_ms":3400,"delegation":{"id":"item_1","type":"delegation","target":"client"},"event_id":"e"}"#)
                == .delegationCreated(id: "item_1", offsetMs: 3400))
        #expect(LiveProtocol.decode(#"{"type":"session.commentary.appended","start_ms":4400,"end_ms":4600,"event_id":"e","client_event_id":"c1"}"#)
                == .appended(clientEventId: "c1"))
        #expect(LiveProtocol.decode(#"{"type":"session.output_audio.delta","delta":"AQID"}"#) == .outputAudio(Data([1, 2, 3])))
        #expect(LiveProtocol.decode(#"{"type":"session.closed","reason":"close_requested","usage":{"seconds":11.0}}"#)
                == .closed(reason: "close_requested"))
        #expect(LiveProtocol.decode(#"{"type":"error","error":{"code":"invalid_api_key","message":"Bad key"}}"#)
                == .error(LiveError(code: "invalid_api_key", message: "Bad key", clientEventId: nil)))
        #expect(LiveProtocol.decode(#"{"type":"response.event"}"#) == .other(type: "response.event"))
        #expect(LiveProtocol.decode("not json") == nil)
    }

    @Test func sessionStartUsesClientDelegationAndPCM24k() throws {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(LiveProtocol.sessionStart(instructions: "hi", model: "picked").utf8)) as? [String: Any])
        #expect(json["type"] as? String == "session.start")
        let session = try #require(json["session"] as? [String: Any])
        #expect(session["model"] as? String == "picked")
        #expect(session["instructions"] as? String == "hi")
        #expect((session["delegation"] as? [String: Any])?["type"] as? String == "client")
        let format = (session["audio"] as? [String: Any])?["format"] as? [String: Any]
        #expect(format?["type"] as? String == "audio/pcm")
        #expect(format?["rate"] as? Int == 24000)
    }

    @Test func appendCarriesDelegationIdOrNull() throws {
        let withId = try #require(try JSONSerialization.jsonObject(with: Data(LiveProtocol.append(.commentary, content: "ok", delegationId: "item_1", eventId: "e1").utf8)) as? [String: Any])
        #expect(withId["type"] as? String == "session.commentary.append")
        #expect(withId["delegation_id"] as? String == "item_1")
        #expect(withId["event_id"] as? String == "e1")
        let general = try #require(try JSONSerialization.jsonObject(with: Data(LiveProtocol.append(.thinking, content: "x", delegationId: nil, eventId: "e2").utf8)) as? [String: Any])
        #expect(general["type"] as? String == "session.thinking.append")
        #expect(general["delegation_id"] is NSNull)
    }

    @Test func longContentIsClipped() {
        let text = String(repeating: "a", count: 5000)
        #expect(LiveProtocol.clip(text).count == LiveProtocol.maxAppendCharacters)
    }

    @Test func assemblerTakesOnlyWordsBeforeDelegation() {
        var assembler = LiveTranscriptAssembler()
        assembler.add(.init(text: ", make a", startMs: 2600, endMs: 2800))
        assembler.add(.init(text: " Blue", startMs: 2400, endMs: 2600))
        assembler.add(.init(text: " menu", startMs: 3000, endMs: 3200))
        assembler.add(.init(text: " Red", startMs: 5000, endMs: 5200))
        #expect(assembler.take(before: 3400) == "Blue, make a menu")
        #expect(assembler.take(before: 3400) == "")
        #expect(assembler.take(before: 6000) == "Red")
    }

    @Test func speakableDropsCodeAndClips() {
        let summary = """
        ## Done
        Fixed the menu in `Header.swift`.
        ```swift
        let secret = "code"
        ```
        - Added a “Contacts” item
        """
        let spoken = VoicePrompt.speakable(summary)
        #expect(!spoken.contains("secret"))
        #expect(!spoken.contains("`"))
        #expect(spoken.contains("Fixed the menu"))
        #expect(spoken.contains("Contacts"))
        #expect(VoicePrompt.speakable(String(repeating: "word ", count: 200)).count <= 300)
    }

    @Test func longAnswersKeepBothEnds() {
        let answer = "Start: updated the dependencies. " + String(repeating: "details ", count: 100) + "Which one should I take, the first or the second"
        let spoken = VoicePrompt.speakableEnds(answer, limit: 200)
        #expect(spoken.count <= 200)
        #expect(spoken.hasPrefix("Start"))
        #expect(spoken.hasSuffix("the first or the second"))
        #expect(VoicePrompt.speakableEnds("Short.", limit: 200) == "Short.")
    }

    /// Whether the agent asks something is the model's call: the parser gets the answer with or without a "?".
    @Test func theParserGetsTheAgentsAnswerWithoutLookingForAQuestionMark() {
        let done = AgentTask(projectId: UUID(), instruction: "x", status: .completed,
                             resultSummary: "Found 37 issues. If you want a specific sprint, tell me which one")
        #expect(AppModel.agentAnswer(done) == "Found 37 issues. If you want a specific sprint, tell me which one")
        let running = AgentTask(projectId: UUID(), instruction: "x", status: .running, resultSummary: "…")
        #expect(AppModel.agentAnswer(running) == nil)
    }

    @Test func instructionsListProjectsWithoutCode() async {
        let blue = Project(name: "Lantern", color: .blue, aliases: ["lamp"], sortIndex: 0)
        var task = AgentTask(projectId: blue.id, instruction: "make a menu")
        task.status = .running
        task.resultSummary = "```swift\nlet x = 1\n```"
        let text = VoicePrompt.instructions(projects: [blue], tasks: [blue.id: task], userLanguage: "en")
        #expect(text.contains("Lantern"))
        #expect(text.contains(#""user_language" : "en""#))
        #expect(text.contains(#""color" : "blue""#))
        #expect(text.contains("lamp"))
        #expect(text.contains("make a menu"))
        #expect(!text.contains("let x"))
        #expect(text.contains("Delegate"))
    }
}

// MARK: Session

@Suite("Live voice session")
@MainActor
struct LiveVoiceSessionTests {
    final class Rig {
        var transports: [FakeLiveTransport] = []
        let audio = FakeVoiceAudio()
        let delegate = RecordingVoiceDelegate()
        let session: LiveVoiceSession

        init(key: String? = "sk-test", gemini: String? = nil, microphone: Bool = true) {
            let box = TransportBox()
            session = LiveVoiceSession(secrets: [.openai: InMemorySecretStore(key), .gemini: InMemorySecretStore(gemini)],
                                       audio: audio, defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                       makeTransport: { _, _ in box.make() },
                                       requestMicrophone: { microphone })
            session.transcriptGrace = .zero
            session.reconnectDelays = [.milliseconds(10), .milliseconds(10)]
            session.delegate = delegate
            box.onMake = { [weak self] t in self?.transports.append(t) }
        }

        var transport: FakeLiveTransport { transports.last! }

        func startReady() async -> Bool {
            await session.start()
            guard !transports.isEmpty else { return false }
            transport.push(["type": "session.started", "session": ["id": "live_1"]])
            return await waitUntil { self.session.state == .listening }
        }
    }

    final class TransportBox: @unchecked Sendable {
        var onMake: ((FakeLiveTransport) -> Void)?
        func make() -> FakeLiveTransport {
            let transport = FakeLiveTransport()
            MainActor.assumeIsolated { onMake?(transport) }
            return transport
        }
    }

    @Test func withoutKeyItFailsHonestly() async {
        let rig = Rig(key: nil)
        #expect(rig.session.unavailableReason == VoiceProvider.openai.noKeyReason)
        await rig.session.start()
        #expect(rig.session.state == .error)
        #expect(rig.transports.isEmpty)
        #expect(!rig.audio.started)
    }

    @Test func withoutMicrophoneItFails() async {
        let rig = Rig(microphone: false)
        await rig.session.start()
        #expect(rig.session.state == .error)
        #expect(rig.session.unavailableReason?.contains("microphone") == true)
        #expect(rig.transports.isEmpty)
    }

    @Test func startsSessionAndStreamsMicrophone() async throws {
        let rig = Rig()
        #expect(await rig.startReady())
        let start = try #require(rig.transport.sent("session.start").first)
        #expect((start["session"] as? [String: Any])?["instructions"] as? String == "test instructions")
        #expect(rig.audio.started)

        rig.audio.capture(Data([1, 0, 2, 0]))
        #expect(await waitUntil { rig.transport.sent("session.input_audio.append").count == 1 })
        #expect(rig.transport.sent("session.input_audio.append").first?["audio"] as? String == Data([1, 0, 2, 0]).base64EncodedString())
    }

    @Test func pushToTalkSendsSilenceUntilKeyHeld() async {
        let rig = Rig()
        rig.session.micMode = .pushToTalk
        #expect(await rig.startReady())
        rig.audio.capture(Data([7, 7]))
        #expect(await waitUntil { rig.transport.sent("session.input_audio.append").count == 1 })
        #expect(rig.transport.sent("session.input_audio.append")[0]["audio"] as? String == Data([0, 0]).base64EncodedString())
        rig.session.isTalkHeld = true
        rig.audio.capture(Data([7, 7]))
        #expect(await waitUntil { rig.transport.sent("session.input_audio.append").count == 2 })
        #expect(rig.transport.sent("session.input_audio.append")[1]["audio"] as? String == Data([7, 7]).base64EncodedString())
    }

    @Test func delegationCarriesTheUsersWords() async {
        let rig = Rig()
        #expect(await rig.startReady())
        rig.transport.push(["type": "session.input_transcript.delta", "delta": " Blue", "start_ms": 2400, "end_ms": 2600])
        rig.transport.push(["type": "session.input_transcript.delta", "delta": ", make a menu", "start_ms": 2600, "end_ms": 3000])
        rig.transport.push(["type": "session.delegation.created", "offset_ms": 3400,
                            "delegation": ["id": "item_1", "type": "delegation", "target": "client"]])
        #expect(await waitUntil { rig.delegate.delegations.count == 1 })
        #expect(rig.delegate.delegations.first?.id == "item_1")
        #expect(rig.delegate.delegations.first?.transcript == "Blue, make a menu")
    }

    @Test func answersUseKnownDelegationIdsOnly() async {
        let rig = Rig()
        #expect(await rig.startReady())
        rig.transport.push(["type": "session.delegation.created", "offset_ms": 100, "delegation": ["id": "item_1"]])
        #expect(await waitUntil { rig.delegate.delegations.count == 1 })
        rig.session.say("Got it", delegationId: "item_1")
        rig.session.say("Old", delegationId: "item_from_old_connection")
        rig.session.note("a fact", delegationId: nil)
        #expect(await waitUntil { rig.transport.sent("session.commentary.append").count == 2 })
        let comments = rig.transport.sent("session.commentary.append")
        #expect(comments.contains { $0["content"] as? String == "Got it" && $0["delegation_id"] as? String == "item_1" })
        #expect(comments.contains { $0["content"] as? String == "Old" && $0["delegation_id"] is NSNull })
        #expect(await waitUntil { rig.transport.sent("session.thinking.append").count == 1 })
    }

    @Test func userTalkingOverModelStopsPlaybackAtOnce() async {
        let rig = Rig()
        #expect(await rig.startReady())
        rig.transport.push(["type": "session.output_audio.delta", "delta": Data([1, 2]).base64EncodedString()])
        #expect(await waitUntil { rig.session.state == .speaking })
        rig.transport.push(["type": "session.input_transcript.delta", "delta": " no", "start_ms": 100, "end_ms": 200])
        #expect(await waitUntil { rig.audio.flushCount == 1 })
        #expect(rig.session.state == .interrupted)
    }

    @Test func stopSpeakingSilencesWithoutTouchingWork() async {
        let rig = Rig()
        #expect(await rig.startReady())
        rig.transport.push(["type": "session.output_audio.delta", "delta": Data([1, 2]).base64EncodedString()])
        #expect(await waitUntil { rig.audio.played.count == 1 })
        rig.session.stopSpeaking()
        #expect(rig.audio.flushCount == 1)
        #expect(await waitUntil { rig.transport.sent("session.instructions.append").count == 1 })
        // Trailing audio of the interrupted reply is dropped.
        rig.transport.push(["type": "session.output_audio.delta", "delta": Data([3, 4]).base64EncodedString()])
        await pause()
        #expect(rig.audio.played.count == 1)
        // The app's own next answer is heard again.
        rig.session.say("Done", delegationId: nil)
        rig.transport.push(["type": "session.output_audio.delta", "delta": Data([5, 6]).base64EncodedString()])
        #expect(await waitUntil { rig.audio.played.count == 2 })
    }

    @Test func droppedConnectionReconnectsWithFreshSession() async {
        let rig = Rig()
        #expect(await rig.startReady())
        let first = rig.transport
        first.drop()
        #expect(await waitUntil { rig.transports.count == 2 })
        #expect(rig.session.state == .reconnecting)
        let second = rig.transport
        #expect(await waitUntil { second.sent("session.start").count == 1 })
        second.push(["type": "session.started", "session": ["id": "live_2"]])
        #expect(await waitUntil { rig.session.state == .listening })
    }

    @Test func givesUpAfterRetriesAndStaysOff() async {
        let rig = Rig()
        #expect(await rig.startReady())
        for _ in 0..<3 {
            let count = rig.transports.count
            rig.transport.drop()
            _ = await waitUntil { rig.transports.count > count || rig.session.state == .error }
        }
        #expect(await waitUntil { rig.session.state == .error })
        #expect(rig.session.unavailableReason?.contains("Text commands still work") == true)
        #expect(!rig.audio.started)
    }

    @Test func invalidKeyIsFatal() async {
        let rig = Rig()
        #expect(await rig.startReady())
        rig.transport.push(["type": "error", "error": ["code": "invalid_api_key", "message": "Incorrect API key"]])
        #expect(await waitUntil { rig.session.state == .error })
        #expect(rig.session.unavailableReason?.contains("Incorrect API key") == true)
    }

    /// A wrong key or model is reported at once, not after a minute of reconnecting.
    @Test func aRejectedSessionStartIsFatal() async {
        let rig = Rig()
        await rig.session.start()
        rig.transport.push(["type": "error", "error": ["code": "invalid_request", "message": "No such model"]])
        #expect(await waitUntil { rig.session.state == .error })
        #expect(rig.session.unavailableReason?.contains("No such model") == true)
        #expect(rig.transports.count == 1)
    }

    @Test func aRefusedKeyIsNotRetried() async {
        let rig = Rig()
        await rig.session.start()
        rig.transport.drop(LiveKeyRefused(status: 401))
        #expect(await waitUntil { rig.session.state == .error })
        #expect(rig.session.unavailableReason?.contains("401") == true)
        #expect(rig.transports.count == 1)
    }

    @Test func stopClosesEverything() async {
        let rig = Rig()
        #expect(await rig.startReady())
        rig.session.stop()
        #expect(rig.session.state == .off)
        #expect(!rig.audio.started)
    }
}

// MARK: App + voice

@Suite("AppModel voice")
@MainActor
struct AppModelVoiceTests {
    let lantern = Project(name: "Lantern", color: .blue, aliases: ["lamp"], sortIndex: 0)
    let portfolio = Project(name: "Portfolio", color: .red, sortIndex: 1)

    func makeModel(_ voice: SpyVoiceSession) throws -> AppModel {
        let store = try DatabaseStore.inMemory()
        for p in [lantern, portfolio] { try store.upsert(p) }
        let model = AppModel(projectStore: store, taskStore: store,
                             registry: AgentRegistry([MockAgentAdapter(step: .milliseconds(10))]), parser: RuleCommandParser(),
                             voice: voice, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        model.soundsEnabled = false
        model.load(seedIfEmpty: false)
        voice.state = .listening
        return model
    }

    @Test func modelIsTheVoiceDelegate() throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice)
        #expect(voice.delegate === model)
        #expect(model.voiceSessionInstructions().contains("Lantern"))
    }

    @Test func voiceColorCommandStartsTaskAndAnswersUnderDelegation() async throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice)
        await model.answerVoice("Blue, make a menu", delegationId: "item_1")

        let task = try #require(model.orchestrator.latestTask(for: lantern.id))
        #expect(task.instruction == "make a menu")
        #expect(model.orchestrator.latestTask(for: portfolio.id) == nil)
        #expect(voice.said.first?.delegationId == "item_1")
        #expect(voice.said.first?.text.contains("Lantern") == true)
        #expect(voice.said.first?.text.contains("Got it") == true)
        #expect(model.conversation.contains { $0.speaker == .user && $0.text == "Blue, make a menu" })

        // The finished result is reported back under the same request.
        #expect(await waitUntil { voice.said.contains { $0.text.contains(#""event":"task_completed""#) } })
        let done = try #require(voice.said.last)
        #expect(done.delegationId == "item_1")
        #expect(done.text.contains("Lantern"))
    }

    @Test func repeatedDelegationDoesNotDuplicateTask() async throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice)
        await model.answerVoice("Blue, make a menu", delegationId: "item_1")
        await model.answerVoice("Blue, make a menu", delegationId: "item_1")
        #expect(model.orchestrator.tasks.count == 1)
        #expect(voice.said.last?.text.contains("Already got") == true)
    }

    @Test func silenceIsNotSpokenAndCancelsNothing() async throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice)
        await model.answerVoice("Blue, delete the old files", delegationId: "item_1")
        let id = try #require(model.orchestrator.latestTask(for: lantern.id)?.id)
        let spokenBefore = voice.said.count

        await model.answerVoice("Be quiet!", delegationId: "item_2")
        #expect(voice.stopSpeakingCount == 1)
        await model.answerVoice("Blue, stop", delegationId: "item_3")
        #expect(voice.stopSpeakingCount == 2)
        #expect(voice.said.count == spokenBefore)
        #expect(voice.notes.filter { $0.text.contains("user_silenced") }.count == 2)
        #expect(model.orchestrator.tasks.count == 1)
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .needsApproval })
    }

    @Test func ambiguousVoiceCommandAsksBack() async throws {
        let voice = SpyVoiceSession()
        let blog = Project(name: "Blog", color: .blue, sortIndex: 2)
        let model = try makeModel(voice)
        model.save(blog)
        await model.answerVoice("Blue, make a menu", delegationId: "item_1")
        #expect(model.orchestrator.tasks.isEmpty)
        #expect(voice.said.last?.text.contains("Lantern or Blog") == true)
        await model.answerVoice("Blog", delegationId: "item_2")
        #expect(model.orchestrator.latestTask(for: blog.id)?.instruction == "make a menu")
    }

    @Test func emptyTranscriptAsksToRepeat() throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice)
        model.voiceSession(didDelegate: "item_1", transcript: "  ")
        #expect(voice.said.last?.text == #"{"event":"empty_command"}"#)
        #expect(model.orchestrator.tasks.isEmpty)
    }

    @Test func voiceLossKeepsTasksAndTextWorking() async throws {
        let voice = SpyVoiceSession()
        let model = try makeModel(voice)
        await model.answerVoice("Blue, make a menu", delegationId: "item_1")
        let id = try #require(model.orchestrator.latestTask(for: lantern.id)?.id)
        voice.state = .error
        await model.handleCommand("Red, make a footer")
        #expect(await waitUntil { model.orchestrator.tasks[id]?.status == .completed })
        #expect(await waitUntil { model.orchestrator.latestTask(for: portfolio.id)?.status == .completed })
    }
}
