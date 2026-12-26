#!/usr/bin/env python3
"""Read a JKS50C / HealthTree-BLE fingertip oximeter over Bluetooth, and serve the last reading as JSON.

The device broadcasts nothing: the bridge connects as soon as it is switched on, listens to its
notifications, throws the first seconds away and keeps the median of the rest. A reading that moves
too much is not published. Nothing is ever written to the device.

Needs Bleak (https://github.com/hbldh/bleak) and a Bluetooth adapter managed by BlueZ.

GET /state on 127.0.0.1 returns the last reading, its age, the number of readings published and
refused, and the last error. `spo2` and `pulse` are null once the reading is older than MAX_AGE.

Settings (environment):
  OXIMETER_ADDRESS  Bluetooth address of the device (optional, found by its name otherwise)
  OXIMETER_NAME     name it advertises            (default: OXIMETER)
  PORT              port on 127.0.0.1              (default: 8102)
  WARM_UP           seconds thrown away            (default: 12)
  LISTEN            seconds in all, warm-up included (default: 25)
  SPO2_SPREAD       largest change accepted, in points (default: 2)
  PULSE_SPREAD      largest change accepted, in beats per minute (default: 12)
  MIN_FRAMES        frames needed after the warm-up (default: 5)
  MAX_AGE           seconds before a reading is too old (default: 900)
  PAUSE             seconds between two cycles     (default: 20)
  CYCLE_MAX         seconds without a finished cycle before the bridge stops (default: 600)
  ERRORS_MAX        errors in a row before the bridge stops (default: 30)

Bleak doesn't come back from a lost D-Bus connection, so after CYCLE_MAX or ERRORS_MAX the bridge exits
with code 1 and systemd starts a new one.
"""
import asyncio
import json
import logging
import os
import statistics
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread

from bleak import BleakClient, BleakScanner

CHARACTERISTIC = "0000ffe1-0000-1000-8000-00805f9b34fb"
HEADER = b"\xff\x44"          # sync byte, then the length: 68, this byte included
FRAME = 1 + HEADER[1]


def setting(name, default):
    return type(default)(os.environ.get(name) or default)


ADDRESS = setting("OXIMETER_ADDRESS", "")
NAME = setting("OXIMETER_NAME", "OXIMETER")
PORT = setting("PORT", 8102)
WARM_UP = setting("WARM_UP", 12.0)
LISTEN = setting("LISTEN", 25.0)
SPO2_SPREAD = setting("SPO2_SPREAD", 2)
PULSE_SPREAD = setting("PULSE_SPREAD", 12)
MIN_FRAMES = setting("MIN_FRAMES", 5)
MAX_AGE = setting("MAX_AGE", 900)
PAUSE = setting("PAUSE", 20.0)
CYCLE_MAX = setting("CYCLE_MAX", 600.0)
ERRORS_MAX = setting("ERRORS_MAX", 30)

logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
log = logging.getLogger("oximeter")

state = {"spo2": None, "pulse": None, "published": 0, "refused": 0, "last_error": None}
read_at = None                # when the last reading was published
last_cycle = time.monotonic()  # when the last cycle ended


def stop(reason):
    log.error("%s, stopping so that systemd starts a new bridge", reason)
    os._exit(1)


def watchdog():
    while True:
        time.sleep(min(30, CYCLE_MAX / 4))
        if time.monotonic() - last_cycle > CYCLE_MAX:
            stop(f"no cycle finished for {CYCLE_MAX:.0f} s")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != "/state":
            self.send_error(404)
            return
        answer = dict(state, age=None, last_cycle=round(time.monotonic() - last_cycle))
        if read_at is not None:
            answer["age"] = round(time.time() - read_at)
            if answer["age"] >= MAX_AGE:
                answer["spo2"] = answer["pulse"] = None
        body = json.dumps(answer).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def take_frames(buffer):
    """Take the whole frames out of the buffer and return their (SpO2, pulse) pairs.

    Bytes that don't start a frame are dropped, so a lost packet costs one or two frames.
    """
    pairs = []
    while (start := buffer.find(HEADER)) >= 0:
        if len(buffer) < start + FRAME:
            break
        spo2, pulse = buffer[start + 4], buffer[start + 5]
        del buffer[:start + FRAME]
        if 50 <= spo2 <= 100 and 25 <= pulse <= 220:   # zeros when there is no finger
            pairs.append((spo2, pulse))
    return pairs


def reading(frames):
    """The median of the frames received after the warm-up, or None if there are too few or they move too much."""
    kept = [pair for seconds, pair in frames if seconds >= WARM_UP]
    if len(kept) < MIN_FRAMES:
        log.warning("%d frames after the warm-up, %d needed: finger removed too early?", len(kept), MIN_FRAMES)
        return None
    spo2, pulse = zip(*kept)
    moved = max(spo2) - min(spo2), max(pulse) - min(pulse)
    if moved[0] > SPO2_SPREAD or moved[1] > PULSE_SPREAD:
        state["refused"] += 1
        log.warning("refused, not stable: SpO2 moved by %d, pulse by %d", *moved)
        return None
    return int(statistics.median(spo2)), int(statistics.median(pulse))


async def find_device():
    if ADDRESS and (device := await BleakScanner.find_device_by_address(ADDRESS, timeout=8.0)):
        return device
    found = await BleakScanner.discover(timeout=6.0)
    return next((d for d in found if (d.name or "").upper() == NAME.upper()), None)


async def one_cycle():
    global read_at
    device = await find_device()
    if device is None:
        return                # switched off, which is the normal state
    log.info("device found, listening for %.0f s", LISTEN)
    buffer, frames, start = bytearray(), [], time.monotonic()

    def received(_, data):
        buffer.extend(data)
        frames.extend((time.monotonic() - start, pair) for pair in take_frames(buffer))

    async with BleakClient(device, timeout=20.0) as client:
        await client.start_notify(CHARACTERISTIC, received)
        await asyncio.sleep(LISTEN)
    if result := reading(frames):
        read_at = time.time()
        state.update(spo2=result[0], pulse=result[1], published=state["published"] + 1)
        log.info("reading published")   # without the values, they are health data


async def main():
    global last_cycle
    errors = 0
    while True:
        try:
            await one_cycle()
            state["last_error"], errors = None, 0
        except Exception as e:  # noqa: BLE001 (whatever Bluetooth raises, the bridge tries again)
            state["last_error"], errors = f"{type(e).__name__}: {e}", errors + 1
            log.warning("no reading this time: %s", state["last_error"])
            if errors >= ERRORS_MAX:
                stop(f"{errors} errors in a row")
        last_cycle = time.monotonic()
        await asyncio.sleep(PAUSE)


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    Thread(target=server.serve_forever, daemon=True).start()
    Thread(target=watchdog, daemon=True).start()
    asyncio.run(main())
