import SwiftUI

@main
struct BluApp: App {
    @State private var model: AppModel
    @State private var voice: GPTLiveVoiceSession
    @State private var voiceControls: VoiceControls
    @State private var floating: FloatingBlobsController

    init() {
        // One cached key for the voice and for command parsing: the Keychain is asked once.
        let secrets = CachingSecretStore(KeychainSecretStore())
        let voice = GPTLiveVoiceSession(secrets: secrets)
        let commandModel = UserDefaults.standard.string(forKey: "commandModel") ?? OpenAIResponsesModel.defaultModel
        let prompts = PromptLibrary()
        let parser = ModelCommandParser(model: OpenAIResponsesModel(model: commandModel, secrets: secrets),
                                        rules: { prompts.rules(.commands) })
        let model = AppModel.live(voice: voice, parser: parser, prompts: prompts)
        let controls = VoiceControls(voice: voice)
        _model = State(initialValue: model)
        _voice = State(initialValue: voice)
        _voiceControls = State(initialValue: controls)
        _floating = State(initialValue: FloatingBlobsController(model: model, voiceControls: controls))
        // `-voiceAutoStart YES`: turn voice on at launch (handy for trying it out).
        if UserDefaults.standard.bool(forKey: "voiceAutoStart") {
            DispatchQueue.main.async { Task { await voice.start() } }
        }
    }

    var body: some Scene {
        WindowGroup("blu", id: "main") {
            SpaceView()
                .environment(model)
                .environment(floating)
                .environment(voice)
                .environment(voiceControls)
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .frame(minWidth: 900, minHeight: 640)
        }
        .windowToolbarStyle(.unified)
        // With floating blobs the main window stays closed at launch: the blobs are the interface.
        .defaultLaunchBehavior(FloatingBlobsController.mainWindowAtLaunch() ? .presented : .suppressed)

        MenuBarExtra {
            FloatingMenu()
                .environment(model)
                .environment(floating)
                .environment(voice)
                .environment(voiceControls)
        } label: {
            MenuBarIcon(state: voice.state)
        }

        Settings {
            AppSettingsView()
                .environment(model)
                .environment(floating)
                .environment(voice)
                .environment(voiceControls)
                .environment(\.locale, Locale(identifier: "ru_RU"))
        }
    }
}

/// The menu bar icon doubles as the visible "microphone is live" indicator.
private struct MenuBarIcon: View {
    let state: VoiceState
    var body: some View {
        switch state {
        case .listening, .interrupted: Image(systemName: "waveform.circle.fill")
        case .speaking: Image(systemName: "waveform.circle")
        case .connecting, .reconnecting: Image(systemName: "ellipsis.circle")
        case .error, .off: Image(systemName: "circle.hexagongrid.fill")
        }
    }
}

/// ⌘, — general settings and voice.
struct AppSettingsView: View {
    var body: some View {
        TabView {
            VoiceSettingsView()
                .tabItem { Label("Голос", systemImage: "waveform") }
            SettingsPopover()
                .tabItem { Label("Общие", systemImage: "gearshape") }
            PromptsSettingsView()
                .tabItem { Label("Промпты", systemImage: "text.alignleft") }
        }
        .frame(minWidth: 480)
        .padding(.vertical, 8)
    }
}
