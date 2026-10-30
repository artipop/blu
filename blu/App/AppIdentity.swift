import Foundation

/// Which blu this is. The Debug configuration is "blu dev" with its own bundle identifier (`org.deffun.blu.dev`),
/// so a development build never touches the data of the blu in /Applications: its own folder, Keychain items,
/// defaults and log subsystem, all derived from the bundle identifier (D44).
nonisolated enum AppIdentity {
    /// The bundle identifier of the release build.
    static let releaseIdentifier = "org.deffun.blu"

    /// `org.deffun.blu` or `org.deffun.blu.dev`. Tests run inside the Debug app, so they see the dev one.
    static let bundleIdentifier = Bundle.main.bundleIdentifier ?? releaseIdentifier

    /// What follows the release identifier: "" for the release build, ".dev" for the development one.
    static var suffix: String {
        bundleIdentifier.hasPrefix(releaseIdentifier) ? String(bundleIdentifier.dropFirst(releaseIdentifier.count)) : ""
    }

    /// The name people see: "blu", "blu dev".
    static var displayName: String { suffix.isEmpty ? "blu" : "blu" + suffix.replacingOccurrences(of: ".", with: " ") }

    /// The folder in Application Support: `blu`, `blu.dev`.
    static var dataFolderName: String { "blu" + suffix }

    /// Keychain service for one kind of secret: `org.deffun.blu.openai`, `org.deffun.blu.dev.openai`.
    static func keychainService(_ kind: String) -> String { "\(bundleIdentifier).\(kind)" }

    /// The unified-log subsystem; `subsystem BEGINSWITH "org.deffun.blu"` shows both builds.
    static var logSubsystem: String { bundleIdentifier }
}
