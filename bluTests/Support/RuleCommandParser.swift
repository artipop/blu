import Foundation
@testable import blu

/// Test double for `CommandParser`: the old rule-based router and intents, so AppModel and voice plumbing can be
/// tested without a network model. Not used by the app (D32).
nonisolated struct RuleCommandParser: CommandParser {
    func parse(_ utterance: String, scene: CommandScene) async throws -> ParsedCommand {
        let projects = scene.blobs.map { Project(id: $0.id, name: $0.name, color: $0.color, aliases: $0.aliases) }
        let positions = Dictionary(uniqueKeysWithValues: scene.blobs.compactMap { b in b.position.map { (b.id, $0) } })
        let router = ProjectRouter()

        let normalized = TextNormalizer.normalizePhrase(utterance)
        for prefix in ["create a project called", "create a project", "new blob", "create a blob"] where normalized.hasPrefix(prefix) {
            let name = String(utterance.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return ParsedCommand(.newBlob(name: name))
        }

        if let pending = scene.clarification {
            let candidates = projects.filter { pending.candidates.contains($0.id) }
            switch router.route(utterance, projects: candidates, positions: positions) {
            case .routed(let id, let rest, _):
                return ParsedCommand(rest.isEmpty ? .attention : RuleIntents.interpret(rest), projectIds: [id])
            case .ambiguous(let ids, _, _):
                return ParsedCommand(.attention, projectIds: ids, question: "Still not sure which one")
            default:
                break
            }
        }

        let context = scene.lastAddressed.map { AddressContext(projectId: $0.id, at: Date().addingTimeInterval(-Double($0.secondsAgo))) }
        switch router.route(utterance, projects: projects, context: context, positions: positions) {
        case .empty:
            return ParsedCommand(.unclear)
        case .unaddressed(let command):
            let intent = RuleIntents.interpret(command)
            return intent == .stopSpeaking ? ParsedCommand(.stopSpeaking) : ParsedCommand(intent)
        case .ambiguous(let ids, let command, let term):
            return ParsedCommand(RuleIntents.interpret(command), projectIds: ids,
                                 question: "“\(term)”: \(ids.compactMap { id in projects.first { $0.id == id }?.name }.joined(separator: " or "))?")
        case .routed(let id, let command, _):
            return ParsedCommand(RuleIntents.interpret(command), projectIds: [id])
        }
    }
}
