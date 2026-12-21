// Adapted from Savoia (https://github.com/artipop/savoia/tree/main/Savoia/ACP/AgentToolchain.swift)
import Foundation

/// The user's shell environment as a terminal would have it. nvm usually lives in `.zshrc`, so the PATH is taken
/// once from an interactive login shell and reused; commands then run in a plain `zsh -c` with that environment.
nonisolated enum LoginShell {
    private static let cache = Cache()

    static func environment() async -> [String: String] {
        if let cached = cache.value { return cached }
        let resolved = await Task.detached { resolve() }.value
        cache.value = resolved
        return resolved
    }

    /// `command -v <name>` in the login-shell environment; nil when not found.
    static func which(_ name: String) async -> String? {
        let env = await environment()
        return await Task.detached { () -> String? in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", "command -v \(name)"]
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            guard (try? process.run()) != nil else { return nil }
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return process.terminationStatus == 0 && !path.isEmpty ? path : nil
        }.value
    }

    private static func resolve() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDECODE") // Claude Code refuses to run nested
        let marker = "__BLU_ENV__"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-l", "-i", "-c", "echo \(marker); env"]
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return env }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard let range = output.range(of: marker + "\n") else { return env }
        for line in output[range.upperBound...].split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            guard !key.isEmpty, key != "CLAUDECODE" else { continue }
            env[key] = String(line[line.index(after: eq)...])
        }
        return env
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: String]?
        var value: [String: String]? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }
}
