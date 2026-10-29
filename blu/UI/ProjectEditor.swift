import AppKit
import SwiftUI

/// Create / edit sheet for a project.
struct ProjectEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let target: EditorTarget
    /// Set when the editor lives in its own window (floating mode) instead of a sheet.
    var onDone: (() -> Void)?
    @State private var draft: Project
    @State private var aliasesText: String
    @State private var previewCommand: String
    @State private var typedSecrets: [String: [String: String]] = [:]
    private let originalMCPServers: [MCPServerDefinition]

    init(target: EditorTarget, onDone: (() -> Void)? = nil) {
        self.target = target
        self.onDone = onDone
        let project: Project
        switch target {
        case .create: project = Project(name: "", color: .blue, settings: ProjectSettings(worktreePerTask: true))
        case .edit(let existing): project = existing
        }
        _draft = State(initialValue: project)
        _aliasesText = State(initialValue: project.aliases.joined(separator: ", "))
        _previewCommand = State(initialValue: project.settings.previewCommand ?? "")
        originalMCPServers = project.settings.mcpServers
    }

    private var isNew: Bool { if case .create = target { true } else { false } }

    private var assembled: Project {
        var project = draft
        project.name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        project.aliases = aliasesText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let command = previewCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        project.settings.previewCommand = command.isEmpty ? nil : command
        return project
    }

    var body: some View {
        let conflicts = assembled.name.isEmpty ? [] : model.conflicts(for: assembled)
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "Новый проект" : "Проект «\(draft.name)»")
                .font(.title2.weight(.semibold))
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 8)

            Form {
                TextField("Имя", text: $draft.name, prompt: Text("Например, LEDFIT"))

                LabeledContent("Цвет") {
                    HStack(spacing: 8) {
                        ForEach(BlobColor.allCases) { color in
                            Button { draft.color = color } label: {
                                Circle()
                                    .fill(color.swiftUIColor)
                                    .frame(width: 22, height: 22)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: draft.color == color ? 2.5 : 0))
                                    .padding(2)
                                    .overlay(Circle().strokeBorder(color.swiftUIColor.opacity(draft.color == color ? 1 : 0), lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                            .help(color.displayName)
                            .accessibilityLabel(color.displayName)
                        }
                    }
                }

                TextField("Псевдонимы", text: $aliasesText, prompt: Text("через запятую: сайт, промо"))

                LabeledContent("Папка") {
                    HStack {
                        Text(draft.rootURL?.path(percentEncoded: false) ?? "не выбрана")
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(draft.rootURL == nil ? .secondary : .primary)
                        Spacer()
                        if draft.rootURL != nil {
                            Button("Убрать") { draft.rootURL = nil }
                        }
                        Button("Выбрать…", action: chooseFolder)
                    }
                }

                if draft.rootURL != nil {
                    LabeledContent {
                        VStack(alignment: .trailing, spacing: 4) {
                            ForEach(draft.linkedFolders, id: \.self) { url in
                                HStack {
                                    Text(url.path(percentEncoded: false))
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Button("Сделать основной") { draft.rootURL = url }
                                        .help("Агент будет работать в этой папке")
                                    Button {
                                        draft.folders.removeAll { $0 == url }
                                    } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.borderless)
                                        .help("Убрать папку из проекта (файлы не удаляются)")
                                }
                            }
                            Button("Добавить папку…", action: addLinkedFolders)
                        }
                    } label: {
                        Text("Связанные папки")
                        Text("Агент может читать и менять их вместе с основной")
                    }
                }

                Picker("Агент", selection: $draft.agentKind) {
                    ForEach(AgentKind.allCases) { kind in
                        Text(kind.isImplemented ? kind.displayName : "\(kind.displayName) — недоступен в этой версии")
                            .tag(kind)
                            .disabled(!kind.isImplemented)
                    }
                }
                .pickerStyle(.radioGroup)

                if draft.agentKind.isRealAgent {
                    AgentStatusView(kind: draft.agentKind, needsFolder: draft.rootURL == nil)
                    Toggle(isOn: $draft.settings.worktreePerTask) {
                        Text("Git worktree на каждую задачу")
                        Text("Задача идёт в отдельной копии основной папки на своей ветке blu/…, "
                             + "изменения коммитятся в эту ветку. Ваша рабочая копия не меняется")
                    }
                }

                if draft.agentKind.isRealAgent {
                    ApprovalRulesSection(rules: $draft.settings.approvals)
                    MCPServersSection(servers: $draft.settings.mcpServers,
                                      typedSecrets: $typedSecrets)
                }

                TextField("Команда превью", text: $previewCommand, prompt: Text("npm run dev"))
            }
            .formStyle(.grouped)

            if !conflicts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(conflicts, id: \.self) { conflict in
                        Label(conflict, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                    }
                }
                .padding(.horizontal, 20)
            }

            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Создать" : "Сохранить") {
                    let project = assembled
                    model.save(project)
                    model.updateMCPSecrets(project: project, previous: originalMCPServers, typed: typedSecrets)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(assembled.name.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 520)
    }

    private func close() {
        if let onDone { onDone() } else { dismiss() }
    }

    private func addLinkedFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.prompt = "Добавить"
        panel.message = "Связанные папки проекта «\(draft.name)»"
        if let url = draft.rootURL { panel.directoryURL = url.deletingLastPathComponent() }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !draft.folders.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
            draft.folders.append(url)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Выбрать"
        panel.message = "Папка проекта «\(draft.name)»"
        if let url = draft.rootURL { panel.directoryURL = url }
        if panel.runModal() == .OK, let url = panel.url {
            draft.rootURL = url
        }
    }
}
