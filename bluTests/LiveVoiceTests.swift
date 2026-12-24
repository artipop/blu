import Foundation
import Testing
@testable import blu

/// End-to-end against the real voice model (the one picked in the app, or `BLU_VOICE_MODEL`): synthesized Russian speech instead of the microphone, the real
/// router/orchestrator and the mock agent behind it. Off by default (network, costs money). Run with
/// `TEST_RUNNER_BLU_LIVE_VOICE=1 xcodebuild test …`. The key comes from `OPENAI_API_KEY` or the repo's `.env`
/// (`API_KEY=…`), never from the Keychain; a Gemini model also needs `GEMINI_API_KEY`, from the same places.
nonisolated enum LiveVoice {
    static var enabled: Bool { ProcessInfo.processInfo.environment["BLU_LIVE_VOICE"] == "1" }

    static func apiKey() -> String? { key(["OPENAI_API_KEY", "API_KEY"]) }
    static func geminiKey() -> String? { key(["GEMINI_API_KEY"]) }

    private static func key(_ names: [String], file: String = #filePath) -> String? {
        if let key = ProcessInfo.processInfo.environment[names[0]], !key.isEmpty { return key }
        let env = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".env")
        guard let text = try? String(contentsOf: env, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            for prefix in names.map({ $0 + "=" }) where line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            }
        }
        return nil
    }

    /// `say` → PCM16 mono at the provider's rate.
    static func speech(_ phrase: String, sampleRate: Double) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("blu-voice-\(UUID().uuidString).aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Milena", "-o", url.path, phrase]
        try say.run()
        say.waitUntilExit()
        defer { try? FileManager.default.removeItem(at: url) }
        return try CaptureConverter.pcm(fromFile: url, sampleRate: sampleRate)
    }
}

@Suite("Live voice", .serialized)
@MainActor
struct LiveVoiceTests {
    @Test(.enabled(if: LiveVoice.enabled), .timeLimit(.minutes(2)))
    func speakToTwoBlobs() async throws {
        let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
        let audio = FakeVoiceAudio()
        let voice = LiveVoiceSession(secrets: [.openai: InMemorySecretStore(key),
                                               .gemini: InMemorySecretStore(LiveVoice.geminiKey())],
                                     audio: audio, defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                     requestMicrophone: { true })
        voice.model = { TestModels.voice() }
        let rate = voice.provider.makeWire().inputSampleRate
        let store = try DatabaseStore.inMemory()
        let blue = Project(name: "Lantern", color: .blue, sortIndex: 0)
        let red = Project(name: "Portfolio", color: .red, sortIndex: 1)
        for p in [blue, red] { try store.upsert(p) }
        let model = AppModel(projectStore: store, taskStore: store,
                             registry: AgentRegistry([MockAgentAdapter(step: .milliseconds(200))]),
                             parser: ModelCommandParser(model: OpenAIResponsesModel(
                                model: TestModels.command(), secrets: InMemorySecretStore(key))),
                             voice: voice, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        model.soundsEnabled = false
        model.load(seedIfEmpty: false)
        defer { voice.stop() }

        await voice.start()
        #expect(await waitUntil(timeout: .seconds(10)) { voice.state == .listening }, "\(voice.unavailableReason ?? "-")")

        try await stream(audio, try LiveVoice.speech("Blue, make a menu", sampleRate: rate), rate: rate)
        #expect(await waitUntil(timeout: .seconds(15)) { model.orchestrator.latestTask(for: blue.id) != nil })
        #expect(model.orchestrator.latestTask(for: red.id) == nil)

        try await stream(audio, try LiveVoice.speech("Red, make a footer", sampleRate: rate), rate: rate)
        #expect(await waitUntil(timeout: .seconds(15)) { model.orchestrator.latestTask(for: red.id) != nil })

        print("LIVE blue:", model.orchestrator.latestTask(for: blue.id)?.instruction ?? "-")
        print("LIVE red:", model.orchestrator.latestTask(for: red.id)?.instruction ?? "-")
        print("LIVE conversation:", model.conversation.map(\.text))
        // The model answered aloud.
        #expect(await waitUntil(timeout: .seconds(10)) { !audio.played.isEmpty })
        print("LIVE audio chunks:", audio.played.count, "state:", voice.state, "reason:", voice.unavailableReason ?? "-")
    }

    /// The direct line with a real agent (D50): the blob is called, then asked about its project. How long each step
    /// took is in the log: `log stream --level debug --predicate 'subsystem == "art.shaburov.blu.dev"'`.
    @Test(.enabled(if: LiveVoice.enabled && LiveAgents.claudeEnabled), .timeLimit(.minutes(2)))
    func talkToOneBlobDirectly() async throws {
        let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
        let audio = FakeVoiceAudio()
        let secrets = InMemorySecretStore(key)
        let voice = LiveVoiceSession(secrets: [.openai: secrets, .gemini: InMemorySecretStore(LiveVoice.geminiKey())],
                                     audio: audio, defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                     requestMicrophone: { true })
        voice.model = { TestModels.voice() }
        let rate = voice.provider.makeWire().inputSampleRate
        let store = try DatabaseStore.inMemory()
        let (folder, _) = try LiveAgents.e2eProjects()
        let blue = Project(name: "Lantern", color: .blue, rootURL: folder, agentKind: .claude, sortIndex: 0)
        for p in [blue, Project(name: "Portfolio", color: .red, sortIndex: 1)] { try store.upsert(p) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(true, forKey: DirectLineSettings.key)
        defaults.set("ru", forKey: VoiceLanguage.defaultsKey)
        defaults.set(true, forKey: DirectLineSettings.quickKey)
        let agent = ACPAgentAdapter(.claude, latestVersion: { .v2 })
        defer { Task { await agent.shutdown() } }
        let model = AppModel(projectStore: store, taskStore: store, registry: AgentRegistry([agent, MockAgentAdapter()]),
                             parser: ModelCommandParser(model: OpenAIResponsesModel(model: TestModels.command(), secrets: secrets)),
                             voice: voice, defaults: defaults,
                             directLineGate: DecidingDirectLineGate(model: OpenAIDecisionsModel(model: TestModels.decisions(),
                                                                                                secrets: secrets)))
        model.soundsEnabled = false
        model.load(seedIfEmpty: false)
        defer { voice.stop() }

        await voice.start()
        #expect(await waitUntil(timeout: .seconds(10)) { voice.state == .listening }, "\(voice.unavailableReason ?? "-")")
        try await stream(audio, try LiveVoice.speech("Лантерн, привет", sampleRate: rate), rate: rate)
        #expect(await waitUntil(timeout: .seconds(15)) { model.directLine?.projectId == blue.id })
        await pause(.seconds(2))

        for phrase in ["Прочитай ридми и расскажи, что это за проект", "А на каком языке он написан?"] {
            let before = model.orchestrator.tasks.count
            try await stream(audio, try LiveVoice.speech(phrase, sampleRate: rate), rate: rate)
            #expect(await waitUntil(timeout: .seconds(20)) { model.orchestrator.tasks.count > before }, "\(phrase)")
            #expect(await waitUntil(timeout: .seconds(30)) {
                model.orchestrator.latestTask(for: blue.id)?.status == .completed
            }, "\(phrase)")
            await pause(.seconds(6))
        }
        // More words while the agent is at work go into the same task.
        try await stream(audio, try LiveVoice.speech("Выполни в терминале команду sleep 15 и потом скажи слово яблоко", sampleRate: rate), rate: rate)
        #expect(await waitUntil(timeout: .seconds(20)) { model.orchestrator.activeTask(for: blue.id) != nil })
        let count = model.orchestrator.tasks.count
        await pause(.seconds(3))
        try await stream(audio, try LiveVoice.speech("Вместо яблока скажи слово груша", sampleRate: rate), rate: rate)
        #expect(await waitUntil(timeout: .seconds(40)) { model.orchestrator.latestTask(for: blue.id)?.status == .completed })
        await pause(.seconds(5))
        #expect(model.orchestrator.tasks.count == count)
        #expect(model.orchestrator.latestTask(for: blue.id)?.revision == 2)
        #expect(model.orchestrator.conversations(for: blue.id).count == 1)
        print("LIVE direct:", model.conversation.map(\.text))
    }

    /// The voice knows what a busy blob is doing and says so before the app answers (`project_state`).
    @Test(.enabled(if: LiveVoice.enabled), .timeLimit(.minutes(1)))
    func voiceTellsWhatABusyBlobIsDoing() async throws {
        let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
        let audio = FakeVoiceAudio()
        let secrets = InMemorySecretStore(key)
        let voice = LiveVoiceSession(secrets: [.openai: secrets, .gemini: InMemorySecretStore(LiveVoice.geminiKey())],
                                     audio: audio, defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                     requestMicrophone: { true })
        voice.model = { TestModels.voice() }
        let rate = voice.provider.makeWire().inputSampleRate
        let store = try DatabaseStore.inMemory()
        let red = Project(name: "Portfolio", color: .red, sortIndex: 1)
        for p in [Project(name: "Lantern", color: .blue, sortIndex: 0), red] { try store.upsert(p) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set("ru", forKey: VoiceLanguage.defaultsKey)
        let agent = ScriptedAgent(.mock)
        let model = AppModel(projectStore: store, taskStore: store, registry: AgentRegistry([agent]),
                             parser: ModelCommandParser(model: OpenAIResponsesModel(model: TestModels.command(), secrets: secrets)),
                             voice: voice, defaults: defaults)
        model.soundsEnabled = false
        model.progressNoteInterval = .zero
        model.load(seedIfEmpty: false)
        defer { voice.stop() }

        await voice.start()
        #expect(await waitUntil(timeout: .seconds(10)) { voice.state == .listening }, "\(voice.unavailableReason ?? "-")")
        // The work starts after the session did, so the voice hears of it only from the notes.
        model.orchestrator.submit(projectId: red.id, instruction: "Добавить на сайт тёмную тему")
        let task = try #require(model.orchestrator.latestTask(for: red.id))
        await agent.step(task.id, "Edit colors.css")
        await pause(.seconds(1))
        try await stream(audio, try LiveVoice.speech("Как там дела у красного?", sampleRate: rate), rate: rate)
        #expect(await waitUntil(timeout: .seconds(15)) { model.conversation.contains { $0.speaker == .project(red.id) } })
        await pause(.seconds(5))
        print("LIVE busy:", model.conversation.map(\.text))
    }

    /// A paced "microphone": 100 ms chunks in real time, then silence so the model notices the end of the turn.
    private func stream(_ audio: FakeVoiceAudio, _ speech: Data, rate: Double) async throws {
        let chunk = Int(rate) / 10 * 2 // 100 ms of PCM16
        var data = Data(count: chunk * 3) + speech + Data(count: chunk * 25)
        if data.count % 2 == 1 { data.append(0) }
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunk, data.count)
            audio.capture(data.subdata(in: offset..<end))
            offset = end
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
