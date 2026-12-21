import Foundation
import os

nonisolated let promptLog = Logger(subsystem: AppIdentity.logSubsystem, category: "prompts")

/// The two prompts a person may edit (D38): the rules of command parsing and of the voice dispatcher.
///
/// Built-in texts are `commands.md` and `voice.md` in the app bundle, in English: models follow English rules best,
/// and the answer language is the user's (the context carries `user_language`). Only the rules are editable: the
/// live context and the answer format are added by code as JSON, so an edit cannot break decoding.
nonisolated enum PromptKind: String, CaseIterable, Identifiable, Sendable {
    case commands
    case voice
    /// The rules of the conversation choice by a decision model (D46).
    case conversation
    /// Who the words said on a direct line are for (D50).
    case direct
    /// Whether the words only call a project, which opens a direct line (D50).
    case calls

    var id: String { rawValue }

    var title: String {
        switch self {
        case .commands: String(localized: "Command parsing")
        case .voice: String(localized: "Voice")
        case .conversation: String(localized: "Conversation choice")
        case .direct: String(localized: "Direct conversation")
        case .calls: String(localized: "Calling a blob")
        }
    }

    var summary: String {
        switch self {
        case .commands: String(localized: "How a phrase becomes a command: who it's for, what to do, which conversation it goes to and what the agent is told. Takes effect from the next phrase.")
        case .voice: String(localized: "How the voice dispatcher talks and what it does with the app's events. Takes effect the next time the voice connects.")
        case .conversation: String(localized: "How a decision model picks the agent conversation a phrase goes to, when that is turned on in Settings ▸ Models. Takes effect from the next phrase.")
        case .direct: String(localized: "How a decision model tells, during a direct conversation, whether a phrase is for the project or for the app. Takes effect from the next phrase.")
        case .calls: String(localized: "How a decision model tells that a phrase only calls a blob, so that it answers at once and a direct conversation begins. Takes effect from the next phrase.")
        }
    }

    /// Row id in `prompts`: fixed per kind, so every Mac edits the same synced row.
    var recordId: UUID {
        switch self {
        case .commands: UUID(uuidString: "6F1C2A10-0000-4000-8000-00000000C0DE")!
        case .voice: UUID(uuidString: "6F1C2A10-0000-4000-8000-0000000005EC")!
        case .conversation: UUID(uuidString: "6F1C2A10-0000-4000-8000-00000000C0A7")!
        case .direct: UUID(uuidString: "6F1C2A10-0000-4000-8000-00000000D1EC")!
        case .calls: UUID(uuidString: "6F1C2A10-0000-4000-8000-00000000CA11")!
        }
    }

    /// `<rawValue>.md`.
    var fileName: String { rawValue + ".md" }
}

/// Built-in prompt texts: `BLU_PROMPTS_DIR` (or the `promptsDirectory` default) when set — handy while editing
/// them in the repository and for evals — else the app bundle.
nonisolated enum BuiltInPrompts {
    private final class BundleToken {}

    static var overrideDirectory: URL? {
        let path = ProcessInfo.processInfo.environment["BLU_PROMPTS_DIR"]
            ?? UserDefaults.standard.string(forKey: "promptsDirectory")
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    static func text(_ kind: PromptKind) -> String {
        if let dir = overrideDirectory,
           let text = try? String(contentsOf: dir.appendingPathComponent(kind.fileName), encoding: .utf8) {
            return text
        }
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: kind.rawValue, withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            promptLog.fault("built-in prompt \(kind.fileName, privacy: .public) is missing from the bundle")
            return ""
        }
        return text
    }
}

/// A person's version of a prompt.
nonisolated struct StoredPrompt: Sendable, Equatable {
    var kind: PromptKind
    var text: String
    /// The built-in text the edit was made from: what a three-way merge needs when the built-in text changes.
    var baseText: String
    /// The built-in text changed and could not be merged in automatically: the person should look.
    var needsReview: Bool
    var updatedAt: Date
}

nonisolated protocol PromptStore: Sendable {
    func loadPrompt(_ kind: PromptKind) throws -> StoredPrompt?
    func savePrompt(_ prompt: StoredPrompt) throws
    func deletePrompt(_ kind: PromptKind) throws
}

/// The prompts in effect: a person's version from the database (synced between Macs), else the built-in text.
/// Read on every use, so an edit — local or synced — applies without a restart.
nonisolated final class PromptLibrary: @unchecked Sendable {
    struct State: Equatable, Sendable {
        var text: String
        var isCustom: Bool
        /// The built-in text changed under the edit and the merge had conflicts: the edit is kept as it was.
        var needsReview: Bool
        var updatedAt: Date?
    }

    enum UpdateOutcome: Equatable, Sendable {
        /// The built-in changes were merged into the person's version.
        case merged
        /// They conflict with it: the version is kept and marked for review.
        case needsReview
    }

    private let lock = NSLock()
    private var store: (any PromptStore)?
    private let builtIn: @Sendable (PromptKind) -> String

    init(store: (any PromptStore)? = nil, builtIn: @escaping @Sendable (PromptKind) -> String = { BuiltInPrompts.text($0) }) {
        self.store = store
        self.builtIn = builtIn
    }

    /// The database is opened after the parser is built (`AppModel.live`).
    func attach(_ store: any PromptStore) { lock.withLock { self.store = store } }

    private var currentStore: (any PromptStore)? { lock.withLock { store } }

    func builtInText(_ kind: PromptKind) -> String { builtIn(kind) }

    func rules(_ kind: PromptKind) -> String { state(kind).text }

    func state(_ kind: PromptKind) -> State {
        guard let stored = stored(kind) else {
            return State(text: builtIn(kind), isCustom: false, needsReview: false, updatedAt: nil)
        }
        return State(text: stored.text, isCustom: true, needsReview: stored.needsReview, updatedAt: stored.updatedAt)
    }

    private func stored(_ kind: PromptKind) -> StoredPrompt? {
        guard let stored = try? currentStore?.loadPrompt(kind),
              !stored.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return stored
    }

    /// Saves a person's text. The built-in text, or an empty one, means "no own version".
    func save(_ kind: PromptKind, text: String, now: Date = Date()) throws {
        guard let store = currentStore else { return }
        let current = builtIn(kind)
        if Self.same(text, current) || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try store.deletePrompt(kind)
            return
        }
        try store.savePrompt(StoredPrompt(kind: kind, text: text, baseText: current, needsReview: false, updatedAt: now))
    }

    /// Back to the built-in text.
    func reset(_ kind: PromptKind) throws { try currentStore?.deletePrompt(kind) }

    /// Keeps the person's text as it is and stops flagging it.
    func keepOwnVersion(_ kind: PromptKind, now: Date = Date()) throws {
        guard let store = currentStore, var stored = stored(kind) else { return }
        stored.baseText = builtIn(kind)
        stored.needsReview = false
        stored.updatedAt = now
        try store.savePrompt(stored)
    }

    /// After an update of the app: built-in texts that changed under a person's version are merged into it
    /// (three-way, like git). Conflicts leave the version untouched and flagged.
    @discardableResult
    func applyBuiltInUpdates(now: Date = Date()) -> [PromptKind: UpdateOutcome] {
        guard let store = currentStore else { return [:] }
        var outcomes: [PromptKind: UpdateOutcome] = [:]
        for kind in PromptKind.allCases {
            guard var stored = stored(kind), !stored.needsReview else { continue }
            let current = builtIn(kind)
            guard !Self.same(stored.baseText, current) else { continue }
            if let merged = ThreeWayMerge.merge(mine: stored.text, base: stored.baseText, theirs: current) {
                stored.text = merged
                stored.baseText = current
                outcomes[kind] = .merged
                promptLog.notice("prompt \(kind.rawValue, privacy: .public): merged the new built-in text")
            } else {
                stored.needsReview = true
                outcomes[kind] = .needsReview
                promptLog.notice("prompt \(kind.rawValue, privacy: .public): conflicts with the new built-in text")
            }
            stored.updatedAt = now
            do { try store.savePrompt(stored) } catch {
                promptLog.error("prompt \(kind.rawValue, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return outcomes
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `git merge-file`: the person's version, the text it was made from, and the new text. Nil on conflicts or when
/// git is not available — the caller then keeps the person's version.
nonisolated enum ThreeWayMerge {
    static func merge(mine: String, base: String, theirs: String) -> String? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("blu-merge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let mineURL = dir.appendingPathComponent("mine"), baseURL = dir.appendingPathComponent("base")
            let theirsURL = dir.appendingPathComponent("theirs")
            try mine.write(to: mineURL, atomically: true, encoding: .utf8)
            try base.write(to: baseURL, atomically: true, encoding: .utf8)
            try theirs.write(to: theirsURL, atomically: true, encoding: .utf8)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["merge-file", "-p", "--quiet", mineURL.path, baseURL.path, theirsURL.path]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            // The exit status is the number of conflicts; negative (> 127 here) is an error.
            guard process.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }
}
