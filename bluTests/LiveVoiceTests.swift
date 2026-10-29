import Foundation
import Testing
@testable import blu

/// End-to-end against the real GPT-Live: synthesized Russian speech instead of the microphone, the real
/// router/orchestrator and the mock agent behind it. Off by default (network, costs money). Run with
/// `TEST_RUNNER_BLU_LIVE_VOICE=1 xcodebuild test …`. The key comes from `OPENAI_API_KEY` or the repo's `.env`
/// (`API_KEY=…`), never from the Keychain.
nonisolated enum LiveVoice {
    static var enabled: Bool { ProcessInfo.processInfo.environment["BLU_LIVE_VOICE"] == "1" }

    static func apiKey(file: String = #filePath) -> String? {
        if let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"], !key.isEmpty { return key }
        let env = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".env")
        guard let text = try? String(contentsOf: env, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            for prefix in ["OPENAI_API_KEY=", "API_KEY="] where line.hasPrefix(prefix) {
                return String(line.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            }
        }
        return nil
    }

    /// `say` → PCM16 mono 24 kHz.
    static func speech(_ phrase: String) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("blu-voice-\(UUID().uuidString).aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Milena", "-o", url.path, phrase]
        try say.run()
        say.waitUntilExit()
        defer { try? FileManager.default.removeItem(at: url) }
        return try CaptureConverter.pcm(fromFile: url)
    }
}

@Suite("Live GPT-Live", .serialized)
@MainActor
struct LiveVoiceTests {
    @Test(.enabled(if: LiveVoice.enabled), .timeLimit(.minutes(2)))
    func speakToTwoBlobs() async throws {
        let key = try #require(LiveVoice.apiKey(), "No key: OPENAI_API_KEY or .env")
        let audio = FakeVoiceAudio()
        let voice = GPTLiveVoiceSession(secrets: InMemorySecretStore(key), audio: audio,
                                        defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                        requestMicrophone: { true })
        voice.model = { TestModels.voice() }
        let store = try DatabaseStore.inMemory()
        let blue = Project(name: "LEDFIT", color: .blue, sortIndex: 0)
        let red = Project(name: "Портфолио", color: .red, sortIndex: 1)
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
        #expect(await waitUntil(timeout: .seconds(10)) { voice.state == .listening })

        try await stream(audio, try LiveVoice.speech("Синий, сделай меню"))
        #expect(await waitUntil(timeout: .seconds(15)) { model.orchestrator.latestTask(for: blue.id) != nil })
        #expect(model.orchestrator.latestTask(for: red.id) == nil)

        try await stream(audio, try LiveVoice.speech("Красный, сделай футер"))
        #expect(await waitUntil(timeout: .seconds(15)) { model.orchestrator.latestTask(for: red.id) != nil })

        print("LIVE blue:", model.orchestrator.latestTask(for: blue.id)?.instruction ?? "-")
        print("LIVE red:", model.orchestrator.latestTask(for: red.id)?.instruction ?? "-")
        print("LIVE conversation:", model.conversation.map(\.text))
        // The model answered aloud.
        #expect(await waitUntil(timeout: .seconds(10)) { !audio.played.isEmpty })
        print("LIVE audio chunks:", audio.played.count, "state:", voice.state, "reason:", voice.unavailableReason ?? "-")
    }

    /// A paced "microphone": 100 ms chunks in real time, then silence so the model notices the end of the turn.
    private func stream(_ audio: FakeVoiceAudio, _ speech: Data) async throws {
        let chunk = 4800 // 100 ms of PCM16 at 24 kHz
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
