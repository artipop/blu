import AppKit
import SwiftUI

/// Small panel next to a freshly created blob: its name and folder. Everything else has defaults and lives in
/// the full editor ("More…"). The blob already is the project; closing this panel keeps it (D31).
struct BlobQuickSetup: View {
    @Environment(AppModel.self) private var model
    let projectId: UUID
    var onMore: (Project) -> Void
    var onClose: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        if let project = model.project(projectId) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle().fill(project.color.swiftUIColor).frame(width: 12, height: 12)
                    Text("New blob").font(.headline)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.4))
                        .help("Close (Esc). The blob stays")
                }
                TextField("Name", text: $name, prompt: Text(project.name))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit(close)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: "folder")
                        Text(project.rootURL?.lastPathComponent ?? String(localized: "No folder chosen"))
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(project.rootURL == nil ? .secondary : .primary)
                            .help(project.rootURL?.path(percentEncoded: false) ?? "")
                        Spacer()
                        Button(project.rootURL == nil ? "Choose…" : "Change…") { chooseFolder(project) }
                    }
                    Text(project.rootURL == nil
                         ? "Or drop a folder from Finder right on the blob"
                         : "Drop more folders on the blob to link them")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(project.agentKind.displayName).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("More…") {
                        commitName()
                        if let project = model.project(projectId) { onMore(project) }
                    }
                    Button("Done", action: close)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .tint(project.color.swiftUIColor.opacity(0.7))
                }
            }
            .padding(16)
            .frame(width: 320)
            .background(VisualEffectBackground(material: .hudWindow)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(project.color.swiftUIColor.opacity(0.4)))
            .environment(\.colorScheme, .dark)
            .onAppear {
                name = AppModel.hasTemporaryName(project) ? "" : project.name
                focused = true
            }
        }
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var project = model.project(projectId), project.name != trimmed else { return }
        project.name = trimmed
        model.save(project)
    }

    private func close() {
        commitName()
        onClose()
    }

    private func chooseFolder(_ project: Project) {
        commitName()
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "The folder of the project “\(model.project(projectId)?.name ?? project.name)”")
        guard panel.runModal() == .OK, let url = panel.url, var current = model.project(projectId) else { return }
        let wasTemporary = AppModel.hasTemporaryName(current)
        current.rootURL = url
        if wasTemporary, name.trimmingCharacters(in: .whitespaces).isEmpty {
            current.name = url.lastPathComponent
        }
        model.save(current)
    }
}
