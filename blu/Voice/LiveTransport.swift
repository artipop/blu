import Foundation

/// A text WebSocket to a voice provider. Injected so tests can drive the session without the network.
nonisolated protocol LiveTransport: AnyObject, Sendable {
    func connect() async throws
    func send(_ text: String) async throws
    /// Next text message; throws when the connection is gone.
    func receive() async throws -> String
    func close()
}

/// The server refused the key before the socket opened: trying again won't help.
nonisolated struct LiveKeyRefused: Error, Equatable {
    var status: Int
}

nonisolated final class URLSessionLiveTransport: LiveTransport, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(url: URL, headers: [String: String]) {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        task = URLSession.shared.webSocketTask(with: request)
        task.maximumMessageSize = 8 * 1024 * 1024
    }

    func connect() async throws { task.resume() }

    func send(_ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw refused ?? error }
    }

    func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case .string(let text): return text
            case .data(let data): return String(decoding: data, as: UTF8.self)
            @unknown default: return ""
            }
        } catch { throw refused ?? error }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }

    private var refused: (any Error)? {
        guard let status = (task.response as? HTTPURLResponse)?.statusCode, status == 401 || status == 403 else { return nil }
        return LiveKeyRefused(status: status)
    }
}
