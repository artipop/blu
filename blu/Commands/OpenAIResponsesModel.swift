import Foundation

/// `LanguageModel` over the OpenAI Responses API with strict JSON-schema output (D32).
/// The model is picked in Settings ▸ Models (`ModelCatalog`, D40). Models differ in what they take: older ones
/// `temperature`, reasoning ones `reasoning.effort`, each with its own set of efforts. The API's error names the
/// parameter and the allowed values, so the request is corrected from it once and remembered per model.
nonisolated struct OpenAIResponsesModel: LanguageModel {
    /// The reasoning effort asked for; a model that doesn't take it gets the nearest one above it.
    static let defaultEffort = "low"

    var model: String
    var secrets: any SecretStore
    var effort = OpenAIResponsesModel.defaultEffort
    var memory: SamplingMemory = .shared
    var session: URLSession = .shared
    var endpoint = URL(string: "https://api.openai.com/v1/responses")!
    var timeout: TimeInterval = 15

    var displayName: String { "OpenAI \(model)" }

    func respond(instructions: String, input: String, schemaName: String, schema: String) async throws -> String {
        try await respondWithUsage(instructions: instructions, input: input, schemaName: schemaName, schema: schema).text
    }

    func respondWithUsage(instructions: String, input: String, schemaName: String, schema: String) async throws -> LanguageModelReply {
        guard let key = secrets.load() else {
            throw CommandParseError(message: String(localized: "No OpenAI key: add it in the voice settings (⌘,)"))
        }
        guard let schemaObject = try? JSONSerialization.jsonObject(with: Data(schema.utf8)) else {
            throw CommandParseError(message: String(localized: "The answer schema is not JSON"))
        }
        var body: [String: Any] = [
            "model": model,
            "instructions": instructions,
            "input": input,
            "store": false,
            "text": ["format": ["type": "json_schema", "name": schemaName, "schema": schemaObject, "strict": true]],
        ]
        var sampling = memory.sampling(for: model, effort: effort) ?? Sampling.guess(model, effort: effort)
        var tried: [Sampling] = []
        var data = Data()
        var response = URLResponse()
        while true {
            sampling.apply(to: &body)
            var request = URLRequest(url: endpoint, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            (data, response) = try await session.data(for: request)
            tried.append(sampling)
            guard (response as? HTTPURLResponse)?.statusCode == 400,
                  let error = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any],
                  let next = sampling.corrected(by: error, effort: effort), !tried.contains(next)
            else { break }
            sampling = next
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let message = ((object?["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            throw CommandParseError(message: "OpenAI: \(message)", statusCode: (response as? HTTPURLResponse)?.statusCode)
        }
        memory.remember(sampling, for: model, effort: effort)
        // output[] → message → content[] → output_text
        for item in object?["output"] as? [[String: Any]] ?? [] where item["type"] as? String == "message" {
            for part in item["content"] as? [[String: Any]] ?? [] {
                if part["type"] as? String == "output_text", let text = part["text"] as? String {
                    return LanguageModelReply(text: text, usage: Self.usage(object?["usage"]))
                }
                if part["type"] as? String == "refusal" {
                    throw CommandParseError(message: String(localized: "The model refused to parse the command"))
                }
            }
        }
        throw CommandParseError(message: String(localized: "OpenAI returned an empty answer"))
    }

    /// `usage` of a Responses API answer.
    static func usage(_ value: Any?) -> ModelUsage? {
        guard let usage = value as? [String: Any] else { return nil }
        let input = usage["input_tokens_details"] as? [String: Any]
        let output = usage["output_tokens_details"] as? [String: Any]
        return ModelUsage(inputTokens: usage["input_tokens"] as? Int ?? 0,
                          cachedInputTokens: input?["cached_tokens"] as? Int ?? 0,
                          outputTokens: usage["output_tokens"] as? Int ?? 0,
                          reasoningTokens: output?["reasoning_tokens"] as? Int ?? 0)
    }
}
