import SwiftUI

/// Voice settings: API key in the Keychain, microphone mode, status.
struct VoiceSettingsView: View {
    @Environment(GPTLiveVoiceSession.self) private var voice
    @Environment(VoiceControls.self) private var controls
    @State private var keyDraft = ""
    @State private var keyError: String?
    @AppStorage(VoiceLanguage.defaultsKey) private var voiceLanguage = ""

    var body: some View {
        @Bindable var voice = voice
        Form {
            Section("GPT-Live") {
                if voice.hasAPIKey {
                    LabeledContent("OpenAI key") {
                        HStack {
                            Label("in the Keychain", systemImage: "key.fill").foregroundStyle(.secondary)
                            Button("Delete", role: .destructive) { voice.deleteAPIKey() }
                        }
                    }
                } else {
                    SecureField("OpenAI key (sk-…)", text: $keyDraft)
                        .onSubmit(saveKey)
                    HStack {
                        Text("Kept only in the macOS Keychain.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Save", action: saveKey).disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let keyError { Text(keyError).font(.caption).foregroundStyle(.red) }
            }
            Section("Microphone") {
                Picker("Mode", selection: $voice.micMode) {
                    Text("Listen all the time").tag(MicMode.continuous)
                    Text("Talk while holding a key").tag(MicMode.pushToTalk)
                }
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Voice and command language", selection: $voiceLanguage) {
                    Text("Same as system (\(VoiceLanguage.nativeName(VoiceLanguage.system)))").tag("")
                    Divider()
                    ForEach(VoiceLanguage.choices, id: \.self) { code in
                        Text(VoiceLanguage.nativeName(code)).tag(code)
                    }
                }
                Text("The voice answers in the language you speak; this one is used when it's unclear, and for color names. Takes effect the next time the voice connects.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    VoiceStatusPill(state: voice.state, reason: voice.unavailableReason)
                    Spacer()
                    Button(voice.state.isActive ? "Turn voice off" : "Turn voice on") { controls.toggle() }
                        .disabled(!voice.hasAPIKey)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var hint: String {
        let key = controls.hotKeyTitle ?? String(localized: "the hotkey is unavailable")
        return switch voice.micMode {
        case .continuous: String(localized: "\(key) turns the voice on and off. Audio is not saved.")
        case .pushToTalk: String(localized: "Hold \(key) while you talk. The rest of the time the model gets silence.")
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
        let key = controls.hotKeyTitle.map { " (\($0))" } ?? ""
        return VoiceStatusPill.describe(voice.state, reason: voice.unavailableReason) + key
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
