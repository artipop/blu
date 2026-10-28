import Foundation

/// A text WebSocket to GPT-Live. Injected so tests can drive the session without the network.
nonisolated protocol LiveTransport: AnyObject, Sendable {
    func connect() async throws
    func send(_ text: String) async throws
    /// Next text message; throws when the connection is gone.
    func receive() async throws -> String
    func close()
}

nonisolated final class URLSessionLiveTransport: LiveTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(apiKey: String, url: URL = LiveProtocol.url) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 8 * 1024 * 1024
    }

    func connect() async throws { task.resume() }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }
}
