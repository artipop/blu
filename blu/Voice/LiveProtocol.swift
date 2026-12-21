import Foundation

/// What a voice provider's socket tells the session (`VoiceWire`). Only what this app uses; everything else is `.other`.
nonisolated enum LiveServerEvent: Equatable, Sendable {
    case started(sessionId: String)
    case inputTranscript(LiveTranscriptFragment)
    case outputTranscript(LiveTranscriptFragment)
    case outputAudio(Data)
    /// A request without its text (GPT-Live): the words are the user's transcript before `offsetMs`.
    case delegationCreated(id: String, offsetMs: Int)
    /// A request with its words (a function call of the model).
    case delegated(id: String, words: String)
    /// The user talks over the model, which has stopped.
    case interrupted
    /// `session.{commentary,thinking,instructions}.appended`: context accepted.
    case appended(clientEventId: String?)
    case closed(reason: String?)
    case error(LiveError)
    case other(type: String)
}

nonisolated struct LiveTranscriptFragment: Equatable, Sendable {
    var text: String
    var startMs: Int
    var endMs: Int
}

nonisolated struct LiveError: Equatable, Sendable {
    var code: String?
    var message: String
    var clientEventId: String?
}

/// Wire format of the GPT-Live primary WebSocket. Pure encode/decode, no I/O.
nonisolated enum LiveProtocol {
    static let url = URL(string: "wss://api.openai.com/v1/live/sessions")!
    /// The model is picked in Settings ▸ Models (D40); this one is used when nothing else is known.
    static let defaultModel = OpenAIModelProvider.fallbackVoiceModel
    static let sampleRate = 24_000.0
    /// One context append is limited to 500 tokens; keep text well below that.
    static let maxAppendCharacters = 1_200

    // MARK: Decode

    static func decode(_ text: String) -> LiveServerEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "session.started":
            let session = object["session"] as? [String: Any]
            return .started(sessionId: session?["id"] as? String ?? "")
        case "session.input_transcript.delta":
            return fragment(object).map(LiveServerEvent.inputTranscript)
        case "session.output_transcript.delta":
            return fragment(object).map(LiveServerEvent.outputTranscript)
        case "session.output_audio.delta":
            guard let delta = object["delta"] as? String, let data = Data(base64Encoded: delta) else { return nil }
            return .outputAudio(data)
        case "session.delegation.created":
            guard let delegation = object["delegation"] as? [String: Any], let id = delegation["id"] as? String
            else { return nil }
            return .delegationCreated(id: id, offsetMs: int(object["offset_ms"]) ?? 0)
        case "session.commentary.appended", "session.thinking.appended", "session.instructions.appended":
            return .appended(clientEventId: object["client_event_id"] as? String)
        case "session.closed":
            return .closed(reason: object["reason"] as? String)
        case "error":
            let error = object["error"] as? [String: Any] ?? object
            return .error(LiveError(code: error["code"] as? String ?? error["type"] as? String,
                                    message: error["message"] as? String ?? String(localized: "Unknown GPT-Live error"),
                                    clientEventId: error["client_event_id"] as? String
                                        ?? object["client_event_id"] as? String))
        default:
            return .other(type: type)
        }
    }

    private static func fragment(_ object: [String: Any]) -> LiveTranscriptFragment? {
        guard let delta = object["delta"] as? String else { return nil }
        return LiveTranscriptFragment(text: delta, startMs: int(object["start_ms"]) ?? 0,
                                      endMs: int(object["end_ms"]) ?? 0)
    }

    private static func int(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? Double).map { Int($0) } ?? (value as? NSNumber)?.intValue
    }

    // MARK: Encode

    static func sessionStart(instructions: String, model: String = defaultModel, voice: String = "marin",
                             eventId: String = "start") -> String {
        encode([
            "type": "session.start",
            "event_id": eventId,
            "session": [
                "model": model,
                "instructions": instructions,
                "audio": [
                    "format": ["type": "audio/pcm", "rate": Int(sampleRate)],
                    "output": ["voice": voice],
                ],
                // Our quickest answer, to a mere call, takes about 0.7 s (0.25 s for trailing words, 0.45 s for the
                // decision): give it the chance to replace the model's own "one moment". The API allows up to 800 ms.
                "delegation": ["type": "client", "acknowledgement_delay_ms": 800],
            ] as [String: Any],
        ])
    }

    static func inputAudio(_ pcm: Data) -> String {
        encode(["type": "session.input_audio.append", "audio": pcm.base64EncodedString()])
    }

    nonisolated enum ContextKind: String, Sendable {
        /// Spoken (paraphrased) by the model.
        case commentary
        /// Silent fact for later replies.
        case thinking
        /// Directions for the live session; may interrupt current speech.
        case instructions
    }

    static func append(_ kind: ContextKind, content: String, delegationId: String?, eventId: String) -> String {
        encode([
            "type": "session.\(kind.rawValue).append",
            "event_id": eventId,
            "delegation_id": delegationId ?? NSNull(),
            "content": clip(content),
        ])
    }

    static func close() -> String { encode(["type": "session.close"]) }

    static func clip(_ text: String) -> String {
        text.count <= maxAppendCharacters ? text : String(text.prefix(maxAppendCharacters - 1)) + "…"
    }

    private static func encode(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Collects the user's transcript fragments and hands out the words that belong to a delegation.
/// GPT-Live sends no "turn finished" event and the delegation carries no text: the request is everything the
/// user said before the delegation's `offset_ms` that no earlier delegation took.
nonisolated struct LiveTranscriptAssembler: Sendable {
    private var fragments: [LiveTranscriptFragment] = []

    mutating func add(_ fragment: LiveTranscriptFragment) {
        fragments.append(fragment)
        // Bound memory if the model never delegates.
        if fragments.count > 400 { fragments.removeFirst(fragments.count - 400) }
    }

    /// The last utterance spoken before `offsetMs`: fragments joined back to the first pause longer than
    /// `pauseMs`. Everything before `offsetMs` leaves the buffer, so earlier chatter the model did not delegate
    /// never ends up in a command.
    mutating func take(before offsetMs: Int, pauseMs: Int = 2000) -> String {
        let taken = fragments.filter { $0.startMs < offsetMs }.sorted { $0.startMs < $1.startMs }
        fragments.removeAll { $0.startMs < offsetMs }
        var utterance: [LiveTranscriptFragment] = []
        for fragment in taken.reversed() {
            if let next = utterance.first, next.startMs - max(fragment.endMs, fragment.startMs) > pauseMs { break }
            utterance.insert(fragment, at: 0)
        }
        return utterance.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func reset() { fragments = [] }
}
