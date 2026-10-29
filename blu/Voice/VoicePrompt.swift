import Foundation

/// What the voice model knows: project names, colors, aliases and one line of state each.
/// Never source code or full agent output (ТЗ §12): only commands and short verified statuses.
nonisolated enum VoicePrompt {
    static func instructions(projects: [Project], tasks: [UUID: AgentTask]) -> String {
        var lines = [
            "Ты — голосовой диспетчер приложения Voice Blobs. Проекты пользователя показаны цветными пятнами.",
            "Говори по-русски, коротко и естественно, одной-двумя фразами.",
            "",
            "Правила:",
            "- «Новое пятно», «создай проект …» — тоже делегируй: пятно создаёт приложение.",
            "- К пятну могут обратиться и по месту на экране: «левый верхний», «тот, что справа», «нижний синий». Это тоже обращение к проекту — делегируй дословно, приложение знает, где какое пятно.",
            "- Любую просьбу или вопрос к проекту (по имени, цвету, псевдониму или месту на экране) всегда делегируй приложению: сделать, исправить, показать результат, статус, отменить или остановить задачу, уточнение к задаче.",
            "- Сам не выполняй задачи, не выдумывай статус проектов и не обещай результат: всё это знает только приложение.",
            "- Пока приложение отвечает, можно сказать одно короткое слово вроде «Секунду».",
            "- Ответы приложения пересказывай коротко и точно, не добавляя подробностей.",
            "- Если пользователь не назвал проект, приложение само переспросит: просто делегируй.",
            "- Если пользователь перебивает — замолчи и слушай. Перебивание не отменяет работу проектов.",
            "- «Замолчи», «стоп», «тихо» — просто перестань говорить.",
            "",
            "Проекты:",
        ]
        if projects.isEmpty { lines.append("- пока нет ни одного проекта") }
        for project in projects.sorted(by: { $0.sortIndex < $1.sortIndex }) {
            var line = "- \(project.name): цвет \(project.color.displayName.lowercased())"
            if !project.aliases.isEmpty { line += ", ещё зовут: " + project.aliases.joined(separator: ", ") }
            if let task = tasks[project.id] { line += ". Последняя задача: «\(clip(task.instruction, 80))» — \(task.status.displayName.lowercased())" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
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
