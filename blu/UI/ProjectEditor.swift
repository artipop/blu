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
    @State private var previewURL: String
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
        _previewURL = State(initialValue: project.settings.previewURL ?? "")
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
        let address = previewURL.trimmingCharacters(in: .whitespacesAndNewlines)
        project.settings.previewURL = address.isEmpty ? nil : address
        return project
    }

    var body: some View {
        let conflicts = assembled.name.isEmpty ? [] : model.conflicts(for: assembled)
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New project" : "Project “\(draft.name)”")
                .font(.title2.weight(.semibold))
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 8)

            Form {
                TextField("Name", text: $draft.name, prompt: Text("For example, Lantern"))

                LabeledContent("Color") {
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

                TextField("Aliases", text: $aliasesText, prompt: Text("comma-separated: site, promo"))

                LabeledContent("Folder") {
                    HStack {
                        Text(draft.rootURL?.path(percentEncoded: false) ?? String(localized: "not chosen"))
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(draft.rootURL == nil ? .secondary : .primary)
                        Spacer()
                        if draft.rootURL != nil {
                            Button("Clear") { draft.rootURL = nil }
                        }
                        Button("Choose…", action: chooseFolder)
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
                                    Button("Make it the main one") { draft.rootURL = url }
                                        .help("The agent will work in this folder")
                                    Button {
                                        draft.folders.removeAll { $0 == url }
                                    } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.borderless)
                                        .help("Remove the folder from the project (no files are deleted)")
                                }
                            }
                            Button("Add a folder…", action: addLinkedFolders)
                        }
                    } label: {
                        Text("Linked folders")
                        Text("The agent can read and change them along with the main one")
                    }
                }

                Picker("Agent", selection: $draft.agentKind) {
                    ForEach(AgentKind.allCases) { kind in
                        Text(kind.isImplemented ? kind.displayName : String(localized: "\(kind.displayName): not available in this version"))
                            .tag(kind)
                            .disabled(!kind.isImplemented)
                    }
                }
                .pickerStyle(.radioGroup)

                if draft.agentKind.isRealAgent {
                    AgentStatusView(kind: draft.agentKind, needsFolder: draft.rootURL == nil)
                    Toggle(isOn: $draft.settings.worktreePerTask) {
                        Text("A git worktree for every task")
                        Text("The task runs in a separate copy of the main folder on its own blu/… branch, and the changes are committed to that branch. Your working copy stays as it is")
                    }
                }

                if draft.agentKind.isRealAgent {
                    ApprovalRulesSection(rules: $draft.settings.approvals)
                    MCPServersSection(servers: $draft.settings.mcpServers,
                                      typedSecrets: $typedSecrets)
                }

                TextField("Preview command", text: $previewCommand, prompt: Text("npm run dev"))
                TextField(text: $previewURL, prompt: Text("localhost:5173")) {
                    Text("Preview address")
                    Text("What to show when the blob scatters. Without an address: a localhost link from the agent's answer, a changed HTML file or index.html in the main folder")
                }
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
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") {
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
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Linked folders of the project “\(draft.name)”")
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
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "The folder of the project “\(draft.name)”")
        if let url = draft.rootURL { panel.directoryURL = url }
        if panel.runModal() == .OK, let url = panel.url {
            draft.rootURL = url
        }
    }
}
