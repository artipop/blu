import Foundation

/// Who runs the spoken conversation (D48). The provider follows from the voice model picked in Settings ▸ Models.
nonisolated enum VoiceProvider: String, CaseIterable, Sendable, Identifiable {
    case openai
    case gemini

    var id: String { rawValue }

    /// The provider that serves a voice model.
    init(model: String) {
        self = GeminiModelProvider.supports(model, .liveVoice) ? .gemini : .openai
    }

    /// The voice product, as errors name it.
    var displayName: String {
        switch self {
        case .openai: "GPT-Live"
        case .gemini: "Gemini Live"
        }
    }

    var noKeyReason: String {
        switch self {
        case .openai: String(localized: "No OpenAI key: add it in the voice settings")
        case .gemini: String(localized: "No Gemini key: add it in the voice settings")
        }
    }

    /// A fresh one for every connection: it carries the connection's state.
    func makeWire() -> any VoiceWire {
        switch self {
        case .openai: GPTLiveWire()
        case .gemini: GeminiLiveWire()
        }
    }

    func makeTransport(apiKey: String) -> any LiveTransport {
        switch self {
        case .openai: URLSessionLiveTransport(url: LiveProtocol.url, headers: ["Authorization": "Bearer \(apiKey)"])
        case .gemini: URLSessionLiveTransport(url: GeminiLiveProtocol.url, headers: GeminiLiveProtocol.headers(apiKey: apiKey))
        }
    }
}

/// How the app's text reaches the voice model.
nonisolated enum VoiceContext: String, Sendable {
    /// Spoken (paraphrased) by the model.
    case say
    /// A silent fact for later replies.
    case note
    /// The user silenced the voice: not spoken, takes effect now.
    case hush
}

/// What differs between voice providers: the messages on the socket and what they mean. One value per connection;
/// the session (`LiveVoiceSession`) owns everything else: audio, states, reconnects.
nonisolated protocol VoiceWire: Sendable {
    /// Microphone audio goes out as mono PCM16 at this rate; speech comes back at `LiveProtocol.sampleRate`.
    var inputSampleRate: Double { get }
    /// The provider says when the user talks over the model (`.interrupted`). Otherwise the user's transcript is the sign.
    var signalsInterruption: Bool { get }

    func sessionStart(instructions: String, model: String) -> String
    func inputAudio(_ pcm: Data) -> String
    /// `delegationId` ties the text to a request of this connection; an unknown one is general context.
    mutating func context(_ kind: VoiceContext, _ text: String, delegationId: String?) -> String
    func close() -> String
    mutating func decode(_ text: String) -> [LiveServerEvent]
}

/// GPT-Live with client delegation (`LiveProtocol`).
nonisolated struct GPTLiveWire: VoiceWire {
    private var knownDelegations: Set<String> = []
    private var eventCounter = 0

    var inputSampleRate: Double { LiveProtocol.sampleRate }
    var signalsInterruption: Bool { false }

    func sessionStart(instructions: String, model: String) -> String {
        LiveProtocol.sessionStart(instructions: instructions, model: model)
    }

    func inputAudio(_ pcm: Data) -> String { LiveProtocol.inputAudio(pcm) }

    mutating func context(_ kind: VoiceContext, _ text: String, delegationId: String?) -> String {
        let append: LiveProtocol.ContextKind = switch kind {
        case .say: .commentary
        case .note: .thinking
        case .hush: .instructions
        }
        // A delegation id from an older connection would be rejected: send it as general context instead.
        let id = delegationId.flatMap { knownDelegations.contains($0) ? $0 : nil }
        eventCounter += 1
        return LiveProtocol.append(append, content: text, delegationId: id,
                                   eventId: "blu_\(append.rawValue)_\(eventCounter)")
    }

    func close() -> String { LiveProtocol.close() }

    mutating func decode(_ text: String) -> [LiveServerEvent] {
        guard let event = LiveProtocol.decode(text) else { return [] }
        if case .delegationCreated(let id, _) = event { knownDelegations.insert(id) }
        return [event]
    }
}
