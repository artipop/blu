import SwiftUI

@main
struct BluApp: App {
    @State private var model: AppModel
    @State private var voice: LiveVoiceSession
    @State private var voiceControls: VoiceControls
    @State private var floating: FloatingBlobsController
    @State private var catalog: ModelCatalog

    init() {
        AppIdentity.adoptFormerSettings()
        // One cached key for the voice and for command parsing: the Keychain is asked once.
        let secrets = CachingSecretStore(KeychainSecretStore())
        let geminiSecrets = CachingSecretStore(KeychainSecretStore.gemini)
        let voice = LiveVoiceSession(secrets: [.openai: secrets, .gemini: geminiSecrets])
        // Models come from the providers' lists, cached on disk (D40). A stale list is refreshed in the background
        // when the key is read anyway (a command, the voice connecting, Settings), not at launch: reading the
        // key may ask for the Keychain password.
        let catalog = ModelCatalog(providers: [OpenAIModelProvider(secrets: secrets),
                                               GeminiModelProvider(secrets: geminiSecrets)],
                                   cacheURL: ModelCatalog.defaultCacheURL)
        voice.model = { catalog.resolved(.voice) ?? LiveProtocol.defaultModel }
        voice.onStart = { catalog.refreshIfStale() }
        let commandModel = SelectedOpenAIModel(secrets: secrets) {
            await MainActor.run {
                catalog.refreshIfStale()
                return catalog.resolved(.commands) ?? OpenAIModelProvider.fallbackCommandModel
            }
        }
        let prompts = PromptLibrary()
        let decisionModel = SelectedDecisionModel(secrets: secrets) {
            await MainActor.run { catalog.resolved(.decisions) ?? OpenAIModelProvider.fallbackDecisionModel }
        }
        // The conversation is the parser's unless a decision model is turned on for it (D46, Settings ▸ Models).
        let parser = DecidingCommandParser(
            parser: ModelCommandParser(model: commandModel, rules: { prompts.rules(.commands) }),
            model: decisionModel, rules: { prompts.rules(.conversation) },
            settings: { ConversationChoiceSettings.current() })
        let model = AppModel.live(voice: voice, parser: parser, prompts: prompts,
                                  directLineGate: DecidingDirectLineGate(model: decisionModel, rules: { prompts.rules(.direct) },
                                                                           callRules: { prompts.rules(.calls) }))
        let controls = VoiceControls(voice: voice)
        _model = State(initialValue: model)
        _catalog = State(initialValue: catalog)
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
                .environment(catalog)
                .environment(floating)
                .environment(voice)
                .environment(voiceControls)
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
                .tabItem { Label("Voice", systemImage: "waveform") }
            SettingsPopover()
                .tabItem { Label("General", systemImage: "gearshape") }
            ModelsSettingsView()
                .tabItem { Label("Models", systemImage: "cpu") }
            PromptsSettingsView()
                .tabItem { Label("Prompts", systemImage: "text.alignleft") }
        }
        .frame(minWidth: 480)
        .padding(.vertical, 8)
    }
}
