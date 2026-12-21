import Foundation
import os

/// The direct line setting, in `UserDefaults` (Settings ▸ Voice, D50).
nonisolated enum DirectLineSettings {
    static let key = "directLine"
    static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }
    /// The agent thinks less while the user talks to it.
    static let quickKey = "directLineQuick"
    static func isQuick(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: quickKey) }
}

/// The user talks to one project directly (D50): spoken words go to its agent as they were said, past the command
/// parser, until the user turns away or both sides have been silent for a while.
nonisolated struct DirectLine: Sendable, Equatable {
    var projectId: UUID
    /// The agent conversation the words go to; nil until the project has one.
    var conversationId: UUID?
}

/// Who an utterance said on a direct line is for.
nonisolated enum DirectLineAddressee: String, Sendable, CaseIterable {
    /// The project on the line: the agent gets the words.
    case partner
    /// The app or another project: the usual way, through the command parser.
    case app
    /// The user is done talking to the project.
    case end
}

/// Decides who the user's words are for: while a direct line is open, and whether they open one.
nonisolated protocol DirectLineGate: Sendable {
    func addressee(of utterance: String, line: DirectLine, scene: CommandScene) async throws -> DirectLineAddressee
    /// The project the utterance merely calls ("hi, blue"); nil when it says anything more or it isn't clear.
    func calledProject(in utterance: String, scene: CommandScene) async throws -> UUID?
}

extension DirectLineGate {
    func calledProject(in utterance: String, scene: CommandScene) async throws -> UUID? { nil }
}

/// `DirectLineGate` over a decision model (D46): one closed question, no generated text, so it adds little delay.
nonisolated struct DecidingDirectLineGate: DirectLineGate {
    var model: any DecisionModel
    var rules: @Sendable () -> String = { BuiltInPrompts.text(.direct) }
    var callRules: @Sendable () -> String = { BuiltInPrompts.text(.calls) }
    /// A call is acted on only when the model is this sure of it; the parser, asked at the same time, decides the rest.
    static let callProbability = 0.6

    func addressee(of utterance: String, line: DirectLine, scene: CommandScene) async throws -> DirectLineAddressee {
        let question = DecisionQuestion(name: "addressee", instructions: rules(),
                                        choices: DirectLineAddressee.allCases.map { DecisionChoice(value: $0.rawValue) })
        let reply = try await model.decide(input: [Self.input(utterance, line: line, scene: scene)], questions: [question])
        // A refused question goes the usual way: the parser sees the whole situation.
        return reply.answers.first?.choice.flatMap(DirectLineAddressee.init(rawValue:)) ?? .app
    }

    func calledProject(in utterance: String, scene: CommandScene) async throws -> UUID? {
        let ids = scene.blobs.indices.map { "p\($0 + 1)" }
        let projects = zip(ids, scene.blobs).map { id, blob in
            Self.names(blob, scene: scene).merging(["id": id]) { $1 }
        }
        let question = DecisionQuestion(name: "called", instructions: callRules(),
                                        choices: (ids + ["other"]).map { DecisionChoice(value: $0) })
        let input = ConversationChoiceQuestion.json(["utterance": utterance, "projects": projects])
        let answer = try await model.decide(input: [input], questions: [question]).answers.first
        let odds = answer?.probabilities.map { "\($0.value)=\(String(format: "%.2f", $0.probability))" }.joined(separator: " ")
        commandLog.info("call? «\(utterance, privacy: .public)» \(odds ?? "-", privacy: .public)")
        guard let answer,
              let index = ids.firstIndex(where: { $0 == answer.choice }),
              let sure = answer.probabilities.first(where: { $0.value == answer.choice })?.probability,
              sure >= Self.callProbability else { return nil }
        return scene.blobs[index].id
    }

    /// What a project can be called by.
    private static func names(_ blob: CommandScene.Blob, scene: CommandScene) -> [String: Any] {
        var item: [String: Any] = ["name": blob.name,
                                   "color": blob.color.name(inLanguage: scene.userLanguage).lowercased()]
        if !blob.aliases.isEmpty { item["aliases"] = blob.aliases }
        if let place = CommandPrompt(scene: scene, rules: "").place(blob.id) { item["place"] = place }
        return item
    }

    /// The utterance and the situation as JSON data; the rules are the only text (D38).
    static func input(_ utterance: String, line: DirectLine, scene: CommandScene) -> String {
        var context: [String: Any] = ["utterance": utterance]
        if let blob = scene.blobs.first(where: { $0.id == line.projectId }) {
            var partner = names(blob, scene: scene)
            if let conversation = blob.conversations.first(where: { $0.id == line.conversationId }) ?? blob.conversations.last {
                partner["running"] = conversation.running
                partner["latest_task"] = conversation.lastTask ?? conversation.title
                if let answer = conversation.agentAnswer { partner["agent_answer"] = answer }
                if let waiting = conversation.waitingFor { partner["waiting_for"] = waiting }
            }
            context["partner"] = partner
        }
        context["other_projects"] = scene.blobs.filter { $0.id != line.projectId }.map { names($0, scene: scene) }
        if !scene.recent.isEmpty { context["recent"] = scene.recent.map { ["speaker": $0.speaker, "text": $0.text] } }
        return ConversationChoiceQuestion.json(context)
    }
}
