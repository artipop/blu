import Foundation

/// What the voice model knows: its rules (D38), then project names, colors, aliases and the last task of each.
/// Never source code or full agent output (spec §12): only commands and short verified statuses.
nonisolated enum VoicePrompt {
    /// The rules in effect, then the situation as JSON (user_language and the projects).
    static func instructions(projects: [Project], tasks: [UUID: AgentTask],
                             rules: String = BuiltInPrompts.text(.voice),
                             userLanguage: String = VoiceLanguage.current()) -> String {
        let list: [[String: Any]] = projects.sorted(by: { $0.sortIndex < $1.sortIndex }).map { project in
            var item: [String: Any] = ["name": project.name, "color": project.color.name(inLanguage: userLanguage).lowercased()]
            if !project.aliases.isEmpty { item["aliases"] = project.aliases }
            if let task = tasks[project.id] {
                item["last_task"] = ["text": clip(task.instruction, 80), "status": task.status.rawValue]
            }
            return item
        }
        let context: [String: Any] = ["user_language": userLanguage, "projects": list]
        return rules.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\nSituation:\n" + CommandPrompt.json(context)
    }

    /// A task result as something to say: no code blocks, no long output.
    static func speakable(_ text: String, limit: Int = 300) -> String {
        var result = ""
        var inCode = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCode.toggle()
                continue
            }
            guard !inCode else { continue }
            let cleaned = line.replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#*->")))
            guard !cleaned.isEmpty else { continue }
            result += (result.isEmpty ? "" : " ") + cleaned
            if result.count >= limit { break }
        }
        return clip(result, limit)
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
