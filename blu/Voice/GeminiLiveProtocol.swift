import Foundation

/// Wire format of Gemini's Live Interactions API over WebSocket
/// (https://ai.google.dev/gemini-api/docs/live-api/live-interactions). Pure encode, no I/O.
nonisolated enum GeminiLiveProtocol {
    static let url = URL(string: "wss://generativelanguage.googleapis.com/v1beta/interactions/live")!
    /// The API revision the messages here follow; Google's SDK pins the same one.
    static let revision = "2026-05-20"
    static let inputSampleRate = 16_000.0
    /// The function that stands for delegation: GPT-Live has delegation built in, Gemini calls a tool. When and how
    /// to call it is a rule of the voice prompt (`voice.md`).
    static let delegateFunction = "delegate_to_app"
    static let delegateArgument = "words"

    static func headers(apiKey: String) -> [String: String] {
        ["x-goog-api-key": apiKey, "api-revision": revision]
    }

    /// How a text turn is delivered while the session runs.
    nonisolated enum InputMode: String, Sendable {
        /// Answered after what the model is doing now.
        case queue
        /// Kept as context, no answer.
        case silent
    }

    /// `thinking_level` is left out: the fastest mode, enough for a dispatcher that only hands words over.
    static func create(instructions: String, model: String) -> String {
        encode([
            "event_type": "interaction.create",
            "model": model,
            "store": false,
            "system_instruction": instructions,
            "tools": [[
                "type": "function",
                "name": delegateFunction,
                "description": "Hands a request of the user over to the app.",
                "parameters": [
                    "type": "object",
                    "properties": [delegateArgument: ["type": "string", "description": "The user's words, verbatim."]],
                    "required": [delegateArgument],
                ] as [String: Any],
            ] as [String: Any]],
            "generation_config": [
                "audio_config": ["input_stream": "audio/pcm;rate=\(Int(inputSampleRate))", "vad_mode": "auto"],
            ],
        ])
    }

    static func inputAudio(_ pcm: Data) -> String {
        encode(["event_type": "input.audio.append", "data": pcm.base64EncodedString()])
    }

    static func input(_ text: String, mode: InputMode) -> String {
        encode(["event_type": "input", "mode": mode.rawValue, "content": [["type": "text", "text": text]]])
    }

    /// The app's texts are JSON events: the result is the object itself, anything else goes as a string.
    static func functionResult(_ text: String, callId: String) -> String {
        let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        return encode(["event_type": "function_result", "call_id": callId, "name": delegateFunction, "is_error": false,
                       "result": object ?? text])
    }

    /// Ends the interaction at once, speech included.
    static func cancel() -> String { encode(["event_type": "interaction.cancel"]) }

    private static func encode(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Gemini Live with a function call in place of delegation. A call takes one result, so the first answer to a
/// request is the function's result and everything later about it (the task's outcome) is a text turn.
nonisolated struct GeminiLiveWire: VoiceWire {
    /// Calls still waiting for their result.
    private var openCalls: Set<String> = []
    /// Who speaks in each running transcript.
    private var transcriptIsUser: [String: Bool] = [:]

    var inputSampleRate: Double { GeminiLiveProtocol.inputSampleRate }
    /// The user's transcript may trail behind the model's answer to it, so it is no sign of an interruption.
    var signalsInterruption: Bool { true }

    func sessionStart(instructions: String, model: String) -> String {
        GeminiLiveProtocol.create(instructions: instructions, model: model)
    }

    func inputAudio(_ pcm: Data) -> String { GeminiLiveProtocol.inputAudio(pcm) }

    mutating func context(_ kind: VoiceContext, _ text: String, delegationId: String?) -> String {
        if let delegationId, openCalls.remove(delegationId) != nil {
            return GeminiLiveProtocol.functionResult(text, callId: delegationId)
        }
        return GeminiLiveProtocol.input(text, mode: kind == .say ? .queue : .silent)
    }

    func close() -> String { GeminiLiveProtocol.cancel() }

    /// A message is one event or `{"events": […]}`.
    mutating func decode(_ text: String) -> [LiveServerEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [] }
        let events = object["events"] as? [[String: Any]] ?? [object]
        return events.compactMap { event($0) }
    }

    private mutating func event(_ object: [String: Any]) -> LiveServerEvent? {
        guard let type = object["event_type"] as? String else { return nil }
        switch type {
        case "interaction.created":
            return .started(sessionId: object["interaction_id"] as? String ?? "")
        case "output.audio.append":
            guard let data = (object["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return nil }
            return .outputAudio(data)
        case "output.transcript.start":
            guard let id = object["transcript_id"] as? String else { return nil }
            transcriptIsUser[id] = object["source"] as? String == "user"
            return .other(type: type)
        case "output.transcript.delta":
            // An interim fragment is a guess that a final one replaces.
            guard object["transcription_type"] as? String != "interim", let text = object["text"] as? String, !text.isEmpty
            else { return .other(type: type) }
            let fragment = LiveTranscriptFragment(text: text, startMs: 0, endMs: 0)
            let isUser = (object["transcript_id"] as? String).flatMap { transcriptIsUser[$0] } ?? false
            return isUser ? .inputTranscript(fragment) : .outputTranscript(fragment)
        case "output.transcript.stop":
            if let id = object["transcript_id"] as? String { transcriptIsUser[id] = nil }
            return .other(type: type)
        case "output.interrupted":
            return .interrupted
        case "function_call":
            guard object["name"] as? String == GeminiLiveProtocol.delegateFunction,
                  let id = object["call_id"] as? String else { return .other(type: type) }
            openCalls.insert(id)
            let words = (object["arguments"] as? [String: Any])?[GeminiLiveProtocol.delegateArgument] as? String
            return .delegated(id: id, words: words ?? "")
        case "interaction.completed", "interaction.cancelled":
            return .closed(reason: nil)
        case "interaction.status_update":
            let status = object["status"] as? String ?? ""
            return ["failed", "incomplete", "budget_exceeded"].contains(status) ? .closed(reason: status) : .other(type: type)
        case "error":
            let error = object["error"] as? [String: Any] ?? [:]
            return .error(LiveError(code: error["code"] as? String ?? (error["code"] as? Int).map(String.init),
                                    message: error["message"] as? String ?? String(localized: "Unknown Gemini Live error"),
                                    clientEventId: nil))
        default:
            // `interaction.requires_reconnection` too: the server closes the socket next, and the session starts afresh.
            return .other(type: type)
        }
    }
}
