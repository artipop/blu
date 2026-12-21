// Adapted from Savoia (https://github.com/artipop/savoia/tree/main/Savoia/ACP)
import Foundation

/// JSON-RPC 2.0 error object.
nonisolated struct JSONRPCError: Error, Codable, Sendable, Equatable, LocalizedError {
    var code: Int
    var message: String
    var data: ACPJSON?

    /// Readable text first: ACP adapters often put a placeholder in `message` and the real sentence in `data`.
    var errorDescription: String? {
        let headline = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let detail = Self.readable(data) else {
            return headline.isEmpty ? "Error \(code)" : "\(headline) (\(code))"
        }
        guard !headline.isEmpty, !Self.isPlaceholder(headline),
              !detail.localizedCaseInsensitiveContains(headline) else { return detail }
        return "\(headline): \(detail)"
    }

    /// The readable part of `data`, if the peer sent one.
    var detail: String? { Self.readable(data) }

    private static func readable(_ data: ACPJSON?) -> String? {
        switch data {
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .object(let fields):
            for key in ["details", "message", "error", "description", "reason"] {
                if let text = readable(fields[key]) { return text }
            }
            return nil
        default:
            return nil
        }
    }

    private static func isPlaceholder(_ headline: String) -> Bool {
        let stripped = headline.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".:! "))
        return ["error", "internal error", "internal", "request failed", "failed", "unknown error"].contains(stripped)
    }

    static let parseError = JSONRPCError(code: -32700, message: "Parse error")
    static let invalidRequest = JSONRPCError(code: -32600, message: "Invalid request")
    static func methodNotFound(_ method: String) -> JSONRPCError { .init(code: -32601, message: "Method not found: \(method)") }
    static func invalidParams(_ detail: String) -> JSONRPCError { .init(code: -32602, message: "Invalid params: \(detail)") }
    static func internalError(_ detail: String) -> JSONRPCError { .init(code: -32603, message: detail) }
    /// ACP: the request was cancelled before it took effect.
    static let requestCancelledCode = -32800
    /// ACP v2: no such session, or it isn't active on this connection.
    static let resourceNotFoundCode = -32002
    /// Local code (not sent by agents): the agent process went away. Distinct from ACP's -32000 `auth_required`.
    static let connectionClosedCode = -32099
    static let connectionClosed = JSONRPCError(code: connectionClosedCode, message: "Connection closed")

    var isConnectionClosed: Bool { code == Self.connectionClosedCode }
}
