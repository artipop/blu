import Foundation

/// Which blu this is. The Debug configuration is "blu dev" with its own bundle identifier (`art.shaburov.blu.dev`),
/// so a development build never touches the data of the blu in /Applications: its own folder, Keychain items,
/// defaults and log subsystem, all derived from the bundle identifier (D44).
nonisolated enum AppIdentity {
    /// The bundle identifier of the release build.
    static let releaseIdentifier = "art.shaburov.blu"

    /// The release identifier until December 2026.
    static let formerReleaseIdentifier = "org.deffun.blu"

    /// What `name` (a bundle identifier or a Keychain service) was called then; nil when it was not ours.
    static func formerName(of name: String) -> String? {
        name.hasPrefix(releaseIdentifier) ? formerReleaseIdentifier + name.dropFirst(releaseIdentifier.count) : nil
    }

    /// Copies the settings kept under the former identifier, once: only while there are none under the current one.
    static func adoptFormerSettings(_ defaults: UserDefaults = .standard) {
        guard let former = formerName(of: bundleIdentifier),
              defaults.persistentDomain(forName: bundleIdentifier)?.isEmpty ?? true,
              let settings = defaults.persistentDomain(forName: former), !settings.isEmpty else { return }
        defaults.setPersistentDomain(settings, forName: bundleIdentifier)
    }

    /// `art.shaburov.blu` or `art.shaburov.blu.dev`. Tests run inside the Debug app, so they see the dev one.
    static let bundleIdentifier = Bundle.main.bundleIdentifier ?? releaseIdentifier

    /// What follows the release identifier: "" for the release build, ".dev" for the development one.
    static var suffix: String {
        bundleIdentifier.hasPrefix(releaseIdentifier) ? String(bundleIdentifier.dropFirst(releaseIdentifier.count)) : ""
    }

    /// The name people see: "blu", "blu dev".
    static var displayName: String { suffix.isEmpty ? "blu" : "blu" + suffix.replacingOccurrences(of: ".", with: " ") }

    /// The folder in Application Support: `blu`, `blu.dev`.
    static var dataFolderName: String { "blu" + suffix }

    /// Keychain service for one kind of secret: `art.shaburov.blu.openai`, `art.shaburov.blu.dev.openai`.
    static func keychainService(_ kind: String) -> String { "\(bundleIdentifier).\(kind)" }

    /// The unified-log subsystem; `subsystem BEGINSWITH "art.shaburov.blu"` shows both builds.
    static var logSubsystem: String { bundleIdentifier }
}
