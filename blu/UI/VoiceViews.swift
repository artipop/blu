import SwiftUI

/// Voice settings: API keys in the Keychain, microphone mode, status.
struct VoiceSettingsView: View {
    @Environment(LiveVoiceSession.self) private var voice
    @Environment(VoiceControls.self) private var controls
    @AppStorage(VoiceLanguage.defaultsKey) private var voiceLanguage = ""
    @AppStorage(DirectLineSettings.key) private var directLine = false
    @AppStorage(DirectLineSettings.quickKey) private var directLineQuick = false

    var body: some View {
        @Bindable var voice = voice
        Form {
            Section("API keys") {
                VoiceKeyRow(provider: .openai)
                VoiceKeyRow(provider: .gemini)
                Text("Kept only in the macOS Keychain. The OpenAI key is also used to parse commands. The Gemini key is optional: it adds Gemini Live to the voice models in Settings ▸ Models.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Microphone") {
                Picker("Mode", selection: $voice.micMode) {
                    Text("Always listen").tag(MicMode.continuous)
                    Text("Talk while holding a key").tag(MicMode.pushToTalk)
                }
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Talk to a blob directly", isOn: $directLine)
                Text("Call a blob by voice and keep talking: your words go to its agent as you said them, and it answers for itself. The conversation ends when you say goodbye, turn to another blob, or after two minutes of silence. Experimental: needs the OpenAI Decisions API for your key.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Quicker answers in a direct conversation", isOn: $directLineQuick)
                    .disabled(!directLine)
                Text("The agent thinks less about what you say to it directly, tasks included. In other work it thinks as usual.")
                    .font(.caption).foregroundStyle(.secondary)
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
        case .pushToTalk: String(localized: "Hold \(key) while you talk; the rest of the time the model hears silence.")
        }
    }
}

/// A provider's key: where it is, or a field to add it.
private struct VoiceKeyRow: View {
    @Environment(LiveVoiceSession.self) private var voice
    @Environment(ModelCatalog.self) private var catalog
    let provider: VoiceProvider
    @State private var draft = ""
    @State private var error: String?

    var body: some View {
        if voice.keys.contains(provider) {
            LabeledContent(title) {
                HStack {
                    Label("in the Keychain", systemImage: "key.fill").foregroundStyle(.secondary)
                    Button("Delete", role: .destructive) {
                        voice.deleteAPIKey(for: provider)
                        refreshModels()
                    }
                }
            }
        } else {
            HStack {
                SecureField(title, text: $draft).onSubmit(save)
                Button("Save", action: save).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        if let error { Text(error).font(.caption).foregroundStyle(.red) }
    }

    private var title: String {
        switch provider {
        case .openai: String(localized: "OpenAI key")
        case .gemini: String(localized: "Gemini key")
        }
    }

    private func save() {
        do {
            try voice.saveAPIKey(draft, for: provider)
            draft = ""
            error = nil
            refreshModels()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The key decides which models are listed.
    private func refreshModels() { Task { await catalog.refresh() } }
}

/// Microphone button: shows the voice state and toggles voice.
struct VoiceToggleButton: View {
    @Environment(LiveVoiceSession.self) private var voice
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
    @Environment(LiveVoiceSession.self) private var voice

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
