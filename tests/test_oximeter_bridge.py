"""oximeter_bridge.py against a fake `bleak`: no Bluetooth adapter, no oximeter.

The fake device sends made-up frames, cut into 20-byte packets like the real one. FAKE says what goes wrong.
"""
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
import urllib.error
import urllib.request

BRIDGE = pathlib.Path(__file__).resolve().parent.parent / "oximeter-ble" / "oximeter_bridge.py"

BLEAK = textwrap.dedent('''\
    import asyncio, os, types
    FAULT = os.environ.get("FAKE", "")
    cycles = 0

    def frame(spo2, pulse, n):
        curve = [0xFF, 0x44, 0xFF] if FAULT == "sync-in-curve" else [1, 2, 3]
        return bytes([0xFF, 0x44, 1, 0, spo2, pulse, n & 255, n >> 8, 0x17] + [0] * 54 + [0x7F] * 3 + curve)

    class BleakScanner:
        @staticmethod
        async def find_device_by_address(address, timeout):
            return None
        @staticmethod
        async def discover(timeout):
            global cycles
            cycles += 1
            if FAULT == "hangs": await asyncio.sleep(3600)
            if FAULT == "no-adapter" or FAULT == "one-error" and cycles == 1:
                raise OSError("No Bluetooth adapters found.")
            others = [types.SimpleNamespace(name=None), types.SimpleNamespace(name="tv")]
            return others + ([] if FAULT in ("off", "one-error") else [types.SimpleNamespace(name="Oximeter")])

    class BleakClient:
        def __init__(self, device, timeout): pass
        async def __aenter__(self): return self
        async def __aexit__(self, *a): self.task.cancel()
        async def start_notify(self, characteristic, callback):
            assert characteristic.startswith("0000ffe1")
            self.task = asyncio.create_task(self.send(callback))
        async def send(self, callback):
            for n in range(1000):
                # the first values are wrong, as on the real device before it settles
                spo2, pulse = (70, 180) if n < 5 else (96 + n % 2, 60 + n % 3)
                if FAULT == "unstable": pulse += 5 * (n % 4)
                if FAULT == "no-finger": spo2 = pulse = 0
                data = frame(spo2, pulse, n)
                for i in range(0, 69, 20):
                    if not (FAULT == "lost-packets" and n % 4 == 0 and i == 20):
                        callback(None, bytearray(data[i:i + 20]))
                await asyncio.sleep(0.01)
''')


class Bridge(unittest.TestCase):
    def start(self, fault="", **settings):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        (pathlib.Path(folder.name) / "bleak.py").write_text(BLEAK)
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.port = s.getsockname()[1]
        env = dict(os.environ, PYTHONPATH=folder.name, FAKE=fault, PORT=str(self.port), WARM_UP="0.3", LISTEN="0.8", PAUSE="0.1")
        env.update(settings)
        self.bridge = subprocess.Popen([sys.executable, str(BRIDGE)], env=env, stderr=subprocess.PIPE, text=True)
        self.addCleanup(self.bridge.stderr.close)
        self.addCleanup(self.bridge.wait)
        self.addCleanup(self.bridge.kill)

    def state(self, path="/state"):
        with urllib.request.urlopen(f"http://127.0.0.1:{self.port}{path}", timeout=5) as r:
            return json.load(r)

    def wait_for(self, condition):
        """The first state that meets the condition."""
        end = time.monotonic() + 15
        last = None
        while time.monotonic() < end:
            try:
                last = self.state()
                if condition(last):
                    return last
            except (urllib.error.URLError, ConnectionError):
                pass
            time.sleep(0.05)
        self.fail(f"never happened, last state: {last}")

    def test_median_without_the_warm_up(self):
        for fault in ("", "lost-packets", "sync-in-curve"):
            with self.subTest(fault):
                self.start(fault)
                state = self.wait_for(lambda s: s["published"])
                self.assertIn(state["spo2"], (96, 97))
                self.assertEqual(state["pulse"], 61)
                self.assertIsNone(state["last_error"])

    def test_no_frame_is_skipped(self):
        self.start("unstable", PULSE_SPREAD="16")   # 60 to 77: only seen in full with the odd frames
        self.assertIsNone(self.wait_for(lambda s: s["refused"])["spo2"])

    def test_warm_up_is_what_makes_it_stable(self):
        self.start(WARM_UP="0")
        self.assertIsNone(self.wait_for(lambda s: s["refused"])["spo2"])

    def test_unstable_reading_is_refused(self):
        self.start("unstable")
        state = self.wait_for(lambda s: s["refused"])
        self.assertEqual((state["spo2"], state["published"]), (None, 0))

    def test_nothing_published_without_a_finger_or_a_device(self):
        for fault in ("no-finger", "off"):
            with self.subTest(fault):
                self.start(fault)
                time.sleep(2)
                state = self.state()
                self.assertEqual((state["spo2"], state["published"], state["last_error"]), (None, 0, None))

    def test_old_reading_is_not_shown(self):
        self.start(MAX_AGE="1", PAUSE="60")
        self.wait_for(lambda s: s["published"] and s["spo2"])
        self.assertIsNone(self.wait_for(lambda s: s["age"] >= 1)["spo2"])

    def test_error_is_shown_then_cleared(self):
        self.start("no-adapter")
        self.assertIn("No Bluetooth adapters", self.wait_for(lambda s: s["last_error"])["last_error"])
        self.start("one-error", PAUSE="0.5")
        self.wait_for(lambda s: s["last_error"])
        self.wait_for(lambda s: s["last_error"] is None)

    def test_stops_when_it_cannot_recover(self):
        for fault, settings in (("no-adapter", {"ERRORS_MAX": "3"}), ("hangs", {"CYCLE_MAX": "1"})):
            with self.subTest(fault):
                self.start(fault, **settings)
                self.assertEqual(self.bridge.wait(timeout=15), 1)

    def test_values_stay_out_of_the_log(self):
        self.start(PAUSE="60")
        self.wait_for(lambda s: s["published"])
        self.bridge.kill()
        log = self.bridge.stderr.read()
        self.assertIn("reading published", log)
        self.assertNotRegex(log, r"\b(96|97|61)\b")

    def test_only_state_is_served(self):
        self.start("off")
        self.wait_for(lambda s: True)
        with self.assertRaises(urllib.error.HTTPError) as error:
            self.state("/")
        error.exception.close()


if __name__ == "__main__":
    unittest.main()
