import AppKit
import SwiftUI

/// The expanded blob: project header, current task, approvals, result, artifacts and history.
struct ResultPanel: View {
    @Environment(AppModel.self) private var model
    let projectId: UUID
    var onEdit: (Project) -> Void

    var body: some View {
        if let project = model.project(projectId) {
            let orchestrator = model.orchestrator
            // Conversations with the agent, most recent first; running ones on top.
            let conversations = orchestrator.conversations(for: projectId).reversed()
                .sorted { ($0.hasWork ? 0 : 1) < ($1.hasWork ? 0 : 1) }
            VStack(alignment: .leading, spacing: 0) {
                header(project)
                Divider().overlay(.white.opacity(0.08))
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        if conversations.isEmpty {
                            Text(project.agentKind == .none
                                 ? "К проекту не подключён агент. Выберите агента в настройках проекта."
                                 : "Задач пока не было. Скажите, например: «\(project.color.displayName), сделай …»")
                                .foregroundStyle(.white.opacity(0.6))
                                .padding(.vertical, 20)
                        }
                        ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conversation in
                            ConversationSection(conversation: conversation, project: project,
                                                showsTitle: conversations.count > 1,
                                                expanded: index == 0 || conversation.hasWork)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(LinearGradient(colors: [project.color.swiftUIColor.opacity(0.22),
                                                      Color(red: 0.04, green: 0.045, blue: 0.08).opacity(0.85)],
                                             startPoint: .topLeading, endPoint: .bottom))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(project.color.swiftUIColor.opacity(0.35)))
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: project.color.swiftUIColor.opacity(0.25), radius: 40)
            .environment(\.colorScheme, .dark)
        }
    }

    private func header(_ project: Project) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Circle()
                .fill(RadialGradient(colors: [project.color.swiftUIColor.mix(with: .white, by: 0.35),
                                              project.color.swiftUIColor,
                                              project.color.swiftUIColor.mix(with: .black, by: 0.5)],
                                     center: UnitPoint(x: 0.35, y: 0.3), startRadius: 1, endRadius: 30))
                .frame(width: 44, height: 44)
                .shadow(color: project.color.swiftUIColor.opacity(0.6), radius: 12)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(project.name).font(.system(size: 24, weight: .bold, design: .rounded))
                    Text(model.blobState(project.id).displayName)
                        .font(.callout)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(.white.opacity(0.1), in: Capsule())
                }
                Group {
                    Text("\(project.color.displayName)" + (project.aliases.isEmpty ? "" : " · " + project.aliases.joined(separator: ", ")))
                    Text("Папка: " + (project.rootURL?.path(percentEncoded: false) ?? "не выбрана")
                         + (project.linkedFolders.isEmpty ? "" : " + связанных: \(project.linkedFolders.count)"))
                        .lineLimit(1).truncationMode(.middle)
                        .help(project.folders.map { $0.path(percentEncoded: false) }.joined(separator: "\n"))
                    Text("Агент: " + project.agentKind.displayName
                         + (project.agentKind.isImplemented ? "" : " — недоступен в этой версии"))
                }
                .font(.callout)
                .foregroundStyle(.white.opacity(0.6))
            }
            Spacer()
            Button("Изменить") { onEdit(project) }
            Button("Свернуть") { model.collapse() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.borderedProminent)
                .tint(.white.opacity(0.2))
        }
        .padding(24)
    }
}

/// One agent conversation: its current task in full — the one running or waiting for an approval, else the
/// latest — then what is queued after it, then earlier tasks as history.
private struct ConversationSection: View {
    let conversation: Conversation
    let project: Project
    let showsTitle: Bool
    @State var expanded: Bool

    var body: some View {
        let current = conversation.active ?? conversation.latest
        let others = conversation.tasks.filter { $0.id != current?.id }
        let queued = others.filter { $0.status == .queued }
        let earlier = others.filter { $0.status != .queued }.reversed()
        VStack(alignment: .leading, spacing: 12) {
            if showsTitle {
                Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption.weight(.bold))
                        Image(systemName: "bubble.left.and.bubble.right")
                        Text(conversation.title).font(.headline).lineLimit(1)
                        Spacer()
                        if let branch = conversation.workspace?.branch {
                            Text(branch).font(.caption.monospaced()).foregroundStyle(.white.opacity(0.4)).lineLimit(1)
                        }
                        if let current { StatusBadge(status: current.status) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if expanded || !showsTitle, let current {
                TaskSection(task: current, project: project, isCurrent: true)
                if !queued.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle("Дальше в очереди")
                        ForEach(queued) { HistoryRow(task: $0) }
                    }
                }
                if !earlier.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle("Раньше в этом разговоре")
                        ForEach(Array(earlier)) { HistoryRow(task: $0) }
                    }
                }
            }
        }
        .padding(showsTitle ? 14 : 0)
        .background(showsTitle ? Color.white.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(.white.opacity(0.4))
    }
}

private struct TaskSection: View {
    @Environment(AppModel.self) private var model
    let task: AgentTask
    let project: Project
    let isCurrent: Bool

    var body: some View {
        let orchestrator = model.orchestrator
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SectionTitle(task.status.isTerminal ? "Последняя задача" : "Текущая задача")
                if project.agentKind == .mock {
                    Text("тестовый режим")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.orange.opacity(0.2), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
            Text(task.instruction).font(.title3.weight(.semibold))
            HStack(spacing: 14) {
                StatusBadge(status: task.status)
                Text("ревизия \(task.revision)").foregroundStyle(.white.opacity(0.5))
                if let started = task.startedAt {
                    Text(started, format: .dateTime.hour().minute().second()).foregroundStyle(.white.opacity(0.4))
                }
                Spacer()
                if !task.status.isTerminal {
                    Button("Отменить задачу", role: .destructive) {
                        orchestrator.cancel(projectId: project.id, conversation: .existing(task.conversationId))
                    }
                }
            }
            .font(.callout)

            if let approval = orchestrator.pendingApprovals[task.id] {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Нужно разрешение", systemImage: "hand.raised.fill")
                        .font(.headline).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.3))
                    Text(approval.summary)
                    HStack(spacing: 8) {
                        Button("Разрешить") { orchestrator.respondToApproval(taskId: task.id, decision: .approve) }
                            .buttonStyle(ApprovalButtonStyle(kind: .primary))
                        Button("Отклонить") { orchestrator.respondToApproval(taskId: task.id, decision: .deny) }
                            .buttonStyle(ApprovalButtonStyle(kind: .secondary))
                    }
                    HStack(spacing: 8) {
                        if let subject = approval.subject {
                            let key = subject.similarKey
                            Button("Всегда: \(ApprovalSubject.describe(similarKey: key))") {
                                model.allowAlways(taskId: task.id, scope: .similar(key))
                            }
                            .buttonStyle(ApprovalButtonStyle(kind: .always))
                            .help("Разрешить и больше не спрашивать о похожих запросах в этом проекте")
                            if let server = subject.mcpServer {
                                Button("Всё от \(server)") { model.allowAlways(taskId: task.id, scope: .mcpServer(server)) }
                                    .buttonStyle(ApprovalButtonStyle(kind: .always))
                                    .help("Разрешать любые инструменты MCP-сервера \(server) в этом проекте")
                            }
                        }
                        Button("Разрешать всё в проекте") { model.allowAlways(taskId: task.id, scope: .everything) }
                            .buttonStyle(ApprovalButtonStyle(kind: .secondary))
                            .help("Агент больше ни о чём не спрашивает в этом проекте")
                    }
                    Text("Правила можно убрать в настройках проекта ▸ «Разрешения без вопроса»")
                        .font(.caption).foregroundStyle(.white.opacity(0.45))
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 1, green: 0.72, blue: 0.18).opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(red: 1, green: 0.72, blue: 0.18).opacity(0.5)))
            }

            if let error = task.error {
                Label(error, systemImage: "exclamationmark.octagon.fill")
                    .foregroundStyle(Color(red: 1, green: 0.5, blue: 0.45))
                    .textSelection(.enabled)
                if ACPMapping.needsLogin(error), project.agentKind.isRealAgent {
                    LoginButton(kind: project.agentKind)
                }
            }

            if let workspace = task.workspace {
                WorkspaceCard(task: task, workspace: workspace)
            }

            if let summary = task.resultSummary {
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("Результат")
                    Text(summary).textSelection(.enabled)
                }
            }

            let artifacts = orchestrator.artifacts[task.id] ?? []
            if !artifacts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle("Артефакты")
                    ForEach(artifacts) { ArtifactCard(artifact: $0) }
                }
            }

            if !task.transcript.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("Ход работы")
                    ForEach(Array(task.transcript.enumerated()), id: \.offset) { _, entry in
                        TranscriptRow(entry: entry)
                    }
                }
            }
        }
    }
}

/// The task's git worktree: branch, where it is, and a way to get rid of it.
private struct WorkspaceCard: View {
    @Environment(AppModel.self) private var model
    let task: AgentTask
    let workspace: TaskWorkspace
    @State private var confirmRemove = false

    var body: some View {
        let busy = model.orchestrator.isFinalizingWorkspace(task.id)
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Рабочая копия")
            Label(workspace.branch, systemImage: "arrow.triangle.branch")
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
            Text(stateText).font(.callout).foregroundStyle(.white.opacity(0.6))
            if workspace.state != .removed {
                Text(workspace.worktreePath)
                    .font(.caption).foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                HStack {
                    Button("Показать в Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([workspace.workingURL])
                    }
                    if task.status.isTerminal {
                        Button("Удалить рабочую копию", role: .destructive) { confirmRemove = true }
                            .disabled(busy)
                    }
                    if busy { ProgressView().controlSize(.small) }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        .confirmationDialog("Удалить рабочую копию?", isPresented: $confirmRemove) {
            Button("Удалить", role: .destructive) { model.orchestrator.removeWorkspace(taskId: task.id) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(workspace.state == .committed
                 ? "Папка worktree исчезнет, ветка \(workspace.branch) с коммитом останется."
                 : "Незакоммиченные изменения в ней пропадут. Ветка останется, если в ней есть коммиты.")
        }
    }

    private var stateText: String {
        switch workspace.state {
        case .active: task.status.isTerminal ? "Изменения не закоммичены" : "Агент работает в отдельной копии"
        case .committed: "Изменения закоммичены" + (workspace.commit.map { " (\($0.prefix(8)))" } ?? "")
            + ". Влить: git merge \(workspace.branch)"
        case .unchanged: "Изменений нет. Следующая задача продолжит здесь, в той же сессии агента"
        case .removed: "Рабочая копия удалена"
        }
    }
}

private struct StatusBadge: View {
    let status: TaskStatus
    var body: some View {
        Text(status.displayName)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color)
    }
    private var color: Color {
        switch status {
        case .running, .queued, .draft: Color(red: 0.55, green: 0.75, blue: 1)
        case .needsApproval: Color(red: 1, green: 0.78, blue: 0.3)
        case .completed: .green
        case .failed: Color(red: 1, green: 0.45, blue: 0.42)
        case .cancelled: .gray
        }
    }
}

private struct TranscriptRow: View {
    let entry: TranscriptEntry
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.at, format: .dateTime.hour().minute().second())
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.35))
            Text(role).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.5))
                .frame(width: 56, alignment: .leading)
            Text(entry.text)
                .foregroundStyle(.white.opacity(entry.role == .system ? 0.55 : 0.85))
                .textSelection(.enabled)
        }
        .font(.callout)
    }
    private var role: String {
        switch entry.role {
        case .user: "вы"
        case .agent: "агент"
        case .system: "система"
        }
    }
}

private struct ArtifactCard: View {
    let artifact: Artifact
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(artifact.metadata["title"] ?? typeName, systemImage: icon)
                .font(.headline)
            if artifact.type == .text, let body = artifact.metadata["body"] {
                Text(body)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
                    .textSelection(.enabled)
            } else if !artifact.uri.isEmpty {
                Text(artifact.uri).font(.caption).foregroundStyle(.white.opacity(0.5)).textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
    private var typeName: String {
        switch artifact.type {
        case .webPreview: "Веб-превью"
        case .image: "Изображение"
        case .diff: "Изменения"
        case .text: "Текст"
        case .file: "Файл"
        }
    }
    private var icon: String {
        switch artifact.type {
        case .webPreview: "safari"
        case .image: "photo"
        case .diff: "plus.forwardslash.minus"
        case .text: "doc.text"
        case .file: "doc"
        }
    }
}

private struct HistoryRow: View {
    let task: AgentTask
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 4) {
                if let summary = task.resultSummary { Text(summary).foregroundStyle(.white.opacity(0.75)) }
                if let error = task.error { Text(error).foregroundStyle(Color(red: 1, green: 0.5, blue: 0.45)) }
                ForEach(Array(task.transcript.enumerated()), id: \.offset) { _, entry in
                    TranscriptRow(entry: entry)
                }
            }
            .padding(.top, 6)
        } label: {
            HStack {
                Text(task.instruction).lineLimit(1)
                Spacer()
                StatusBadge(status: task.status)
                Text(task.createdAt, format: .dateTime.day().month().hour().minute())
                    .font(.caption).foregroundStyle(.white.opacity(0.4))
            }
        }
    }
}

/// Approval card buttons: solid fills with white text, readable on the dark panel.
private struct ApprovalButtonStyle: ButtonStyle {
    enum Kind { case primary, always, secondary }
    var kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = switch kind {
        case .primary: Color(red: 0.16, green: 0.62, blue: 0.32)
        case .always: Color(red: 0.12, green: 0.42, blue: 0.24)
        case .secondary: Color.white.opacity(0.16)
        }
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(fill.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.18)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}
