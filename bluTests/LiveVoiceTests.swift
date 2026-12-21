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
