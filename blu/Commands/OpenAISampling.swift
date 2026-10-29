import Foundation

/// What a Responses API model takes to keep its answers steady (D40): `temperature: 0` (older models),
/// `reasoning.effort` (reasoning models; the allowed efforts differ per model), or neither.
nonisolated enum Sampling: Hashable, Sendable {
    case temperature
    case reasoning(effort: String)
    case plain

    /// Efforts from the cheapest; the API lists the allowed ones in its error.
    static let efforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    /// The first try for a model never seen before: models before reasoning take a temperature, the rest an effort.
    static func guess(_ model: String, effort: String) -> Sampling {
        model.hasPrefix("gpt-3") || model.hasPrefix("gpt-4") ? .temperature : .reasoning(effort: effort)
    }

    func apply(to body: inout [String: Any]) {
        body["temperature"] = nil
        body["reasoning"] = nil
        switch self {
        case .temperature: body["temperature"] = 0 // the same words should give the same command
        case .reasoning(let effort): body["reasoning"] = ["effort": effort]
        case .plain: break
        }
    }

    /// The next try after a 400 `error` object, or nil when the error is about something else.
    func corrected(by error: [String: Any], effort wanted: String) -> Sampling? {
        let param = error["param"] as? String ?? ""
        let code = error["code"] as? String ?? ""
        let message = error["message"] as? String ?? ""
        if param == "temperature" {
            return self == .temperature ? .reasoning(effort: wanted) : nil
        }
        guard param.hasPrefix("reasoning") else { return nil }
        if code == "unsupported_value", let effort = Self.nearest(to: wanted, allowed: Self.allowed(in: message)) {
            return .reasoning(effort: effort)
        }
        // The model takes no reasoning parameter at all.
        return self == .temperature ? .plain : .temperature
    }

    /// "Supported values are: 'low', 'medium', and 'high'." → ["low", "medium", "high"].
    static func allowed(in message: String) -> [String] {
        guard let start = message.range(of: "Supported values are:") else { return [] }
        // Quoted words alternate with separators: 'low', 'medium', and 'high'.
        return message[start.upperBound...].split(separator: "'").enumerated()
            .filter { $0.offset % 2 == 1 }.map { String($0.element) }
    }

    /// The wanted effort if allowed, else the nearest allowed one above it, else the highest below.
    static func nearest(to wanted: String, allowed: [String]) -> String? {
        let known = allowed.filter(efforts.contains)
        guard !known.isEmpty else { return allowed.first }
        let rank = efforts.firstIndex(of: wanted) ?? efforts.firstIndex(of: "low")!
        let ranked = known.compactMap { effort in efforts.firstIndex(of: effort).map { ($0, effort) } }
        return ranked.filter { $0.0 >= rank }.min { $0.0 < $1.0 }?.1 ?? ranked.max { $0.0 < $1.0 }?.1
    }

    var stored: String {
        switch self {
        case .temperature: "temperature"
        case .reasoning(let effort): "reasoning:\(effort)"
        case .plain: "plain"
        }
    }

    init?(stored: String) {
        switch stored {
        case "temperature": self = .temperature
        case "plain": self = .plain
        default:
            guard stored.hasPrefix("reasoning:") else { return nil }
            self = .reasoning(effort: String(stored.dropFirst("reasoning:".count)))
        }
    }
}

/// What worked for each model, so only the first request ever pays for a correction. Kept in `UserDefaults`
/// (`modelSampling`) across launches; nil defaults keep it in memory (tests).
nonisolated final class SamplingMemory: @unchecked Sendable {
    static let shared = SamplingMemory(defaults: .standard)
    static let defaultsKey = "modelSampling"

    private let lock = NSLock()
    private let defaults: UserDefaults?
    private var known: [String: Sampling]

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        let stored = defaults?.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        known = stored.compactMapValues(Sampling.init(stored:))
    }

    /// The key includes the wanted effort: a model asked for another effort learns again.
    func sampling(for model: String, effort: String = OpenAIResponsesModel.defaultEffort) -> Sampling? {
        lock.withLock { known["\(model)|\(effort)"] }
    }

    func remember(_ sampling: Sampling, for model: String, effort: String = OpenAIResponsesModel.defaultEffort) {
        let snapshot: [String: String]? = lock.withLock {
            guard known["\(model)|\(effort)"] != sampling else { return nil }
            known["\(model)|\(effort)"] = sampling
            return known.mapValues(\.stored)
        }
        if let snapshot { defaults?.set(snapshot, forKey: Self.defaultsKey) }
    }
}
