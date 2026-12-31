"""Switch HDR mode (500 / 1000) on a Gigabyte MO32U24 over DDC/CI.

Usage: mo32u24-hdr-mode.py <ddc-gpu> <ddc-output> <500|1000|status> [active-output]

MO32U24 firmware F01 rejects direct writes to 0xe0c4=4 (stale max=3 guard) and
does not trigger the Peak 1000 <-> TB500 EDID switch on direct 0xe0c4=0 writes,
so switching uses the monitor's 0xe05f..0xe063 virtual OSD joystick while
reading 0xe053 (HDR active), 0xe0c4 (HDR preset), and 0xe072 (Peak 1000 flag)
to make the switch idempotent and verified.
"""

import contextlib
import fcntl
import glob
import os
import socket
import sys
import time
from collections.abc import Generator
from typing import NoReturn, Self

I2C_SLAVE = 0x0703
DDC_ADDR = 0x37
DDC_WRITE_ADDR = 0x6E
DDC_HOST_ADDR = 0x51

REG_MODEL = 0x5E
REG_HDR_ACTIVE = 0x53
REG_PEAK_FLAG = 0x72
REG_HDR_MODE = 0xC4

KEY_CENTER = 0x5F
KEY_UP = 0x60
KEY_DOWN = 0x61
KEY_LEFT = 0x62
KEY_RIGHT = 0x63

EXPECTED_MODEL = b"MO32U24"
TARGETS = {
    "500": (0, 0),
    "1000": (4, 1),
}
# CTA-861 HDR Static Metadata max-luminance byte in MO32U24 EDID (0x6c=519, 0x8c=1037 nits).
TARGET_EDID_MAX_LUM = {
    (0, 0): 0x6C,
    (4, 1): 0x8C,
}

# Scaled down in tests so the state machine runs in milliseconds.
DELAY_SCALE = float(os.environ.get("MO32U24_DELAY_SCALE", "1.0"))


def sleep(seconds: float) -> None:
    if DELAY_SCALE > 0:
        time.sleep(seconds * DELAY_SCALE)


def fail(msg: str) -> NoReturn:
    print(f"mo32u24-hdr-mode: {msg}", file=sys.stderr)
    sys.exit(1)


def checksum(data: list[int]) -> int:
    chk = DDC_WRITE_ADDR
    for byte in data:
        chk ^= byte
    return chk


def resolve_i2c_dev(gpu: str, connector: str) -> str:
    pattern = f"/sys/bus/pci/devices/{gpu}/drm/card*/card*-{connector}/ddc"
    found = [p for p in glob.glob(pattern) if os.path.exists(p)]
    if len(found) != 1:
        fail(f"expected 1 DDC symlink for {connector} on {gpu}, found {len(found)}.")
    try:
        bus = os.path.basename(os.readlink(found[0]))
    except OSError as exc:
        fail(f"cannot read DDC symlink {found[0]}: {exc}")
    if not bus.startswith("i2c-") or not bus[4:].isdigit():
        fail(f"unexpected DDC bus '{bus}' for {connector}.")
    return f"/dev/{bus}"


class DdcBus:
    def __init__(self, dev_path: str, unix_socket: str = "") -> None:
        self.dev_path = dev_path
        self.unix_socket = unix_socket
        self.fd: int | None = None
        self.sock: socket.socket | None = None

    def __enter__(self) -> Self:
        if self.unix_socket:
            self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
            self.sock.connect(self.unix_socket)
        else:
            self.fd = os.open(self.dev_path, os.O_RDWR)
            fcntl.ioctl(self.fd, I2C_SLAVE, DDC_ADDR)
        return self

    def __exit__(self, *_exc) -> None:
        if self.sock is not None:
            self.sock.close()
            self.sock = None
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None

    def _write(self, pkt: bytes) -> None:
        if self.sock is not None:
            self.sock.sendall(pkt)
        else:
            assert self.fd is not None
            os.write(self.fd, pkt)

    def _read(self, read_len: int) -> bytes:
        if self.sock is not None:
            return self.sock.recv(read_len)
        assert self.fd is not None
        return os.read(self.fd, read_len)

    def read_raw(self, sub: int, read_len: int = 12, retries: int = 5) -> bytes | None:
        payload = [DDC_HOST_ADDR, 0x83, 0x01, 0xE0, sub]
        pkt = bytes(payload + [checksum(payload)])
        for _ in range(retries):
            try:
                self._write(pkt)
                sleep(0.06)
                reply = self._read(read_len)
                if (
                    len(reply) >= 11
                    and reply[0] == DDC_WRITE_ADDR
                    and reply[2] == 0x02
                    and reply[3] == 0x00
                    and reply[4] == 0xE0
                    and reply[5] == sub
                ):
                    return reply
            except OSError:
                pass
            sleep(0.1)
        return None

    def get_e0(self, sub: int, retries: int = 5) -> int | None:
        reply = self.read_raw(sub, read_len=12, retries=retries)
        if reply is None:
            return None
        return (reply[8] << 8) | reply[9]

    def get_model(self, timeout_s: float = 5.0) -> bytes | None:
        deadline = time.monotonic() + max(timeout_s * DELAY_SCALE, 0.1)
        last_model: bytes | None = None
        while True:
            reply = self.read_raw(REG_MODEL, read_len=24, retries=2)
            if reply is not None and len(reply) >= 8:
                length = (reply[1] & 0x7F) + 3
                end = min(length - 1, len(reply))
                last_model = reply[7:end].rstrip(b"\x00")
                return last_model
            if time.monotonic() >= deadline:
                return last_model
            sleep(0.25)

    def press_key(self, key: int, ignore_io_error: bool = False) -> bool:
        payload = [DDC_HOST_ADDR, 0x85, 0x03, 0xE0, key, 0x00, 0x01]
        pkt = bytes(payload + [checksum(payload)])
        for attempt in range(3):
            try:
                self._write(pkt)
                return True
            except OSError:
                if ignore_io_error:
                    return False
                if attempt == 2:
                    raise
                sleep(0.2)
        return False


def read_state(
    bus: DdcBus, retries: int = 5, timeout_s: float = 0.0
) -> tuple[int, int] | None:
    if timeout_s <= 0:
        c4 = bus.get_e0(REG_HDR_MODE, retries=retries)
        p72 = bus.get_e0(REG_PEAK_FLAG, retries=retries)
        if c4 is None or p72 is None:
            return None
        return (c4, p72)
    deadline = time.monotonic() + max(timeout_s * DELAY_SCALE, 0.1)
    while True:
        c4 = bus.get_e0(REG_HDR_MODE, retries=2)
        p72 = bus.get_e0(REG_PEAK_FLAG, retries=2)
        if c4 is not None and p72 is not None:
            return (c4, p72)
        if time.monotonic() >= deadline:
            return None
        sleep(0.25)


def wait_for_hdr_active(bus: DdcBus, timeout_s: float = 10.0) -> bool:
    """Wait until monitor reports HDR active (0xe053 == 1). Returns True if it started in SDR."""
    started_sdr = False
    deadline = time.monotonic() + max(timeout_s * DELAY_SCALE, 0.1)
    while time.monotonic() < deadline:
        val = bus.get_e0(REG_HDR_ACTIVE, retries=2)
        if val == 1:
            return started_sdr
        started_sdr = True
        sleep(0.25)
    fail("monitor did not enter HDR mode (0xe053 != 1) before timeout.")
    return started_sdr


def read_edid_hdr_max_lum(connector: str) -> int | None:
    """Return CTA-861 HDR Static Metadata desired max-luminance byte for connector, if present."""
    if not connector:
        return None
    for path in glob.glob(f"/sys/class/drm/card*-{connector}/edid"):
        try:
            with open(path, "rb") as edid_file:
                data = edid_file.read()
        except OSError:
            continue
        for blk in range(1, len(data) // 128):
            block = data[blk * 128 : (blk + 1) * 128]
            if block[0] != 0x02:
                continue
            dtd = block[2]
            i = 4
            while i < dtd and i < 127:
                hdr = block[i]
                tag = (hdr >> 5) & 7
                length = hdr & 0x1F
                payload = block[i + 1 : i + 1 + length]
                if tag == 7 and len(payload) >= 4 and payload[0] == 0x06:
                    return payload[3]
                i += 1 + length
    return None


def wait_for_edid_match(
    connector: str, target: tuple[int, int], timeout_s: float = 8.0
) -> None:
    want = TARGET_EDID_MAX_LUM.get(target)
    if not connector or want is None:
        return
    # Skip if the connector's EDID does not expose a CTA-861 HDR block at all (e.g. test sandbox).
    if read_edid_hdr_max_lum(connector) is None:
        return
    deadline = time.monotonic() + max(timeout_s * DELAY_SCALE, 0.1)
    while time.monotonic() < deadline:
        if read_edid_hdr_max_lum(connector) == want:
            # Give KWin a moment to process the DRM hotplug uevent.
            sleep(0.5)
            return
        sleep(0.25)


def wait_for_state(
    bus: DdcBus,
    target: tuple[int, int],
    connector: str = "",
    initial_wait: float = 2.5,
    timeout_s: float = 8.0,
) -> tuple[int, int] | None:
    sleep(initial_wait)
    deadline = time.monotonic() + max(timeout_s * DELAY_SCALE, 0.1)
    last = None
    while time.monotonic() < deadline:
        state = read_state(bus, retries=2)
        if state is not None:
            last = state
            if state == target:
                wait_for_edid_match(connector, target)
                return state
        sleep(0.3)
    return last


def open_picture_menu(bus: DdcBus) -> None:
    for key, delay in (
        (KEY_CENTER, 0.6),
        (KEY_UP, 0.5),
        (KEY_DOWN, 0.3),
        (KEY_RIGHT, 0.3),
    ):
        bus.press_key(key)
        sleep(delay)


def dismiss_osd(bus: DdcBus, presses: int = 2) -> None:
    for _ in range(presses):
        # An EDID hotplug drops I2C (ENXIO) and dismisses the OSD itself.
        if not bus.press_key(KEY_LEFT, ignore_io_error=True):
            return
        sleep(0.25)


# OSD Picture Mode list order (top to bottom, non-wrapping):
# [Peak 1000 (4), HDR 500 (0), HDR Game (1), HDR Cinema (2), HDR Vivid (3)]
OSD_INDEX = {4: 0, 0: 1, 1: 2, 2: 3, 3: 4}


def step_in_picture_menu(
    bus: DdcBus, key: int, count: int, target: tuple[int, int], connector: str = ""
) -> tuple[int, int] | None:
    open_picture_menu(bus)
    # Do not send Left afterward: EDID hotplug dismisses the OSD itself,
    # and Left on a closed OSD triggers Quick Switch (Brightness).
    for step in range(count):
        if not bus.press_key(key, ignore_io_error=step > 0):
            break
        sleep(0.45)
    return wait_for_state(bus, target, connector=connector)


def switch_to_peak1000(
    bus: DdcBus, current: tuple[int, int], connector: str = ""
) -> tuple[int, int] | None:
    cur_idx = OSD_INDEX.get(current[0], 4)
    return step_in_picture_menu(
        bus, KEY_UP, max(cur_idx, 1), (4, 1), connector=connector
    )


def switch_to_tb500(
    bus: DdcBus, current: tuple[int, int], connector: str = ""
) -> tuple[int, int] | None:
    cur_idx = OSD_INDEX.get(current[0])
    if cur_idx == 0:
        return step_in_picture_menu(bus, KEY_DOWN, 1, (0, 0), connector=connector)
    if cur_idx is not None and cur_idx > 1:
        return step_in_picture_menu(
            bus, KEY_UP, cur_idx - 1, (0, 0), connector=connector
        )
    # Mismatched state (e.g. c4=0 with peak flag stuck at 1): anchor at 1000, then step down.
    anchored = switch_to_peak1000(bus, current, connector=connector)
    if anchored != (4, 1):
        return anchored
    return step_in_picture_menu(bus, KEY_DOWN, 1, (0, 0), connector=connector)


@contextlib.contextmanager
def acquire_lock() -> Generator[None]:
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
    lock_path = os.path.join(runtime_dir, f"mo32u24-hdr-mode-{os.getuid()}.lock")
    with open(lock_path, "w", encoding="utf-8") as lock_fd:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        yield


def main() -> int:
    if len(sys.argv) not in (4, 5) or sys.argv[3] not in (*TARGETS, "status"):
        fail(
            "usage: mo32u24-hdr-mode.py <ddc-gpu> <ddc-output> <500|1000|status> [active-output]"
        )

    ddc_gpu, ddc_output, mode = sys.argv[1], sys.argv[2], sys.argv[3]
    active_output = sys.argv[4] if len(sys.argv) == 5 else ddc_output
    test_socket = os.environ.get("MO32U24_TEST_SOCKET", "")
    dev_path = "" if test_socket else resolve_i2c_dev(ddc_gpu, ddc_output)

    with acquire_lock(), DdcBus(dev_path, unix_socket=test_socket) as bus:
        model = bus.get_model()
        if model != EXPECTED_MODEL:
            fail(
                f"refusing to write: expected model {EXPECTED_MODEL!r}, got {model!r}."
            )

        if mode == "status":
            hdr = bus.get_e0(REG_HDR_ACTIVE)
            if hdr == 0:
                print("sdr")
                return 0
            state = read_state(bus, timeout_s=3.0)
            if state == (0, 0):
                print("500")
            elif state == (4, 1):
                print("1000")
            else:
                print(f"unknown({state})")
            return 0

        target = TARGETS[mode]

        # 0xe0c4/0xe072 persist across SDR/HDR, so return immediately if the
        # monitor is already in the requested mode without waiting or touching OSD.
        initial_state = read_state(bus, timeout_s=4.0)
        if initial_state == target:
            if not test_socket:
                wait_for_edid_match(active_output, target, timeout_s=3.0)
            return 0

        started_sdr = wait_for_hdr_active(bus)
        if started_sdr or os.environ.get("HDR_JUST_ENABLED") == "1":
            # MO32U24 ignores virtual joystick presses for ~5-6s after SDR->HDR.
            sleep(5.5)

        current = read_state(bus, timeout_s=4.0)
        if current is None:
            fail("failed to read MO32U24 HDR mode registers (0xe0c4/0xe072).")
        if current == target:
            return 0

        edid_conn = "" if test_socket else active_output
        final: tuple[int, int] | None = current
        for attempt in range(2):
            if attempt > 0:
                # A pre-existing open OSD can eat the first Center press; dismiss and retry.
                dismiss_osd(bus, 3)
                sleep(0.5)
                retry_state = read_state(bus, timeout_s=4.0)
                if retry_state == target:
                    return 0
                if retry_state is None:
                    continue
                current = retry_state

            if target == (4, 1):
                final = switch_to_peak1000(bus, current, connector=edid_conn)
            else:
                final = switch_to_tb500(bus, current, connector=edid_conn)

            if final == target:
                return 0

        fail(f"failed to switch MO32U24 to {mode} (wanted {target}, got {final}).")


if __name__ == "__main__":
    sys.exit(main())
