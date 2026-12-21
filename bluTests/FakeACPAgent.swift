import Foundation
@testable import blu

/// A fake ACP agent (python3 over stdio) for adapter integration tests. Behaviour depends on words in the prompt:
/// - `permission` → asks `session/request_permission` for an edit (with `kaitencall`: for an MCP tool), answers with
///   the chosen option kind;
/// - `wait` → streams a line and waits until `session/cancel`, then stops with `cancelled`;
/// - `refuse` → stopReason `refusal`; `auth` → JSON-RPC error -32000; `crash` → prints to stderr and exits;
/// - `cwd` → answers with the session's cwd; `mcp` → with the session's `mcpServers` as JSON; `dirs` → with the session's additional directories and the prompt;
///   anything else → plan, a tool call and a two-line answer.
/// Sessions are persisted to `sessions.json` next to the script so `session/load` works across processes.
/// `--no-dirs` makes the agent not advertise `additionalDirectories`.
nonisolated enum FakeACPAgent {
    static let script = #"""
import json, sys, threading, os

lock = threading.Lock()
here = os.path.dirname(os.path.abspath(__file__))
store = os.path.join(here, "sessions.json")
sessions = json.load(open(store)) if os.path.exists(store) else {}
cancelled = {}
waiters = {}
next_id = [1000]

def send(obj):
    with lock:
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()

def save():
    with open(store, "w") as f:
        json.dump(sessions, f)

def update(sid, upd):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": upd}})

def chunk(sid, text):
    update(sid, {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}})

def request(method, params):
    with lock:
        next_id[0] += 1
        rid = next_id[0]
        ev = threading.Event()
        waiters[rid] = [ev, None]
    send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
    ev.wait()
    return waiters.pop(rid)[1]

def prompt(mid, params):
    sid = params["sessionId"]
    text = " ".join(b.get("text", "") for b in params["prompt"])
    cwd = sessions.get(sid, {}).get("cwd", "?")
    if text.endswith("mcp"):
        chunk(sid, json.dumps(sessions.get(sid, {}).get("mcp", []), sort_keys=True))
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        return
    if text.endswith("dirs"):
        chunk(sid, "dirs=" + ",".join(sessions.get(sid, {}).get("dirs", [])) + ";prompt=" + text.replace("\n", " "))
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        return
    if "crash" in text:
        sys.stderr.write("boom: fatal agent error\n"); sys.stderr.flush()
        os._exit(3)
    if "auth" in text:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": "Authentication required"}})
        return
    if "refuse" in text:
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "refusal"}})
        return
    if "wait" in text:
        chunk(sid, "Starting a long job.\n")
        ev = threading.Event()
        cancelled[sid] = ev
        ev.wait(30)
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "cancelled"}})
        return
    if "cwd" in text:
        chunk(sid, "cwd=" + cwd)
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        return
    if "permission" in text:
        path = os.path.join(cwd, "a.txt")
        update(sid, {"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Edit a.txt", "kind": "edit",
                     "status": "pending", "locations": [{"path": path}]})
        call = {"toolCallId": "t1", "title": "Edit a.txt", "kind": "edit", "locations": [{"path": path}]}
        if "kaitencall" in text:
            call = {"toolCallId": "t1", "title": "mcp__kaiten__kaiten_list_spaces", "kind": "other",
                    "_meta": {"claudeCode": {"toolName": "mcp__kaiten__kaiten_list_spaces"}}}
        res = request("session/request_permission", {"sessionId": sid,
            "toolCall": call,
            "options": [{"optionId": "always", "name": "Always allow", "kind": "allow_always"},
                        {"optionId": "once", "name": "Allow", "kind": "allow_once"},
                        {"optionId": "no", "name": "Reject", "kind": "reject_once"}]})
        outcome = (res or {}).get("outcome", {})
        chosen = outcome.get("optionId") if outcome.get("outcome") == "selected" else "cancelled"
        if chosen in ("once", "always"):
            update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed",
                         "content": [{"type": "diff", "path": path, "oldText": "a", "newText": "b"}]})
            chunk(sid, "File changed: chosen=" + chosen)
        else:
            update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "failed"})
            chunk(sid, "Change rejected: chosen=" + chosen)
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        return
    update(sid, {"sessionUpdate": "plan", "entries": [
        {"content": "Read the README", "priority": "high", "status": "completed"},
        {"content": "Answer", "priority": "high", "status": "in_progress"}]})
    update(sid, {"sessionUpdate": "tool_call", "toolCallId": "r1", "title": "Read README.md", "kind": "read",
                 "status": "in_progress"})
    update(sid, {"sessionUpdate": "tool_call_update", "toolCallId": "r1", "status": "completed"})
    chunk(sid, "Hello")
    chunk(sid, ". This is the fake agent's answer.\nResult: ")
    chunk(sid, "all done")
    send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    params = msg.get("params") or {}
    if method is None:
        w = waiters.get(mid)
        if w:
            w[1] = msg.get("result")
            w[0].set()
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1,
              "agentCapabilities": {"loadSession": True,
                  "sessionCapabilities": {} if "--no-dirs" in sys.argv else {"additionalDirectories": {}}},
              "agentInfo": {"name": "fake", "version": "1"},
              "authMethods": []}})
    elif method == "session/new":
        sid = "fake-" + os.urandom(4).hex()
        sessions[sid] = {"cwd": params["cwd"], "dirs": params.get("additionalDirectories") or [],
                         "mcp": params.get("mcpServers") or []}
        save()
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": sid}})
    elif method == "session/load":
        sid = params["sessionId"]
        if sid not in sessions:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": "unknown session"}})
        else:
            sessions[sid]["cwd"] = params["cwd"]
            sessions[sid]["dirs"] = params.get("additionalDirectories") or []
            sessions[sid]["mcp"] = params.get("mcpServers") or []
            chunk(sid, "REPLAYED HISTORY\n")
            send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif method == "session/prompt":
        threading.Thread(target=prompt, args=(mid, params), daemon=True).start()
    elif method == "session/cancel":
        ev = cancelled.get(params.get("sessionId"))
        if ev:
            ev.set()
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "Method not found"}})
"""#

    /// Writes the script into a fresh temp directory and returns a launch definition for it.
    static func definition(directory: URL? = nil, extraArguments: [String] = []) throws -> (ACPAgentDefinition, URL) {
        let dir = try directory ?? makeTempDirectory("fake-acp")
        let url = dir.appendingPathComponent("fake_agent.py")
        if !FileManager.default.fileExists(atPath: url.path) {
            try script.write(to: url, atomically: true, encoding: .utf8)
        }
        let definition = ACPAgentDefinition(name: "Fake", command: "/usr/bin/python3", arguments: ["-u", url.path] + extraArguments,
                                            usesLoginShell: false, loginCommand: "fake login")
        return (definition, dir)
    }
}

nonisolated func makeTempDirectory(_ prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}

/// Collects a turn's events until the stream ends (or the timeout elapses).
actor EventCollector {
    private(set) var events: [AgentEvent] = []
    private(set) var finished = false

    func append(_ event: AgentEvent) { events.append(event) }
    func finish() { finished = true }

    static func start(_ stream: AsyncStream<AgentEvent>) -> EventCollector {
        let collector = EventCollector()
        Task {
            for await event in stream { await collector.append(event) }
            await collector.finish()
        }
        return collector
    }

    func waitFinished(timeout: Duration = .seconds(10)) async -> Bool {
        await waitFor(timeout: timeout) { $0.finished }
    }

    func waitFor(timeout: Duration = .seconds(10), _ condition: @Sendable (isolated EventCollector) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition(self) {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    var turnId: String? {
        for case .turnStarted(let id) in events { return id }
        return nil
    }

    var sessionId: String? {
        for case .sessionReady(let id) in events { return id }
        return nil
    }

    var approval: ApprovalRequest? {
        for case .approvalRequested(let request) in events { return request }
        return nil
    }

    var words: String {
        events.compactMap { if case .words(let text, _) = $0 { text } else { nil } }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var progress: [String] {
        events.compactMap { if case .progress(let text) = $0 { text } else { nil } }
    }

    var last: AgentEvent? { events.last }
}
