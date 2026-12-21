import Foundation

/// Pure ACP → blu mapping: stop reasons, permission options, errors. No I/O, unit-tested.
nonisolated enum ACPMapping {
    enum StopOutcome: Equatable, Sendable {
        case completed
        case cancelled
        case failed(String)
    }

    /// Nil is a v2 agent that knows it is done but not why: that is no reason to call the task a success.
    static func stopOutcome(_ stopReason: String?) -> StopOutcome {
        guard let stopReason else {
            return .failed(String(localized: "The agent stopped without saying whether the task is done"))
        }
        return switch stopReason {
        case "end_turn": .completed
        case "cancelled": .cancelled
        case "refusal": .failed(String(localized: "The agent refused the task"))
        case "max_tokens": .failed(String(localized: "The agent hit the token limit"))
        case "max_turn_requests": .failed(String(localized: "The agent ran out of requests for this turn"))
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
        approvalSubject(request.toolCall)
    }

    private static func approvalSubject(_ call: ACP.ToolCall) -> ApprovalSubject {
        ApprovalSubject(tool: call.toolName, kind: call.kind, title: call.title, paths: call.paths)
    }

    /// `toolCall` is the known call with the request's patch applied. A request that doesn't say what it is about
    /// has no subject, so no project rule answers it: the agent's prose is not something to match rules against.
    static func approvalSubject(_ request: ACPv2.PermissionRequest, toolCall: ACP.ToolCall?) -> ApprovalSubject? {
        switch request.subject {
        case .toolCall: toolCall.map(approvalSubject)
        case .command(let command, _): ApprovalSubject(kind: "execute", title: command)
        case .unspecified: nil
        }
    }

    static func permissionSummary(_ request: ACP.RequestPermissionRequest) -> String {
        let call = request.toolCall
        let action = call.title.map(ToolNames.display) ?? call.kind ?? String(localized: "an agent action")
        return permissionSummary(action: action, paths: call.paths, options: request.options)
    }

    static func permissionSummary(_ request: ACPv2.PermissionRequest, toolCall: ACP.ToolCall?, child: ACPChildSession?) -> String {
        var action = request.title
        var notes: [String] = []
        switch request.subject {
        case .toolCall:
            if let title = toolCall?.title { action = ToolNames.display(title) }
        case .command(let command, let cwd):
            action = command
            notes.append(String(localized: "Folder: \(cwd)"))
        case .unspecified:
            break
        }
        if let details = request.details, !details.isEmpty { notes.append(details) }
        if let child { notes.append(String(localized: "Asked by a subagent: \(child.title ?? child.id)")) }
        return permissionSummary(action: action, paths: toolCall?.paths ?? [], notes: notes, options: request.options)
    }

    private static func permissionSummary(action: String, paths: [String], notes: [String] = [],
                                          options: [ACP.PermissionOption]) -> String {
        var lines = [String(localized: "Allow: \(action)")]
        if !paths.isEmpty { lines.append(String(localized: "Files: \(paths.prefix(5).joined(separator: ", "))")) }
        lines += notes
        if !options.isEmpty { lines.append(String(localized: "Agent's options: \(options.map(\.name).joined(separator: " / "))")) }
        return lines.joined(separator: "\n")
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
    /// A message of the agent. v2 names messages, so one can grow or be replaced after the next has begun.
    private struct Message {
        var id: String?
        var text: String
        /// How many times tool calls had interrupted the text before it.
        var segment: Int
    }

    private var messages: [Message] = []
    private var segment = 0
    /// Text not yet shown as a progress line, and the v2 message it belongs to.
    private var pendingLine = ""
    private var pendingMessage: String?
    private var toolCalls: [String: ACP.ToolCall] = [:]
    private var toolOrder: [String] = []
    private var lastPlanLine: String?
    /// The agent's words since the last `takeWords`, and whether a tool call has interrupted them.
    private var newWords = ""
    private var wordsEnded = false

    static let maxLineLength = 280
    /// Without a newline, a sentence end flushes the buffer once it is at least this long.
    static let sentenceFlushLength = 120
    static var emptySummary: String { String(localized: "The agent finished without a reply") }

    init() {}

    mutating func apply(_ update: ACP.SessionUpdate) -> [String] {
        switch update {
        case .agentMessageChunk(let block):
            guard let text = block.plainText, !text.isEmpty else { return [] }
            if let last = messages.last, last.segment == segment {
                messages[messages.count - 1].text += text
            } else {
                messages.append(Message(text: text, segment: segment))
            }
            pendingLine += text
            newWords += text
            return takeCompleteLines()
        case .toolCall(let call):
            var lines = flush()
            closeSegment()
            if toolCalls[call.toolCallId] == nil { toolOrder.append(call.toolCallId) }
            toolCalls[call.toolCallId] = call
            lines.append(Self.toolLine(call))
            return lines
        case .toolCallUpdate(let update):
            return record(Self.merge(toolCalls[update.toolCallId], update), as: update.toolCallId)
        case .plan(let entries):
            return planLines(entries)
        case .agentThoughtChunk, .unknown:
            return []
        }
    }

    /// `child` is the subagent session the update came from. What a subagent says and does is not this turn's
    /// answer; only its tool calls are kept, for the files it changed and for its permission requests.
    mutating func apply(_ update: ACPv2.SessionUpdate, child: String? = nil) -> [String] {
        switch update {
        case .toolCall(let patch):
            let key = Self.key(patch.toolCallId, child: child)
            return record(patch.applied(to: toolCalls[key]), as: key, silently: child != nil)
        case .toolCallContent(let id, let content):
            let key = Self.key(id, child: child)
            var call = toolCalls[key] ?? ACPv2.ToolCallPatch(toolCallId: id).applied(to: nil)
            if let content { call.content = (call.content ?? []) + [content] }
            return record(call, as: key, silently: child != nil)
        case _ where child != nil:
            return []
        case .agentMessageChunk(let id, let block):
            return append(block.plainText ?? "", toMessage: id)
        case .agentMessage(let id, let content):
            let old = messages.first { $0.id == id }?.text ?? ""
            let new = content.applied(to: [.text(old)])?.compactMap(\.plainText).joined() ?? ""
            // Usually the whole of a message that has just been streamed: only what is new in it is news.
            if new.hasPrefix(old) { return append(String(new.dropFirst(old.count)), toMessage: id) }
            if pendingMessage == id { pendingLine = "" }
            messages[messageIndex(id)].text = ""
            return append(new, toMessage: id)
        case .plan(_, let entries):
            return planLines(entries)
        case .userMessage, .state, .subagent, .replayComplete, .other:
            return []
        }
    }

    /// What the agent has said since the last call, raw; nil when there is no news.
    mutating func takeWords() -> (text: String, ends: Bool)? {
        guard !newWords.isEmpty || wordsEnded else { return nil }
        defer { newWords = ""; wordsEnded = false }
        return (newWords, wordsEnded)
    }

    /// A known tool call, with every patch so far.
    func toolCall(_ id: String, child: String? = nil) -> ACP.ToolCall? { toolCalls[Self.key(id, child: child)] }

    /// Everything the agent said this turn.
    var fullText: String { Self.text(of: messages) }

    /// What the agent said after its last tool call — its final answer.
    var lastSegment: String {
        let spoken = messages.filter { !$0.text.isEmpty }
        return Self.text(of: spoken.filter { $0.segment == spoken.last?.segment })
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
            guard let call = toolCalls[id], call.status != "failed", call.status != "cancelled" else { continue }
            for content in call.content ?? [] {
                switch content {
                case .diff(let path, _, _): add(path, diff: true)
                case .changes(let changes): for change in changes { add(change.path, diff: true) }
                case .content, .terminal: break
                }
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
        guard messages.contains(where: { $0.segment == segment && !$0.text.isEmpty }) else { return }
        segment += 1
        wordsEnded = true
    }

    private static func text(of messages: [Message]) -> String {
        messages.reduce(into: "") { text, message in
            guard !message.text.isEmpty else { return }
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n\n" }
            text += message.text
        }
    }

    /// Tool call ids are unique within a session, not across a session and its subagents.
    private static func key(_ toolCallId: String, child: String?) -> String {
        child.map { "\($0)/\(toolCallId)" } ?? toolCallId
    }

    /// The first mention of a message fixes its place.
    private mutating func messageIndex(_ id: String) -> Int {
        if let index = messages.firstIndex(where: { $0.id == id }) { return index }
        messages.append(Message(id: id, text: "", segment: segment))
        return messages.count - 1
    }

    private mutating func append(_ text: String, toMessage id: String) -> [String] {
        let index = messageIndex(id)
        if !text.isEmpty, messages[index].text.isEmpty,
           messages.contains(where: { $0.segment == segment && !$0.text.isEmpty }) {
            newWords += "\n\n" // another message, in the same breath
        }
        messages[index].text += text
        guard !text.isEmpty else { return [] }
        newWords += text
        let lines = pendingMessage == id ? [] : flush()
        pendingMessage = id
        pendingLine += text
        return lines + takeCompleteLines()
    }

    /// Stores the call; a line when it is new, renamed or over.
    private mutating func record(_ call: ACP.ToolCall, as key: String, silently: Bool = false) -> [String] {
        let old = toolCalls[key]
        if old == nil { toolOrder.append(key) }
        toolCalls[key] = call
        let ended = old?.status != call.status && ["completed", "failed", "cancelled"].contains(call.status)
        let titleChanged = old?.title != call.title && call.title != nil
        guard !silently, old == nil || ended || titleChanged else { return [] }
        var lines = flush()
        closeSegment()
        lines.append(Self.toolLine(call))
        return lines
    }

    private mutating func planLines(_ entries: [ACP.PlanEntry]) -> [String] {
        guard !entries.isEmpty else { return [] }
        let line = Self.truncate(String(localized: "Plan: \(entries.map { Self.planMarker($0.status) + $0.content }.joined(separator: "; "))"))
        guard line != lastPlanLine else { return [] }
        lastPlanLine = line
        return [line]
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
        case "cancelled": String(localized: "cancelled")
        case "paused": String(localized: "paused")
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
