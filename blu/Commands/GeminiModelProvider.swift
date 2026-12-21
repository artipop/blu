import Foundation

/// Gemini's models for the voice (D48): `GET /v1beta/models` with the user's key. Optional: without a key nothing is
/// listed, and "automatic" never means a Gemini model.
nonisolated struct GeminiModelProvider: ModelProvider {
    var secrets: any SecretStore
    var session: URLSession = .shared
    var endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")!
    var timeout: TimeInterval = 15

    var id: String { "gemini" }
    var isConfigured: Bool { secrets.exists() }

    static let preferredVoiceModels = ["gemini-live-1"]

    func preferred(_ capability: ModelCapability) -> [String] {
        capability == .liveVoice ? Self.preferredVoiceModels : []
    }

    func fallback(_ capability: ModelCapability) -> String? { nil }

    func supports(_ model: ModelInfo, _ capability: ModelCapability) -> Bool {
        Self.supports(model.id, capability)
    }

    /// The voice needs a model of the Live Interactions API (`gemini-live-*`) that takes text during the session: the
    /// app tells it about finished tasks. The duplex models don't; `gemini-4-live` and older speak another protocol.
    static func supports(_ id: String, _ capability: ModelCapability) -> Bool {
        capability == .liveVoice && id.hasPrefix("gemini-live-")
            && !["duplex", "transcribe", "translate"].contains { id.contains($0) }
    }

    func fetchModels() async throws -> [ModelInfo] {
        guard let key = secrets.load() else { throw CommandParseError(message: VoiceProvider.gemini.noKeyReason) }
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let (data, response) = try await session.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let message = ((object?["error"] as? [String: Any])?["message"] as? String)
                ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            throw CommandParseError(message: "Gemini: \(message)")
        }
        return Self.decode(object?["models"] as? [[String: Any]] ?? [])
    }

    /// Items are named `models/<id>` and carry neither a creation nor a shutdown date.
    static func decode(_ items: [[String: Any]]) -> [ModelInfo] {
        items.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            return ModelInfo(id: name.hasPrefix("models/") ? String(name.dropFirst("models/".count)) : name)
        }
    }
}
