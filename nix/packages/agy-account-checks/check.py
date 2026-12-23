"""Checks agy-account against a stand-in for `agy`, as an ACP client and from the command line.

Usage: check.py AGY_ACCOUNT...

AGY_ACCOUNT is the command that runs agy-account, and `$HOOK` the script agy-spotlight. Each check gets a home of its own.
"""

import base64
import hashlib
import http.server
import json
import os
import queue
import re
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path

agy_account = sys.argv[1:]
fake = Path(__file__).with_name("fake-agy.py")
A, B = "a@example.com", "b@example.com"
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
        state = json.loads(path.read_text())
        del state["exhausted"][account]
        path.write_text(json.dumps(state))


def prompt(session, text):
    return {"sessionId": session, "prompt": [{"type": "text", "text": text}]}


class Client:
    """An ACP client of `agy-account run agy acp`."""

    def __init__(self, home, capabilities=None):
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
        self.extensions = queue.Queue()
        self.serial = 0
        threading.Thread(target=self.read, daemon=True).start()
        params = {"protocolVersion": 1, "clientCapabilities": capabilities or {}}
        self.initialized = self.call("initialize", params)[0]["result"]
        self.opened = self.call(
            "session/new", {"cwd": str(home.path), "mcpServers": []}
        )[0]["result"]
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
                text += message["params"]["update"]["content"]["text"]
            else:
                assert message["id"] == self.serial, message
                responses.append(message)
        assert len(responses) == 1, (
            f"{method} got {len(responses)} responses: {responses}"
        )
        return responses[0], text

    def prompt(self, text):
        return self.call("session/prompt", prompt(self.session, text))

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
    assert WARNING in said and f"{A} is out of quota, continuing on {B}." in said, said
    # The session and the model the client chose moved to the other account with the prompt.
    assert said.endswith(f"{B} answers turn 2 on m2\n"), said
    # The store keeps the token as the first account's agy last refreshed it.
    assert home.stored(A)["token"]["access_token"] == "refreshed", home.stored(A)

    # The account that ran out is not asked again while its quota is out.
    assert client.prompt("three")[1] == f"{B} answers turn 3 on m2\n"

    listed = home.listed()
    assert listed[0].startswith(f"  {A}  out of quota") and listed[1] == f"▶ {B}", (
        listed
    )
    # It is left alone until the reset time agy named, here in 3h 2m.
    state = json.loads((home.path / ".local/share/agy-accounts/state.json").read_text())
    assert abs(state["exhausted"][A] - time.time() - (3 * 3600 + 2 * 60)) < 60, state

    # With every account out of quota each is asked once and the client gets the quota error.
    home.script(exhausted=[A, B])
    response, said = client.prompt("four")
    assert response["result"] == {"stopReason": "end_turn"}, response
    assert said.count(WARNING) == 2 and "answers" not in said, said
    assert "No account is left. " in said and "is tried again first" in said, said
    client.close()

    assert home.cli("reset", "nobody@example.com").returncode == 1
    home.script(exhausted=[B])
    assert home.cli("reset", A).returncode == 0
    listed = home.listed()
    assert listed[0] == f"▶ {A}" and "out of quota" in listed[1], listed
    home.script()
    assert home.cli("reset").returncode == 0
    assert home.listed() == [f"▶ {A}", f"  {B}"], home.listed()


def skips_an_account_that_cannot_resume():
    home = Home()
    home.login(A, B)
    client = Client(home)
    assert client.prompt("one")[1] == f"{A} answers turn 1 on default\n"

    home.script(exhausted=[A], signed_out=[B])
    response, said = client.prompt("two")
    assert response["result"] == {"stopReason": "end_turn"}, response
    assert WARNING in said and "answers" not in said, said

    # Its sign-in is back: the session is resumed in it, though its process already runs.
    home.script(exhausted=[A])
    home.lapse(B)
    assert client.prompt("three")[1] == f"{B} answers turn 2 on default\n"

    # The first account's quota is back: the session returns to it.
    home.script()
    home.lapse(A)
    assert client.prompt("four")[1] == f"{A} answers turn 3 on default\n"
    client.close()


def returns_to_an_account_whose_cooldown_ended_during_the_turn():
    home = Home()
    home.login(A, B)
    client = Client(home)
    home.script(exhausted=[A], outlasts=B)
    response, said = client.prompt("one")
    assert response["result"] == {"stopReason": "end_turn"}, response
    assert f"{B} is out of quota, continuing on {A}." in said, said
    assert said.endswith(f"{A} answers turn 1 on default\n"), said
    client.close()


def leaves_agy_alone_without_accounts():
    home = Home()
    client = Client(home)
    assert client.prompt("one")[1] == "keyring answers turn 1 on default\n"
    client.close()


def orders_and_removes_accounts():
    home = Home()
    home.login(A, B)
    assert home.cli("order", B).returncode == 1
    assert home.cli("order", B, A).returncode == 0
    assert home.listed() == [f"▶ {B}", f"  {A}"], home.listed()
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
    assert f"Continuing on {B} once the other running turns end." in note, note
    return client, other, held, waiting


def switches_once_the_other_turns_end():
    client, _, held, waiting = waiting_client()
    client.notify("session/cancel", {"sessionId": client.session})
    ended = client.receive()
    assert ended["id"] == held and ended["result"]["stopReason"] == "cancelled", ended
    assert f"continuing on {B}." in client.said()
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
    assert listed[0].startswith(f"▶ {A}  out of quota: Claude/GPT until"), listed
    # The first account still serves Gemini models.
    client.call("session/set_model", {**model, "modelId": "gemini-x"})
    assert client.prompt("two")[1] == f"{A} answers turn 2 on gemini-x\n"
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
    client.close()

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
    # An empty quota is a cooldown until its reset, so the next prompt goes elsewhere.
    assert lines[0].startswith(f"  {A}  out of quota: Gemini until "), lines
    # One line per limit, each with a bar of what is left, the group named once.
    weekly, five_hour = lines[1].split(), lines[2].split()
    assert weekly[:2] == ["Gemini", "weekly"] and weekly[3] == "42%", lines
    assert five_hour[0] == "5h" and five_hour[2:4] == ["0%", "resets"], lines
    assert lines[3].split()[:2] == ["Claude/GPT", "weekly"], lines
    assert lines[4].split()[0] == "5h" and lines[4].endswith("100%"), lines
    # The bars start in one column.
    assert lines[1].index("█") == lines[3].index("█"), lines
    assert lines[5] == f"▶ {B}", lines
    assert lines[6] == "    quota unknown: Error: Please sign in to view account usage."
    # Each account is asked in a home of its own: the login in use stays.
    assert active.read_bytes() == before

    # Quota that agy reports as left ends the cooldown.
    home.script(signed_out=[B])
    assert home.listed() == [f"▶ {A}", f"  {B}"], home.listed()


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
    assert (
        notice["sessionUpdate"] == "notice" and f"continuing on {B}" in notice["title"]
    )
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


def shortens_long_tool_output():
    home = Home()
    home.login(A)
    # Stands in for `omp spot`, a paid service: it ranks the lines that say `needle` first.
    script = (
        f"#!{sys.executable}\nimport json, sys\n"
        "print(json.dumps({'scores': [float('needle' in l) for l in sys.stdin.read().split(chr(10))]}))\n"
    )
    for name in ("omp", "unsafe-omp"):
        (home.path / "bin" / name).write_text(script)
        (home.path / "bin" / name).chmod(0o755)
    client = Client(home)
    artifacts = home.path / "brain"

    def hook(name, args, result, step=1):
        payload = {
            "toolCall": {"id": f"call_{step}", "name": name, "args": args},
            "stepIdx": step,
            "result": result,
            "error": "",
            "lastUserInput": "find it",
            "artifactDirectoryPath": str(artifacts),
        }
        answer = json.loads(client.prompt("hook " + json.dumps(payload))[1])
        return answer.get("overwriteResult")

    body = [f"line {n} of the file with some text" for n in range(1, 1001)]
    body[499] = "the needle"
    whole = "Showing lines 1-1000 of 1000\n" + "\n".join(body)
    file = {"Path": "/src/a.rs"}
    short = hook("read_file", file, whole)
    assert short.startswith("Showing lines 1-1000 of 1000\nline 1 of"), short[:200]
    assert "line 495 of" in short and "\nthe needle\n" in short, short
    assert " hidden]" in short and 13000 < len(short) < 16000, len(short)
    # Asked for again, the file comes whole; after that it is cut as before.
    assert hook("read_file", file, whole) is None
    assert hook("read_file", file, whole) == short
    # Hidden lines go by their numbers in the file.
    lines, at = short.splitlines()[1:-1], 1
    for line in lines:
        if hidden := re.fullmatch(r"… \[lines (\d+)-(\d+) hidden\]", line):
            assert int(hidden[1]) == at, (at, line)
            at = int(hidden[2]) + 1
        else:
            assert line == body[at - 1], (at, line)
            at += 1
    assert at == 1001, at
    # A long range is cut too, further than a file. A narrow one that asks for what it hid is not, nor is the same
    # range again.
    part = {**file, "StartLine": 301, "EndLine": 700}
    ranged = "Showing lines 301-700 of 1000\n" + "\n".join(body[300:700])
    short = hook("read_file", {**part, "Path": "/src/b.rs"}, ranged, step=3)
    assert "\nthe needle\n" in short and 6000 < len(short) < 8500, len(short)
    hidden = re.search(r"… \[lines (\d+)-(\d+) hidden\]", short)
    assert hidden and int(hidden[1]) > 301, short
    first = int(hidden[1])
    narrow = "\n".join(
        line + " and more of it" * 3 for line in body[first - 1 : first + 119]
    )
    narrow = f"Showing lines {first}-{first + 119} of 1000\n{narrow}"
    asked = {"Path": "/src/b.rs", "StartLine": first, "EndLine": first + 119}
    assert len(narrow) > 8500 and hook("read_file", asked, narrow, step=4) is None
    assert hook("read_file", {**asked, "Path": "/src/c.rs"}, narrow, step=5)
    assert hook("read_file", {**part, "Path": "/src/b.rs"}, ranged, step=6) is None
    # Instructions are never cut.
    assert hook("read_file", {"Path": "/x/AGENTS.md"}, whole) is None

    # Output is kept in full where the note points, or was put there by agy.
    short = hook("run_command", {"CommandLine": "build"}, "\r\n".join(body), step=7)
    copy = artifacts / ".system_generated/steps/7/spotlight.txt"
    assert "the needle" in short and str(copy) in short and len(short) < 4000, short
    assert copy.read_text().splitlines()[499] == "the needle"
    # What it saved is left for tern-agy-acp, under the call's id.
    (told,) = (artifacts / ".system_generated/spotlight").glob("7-*.json")
    told = json.loads(told.read_text())
    assert told["title"].endswith(f"spotlight: saved {told['saved']} toks"), told
    kept = re.search(r"kept (\d+) of 1000 lines · \d+ by score", told["description"])
    assert kept and f"the {kept[1]} most relevant of 1000" in short, (
        told,
        short[-300:],
    )
    # A line that the call names shows even where the ranking has it last, and a search is cut further.
    asked = {"CommandLine": "cd /src && rg text", "toolSummary": "Find lantern"}
    short = hook("run_command", asked, "\n".join([*body[:700], "a lantern", *body]))
    assert "\na lantern\n" in short and len(short) < 2700, short
    # Another agent's report stays whole where other output is cut.
    report = "\n".join(body[:200])
    assert hook("run_command", {"CommandLine": "omp -p hi"}, report) is None
    assert hook("run_command", {"CommandLine": "make"}, report)
    full = home.path / "output.txt"
    full.write_text("\n".join(body))
    preview = (
        "The tool's output was truncated due to being too long. You can find the full output in a file at "
        f"file://{full}.\n\nHere is a preview with the middle of the output truncated:\n"
    ) + "\n".join(body[:250])
    short = hook("run_command", {"CommandLine": "build"}, preview)
    assert "the needle" in short and str(full) in short, short
    assert hook("run_command", {"CommandLine": "ls"}, "a\nb") is None

    # Without a ranking the model gets the output as it was.
    for name in ("omp", "unsafe-omp"):
        (home.path / "bin" / name).write_text("#!/bin/sh\nexit 1\n")
    long = json.dumps(
        {
            "toolCall": {
                "id": "call_9",
                "name": "run_command",
                "args": {"CommandLine": "build"},
            },
            "stepIdx": 9,
            "result": "\n".join(body),
            "artifactDirectoryPath": str(artifacts),
        }
    )
    assert client.prompt("hook " + long)[1] == ""
    client.close()
    assert not list(home.path.glob(".gemini/antigravity-cli/*.sock"))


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
        five_hour["resets"].startswith("resets ") and "(in 3h1m)" in five_hour["title"]
    ), first
    tightest, ready = report["stats"][:2]
    assert (tightest["value"], ready["value"], ready["unit"]) == (
        "42%",
        "2",
        " of 2",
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


for check in (
    rotates_when_an_account_runs_out,
    skips_an_account_that_cannot_resume,
    returns_to_an_account_whose_cooldown_ended_during_the_turn,
    leaves_agy_alone_without_accounts,
    orders_and_removes_accounts,
    switches_once_the_other_turns_end,
    keeps_quota_groups_apart,
    lists_remaining_quota,
    tells_tern_about_the_account_and_quota,
    refreshes_quota_and_leaves_an_empty_account,
    opens_a_usage_dialog_in_tern,
    shortens_long_tool_output,
    opens_new_sessions_on_the_chosen_model,
    signs_in_to_an_mcp_server_again,
):
    check()
    print(f"ok: {check.__name__}")
