"""A stand-in for `agy acp` whose turn starts two subagents, lists them and kills one.

Like Antigravity CLI 1.6.1 it sends only the calls themselves over ACP and keeps the rest
under ~/.gemini/antigravity-cli: the message that started each subagent, the transcript of
its work, the subagents of the session, and in conversation_summaries.db whether each runs
and whether it was killed. The Reporter is done; the Sleeper runs on a model of its own
until the turn kills it, which its transcript never mentions. The reply names the Sleeper
as a model does, by the start of its id, in two chunks that cut the id in half.

The session also has two subagents from before, as one that agy resumes does: the Watcher
still runs and the Old one was killed. The turn names the Watcher before it calls anything.
Loading the session replays its prompt well before the reply that lists the models.
"""

import json
import os
import pathlib
import sqlite3
import sys
import time

HOME = pathlib.Path.home() / ".gemini" / "antigravity-cli"
SESSION = "00000000-0000-4000-8000-000000000001"
REPORTER = "1e9042a7-0000-4000-8000-000000000002"
SLEEPER = "5c1eeb3d-0000-4000-8000-000000000003"
WATCHER = "9a0d51c7-0000-4000-8000-000000000004"
OLD = "0b5e7a11-0000-4000-8000-000000000005"
MODELS = {
    "gemini-4-carbon-low": "Gemini Carbon (Low)",
    "gemini-4-carbon-medium": "Gemini Carbon (Medium)",
}


def generated(conversation):
    return HOME / "brain" / conversation / ".system_generated"


def register(conversation, role, state):
    path = generated(SESSION) / "subagents" / (conversation + ".json")
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor = {"typeName": "self", "role": role}
    path.write_text(
        json.dumps(
            {
                "conversationId": conversation,
                "state": state,
                "subagentDescriptor": descriptor,
            }
        )
    )


def subagent(conversation, role, prompt, status, rows):
    for folder in ("messages", "logs/chunks/transcript_full"):
        (generated(conversation) / folder).mkdir(parents=True)
    message = {
        "id": "start-" + role,
        "sender": SESSION,
        "recipient": conversation,
        "content": prompt,
    }
    message["timestamp"] = f"2026-01-01T00:00:00.{conversation[-1]}Z"
    (generated(conversation) / "messages" / "start.json").write_text(
        json.dumps(message)
    )
    transcript = (
        generated(conversation)
        / "logs"
        / "chunks"
        / "transcript_full"
        / "00000000.jsonl"
    )
    transcript.write_text("".join(json.dumps(row) + "\n" for row in rows))
    register(conversation, role, "SUBAGENT_STATE_ALIVE")
    summaries.execute(
        "INSERT INTO conversation_summaries VALUES (?, ?, 0, 0)", (conversation, status)
    )
    summaries.commit()


def response(model, **fields):
    return {
        "type": "PLANNER_RESPONSE",
        "source": "MODEL",
        "status": "DONE",
        "step_index": 1,
        "model": model,
        **fields,
    }


def send(message):
    message["jsonrpc"] = "2.0"
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


def update(body):
    send({"method": "session/update", "params": {"sessionId": SESSION, "update": body}})


def call(number, name, args):
    # agy repeats the name and the arguments when a call ends, and sends no result for these.
    body = {
        "toolCallId": f"call_{number}",
        "name": name,
        "args": args,
        "kind": "other",
        "rawInput": args,
    }
    body["title"] = "Run " + name
    update({"sessionUpdate": "tool_call", "status": "in_progress", **body})
    update({"sessionUpdate": "tool_call_update", "status": "completed", **body})


def kill(conversation, role):
    register(conversation, role, "SUBAGENT_STATE_KILLED")
    summaries.execute(
        "UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE', killed = 1 WHERE conversation_id = ?",
        (conversation,),
    )
    summaries.commit()


def shortened(*calls):
    # Calls at once, of which the last ends first, and what the hook agy-spotlight leaves for their results.
    notes = generated(SESSION) / "spotlight"
    notes.mkdir(parents=True, exist_ok=True)
    chart = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 40" width="400" height="40"><path fill="var(--error)" d="M0 0h400v40h-400z"/></svg>'
    bodies = []
    for number, saved, name, args in calls:
        note = {
            "saved": saved,
            "description": f"```svg\n{chart}\n```\n\nkept 28 of 164 lines",
        }
        (notes / f"2-call_{number}.json").write_text(json.dumps(note))
        bodies.append(
            {
                "toolCallId": f"call_{number}",
                "name": name,
                "title": "Run " + name,
                "kind": "read" if name == "read_file" else "execute",
                "rawInput": args,
            }
        )
        update({"sessionUpdate": "tool_call", "status": "in_progress", **bodies[-1]})
    for body in reversed(bodies):
        update({"sessionUpdate": "tool_call_update", "status": "completed", **body})


def searches(summary):
    return "run_command", {"CommandLine": "rg self", "toolSummary": summary}


def failed():
    # What the hook leaves when it could not shorten a result.
    note = {
        "saved": "failed",
        "title": "spotlight: failed, results stay whole",
        "description": "no ranking",
    }
    notes = generated(SESSION) / "spotlight"
    (notes / "2-call_40.json").write_text(json.dumps(note))
    call(40, "run_command", {"CommandLine": "make", "toolSummary": "Build it"})


build = {}  # the command that the worker leaves in the background


def said(kind, words):
    update({"sessionUpdate": kind, "content": {"type": "text", "text": words}})


def orchestrate():
    global build
    # An Orchestrator plans, hands the plan to its worker in the same chat, and takes its report.
    logs = generated(SESSION) / "logs"
    logs.mkdir(parents=True, exist_ok=True)

    def runs(model):
        time.sleep(0.5)  # a model takes longer than the shim to see what was logged
        with (logs / "transcript_full.jsonl").open("a") as log:
            log.write(json.dumps(response(model)) + "\n")

    store = HOME / "conversations" / (SESSION + ".db")
    store.parent.mkdir(exist_ok=True)
    with sqlite3.connect(store) as chat:
        chat.execute("CREATE TABLE gen_metadata (idx integer, data blob)")
        # The only place that names the worker's model.
        named = b"\x12\x1bGemini Nova (Orchestrator)\x1a\x17gemini-flash-worker-agy"
        chat.execute("INSERT INTO gen_metadata VALUES (0, ?)", (named,))
    share = os.environ.get("XDG_DATA_HOME") or pathlib.Path.home() / ".local/share"
    known = pathlib.Path(share, "agy-accounts", "workers.json")
    known.parent.mkdir(parents=True, exist_ok=True)
    known.write_text('{"Gemini Nova (Orchestrator)": "Gemini Nova (XHigh)"}')
    runs("gemini-pro-orchestrator-neon")
    call(10, "run_command", {"CommandLine": "ls", "toolSummary": "Look around"})
    call(
        11,
        "exit_plan_mode",
        {"plan": "# Port the parser\n\n1. Move `parse`\n2. Test it"},
    )
    runs("gemini-flash-worker-agy")
    said("agent_thought_chunk", "Moving it")
    call(12, "run_command", {"CommandLine": "mv", "toolSummary": "Move the parser"})
    steps = {"Port it": "done", "Test it": "in_progress", "Ship it": "pending"}
    listed = [{"title": title, "status": status} for title, status in steps.items()]
    call(15, "update_steps", {"steps": listed})
    shortened(
        (20, "~2.2K", *searches("Seek self")), (21, "~1.1K", *searches("Seek other"))
    )
    build = {
        "toolCallId": "call_16",
        "name": "run_command",
        "kind": "execute",
        "title": "Run run_command",
        "rawInput": {"CommandLine": "make", "toolSummary": "Build in background"},
    }
    update({"sessionUpdate": "tool_call", "status": "in_progress", **build})
    call(13, "enter_plan_mode", {"reason": "Moved. **All tests pass.**"})
    runs("gemini-pro-orchestrator-neon")
    call(14, "run_command", {"CommandLine": "git diff", "toolSummary": "Review it"})
    said("agent_message_chunk", "Parser ported.\n\n")


def turn():
    orchestrate()
    said("agent_thought_chunk", "Looking for it")
    shortened(
        (30, "~2.2K", *searches("Find self")), (31, "~1.1K", *searches("Find other"))
    )
    shortened(
        (32, "~500", "read_file", {"Path": "/a.txt"}),
        (33, "~400", "read_file", {"Path": "/b.txt"}),
    )
    broken = {"toolCallId": "call_41", "name": "run_command", "kind": "execute"}
    broken["rawInput"] = {"CommandLine": "make", "toolSummary": "Break it"}
    started = {"sessionUpdate": "tool_call", "status": "in_progress"}
    update({**started, "title": "Run run_command", **broken})
    result = {
        "type": "content",
        "content": {"type": "text", "text": "starting\n\x1b[31mno rule\x1b[0m\n"},
    }
    update(
        {
            "sessionUpdate": "tool_call_update",
            "status": "failed",
            "content": [result],
            **broken,
        }
    )
    failed()
    update(
        {
            "sessionUpdate": "agent_message_chunk",
            "content": {"type": "text", "text": f"Watching `{WATCHER[:8]}`.\n\n"},
        }
    )
    report, sleep = (
        "Tell your parent: report ready.",
        "Run `sleep 600` and wait for it.",
    )
    call(
        1, "invoke_subagent", {"Role": "Reporter", "TypeName": "self", "Prompt": report}
    )
    call(
        2,
        "invoke_subagent",
        {
            "Role": "Sleeper",
            "TypeName": "self",
            "Model": MODELS["gemini-4-carbon-medium"],
            "Prompt": sleep,
        },
    )
    subagent(
        REPORTER,
        "Reporter",
        report,
        "CASCADE_RUN_STATUS_IDLE",
        [
            response(
                "gemini-4-carbon-low",
                content="report ready",
                input_tokens=1200,
                cache_read_tokens=90000,
                output_tokens=300,
            )
        ],
    )
    command = {"name": "run_command", "args": {"CommandLine": "sleep 600"}}
    subagent(
        SLEEPER,
        "Sleeper",
        sleep,
        "CASCADE_RUN_STATUS_RUNNING",
        [response("gemini-4-carbon-medium", tool_calls=[command])],
    )
    time.sleep(2)  # a model takes longer than the shim to see what a call left behind
    call(3, "manage_subagents", {"Action": "list"})
    time.sleep(1)
    call(4, "manage_subagents", {"Action": "kill", "ConversationIds": [SLEEPER]})
    kill(SLEEPER, "Sleeper")
    for words in ("Killed the Sleeper.\n\nIt was `" + SLEEPER[:4], SLEEPER[4:8] + "`."):
        update(
            {
                "sessionUpdate": "agent_message_chunk",
                "content": {"type": "text", "text": words},
            }
        )
    # Only now does the command end that the worker left in the background.
    time.sleep(3)
    update({"sessionUpdate": "tool_call_update", "status": "completed", **build})


HOME.mkdir(parents=True, exist_ok=True)
summaries = sqlite3.connect(HOME / "conversation_summaries.db")
summaries.execute(
    "CREATE TABLE IF NOT EXISTS conversation_summaries (conversation_id text, status text, not_fully_idle numeric, killed numeric)"
)
watch = {"name": "run_command", "args": {"CommandLine": "tail -f build.log"}}
subagent(
    WATCHER,
    "Watcher",
    "Watch the build.",
    "CASCADE_RUN_STATUS_RUNNING",
    [response("gemini-4-carbon-low", tool_calls=[watch])],
)
subagent(
    OLD,
    "Old",
    "Do the old thing.",
    "CASCADE_RUN_STATUS_IDLE",
    [response("gemini-4-carbon-low", content="did it")],
)
kill(OLD, "Old")

for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    if "id" not in request or method is None:
        continue
    if method == "initialize":
        result = {
            "protocolVersion": 1,
            "agentCapabilities": {"loadSession": True},
            "authMethods": [],
        }
    elif method in ("session/new", "session/load"):
        if method == "session/load":
            said("user_message_chunk", "go")
            time.sleep(2)  # agy replays a long chat before it lists its models
        models = [{"modelId": model, "name": name} for model, name in MODELS.items()]
        result = {
            "sessionId": SESSION,
            "models": {
                "availableModels": models,
                "currentModelId": models[0]["modelId"],
            },
        }
    elif method == "session/prompt":
        turn()
        result = {"stopReason": "end_turn"}
    else:
        result = {}
    send({"id": request["id"], "result": result})
