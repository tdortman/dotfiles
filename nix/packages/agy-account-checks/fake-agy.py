"""A stand-in for `agy`, for the agy-account checks.

`agy acp --login` signs in the account named by `FAKE_AGY_LOGIN`. `agy acp` serves ACP as the
account whose token is in the token file when it starts, or as `keyring` without `SSH_TTY`, and
rewrites that token as agy does when it refreshes one. Sessions and the turns answered in them
outlast the process; the model a client sets on a session does not. A model named `missing` is
refused. A prompt is answered with one line naming the account, the turn and the model.

`$HOME/fake-agy.json` scripts the accounts: those under `exhausted` end a turn on agy's quota
warning (`account model` runs out for that model only), and those under `signed_out` refuse to open
or resume a session. The account under `outlasts` works on a prompt until every account's cooldown
is over and only it has no quota. A prompt saying `hold` runs until its session is cancelled. One that
starts with `hook ` is the payload of a PostToolUse hook, and answered with what `$HOOK` says to it. `grow N` has the
model's last call take N tokens, `delegate N` that of a subagent, and `$HOOK` then may stop the turn. A prompt saying `team` has
subagents that are stopped in several ways, and `$HOME/fake-agy-prompts.jsonl` lists the prompts of subagents. `$HOME/fake-agy-starts.json`
lists the size at which each `agy acp` was told to summarize its chats.
"""

import datetime
import json
import os
import re
import sqlite3
import subprocess
import sys
import urllib.request
import uuid
from pathlib import Path

home = Path.home()
token_file = home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
sessions_file = home / "fake-agy-sessions.json"


def read(path, default):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return default


def send(message):
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
    sys.stdout.flush()


def hooked(event, session, root, **fields):
    """What `$HOOK` answers to an event of a chat."""
    payload = {
        "hookEventName": event,
        "conversationId": session,
        "rootConversationId": root,
        "artifactDirectoryPath": str(token_file.with_name("brain") / session),
        **fields,
    }
    said = subprocess.run(
        [sys.executable, os.environ["HOOK"]],
        input=json.dumps(payload),
        stdout=subprocess.PIPE,
        text=True,
        check=True,
    ).stdout
    return json.loads(said)


def grow(session, tokens):
    """Logs a call of the model that took that many tokens."""
    brain = token_file.with_name("brain") / session / ".system_generated"
    (brain / "logs").mkdir(parents=True, exist_ok=True)
    trimmed = read(brain / "spotlight" / "trimmed.json", {"step": 0})["step"]
    now = datetime.datetime.now(datetime.UTC).isoformat()
    call = {"type": "PLANNER_RESPONSE", "step_index": trimmed + 5, "created_at": now}
    call |= {"input_tokens": 10_000, "cache_read_tokens": int(tokens) - 10_000}
    with (brain / "logs" / "transcript_full.jsonl").open("a") as log:
        log.write(json.dumps(call) + "\n")


def team(session, turns, asked):
    """Stores and logs a turn that agy could not finish, with its subagents, as agy does."""
    folder = token_file.with_name("brain")
    now = datetime.datetime.now(datetime.UTC)
    logs = {session: {"type": "USER_INPUT", "content": f"<USER_REQUEST>{asked}"}}
    with sqlite3.connect(token_file.with_name("conversation_summaries.db")) as db:
        db.execute(
            "CREATE TABLE conversation_summaries (conversation_id, parent_conversation_id, "
            "workspace_uris, status, not_fully_idle, killed)"
        )
        for name, parent, state, killed, ago in (
            ("sub-busy", session, "RUNNING", 0, 0),
            ("sub-nested", "sub-busy", "RUNNING", 0, 0),
            ("sub-empty", session, "IDLE", 0, 0),
            ("sub-done", session, "IDLE", 0, 0),
            ("sub-killed", session, "IDLE", 1, 0),
            ("sub-stale", session, "RUNNING", 0, 9),
        ):
            then = (now - datetime.timedelta(hours=ago)).isoformat()
            status = "CASCADE_RUN_STATUS_" + state
            place = json.dumps([f"file:///work%20of/{name}"])
            row = (name, parent, place, status, state == "RUNNING", killed)
            db.execute(
                "INSERT INTO conversation_summaries VALUES (?, ?, ?, ?, ?, ?)", row
            )
            call = {"type": "PLANNER_RESPONSE", "model": "m-sub"}
            logs[name] = call | {"created_at": then}
            turns[name] = 0
    for chat, row in logs.items():
        log = folder / chat / ".system_generated/logs/transcript_full.jsonl"
        log.parent.mkdir(parents=True, exist_ok=True)
        log.write_text(json.dumps(row) + "\n")
    messages = folder / session / ".system_generated/messages"
    messages.mkdir()
    for name in ("sub-empty", "sub-killed"):
        said = f'The subagent X (self) with id "{name}" encountered an error and has stopped: RESOURCE_EXHAUSTED (code 429)'
        message = {"sender": "system", "content": said, "timestamp": now.isoformat()}
        (messages / f"{name}.json").write_text(json.dumps(message))


def stopped(session, said):
    """Whether the hook stops a turn, after the calls of the model that the prompt asks for."""
    what, _, tokens = said.partition(" ")
    if what == "grow":
        grow(session, tokens)
    elif what == "delegate":
        grow("sub-1", tokens)
        grow("sub-2", 20_000)
        # The first call of a round is never stopped: agy would start it over and over.
        assert hooked("PreInvocation", "sub-1", session, invocationNum=0) == {}
        for chat in ("sub-1", "sub-2"):
            stop = hooked("PreInvocation", chat, session, invocationNum=1)
            assert stop == {"terminationBehavior": "terminate"}, (chat, stop)
        assert hooked("PreInvocation", session, session, invocationNum=0) == {}
        told = hooked("PreToolUse", session, session, toolCall={"name": "send_message"})
        assert told["decision"] == "deny", told
    else:
        return False
    return bool(hooked("PreInvocation", session, session, invocationNum=1))


def serve():
    starts = read(home / "fake-agy-starts.json", [])
    starts.append(os.environ.get("AGY_CLI_AUTO_COMPACT_OVERRIDE"))
    (home / "fake-agy-starts.json").write_text(json.dumps(starts))
    if "SSH_TTY" in os.environ:
        login = read(token_file, {})
        account = login.get("id_token_email")
        if account:
            login["token"]["access_token"] = "refreshed"
            token_file.write_text(json.dumps(login))
    else:
        account = "keyring"
    models = {}
    loaded = set()  # sessions this process opened or resumed
    held = {}  # session -> id of its prompt that runs until cancelled
    prompts = {}  # session -> what this process was asked in it
    folders = {}  # session -> where it was opened
    for line in sys.stdin:
        message = json.loads(line)
        method, params, request = (
            message.get("method"),
            message.get("params", {}),
            message.get("id"),
        )
        script, turns = read(home / "fake-agy.json", {}), read(sessions_file, {})
        session = params.get("sessionId")
        if method == "session/cancel" and session in held:
            send({"id": held.pop(session), "result": {"stopReason": "cancelled"}})
        if request is None or method is None:
            continue
        if method.startswith("session/") and (
            not account or account in script.get("signed_out", [])
        ):
            send(
                {
                    "id": request,
                    "error": {"code": -32000, "message": "Authentication required"},
                }
            )
        elif method == "initialize":
            info = {"name": "Antigravity ACP Server", "version": "1.6.1"}
            send({"id": request, "result": {"protocolVersion": 1, "agentInfo": info}})
        elif method == "session/new":
            session = str(uuid.uuid4())
            turns[session] = 0
            loaded.add(session)
            send({"id": request, "result": {"sessionId": session}})
        elif method.startswith("session/") and session not in turns:
            send(
                {
                    "id": request,
                    "error": {
                        "code": -32002,
                        "message": f"Session not found: {session}",
                    },
                }
            )
        elif method == "session/set_model":
            models[session] = params["modelId"]
            send({"id": request, "result": {}})
        elif (
            method == "session/set_config_option" and params.get("configId") == "model"
        ):
            if params["value"] == "missing":
                send(
                    {
                        "id": request,
                        "error": {"code": -32602, "message": "Unknown model: missing"},
                    }
                )
            else:
                models[session] = params["value"]
                options = [{"id": "model", "currentValue": params["value"]}]
                send({"id": request, "result": {"configOptions": options}})
        elif method == "session/prompt":
            if account == script.get("outlasts"):
                state_file = home / ".local/share/agy-accounts/state.json"
                state = read(state_file, {})
                state_file.write_text(json.dumps({**state, "exhausted": {}}))
                script = {"exhausted": [account]}
                (home / "fake-agy.json").write_text(json.dumps(script))
            exhausted = script.get("exhausted", [])
            if session not in loaded:
                error = {"code": -32002, "message": f"Session not loaded: {session}"}
                send({"id": request, "error": error})
                continue
            if params["prompt"][0]["text"] == "hold":
                held[session] = request
                continue
            model = models.get(session, "default")
            said = params["prompt"][-1]["text"]
            # agy logs the parts of a prompt as one text, with nothing between them.
            asked = "".join(part["text"] for part in params["prompt"])
            prompts.setdefault(session, []).extend(p["text"] for p in params["prompt"])
            if session.startswith("sub-"):
                with (home / "fake-agy-prompts.jsonl").open("a") as file:
                    entry = [account, session, model, folders[session], said]
                    file.write(json.dumps(entry) + "\n")
                ask = {"sessionId": session, "options": []}
                send({"id": 7, "method": "session/request_permission", "params": ask})
            if said == "team":
                team(session, turns, asked)
                for call, status in (("c1", "completed"), ("c2", "in_progress")):
                    start = {"sessionUpdate": "tool_call", "toolCallId": call}
                    params = {
                        "sessionId": session,
                        "update": start | {"status": status},
                    }
                    send({"method": "session/update", "params": params})
            if account in exhausted or f"{account} {model}" in exhausted:
                text = "Working on it.\n\u26a0\ufe0f Individual quota reached. Resets in 3h 2m.\n"
            elif said.startswith("hook "):
                text = subprocess.run(
                    [sys.executable, os.environ["HOOK"]],
                    input=said.removeprefix("hook "),
                    stdout=subprocess.PIPE,
                    text=True,
                    check=False,
                ).stdout
            elif stopped(session, said):
                text = ""
            else:
                turns[session] += 1
                text = f"{account} answers turn {turns[session]} on {model}\n"
                if said.startswith("Continue."):
                    others = re.findall(r"\bsub-\w+", said)
                    text = " ".join([account, "goes on", *others]) + "\n"
            update = {
                "sessionUpdate": "agent_message_chunk",
                "content": {"type": "text", "text": text},
            }
            send(
                {
                    "method": "session/update",
                    "params": {"sessionId": session, "update": update},
                }
            )
            send({"id": request, "result": {"stopReason": "end_turn"}})
        else:
            if method in ("session/load", "session/resume"):
                loaded.add(session)
                folders[session] = params.get("cwd")
            for said in prompts.get(session, []) if method == "session/load" else []:
                content = {"type": "text", "text": said}
                update = {"sessionUpdate": "user_message_chunk", "content": content}
                params = {"sessionId": session, "update": update}
                send({"method": "session/update", "params": params})
            send({"id": request, "result": {}})
        sessions_file.write_text(json.dumps(turns))


def usage():
    """`agy usage --json`, run in a home that holds only the login it reports on."""
    email = read(token_file, {}).get("id_token_email")
    script = read(Path(os.environ["FAKE_AGY_HOME"]) / "fake-agy.json", {})
    if not email or email in script.get("signed_out", []):
        sys.exit("Error: Please sign in to view account usage.")
    if script.get("lists_models"):
        url = os.environ["CLOUD_CODE_URL"] + "/v1internal:fetchAvailableModels"
        login = {"Authorization": f"Bearer {email}"}
        with urllib.request.urlopen(
            urllib.request.Request(url, b"{}", login)
        ) as answer:
            json.load(answer)
    exhausted = script.get("exhausted", [])
    third_party = any(entry.startswith(f"{email} claude") for entry in exhausted)
    later = datetime.timedelta(hours=3, minutes=2)
    reset = (datetime.datetime.now(datetime.UTC) + later).isoformat()
    gemini = [
        {"window": "weekly", "remaining_fraction": 0.4268, "reset_time": reset},
        {"window": "5h", "remaining_fraction": 0.5, "reset_time": reset},
    ]
    other = [{"window": w, "remaining_fraction": 1.0} for w in ("weekly", "5h")]
    for group, empty in ((gemini, email in exhausted), (other, third_party)):
        if empty:
            group[1] = {
                "window": "5h",
                "remaining_fraction": 0.0035,
                "reset_time": reset,
            }
    groups = [
        {"name": "Gemini Models", "buckets": gemini},
        {"name": "Claude and GPT models", "buckets": other},
    ]
    print(json.dumps({"command": {"data": {"groups": groups}}}))


if "--login" in sys.argv:
    token_file.parent.mkdir(parents=True, exist_ok=True)
    grant = {"access_token": "new", "refresh_token": "refresh"}
    token_file.write_text(
        json.dumps({"token": grant, "id_token_email": os.environ["FAKE_AGY_LOGIN"]})
    )
elif "usage" in sys.argv:
    usage()
else:
    serve()
