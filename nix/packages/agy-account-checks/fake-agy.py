"""A stand-in for `agy`, for the agy-account checks.

`agy acp --login` signs in the account named by `FAKE_AGY_LOGIN`. `agy acp` serves ACP as the
account whose token is in the token file when it starts, or as `keyring` without `SSH_TTY`, and
rewrites that token as agy does when it refreshes one. Sessions and the turns answered in them
outlast the process; the model a client sets on a session does not. A model named `missing` is
refused. A prompt is answered with one line naming the account, the turn and the model.

`$HOME/fake-agy.json` scripts the accounts: those under `exhausted` end a turn on agy's quota
warning, and those under `signed_out` refuse to open or resume a session.
"""

import json
import os
import sys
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


def serve():
    if "SSH_TTY" in os.environ:
        login = read(token_file, {})
        account = login.get("id_token_email")
        if account:
            login["token"]["access_token"] = "refreshed"
            token_file.write_text(json.dumps(login))
    else:
        account = "keyring"
    models = {}
    for line in sys.stdin:
        message = json.loads(line)
        method, params, request = (
            message.get("method"),
            message.get("params", {}),
            message.get("id"),
        )
        script, turns = read(home / "fake-agy.json", {}), read(sessions_file, {})
        session = params.get("sessionId")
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
        elif method == "session/new":
            session = str(uuid.uuid4())
            turns[session] = 0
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
            if account in script.get("exhausted", []):
                text = "Working on it.\n\u26a0\ufe0f Individual quota reached. Resets in 3h 2m.\n"
            else:
                turns[session] += 1
                text = f"{account} answers turn {turns[session]} on {models.get(session, 'default')}\n"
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
            send({"id": request, "result": {}})
        sessions_file.write_text(json.dumps(turns))


if "--login" in sys.argv:
    token_file.parent.mkdir(parents=True, exist_ok=True)
    grant = {"access_token": "new", "refresh_token": "refresh"}
    token_file.write_text(
        json.dumps({"token": grant, "id_token_email": os.environ["FAKE_AGY_LOGIN"]})
    )
else:
    serve()
