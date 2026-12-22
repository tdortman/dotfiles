"""Checks agy-account against a stand-in for `agy`, as an ACP client and from the command line.

Usage: check.py AGY_ACCOUNT...

AGY_ACCOUNT is the command that runs agy-account. Each check gets a home of its own.
"""

import base64
import hashlib
import http.server
import json
import os
import queue
import subprocess
import sys
import tempfile
import threading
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
        (bin / "agy").write_text(f'#!/bin/sh\nexec {sys.executable} {fake} "$@"\n')
        (bin / "agy").chmod(0o755)
        self.env = {
            **os.environ,
            "HOME": str(self.path),
            "PATH": f"{bin}:{os.environ['PATH']}",
        }
        self.env.pop("XDG_DATA_HOME", None)
        self.env.pop("SSH_TTY", None)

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
        return self.cli("list").stdout.splitlines()

    def stored(self, account):
        return json.loads(
            (self.path / ".local/share/agy-accounts" / f"{account}.json").read_text()
        )


class Client:
    """An ACP client of `agy-account run agy acp`."""

    def __init__(self, home):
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
        self.serial = 0
        threading.Thread(target=self.read, daemon=True).start()
        self.call("initialize", {"protocolVersion": 1})
        self.opened = self.call(
            "session/new", {"cwd": str(home.path), "mcpServers": []}
        )[0]["result"]
        self.session = self.opened["sessionId"]

    def read(self):
        for line in self.stdout:
            self.messages.put(json.loads(line))

    def call(self, method, params):
        """The response to a request and the text the agent said before it, once nothing more arrives."""
        self.serial += 1
        request = {
            "jsonrpc": "2.0",
            "id": self.serial,
            "method": method,
            "params": params,
        }
        self.stdin.write(json.dumps(request) + "\n")
        self.stdin.flush()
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
        response, said = self.call(
            "session/prompt",
            {"sessionId": self.session, "prompt": [{"type": "text", "text": text}]},
        )
        return response, said

    def close(self):
        self.stdin.close()
        assert self.process.wait(30) == 0


def rotates_when_an_account_runs_out():
    home = Home()
    home.login(A, B)
    assert home.listed() == [f"* {A}", f"  {B}"], home.listed()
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
    assert listed[0].startswith(f"  {A}  out of quota") and listed[1] == f"* {B}", (
        listed
    )

    # With every account out of quota each is asked once and the client gets the quota error.
    home.script(exhausted=[A, B])
    response, said = client.prompt("four")
    assert response["result"] == {"stopReason": "end_turn"}, response
    assert said.count(WARNING) == 2 and "answers" not in said, said
    client.close()


def skips_an_account_that_cannot_resume():
    home = Home()
    home.login(A, B)
    client = Client(home)
    assert client.prompt("one")[1] == f"{A} answers turn 1 on default\n"

    home.script(exhausted=[A], signed_out=[B])
    response, said = client.prompt("two")
    assert response["result"] == {"stopReason": "end_turn"}, response
    assert WARNING in said and "answers" not in said, said

    # The first account's quota is back: the session returns to it from the one that is signed out.
    home.script(signed_out=[B])
    assert client.prompt("three")[1] == f"{A} answers turn 2 on default\n"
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
    assert home.listed() == [f"* {B}", f"  {A}"], home.listed()
    assert home.cli("remove", B).returncode == 0
    assert home.listed() == [f"* {A}"], home.listed()
    client = Client(home)
    assert client.prompt("one")[1] == f"{A} answers turn 1 on default\n"
    client.close()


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


for check in (
    rotates_when_an_account_runs_out,
    skips_an_account_that_cannot_resume,
    leaves_agy_alone_without_accounts,
    orders_and_removes_accounts,
    opens_new_sessions_on_the_chosen_model,
    signs_in_to_an_mcp_server_again,
):
    check()
    print(f"ok: {check.__name__}")
