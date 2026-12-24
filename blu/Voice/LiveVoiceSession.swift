import AVFoundation
import Foundation
import Observation
import os

/// `log stream --predicate 'subsystem BEGINSWITH "art.shaburov.blu"'` to watch the voice session.
let voiceLog = Logger(subsystem: AppIdentity.logSubsystem, category: "voice")

/// The voice session: a live model holds the spoken conversation, the app does the work. The provider (GPT-Live,
/// Gemini Live) comes from the picked model and only defines the messages (`VoiceWire`, D48).
///
/// - Every request the model delegates is handed to the delegate (`AppModel`) with the user's words, which routes it
///   exactly like a typed command. Answers go back to be spoken.
/// - The voice state is independent from tasks: a dropped connection reconnects with backoff and never touches
///   agent work. Text commands keep working whatever happens here.
/// - Barge-in: when the user starts talking over the model, queued speech is dropped locally at once.
@MainActor
@Observable
final class LiveVoiceSession: VoiceSession {
    private(set) var state: VoiceState = .off
    var unavailableReason: String? { problem ?? (hasAPIKey ? nil : provider.noKeyReason) }
    /// What went wrong last; nil while all is well.
    private var problem: String?
    /// What the model is saying right now (for captions).
    private(set) var caption = ""
    /// Providers with a key in the Keychain.
    private(set) var keys: Set<VoiceProvider>
    /// The picked provider has its key.
    var hasAPIKey: Bool { keys.contains(provider) }
    var micMode: MicMode {
        didSet { defaults.set(micMode.rawValue, forKey: "voiceMicMode") }
    }
    /// Push-to-talk key is held (only matters in `.pushToTalk`).
    var isTalkHeld = false

    @ObservationIgnored weak var delegate: VoiceSessionDelegate?
    /// The picked session model (Settings ▸ Models, D40). Views read it too, so it must not touch the Keychain.
    @ObservationIgnored var model: () -> String = { LiveProtocol.defaultModel }
    /// Called when the key is being read anyway: the moment to refresh what needs it.
    @ObservationIgnored var onStart: () -> Void = {}

    @ObservationIgnored private let secrets: [VoiceProvider: any SecretStore]
    @ObservationIgnored private let makeTransport: (VoiceProvider, String) -> LiveTransport
    @ObservationIgnored private let audio: VoiceAudio
    @ObservationIgnored private let requestMicrophone: () async -> Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var transport: LiveTransport?
    @ObservationIgnored private var receiveTask: Task<Void, Never>?
    @ObservationIgnored private var audioTask: Task<Void, Never>?
    @ObservationIgnored private var audioContinuation: AsyncStream<Data>.Continuation?
    @ObservationIgnored private var wantsRunning = false
    /// The model and its key while the voice is on. Set once per start: reconnects keep the model (the provider decides
    /// the audio format) and must not ask for the Keychain again.
    @ObservationIgnored private var active: (provider: VoiceProvider, model: String, apiKey: String)?
    @ObservationIgnored private var wire: any VoiceWire = GPTLiveWire()
    @ObservationIgnored private var sessionReady = false
    /// What `say` got while (re)connecting: spoken once the session is up instead of being dropped.
    @ObservationIgnored private var pendingSays: [String] = []
    @ObservationIgnored private var assembler = LiveTranscriptAssembler()
    @ObservationIgnored private var reconnectAttempt = 0
    @ObservationIgnored private var connection = 0
    /// After "be quiet": drop model audio until this moment (or until the app says something).
    @ObservationIgnored private var mutedUntil: Date?
    @ObservationIgnored private var captionClear: Task<Void, Never>?

    /// Delay before handing a delegation over, so trailing transcript fragments of the same words arrive.
    @ObservationIgnored var transcriptGrace: Duration = .milliseconds(250)
    @ObservationIgnored var reconnectDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]

    init(secrets: [VoiceProvider: any SecretStore],
         audio: VoiceAudio? = nil,
         defaults: UserDefaults = .standard,
         makeTransport: @escaping (VoiceProvider, String) -> LiveTransport = { $0.makeTransport(apiKey: $1) },
         requestMicrophone: @escaping () async -> Bool = LiveVoiceSession.requestSystemMicrophone) {
        self.secrets = secrets
        self.audio = audio ?? EngineVoiceAudio()
        self.defaults = defaults
        self.makeTransport = makeTransport
        self.requestMicrophone = requestMicrophone
        self.micMode = MicMode(rawValue: defaults.string(forKey: "voiceMicMode") ?? "") ?? .continuous
        // Only check presence here: reading the key itself may ask for the Keychain password.
        self.keys = Set(secrets.filter { $0.value.exists() }.keys)
        self.audio.onPlaybackIdle = { [weak self] in self?.playbackIdle() }
    }

    /// The running session's provider, else the picked model's.
    var provider: VoiceProvider { active?.provider ?? VoiceProvider(model: model()) }

    // MARK: API keys

    func saveAPIKey(_ key: String, for provider: VoiceProvider) throws {
        guard let store = secrets[provider] else { return }
        try store.save(key)
        if store.exists() { keys.insert(provider) }
        if !state.isActive { problem = nil }
    }

    func deleteAPIKey(for provider: VoiceProvider) {
        if active?.provider == provider { stop() }
        secrets[provider]?.delete()
        keys.remove(provider)
        if !state.isActive { problem = nil }
    }

    // MARK: Lifecycle

    func start() async {
        guard !wantsRunning else { return }
        let model = model()
        let provider = VoiceProvider(model: model)
        guard let key = secrets[provider]?.load() else {
            fail(provider.noKeyReason)
            return
        }
        keys.insert(provider)
        onStart()
        guard await requestMicrophone() else {
            fail(String(localized: "No microphone access: allow it in System Settings → Privacy & Security → Microphone"))
            return
        }
        guard !wantsRunning else { return }
        wantsRunning = true
        active = (provider, model, key)
        problem = nil
        reconnectAttempt = 0
        voiceLog.notice("start: \(model, privacy: .public), mic mode \(self.micMode.rawValue, privacy: .public)")
        wire = provider.makeWire()
        startAudio()
        guard wantsRunning else { return }
        await connect()
    }

    func stop() {
        wantsRunning = false
        active = nil
        connection += 1
        if let transport, sessionReady {
            let close = wire.close()
            Task.detached { try? await transport.send(close) ; try? await Task.sleep(for: .milliseconds(300)); transport.close() }
        } else {
            transport?.close()
        }
        transport = nil
        sessionReady = false
        receiveTask?.cancel()
        receiveTask = nil
        audioContinuation?.finish()
        audioContinuation = nil
        audioTask?.cancel()
        audioTask = nil
        audio.stop()
        pendingSays = []
        assembler.reset()
        caption = ""
        state = .off
    }

    private func fail(_ reason: String) {
        voiceLog.error("failed: \(reason, privacy: .public)")
        stop()
        problem = reason
        state = .error
    }

    private func startAudio() {
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(50))
        audioContinuation = continuation
        audio.onInput = { data in continuation.yield(data) }
        do {
            try audio.start(inputSampleRate: wire.inputSampleRate)
        } catch {
            fail(String(localized: "Couldn't turn on the microphone: \(error.localizedDescription)"))
            return
        }
        audioTask = Task { [weak self] in
            for await chunk in stream {
                guard let self else { return }
                await self.forward(chunk)
            }
        }
    }

    /// Microphone → the model, in order. Push-to-talk sends silence while the key is up: the stream stays continuous.
    private func forward(_ chunk: Data) async {
        guard sessionReady, let transport else { return }
        let open = micMode == .continuous || isTalkHeld
        logLevel(chunk, open: open)
        let message = wire.inputAudio(open ? chunk : Data(count: chunk.count))
        try? await transport.send(message)
    }

    @ObservationIgnored private var levelChunks = 0
    @ObservationIgnored private var levelPeak: Int16 = 0

    /// Every ~5 s: the loudest sample sent, so a dead or muted microphone shows up in the log.
    private func logLevel(_ chunk: Data, open: Bool) {
        chunk.withUnsafeBytes { raw in
            for i in stride(from: 0, to: raw.count - 1, by: 2) {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: Int16.self))
                levelPeak = max(levelPeak, sample == .min ? .max : abs(sample))
            }
        }
        levelChunks += 1
        guard levelChunks >= 50 else { return }
        voiceLog.debug("mic peak \(Int(self.levelPeak) * 100 / Int(Int16.max))% (\(open ? "open" : "muted", privacy: .public))")
        levelChunks = 0
        levelPeak = 0
    }

    private func connect() async {
        guard let active else { return }
        connection += 1
        let current = connection
        sessionReady = false
        state = reconnectAttempt > 0 ? .reconnecting : .connecting
        wire = active.provider.makeWire()
        let transport = makeTransport(active.provider, active.apiKey)
        self.transport = transport
        let instructions = delegate?.voiceSessionInstructions() ?? VoicePrompt.instructions(projects: [], tasks: [:])
        do {
            try await transport.connect()
            try await transport.send(wire.sessionStart(instructions: instructions, model: active.model))
        } catch {
            connectionFailed(error, connection: current)
            return
        }
        guard current == connection else { return }
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                let text: String
                do { text = try await transport.receive() } catch {
                    self?.connectionFailed(error, connection: current)
                    return
                }
                self?.received(text, connection: current)
            }
        }
    }

    private func received(_ text: String, connection current: Int) {
        guard current == connection else { return }
        for event in wire.decode(text) { handle(event, connection: current) }
    }

    private func connectionFailed(_ error: Error, connection current: Int) {
        guard current == connection else { return }
        if let refused = error as? LiveKeyRefused {
            fail(String(localized: "\(provider.displayName) refused the API key (HTTP \(refused.status)): replace it in the voice settings"))
        } else {
            connectionLost(error.localizedDescription)
        }
    }

    private func connectionLost(_ reason: String) {
        voiceLog.error("connection lost: \(reason, privacy: .public)")
        sessionReady = false
        transport?.close()
        transport = nil
        audio.flush()
        guard wantsRunning else { return }
        guard reconnectAttempt < reconnectDelays.count else {
            fail(String(localized: "No connection to \(provider.displayName) (\(reason)). Text commands still work"))
            return
        }
        let delay = reconnectDelays[reconnectAttempt]
        reconnectAttempt += 1
        state = .reconnecting
        problem = String(localized: "Reconnecting: \(reason)")
        connection += 1
        let current = connection
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.wantsRunning, current == self.connection else { return }
            await self.connect()
        }
    }

    // MARK: Server events

    func handle(_ event: LiveServerEvent, connection current: Int) {
        guard current == connection else { return }
        switch event {
        case .started:
            voiceLog.notice("session started")
            sessionReady = true
            reconnectAttempt = 0
            problem = nil
            assembler.reset()
            state = audio.isPlaying ? .speaking : .listening
            let pending = pendingSays
            pendingSays = []
            for text in pending { send(.say, text, delegationId: nil) }
            delegate?.voiceSessionDidStart()

        case .inputTranscript(let fragment):
            voiceLog.notice("heard: \(fragment.text, privacy: .public)")
            lastHeard = .now
            isSpeechLogged = false
            assembler.add(fragment)
            // The user talks over the model: stop local playback now, the model yields on its side.
            if !wire.signalsInterruption { interrupt() }

        case .interrupted:
            interrupt()

        case .outputTranscript(let fragment):
            voiceLog.debug("model: \(fragment.text, privacy: .public)")
            if let mutedUntil, mutedUntil > Date() { return }
            logSpeechStart()
            delegate?.voiceSessionIsSpeaking()
            caption = (caption + fragment.text).suffix(240).trimmingCharacters(in: .whitespaces)
            scheduleCaptionClear()

        case .outputAudio(let pcm):
            if let mutedUntil, mutedUntil > Date() { return }
            mutedUntil = nil
            audio.play(pcm)
            if state.isActive { state = .speaking }

        case .delegationCreated(let id, let offsetMs):
            voiceLog.notice("delegation \(id, privacy: .public) at \(offsetMs) ms")
            let grace = transcriptGrace
            Task { [weak self] in
                try? await Task.sleep(for: grace)
                guard let self, current == self.connection else { return }
                let transcript = self.assembler.take(before: offsetMs + 1)
                voiceLog.notice("delegated words: \(transcript, privacy: .public)")
                self.delegate?.voiceSession(didDelegate: id, transcript: transcript)
            }

        case .delegated(let id, let words):
            voiceLog.notice("delegated words: \(words, privacy: .public)")
            delegate?.voiceSession(didDelegate: id, transcript: words)

        case .appended, .other:
            break

        case .error(let error):
            voiceLog.error("server error \(error.code ?? "-", privacy: .public): \(error.message, privacy: .public)")
            let message = "\(provider.displayName): \(error.message)"
            if Self.isFatal(error, sessionReady: sessionReady) {
                fail(message)
            } else if sessionReady {
                // Rejected commands don't end the session; keep the latest message for the settings screen.
                problem = message
            } else {
                connectionLost(error.message)
            }

        case .closed(let reason):
            voiceLog.notice("session closed: \(reason ?? "-", privacy: .public)")
            sessionReady = false
            // Session expired or was closed by the server: start a fresh one if voice is still on.
            if wantsRunning { connectionLost(reason ?? String(localized: "the session was closed")) }
        }
    }

    /// Errors that a new connection would only repeat. Before the session is up, a rejected request is one too: the
    /// key, the model or the settings are wrong.
    private static func isFatal(_ error: LiveError, sessionReady: Bool) -> Bool {
        let code = (error.code ?? "").lowercased()
        let always = ["invalid_api_key", "authentication", "insufficient_quota", "model_not_found"]
        let atStart = ["invalid", "not_found", "permission", "unauthenticated"]
        return (sessionReady ? always : always + atStart).contains { code.contains($0) }
    }

    @ObservationIgnored private var lastHeard: ContinuousClock.Instant?
    @ObservationIgnored private var lastSay: ContinuousClock.Instant?

    @ObservationIgnored private var isSpeechLogged = true

    /// Where the wait went: the first words of the voice after the user's last ones and after the app's last text.
    private func logSpeechStart() {
        guard !isSpeechLogged else { return }
        isSpeechLogged = true
        func since(_ moment: ContinuousClock.Instant?) -> String {
            moment.map { "\(Int((ContinuousClock.now - $0) / .milliseconds(1))) ms" } ?? "-"
        }
        voiceLog.notice("speech starts: \(since(self.lastHeard), privacy: .public) after the user's words, \(since(self.lastSay), privacy: .public) after the app's")
    }

    private func interrupt() {
        guard audio.isPlaying else { return }
        audio.flush()
        state = .interrupted
    }

    private func playbackIdle() {
        if state == .speaking || state == .interrupted { state = sessionReady ? .listening : state }
    }

    private func scheduleCaptionClear() {
        captionClear?.cancel()
        captionClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.caption = ""
        }
    }

    // MARK: Talking to the model

    func stopSpeaking() {
        audio.flush()
        caption = ""
        mutedUntil = Date().addingTimeInterval(1.5)
        if state == .speaking || state == .interrupted { state = .listening }
        send(.hush, VoiceEvent(.userSilenced).json, delegationId: nil)
    }

    func say(_ text: String, delegationId: String?) {
        mutedUntil = nil
        voiceLog.notice("say: \(text, privacy: .public)")
        lastSay = .now
        isSpeechLogged = false
        guard sessionReady else {
            if wantsRunning { pendingSays = Array((pendingSays + [text]).suffix(5)) }
            return
        }
        send(.say, text, delegationId: delegationId)
    }

    func note(_ text: String, delegationId: String?) {
        send(.note, text, delegationId: delegationId)
    }

    private func send(_ kind: VoiceContext, _ text: String, delegationId: String?) {
        guard sessionReady, let transport, !text.isEmpty else { return }
        let message = wire.context(kind, text, delegationId: delegationId)
        Task { try? await transport.send(message) }
    }

    // MARK: Microphone permission

    nonisolated static func requestSystemMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}
