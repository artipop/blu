import Foundation

/// One option of a choice question: a short value and what it stands for (JSON data, never instructions).
nonisolated struct DecisionChoice: Sendable, Equatable {
    var value: String
    var description: String?
}

/// A choice question for a decision model: pick one of the choices, with a probability for each.
nonisolated struct DecisionQuestion: Sendable, Equatable {
    var name: String
    /// The rules the model judges by (a prompt text, `PromptKind.conversation`).
    var instructions: String
    var choices: [DecisionChoice]
}

nonisolated struct DecisionAnswer: Sendable, Equatable {
    nonisolated struct Probability: Sendable, Equatable {
        var value: String
        var probability: Double
    }

    var name: String?
    /// The picked value; nil when the model refused the question.
    var choice: String?
    /// Every choice with its probability, as the provider returned them.
    var probabilities: [Probability]
    /// The provider's own confidence in the pick, 0...1, when it reports one.
    var confidence: Double?

    var refused: Bool { choice == nil }
}

nonisolated struct DecisionReply: Sendable {
    var answers: [DecisionAnswer]
    var usage: ModelUsage?
}

/// A model that answers closed questions with probabilities instead of generating text (D46). The only thing a new
/// decision backend implements.
nonisolated protocol DecisionModel: Sendable {
    var displayName: String { get }
    /// `input` — the user's side of the situation, each item one message; every question is decided independently.
    func decide(input: [String], questions: [DecisionQuestion]) async throws -> DecisionReply
}

/// `DecisionModel` over the OpenAI Decisions API (`POST /v1/decisions`). It takes only user messages and generates no
/// text; a key it is not enabled for gets 403.
nonisolated struct OpenAIDecisionsModel: DecisionModel {
    var model: String
    var secrets: any SecretStore
    var session: URLSession = .shared
    var endpoint = URL(string: "https://api.openai.com/v1/decisions")!
    var timeout: TimeInterval = 10

    var displayName: String { "OpenAI Decisions \(model)" }

    func decide(input: [String], questions: [DecisionQuestion]) async throws -> DecisionReply {
        guard let key = secrets.load() else {
            throw CommandParseError(message: String(localized: "No OpenAI key: add it in the voice settings (⌘,)"))
        }
        let body: [String: Any] = [
            "model": model,
            "input": input.map { ["role": "user", "content": $0] },
            "questions": questions.map { question -> [String: Any] in
                ["type": "choice", "name": question.name, "instructions": question.instructions,
                 "choices": question.choices.map { choice -> [String: Any] in
                     var item: [String: Any] = ["value": choice.value]
                     if let description = choice.description { item["description"] = description }
                     return item
                 }]
            },
        ]
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode
            let message = ((object?["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status ?? 0)"
            throw CommandParseError(message: "OpenAI Decisions: \(message)", statusCode: status)
        }
        return DecisionReply(answers: Self.answers(object?["answers"]),
                             usage: OpenAIResponsesModel.usage(object?["usage"]))
    }

    /// `answers` of a Decisions answer, in question order. A refusal comes back as an answer without a choice.
    static func answers(_ value: Any?) -> [DecisionAnswer] {
        (value as? [[String: Any]] ?? []).map { item in
            let probabilities = (item["probabilities"] as? [[String: Any]] ?? []).compactMap { entry -> DecisionAnswer.Probability? in
                guard let probability = (entry["probability"] as? NSNumber)?.doubleValue else { return nil }
                let value = entry["value"].map { "\($0)" } ?? ""
                return DecisionAnswer.Probability(value: value, probability: probability)
            }
            let choice = item["type"] as? String == "choice" ? item["choice"].map { "\($0)" } : nil
            return DecisionAnswer(name: item["name"] as? String, choice: choice, probabilities: probabilities,
                                  confidence: (item["confidence"] as? NSNumber)?.doubleValue)
        }
    }
}

/// The decision model in effect, looked up for every call: a new pick in Settings applies to the next command.
nonisolated struct SelectedDecisionModel: DecisionModel {
    var secrets: any SecretStore
    var current: @Sendable () async -> String

    var displayName: String { "OpenAI Decisions" }

    func decide(input: [String], questions: [DecisionQuestion]) async throws -> DecisionReply {
        try await OpenAIDecisionsModel(model: await current(), secrets: secrets).decide(input: input, questions: questions)
    }
}
