import Foundation

nonisolated enum VoiceState: String, Codable, Sendable, CaseIterable {
    case off, connecting, listening, speaking, interrupted, reconnecting, error
}

/// One shared voice session per app (Stage 3: GPT-Live with client delegation).
/// Independent from task state: losing voice never affects running tasks.
@MainActor
protocol VoiceSession: AnyObject {
    var state: VoiceState { get }
    /// Human readable reason when the session is unavailable.
    var unavailableReason: String? { get }
    func start() async
    func stop()
    /// Stops speech output only. Never cancels agent work.
    func stopSpeaking()
}

/// Used until a real provider is connected. Honest about being unavailable.
@MainActor
final class UnavailableVoiceSession: VoiceSession {
    let state: VoiceState = .off
    let unavailableReason: String? = "Голосовой провайдер не подключён (Этап 3)"
    func start() async {}
    func stop() {}
    func stopSpeaking() {}
}
