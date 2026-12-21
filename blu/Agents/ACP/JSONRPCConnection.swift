// Adapted from Savoia (https://github.com/artipop/savoia/tree/main/Savoia/ACP)
import Foundation

/// A JSON-RPC 2.0 peer over newline-delimited JSON (the ACP transport). Both sides can send requests:
/// ACP needs that for `session/request_permission`.
actor JSONRPCConnection {
    typealias RequestHandler = @Sendable (_ method: String, _ params: ACPJSON?) async throws -> ACPJSON
    typealias NotificationHandler = @Sendable (_ method: String, _ params: ACPJSON?) async -> Void

    private let input: FileHandle
    private let output: FileHandle
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<ACPJSON, Error>] = [:]
    private var requestHandler: RequestHandler?
    private var notificationHandler: NotificationHandler?
    /// Requests from the peer that are still being handled, by their id.
    private var incoming: [String: Task<Void, Never>] = [:]
    /// Answer messages that ACP v2 forbids (a batch, a request with a null id) with "invalid request". In v1 they
    /// are ignored.
    private var rejectsInvalidMessages = false
    private var readerTask: Task<Void, Never>?
    private(set) var isClosed = false
    /// Runs once, when the peer goes away or `close()` is called.
    private var onClose: (@Sendable () -> Void)?

    init(input: FileHandle, output: FileHandle) {
        self.input = input
        self.output = output
    }

    /// Starts reading the peer's output. Call once after construction.
    func start() {
        guard readerTask == nil else { return }
        let lines = LineReader.lines(of: input)
        readerTask = Task { [weak self] in
            for await line in lines {
                guard let self else { return }
                await self.receive(line: line)
            }
            await self?.close()
        }
    }

    func setHandlers(request: RequestHandler?, notification: NotificationHandler?) {
        requestHandler = request
        notificationHandler = notification
    }

    func rejectInvalidMessages() { rejectsInvalidMessages = true }

    func setOnClose(_ handler: (@Sendable () -> Void)?) {
        if isClosed { handler?() } else { onClose = handler }
    }

    // MARK: Outgoing

    func request(_ method: String, params: ACPJSON? = nil) async throws -> ACPJSON {
        guard !isClosed else { throw JSONRPCError.connectionClosed }
        let id = nextID
        nextID += 1
        var envelope: [String: ACPJSON] = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method)]
        if let params { envelope["params"] = params }
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try write(.object(envelope))
            } catch {
                pending[id] = nil
                continuation.resume(throwing: error)
            }
        }
    }

    func notify(_ method: String, params: ACPJSON? = nil) throws {
        guard !isClosed else { throw JSONRPCError.connectionClosed }
        var envelope: [String: ACPJSON] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { envelope["params"] = params }
        try write(.object(envelope))
    }

    private func respond(id: ACPJSON, result: ACPJSON) throws {
        try write(.object(["jsonrpc": "2.0", "id": id, "result": result]))
    }

    private func respond(id: ACPJSON, error: JSONRPCError) throws {
        try write(.object(["jsonrpc": "2.0", "id": id, "error": try ACPJSON(encoding: error)]))
    }

    private func write(_ value: ACPJSON) throws {
        guard !isClosed else { throw JSONRPCError.connectionClosed }
        var data = try JSONEncoder().encode(value)
        data.append(0x0A)
        try output.write(contentsOf: data)
    }

    // MARK: Incoming

    /// The peer stopped waiting for a request of its own (`$/cancel_request`): the handler's task is cancelled and
    /// answers in its own way. An unknown or answered id is ignored.
    func cancelIncoming(id: ACPJSON) {
        incoming[id.description]?.cancel()
    }

    private func receive(line: String) async {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let message = try? JSONDecoder().decode(ACPJSON.self, from: Data(trimmed.utf8)) else { return }
        if rejectsInvalidMessages, message.arrayValue != nil || (message["method"] != nil && message["id"]?.isNull == true) {
            try? respond(id: .null, error: .invalidRequest)
            return
        }
        guard let object = message.objectValue else { return }

        if let method = object["method"]?.stringValue {
            let params = object["params"]
            if let id = object["id"], !id.isNull {
                // Request from the peer: answered concurrently (a permission request waits for the user).
                let handler = requestHandler
                incoming[id.description] = Task {
                    defer { self.incoming[id.description] = nil }
                    do {
                        guard let handler else { throw JSONRPCError.methodNotFound(method) }
                        let result = try await handler(method, params)
                        try self.respond(id: id, result: result)
                    } catch let error as JSONRPCError {
                        try? self.respond(id: id, error: error)
                    } catch {
                        try? self.respond(id: id, error: .internalError(error.localizedDescription))
                    }
                }
            } else {
                // In order, before any later response: the last message chunk must land before the turn's answer.
                await notificationHandler?(method, params)
            }
        } else if let id = object["id"]?.intValue, let continuation = pending.removeValue(forKey: id) {
            if let error = object["error"], let rpcError = try? error.decode(JSONRPCError.self) {
                continuation.resume(throwing: rpcError)
            } else {
                continuation.resume(returning: object["result"] ?? .null)
            }
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        readerTask?.cancel()
        for (_, continuation) in pending { continuation.resume(throwing: JSONRPCError.connectionClosed) }
        pending.removeAll()
        onClose?()
        onClose = nil
    }
}

/// Newline-delimited reader with a thread per handle (`FileHandle.bytes` serializes all handles on one actor).
nonisolated enum LineReader {
    static func lines(of handle: FileHandle) -> AsyncStream<String> {
        AsyncStream { continuation in
            let thread = Thread {
                let fd = handle.fileDescriptor
                var pending = Data()
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    let count = read(fd, &buffer, buffer.count)
                    guard count > 0 else { break }
                    pending.append(buffer, count: count)
                    while let newline = pending.firstIndex(of: 0x0A) {
                        let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                        pending.removeSubrange(pending.startIndex...newline)
                        continuation.yield(line)
                    }
                }
                if !pending.isEmpty { continuation.yield(String(decoding: pending, as: UTF8.self)) }
                continuation.finish()
            }
            thread.name = "blu.jsonrpc.reader"
            thread.start()
        }
    }
}
