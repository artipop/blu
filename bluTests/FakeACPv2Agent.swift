import Foundation
@testable import blu

/// A fake agent that speaks only ACP v2 (python3 over stdio). Like `FakeACPAgent`, it acts on words in the prompt:
/// - `permission` → a tool call, then a permission request that names it only by id; `command` → one about a command,
///   `nosubject` → one about nothing in particular; the answer is the kind of the outcome;
/// - `withdraw` → asks for a permission, cancels the request itself and goes on;
/// - `wait` → streams a line and works until `session/cancel`; `held` → never inserts the message, `quiet` → inserts
///   it and starts no work, both until `session/cancel`;
/// - `early` → everything, the end included, comes before the answer to `session/prompt`;
/// - `other work` → the agent's own work ends between the prompt and its insertion;
/// - `long job` → works until a message that says `also` joins it; `afterwards` joins only when that work is over, and
///   then starts work of its own; `never joins` is refused;
/// - `late` → also patches entities of the previous turn; `strange` → sends things no client knows;
/// - `subagent` → a child session (and a grandchild that asks for a permission) works alongside;
/// - `refuse`, `fail`, `auth`, `noreason`, `inactive` → that end; `setup` → answers with the request that opened the session;
///   anything else → a plan, a tool call and an answer.
/// `--replays` makes `session/resume` replay a history nobody asked for.
nonisolated enum FakeACPv2Agent {
    static let script = #"""
import json, sys, threading, os, time

lock = threading.Lock()
here = os.path.dirname(os.path.abspath(__file__))
store = os.path.join(here, "sessions-v2.json")
known = json.load(open(store)) if os.path.exists(store) else []
setup = {}
cancelled = {}
waiters = {}
jobs = {}
counter = [1000]

def send(obj):
    with lock:
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()

def fresh():
    with lock:
        counter[0] += 1
        return counter[0]

def update(sid, kind, /, **fields):
    send({"jsonrpc": "2.0", "method": "session/update",
          "params": {"sessionId": sid, "update": dict(fields, sessionUpdate=kind)}})

def state(sid, name, /, **fields):
    update(sid, "state_update", state=name, background=[], **fields)

def text(value):
    return {"type": "text", "text": value}

def say(sid, value):
    update(sid, "agent_message", messageId="m%d" % fresh(), content=[text(value)])

def start(method, params):
    rid = fresh()
    waiters[rid] = [threading.Event(), None]
    send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
    return rid

def result(rid):
    waiters[rid][0].wait()
    return waiters.pop(rid)[1]

OPTIONS = [{"optionId": "always", "name": "Always allow", "kind": "allow_always"},
           {"optionId": "maybe", "name": "Ask my lawyer", "kind": "_lawyer"},
           {"optionId": "once", "name": "Allow", "kind": "allow_once"},
           {"optionId": "no", "name": "Reject", "kind": "reject_once"}]

def ask(sid, title, subject=None, /, **fields):
    params = dict(fields, sessionId=sid, title=title, options=OPTIONS)
    if subject:
        params["subject"] = subject
    return start("session/request_permission", params)

def chosen(answer):
    outcome = ((answer or {}).get("result") or {}).get("outcome", {})
    return outcome.get("optionId") if outcome.get("outcome") == "selected" else outcome.get("outcome", "none")

def prompt(mid, params):
    sid = params["sessionId"]
    words = " ".join(b.get("text", "") for b in params["prompt"])
    cwd = setup[sid]["cwd"]
    user = "u%d" % fresh()
    stop = threading.Event()
    cancelled[sid] = stop

    def accept():
        send({"jsonrpc": "2.0", "id": mid, "result": {"messageId": user}})
    def inserted():
        update(sid, "user_message", messageId=user, content=params["prompt"])
    def begin():
        accept()
        inserted()
        # A repeated snapshot: it ends nothing.
        state(sid, "idle", stopReason="cancelled")
        state(sid, "running")
    def end(reason="end_turn", **fields):
        state(sid, "idle", stopReason=reason, **fields)

    if "inactive" in words:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32002, "message": "Resource not found", "data": {"sessionId": sid}}})
        return
    if "also" in words or "afterwards" in words or "never joins" in words:
        job = jobs[sid]
        if "never joins" in words:
            job["go"].set()
            job["over"].wait(30)
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32603, "message": "Can't take it"}})
        elif "also" in words:
            inserted()
            accept()
            job["words"] = words
            job["go"].set()
        else:
            job["go"].set()
            job["over"].wait(30)
            time.sleep(0.2)
            state(sid, "running")
            inserted()
            accept()
            say(sid, "Second part: " + words)
            end()
        return
    if "held" in words:
        stop.wait(30)
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32800, "message": "Request cancelled"}})
        return
    if "quiet" in words:
        accept()
        inserted()
        return
    if "early" in words:
        state(sid, "running")
        inserted()
        say(sid, "Done before you knew it")
        end()
        time.sleep(0.2)
        accept()
        return
    if "other work" in words:
        state(sid, "running")
        end("refusal")
        begin()
        say(sid, "The asked work")
        end()
        return
    if "long job" in words:
        job = jobs[sid] = {"go": threading.Event(), "over": threading.Event(), "words": "nothing"}
        begin()
        say(sid, "Working.\n")
        job["go"].wait(30)
        say(sid, "Took in: " + job["words"] + "\n")
        end()
        job["over"].set()
        return
    begin()
    if "wait" in words:
        say(sid, "Starting a long job.\n")
        stop.wait(30)
        end("cancelled")
    elif "refuse" in words:
        end("refusal")
    elif "fail" in words:
        say(sid, "Trying")
        end("error", error={"code": -32050, "message": "The model is overloaded"})
    elif "auth" in words:
        end("error", error={"code": -32000, "message": "Authentication required"})
    elif "noreason" in words:
        say(sid, "Something happened")
        state(sid, "idle")
    elif "setup" in words:
        say(sid, json.dumps(setup[sid], sort_keys=True))
        end()
    elif "withdraw" in words:
        rid = ask(sid, "Look something up?")
        time.sleep(0.2)
        send({"jsonrpc": "2.0", "method": "$/cancel_request", "params": {"requestId": 1}})
        send({"jsonrpc": "2.0", "method": "$/cancel_request", "params": {"requestId": rid}})
        outcome = chosen(result(rid))
        time.sleep(0.2)
        say(sid, "Went on: " + outcome)
        end()
    elif "command" in words:
        rid = ask(sid, "Run command?", {"type": "command", "command": "cargo test", "cwd": cwd}, description="To be sure")
        say(sid, "chosen=" + chosen(result(rid)))
        end()
    elif "nosubject" in words:
        say(sid, "chosen=" + chosen(result(ask(sid, "cargo test", {"type": "_novelty"}))))
        end()
    elif "permission" in words:
        path = os.path.join(cwd, "a.txt")
        update(sid, "tool_call_update", toolCallId="t1", name="Edit", title="Edit a.txt", kind="edit",
               status="pending", locations=[{"path": path}])
        state(sid, "requires_action")
        outcome = chosen(result(ask(sid, "Make edits?", {"type": "tool_call", "toolCall": {"toolCallId": "t1"}})))
        if stop.is_set():
            say(sid, "after cancel: " + outcome)
            end("cancelled")
            return
        state(sid, "running")
        if outcome in ("once", "always"):
            update(sid, "tool_call_update", toolCallId="t1", status="completed", content=[
                {"type": "diff", "changes": [{"operation": "modify", "path": path, "fileType": "text"}]}])
        else:
            update(sid, "tool_call_update", toolCallId="t1", status="cancelled")
        say(sid, "chosen=" + outcome)
        end()
    elif "subagent" in words:
        child, grandchild = sid + "-child", sid + "-grandchild"
        update(sid, "subagent_update", sessionId=child, title="Scout", state={"state": "running"})
        state(child, "running")
        update(child, "session_message", messageId="s1", senderSessionId=sid, content=[text("Go and look")])
        say(sid, "The scout is out.")
        update(child, "agent_message_chunk", messageId="c1", content=text("CHILD TALK\n"))
        update(child, "tool_call_update", toolCallId="t1", title="Edit b.txt", kind="edit", status="pending")
        update(child, "tool_call_content_chunk", toolCallId="t1", content={"type": "diff", "changes": [
            {"operation": "move", "oldPath": os.path.join(cwd, "a.txt"), "path": os.path.join(cwd, "b.txt")}]})
        update(child, "tool_call_update", toolCallId="t1", status="completed")
        update(child, "subagent_update", sessionId=grandchild)
        update(child, "subagent_update", sessionId=grandchild, title="Digger")
        update(grandchild, "tool_call_update", toolCallId="t1", title="rm -rf build", kind="execute")
        outcome = chosen(result(ask(grandchild, "Run command?", {"type": "tool_call", "toolCall": {"toolCallId": "t1"}})))
        state(child, "idle", stopReason="end_turn")
        say(sid, "The scout is back: " + outcome)
        end()
    elif "strange" in words:
        state(sid, "_daydreaming")
        update(sid, "_com.example/widget", size=3)
        update(sid, "notice", severity="_loud", title="Hey")
        update(sid, "plan_update", plan={"type": "_mindmap", "planId": "p9"})
        update(sid, "agent_message", messageId=7)
        update(sid, "agent_message_chunk", messageId="x1", content={"type": "_hologram"})
        update(sid, "tool_call_update", toolCallId="x2", title="Conjure", kind="_magic", status="_levitating",
               content=[{"type": "_smoke"}], locations=None)
        waiters[None] = [threading.Event(), None]
        send([{"jsonrpc": "2.0", "method": "session/update"}])
        batch = result(None)["error"]["code"]
        waiters[None] = [threading.Event(), None]
        send({"jsonrpc": "2.0", "id": None, "method": "session/request_permission"})
        null = result(None)["error"]["code"]
        unknown = result(start("elicitation/create", {"sessionId": sid}))["error"]["code"]
        malformed = result(start("session/request_permission", {"sessionId": sid, "title": "No options"}))["error"]["code"]
        say(sid, "errors: %d %d %d %d" % (batch, null, unknown, malformed))
        end("_bored")
    elif "late" in words:
        update(sid, "agent_message_chunk", messageId="answer", content=text(" LATE"))
        update(sid, "tool_call_update", toolCallId="r1", title="LATE TOOL")
        say(sid, "New answer")
        end()
    else:
        update(sid, "plan_update", plan={"type": "items", "planId": "p1", "entries": [
            {"content": "Read the README", "priority": "high", "status": "completed"},
            {"content": "Answer", "priority": "high", "status": "in_progress"}]})
        update(sid, "agent_thought_chunk", messageId="answer", content=text("Hmm"))
        update(sid, "tool_call_update", toolCallId="r1", title="Read README.md", kind="read", status="in_progress")
        update(sid, "tool_call_update", toolCallId="r1", status="completed")
        update(sid, "agent_message_chunk", messageId="answer", content=text("Hello"))
        update(sid, "agent_message_chunk", messageId="answer", content=text(". This is the v2 agent.\nResult: "))
        update(sid, "agent_message", messageId="answer", content=[text("Hello. This is the v2 agent.\n"), text("Result: all done")])
        end()

for line in sys.stdin:
    msg = json.loads(line)
    method, mid, params = msg.get("method"), msg.get("id"), msg.get("params") or {}
    if method is None:
        waiter = waiters.get(mid)
        if waiter:
            waiter[1] = msg
            waiter[0].set()
    elif method == "initialize":
        if params["protocolVersion"] < 2:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32022, "message": "Unsupported protocol version",
                  "data": {"requested": params["protocolVersion"], "supported": [2]}}})
        elif not params["info"]["name"] or "clientCapabilities" in params:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": "Invalid params"}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 2, "info": {"name": "fake", "version": "2"},
                  "capabilities": {"session": {"additionalDirectories": {}, "mcp": {"stdio": {}, "http": None}}}}})
    elif method == "session/new":
        sid = "v2-" + os.urandom(4).hex()
        known.append(sid)
        with open(store, "w") as f:
            json.dump(known, f)
        setup[sid] = dict(params, method=method)
        setup[sid]["effort"] = "high"
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": sid, "configOptions": [
            {"configId": "brain", "category": "thought_level", "type": "select", "currentValue": "high",
             "options": [{"value": "low"}, {"value": "high"}]}]}})
    elif method == "session/set_config_option" and params["configId"] == "brain" and params["type"] == "id":
        setup[params["sessionId"]]["effort"] = params["value"]
        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": []}})
    elif method == "session/resume":
        sid = params["sessionId"]
        if sid not in known:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32002, "message": "Resource not found", "data": {"sessionId": sid}}})
            continue
        setup[sid] = dict(params, method=method)
        if "--replays" in sys.argv or params.get("replayFrom"):
            update(sid, "agent_message", messageId="answer", content=[])
            update(sid, "agent_message_chunk", messageId="answer", content=text("REPLAYED HISTORY\n"))
            update(sid, "tool_call_update", toolCallId="r1", title="REPLAYED TOOL", status="completed")
            update(sid, "replay_complete")
        state(sid, "idle", stopReason="cancelled")
        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": [], "availableCommands": []}})
    elif method == "session/prompt":
        threading.Thread(target=prompt, args=(mid, params), daemon=True).start()
    elif method == "session/cancel":
        if params["sessionId"] in cancelled:
            cancelled[params["sessionId"]].set()
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "Method not found"}})
"""#

    /// Writes the script into a fresh temp directory and returns a launch definition for it.
    static func definition(extraArguments: [String] = []) throws -> (ACPAgentDefinition, URL) {
        let dir = try makeTempDirectory("fake-acp-v2")
        let url = dir.appendingPathComponent("fake_agent_v2.py")
        try script.write(to: url, atomically: true, encoding: .utf8)
        let definition = ACPAgentDefinition(name: "Fake", command: "/usr/bin/python3", arguments: ["-u", url.path] + extraArguments,
                                            usesLoginShell: false, loginCommand: "fake login")
        return (definition, dir)
    }
}
