import Foundation

/// What the voice model knows: its rules (D38), then project names, colors, aliases and the last task of each.
/// Never source code or full agent output (spec §12): only commands and short verified statuses.
nonisolated enum VoicePrompt {
    /// The rules in effect, then the situation as JSON (user_language, the projects and the open direct line).
    static func instructions(projects: [Project], tasks: [UUID: AgentTask],
                             rules: String = BuiltInPrompts.text(.voice),
                             userLanguage: String = VoiceLanguage.current(),
                             directLine: UUID? = nil) -> String {
        let list: [[String: Any]] = projects.sorted(by: { $0.sortIndex < $1.sortIndex }).map { project in
            var item: [String: Any] = ["name": project.name, "color": project.color.name(inLanguage: userLanguage).lowercased()]
            if !project.aliases.isEmpty { item["aliases"] = project.aliases }
            if let task = tasks[project.id] {
                var last = ["text": clip(task.instruction, 80), "status": task.status.rawValue]
                if let doing = doing(task) { last["doing"] = doing }
                item["last_task"] = last
            }
            return item
        }
        var context: [String: Any] = ["user_language": userLanguage, "projects": list]
        if let partner = projects.first(where: { $0.id == directLine }) { context["direct_line"] = partner.name }
        return rules.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\nSituation:\n" + CommandPrompt.json(context)
    }

    /// The latest step of an agent at work, as its transcript has it.
    static func doing(_ task: AgentTask) -> String? {
        guard task.status == .running, let line = task.transcript.last(where: { $0.role == .agent }) else { return nil }
        return clip(line.text, 100)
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

    /// `speakable`, but a long text keeps both its beginning and its end (a question or options usually close an
    /// answer, the gist opens it); what they mean is for the model to judge. Mechanical: no reading of the text.
    static func speakableEnds(_ text: String, limit: Int) -> String {
        let whole = speakable(text, limit: .max)
        guard whole.count > limit else { return whole }
        let half = (limit - 3) / 2
        return String(whole.prefix(half)).trimmingCharacters(in: .whitespaces) + " … "
            + String(whole.suffix(half)).trimmingCharacters(in: .whitespaces)
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
