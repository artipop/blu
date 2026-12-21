import Foundation
import Observation
import os

let modelsLog = Logger(subsystem: AppIdentity.logSubsystem, category: "models")

/// What a model is picked for (D40). Each role needs one capability from the model.
nonisolated enum ModelRole: String, CaseIterable, Sendable {
    /// Command parsing: strict JSON-schema output (`LanguageModel`).
    case commands
    /// The spoken conversation: a live session model; its provider runs the voice (D48).
    case voice
    /// Closed questions with probabilities, e.g. which conversation a phrase goes to (`DecisionModel`, D46).
    case decisions

    var capability: ModelCapability {
        switch self {
        case .commands: .structuredOutput
        case .voice: .liveVoice
        case .decisions: .decisions
        }
    }

    /// The user's choice in `UserDefaults`; empty or missing means "automatic".
    var defaultsKey: String {
        switch self {
        case .commands: "commandModel"
        case .voice: "voiceModel"
        case .decisions: "decisionModel"
        }
    }
}

nonisolated enum ModelCapability: String, Codable, Sendable {
    case structuredOutput
    case liveVoice
    case decisions
}

/// One model as a provider lists it.
nonisolated struct ModelInfo: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var created: Date?
    /// The provider announced the date it switches the model off: the model is old and is never picked by default.
    var shutdown: Date?

    var isRetiring: Bool { shutdown != nil }
    func isRetired(at now: Date) -> Bool { shutdown.map { $0 <= now } ?? false }
}

/// Where models come from: every `LanguageModel` / voice backend lists its models its own way
/// (OpenAI: `GET /v1/models`; an on-device model: whether it is available).
nonisolated protocol ModelProvider: Sendable {
    /// Stable id, the key of the cache.
    var id: String { get }
    /// Whether the user set the provider up (its key). One that isn't is skipped and lists nothing.
    var isConfigured: Bool { get }
    func fetchModels() async throws -> [ModelInfo]
    /// Whether the model can do what the capability needs. Providers rarely publish capabilities, so this may be
    /// a rule over the listed fields; a wrong guess shows up as the model's own error on first use.
    func supports(_ model: ModelInfo, _ capability: ModelCapability) -> Bool
    /// A short list of preferences, best first (chosen by evals). Only models of this provider.
    func preferred(_ capability: ModelCapability) -> [String]
    /// Used when the list never loaded.
    func fallback(_ capability: ModelCapability) -> String?
}

nonisolated extension ModelProvider {
    var isConfigured: Bool { true }
}

/// The default and the effective model of a role (pure, so tests can check every case).
nonisolated enum ModelChoice {
    /// - `saved`: the user's pick, nil for automatic.
    /// - `listed`: the capable models from a fresh or cached list, nil when the list never loaded.
    static func resolve(saved: String?, listed: [ModelInfo]?, preferred: [String], fallback: String?,
                        now: Date = Date()) -> String? {
        guard let listed else { return saved ?? fallback }
        let usable = listed.filter { !$0.isRetired(at: now) }
        // An explicit pick holds while the provider still serves it, even when it is retiring (Settings warns).
        if let saved, usable.contains(where: { $0.id == saved }) { return saved }
        return automatic(listed: usable, preferred: preferred) ?? fallback
    }

    /// The role's model over every provider's cached list. A pick unknown to every loaded list (or with no list
    /// at all) still goes through: the model's own error tells what's wrong.
    static func effective(_ role: ModelRole, saved: String?, snapshots: [String: ModelCatalog.Snapshot],
                          providers: [any ModelProvider], now: Date) -> String? {
        func capable(_ provider: any ModelProvider) -> [ModelInfo]? {
            snapshots[provider.id]?.models.filter { provider.supports($0, role.capability) }
        }
        if let saved {
            let owners = providers.filter { snapshots[$0.id] != nil }
            if owners.isEmpty { return saved }
            for provider in owners {
                let listed = capable(provider) ?? []
                guard listed.contains(where: { $0.id == saved }) else { continue }
                return resolve(saved: saved, listed: listed, preferred: provider.preferred(role.capability),
                               fallback: provider.fallback(role.capability), now: now)
            }
        }
        for provider in providers {
            if let model = resolve(saved: nil, listed: capable(provider), preferred: provider.preferred(role.capability),
                                   fallback: provider.fallback(role.capability), now: now) {
                return model
            }
        }
        return nil
    }

    /// Reads the cache and the pick without the catalog object (tests, evals, any thread).
    static func effective(_ role: ModelRole, providers: [any ModelProvider], cacheURL: URL,
                          defaults: UserDefaults, now: Date = Date()) -> String? {
        let snapshots = (try? Data(contentsOf: cacheURL))
            .flatMap { try? JSONDecoder().decode([String: ModelCatalog.Snapshot].self, from: $0) } ?? [:]
        let saved = defaults.string(forKey: role.defaultsKey).flatMap { $0.isEmpty ? nil : $0 }
        return effective(role, saved: saved, snapshots: snapshots, providers: providers, now: now)
    }

    /// The first preference that is listed and not old; else the newest model that is not old.
    static func automatic(listed: [ModelInfo], preferred: [String]) -> String? {
        let fresh = listed.filter { !$0.isRetiring }
        if let first = preferred.first(where: { id in fresh.contains { $0.id == id } }) { return first }
        return fresh.max { ($0.created ?? .distantPast) < ($1.created ?? .distantPast) }?.id
    }
}

/// The cached lists of every provider. Loaded from disk at once, refreshed in the background; a failed refresh
/// keeps what was there (no network, no key).
@MainActor
@Observable
final class ModelCatalog {
    nonisolated struct Snapshot: Codable, Sendable {
        var models: [ModelInfo]
        var fetchedAt: Date
    }

    private(set) var snapshots: [String: Snapshot] = [:]
    private(set) var isRefreshing = false
    private(set) var lastError: String?

    @ObservationIgnored let providers: [any ModelProvider]
    @ObservationIgnored private let cacheURL: URL?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    /// Bumped on every pick so SwiftUI re-reads `saved` (it lives in `UserDefaults`).
    private var picks = 0

    /// A refresh older than this runs again on the next `refreshIfStale`.
    @ObservationIgnored var maxAge: TimeInterval = 6 * 3600
    @ObservationIgnored var retryAfter: TimeInterval = 10 * 60
    @ObservationIgnored private var lastAttempt: Date?

    init(providers: [any ModelProvider], cacheURL: URL?, defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init) {
        self.providers = providers
        self.cacheURL = cacheURL
        self.defaults = defaults
        self.now = now
        if let cacheURL, let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode([String: Snapshot].self, from: data) {
            snapshots = cached
        }
    }

    nonisolated static var defaultCacheURL: URL { AppDatabase.directory.appendingPathComponent("models.json") }

    // MARK: Choice

    func saved(_ role: ModelRole) -> String? {
        _ = picks
        guard let value = defaults.string(forKey: role.defaultsKey), !value.isEmpty else { return nil }
        return value
    }

    /// nil: back to automatic.
    func pick(_ model: String?, for role: ModelRole) {
        if let model, !model.isEmpty { defaults.set(model, forKey: role.defaultsKey) }
        else { defaults.removeObject(forKey: role.defaultsKey) }
        picks += 1
        modelsLog.notice("\(role.rawValue, privacy: .public) model: \(model ?? "automatic", privacy: .public)")
    }

    /// The models that can play the role, from every provider with a list: preferences first, then the newest.
    /// Dated snapshots (`name-2026-03-17`) are hidden when their alias is listed.
    func available(_ role: ModelRole) -> [ModelInfo] {
        providers.flatMap { provider -> [ModelInfo] in
            guard let models = snapshots[provider.id]?.models else { return [] }
            let capable = models.filter { provider.supports($0, role.capability) && !$0.isRetired(at: now()) }
            let ids = Set(capable.map(\.id))
            let shown = capable.filter { model in Self.alias(of: model.id).map { !ids.contains($0) } ?? true }
            let preferred = provider.preferred(role.capability)
            return shown.sorted { a, b in
                let ra = preferred.firstIndex(of: a.id) ?? .max, rb = preferred.firstIndex(of: b.id) ?? .max
                if ra != rb { return ra < rb }
                if a.isRetiring != b.isRetiring { return !a.isRetiring }
                return (a.created ?? .distantPast) > (b.created ?? .distantPast)
            }
        }
    }

    /// What "automatic" means right now.
    func automatic(_ role: ModelRole) -> String? {
        ModelChoice.effective(role, saved: nil, snapshots: snapshots, providers: providers, now: now())
    }

    /// The model in effect: the user's pick while it is served, else automatic.
    func resolved(_ role: ModelRole) -> String? {
        ModelChoice.effective(role, saved: saved(role), snapshots: snapshots, providers: providers, now: now())
    }

    func info(_ id: String) -> ModelInfo? {
        for snapshot in snapshots.values { if let model = snapshot.models.first(where: { $0.id == id }) { return model } }
        return nil
    }

    var fetchedAt: Date? { snapshots.values.map(\.fetchedAt).max() }

    /// `gpt-5.4-mini-2026-03-17` → `gpt-5.4-mini`; nil when the id has no date suffix.
    nonisolated static func alias(of id: String) -> String? {
        guard let range = id.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) else { return nil }
        return String(id[..<range.lowerBound])
    }

    // MARK: Refresh

    /// Refreshes in the background when a list is older than `maxAge`; after a failure, not again for `retryAfter`.
    func refreshIfStale() {
        let oldest = providers.filter(\.isConfigured).map { snapshots[$0.id]?.fetchedAt ?? .distantPast }.min() ?? .distantPast
        guard now().timeIntervalSince(oldest) > maxAge,
              now().timeIntervalSince(lastAttempt ?? .distantPast) > retryAfter else { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        lastAttempt = now()
        defer { isRefreshing = false }
        var errors: [String] = []
        for provider in providers {
            guard provider.isConfigured else {
                snapshots[provider.id] = nil
                continue
            }
            do {
                let models = try await provider.fetchModels()
                snapshots[provider.id] = Snapshot(models: models, fetchedAt: now())
                modelsLog.notice("\(provider.id, privacy: .public): \(models.count) models")
            } catch {
                errors.append(error.localizedDescription)
                modelsLog.error("\(provider.id, privacy: .public) models: \(error.localizedDescription, privacy: .public)")
            }
        }
        lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        save()
    }

    private func save() {
        guard let cacheURL else { return }
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshots).write(to: cacheURL, options: .atomic)
        } catch {
            modelsLog.error("models cache: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// The command model in effect, looked up for every call: a new pick in Settings applies to the next command.
nonisolated struct SelectedOpenAIModel: LanguageModel {
    var secrets: any SecretStore
    var current: @Sendable () async -> String

    var displayName: String { "OpenAI" }

    func respond(instructions: String, input: String, schemaName: String, schema: String) async throws -> String {
        try await respondWithUsage(instructions: instructions, input: input, schemaName: schemaName, schema: schema).text
    }

    func respondWithUsage(instructions: String, input: String, schemaName: String, schema: String) async throws -> LanguageModelReply {
        let model = await current()
        return try await OpenAIResponsesModel(model: model, secrets: secrets)
            .respondWithUsage(instructions: instructions, input: input, schemaName: schemaName, schema: schema)
    }
}
