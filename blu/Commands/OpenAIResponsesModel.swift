import Foundation

/// `LanguageModel` over the OpenAI Responses API with strict JSON-schema output (D32).
/// The model is a setting (`commandModel` in defaults); `gpt-4.1-mini` was the most accurate and the quickest
/// of the small models on real voice transcripts.
nonisolated struct OpenAIResponsesModel: LanguageModel {
    static let defaultModel = "gpt-4.1-mini"

    var model: String
    var secrets: any SecretStore
    var session: URLSession = .shared
    var endpoint = URL(string: "https://api.openai.com/v1/responses")!
    var timeout: TimeInterval = 15

    var displayName: String { "OpenAI \(model)" }

    func respond(instructions: String, input: String, schemaName: String, schema: String) async throws -> String {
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
        if model.hasPrefix("gpt-5") || model.hasPrefix("o") {
            body["reasoning"] = ["effort": "low"]
        } else {
            body["temperature"] = 0 // the same words should give the same command
        }

        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let message = ((object?["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            throw CommandParseError(message: "OpenAI: \(message)")
        }
        // output[] → message → content[] → output_text
        for item in object?["output"] as? [[String: Any]] ?? [] where item["type"] as? String == "message" {
            for part in item["content"] as? [[String: Any]] ?? [] {
                if part["type"] as? String == "output_text", let text = part["text"] as? String { return text }
                if part["type"] as? String == "refusal" {
                    throw CommandParseError(message: String(localized: "The model refused to parse the command"))
                }
            }
        }
        throw CommandParseError(message: String(localized: "OpenAI returned an empty answer"))
    }
}
