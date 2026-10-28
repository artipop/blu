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
                    Text("Проверяю адаптер…").foregroundStyle(.secondary)
                case .found(let path):
                    Label("Адаптер найден", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                case .missing(let command, let package):
                    Label("Не найден `\(command)`" + (package.map { ": npm i -g \($0)" } ?? ""),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                Spacer()
                LoginButton(kind: kind)
            }
            if needsFolder {
                Label("Агенту нужна папка проекта", systemImage: "folder.badge.questionmark")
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
        Button("Войти в Терминале") { AgentLogin.openTerminal(for: kind) }
            .help(AgentLogin.loginCommand(for: kind).map { "Откроет Терминал и выполнит `\($0)`" } ?? "")
    }
}
