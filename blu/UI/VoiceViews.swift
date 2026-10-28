import SwiftUI

/// Voice settings: API key in the Keychain, microphone mode, status.
struct VoiceSettingsView: View {
    @Environment(GPTLiveVoiceSession.self) private var voice
    @Environment(VoiceControls.self) private var controls
    @State private var keyDraft = ""
    @State private var keyError: String?

    var body: some View {
        @Bindable var voice = voice
        Form {
            Section("GPT-Live") {
                if voice.hasAPIKey {
                    LabeledContent("Ключ OpenAI") {
                        HStack {
                            Label("в связке ключей", systemImage: "key.fill").foregroundStyle(.secondary)
                            Button("Удалить", role: .destructive) { voice.deleteAPIKey() }
                        }
                    }
                } else {
                    SecureField("Ключ OpenAI (sk-…)", text: $keyDraft)
                        .onSubmit(saveKey)
                    HStack {
                        Text("Хранится только в связке ключей macOS.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Сохранить", action: saveKey).disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let keyError { Text(keyError).font(.caption).foregroundStyle(.red) }
            }
            Section("Микрофон") {
                Picker("Режим", selection: $voice.micMode) {
                    Text("Слушать всё время").tag(MicMode.continuous)
                    Text("Говорить, удерживая клавишу").tag(MicMode.pushToTalk)
                }
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    VoiceStatusPill(state: voice.state, reason: voice.unavailableReason)
                    Spacer()
                    Button(voice.state.isActive ? "Выключить голос" : "Включить голос") { controls.toggle() }
                        .disabled(!voice.hasAPIKey)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var hint: String {
        let key = controls.hotKeyTitle ?? "горячая клавиша недоступна"
        return switch voice.micMode {
        case .continuous: "\(key) включает и выключает голос. Аудио не сохраняется."
        case .pushToTalk: "Удерживайте \(key), пока говорите. В остальное время модель получает тишину."
        }
    }

    private func saveKey() {
        do {
            try voice.saveAPIKey(keyDraft)
            keyDraft = ""
            keyError = nil
        } catch {
            keyError = error.localizedDescription
        }
    }
}

/// Microphone button: shows the voice state and toggles voice.
struct VoiceToggleButton: View {
    @Environment(GPTLiveVoiceSession.self) private var voice
    @Environment(VoiceControls.self) private var controls
    var size: CGFloat = 20

    var body: some View {
        Button { controls.toggle() } label: {
            Image(systemName: Self.symbol(voice.state, talking: voice.micMode == .pushToTalk && voice.isTalkHeld))
                .font(.system(size: size))
                .foregroundStyle(Self.color(voice.state))
                .symbolEffect(.variableColor.iterative, isActive: voice.state == .speaking)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private var helpText: String {
        let state = "Голос: \(VoiceStatusPill.name(voice.state))"
        let reason = voice.unavailableReason.map { " — \($0)" } ?? ""
        let key = controls.hotKeyTitle.map { " (\($0))" } ?? ""
        return state + reason + key
    }

    static func symbol(_ state: VoiceState, talking: Bool = false) -> String {
        switch state {
        case .off: "mic.slash"
        case .error: "mic.badge.xmark"
        case .connecting, .reconnecting: "mic.badge.ellipsis"
        case .speaking: "waveform"
        case .listening, .interrupted: talking ? "mic.circle.fill" : "mic.fill"
        }
    }

    static func color(_ state: VoiceState) -> Color {
        switch state {
        case .off: .secondary
        case .error: .red
        case .connecting, .reconnecting: .yellow
        case .listening, .speaking, .interrupted: .green
        }
    }
}

/// What the voice model is saying now.
struct VoiceCaption: View {
    @Environment(GPTLiveVoiceSession.self) private var voice

    var body: some View {
        if !voice.caption.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "waveform").foregroundStyle(.green)
                Text(voice.caption).lineLimit(2)
            }
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.85))
            .transition(.opacity)
        }
    }
}
