import AVFoundation
import Foundation
import Testing
@testable import blu

/// Real microphone and speakers (voice processing on). Opt-in: `TEST_RUNNER_BLU_LIVE_AUDIO=1`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["BLU_LIVE_AUDIO"] == "1"))
struct LiveAudioTests {
    @Test func capturesAndPlaysWithoutTrapping() async throws {
        let audio = EngineVoiceAudio()
        let received = Counter()
        audio.onInput = { data in received.add(data.count) }
        try audio.start(inputSampleRate: LiveProtocol.sampleRate)
        defer { audio.stop() }
        try await Task.sleep(for: .seconds(1.5))
        #expect(received.value > 0, "no microphone audio arrived")

        // 0.4 s of a quiet 440 Hz tone, then the player must report idle.
        var pcm = Data()
        for i in 0..<Int(LiveProtocol.sampleRate * 0.4) {
            var s = Int16(sin(Double(i) * 2 * .pi * 440 / LiveProtocol.sampleRate) * 3000).littleEndian
            withUnsafeBytes(of: &s) { pcm.append(contentsOf: $0) }
        }
        var idle = false
        audio.onPlaybackIdle = { idle = true }
        audio.play(pcm)
        #expect(audio.isPlaying)
        for _ in 0..<30 where !idle { try await Task.sleep(for: .milliseconds(100)) }
        #expect(idle, "playback never finished")

        // Restart works after a stop (no leftover tap).
        audio.stop()
        try audio.start(inputSampleRate: LiveProtocol.sampleRate)
    }
}

nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    func add(_ n: Int) { lock.withLock { total += n } }
    var value: Int { lock.withLock { total } }
}
