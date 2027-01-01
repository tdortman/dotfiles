"""Checks agy-account against a stand-in for `agy`, as an ACP client and from the command line.

Usage: check.py AGY_ACCOUNT...

AGY_ACCOUNT is the command that runs agy-account, `$HOOK` the script agy-spotlight, and `$STATS`
spotlight-stats. Each check gets a home of its own.
"""

import base64
import datetime
import fcntl
import hashlib
import http.server
import json
import os
import queue
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path

agy_account = sys.argv[1:]
fake = Path(__file__).with_name("fake-agy.py")
A, B, C = "a@example.com", "b@example.com", "c@example.com"
WARNING = "quota reached"


class Home:
    """A home whose `agy` is the stand-in."""

    def __init__(self):
        self.path = Path(tempfile.mkdtemp())
        bin = self.path / "bin"
        bin.mkdir()
        # `unsafe-agy` too, so that one installed on this machine is not the one that answers.
        for name in ("agy", "unsafe-agy"):
            (bin / name).write_text(f'#!/bin/sh\nexec {sys.executable} {fake} "$@"\n')
            (bin / name).chmod(0o755)
        self.env = {
            **os.environ,
            "HOME": str(self.path),
            "FAKE_AGY_HOME": str(self.path),
            "PATH": f"{bin}:{os.environ['PATH']}",
        }
        self.env.pop("XDG_DATA_HOME", None)
        self.env.pop("SSH_TTY", None)
        self.env.pop("TERN_PANE", None)
        self.env.pop("TERN_WINDOW_PANE", None)

    def cli(self, *args, **env):
        return subprocess.run(
            [*agy_account, *args],
            env={**self.env, **env},
            capture_output=True,
            text=True,
            check=False,
        )

    def login(self, *accounts):
        for account in accounts:
            done = self.cli("login", FAKE_AGY_LOGIN=account)
            assert done.returncode == 0 and account in done.stdout, done

    def script(self, **accounts):
        (self.path / "fake-agy.json").write_text(json.dumps(accounts))

    def listed(self):
        """The accounts `list` names, without the quota under each."""
        lines = self.cli("list").stdout.splitlines()
        return [line for line in lines if line and not line.startswith("    ")]

    def stored(self, account):
        return json.loads(
            (self.path / ".local/share/agy-accounts" / f"{account}.json").read_text()
        )

    def lapse(self, account):
        """Lets the cooldown of an account end."""
        path = self.path / ".local/share/agy-accounts/state.json"
        with path.with_name("lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            state = json.loads(path.read_text())
            del state["exhausted"][account]
            path.write_text(json.dumps(state))


BEFORE = 'Prior conversation (context only):\nUser: "one"\nAssistant: "done"\nEnd of prior conversation.\n'


def prompt(session, text, before=None):
    """A prompt, after the chat `before` it that Tern gives the model alone."""
    parts = [{"type": "text", "text": text}]
    if before:
        hidden = {"annotations": {"audience": ["assistant"]}}
        parts.insert(0, {"type": "text", "text": before, **hidden})
    return {"sessionId": session, "prompt": parts}


class Client:
    """An ACP client of `agy-account run agy acp`."""

    def __init__(self, home, capabilities=None, load=None):
        self.process = subprocess.Popen(
            [*agy_account, "run", "agy", "acp", "--dangerously-skip-permissions"],
            env=home.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        )
        assert self.process.stdin and self.process.stdout  # both are pipes
        self.stdin, self.stdout = self.process.stdin, self.process.stdout
        self.messages = queue.Queue()
        self.updates = []  # all that was shown
        self.calls = []  # what was said of calls of tools: their ids and states
        self.extensions = queue.Queue()
        self.serial = 0
        threading.Thread(target=self.read, daemon=True).start()
        params = {"protocolVersion": 1, "clientCapabilities": capabilities or {}}
        self.initialized = self.call("initialize", params)[0]["result"]
        opening = {"cwd": str(home.path), "mcpServers": []}
        if load:
            self.session = load
            self.call("session/load", {"sessionId": load, **opening})
            return
        self.opened = self.call("session/new", opening)[0]["result"]
        self.session = self.opened["sessionId"]

    def read(self):
        for line in self.stdout:
            message = json.loads(line)
            if message.get("method", "session/update") == "session/update":
                self.messages.put(message)
            else:
                self.extensions.put((message["method"], message["params"]))

    def call(self, method, params):
        """The response to a request and the text the agent said before it, once nothing more arrives."""
        self.send(method, params)
        responses, text = [], ""
        while True:
            try:
                message = self.messages.get(timeout=0.3 if responses else 30)
            except queue.Empty:
                break
            if "method" in message:
                update = message["params"]["update"]
                self.updates.append(update)
                if "toolCallId" in update:
                    self.calls.append((update["toolCallId"], update["status"]))
                else:
                    text += update["content"]["text"]
            else:
                assert message["id"] == self.serial, message
                responses.append(message)
        assert len(responses) == 1, (
            f"{method} got {len(responses)} responses: {responses}"
        )
        return responses[0], text

    def prompt(self, text, before=None):
        return self.call("session/prompt", prompt(self.session, text, before))

    def send(self, method, params):
        """Sends a request without waiting for its response, and returns its id."""
        self.serial += 1
        self.notify(method, params, id=self.serial)
        return self.serial

    def notify(self, method, params, **request):
        message = {"jsonrpc": "2.0", "method": method, "params": params, **request}
        self.stdin.write(json.dumps(message) + "\n")
        self.stdin.flush()

    def receive(self):
        return self.messages.get(timeout=30)

    def said(self):
        """The text of the next message, which is an update."""
        return self.receive()["params"]["update"]["content"]["text"]

    def said_until(self, words):
        """The text of the next messages, up to the one with these words."""
        text = ""
        while words not in text:
            update = self.receive()["params"]["update"]
            text += update.get("content", {}).get("text", "")
        return text

    def extension(self, method):
        """The params of the next notification of a kind that is no session update."""
        while True:
            name, params = self.extensions.get(timeout=30)
            if name == method:
                return params

    def close(self):
        self.stdin.close()
        assert self.process.wait(30) == 0


def rotates_when_an_account_runs_out():
    home = Home()
    home.login(A, B)
    assert home.listed() == [f"▶ {A}", f"  {B}"], home.listed()
    client = Client(home)
    client.call("session/set_model", {"sessionId": client.session, "modelId": "m2"})
    assert client.prompt("one")[1] == f"{A} answers turn 1 on m2\n"

    home.script(exhausted=[A])
    response, said = client.prompt("two")
    assert response["result"] == {"stopReason": "end_turn"}, response
    assert WARNING in said and "Continuing on b: a is out of quota." in said, said
    # The session and the model the client chose moved to the other account with the prompt.
    assert said.endswith(f"{B} answers turn 2 on m2\n"), said
    # The store keeps the token as the first account's agy last refreshed it.
    assert home.stored(A)["token"]["access_token"] == "refreshed", home.stored(A)

    # The account that ran out is not asked again while its quota is out.
    assert client.prompt("three")[1] == f"{B} answers turn 3 on m2\n"

    listed = home.listed()
    assert listed[0] == f"▶ {B}" and listed[1].startswith(f"  {A}  out of quota"), (
        listed
    )
    # It is left alone until the reset time agy named, here in 3h 2m.
    state = json.loads((home.path / ".local/share/agy-accounts/state.json").read_text())
    assert abs(state["exhausted"][A] - time.time() - (3 * 3600 + 2 * 60)) < 60, state

    # With every account out of quota each is asked once, and the turn waits for one until it is stopped.
    home.script(exhausted=[A, B])
    four = client.send("session/prompt", prompt(client.session, "four"))
    said = client.said_until("No account is left, going on by itself ")
    assert said.count(WARNING) == 2 and "answers" not in said, said
    client.notify("session/cancel", {"sessionId": client.session})
    ended = client.receive()
    assert ended["id"] == four and ended["result"]["stopReason"] == "cancelled", ended
    client.close()

    assert home.cli("reset", "nobody@example.com").returncode == 1
    home.script(exhausted=[B])
    assert home.cli("reset", A).returncode == 0
    listed = home.listed()
    assert listed[0] == f"▶ {A}" and "out of quota" in listed[1], listed
    home.script()
    assert home.cli("reset").returncode == 0
    assert home.listed() == [f"▶ {A}", f"  {B}"], home.listed()


def has_subagents_go_on_after_a_switch():
    home, c = Home(), "c@example.com"
    home.login(A, B, c)
    # The quota of the second account ends too, for the subagents only: the chat itself ends its turn.
    home.script(exhausted=[A, f"{B} m-sub"])
    client = Client(home)
    response, said = client.prompt("team", BEFORE)
    assert response["result"] == {"stopReason": "end_turn"}, response
    # The chat goes on instead of starting over, and nothing the subagents say gets into it.
    assert f"{B} goes on sub-busy sub-empty\n" in said, said
    assert "Continuing on c: b is out of quota." in said, said
    assert said.endswith(f"{c} goes on sub-busy sub-empty\n"), said
    assert said.count(WARNING) == 1, said
    # A call that its `agy` can no longer end does not stay at work.
    states = [("c1", "completed"), ("c2", "in_progress"), ("c2", "failed")]
    assert client.calls == states, client.calls

    # Each that was at work is opened in its folder on its model. One that is done, killed or left from an earlier
    # `agy` stays as it is.
    lines = (home.path / "fake-agy-prompts.jsonl").read_text().splitlines()
    asked = [json.loads(line) for line in lines]
    assert sorted(entry[:4] for entry in asked) == [
        [account, sub, "m-sub", f"/work of/{sub}"]
        for account in (B, c)
        for sub in ("sub-busy", "sub-empty", "sub-nested")
    ], asked
    for _, sub, _, _, text in asked:
        assert text.startswith("Continue."), text
        assert ("sub-nested" in text) == (sub == "sub-busy"), (sub, text)
    # What a subagent asks the user is asked in the chat that the client knows.
    assert client.extension("session/request_permission")["sessionId"] == client.session

    # Later turns are the user's own.
    assert client.prompt("next")[1] == f"{c} answers turn 3 on default\n"
    client.close()


def goes_on_once_quota_is_back():
    # The account that is back first may be the one agy still runs on, or another.
    for back in (B, A):
        home = Home()
        home.login(A, B)
        home.env["AGY_ACCOUNT_REFRESH"] = "0.5"
        home.script(exhausted=[A, B])
        client = Client(home)
        turn = client.send("session/prompt", prompt(client.session, "team"))
        client.said_until("No account is left, ")
        prompts = home.path / "fake-agy-prompts.jsonl"
        prompts.unlink(missing_ok=True)
        # It says so once, and asks no account meanwhile.
        time.sleep(1.5)
        assert client.messages.empty() and not prompts.exists()

        home.script()
        home.lapse(back)
        said = client.said_until("goes on")
        assert f"Continuing on {back[0]}: Quota is back." in said, said
        assert said.endswith(f"{back} goes on sub-busy sub-empty\n"), said
        assert client.receive()["id"] == turn
        asked = [json.loads(line)[:2] for line in prompts.read_text().splitlines()]
        subs = ("sub-busy", "sub-empty", "sub-nested")
        assert sorted(asked) == [[back, sub] for sub in subs], asked
        client.close()


def skips_an_account_that_cannot_resume():
    home = Home()
    home.login(A, B)
    home.env["AGY_ACCOUNT_REFRESH"] = "0.5"
    client = Client(home)
    assert client.prompt("one")[1] == f"{A} answers turn 1 on default\n"

    home.script(exhausted=[A], signed_out=[B])
    turn = client.send("session/prompt", prompt(client.session, "two"))
    said = client.said_until("No account is left, ")
    assert WARNING in said and "answers" not in said, said
    assert "b could not resume the session (Authentication required)" in said, said

    # Its sign-in is back: the session is resumed in it, though its process already runs.
    home.script(exhausted=[A])
    home.lapse(B)
    assert client.said_until("answers").endswith(f"{B} answers turn 2 on default\n")
    assert client.receive()["id"] == turn

    # The first account's quota is back: the session returns to it once this one runs out.
    home.script(exhausted=[B])
    home.lapse(A)
    assert client.prompt("four")[1].endswith(f"{A} answers turn 3 on default\n")
    client.close()


def goes_on_after_a_dot():
    home = Home()
    home.login(A)
    client = Client(home)
    client.prompt("one")
    # The model is told to go on, and a chat opened again shows what the user wrote.
    said = client.prompt(" .\n")[1]
    assert said == f"{A} goes on\n", said
    where = {"sessionId": client.session, "cwd": str(home.path), "mcpServers": []}
    shown = client.call("session/load", where)[1]
    assert shown == "one.", shown
    # Any other message is left alone.
    said = client.prompt(". ok")[1]
    assert said == f"{A} answers turn 3 on default\n", said
    # So it is after an edit, when Tern sends the chat so far along.
    twice = json.dumps(BEFORE + "two")
    said = client.prompt(".", BEFORE.replace('"one"', twice))[1]
    assert said == f"{A} goes on\n", said
    # Opened again, the chat shows the messages of before as such.
    client.updates.clear()
    client.call("session/load", where)
    shown = [
        (update["sessionUpdate"].split("_")[0], update["content"]["text"])
        for update in client.updates
        if update["sessionUpdate"].endswith("message_chunk")
    ]
    before = [("user", "one"), ("agent", "done"), ("user", "two"), ("agent", "done")]
    assert shown[-5:] == [*before, ("user", ".")], shown
    # Each has an id of its own, or Tern would join those that follow each other.
    assert len({update.get("messageId") for update in client.updates[-5:]}) == 5
    client.close()


def returns_to_an_account_whose_cooldown_ended_during_the_turn():
    home = Home()
    home.login(A, B)
    client = Client(home)
    home.script(exhausted=[A], outlasts=B)
    response, said = client.prompt("one")
    assert response["result"] == {"stopReason": "end_turn"}, response
    assert "Continuing on a: b is out of quota." in said, said
    assert said.endswith(f"{A} answers turn 1 on default\n"), said
    client.close()


def leaves_agy_alone_without_accounts():
    home = Home()
    client = Client(home)
    assert client.prompt("one")[1] == "keyring answers turn 1 on default\n"
    client.close()


def stays_on_an_account_until_it_runs_out():
    home = Home()
    home.login(A, B)
    client = Client(home)
    home.script(exhausted=[A])
    assert client.prompt("one")[1].endswith(f"{B} answers turn 1 on default\n")
    # The first account has quota again, but would read all of the chat anew.
    home.script()
    assert home.cli("reset").returncode == 0
    assert client.prompt("two")[1] == f"{B} answers turn 2 on default\n"
    client.close()
    assert home.listed() == [f"  {A}", f"▶ {B}"], home.listed()


def uses_the_account_with_the_most_quota_left():
    home = Home()
    home.login(A, B, C)
    home.script(left={A: 0.1, B: 0.2, C: 0.4})
    assert home.listed() == [f"  {C}", f"  {B}", f"▶ {A}"], home.listed()
    # A new chat starts on the fullest account.
    client = Client(home)
    assert client.prompt("one")[1] == f"{C} answers turn 1 on default\n"
    # It stays there when another has more, and once it runs out goes on where most is left.
    home.script(left={A: 0.3, B: 0.2, C: 0.1})
    assert home.listed() == [f"  {A}", f"  {B}", f"▶ {C}"], home.listed()
    assert client.prompt("two")[1] == f"{C} answers turn 2 on default\n"
    # An earlier chat opened again stays on the account used last.
    again = Client(home, load=client.session)
    client.close()
    assert again.prompt("three")[1].startswith(f"{C} answers"), again.updates
    home.script(exhausted=[C])
    assert f"{A} answers" in again.prompt("four")[1], again.updates
    again.close()

    # A limit that was reset since it was read counts as full.
    path = home.path / ".local/share/agy-accounts/state.json"
    state = json.loads(path.read_text())
    state["left"] = {
        A: [["Gemini", "weekly", 60, time.time() + 9000]],
        B: [["Gemini", "weekly", 90, None], ["Gemini", "5h", 2, time.time() - 1]],
        C: [],
    }
    path.write_text(json.dumps(state))
    client = Client(home)
    assert client.prompt("one")[1] == f"{B} answers turn 1 on default\n"
    client.close()


def removes_accounts():
    home = Home()
    home.login(A, B)
    assert home.listed() == [f"▶ {A}", f"  {B}"], home.listed()
    assert home.cli("remove", B).returncode == 0
    assert home.listed() == [f"▶ {A}"], home.listed()
    client = Client(home)
    assert client.prompt("one")[1] == f"{A} answers turn 1 on default\n"
    client.close()


def waiting_client():
    """A client with one turn held on the first account and another kept back for the second."""
    home = Home()
    home.login(A, B)
    client = Client(home)
    params = {"cwd": str(home.path), "mcpServers": []}
    other = client.call("session/new", params)[0]["result"]["sessionId"]
    held = client.send("session/prompt", prompt(client.session, "hold"))
    home.script(exhausted=[A])
    waiting = client.send("session/prompt", prompt(other, "two"))
    assert WARNING in client.said()
    note = client.said()
    assert "Continuing on b once the other running turns end: " in note, note
    return client, other, held, waiting


def switches_once_the_other_turns_end():
    client, _, held, waiting = waiting_client()
    client.notify("session/cancel", {"sessionId": client.session})
    ended = client.receive()
    assert ended["id"] == held and ended["result"]["stopReason"] == "cancelled", ended
    assert "Continuing on b: " in client.said()
    assert client.said() == f"{B} answers turn 1 on default\n"
    assert client.receive()["id"] == waiting
    client.close()

    # A prompt cancelled while it waits is answered, and not sent later.
    client, other, held, waiting = waiting_client()
    client.notify("session/cancel", {"sessionId": other})
    ended = client.receive()
    assert ended["id"] == waiting and ended["result"]["stopReason"] == "cancelled", (
        ended
    )
    client.notify("session/cancel", {"sessionId": client.session})
    assert client.receive()["id"] == held
    client.close()
    assert client.messages.empty()


def keeps_quota_groups_apart():
    home = Home()
    home.login(A, B)
    client = Client(home)
    model = {"sessionId": client.session, "modelId": "claude-x"}
    client.call("session/set_model", model)
    home.script(exhausted=[f"{A} claude-x"])
    assert client.prompt("one")[1].endswith(f"{B} answers turn 1 on claude-x\n")
    listed = home.listed()
    assert listed[0].startswith(f"  {A}  out of quota: Claude/GPT for "), listed
    # The first account still serves Gemini models.
    client.call("session/set_model", {**model, "modelId": "gemini-x"})
    home.script(exhausted=[f"{A} claude-x", f"{B} gemini-x"])
    assert client.prompt("two")[1].endswith(f"{A} answers turn 2 on gemini-x\n")
    client.close()

    # Signing in again drops what was known of an account's quota.
    home.script()
    home.login(A)
    assert home.listed() == [f"▶ {A}", f"  {B}"], home.listed()


def opens_new_sessions_on_the_chosen_model():
    home = Home()
    home.login(A, B)
    home.env["AGY_ACP_MODEL"] = "m3"
    client = Client(home)
    # The client learns of the session only once it runs on that model.
    assert client.opened["configOptions"] == [{"id": "model", "currentValue": "m3"}], (
        client.opened
    )
    assert client.prompt("one")[1] == f"{A} answers turn 1 on m3\n"
    home.script(exhausted=[A])
    assert client.prompt("two")[1].endswith(f"{B} answers turn 2 on m3\n")
    chosen = {"sessionId": client.session, "configId": "model", "value": "m4"}
    client.call("session/set_config_option", chosen)
    client.close()

    # An earlier session opens on the model it ran on, one from before that was kept on the chosen one.
    earlier = {"sessionId": client.session, "cwd": str(home.path), "mcpServers": []}
    kept = home.path / ".local/share/agy-accounts/models" / client.session
    kept.rename(home.path / "kept")
    for method, model in (("session/load", "m3"), ("session/resume", "m4")):
        client = Client(home)
        opened = client.call(method, earlier)[0]["result"]
        assert opened["configOptions"][0]["currentValue"] == model, opened
        client.session = earlier["sessionId"]
        assert client.prompt("again")[1].endswith(f" on {model}\n"), model
        client.close()
        if model == "m3":
            (home.path / "kept").replace(kept)

    # A model agy refuses still opens the session, on agy's default.
    home = Home()
    home.login(A)
    home.env["AGY_ACP_MODEL"] = "missing"
    client = Client(home)
    assert "configOptions" not in client.opened, client.opened
    assert client.prompt("one")[1] == f"{A} answers turn 1 on default\n"
    client.close()


def signs_in_to_an_mcp_server_again():
    asked = {}

    class Server(http.server.BaseHTTPRequestHandler):
        """An MCP server's OAuth endpoints, which trade any code for a token."""

        def answer(self, body):
            data = json.dumps(body).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            base = f"http://{self.headers['Host']}"
            if self.path == "/.well-known/oauth-protected-resource/mcp":
                self.answer({"authorization_servers": [f"{base}/"]})
            elif self.path == "/.well-known/oauth-authorization-server":
                self.answer({"authorization_endpoint": f"{base}/authorize"})
            else:
                self.send_error(404)

        def do_POST(self):
            asked.update(
                urllib.parse.parse_qsl(
                    self.rfile.read(int(self.headers["Content-Length"])).decode()
                )
            )
            self.answer(
                {
                    "access_token": "fresh",
                    "token_type": "Bearer",
                    "refresh_token": "again",
                    "expires_in": 600,
                }
            )

        def log_message(self, format, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Server)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_port}"
    home = Home()
    tokens = home.path / ".gemini" / "antigravity-cli" / "mcp_oauth_tokens.json"
    tokens.parent.mkdir(parents=True)
    other = {"client_id": "other", "token": {"access_token": "kept"}}
    login = {
        "auth_style": 1,
        "client_id": "client",
        "token": {"access_token": "stale"},
        "token_url": f"{base}/token",
    }
    tokens.write_text(
        json.dumps({f"{base}/mcp": login, "https://other.example/mcp": other})
    )

    # BROWSER keeps the sign-in page out of a real browser.
    done = subprocess.run(
        [*agy_account, "mcp", "127.0.0.1"],
        env={**home.env, "BROWSER": "true"},
        input="the-code\n",
        capture_output=True,
        text=True,
        check=False,
    )
    assert done.returncode == 0, done.stderr
    link = next(
        line
        for line in done.stdout.splitlines()
        if line.startswith(f"{base}/authorize?")
    )
    shown = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(link).query))
    assert (shown["client_id"], shown["resource"], shown["response_type"]) == (
        "client",
        f"{base}/mcp",
        "code",
    ), shown
    # The server gets the pasted code with the secret whose hash the sign-in page was given.
    assert (asked["code"], asked["client_id"], asked["redirect_uri"]) == (
        "the-code",
        "client",
        shown["redirect_uri"],
    ), asked
    challenge = base64.urlsafe_b64encode(
        hashlib.sha256(asked["code_verifier"].encode()).digest()
    ).rstrip(b"=")
    assert shown["code_challenge"] == challenge.decode(), (shown, asked)
    saved = json.loads(tokens.read_text())
    token = saved[f"{base}/mcp"]["token"]
    assert (token["access_token"], token["refresh_token"]) == (
        "fresh",
        "again",
    ) and token["expiry"], token
    assert (
        saved[f"{base}/mcp"]["client_id"] == "client"
        and saved["https://other.example/mcp"] == other
    ), saved
    assert tokens.stat().st_mode & 0o777 == 0o600, oct(tokens.stat().st_mode)

    # Without a part of the URL that picks one login, nothing is asked or changed.
    assert home.cli("mcp").returncode == 1
    server.shutdown()


def lists_remaining_quota():
    home = Home()
    home.login(A, B)
    active = home.path / ".gemini/antigravity-cli/antigravity-oauth-token"
    before = active.read_bytes()
    home.script(exhausted=[A], signed_out=[B])
    listed = home.cli("list").stdout.splitlines()
    lines = [line.rstrip() for line in listed if line]
    assert lines[:2] == [
        f"▶ {B}",
        "    quota unknown: Error: Please sign in to view account usage.",
    ], lines
    lines = lines[2:]
    # An empty quota is a cooldown until its reset, so the next prompt goes elsewhere.
    assert lines[0].startswith(f"  {A}  out of quota: Gemini for "), lines
    # One line per limit, each with a bar of what is left, the group named once.
    weekly, five_hour = lines[1].split(), lines[2].split()
    assert weekly[:2] == ["Gemini", "weekly"] and weekly[3] == "42%", lines
    assert five_hour[0] == "5h" and five_hour[2:5] == ["0%", "resets", "in"], lines
    assert lines[3].split()[:2] == ["Claude/GPT", "weekly"], lines
    assert lines[4].split()[0] == "5h" and lines[4].endswith("100%"), lines
    # The bars start in one column.
    assert lines[1].index("█") == lines[3].index("█"), lines
    # Each account is asked in a home of its own: the login in use stays.
    assert active.read_bytes() == before

    # Quota that agy reports as left ends the cooldown.
    home.script(signed_out=[B])
    assert home.listed() == [f"▶ {A}", f"  {B}"], home.listed()


def learns_the_level_of_an_orchestrators_worker():
    """agy lists the worker without its level, which the same model at that level gives away."""
    asked = []
    models = {
        "low": {"displayName": "Gemini Nova (Low)", "thinkingLevel": 1},
        "top": {"displayName": "Gemini Nova (Extreme)", "thinkingLevel": 100},
        "else": {"displayName": "Gemini Neon (High)", "thinkingLevel": 100},
        "worker": {"displayName": "Gemini Nova (Orchestrator)", "thinkingLevel": 100},
        "planner": {"displayName": "Orchestrator (Neon)", "thinkingLevel": 100},
        "tab": {},
    }

    class Google(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            asked.append((self.path, self.headers["Authorization"], body))
            self.send_response(200)
            self.end_headers()
            self.wfile.write(json.dumps({"models": models}).encode())

        def log_message(self, format, *args):
            pass

    google = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Google)
    threading.Thread(target=google.serve_forever, daemon=True).start()
    home = Home()
    home.login(A)
    home.script(lists_models=True)
    url = f"http://127.0.0.1:{google.server_port}"
    listed = home.cli("list", CLOUD_CODE_URL=url)
    google.shutdown()
    assert "42%" in listed.stdout, listed
    assert asked == [("/v1internal:fetchAvailableModels", f"Bearer {A}", b"{}")], asked
    known = home.path / ".local/share/agy-accounts/workers.json"
    assert json.loads(known.read_text()) == {
        "Gemini Nova (Orchestrator)": "Gemini Nova (Extreme)"
    }, known.read_text()


def tells_tern_about_the_account_and_quota():
    home = Home()
    home.login(A, B)
    client = Client(home, {"session": {"notices": {}}})
    assert client.initialized["agentCapabilities"]["quota"] == {}, client.initialized
    status = client.extension("_auth/status_update")["authStatus"]
    assert status["account"]["email"] == A and status["label"] == "a", status

    answer = client.call("quota/status", {})[0]["result"]
    plan, other = answer["pools"]
    assert plan["poolId"] == "plan" and other["label"] == "Claude/GPT", answer
    weekly, five_hour = plan["meters"]
    assert (weekly["window"], weekly["usedPercent"]) == ("P7D", 58), answer
    assert (five_hour["window"], five_hour["usedPercent"]) == ("PT5H", 50), answer
    assert isinstance(five_hour["resetsAt"], int), answer

    # Switching is a notice beside the reply, then the new account and its quota.
    home.script(exhausted=[A])
    client.send("session/prompt", prompt(client.session, "one"))
    client.said()  # the quota warning
    status = client.extension("_auth/status_update")["authStatus"]
    assert status["account"]["email"] == B, status
    notice = client.receive()["params"]["update"]
    # The title holds one account, as Tern cuts it off after a line. What happened wraps under it.
    assert notice["sessionUpdate"] == "notice", notice
    assert notice["title"] == "Continuing on b", notice
    assert notice["description"] == "a is out of quota.", notice
    assert client.said() == f"{B} answers turn 1 on default\n"
    assert client.receive()["result"] == {"stopReason": "end_turn"}
    pushed = client.extension("quota/status_update")["pools"]
    assert pushed[0]["meters"][1]["usedPercent"] == 50, pushed
    client.close()


def refreshes_quota_and_leaves_an_empty_account():
    home = Home()
    home.login(A, B)
    home.env["AGY_ACCOUNT_REFRESH"] = "0.5"
    client = Client(home)
    client.call("quota/status", {})
    assert client.extension("_auth/status_update")["authStatus"]["label"] == "a"

    # A running turn sees the quota fall, and keeps its account.
    held = client.send("session/prompt", prompt(client.session, "hold"))
    home.script(exhausted=[A])
    deadline = time.time() + 30
    while True:
        name, params = client.extensions.get(timeout=30)
        assert name == "quota/status_update", (name, params)
        if params["pools"][0]["meters"][1]["usedPercent"] == 100:
            break
        assert time.time() < deadline, params
    assert client.messages.empty()

    # The account is left once the turn ends, before another prompt fails on it.
    client.notify("session/cancel", {"sessionId": client.session})
    assert client.receive()["id"] == held
    assert client.extension("_auth/status_update")["authStatus"]["label"] == "b"
    assert client.prompt("one")[1] == f"{B} answers turn 1 on default\n"

    # Quota used up elsewhere is noticed while the chat is idle. `list` learns that the first account is back.
    home.script(exhausted=[B])
    home.listed()
    assert client.extension("_auth/status_update")["authStatus"]["label"] == "a"
    assert client.prompt("two")[1] == f"{A} answers turn 2 on default\n"

    # With no quota anywhere the account stays.
    home.script(exhausted=[A, B])
    while (
        client.extension("quota/status_update")["pools"][0]["meters"][1]["usedPercent"]
        != 100
    ):
        pass
    time.sleep(1.5)
    while not client.extensions.empty():
        assert client.extensions.get()[0] == "quota/status_update"
    client.close()


def shaping_home():
    """A home with a stand-in for `omp run shaper.ts`, which fetches omp's package and asks a paid service. It keeps
    the first line of a result and notes each request; it trims a chat from 400K to 60K tokens, unless told to fail."""
    home = Home()
    asked = home.path / "asked.json"
    (home.path / "bin/unsafe-omp").write_text(f"""#!{sys.executable}
import json, os, socket, sys, threading
assert os.environ["BUN_BE_BUN"] == "1" and sys.argv[1:3] == ["run", "--install=fallback"], sys.argv
def serve():
    server = socket.socket(socket.AF_UNIX)
    server.bind(sys.argv[4])
    server.listen()
    pending = {{}}
    while True:
        client = server.accept()[0]
        got = json.loads(client.makefile("rb").read())
        if "ttsr" in got:
            key = (got["conversation"], got["callId"])
            if got["ttsr"] == "pre":
                open({str(asked)!r}, "w").write(json.dumps(got))
                if "fail-ttsr" in got["text"]:
                    reply = {{"error": "ttsr broken"}}
                elif "ArgumentParser" in got["text"]:
                    reply = {{"block": True, "reason": "Use typer\\nTTSR matched rule: python-scripts-require-typer"}}
                elif "cudaStreamCreate" in got["text"]:
                    pending[key] = "<system-reminder rule=\\"prefer-cccl-runtime\\">Use CCCL</system-reminder>"
                    reply = {{"pending": True}}
                else:
                    reply = {{}}
            else:
                reminder = pending.pop(key, None)
                reply = {{"text": reminder}} if reminder and not got.get("failed") else {{}}
            client.sendall(json.dumps(reply).encode())
            client.close()
            continue
        if "edited" in got:
            if got["edited"] == "/src/fail.rs":
                wrong = {{"error": "diagnose.ts ended with 1"}}
            else:
                who = " by a subagent" if got["subagent"] else ""
                created = " (created)" if got.get("created") else ""
                wrong = {{"text": "LSP Diagnostics for " + got["edited"] + who + created}} if got["edited"] else {{}}
            client.sendall(json.dumps(wrong).encode())
            client.close()
            continue
        open({str(asked)!r}, "w").write(json.dumps(got))
        lines = got["text"].split("\\n")
        answer = {{"text": lines[0] + "\\n[cut: " + got["copy"] + "]", "copy": got["text"], "saved": 1500, "kept": 1,
                  "scores": [None, *range(1, len(lines))], "why": "a" + "f" + "b" * (len(lines) - 2)}}
        if "fail" in got["intent"]:
            answer = {{"error": "no ranking"}}
        elif "keep" in got["intent"]:
            answer = {{}}
        client.sendall(json.dumps(answer).encode())
        client.close()
threading.Thread(target=serve, daemon=True).start()
for line in sys.stdin:
    got = json.loads(line)
    if "check" in got:
        print(json.dumps({{"error": "moved"}} if os.path.exists({str(home.path / "moved")!r}) else {{"checked": True}}), flush=True)
        continue
    open({str(home.path / "trims")!r}, "a").write(line)
    if os.path.exists({str(home.path / "fail")!r}):
        print(json.dumps({{"error": "unknown format"}}), flush=True)
        continue
    folder = os.path.expanduser("~/.gemini/antigravity-cli/brain/") + got["conversation"] + "/.system_generated/spotlight"
    os.makedirs(folder, exist_ok=True)
    open(folder + "/trimmed.json", "w").write(json.dumps({{"step": 100 * len(open({str(home.path / "trims")!r}).readlines())}}))
    print(json.dumps({{"before": 400000, "after": 60000, "ranked": True}}), flush=True)
open({str(home.path / "ended")!r}, "w").close()
""")
    (home.path / "bin/unsafe-omp").chmod(0o755)
    shaper = home.path / ".local/share/agy-spotlight/shaper.ts"
    shaper.parent.mkdir(parents=True)
    shaper.touch()
    hook = home.path / "bin/agy-spotlight"
    hook.write_text(f'#!/bin/sh\nexec {sys.executable} {os.environ["HOOK"]} "$@"\n')
    hook.chmod(0o755)
    return home


def shortens_long_tool_output():
    home = shaping_home()
    home.login(A)
    asked = home.path / "asked.json"
    client = Client(home)
    while not list(home.path.glob(".gemini/antigravity-cli/*.sock")):
        time.sleep(0.05)
    artifacts = home.path / "brain/chat-1"

    def hook(name, args, result, step=1, root="chat-1"):
        """What the model gets instead of a result, and what the shaper was asked."""
        asked.unlink(missing_ok=True)
        payload = {
            "toolCall": {"id": f"call_{step}", "name": name, "args": args},
            "stepIdx": step,
            "result": result,
            "error": "",
            "artifactDirectoryPath": str(artifacts),
            "conversationId": "chat-1",
            "rootConversationId": root,
        }
        said = client.prompt("hook " + json.dumps(payload))[1]
        got = json.loads(asked.read_text()) if asked.exists() else None
        return json.loads(said).get("overwriteResult") if said else "failed", got

    body = "\n".join(f"line {n} of the output" for n in range(1, 201))

    # An edit is told with what is wrong in the file now, and one of a subagent asks as such.
    edit = {"Path": "/src/a.rs"}
    told, _ = hook("edit_file", edit, "Applied 1 edit.")
    assert told == "Applied 1 edit.\n\nLSP Diagnostics for /src/a.rs", told
    told, _ = hook("edit_file", edit, "Applied 1 edit.", root="main")
    assert told.endswith("LSP Diagnostics for /src/a.rs by a subagent"), told

    # A file is asked for with its lines and where they start.
    short, got = hook(
        "read_file", {"Path": "/src/a.rs"}, f"Showing lines 1-200 of 200\n{body}"
    )
    assert short.startswith("Showing lines 1-200 of 200\nline 1 of the output\n"), short
    assert (got["conversation"], got["step"]) == ("chat-1", 1), got
    assert (got["tool"], got["path"], got["firstLine"], got["text"]) == (
        "read",
        "/src/a.rs",
        1,
        body,
    ), got
    assert "range" not in got, got
    part = {"Path": "/src/a.rs", "StartLine": 301, "EndLine": 500}
    _, got = hook("read_file", part, f"Showing lines 301-500 of 900\n{body}")
    assert (got["range"], got["firstLine"]) == ("301-500", 301), got

    # A command's output is asked for without agy's heading, and what is hidden is kept where the cut says.
    ran = (
        f"Duration: 2s\nCommand exited with code 0.\n\nCommand output:\n{body}".replace(
            "\n", "\r\n"
        )
    )
    ran = ran.replace("\r\n", "\n", 4)
    short, got = hook(
        "run_command", {"CommandLine": "make", "toolSummary": "Build it"}, ran, step=7
    )
    copy = artifacts / ".system_generated/steps/7/spotlight.txt"
    assert (
        short == f"line 1 of the output\n[cut: {copy}]" and copy.read_text() == body
    ), short
    assert (got["tool"], got["intent"], got["exitCode"], got["text"]) == (
        "bash",
        "Build it",
        0,
        body,
    ), got
    # A failure is shown whole.
    failed = ran.replace("with code 0", "with code 3")
    assert hook("run_command", {"CommandLine": "make"}, failed) == (None, None)
    # What it saved is left for tern-agy-acp, under the call's id.
    (told,) = (artifacts / ".system_generated/spotlight").glob("7-*.json")
    told = json.loads(told.read_text())
    assert told["saved"] == "~1.5K", told
    assert "kept 1 of 200 lines · 1 by score · 1 folded · " in told["description"], told

    # Output that agy itself cut is shortened from the file it left.
    full = home.path / "output.txt"
    full.write_text(body)
    preview = (
        "The tool's output was truncated due to being too long. You can find the full output in a file at "
        f"file://{full}.\n\nHere is a preview with the middle of the output truncated:\n"
    ) + body[:2000]
    _, got = hook("run_command", {"CommandLine": "build"}, preview)
    assert (got["text"], got["artifact"], got["plain"]) == (body, str(full), preview), (
        got
    )

    # The log of a background command is output as well, but the lines of it that a cut names are given whole.
    log = {"Path": "/x/brain/chat-1/.system_generated/tasks/task-9.log"}
    shown = f"Showing lines 1-200 of 200\n{body}"
    assert hook("read_file", log, shown)[1]["path"] == log["Path"]
    assert hook("read_file", log | {"StartLine": 5}, shown) == (None, None)

    # Short output, instructions and what a cut hid are not even asked about.
    for name, args, result in (
        ("run_command", {"CommandLine": "ls"}, "a\nb"),
        (
            "read_file",
            {"Path": "/x/skills/y/SKILL.md"},
            f"Showing lines 1-200 of 200\n{body}",
        ),
        ("read_file", {"Path": str(copy)}, f"Showing lines 1-200 of 200\n{body}"),
    ):
        assert hook(name, args, result) == (None, None), args
    # The model gets the output as it was when nothing is cut, and when shaping fails.
    assert (
        hook("run_command", {"CommandLine": "make", "toolSummary": "keep"}, body)[0]
        is None
    )
    # The chat says once that it fails, and again if it does so after it had worked.
    fail = {"CommandLine": "make", "toolSummary": "fail"}
    for step, args in (
        (21, fail),
        (22, fail),
        (23, {"CommandLine": "make"}),
        (24, fail),
    ):
        whole = hook("run_command", args, body, step=step)[0] is None
        assert whole == (args is fail), step
    notes = (artifacts / ".system_generated/spotlight").glob("2?-*.json")
    failed = [
        n.name[:2] for n in notes if json.loads(n.read_text())["saved"] == "failed"
    ]
    assert sorted(failed) == ["21", "24"], failed
    client.close()
    assert not list(home.path.glob(".gemini/antigravity-cli/*.sock"))
    for _ in range(100):
        if (home.path / "ended").exists():
            break
        time.sleep(0.05)
    else:
        raise AssertionError("the shaper outlives the chat")


def trims_a_long_chat_across_accounts():
    home = shaping_home()
    home.login(A, B)
    client = Client(home)
    brain = home.path / ".gemini/antigravity-cli/brain" / client.session
    log = brain / ".system_generated/logs/transcript_full.jsonl"

    def trims():
        """What was asked of the shaper since the last time."""
        file = home.path / "trims"
        asked = file.read_text().splitlines() if file.exists() else []
        file.unlink(missing_ok=True)
        return [(got["conversation"], got["query"]) for got in map(json.loads, asked)]

    note = "\n\n> Spotlight trimmed the chat from 400K to 60K tokens.\n\n"
    # One that gets long during work is left to agy.
    said = client.prompt("grow 501000")[1]
    assert said == f"{A} answers turn 1 on default\n" and not trims(), said

    # On another account long output is still shortened.
    home.script(exhausted=[A])
    assert client.prompt("four")[1].endswith(f"{B} answers turn 2 on default\n")
    payload = {
        "toolCall": {"id": "c", "name": "run_command", "args": {"CommandLine": "make"}},
        "stepIdx": 120,
        "result": "\n".join(f"line {n} of the output" for n in range(200)),
        "artifactDirectoryPath": str(brain),
    }
    short = json.loads(client.prompt("hook " + json.dumps(payload))[1])
    assert short["overwriteResult"].startswith("line 0 of the output\n[cut: "), short

    def last_call(tokens, hours):
        """Has the last call of the model been that long ago."""
        then = datetime.datetime.now(datetime.UTC) - datetime.timedelta(hours=hours)
        call = {"type": "PLANNER_RESPONSE", "step_index": 100_000}
        call |= {"input_tokens": tokens, "created_at": then.isoformat()}
        with log.open("a") as file:
            file.write(json.dumps(call) + "\n")

    # A long chat is trimmed before it takes a prompt if the user was away.
    for tokens, hours, due in (
        (210_000, 0.9, False),
        (190_000, 9, False),
        (210_000, 1.1, True),
        (510_000, 0, False),
    ):
        (brain / ".system_generated/spotlight/trimmed.json").unlink(missing_ok=True)
        last_call(tokens, hours)
        said = client.prompt("next")[1]
        assert said.startswith(note if due else f"{B} answers"), (tokens, hours, said)
        assert f"{B} answers turn" in said, said
        assert trims() == [(client.session, "next")] * due, (tokens, hours)

    # `/compact` trims and does no more.
    assert client.prompt("/compact")[1] == note and trims() == [(client.session, "")]
    starts = json.loads((home.path / "fake-agy-starts.json").read_text())
    assert set(starts) == {"300000"}, starts

    # A chat that cannot be trimmed stays as it is when that was asked for. Else it goes on too.
    (home.path / "fail").touch()
    said = client.prompt("/compact")[1]
    assert said == "\n\n> The chat stays as it is: unknown format\n\n", said
    log.unlink()
    last_call(210_000, 2)
    said = client.prompt("next")[1]
    assert "cannot trim chats of agy 1.6.1: unknown format" in said, said
    assert f"{B} answers turn" in said and len(trims()) == 2, said
    assert client.prompt("next")[1].startswith(f"{B} answers") and not trims()
    client.close()
    assert not list(home.path.glob(".gemini/antigravity-cli/spotlight-*"))


def warns_when_agy_stores_chats_differently():
    home = shaping_home()
    home.login(A)
    (home.path / "moved").touch()
    client = Client(home)
    # Said after the first turn, long before a chat is to be trimmed, and once.
    said = client.prompt("one")[1]
    assert said.startswith(f"{A} answers turn 1 on default\n"), said
    assert "cannot trim chats of agy 1.6.1" in said and "moved" in said, said
    assert "~/.local/share/agy-spotlight/shaper.ts" in said, said
    assert client.prompt("two")[1] == f"{A} answers turn 2 on default\n"
    starts = json.loads((home.path / "fake-agy-starts.json").read_text())
    assert starts == ["300000"], starts
    client.close()


def opens_a_usage_dialog_in_tern():
    home = Home()
    home.login(A, B)
    opened = home.path / "opened.json"
    tern = home.path / "bin/tern"
    tern.write_text(f'#!/bin/sh\ncat "$2" >{opened}\n')
    tern.chmod(0o755)
    home.env["TERN_PANE"] = "1"
    client = Client(home)
    response, said = client.prompt("/usage")
    assert response["result"] == {"stopReason": "end_turn"} and not said, said
    report = json.loads(opened.read_text())
    first, second = report["accounts"]
    assert (first["email"], first["current"], second["current"]) == (A, True, False)
    five_hour = first["limits"][0]
    assert (five_hour["label"], five_hour["left"]) == ("Gemini 5 Hour", 50), first
    assert (
        five_hour["resets"] == "resets in 3h1m" and "(in 3h1m)" in five_hour["title"]
    ), first
    tightest, ready, next_reset = report["stats"][:3]
    assert (tightest["value"], ready["value"], ready["unit"], next_reset["value"]) == (
        "42%",
        "2",
        " of 2",
        "in 3h1m",
    ), report
    # The dialog's Refresh asks for the same report again.
    again = json.loads(home.cli("dialog", "--current", A).stdout)
    assert again["current"] == A and again["accounts"][0]["limits"][0]["left"] == 50, (
        again
    )
    client.close()

    # Where Tern does not open it, agy answers.
    tern.write_text("#!/bin/sh\nexit 1\n")
    client = Client(home)
    assert client.prompt("/usage")[1].startswith(f"{A} answers turn 1")
    client.close()


def enforces_ttsr_rules():
    home = shaping_home()
    home.login(A)
    asked = home.path / "asked.json"
    client = Client(home)
    while not list(home.path.glob(".gemini/antigravity-cli/*.sock")):
        time.sleep(0.05)
    artifacts = home.path / "brain/chat-1"

    def run_hook(event, name, args, step, result="", error=""):
        asked.unlink(missing_ok=True)
        payload = {
            "hookEventName": event,
            "toolCall": {"id": f"call_{step}", "name": name, "args": args},
            "stepIdx": step,
            "result": result,
            "error": error,
            "artifactDirectoryPath": str(artifacts),
            "conversationId": "chat-1",
            "rootConversationId": "chat-1",
            "cwd": "/work",
        }
        said = client.prompt("hook " + json.dumps(payload))[1]
        got = json.loads(asked.read_text()) if asked.exists() else None
        return json.loads(said), got

    # Interrupting rule denies write_file before execution.
    out, got = run_hook(
        "PreToolUse",
        "write_file",
        {"Path": "/work/cli.py", "Content": "argparse.ArgumentParser()"},
        1,
    )
    assert (
        out["decision"] == "deny" and "python-scripts-require-typer" in out["reason"]
    ), out
    assert (got["tool"], got["path"]) == ("write", "/work/cli.py"), got

    # edit_file joins multi-edit Replacement entries.
    out, got = run_hook(
        "PreToolUse",
        "edit_file",
        {
            "Path": "/work/cli.py",
            "Edits": [
                {"Target": "a", "Replacement": "import argparse"},
                {"Target": "b", "Replacement": "ArgumentParser()"},
            ],
        },
        2,
    )
    assert out["decision"] == "deny", out
    assert got["tool"] == "edit" and "ArgumentParser()" in got["text"], got

    # run_command maps to bash and passes CommandLine.
    out, got = run_hook("PreToolUse", "run_command", {"CommandLine": "echo hi"}, 3)
    assert out == {} and (got["tool"], got["text"]) == ("bash", "echo hi"), (out, got)

    # Non-interrupting rule allows PreToolUse and appends its reminder after diagnostics in PostToolUse.
    cu = {"Path": "/work/k.cu", "Target": "a", "Replacement": "cudaStreamCreate(&s);"}
    out, _ = run_hook("PreToolUse", "edit_file", cu, 4)
    assert out == {}, out
    out, _ = run_hook("PostToolUse", "edit_file", cu, 4, result="Applied 1 edit.")
    assert out["overwriteResult"] == (
        'Applied 1 edit.\n\nLSP Diagnostics for /work/k.cu\n\n<system-reminder rule="prefer-cccl-runtime">Use CCCL</system-reminder>'
    ), out

    # A failed PostToolUse drops the queued reminder instead of overwriting the result.
    out, _ = run_hook("PreToolUse", "edit_file", cu, 5)
    assert out == {}, out
    out, _ = run_hook("PostToolUse", "edit_file", cu, 5, result="", error="edit failed")
    assert out == {}, out

    # Without a PreToolUse pending marker, PostToolUse does not query TTSR at all.
    out, got = run_hook(
        "PostToolUse", "run_command", {"CommandLine": "echo hi"}, 6, result="hi"
    )
    assert out == {} and got is None, (out, got)

    # A PreToolUse TTSR failure note survives PostToolUse shortening on the same call.
    long_output = "\n".join(f"line {n} of the output" for n in range(1, 201))
    out, _ = run_hook("PreToolUse", "run_command", {"CommandLine": "fail-ttsr"}, 7)
    assert out == {}, out
    out, _ = run_hook(
        "PostToolUse",
        "run_command",
        {"CommandLine": "fail-ttsr"},
        7,
        result=long_output,
    )
    assert "overwriteResult" in out, out
    step7 = [
        json.loads(p.read_text())
        for p in sorted((artifacts / ".system_generated/spotlight").glob("7-*.json"))
    ]
    assert any(n["saved"] == "failed" and "ttsr" in n["title"] for n in step7), step7
    assert any(n["saved"] == "~1.5K" for n in step7), step7

    # failed-diagnose clears once diagnose succeeds, so a later failure warns again.
    for step, path in (
        (8, "/src/fail.rs"),
        (9, "/src/fail.rs"),
        (10, "/src/ok.rs"),
        (11, "/src/fail.rs"),
    ):
        run_hook("PostToolUse", "edit_file", {"Path": path}, step, result="ok")
    diag_warns = sorted(
        int(p.name.split("-")[0])
        for p in (artifacts / ".system_generated/spotlight").glob("*-diagnose-*.json")
    )
    assert diag_warns == [8, 11], diag_warns

    # write_file announces newly created files even with Overwrite=True, and not existing ones.
    existing = home.path / "existing.ts"
    existing.write_text("old")
    fresh = home.path / "fresh.ts"
    for step, path, overwrite, want_created in (
        (12, fresh, True, True),
        (13, existing, True, False),
    ):
        args = {"Path": str(path), "Content": "x", "Overwrite": overwrite}
        run_hook("PreToolUse", "write_file", args, step)
        path.write_text("x")
        out, _ = run_hook(
            "PostToolUse", "write_file", args, step, result="Created file."
        )
        assert ("(created)" in out["overwriteResult"]) == want_created, (step, out)
    client.close()


def counts_what_spotlight_saved():
    """A cut is billed until the next compaction, what came back counts against it, and a fork repeats nothing."""
    home = Home()
    shown, hidden = (
        "\n".join(f"{what} line {i} of what make printed" for i in range(10))
        for what in ("shown", "hidden")
    )
    # What a background command printed comes in a message. That its shown lines come again is no fetch.
    started = "Tool is running as a background task with task id: background/task-2"
    for chat, first, second in (
        ("quiet", shown, "nothing else to see here"),
        ("fetches", shown, hidden),
        ("background", started, shown),
    ):
        folder = (
            home.path / ".gemini/antigravity-cli/brain" / chat / ".system_generated"
        )
        (folder / "logs").mkdir(parents=True)
        (folder / "spotlight").mkdir()
        log = []
        # Each call reads 100K cached tokens until the chat is compacted before the fourth.
        for step, cached, result in (
            (1, 100_000, first),
            (3, 100_000, second),
            (5, 100_000, "done"),
            (7, 10_000, "done"),
            (9, 10_000, "done"),
        ):
            at = f"2026-12-30T10:{step:02}:00Z"
            call = {"name": "run_command", "args": {"CommandLine": "make"}}
            log += [
                {"step_index": step, "type": "PLANNER_RESPONSE", "created_at": at}
                | {"model": "gemini-4-neon-high", "tool_calls": [call]}
                | {
                    "input_tokens": 10_000,
                    "cache_read_tokens": cached,
                    "output_tokens": 0,
                },
                {
                    "step_index": step + 1,
                    "type": "GENERIC",
                    "created_at": at,
                    "content": result,
                },
            ]
            if result == started:
                message = f"Task background/task-2 finished:\n{shown}"
                log.append(
                    {
                        "step_index": step + 1,
                        "type": "SYSTEM_MESSAGE",
                        "created_at": at,
                        "content": message,
                    }
                )
        (folder / "logs/transcript_full.jsonl").write_text(
            "\n".join(map(json.dumps, log))
        )
        cut = {
            "step": 2,
            "plainTokens": 2_000_000,
            "saved": 1_000_000,
            "whole": f"{shown}\n{hidden}",
            "told": chat == "fetches",
        }
        (folder / "spotlight/shaped.jsonl").write_text(json.dumps(cut))

    sessions = home.path / ".omp/agent/sessions/-src"
    sessions.mkdir(parents=True)
    shaped = {"plainTokens": 4_000_000, "savedTokens": 2_000_000}
    entries = [{"type": "custom", "customType": "spotlight:session", "data": {}}]
    for turn in range(3):
        usage = {"input": 0, "cacheRead": 100_000, "cacheWrite": 10_000}
        usage["cost"] = {"cacheRead": 0.05, "cacheWrite": 0.05, "total": 0.1}
        result = {"role": "toolResult", "toolName": "bash", "content": "done"}
        if not turn:
            result["details"] = {"spotlight": shaped}
        entries += [
            {
                "type": "message",
                "message": {"role": "assistant", "content": [], "usage": usage}
                | {"model": "claude-opus-5-6"},
            },
            {"type": "message", "message": result},
        ]
    for i, entry in enumerate(entries):
        entry |= {"id": str(i), "timestamp": f"2026-12-30T10:{i:02}:00Z"}
    for name in ("2026-12-30_first", "2026-12-31_fork"):
        (sessions / f"{name}.jsonl").write_text("\n".join(map(json.dumps, entries)))
    with sqlite3.connect(home.path / ".omp/agent/agent.db") as db:
        db.execute(
            "create table usage_history (provider, label, used_fraction, recorded_at)"
        )

    ran = subprocess.run(
        [sys.executable, os.environ["STATS"]],
        env=home.env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert ran.returncode == 0, ran.stderr
    rows = {
        tuple(line.split()[:2]): line.split()
        for line in ran.stdout.splitlines()
        if line
    }
    # $3 when it enters and $0.15 for the call after that, in each chat. Fetching costs the call that does it.
    assert rows["agy", "run_command"][2:] == ["3", "50%", "$9.45", "33%"], ran.stdout
    agy = next(
        row for key, row in rows.items() if key[0] == "agy" and key[1].startswith("$")
    )
    assert agy[2:4] == ["$9.45", "$9.40"], ran.stdout
    # The one that is told to leave what was hidden fetches it, the other two do not.
    assert (
        "agy reads, told to leave it        1        1           100%" in ran.stdout
    ), ran.stdout
    assert (
        "agy reads, no note                 2        2             0%" in ran.stdout
    ), ran.stdout
    # $5 when written to the cache and $0.50 for the call after that, for 1.57 tokens to each that omp counts.
    assert rows["omp", "bash"][2:5] == ["1", "50%", "$17.27"], ran.stdout
    omp = next(
        row for key, row in rows.items() if key[0] == "omp" and key[1].startswith("$")
    )
    assert omp[1] == "$0.30", ran.stdout


for check in (
    rotates_when_an_account_runs_out,
    has_subagents_go_on_after_a_switch,
    goes_on_once_quota_is_back,
    skips_an_account_that_cannot_resume,
    goes_on_after_a_dot,
    returns_to_an_account_whose_cooldown_ended_during_the_turn,
    leaves_agy_alone_without_accounts,
    stays_on_an_account_until_it_runs_out,
    uses_the_account_with_the_most_quota_left,
    removes_accounts,
    switches_once_the_other_turns_end,
    keeps_quota_groups_apart,
    lists_remaining_quota,
    learns_the_level_of_an_orchestrators_worker,
    tells_tern_about_the_account_and_quota,
    refreshes_quota_and_leaves_an_empty_account,
    opens_a_usage_dialog_in_tern,
    shortens_long_tool_output,
    counts_what_spotlight_saved,
    enforces_ttsr_rules,
    trims_a_long_chat_across_accounts,
    warns_when_agy_stores_chats_differently,
    opens_new_sessions_on_the_chosen_model,
    signs_in_to_an_mcp_server_again,
):
    check()
    print(f"ok: {check.__name__}")
