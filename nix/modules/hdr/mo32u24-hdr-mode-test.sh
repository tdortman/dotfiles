#!/usr/bin/env nix-shell
#!nix-shell -i bash -p bash python3
# shellcheck shell=bash
# Integration tests for mo32u24-hdr-mode.py over a real Unix SEQPACKET DDC/CI
# fake speaking Gigabyte's 0xE0 protocol and simulating OSD navigation + hotplug.
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

python3 - "$HERE/mo32u24-hdr-mode.py" <<'PY'
import os
import socket
import subprocess
import sys
import tempfile
import threading

SCRIPT = sys.argv[1]


def checksum(data):
    c = 0x6E
    for b in data:
        c ^= b
    return c


def make_e0_reply(sub, mx, val):
    body = [0x6E, 0x88, 0x02, 0x00, 0xE0, sub, (mx >> 8) & 0xFF, mx & 0xFF, (val >> 8) & 0xFF, val & 0xFF]
    chk = 0x50
    for b in body:
        chk ^= b
    return bytes(body + [chk])


def make_model_reply(model: bytes):
    # Matches live MO32U24 reply: 6e <80|len> 02 00 e0 5e ff <ascii...> <chk>
    body = [0x6E, 0x80 | (5 + len(model)), 0x02, 0x00, 0xE0, 0x5E, 0xFF, *model]
    chk = 0x50
    for b in body:
        chk ^= b
    return bytes(body + [chk])


class FakeMO32U24:
    """Simulates MO32U24 OSD navigation: [4=Peak1000, 0=TB500, 1, 2, 3]."""
    ORDER = [4, 0, 1, 2, 3]

    def __init__(self, *, model=b"MO32U24", model_drops=0, hdr_polls_until_active=0, preset=0, peak=0, osd_preopen=False, hotplug_drops=2):
        self.model = model
        self.model_drops = model_drops
        self.hdr_polls_left = hdr_polls_until_active
        self.preset = preset
        self.peak = peak
        self.osd_state = "preopen" if osd_preopen else "closed"
        self.hotplug_drops = hotplug_drops
        self.drops_left = 0
        self.keys = []
        self.writes = 0

    def _apply_preset(self, new_preset):
        old_peak = self.peak
        self.preset = new_preset
        self.peak = 1 if new_preset == 4 else 0
        if self.peak != old_peak:
            self.drops_left = self.hotplug_drops
            self.osd_state = "closed"  # EDID hotplug closes the OSD itself

    def handle_packet(self, pkt: bytes):
        assert len(pkt) >= 6, f"short packet: {pkt.hex()}"
        assert checksum(list(pkt[:-1])) == pkt[-1], f"bad checksum: {pkt.hex()}"
        op = pkt[2]
        if op == 0x01 and pkt[3] == 0xE0:
            sub = pkt[4]
            if self.drops_left > 0 and sub in (0xC4, 0x72):
                self.drops_left -= 1
                return b"\x00" * 12  # Simulate DDC bus drop during EDID hotplug
            if sub == 0x5E:
                if self.model_drops > 0:
                    self.model_drops -= 1
                    return b"\x00" * 12
                return make_model_reply(self.model)
            if sub == 0x53:
                if self.hdr_polls_left > 0:
                    self.hdr_polls_left -= 1
                    return make_e0_reply(0x53, 4, 0)
                return make_e0_reply(0x53, 4, 1)
            if sub == 0xC4:
                return make_e0_reply(0xC4, 3, self.preset)
            if sub == 0x72:
                return make_e0_reply(0x72, 1, self.peak)
            return b"\x00" * 12
        if op == 0x03 and pkt[3] == 0xE0:
            self.writes += 1
            sub = pkt[4]
            self.keys.append(sub)
            if sub == 0x62:  # Left / dismiss
                self.osd_state = "closed"
            elif self.osd_state == "preopen":
                pass  # Stray open menu ignores Center/Up/Down/Right until dismissed
            elif self.osd_state == "closed" and sub == 0x5F:
                self.osd_state = "hub"
            elif self.osd_state == "hub" and sub == 0x60:
                self.osd_state = "settings_gaming"
            elif self.osd_state == "settings_gaming" and sub == 0x61:
                self.osd_state = "settings_picture"
            elif self.osd_state == "settings_picture" and sub == 0x63:
                self.osd_state = "picture_hdr"
            elif self.osd_state == "picture_hdr" and sub in (0x60, 0x61):
                idx = self.ORDER.index(self.preset)
                if sub == 0x60 and idx > 0:
                    self._apply_preset(self.ORDER[idx - 1])
                elif sub == 0x61 and idx < len(self.ORDER) - 1:
                    self._apply_preset(self.ORDER[idx + 1])
            return None
        raise AssertionError(f"unexpected packet: {pkt.hex()}")


def run_case(name, fake: FakeMO32U24, mode: str, want_rc: int, want_state=None, want_out=None, want_zero_writes=False):
    with tempfile.TemporaryDirectory() as td:
        sock_path = os.path.join(td, "ddc.sock")
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        srv.bind(sock_path)
        srv.listen(1)

        def serve():
            conn, _ = srv.accept()
            with conn:
                while True:
                    pkt = conn.recv(64)
                    if not pkt:
                        break
                    reply = fake.handle_packet(pkt)
                    if reply is not None:
                        conn.sendall(reply)

        t = threading.Thread(target=serve, daemon=True)
        t.start()
        env = os.environ.copy()
        env["MO32U24_TEST_SOCKET"] = sock_path
        env["MO32U24_DELAY_SCALE"] = "0"
        env["XDG_RUNTIME_DIR"] = td
        proc = subprocess.run(
            [sys.executable, SCRIPT, "0000:07:00.0", "DP-1", mode],
            env=env,
            capture_output=True,
            text=True,
        )
        t.join(timeout=2)
        srv.close()

    assert proc.returncode == want_rc, f"{name}: rc={proc.returncode} want={want_rc} stderr={proc.stderr!r}"
    if want_state is not None:
        assert (fake.preset, fake.peak) == want_state, f"{name}: state={(fake.preset, fake.peak)} want={want_state} keys={[hex(k) for k in fake.keys]}"
    if want_out is not None:
        assert want_out in (proc.stdout + proc.stderr), f"{name}: out={proc.stdout!r} err={proc.stderr!r} missing {want_out!r}"
    if want_zero_writes:
        assert fake.writes == 0, f"{name}: expected 0 writes, got {fake.writes} ({[hex(k) for k in fake.keys]})"
    print(f"ok: {name}")


# 1. Non-MO32U24 monitor refused before any write
run_case("reject wrong model", FakeMO32U24(model=b"LC27G7xT"), "1000", 1, want_out="expected model", want_zero_writes=True)

# 2. Idempotent no-op when already in target mode (zero OSD writes)
run_case("noop already 500", FakeMO32U24(preset=0, peak=0), "500", 0, want_state=(0, 0), want_zero_writes=True)
run_case("noop already 1000", FakeMO32U24(preset=4, peak=1), "1000", 0, want_state=(4, 1), want_zero_writes=True)

# 3. Normal transitions including HDR activation delay + hotplug DDC drops
run_case("500 -> 1000 after SDR->HDR wait", FakeMO32U24(preset=0, peak=0, hdr_polls_until_active=2, hotplug_drops=2), "1000", 0, want_state=(4, 1))
run_case("1000 -> 500 with hotplug drops", FakeMO32U24(preset=4, peak=1, hotplug_drops=2), "500", 0, want_state=(0, 0))

# 4. Recovery from another HDR preset (preset 2 = HDR Movie/Game)
run_case("preset 2 -> 1000", FakeMO32U24(preset=2, peak=0), "1000", 0, want_state=(4, 1))
run_case("preset 2 -> 500", FakeMO32U24(preset=2, peak=0), "500", 0, want_state=(0, 0))

# 5. Recovery when an OSD menu was already open (dismiss with Left x3 and retry)
run_case("pre-open OSD retry -> 1000", FakeMO32U24(preset=0, peak=0, osd_preopen=True), "1000", 0, want_state=(4, 1))

# 6. Timeout if monitor stays in SDR when a switch is actually needed (already-in-mode is an immediate no-op)
run_case("timeout when monitor stays SDR", FakeMO32U24(preset=0, peak=0, hdr_polls_until_active=10000), "1000", 1, want_out="did not enter HDR", want_zero_writes=True)
run_case("noop already 500 even before HDR signal settles", FakeMO32U24(preset=0, peak=0, hdr_polls_until_active=10000), "500", 0, want_state=(0, 0), want_zero_writes=True)

# 7. Transient I2C failure during get_model right after hotplug
run_case("model read recovers after hotplug drops", FakeMO32U24(model_drops=3, preset=4, peak=1), "1000", 0, want_state=(4, 1), want_zero_writes=True)

# 8. Status reporting
run_case("status 500", FakeMO32U24(preset=0, peak=0), "status", 0, want_out="500", want_zero_writes=True)
run_case("status 1000", FakeMO32U24(preset=4, peak=1), "status", 0, want_out="1000", want_zero_writes=True)
run_case("status sdr", FakeMO32U24(hdr_polls_until_active=10), "status", 0, want_out="sdr", want_zero_writes=True)
PY
