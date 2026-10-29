import SwiftUI

/// For Codex/Claude: whether the ACP adapter is installed, and a button that opens the login in Terminal.
struct AgentStatusView: View {
    let kind: AgentKind
    var needsFolder = false
    @State private var status: AgentLogin.AdapterStatus = .checking

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                switch status {
                case .checking:
                    ProgressView().controlSize(.small)
                    Text("Checking the adapter…").foregroundStyle(.secondary)
                case .found(let path):
                    Label("Adapter found", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                case .missing(let command, let package):
                    Label(package.map { String(localized: "`\(command)` not found: install it with `npm i -g \($0)`") }
                              ?? String(localized: "`\(command)` not found"),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Spacer()
                LoginButton(kind: kind)
            }
            if needsFolder {
                Label("The agent needs a project folder", systemImage: "folder.badge.questionmark")
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .task(id: kind) {
            status = .checking
            status = await AgentLogin.adapterStatus(for: kind) ?? .checking
        }
    }
}

struct LoginButton: View {
    let kind: AgentKind
    var body: some View {
        Button("Sign in in Terminal") { AgentLogin.openTerminal(for: kind) }
            .help(AgentLogin.loginCommand(for: kind).map { String(localized: "Opens Terminal and runs `\($0)`") } ?? "")
    }
}
