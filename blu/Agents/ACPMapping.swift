import Foundation

/// Pure ACP → blu mapping: stop reasons, permission options, errors. No I/O, unit-tested.
nonisolated enum ACPMapping {
    enum StopOutcome: Equatable, Sendable {
        case completed
        case cancelled
        case failed(String)
    }

    static func stopOutcome(_ stopReason: String) -> StopOutcome {
        switch stopReason {
        case "end_turn": .completed
        case "cancelled": .cancelled
        case "refusal": .failed(String(localized: "The agent refused the task"))
        case "max_tokens": .failed(String(localized: "The agent hit the token limit"))
        case "max_turn_requests": .failed(String(localized: "The agent used up its requests for the turn"))
        default: .failed(String(localized: "The agent stopped: \(stopReason)"))
        }
    }

    // MARK: Permissions

    /// Approve → first `allow_once`, else `allow_always`. Deny → `reject_once`, else `reject_always`, else cancelled.
    /// Never picks an allow option for a deny.
    static func permissionOutcome(options: [ACP.PermissionOption], decision: ApprovalDecision) -> ACP.RequestPermissionOutcome {
        let preference: [String] = switch decision {
        case .approve: ["allow_once", "allow_always"]
        case .approveAlways: ["allow_always", "allow_once"]
        case .deny: ["reject_once", "reject_always"]
        }
        for kind in preference {
            if let option = options.first(where: { $0.kind == kind }) { return .selected(optionId: option.optionId) }
        }
        return .cancelled
    }

    static func approvalSubject(_ request: ACP.RequestPermissionRequest) -> ApprovalSubject {
        let call = request.toolCall
        let paths = (call.locations ?? []).map(\.path) + (call.content ?? []).compactMap {
            if case .diff(let path, _, _) = $0 { return path } else { return nil }
        }
        return ApprovalSubject(tool: call.toolName, kind: call.kind, title: call.title,
                               paths: paths.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } })
    }

    static func permissionSummary(_ request: ACP.RequestPermissionRequest) -> String {
        let call = request.toolCall
        let action = call.title.map(ToolNames.display) ?? call.kind ?? String(localized: "an agent action")
        var text = String(localized: "Allow: \(action)")
        let paths = (call.locations ?? []).map(\.path) + (call.content ?? []).compactMap {
            if case .diff(let path, _, _) = $0 { return path } else { return nil }
        }
        let unique = paths.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if !unique.isEmpty { text += "\n" + String(localized: "Files: \(unique.prefix(5).joined(separator: ", "))") }
        if !request.options.isEmpty {
            text += "\n" + String(localized: "Agent's options: \(request.options.map(\.name).joined(separator: " / "))")
        }
        return text
    }

    // MARK: Errors

    static var loginPrefix: String { String(localized: "Sign-in needed") }

    static func loginRequiredMessage(_ definition: ACPAgentDefinition) -> String {
        let command = definition.loginCommand ?? definition.command
        var text = String(localized: "\(loginPrefix): run `\(command)` in Terminal")
        if let hint = definition.loginHint { text += " (\(hint))" }
        return text
    }

    /// Whether a task error asks the user to sign in (the result panel then offers the Terminal button).
    static func needsLogin(_ errorText: String?) -> Bool {
        errorText?.hasPrefix(loginPrefix) == true
    }

    /// ACP `auth_required` is -32000; adapters also wrap CLI messages about login in internal errors.
    static func isAuthError(code: Int?, message: String) -> Bool {
        if code == -32000 { return true }
        let lowered = message.lowercased()
        let markers = ["auth", "login", "log in", "sign in", "unauthorized", "not logged", "401"]
        return markers.contains { lowered.contains($0) }
    }

    static func isAuthError(_ error: Error) -> Bool {
        if let rpc = error as? JSONRPCError {
            if rpc.isConnectionClosed { return false }
            return isAuthError(code: rpc.code, message: rpc.errorDescription ?? rpc.message)
        }
        return false
    }

    /// Human-readable reason for a failed turn.
    static func failureMessage(_ error: Error, definition: ACPAgentDefinition, stderr: String) -> String {
        if isAuthError(error) { return loginRequiredMessage(definition) }
        let tail = stderr.split(separator: "\n", omittingEmptySubsequences: true).suffix(5).joined(separator: "\n")
        if let rpc = error as? JSONRPCError, rpc.isConnectionClosed {
            if stderr.contains("command not found") || stderr.contains("no such file or directory: \(definition.command)") {
                if let package = definition.npmPackage {
                    return String(localized: "`\(definition.command)` not found: install it with `npm i -g \(package)`")
                }
                return String(localized: "`\(definition.command)` not found")
            }
            let exited = String(localized: "The agent \(definition.name) exited")
            return tail.isEmpty ? exited : exited + ":\n\(tail)"
        }
        var message = error.localizedDescription
        if (error as? JSONRPCError)?.detail == nil, !tail.isEmpty, !message.contains(tail) {
            message += "\n\(tail)"
        }
        return message
    }
}

/// Accumulates one turn's `session/update`s: turns them into short progress lines, keeps the assistant text
/// for the summary and the edited files for artifacts.
nonisolated struct ACPTurnTranscript: Sendable {
    /// Everything the agent said this turn.
    private(set) var fullText = ""
    /// What the agent said after its last tool call — its final answer.
    private(set) var lastSegment = ""
    private var pendingLine = ""
    private var segmentClosed = false
    private var toolCalls: [String: ACP.ToolCall] = [:]
    private var toolOrder: [String] = []
    private var lastPlanLine: String?

    static let maxLineLength = 280
    /// Without a newline, a sentence end flushes the buffer once it is at least this long.
    static let sentenceFlushLength = 120
    static var emptySummary: String { String(localized: "The agent finished its turn without text") }

    init() {}

    mutating func apply(_ update: ACP.SessionUpdate) -> [String] {
        switch update {
        case .agentMessageChunk(let block):
            guard let text = block.plainText, !text.isEmpty else { return [] }
            if segmentClosed {
                segmentClosed = false
                lastSegment = ""
                if !fullText.isEmpty, !fullText.hasSuffix("\n") { fullText += "\n\n" }
            }
            fullText += text
            lastSegment += text
            pendingLine += text
            return takeCompleteLines()
        case .toolCall(let call):
            var lines = flush()
            closeSegment()
            if toolCalls[call.toolCallId] == nil { toolOrder.append(call.toolCallId) }
            toolCalls[call.toolCallId] = call
            lines.append(Self.toolLine(call))
            return lines
        case .toolCallUpdate(let update):
            let old = toolCalls[update.toolCallId]
            let merged = Self.merge(old, update)
            if old == nil { toolOrder.append(update.toolCallId) }
            toolCalls[update.toolCallId] = merged
            let statusChanged = old?.status != merged.status && (merged.status == "completed" || merged.status == "failed")
            let titleChanged = old?.title != merged.title && merged.title != nil
            guard old == nil || statusChanged || titleChanged else { return [] }
            var lines = flush()
            closeSegment()
            lines.append(Self.toolLine(merged))
            return lines
        case .plan(let entries):
            guard !entries.isEmpty else { return [] }
            let line = Self.truncate(String(localized: "Plan: \(entries.map { Self.planMarker($0.status) + $0.content }.joined(separator: "; "))"))
            guard line != lastPlanLine else { return [] }
            lastPlanLine = line
            return [line]
        case .agentThoughtChunk, .unknown:
            return []
        }
    }

    /// Whatever text is still buffered, as progress lines.
    mutating func flush() -> [String] {
        let rest = pendingLine
        pendingLine = ""
        return Self.lines(in: rest)
    }

    var summary: String {
        let last = lastSegment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty { return last }
        let all = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.isEmpty ? Self.emptySummary : all
    }

    nonisolated struct EditedFile: Equatable, Sendable {
        var path: String
        var hasDiff: Bool
    }

    /// Files the agent changed: diff content of tool calls, or locations of edit/delete/move tools. Failed calls are skipped.
    var editedFiles: [EditedFile] {
        var result: [EditedFile] = []
        func add(_ path: String, diff: Bool) {
            if let index = result.firstIndex(where: { $0.path == path }) {
                result[index].hasDiff = result[index].hasDiff || diff
            } else {
                result.append(EditedFile(path: path, hasDiff: diff))
            }
        }
        for id in toolOrder {
            guard let call = toolCalls[id], call.status != "failed" else { continue }
            for content in call.content ?? [] {
                if case .diff(let path, _, _) = content { add(path, diff: true) }
            }
            if ["edit", "delete", "move"].contains(call.kind ?? "") {
                for location in call.locations ?? [] { add(location.path, diff: false) }
            }
        }
        return result
    }

    func artifacts(turnId: String) -> [ArtifactDraft] {
        let body = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        var drafts = [ArtifactDraft(type: .text, uri: "acp://\(turnId)/answer",
                                    metadata: ["title": String(localized: "Agent's answer"), "body": body.isEmpty ? Self.emptySummary : body])]
        for file in editedFiles {
            let url = URL(fileURLWithPath: file.path)
            drafts.append(ArtifactDraft(
                type: file.hasDiff ? .diff : .file,
                uri: url.absoluteString,
                metadata: ["title": file.hasDiff ? String(localized: "Changes: \(url.lastPathComponent)")
                                                    : String(localized: "File: \(url.lastPathComponent)"),
                           "path": file.path]))
        }
        return drafts
    }

    // MARK: Helpers

    private mutating func closeSegment() {
        if !lastSegment.isEmpty { segmentClosed = true }
    }

    private mutating func takeCompleteLines() -> [String] {
        var lines: [String] = []
        while let newline = pendingLine.firstIndex(of: "\n") {
            lines += Self.lines(in: String(pendingLine[..<newline]))
            pendingLine = String(pendingLine[pendingLine.index(after: newline)...])
        }
        if pendingLine.count >= Self.sentenceFlushLength, let end = Self.lastSentenceEnd(in: pendingLine) {
            lines += Self.lines(in: String(pendingLine[..<end]))
            pendingLine = String(pendingLine[end...])
        }
        return lines
    }

    /// Index just after the last `.`, `!`, `?` or `…` that is followed by whitespace.
    private static func lastSentenceEnd(in text: String) -> String.Index? {
        var result: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            if ".!?…".contains(text[index]), next < text.endIndex, text[next].isWhitespace { result = next }
            index = next
        }
        return result
    }

    private static func lines(in text: String) -> [String] {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map(truncate)
    }

    private static func truncate(_ line: String) -> String {
        line.count > maxLineLength ? String(line.prefix(maxLineLength - 1)) + "…" : line
    }

    static func toolLine(_ call: ACP.ToolCall) -> String {
        let title = call.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (title?.isEmpty == false ? title : nil) ?? call.kind ?? String(localized: "tool")
        return truncate("▸ \(name) (\(statusName(call.status)))")
    }

    static func statusName(_ status: String?) -> String {
        switch status {
        case "pending": String(localized: "pending")
        case "in_progress": String(localized: "running")
        case "completed": String(localized: "done")
        case "failed": String(localized: "error")
        case let other?: other
        case nil: String(localized: "started")
        }
    }

    private static func planMarker(_ status: String?) -> String {
        switch status {
        case "completed": "✓ "
        case "in_progress": "→ "
        default: ""
        }
    }

    private static func merge(_ old: ACP.ToolCall?, _ update: ACP.ToolCall) -> ACP.ToolCall {
        guard var merged = old else { return update }
        if let title = update.title { merged.title = title }
        if let kind = update.kind { merged.kind = kind }
        if let status = update.status { merged.status = status }
        if var content = update.content {
            // Updates replace content; keep earlier diffs so edited files are not lost behind a later output block.
            let newDiffPaths = content.compactMap { if case .diff(let p, _, _) = $0 { p } else { nil } }
            for item in old?.content ?? [] {
                if case .diff(let path, _, _) = item, !newDiffPaths.contains(path) { content.append(item) }
            }
            merged.content = content
        }
        if let locations = update.locations { merged.locations = locations }
        return merged
    }
}
