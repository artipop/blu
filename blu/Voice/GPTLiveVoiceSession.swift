import AVFoundation
import Foundation
import Observation
import os

/// `log stream --predicate 'subsystem BEGINSWITH "org.deffun.blu"'` to watch the voice session.
let voiceLog = Logger(subsystem: AppIdentity.logSubsystem, category: "voice")

/// GPT-Live 1 with client delegation: the model holds the spoken conversation, the app does the work.
///
/// - Every request the model delegates is matched with the user's transcript and handed to the delegate
///   (`AppModel`), which routes it exactly like a typed command. Answers go back as `commentary` (spoken).
/// - The voice state is independent from tasks: a dropped connection reconnects with backoff and never touches
///   agent work. Text commands keep working whatever happens here.
/// - Barge-in: when the user starts talking over the model, queued speech is dropped locally at once.
@MainActor
@Observable
final class GPTLiveVoiceSession: VoiceSession {
    private(set) var state: VoiceState = .off
    private(set) var unavailableReason: String?
    /// What the model is saying right now (for captions).
    private(set) var caption = ""
    private(set) var hasAPIKey: Bool
    var micMode: MicMode {
        didSet { defaults.set(micMode.rawValue, forKey: "voiceMicMode") }
    }
    /// Push-to-talk key is held (only matters in `.pushToTalk`).
    var isTalkHeld = false

    @ObservationIgnored weak var delegate: VoiceSessionDelegate?
    /// The session model, read on every connect (Settings ▸ Models, D40): a new pick applies on the next connect.
    @ObservationIgnored var model: () -> String = { LiveProtocol.defaultModel }

    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let makeTransport: (String) -> LiveTransport
    @ObservationIgnored private let audio: VoiceAudio
    @ObservationIgnored private let requestMicrophone: () async -> Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var transport: LiveTransport?
    @ObservationIgnored private var receiveTask: Task<Void, Never>?
    @ObservationIgnored private var audioTask: Task<Void, Never>?
    @ObservationIgnored private var audioContinuation: AsyncStream<Data>.Continuation?
    @ObservationIgnored private var wantsRunning = false
    /// Read once per start: reconnects must not ask for the Keychain again.
    @ObservationIgnored private var apiKey: String?
    @ObservationIgnored private var sessionReady = false
    /// What `say` got while (re)connecting: spoken once the session is up instead of being dropped.
    @ObservationIgnored private var pendingSays: [String] = []
    @ObservationIgnored private var assembler = LiveTranscriptAssembler()
    @ObservationIgnored private var knownDelegations: Set<String> = []
    @ObservationIgnored private var reconnectAttempt = 0
    @ObservationIgnored private var connection = 0
    /// After "be quiet": drop model audio until this moment (or until the app says something).
    @ObservationIgnored private var mutedUntil: Date?
    @ObservationIgnored private var captionClear: Task<Void, Never>?
    @ObservationIgnored private var eventCounter = 0

    /// Delay before handing a delegation over, so trailing transcript fragments of the same words arrive.
    @ObservationIgnored var transcriptGrace: Duration = .milliseconds(250)
    @ObservationIgnored var reconnectDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]

    init(secrets: SecretStore = KeychainSecretStore(),
         audio: VoiceAudio? = nil,
         defaults: UserDefaults = .standard,
         makeTransport: @escaping (String) -> LiveTransport = { URLSessionLiveTransport(apiKey: $0) },
         requestMicrophone: @escaping () async -> Bool = GPTLiveVoiceSession.requestSystemMicrophone) {
        self.secrets = secrets
        self.audio = audio ?? EngineVoiceAudio()
        self.defaults = defaults
        self.makeTransport = makeTransport
        self.requestMicrophone = requestMicrophone
        self.micMode = MicMode(rawValue: defaults.string(forKey: "voiceMicMode") ?? "") ?? .continuous
        // Only check presence here: reading the key itself may ask for the Keychain password.
        self.hasAPIKey = secrets.exists()
        if !hasAPIKey { unavailableReason = Self.noKeyReason }
        self.audio.onPlaybackIdle = { [weak self] in self?.playbackIdle() }
    }

    static var noKeyReason: String { String(localized: "No OpenAI key: add it in the voice settings") }

    // MARK: API key

    func saveAPIKey(_ key: String) throws {
        try secrets.save(key)
        hasAPIKey = secrets.exists()
        if hasAPIKey, state == .off || state == .error { unavailableReason = nil }
    }

    func deleteAPIKey() {
        stop()
        secrets.delete()
        hasAPIKey = false
        unavailableReason = Self.noKeyReason
    }

    // MARK: Lifecycle

    func start() async {
        guard !wantsRunning else { return }
        guard let key = secrets.load() else {
            fail(Self.noKeyReason)
            return
        }
        hasAPIKey = true
        apiKey = key
        guard await requestMicrophone() else {
            fail(String(localized: "No microphone access: allow it in System Settings → Privacy & Security → Microphone"))
            return
        }
        wantsRunning = true
        unavailableReason = nil
        voiceLog.notice("start: mic mode \(self.micMode.rawValue, privacy: .public)")
        startAudio()
        guard wantsRunning else { return }
        await connect(apiKey: key)
    }

    func stop() {
        wantsRunning = false
        apiKey = nil
        connection += 1
        if let transport, sessionReady {
            let close = LiveProtocol.close()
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
        knownDelegations = []
        pendingSays = []
        assembler.reset()
        caption = ""
        state = .off
    }

    private func fail(_ reason: String) {
        voiceLog.error("failed: \(reason, privacy: .public)")
        stop()
        unavailableReason = reason
        state = .error
    }

    private func startAudio() {
        let (stream, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(50))
        audioContinuation = continuation
        audio.onInput = { data in continuation.yield(data) }
        do {
            try audio.start()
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

    /// Microphone → GPT-Live, in order. Push-to-talk sends silence while the key is up: the stream stays continuous.
    private func forward(_ chunk: Data) async {
        guard sessionReady, let transport else { return }
        let open = micMode == .continuous || isTalkHeld
        logLevel(chunk, open: open)
        let message = LiveProtocol.inputAudio(open ? chunk : Data(count: chunk.count))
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

    private func connect(apiKey: String) async {
        connection += 1
        let current = connection
        sessionReady = false
        state = reconnectAttempt > 0 ? .reconnecting : .connecting
        let transport = makeTransport(apiKey)
        self.transport = transport
        let instructions = delegate?.voiceSessionInstructions() ?? VoicePrompt.instructions(projects: [], tasks: [:])
        do {
            try await transport.connect()
            try await transport.send(LiveProtocol.sessionStart(instructions: instructions, model: model()))
        } catch {
            guard current == connection else { return }
            connectionLost(error.localizedDescription)
            return
        }
        guard current == connection else { return }
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                let text: String
                do { text = try await transport.receive() } catch {
                    self?.receiveFailed(error, connection: current)
                    return
                }
                guard let event = LiveProtocol.decode(text) else { continue }
                self?.handle(event, connection: current)
            }
        }
    }

    private func receiveFailed(_ error: Error, connection current: Int) {
        guard current == connection else { return }
        connectionLost(error.localizedDescription)
    }

    private func connectionLost(_ reason: String) {
        voiceLog.error("connection lost: \(reason, privacy: .public)")
        sessionReady = false
        transport?.close()
        transport = nil
        audio.flush()
        guard wantsRunning else { return }
        guard reconnectAttempt < reconnectDelays.count else {
            fail(String(localized: "No connection to GPT-Live (\(reason)). Text commands still work"))
            return
        }
        let delay = reconnectDelays[reconnectAttempt]
        reconnectAttempt += 1
        state = .reconnecting
        unavailableReason = String(localized: "Reconnecting: \(reason)")
        connection += 1
        let current = connection
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.wantsRunning, current == self.connection, let key = self.apiKey else { return }
            await self.connect(apiKey: key)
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
            unavailableReason = nil
            knownDelegations = []
            assembler.reset()
            state = audio.isPlaying ? .speaking : .listening
            let pending = pendingSays
            pendingSays = []
            for text in pending { send(.commentary, text, delegationId: nil) }
            delegate?.voiceSessionDidStart()

        case .inputTranscript(let fragment):
            voiceLog.notice("heard: \(fragment.text, privacy: .public)")
            assembler.add(fragment)
            // The user talks over the model: stop local playback now, the model yields on its side.
            if audio.isPlaying {
                audio.flush()
                state = .interrupted
            }

        case .outputTranscript(let fragment):
            voiceLog.debug("model: \(fragment.text, privacy: .public)")
            if let mutedUntil, mutedUntil > Date() { return }
            caption = (caption + fragment.text).suffix(240).trimmingCharacters(in: .whitespaces)
            scheduleCaptionClear()

        case .outputAudio(let pcm):
            if let mutedUntil, mutedUntil > Date() { return }
            mutedUntil = nil
            audio.play(pcm)
            if state.isActive { state = .speaking }

        case .delegationCreated(let id, let offsetMs):
            voiceLog.notice("delegation \(id, privacy: .public) at \(offsetMs) ms")
            knownDelegations.insert(id)
            let grace = transcriptGrace
            Task { [weak self] in
                try? await Task.sleep(for: grace)
                guard let self, current == self.connection else { return }
                let transcript = self.assembler.take(before: offsetMs + 1)
                voiceLog.notice("delegated words: \(transcript, privacy: .public)")
                self.delegate?.voiceSession(didDelegate: id, transcript: transcript)
            }

        case .appended, .other:
            break

        case .error(let error):
            voiceLog.error("server error \(error.code ?? "-", privacy: .public): \(error.message, privacy: .public)")
            // Rejected commands don't end the session; keep the latest message for the settings screen.
            unavailableReason = "GPT-Live: \(error.message)"
            if Self.isFatal(error) { fail("GPT-Live: \(error.message)") }

        case .closed(let reason):
            voiceLog.notice("session closed: \(reason ?? "-", privacy: .public)")
            sessionReady = false
            // Session expired or was closed by the server: start a fresh one if voice is still on.
            if wantsRunning { connectionLost(reason ?? String(localized: "the session was closed")) }
        }
    }

    private static func isFatal(_ error: LiveError) -> Bool {
        let code = (error.code ?? "").lowercased()
        return code.contains("invalid_api_key") || code.contains("authentication") || code.contains("insufficient_quota")
            || code.contains("model_not_found")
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
        send(.instructions, VoiceEvent(.userSilenced).json, delegationId: nil)
    }

    func say(_ text: String, delegationId: String?) {
        mutedUntil = nil
        voiceLog.notice("say: \(text, privacy: .public)")
        guard sessionReady else {
            if wantsRunning { pendingSays = Array((pendingSays + [text]).suffix(5)) }
            return
        }
        send(.commentary, text, delegationId: delegationId)
    }

    func note(_ text: String, delegationId: String?) {
        send(.thinking, text, delegationId: delegationId)
    }

    private func send(_ kind: LiveProtocol.ContextKind, _ text: String, delegationId: String?) {
        guard sessionReady, let transport, !text.isEmpty else { return }
        // A delegation id from an older connection would be rejected: send it as general context instead.
        let id = delegationId.flatMap { knownDelegations.contains($0) ? $0 : nil }
        eventCounter += 1
        let message = LiveProtocol.append(kind, content: text, delegationId: id, eventId: "blu_\(kind.rawValue)_\(eventCounter)")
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
