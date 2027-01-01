#!/usr/bin/env bash
# Checks in a headless Tern that tern-agy-acp draws omp-computer MCP calls as clean Computer
# cards: summary/code target on one line, syntax-highlighted JS input, formatted output
# without Spotlight's banner, inline screenshot images, and failure reasons on errors.
#
# Usage: agy-computer.sh TERN PLUGINS SHIM
set -euo pipefail
source "$(dirname "$0")/../lib.sh"

shot_png="$work/omp-computer-test.png"
python3 - "$shot_png" <<'PY'
import struct, sys, zlib
w, h = 64, 48
rows = [b"\x00" + bytes([60, 120, 200, 255]) * w for _ in range(h)]
def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY

cat >"$work/fake-agy-computer.py" <<PY
import json, sys

SHOT = ${shot_png@Q}
SESSION = "00000000-0000-4000-8000-000000000099"

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def upd(u):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": SESSION, "update": u}})

for line in sys.stdin:
    msg = json.loads(line)
    mid, method = msg.get("id"), msg.get("method")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentCapabilities": {}, "agentInfo": {"name": "fake-agy", "version": "1.6.7"}}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": SESSION}})
    elif method == "session/prompt":
        upd({"sessionUpdate": "tool_call", "toolCallId": "c1", "name": "call_mcp_tool", "title": "MCP Tool capabilities", "kind": "execute", "status": "in_progress",
             "rawInput": {"ServerName": "omp-computer", "ToolName": "capabilities", "Arguments": {}}})
        upd({"sessionUpdate": "tool_call_update", "toolCallId": "c1", "name": "call_mcp_tool", "status": "completed",
             "content": [{"type": "content", "content": {"type": "text", "text": '{"backend":"wayland","capture":true}'}}]})

        code2 = 'const lw = await computer.window({ app: "LibreWolf" });\nreturn await lw.ax({ maxDepth: 6 });'
        upd({"sessionUpdate": "tool_call", "toolCallId": "c2", "name": "call_mcp_tool", "title": "MCP Tool run", "kind": "execute", "status": "in_progress",
             "rawInput": {"ServerName": "omp-computer", "ToolName": "run", "Arguments": {"summary": "Inspect LibreWolf tab", "code": code2, "read_only": True}}})
        ax_out = '[display only: compacted/trimmed; verbatim: /tmp/spot.txt]\n- window "LibreWolf" [ref=e1]'
        upd({"sessionUpdate": "tool_call_update", "toolCallId": "c2", "name": "call_mcp_tool", "status": "completed",
             "content": [{"type": "content", "content": {"type": "text", "text": ax_out}}]})

        code3 = 'const lw = await computer.window({ app: "LibreWolf" });\nawait lw.screenshot();'
        upd({"sessionUpdate": "tool_call", "toolCallId": "c3", "name": "call_mcp_tool", "title": "MCP Tool run", "kind": "execute", "status": "in_progress",
             "rawInput": {"ServerName": "omp-computer", "ToolName": "run", "Arguments": {"code": code3, "read_only": True}}})
        shot_txt = f"screenshot window 64×48; coordinateWidth=64 coordinateHeight=48 → {SHOT}"
        upd({"sessionUpdate": "tool_call_update", "toolCallId": "c3", "name": "call_mcp_tool", "status": "completed",
             "content": [{"type": "content", "content": {"type": "text", "text": shot_txt}}]})

        upd({"sessionUpdate": "tool_call", "toolCallId": "c4", "name": "call_mcp_tool", "title": "MCP Tool run", "kind": "execute", "status": "in_progress",
             "rawInput": {"ServerName": "omp-computer", "ToolName": "run", "Arguments": {"summary": "Click submit", "code": "await btn.click();"}}})
        upd({"sessionUpdate": "tool_call_update", "toolCallId": "c4", "name": "call_mcp_tool", "status": "failed",
             "content": [{"type": "content", "content": {"type": "text", "text": "ToolError: StaleRef"}}]})

        upd({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Computer check done."}})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
PY

jq --null-input --arg shim "$3" --arg python "$(command -v python3)" \
  --arg agent "$work/fake-agy-computer.py" --arg home "$work/home" \
  '{agents: {custom: [{id: "agy-comp", name: "Agy", command: $python, args: ["-u", $shim, $python, $agent], env: {HOME: $home}}]}}' \
  >"$TERN_CONFIG_DIR/settings.json"

export HOME=$work/home
mkdir -p "$HOME"

said() {
  ctl tree | jq --exit-status --arg text "$1" 'any(.. | objects; .text? == $text)' >/dev/null
}

start
load_plugins
ctl ready >/dev/null
ctl size 1100 1000 >/dev/null
ctl run "\"$tern acp agy-comp --prompt go\"" >/dev/null

wait_for "the turn did not end" "main" said "Computer check done."

# Unfold work so every Computer row shows directly.
ctl prefs search '"Fold work"' >/dev/null
ctl click $(ctl dump '.pf-row' | jq -r '.elements[] | select(.visible) | .rect | "\(.[0]+.[2]-20) \(.[1]+.[3]/2)"' | head -n 1) >/dev/null
ctl prefs close >/dev/null
four_calls() { [[ $(shown '.sf-tool') == 4 ]]; }
wait_for "the four Computer calls are not shown" ".sf-tool" four_calls

heads=$(ctl tree '.sf-tool > .sf-tool-head' | jq -r '[.nodes[].text] | join("\n")')
grep -q "ComputerInspect LibreWolf tab" <<<"$heads" || fail "missing summary target in heads: $heads"
grep -q 'Computerwindow({ app: "LibreWolf" }) · lw.screenshot()' <<<"$heads" || fail "missing fallback code target in heads: $heads"
if grep -q "omp-computer" <<<"$heads"; then
  fail "raw MCP server name leaked into heads: $heads"
fi

# Expand c2 (code + AX output) and c3 (code + inline screenshot image).
for idx in 1 2; do
  read -r x y < <(ctl dump '.sf-tool > .sf-tool-head' | jq -r --argjson i "$idx" '.elements[$i].rect | "\(.[0]+40) \(.[1]+.[3]/2)"')
  ctl click "$x" "$y" >/dev/null
  ctl wait 300 >/dev/null
done

visible_code=$(ctl dump '.sf-code' | jq '[.elements[] | select(.visible)] | length')
[[ $visible_code -eq 3 ]] || fail "expected 3 visible code blocks (c2 js, c2 output, c3 js), got $visible_code"

visible_imgs=$(ctl dump '.sf-img, img' | jq '[.elements[] | select(.visible)] | length')
[[ $visible_imgs -eq 1 ]] || fail "expected 1 visible inline screenshot image, got $visible_imgs"

if ctl tree '.sf-tool' | jq -r '[.nodes[].text] | join("\n")' | grep -q "display only:"; then
  fail "Spotlight banner was not stripped from computer output"
fi
