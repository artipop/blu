import Foundation
import Testing
@testable import blu

@Suite("ACP mapping")
struct ACPMappingTests {
    private func chunk(_ text: String) -> ACP.SessionUpdate { .agentMessageChunk(.text(text)) }

    @Test func messageChunksBecomeLinesNotTokens() {
        var t = ACPTurnTranscript()
        #expect(t.apply(chunk("При")).isEmpty)
        #expect(t.apply(chunk("вет, ")).isEmpty)
        #expect(t.apply(chunk("мир\nВторая")) == ["Привет, мир"])
        #expect(t.apply(chunk(" строка")).isEmpty)
        #expect(t.flush() == ["Вторая строка"])
        #expect(t.flush().isEmpty)
        #expect(t.summary == "Привет, мир\nВторая строка")
    }

    @Test func longTextFlushesAtSentenceEnd() {
        var t = ACPTurnTranscript()
        let sentence = String(repeating: "слово ", count: 25) + "конец. Начало"
        let lines = t.apply(chunk(sentence))
        #expect(lines.count == 1)
        #expect(lines.first?.hasSuffix("конец.") == true)
        #expect(t.flush() == ["Начало"])
    }

    @Test func toolCallsAndPlanLines() {
        var t = ACPTurnTranscript()
        #expect(t.apply(chunk("Смотрю файл")).isEmpty)
        let started = t.apply(.toolCall(ACP.ToolCall(toolCallId: "1", title: "Read README.md", kind: "read", status: "in_progress")))
        #expect(started == ["Смотрю файл", "▸ Read README.md (выполняется)"])
        // An in-progress update without a new title stays silent; completion is reported.
        #expect(t.apply(.toolCallUpdate(ACP.ToolCall(toolCallId: "1", status: "in_progress"))).isEmpty)
        #expect(t.apply(.toolCallUpdate(ACP.ToolCall(toolCallId: "1", status: "completed"))) == ["▸ Read README.md (готово)"])
        let plan: [ACP.PlanEntry] = [.init(content: "Прочитать", status: "completed"), .init(content: "Ответить", status: "in_progress")]
        #expect(t.apply(.plan(plan)) == ["План: ✓ Прочитать; → Ответить"])
        #expect(t.apply(.plan(plan)).isEmpty, "the same plan is not repeated")
        #expect(t.apply(.agentThoughtChunk(.text("думаю\n"))).isEmpty)
        #expect(t.apply(chunk("Готово: всё ок")).isEmpty)
        // The summary is the final answer (after the last tool call); the artifact keeps everything.
        #expect(t.summary == "Готово: всё ок")
        let body = t.artifacts(turnId: "x").first?.metadata["body"] ?? ""
        #expect(body.contains("Смотрю файл") && body.contains("Готово: всё ок"))
    }

    @Test func emptyTurnHasFallbackSummary() {
        let t = ACPTurnTranscript()
        #expect(t.summary == "Агент завершил ход без текста")
        let artifacts = t.artifacts(turnId: "x")
        #expect(artifacts.count == 1)
        #expect(artifacts.first?.type == .text)
        #expect(artifacts.first?.metadata["title"] == "Ответ агента")
    }

    @Test func editedFilesBecomeArtifacts() {
        var t = ACPTurnTranscript()
        _ = t.apply(.toolCall(ACP.ToolCall(toolCallId: "e1", title: "Edit", kind: "edit", status: "pending",
                                           locations: [.init(path: "/p/a.swift")])))
        _ = t.apply(.toolCallUpdate(ACP.ToolCall(toolCallId: "e1", status: "completed",
                                                 content: [.diff(path: "/p/a.swift", oldText: "a", newText: "b")])))
        // A later output block does not hide the earlier diff.
        _ = t.apply(.toolCallUpdate(ACP.ToolCall(toolCallId: "e1", content: [.content(.text("ok"))])))
        _ = t.apply(.toolCall(ACP.ToolCall(toolCallId: "e2", title: "Delete", kind: "delete", status: "completed",
                                           locations: [.init(path: "/p/old.txt")])))
        _ = t.apply(.toolCall(ACP.ToolCall(toolCallId: "e3", title: "Edit", kind: "edit", status: "failed",
                                           content: [.diff(path: "/p/failed.txt", oldText: nil, newText: "x")])))
        _ = t.apply(.toolCall(ACP.ToolCall(toolCallId: "r", title: "Read", kind: "read", status: "completed",
                                           locations: [.init(path: "/p/read.txt")])))
        #expect(t.editedFiles == [.init(path: "/p/a.swift", hasDiff: true), .init(path: "/p/old.txt", hasDiff: false)])
        let artifacts = t.artifacts(turnId: "x")
        #expect(artifacts.map(\.type) == [.text, .diff, .file])
        #expect(artifacts[1].metadata["path"] == "/p/a.swift")
        #expect(artifacts[1].uri == "file:///p/a.swift")
        #expect(artifacts[2].metadata["title"] == "Файл: old.txt")
    }

    @Test func stopReasons() {
        #expect(ACPMapping.stopOutcome("end_turn") == .completed)
        #expect(ACPMapping.stopOutcome("cancelled") == .cancelled)
        #expect(ACPMapping.stopOutcome("refusal") == .failed("Агент отказался выполнять задачу"))
        if case .failed = ACPMapping.stopOutcome("max_tokens") {} else { Issue.record("max_tokens must fail") }
        if case .failed = ACPMapping.stopOutcome("max_turn_requests") {} else { Issue.record("max_turn_requests must fail") }
        #expect(ACPMapping.stopOutcome("something_new") == .failed("Агент остановился: something_new"))
    }

    @Test func permissionOptionSelection() {
        let all: [ACP.PermissionOption] = [
            .init(optionId: "always", name: "Always", kind: "allow_always"),
            .init(optionId: "once", name: "Once", kind: "allow_once"),
            .init(optionId: "never", name: "Never", kind: "reject_always"),
            .init(optionId: "no", name: "No", kind: "reject_once"),
        ]
        #expect(ACPMapping.permissionOutcome(options: all, decision: .approve) == .selected(optionId: "once"))
        #expect(ACPMapping.permissionOutcome(options: all, decision: .deny) == .selected(optionId: "no"))

        let alwaysOnly: [ACP.PermissionOption] = [.init(optionId: "a", name: "A", kind: "allow_always")]
        #expect(ACPMapping.permissionOutcome(options: alwaysOnly, decision: .approve) == .selected(optionId: "a"))
        // Deny never picks an allow option.
        #expect(ACPMapping.permissionOutcome(options: alwaysOnly, decision: .deny) == .cancelled)
        let rejectAlways: [ACP.PermissionOption] = [.init(optionId: "r", name: "R", kind: "reject_always")]
        #expect(ACPMapping.permissionOutcome(options: rejectAlways, decision: .deny) == .selected(optionId: "r"))
        #expect(ACPMapping.permissionOutcome(options: rejectAlways, decision: .approve) == .cancelled)
        #expect(ACPMapping.permissionOutcome(options: [], decision: .approve) == .cancelled)
    }

    @Test func permissionSummaryNamesToolFilesAndOptions() {
        let request = ACP.RequestPermissionRequest(
            sessionId: "s",
            toolCall: ACP.ToolCall(toolCallId: "t", title: "Edit a.txt", kind: "edit", locations: [.init(path: "/p/a.txt")]),
            options: [.init(optionId: "o", name: "Allow", kind: "allow_once"), .init(optionId: "r", name: "Reject", kind: "reject_once")])
        let summary = ACPMapping.permissionSummary(request)
        #expect(summary.contains("Edit a.txt"))
        #expect(summary.contains("/p/a.txt"))
        #expect(summary.contains("Allow / Reject"))
    }

    @Test func authErrorDetection() {
        #expect(ACPMapping.isAuthError(code: -32000, message: "Authentication required"))
        #expect(ACPMapping.isAuthError(code: -32603, message: "Not logged in. Please run /login"))
        #expect(ACPMapping.isAuthError(code: -32603, message: "401 Unauthorized"))
        #expect(!ACPMapping.isAuthError(code: -32603, message: "Rate limit exceeded"))
        #expect(!ACPMapping.isAuthError(JSONRPCError.connectionClosed), "a dead process is not a login problem")
        #expect(ACPMapping.isAuthError(JSONRPCError(code: -32603, message: "Internal error",
                                                    data: .object(["details": "auth_required: sign in first"]))))
        #expect(!ACPMapping.isAuthError(URLError(.timedOut)))
    }

    @Test func failureMessages() {
        let codex = ACPAgentDefinition.codex
        let auth = ACPMapping.failureMessage(JSONRPCError(code: -32000, message: "Authentication required"),
                                             definition: codex, stderr: "")
        #expect(auth == "Нужен вход: выполните `codex login` в Терминале")
        #expect(ACPMapping.needsLogin(auth))
        let claude = ACPMapping.loginRequiredMessage(.claude)
        #expect(claude.contains("`claude`") && claude.contains("/login"))
        #expect(!ACPMapping.needsLogin("Агент отказался"))
        #expect(!ACPMapping.needsLogin(nil))

        let crash = ACPMapping.failureMessage(JSONRPCError.connectionClosed, definition: codex, stderr: "a\nb\nboom: fatal\n")
        #expect(crash.contains("завершился") && crash.contains("boom: fatal"))
        let missing = ACPMapping.failureMessage(JSONRPCError.connectionClosed, definition: codex,
                                                stderr: "zsh:1: command not found: codex-acp")
        #expect(missing.contains("npm i -g @agentclientprotocol/codex-acp"))
    }

    @Test func decodesWireUpdates() throws {
        let json: ACPJSON = [
            "sessionId": "s1",
            "update": ["sessionUpdate": "tool_call", "toolCallId": "t", "title": "Edit", "kind": "edit",
                       "status": "pending", "content": [["type": "diff", "path": "/a", "newText": "x"],
                                                        ["type": "something_new"]]],
        ]
        let notification = try ACP.SessionNotification(params: json)
        #expect(notification.sessionId == "s1")
        guard case .toolCall(let call) = notification.update else { Issue.record("expected tool_call"); return }
        #expect(call.content == [.diff(path: "/a", oldText: nil, newText: "x")])
        let unknown = try ACP.SessionNotification(params: ["sessionId": "s1", "update": ["sessionUpdate": "usage_update"]])
        #expect(unknown.update == .unknown(kind: "usage_update"))
    }
}
