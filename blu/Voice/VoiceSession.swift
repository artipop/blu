import Foundation

nonisolated enum VoiceState: String, Codable, Sendable, CaseIterable {
    case off, connecting, listening, speaking, interrupted, reconnecting, error

    /// The session is on (or trying to be): the microphone may be live.
    var isActive: Bool { self != .off && self != .error }
}

/// How the microphone reaches the voice model.
nonisolated enum MicMode: String, Codable, Sendable, CaseIterable {
    /// Always listening while voice is on.
    case continuous
    /// Only while the push-to-talk key is held; silence otherwise.
    case pushToTalk
}

/// Receives what the voice model hands over to the app (client delegation).
@MainActor
protocol VoiceSessionDelegate: AnyObject {
    /// The voice model asked the app to act on the user's latest words. `delegationId` is unique per request.
    func voiceSession(didDelegate delegationId: String, transcript: String)
    /// Instructions for a new voice session: who the projects are and how to behave. Rebuilt on every (re)connect.
    func voiceSessionInstructions() -> String
    /// The session is up and can speak: a good moment for updates that came while it was off.
    func voiceSessionDidStart()
    /// The voice is saying something (words, not just sound: a live model may stream silence all the time).
    func voiceSessionIsSpeaking()
}

extension VoiceSessionDelegate {
    func voiceSessionDidStart() {}
    func voiceSessionIsSpeaking() {}
}

/// One shared voice session per app.
/// Independent from task state: losing voice never affects running tasks.
@MainActor
protocol VoiceSession: AnyObject {
    var state: VoiceState { get }
    /// Human readable reason when the session is unavailable or failed.
    var unavailableReason: String? { get }
    var delegate: VoiceSessionDelegate? { get set }
    func start() async
    func stop()
    /// Stops speech output only. Never cancels agent work.
    func stopSpeaking()
    /// Something the voice model should say (it paraphrases). `delegationId` ties it to a request, nil = general.
    func say(_ text: String, delegationId: String?)
    /// A fact for later replies, not spoken now.
    func note(_ text: String, delegationId: String?)
}

extension VoiceSession {
    func say(_ text: String) { say(text, delegationId: nil) }
}

/// Used when no provider is configured. Honest about being unavailable.
@MainActor
final class UnavailableVoiceSession: VoiceSession {
    let state: VoiceState = .off
    let unavailableReason: String? = String(localized: "No voice provider is connected")
    weak var delegate: VoiceSessionDelegate?
    func start() async {}
    func stop() {}
    func stopSpeaking() {}
    func say(_ text: String, delegationId: String?) {}
    func note(_ text: String, delegationId: String?) {}
}
