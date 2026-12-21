import Foundation

/// OpenAI's models: `GET /v1/models` with the user's key (D40). The list carries no capabilities, only the id,
/// the creation date and `shutdown_date`, so the capabilities are rules over model families.
nonisolated struct OpenAIModelProvider: ModelProvider {
    var secrets: any SecretStore
    var session: URLSession = .shared
    var endpoint = URL(string: "https://api.openai.com/v1/models")!
    var timeout: TimeInterval = 15

    var id: String { "openai" }

    /// Chosen by evals (D40, `scripts/test.sh eval`); update together with the cassettes.
    static let preferredCommandModels = ["gpt-6.1-terra", "gpt-5.6-luna", "gpt-6-astra"]
    /// When the list never loaded.
    static let fallbackCommandModel = "gpt-6.1-terra"
    /// The newest first: one protocol, and no voice eval yet to choose by.
    static let preferredVoiceModels = ["gpt-live-1.2", "gpt-live-1.1", "gpt-live-1"]
    static let fallbackVoiceModel = "gpt-live-1.2"
    /// The models the Decisions API serves: the list has no capabilities, and OpenAI documents them by name (D46).
    static let decisionModels = ["gpt-6-luna"]
    static let fallbackDecisionModel = "gpt-6-luna"

    func preferred(_ capability: ModelCapability) -> [String] {
        switch capability {
        case .structuredOutput: Self.preferredCommandModels
        case .liveVoice: Self.preferredVoiceModels
        case .decisions: Self.decisionModels
        }
    }

    func fallback(_ capability: ModelCapability) -> String? {
        switch capability {
        case .structuredOutput: Self.fallbackCommandModel
        case .liveVoice: Self.fallbackVoiceModel
        case .decisions: Self.fallbackDecisionModel
        }
    }

    func supports(_ model: ModelInfo, _ capability: ModelCapability) -> Bool {
        Self.supports(model.id, capability)
    }

    /// Text models of the GPT-4o generation and later take a strict JSON schema in the Responses API; audio,
    /// image, search, embedding and the other special-purpose models don't. The voice needs a model of the
    /// GPT-Live session protocol (`gpt-live-*`); Realtime API models speak another protocol.
    static func supports(_ id: String, _ capability: ModelCapability) -> Bool {
        let special = ["audio", "realtime", "live", "transcribe", "tts", "image", "search", "embedding", "moderation",
                       "diarize", "translate", "whisper", "instruct", "deep-research", "sora", "dall-e"]
        switch capability {
        case .structuredOutput:
            let family = id.hasPrefix("gpt-") || id.range(of: #"^o\d"#, options: .regularExpression) != nil
                || id == "chat-latest"
            let beforeSchemas = id.hasPrefix("gpt-3") || id == "gpt-4" || id.hasPrefix("gpt-4-")
            return family && !beforeSchemas && !special.contains { id.contains($0) }
        case .liveVoice:
            return id.hasPrefix("gpt-live") && !["transcribe", "translate"].contains { id.contains($0) }
        case .decisions:
            return decisionModels.contains(id) || ModelCatalog.alias(of: id).map(decisionModels.contains) == true
        }
    }

    func fetchModels() async throws -> [ModelInfo] {
        guard let key = secrets.load() else {
            throw CommandParseError(message: String(localized: "No OpenAI key: add it in the voice settings (⌘,)"))
        }
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let message = ((object?["error"] as? [String: Any])?["message"] as? String)
                ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            throw CommandParseError(message: "OpenAI: \(message)")
        }
        return Self.decode(object?["data"] as? [[String: Any]] ?? [])
    }

    static func decode(_ items: [[String: Any]]) -> [ModelInfo] {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(identifier: "UTC")
        day.dateFormat = "yyyy-MM-dd"
        return items.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let created = (item["created"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            let shutdown = (item["shutdown_date"] as? String).flatMap(day.date(from:))
            return ModelInfo(id: id, created: created, shutdown: shutdown)
        }
    }
}
