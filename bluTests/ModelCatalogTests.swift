import Foundation
import Testing
@testable import blu

/// Shapes of `GET /v1/models` items (D40): only id, created, owned_by and shutdown_date.
private let listed: [[String: Any]] = [
    ["id": "gpt-4.1-mini", "created": 1_744_329_600, "shutdown_date": "2027-01-14"],
    ["id": "gpt-4.1-mini-2025-04-14", "created": 1_744_329_600, "shutdown_date": "2027-01-14"],
    ["id": "gpt-5.4-mini", "created": 1_773_446_400, "shutdown_date": NSNull()],
    ["id": "gpt-5.4-mini-2026-03-17", "created": 1_773_446_400, "shutdown_date": NSNull()],
    ["id": "gpt-6-luna", "created": 1_789_430_400, "shutdown_date": NSNull()],
    ["id": "gpt-3.5-turbo", "created": 1_677_628_800, "shutdown_date": "2026-10-23"],
    ["id": "gpt-4", "created": 1_687_824_000, "shutdown_date": "2026-10-23"],
    ["id": "o3", "created": 1_744_243_200, "shutdown_date": "2026-12-11"],
    ["id": "gpt-live-1", "created": 1_789_516_800, "shutdown_date": NSNull()],
    ["id": "gpt-live-1.2", "created": 1_797_552_000, "shutdown_date": NSNull()],
    ["id": "gpt-live-transcribe", "created": 1_785_110_400, "shutdown_date": NSNull()],
    ["id": "gpt-realtime-2.1", "created": 1_782_259_200, "shutdown_date": NSNull()],
    ["id": "gpt-image-2", "created": 1_776_384_000, "shutdown_date": NSNull()],
    ["id": "text-embedding-3-small", "created": 1_705_968_000, "shutdown_date": NSNull()],
    ["id": "gpt-4o-mini-tts", "created": 1_742_428_800, "shutdown_date": "2027-01-06"],
]

private let now = ISO8601DateFormatter().date(from: "2026-10-30T00:00:00Z")!

nonisolated private struct FakeProvider: ModelProvider {
    var id = "fake"
    var isConfigured = true
    var models: [ModelInfo]?
    var preferredCommands: [String] = []

    func fetchModels() async throws -> [ModelInfo] {
        guard let models else { throw CommandParseError(message: "offline") }
        return models
    }
    func supports(_ model: ModelInfo, _ capability: ModelCapability) -> Bool {
        OpenAIModelProvider.supports(model.id, capability)
    }
    func preferred(_ capability: ModelCapability) -> [String] { capability == .structuredOutput ? preferredCommands : [] }
    func fallback(_ capability: ModelCapability) -> String? { capability == .structuredOutput ? "built-in" : "built-in-voice" }
}

@Suite("Model list")
struct ModelListTests {
    @Test func decodesTheListAndTheShutdownDates() {
        let models = OpenAIModelProvider.decode(listed)
        #expect(models.count == listed.count)
        let old = models.first { $0.id == "gpt-4.1-mini" }
        #expect(old?.isRetiring == true)
        #expect(old?.isRetired(at: now) == false)
        #expect(models.first { $0.id == "gpt-3.5-turbo" }?.isRetired(at: now) == true)
        #expect(models.first { $0.id == "gpt-5.4-mini" }?.shutdown == nil)
        #expect(models.first { $0.id == "gpt-6-luna" }?.created == Date(timeIntervalSince1970: 1_789_430_400))
    }

    @Test func commandsNeedSchemaOutputAndVoiceNeedsALiveModel() {
        let commands = listed.compactMap { $0["id"] as? String }.filter { OpenAIModelProvider.supports($0, .structuredOutput) }
        #expect(Set(commands) == ["gpt-4.1-mini", "gpt-4.1-mini-2025-04-14", "gpt-5.4-mini", "gpt-5.4-mini-2026-03-17",
                                  "gpt-6-luna", "o3"])
        let voice = listed.compactMap { $0["id"] as? String }.filter { OpenAIModelProvider.supports($0, .liveVoice) }
        #expect(voice == ["gpt-live-1", "gpt-live-1.2"])
    }

    @Test func automaticIsTheFirstFreshPreference() {
        let models = OpenAIModelProvider.decode(listed).filter { OpenAIModelProvider.supports($0.id, .structuredOutput) }
        // An old preference is skipped even when it comes first.
        #expect(ModelChoice.resolve(saved: nil, listed: models, preferred: ["gpt-4.1-mini", "gpt-5.4-mini"],
                                    fallback: "x", now: now) == "gpt-5.4-mini")
        // No preference listed: the newest model that is not old.
        #expect(ModelChoice.resolve(saved: nil, listed: models, preferred: ["gone"], fallback: "x", now: now) == "gpt-6-luna")
        // Nothing usable: the fallback.
        #expect(ModelChoice.resolve(saved: nil, listed: [], preferred: [], fallback: "x", now: now) == "x")
    }

    @Test func noListMeansThePickOrTheFallback() {
        #expect(ModelChoice.resolve(saved: nil, listed: nil, preferred: ["a"], fallback: "x") == "x")
        #expect(ModelChoice.resolve(saved: "mine", listed: nil, preferred: ["a"], fallback: "x") == "mine")
    }

    @Test func aPickHoldsWhileItIsServed() {
        let models = OpenAIModelProvider.decode(listed)
        // Retiring but served: the user's explicit choice stays (Settings warns).
        #expect(ModelChoice.resolve(saved: "gpt-4.1-mini", listed: models, preferred: ["gpt-5.4-mini"],
                                    fallback: "x", now: now) == "gpt-4.1-mini")
        // Switched off or gone: back to automatic.
        #expect(ModelChoice.resolve(saved: "gpt-3.5-turbo", listed: models, preferred: ["gpt-5.4-mini"],
                                    fallback: "x", now: now) == "gpt-5.4-mini")
        #expect(ModelChoice.resolve(saved: "gone", listed: models, preferred: ["gpt-5.4-mini"],
                                    fallback: "x", now: now) == "gpt-5.4-mini")
    }

    @Test func snapshotsAreHiddenBehindTheirAlias() {
        #expect(ModelCatalog.alias(of: "gpt-5.4-mini-2026-03-17") == "gpt-5.4-mini")
        #expect(ModelCatalog.alias(of: "gpt-5.4-mini") == nil)
    }

    @Test func gpt41MiniIsNotTheDefaultAnyMore() {
        let models = OpenAIModelProvider.decode(listed)
        let provider = OpenAIModelProvider(secrets: InMemorySecretStore(nil))
        let capable = models.filter { provider.supports($0, .structuredOutput) }
        let automatic = ModelChoice.resolve(saved: nil, listed: capable, preferred: provider.preferred(.structuredOutput),
                                            fallback: provider.fallback(.structuredOutput), now: now)
        #expect(automatic != "gpt-4.1-mini")
        #expect(models.first { $0.id == automatic }?.isRetiring == false)
        #expect(!OpenAIModelProvider.preferredCommandModels.contains("gpt-4.1-mini"))
        #expect(OpenAIModelProvider.fallbackCommandModel != "gpt-4.1-mini")
    }
}

@Suite("Gemini models")
struct GeminiModelListTests {
    @Test func onlyVoiceModelsThatTakeTextDuringTheSession() {
        let models = GeminiModelProvider.decode([
            ["name": "models/gemini-live-1", "displayName": "Gemini Live 1"],
            ["name": "models/gemini-live-duplex-1"], ["name": "models/gemini-4-live"],
            ["name": "models/gemini-transcribe-live-1"], ["name": "models/gemini-helium"], ["displayName": "no name"],
        ])
        #expect(models.count == 5)
        let provider = GeminiModelProvider(secrets: InMemorySecretStore(nil))
        #expect(models.filter { provider.supports($0, .liveVoice) }.map(\.id) == ["gemini-live-1"])
        #expect(models.allSatisfy { !provider.supports($0, .structuredOutput) && !provider.supports($0, .decisions) })
        #expect(!provider.isConfigured)
        #expect(provider.fallback(.liveVoice) == nil)
    }

    @Test func theModelNamesItsVoiceProvider() {
        #expect(VoiceProvider(model: "gemini-live-1") == .gemini)
        #expect(VoiceProvider(model: OpenAIModelProvider.fallbackVoiceModel) == .openai)
    }
}

@Suite("Model catalog")
@MainActor
struct ModelCatalogTests {
    private func temp() throws -> URL {
        try makeTempDirectory("blu-models").appendingPathComponent("models.json")
    }

    @Test func refreshesCachesAndSurvivesNoNetwork() async throws {
        let url = try temp()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let online = FakeProvider(models: OpenAIModelProvider.decode(listed), preferredCommands: ["gpt-5.4-mini"])
        let catalog = ModelCatalog(providers: [online], cacheURL: url, defaults: defaults, now: { now })
        #expect(catalog.resolved(.commands) == "built-in")
        await catalog.refresh()
        #expect(catalog.lastError == nil)
        #expect(catalog.resolved(.commands) == "gpt-5.4-mini")
        #expect(catalog.resolved(.voice) == "gpt-live-1.2")
        #expect(catalog.available(.commands).map(\.id) == ["gpt-5.4-mini", "gpt-6-luna", "gpt-4.1-mini", "o3"])

        // Next launch, offline: the cached list is still there and the failed refresh keeps it.
        let offline = ModelCatalog(providers: [FakeProvider(models: nil, preferredCommands: ["gpt-5.4-mini"])],
                                   cacheURL: url, defaults: defaults, now: { now })
        #expect(offline.resolved(.commands) == "gpt-5.4-mini")
        await offline.refresh()
        #expect(offline.lastError != nil)
        #expect(offline.resolved(.commands) == "gpt-5.4-mini")

        // The same choice without the catalog object (tests and evals use this).
        #expect(ModelChoice.effective(.commands, providers: [online], cacheURL: url, defaults: defaults, now: now)
                == "gpt-5.4-mini")
    }

    /// A provider without its key is neither asked nor listed, and its models are only ever picked by hand.
    @Test func anOptionalProviderComesAndGoesWithItsKey() async throws {
        let url = try temp()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let openai = FakeProvider(models: OpenAIModelProvider.decode(listed))
        let second = FakeProvider(id: "second", models: [ModelInfo(id: "gpt-live-other")])
        let catalog = ModelCatalog(providers: [openai, second], cacheURL: url, defaults: defaults, now: { now })
        await catalog.refresh()
        #expect(catalog.available(.voice).contains { $0.id == "gpt-live-other" })
        #expect(catalog.automatic(.voice) != "gpt-live-other")
        catalog.pick("gpt-live-other", for: .voice)
        #expect(catalog.resolved(.voice) == "gpt-live-other")

        let keyless = ModelCatalog(providers: [openai, FakeProvider(id: "second", isConfigured: false)], cacheURL: url,
                                   defaults: defaults, now: { now })
        await keyless.refresh()
        #expect(keyless.lastError == nil)
        #expect(keyless.resolved(.voice) == keyless.automatic(.voice))
    }

    @Test func thePickIsRemembered() async throws {
        let url = try temp()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let provider = FakeProvider(models: OpenAIModelProvider.decode(listed), preferredCommands: ["gpt-5.4-mini"])
        let catalog = ModelCatalog(providers: [provider], cacheURL: url, defaults: defaults, now: { now })
        await catalog.refresh()
        catalog.pick("gpt-6-luna", for: .commands)
        #expect(catalog.resolved(.commands) == "gpt-6-luna")
        #expect(ModelCatalog(providers: [provider], cacheURL: url, defaults: defaults, now: { now })
            .resolved(.commands) == "gpt-6-luna")
        catalog.pick(nil, for: .commands)
        #expect(catalog.saved(.commands) == nil)
        #expect(catalog.resolved(.commands) == "gpt-5.4-mini")
    }
}

// MARK: Request parameters

@Suite("Responses API parameters")
struct SamplingTests {
    @Test func readsTheAllowedEffortsFromTheError() {
        let message = "Unsupported value: 'none' is not supported with the 'gpt-6.1-sol' model. Supported values are: 'low', 'medium', 'high', 'xhigh', and 'max'."
        #expect(Sampling.allowed(in: message) == ["low", "medium", "high", "xhigh", "max"])
        #expect(Sampling.nearest(to: "none", allowed: ["low", "medium"]) == "low")
        #expect(Sampling.nearest(to: "low", allowed: ["none", "low", "medium"]) == "low")
        #expect(Sampling.nearest(to: "low", allowed: ["medium"]) == "medium")
        #expect(Sampling.nearest(to: "high", allowed: ["low", "medium"]) == "medium")
    }

    @Test func correctsByTheErrorParameter() {
        let noTemperature: [String: Any] = ["param": "temperature", "message": "Unsupported parameter: 'temperature' is not supported with this model."]
        #expect(Sampling.temperature.corrected(by: noTemperature, effort: "low") == .reasoning(effort: "low"))
        let noReasoning: [String: Any] = ["param": "reasoning.effort", "code": "unsupported_parameter",
                                          "message": "Unsupported parameter: 'reasoning.effort' is not supported with this model."]
        #expect(Sampling.reasoning(effort: "low").corrected(by: noReasoning, effort: "low") == .temperature)
        let onlyMedium: [String: Any] = ["param": "reasoning.effort", "code": "unsupported_value",
                                         "message": "Unsupported value: 'low' is not supported with the 'x' model. Supported values are: 'medium'."]
        #expect(Sampling.reasoning(effort: "low").corrected(by: onlyMedium, effort: "low") == .reasoning(effort: "medium"))
        #expect(Sampling.temperature.corrected(by: ["param": "input"], effort: "low") == nil)
    }

    @Test func firstGuess() {
        #expect(Sampling.guess("gpt-4.1-mini", effort: "low") == .temperature)
        #expect(Sampling.guess("gpt-6-luna", effort: "low") == .reasoning(effort: "low"))
        #expect(Sampling.guess("o3", effort: "low") == .reasoning(effort: "low"))
    }
}

/// Answers Responses API requests like a model that takes only some parameters.
nonisolated private final class FakeResponsesAPI: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var allowedEfforts: [String]? = ["medium", "high"]
    nonisolated(unsafe) static var bodies: [[String: Any]] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let data = request.httpBodyStream.map(Self.read) ?? request.httpBody ?? Data()
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        Self.lock.withLock { Self.bodies.append(body) }
        let (status, answer) = Self.answer(body)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func answer(_ body: [String: Any]) -> (Int, [String: Any]) {
        if body["temperature"] != nil, allowedEfforts != nil {
            return (400, ["error": ["param": "temperature", "code": NSNull(),
                                    "message": "Unsupported parameter: 'temperature' is not supported with this model."]])
        }
        if let effort = (body["reasoning"] as? [String: Any])?["effort"] as? String {
            guard let allowed = allowedEfforts else {
                return (400, ["error": ["param": "reasoning.effort", "code": "unsupported_parameter",
                                        "message": "Unsupported parameter: 'reasoning.effort' is not supported with this model."]])
            }
            if !allowed.contains(effort) {
                let list = allowed.map { "'\($0)'" }.joined(separator: ", ")
                return (400, ["error": ["param": "reasoning.effort", "code": "unsupported_value",
                                        "message": "Unsupported value: '\(effort)' is not supported with the 'x' model. Supported values are: \(list)."]])
            }
        }
        return (200, ["output": [["type": "message", "content": [["type": "output_text", "text": #"{"a":"b"}"#]]]]])
    }

    static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

@Suite("Responses API model", .serialized)
struct OpenAIResponsesModelTests {
    private func model(_ name: String, memory: SamplingMemory) -> OpenAIResponsesModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeResponsesAPI.self]
        return OpenAIResponsesModel(model: name, secrets: InMemorySecretStore("sk-test"), memory: memory,
                                    session: URLSession(configuration: configuration))
    }

    private func ask(_ model: OpenAIResponsesModel) async throws -> String {
        try await model.respond(instructions: "i", input: "u", schemaName: "s", schema: #"{"type":"object"}"#)
    }

    private func sent() -> [String] {
        FakeResponsesAPI.lock.withLock {
            defer { FakeResponsesAPI.bodies = [] }
            return FakeResponsesAPI.bodies.map { body in
                if body["temperature"] != nil { return "temperature" }
                if let effort = (body["reasoning"] as? [String: Any])?["effort"] as? String { return effort }
                return "plain"
            }
        }
    }

    @Test func learnsTheParametersOnceAndRemembersThem() async throws {
        FakeResponsesAPI.allowedEfforts = ["medium", "high"]
        _ = sent()
        let memory = SamplingMemory(defaults: nil)
        // An older-looking name: temperature first, then the effort, then the nearest allowed effort.
        #expect(try await ask(model("gpt-4-like", memory: memory)) == #"{"a":"b"}"#)
        #expect(sent() == ["temperature", "low", "medium"])
        #expect(memory.sampling(for: "gpt-4-like") == .reasoning(effort: "medium"))
        _ = try await ask(model("gpt-4-like", memory: memory))
        #expect(sent() == ["medium"])
    }

    @Test func aModelWithoutReasoningGetsATemperature() async throws {
        FakeResponsesAPI.allowedEfforts = nil
        _ = sent()
        let memory = SamplingMemory(defaults: nil)
        _ = try await ask(model("new-model", memory: memory))
        #expect(sent() == ["low", "temperature"])
        #expect(memory.sampling(for: "new-model") == .temperature)
    }

    @Test func rememberedAcrossLaunches() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        SamplingMemory(defaults: defaults).remember(.reasoning(effort: "none"), for: "m")
        #expect(SamplingMemory(defaults: defaults).sampling(for: "m") == .reasoning(effort: "none"))
    }
}
