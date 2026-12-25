"""An ACP agent that answers every prompt with the same scripted turn, for the plugin checks.

The turn runs a command, reads a file, searches, calls a tool Tern has no card for, runs a
command that fails, hands work to a subagent that runs a command of its own, starts a
command that runs until the form is answered, and ends in that form of two questions,
each a choice followed by a free-form answer under the keys Antigravity uses (`q1`,
`q1_other`). The prompt ends when Tern answers the form.
"""

import json
import sys

FORM = 1  # id of the request that asks the form
asking = None  # id of the prompt the form holds open


def send(message):
    message["jsonrpc"] = "2.0"
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def text(value):
    return {"type": "text", "text": value}


def update(session, body):
    send({"method": "session/update", "params": {"sessionId": session, "update": body}})


def say(session, value):
    update(
        session,
        {"sessionUpdate": "agent_message_chunk", "content": text(value + "\n\n")},
    )


def tool(session, call, kind, title, raw, output, name=None, status="completed"):
    started = {
        "sessionUpdate": "tool_call",
        "toolCallId": call,
        "kind": kind,
        "title": title,
        "status": "in_progress",
        "rawInput": raw,
    }
    if name:
        started["name"] = name
    update(session, started)
    if output is None:
        return
    update(
        session,
        {
            "sessionUpdate": "tool_call_update",
            "toolCallId": call,
            "status": status,
            "content": [{"type": "content", "content": text(output)}],
        },
    )


def turn(session):
    say(session, "Looking at the repository.")
    tool(
        session,
        "run",
        "execute",
        "ls -la src",
        {"command": "ls -la src"},
        "main.rs\nlib.rs\nutil.rs",
    )
    tool(
        session,
        "read",
        "read",
        "Read src/main.rs",
        {"path": "src/main.rs"},
        "fn main() {}\n",
    )
    tool(
        session,
        "search",
        "search",
        "plugin manifest",
        {"query": "plugin manifest"},
        "3 results",
    )
    tool(session, "lookup", "other", "lookup", {"key": "value"}, "done", name="lookup")
    tool(
        session,
        "break",
        "execute",
        "make",
        {"command": "make", "description": "Build it"},
        "make: starting\nmake: no rule",
        status="failed",
    )
    child = "subagent"
    update(
        session,
        {"sessionUpdate": "subagent_update", "sessionId": child, "title": "Explorer"},
    )
    update(
        child,
        {
            "sessionUpdate": "session_message",
            "messageId": "task",
            "senderSessionId": session,
            "recipientSessionId": child,
            "content": [text("Map the plugin directory.")],
        },
    )
    say(child, "Reading the plugins.")
    tool(
        child,
        "list",
        "execute",
        "ls plugins",
        {"command": "ls plugins"},
        "acp-ask\nacp-concise",
    )
    say(child, "Two plugins found.")
    idle = {"state": "idle", "stopReason": "end_turn"}
    update(
        session, {"sessionUpdate": "subagent_update", "sessionId": child, "state": idle}
    )
    waiting = {"command": "sleep 600", "description": "Wait for it"}
    tool(session, "wait", "execute", "sleep 600", waiting, None)
    say(session, "Two questions before I continue.")
    send(
        {
            "id": FORM,
            "method": "elicitation/create",
            "params": {
                "sessionId": session,
                "mode": "form",
                "message": "Pick how to proceed",
                "requestedSchema": {
                    "type": "object",
                    "properties": {
                        "q1": {
                            "type": "string",
                            "title": "Session store",
                            "description": "Where sessions live",
                            "oneOf": [
                                {"const": "sqlite", "title": "SQLite"},
                                {"const": "redis", "title": "Redis"},
                            ],
                        },
                        "q1_other": {"type": "string", "title": "Other"},
                        "q2": {
                            "type": "array",
                            "title": "Checks to run",
                            "items": {
                                "anyOf": [
                                    {"const": "lint", "title": "Lint"},
                                    {"const": "test", "title": "Tests"},
                                ]
                            },
                        },
                        "q2_other": {"type": "string", "title": "Other"},
                    },
                    "required": ["q1"],
                },
            },
        }
    )


for line in sys.stdin:
    message = json.loads(line)
    method, ident = message.get("method"), message.get("id")
    if method == "initialize":
        capabilities = {"loadSession": False, "promptCapabilities": {}}
        info = {"name": "fake", "title": "Fake", "version": "0"}
        result = {
            "protocolVersion": 1,
            "agentCapabilities": capabilities,
            "agentInfo": info,
            "authMethods": [],
        }
        send({"id": ident, "result": result})
    elif method == "session/new":
        send({"id": ident, "result": {"sessionId": "main"}})
    elif method == "session/prompt":
        asking = ident
        turn(message["params"]["sessionId"])
    elif method and ident is not None:
        send({"id": ident, "error": {"code": -32601, "message": "method not found"}})
    elif ident == FORM and asking is not None:
        done = {"toolCallId": "wait", "status": "completed"}
        update("main", {"sessionUpdate": "tool_call_update", **done})
        send({"id": asking, "result": {"stopReason": "end_turn"}})
        asking = None
