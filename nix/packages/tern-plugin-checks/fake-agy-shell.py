"""A stand-in for `agy acp` whose turn runs real commands in the git repository it is started in, and around each the
hook agy-shell-changes, its first argument, as Antigravity CLI does. One of the commands is a subagent's, whose work
Antigravity keeps off the wire and only writes to its transcript.
"""

import json
import os
import pathlib
import subprocess
import sys
import time

HOOK = sys.argv[1]
BRAIN = pathlib.Path.home() / ".gemini/antigravity-cli/brain"
SESSION = "00000000-0000-4000-8000-000000000001"
CHILD = "1e9042a7-0000-4000-8000-000000000002"
steps = iter(range(1, 100))


def send(message):
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
    sys.stdout.flush()


def update(body):
    send({"method": "session/update", "params": {"sessionId": SESSION, "update": body}})


def hook(event, session, step, name, args):
    given = {
        "hookEventName": event,
        "conversationId": session,
        "rootConversationId": SESSION,
        "artifactDirectoryPath": str(BRAIN / session),
        "workspacePaths": [os.getcwd()],
        "cwd": os.getcwd(),
        "stepIdx": step,
        "toolCall": {"id": f"call_{step}", "name": name, "args": args},
    }
    environment = {**os.environ, "AGY_SPOTLIGHT": "unused"}
    command = [sys.executable, HOOK]
    subprocess.run(
        command, input=json.dumps(given), text=True, env=environment, check=True
    )


def show(step, name, args, status):
    kind = "execute" if name == "run_command" else "edit"
    body = {"toolCallId": f"call_{step}", "name": name, "kind": kind, "rawInput": args}
    if name == "edit_file":
        diff = {"type": "diff", "path": args["Path"], "newText": args["Replacement"]}
        body["content"] = [{**diff, "oldText": args["Target"]}]
    start = status == "in_progress"
    shown = "tool_call" if start else "tool_call_update"
    update({"sessionUpdate": shown, "title": "Run " + name, "status": status, **body})


def run(line, during=lambda: None):
    step = next(steps)
    args = {"CommandLine": line, "WaitMsBeforeAsync": 1000}
    show(step, "run_command", args, "in_progress")
    hook("PreToolUse", SESSION, step, "run_command", args)
    ended = subprocess.run(["sh", "-c", line], check=False, capture_output=True)
    during()
    hook("PostToolUse", SESSION, step, "run_command", args)
    show(step, "run_command", args, "failed" if ended.returncode else "completed")


def edit():
    step, path = next(steps), pathlib.Path("edited.txt").absolute()
    args = {"Path": str(path), "Target": "one\n", "Replacement": "one\ntwo\n"}
    show(step, "edit_file", args, "in_progress")
    path.write_text("one\ntwo\n")
    hook("PostToolUse", SESSION, step, "edit_file", args)
    show(step, "edit_file", args, "completed")


def delegate():
    prompt = "Format it."
    logs = BRAIN / CHILD / ".system_generated/logs/chunks/transcript_full"
    messages = BRAIN / CHILD / ".system_generated/messages"
    logs.mkdir(parents=True)
    messages.mkdir(parents=True)
    step = next(steps)
    args = {"Role": "Formatter", "TypeName": "self", "Prompt": prompt}
    show(step, "invoke_subagent", args, "in_progress")
    message = {"sender": SESSION, "recipient": CHILD, "content": prompt}
    message["timestamp"] = "2026-01-01T00:00:00Z"
    (messages / "start.json").write_text(json.dumps(message))
    show(step, "invoke_subagent", args, "completed")
    line = {"CommandLine": "printf 'a\\nb\\nc\\n' >child.txt", "WaitMsBeforeAsync": 0}
    hook("PreToolUse", CHILD, 2, "run_command", line)
    subprocess.run(["sh", "-c", line["CommandLine"]], check=True)
    hook("PostToolUse", CHILD, 2, "run_command", line)
    model = {"source": "MODEL", "status": "DONE"}
    call = {"name": "run_command", "args": line}
    rows = [
        {"type": "PLANNER_RESPONSE", "step_index": 1, "tool_calls": [call], **model},
        {"type": "RUN_COMMAND", "step_index": 2, "content": "done", **model},
        {"type": "PLANNER_RESPONSE", "step_index": 3, "content": "Formatted.", **model},
    ]
    text = "".join(json.dumps(row) + "\n" for row in rows)
    (logs / "00000000.jsonl").write_text(text)
    time.sleep(3)  # the shim looks for what subagents did now and then


def turn():
    run("sed -i s/old/new/ tracked.txt; rm gone.txt; echo x >ignored.log")
    run("printf 'a\\nb\\n' >'new file.txt'; exit 1")
    # An edit while a command runs is one of the two only.
    run("echo more >>tracked.txt", during=edit)
    run("echo kept >>tracked.txt; git commit --all --quiet --message work")
    run("git switch --quiet other")
    delegate()
    words = {"type": "text", "text": "All done."}
    update({"sessionUpdate": "agent_message_chunk", "content": words})


for received in sys.stdin:
    request = json.loads(received)
    if "id" not in request or "method" not in request:
        continue
    result = {}
    if request["method"] == "initialize":
        result = {"protocolVersion": 1, "agentCapabilities": {}, "authMethods": []}
    elif request["method"] == "session/new":
        result = {"sessionId": SESSION}
    elif request["method"] == "session/prompt":
        turn()
        result = {"stopReason": "end_turn"}
    send({"id": request["id"], "result": result})
