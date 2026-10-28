import Carbon.HIToolbox
import Observation

/// Voice on/off and push-to-talk from anywhere: ⌥⇧Space.
/// Continuous mode: press toggles voice. Push-to-talk: hold to talk (starts voice if it is off).
@MainActor
@Observable
final class VoiceControls {
    let voice: GPTLiveVoiceSession
    private(set) var hotKeyTitle: String?
    @ObservationIgnored private var hotKey: GlobalHotKey?

    init(voice: GPTLiveVoiceSession) {
        self.voice = voice
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        hotKey = GlobalHotKey(modifiers: optionKey | shiftKey,
                              onPress: { [weak self] in self?.pressed() },
                              onRelease: { [weak self] in self?.released() })
        hotKeyTitle = hotKey == nil ? nil : "⌥⇧Space"
    }

    func toggle() {
        if voice.state == .off || voice.state == .error {
            Task { await voice.start() }
        } else {
            voice.stop()
        }
    }

    private func pressed() {
        switch voice.micMode {
        case .continuous:
            toggle()
        case .pushToTalk:
            voice.isTalkHeld = true
            if voice.state == .off || voice.state == .error { Task { await voice.start() } }
        }
    }

    private func released() {
        if voice.micMode == .pushToTalk { voice.isTalkHeld = false }
    }
}
