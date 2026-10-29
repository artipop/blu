import AppKit
import Foundation

/// Sign-in for real agents happens in the system Terminal with the agent's own CLI (spec §4, D7, D18).
/// The app never reads tokens from CLI storage.
@MainActor
enum AgentLogin {
    nonisolated enum AdapterStatus: Equatable, Sendable {
        case checking
        case found(path: String)
        case missing(command: String, npmPackage: String?)
    }

    /// Looks the adapter binary up in the login-shell PATH (`command -v`).
    static func adapterStatus(for kind: AgentKind) async -> AdapterStatus? {
        guard let definition = ACPAgentDefinition.builtIn(kind) else { return nil }
        if let path = await LoginShell.which(definition.command) { return .found(path: path) }
        return .missing(command: definition.command, npmPackage: definition.npmPackage)
    }

    /// Single-quoted for zsh: the text is localized and may hold any character.
    private static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func loginCommand(for kind: AgentKind) -> String? {
        ACPAgentDefinition.builtIn(kind)?.loginCommand
    }

    /// Opens a new Terminal window running the agent's login command (a temporary `.command` script).
    @discardableResult
    static func openTerminal(for kind: AgentKind) -> Bool {
        guard let definition = ACPAgentDefinition.builtIn(kind), let command = definition.loginCommand else { return false }
        var script = "#!/bin/zsh -il\n"
        script += "echo \(shellQuoted(String(localized: "blu: signing in to \(definition.name)")))\n"
        if let hint = definition.loginHint {
            script += "echo \(shellQuoted(String(localized: "Once it starts: \(hint)")))\n"
        }
        script += "\(command)\n"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-blobs-login-\(kind.rawValue)-\(UUID().uuidString.prefix(6)).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            return false
        }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
