"""Diagnostic mode: every step printed as it happens, and kept in a log file.

    python -m unittest discover -s tests -v      (from the repo root)
"""

import asyncio
import io
import logging
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tests"))

from fake_radio import Factory                          # noqa: E402
from moss import config, diag                           # noqa: E402
from moss import protocol as P                          # noqa: E402
from moss.transport import MeshCoreTransport            # noqa: E402


def run(coro):
    return asyncio.run(asyncio.wait_for(coro, 30))


class DiagTestCase(unittest.TestCase):
    """Each test gets its own ~/.moss and its own stderr, and ends with diagnostic mode off."""

    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.addCleanup(self.home.cleanup)
        env = mock.patch.dict(os.environ, {"MOSS_HOME": self.home.name})
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop("MOSS_DIAG", None)
        self.screen = io.StringIO()
        err = mock.patch.object(sys, "stderr", self.screen)
        err.start()
        self.addCleanup(err.stop)
        self.addCleanup(diag._state["saved"].clear)       # no "log saved" line after the tests
        self.addCleanup(diag.stop)

    def logged(self) -> str:
        for h in logging.getLogger("moss").handlers:
            h.flush()
        path = diag.log_file()
        return path.read_text(encoding="utf-8") if path else ""


class SwitchTests(DiagTestCase):
    def test_off_unless_asked(self):
        self.assertFalse(diag.wanted())
        config.update(diagnostic=True)
        self.assertTrue(diag.wanted())
        with mock.patch.dict(os.environ, {"MOSS_DIAG": "0"}):
            self.assertFalse(diag.wanted())                 # the environment wins
        config.update(diagnostic=False)
        with mock.patch.dict(os.environ, {"MOSS_DIAG": "1"}):
            self.assertTrue(diag.wanted())

    def test_says_nothing_when_off(self):
        diag.say("bt", "connecting")
        diag.failed("bt", "oops", ValueError("x"))
        self.assertEqual(self.screen.getvalue(), "")
        self.assertIsNone(diag.log_file())

    def test_start_prints_and_keeps_a_file(self):
        path = diag.start("testing")
        self.assertTrue(path.is_file())
        self.assertEqual(path.parent, Path(self.home.name) / "logs")
        diag.say("bt", "connect try 1 of 3")
        screen = self.screen.getvalue()
        self.assertIn("diagnostic mode on: testing", screen)
        self.assertIn("MOSS ", screen)
        self.assertIn("connect try 1 of 3", screen)
        self.assertIn("connect try 1 of 3", self.logged())

    def test_failures_come_with_their_traceback(self):
        diag.start()
        try:
            raise ConnectionError("Failed to connect to device")
        except ConnectionError as exc:
            diag.failed("bt", "connect try 1 of 3 failed", exc)
        text = self.logged()
        self.assertIn("connect try 1 of 3 failed: ConnectionError: Failed to connect to device", text)
        self.assertIn("Traceback (most recent call last)", text)
        self.assertIn("test_failures_come_with_their_traceback", text)

    def test_file_only_lines_stay_off_the_screen(self):
        diag.start()
        diag.note("radio", "already shown elsewhere")
        logging.getLogger("meshcore").debug("Sending raw data: 0a")
        self.assertNotIn("already shown elsewhere", self.screen.getvalue())
        self.assertNotIn("Sending raw data", self.screen.getvalue())
        self.assertIn("already shown elsewhere", self.logged())
        self.assertIn("Sending raw data: 0a", self.logged())

    def test_the_radios_pin_is_masked_in_the_librarys_log(self):
        diag.start()
        pin = (123456).to_bytes(4, "little").hex()
        logging.getLogger("meshcore").debug("Received data: %s", "0d0a2008" + pin + "41" * 12)
        logging.getLogger("meshcore").debug(
            "Dispatching event: EventType.DEVICE_INFO, {'fw ver': 10, 'ble_pin': 123456}, {}")
        text = self.logged()
        self.assertNotIn(pin, text)
        self.assertNotIn("123456", text)
        self.assertIn("<pin hidden>", text)

    def test_command_lines_hide_the_pin(self):
        self.assertEqual(diag.redact(["moss", "setup", "--pin", "654321", "--ble", "x"]),
                         ["moss", "setup", "--pin", "****", "--ble", "x"])
        self.assertEqual(diag.redact(["moss", "--pin=654321"]), ["moss", "--pin=****"])

    def test_keeps_only_the_newest_logs(self):
        folder = Path(self.home.name) / "logs"
        folder.mkdir(parents=True)
        for i in range(15):
            (folder / f"diag-2026010{i % 10}-0000{i:02d}-1.log").write_text("old")
        diag.start()
        self.assertLessEqual(len(list(folder.glob("diag-*.log"))), diag.KEEP)

    def test_stop_turns_it_off(self):
        diag.start()
        diag.stop()
        before = self.screen.getvalue()
        diag.say("bt", "after")
        self.assertEqual(self.screen.getvalue(), before)
        self.assertFalse(diag.on())


class DescribeTests(unittest.TestCase):
    def test_datagrams_in_words(self):
        self.assertEqual(diag.describe(P.build_chunk(0x4D2B, 2, b"x" * 158)),
                         "CHUNK #4d2b spore 3 (158 B) · 163 B")
        self.assertIn("asks for 3 missing: 4-5, 10", diag.describe(P.build_nack(0x4D2B, [3, 4, 9])))
        self.assertIn("in line (position 2)", diag.describe(P.build_status(1, P.ST_QUEUED, 2)))
        self.assertIn("run beef #12 (direct only)", diag.describe(P.build_ping(0xBEEF, 12, P.PING_ZERO_HOP)))
        self.assertIn("DONE #0001", diag.describe(P.build_done(1)))
        self.assertIn("unknown type 99", diag.describe(bytes([99, 0, 0])))
        self.assertEqual(diag.describe(b""), "empty datagram")

    def test_a_plain_request_doesnt_show_its_words(self):
        text = diag.describe(P.build_request(7, P.KIND_SEARCH, "secret words"))
        self.assertIn("search, unencrypted", text)
        self.assertNotIn("secret", text)

    def test_signal(self):
        self.assertEqual(diag.signal({"snr": 7.25, "rssi": -97, "hops": 255}), "SNR 7.25, RSSI -97, direct")
        self.assertEqual(diag.signal({"snr": 1, "hops": 2}), "SNR 1, 2 hops")


class RadioStepsTests(DiagTestCase):
    """With diagnostic mode on, connecting and talking show every step."""

    def setUp(self):
        super().setUp()
        self.factory = Factory()
        self.addCleanup(self.factory.install())
        scan = mock.patch("moss.transport.scan_ble",
                          mock.AsyncMock(return_value=[("AA:BB:CC:DD:EE:FF", "MeshCore-Stern", -61)]))
        scan.start()
        self.addCleanup(scan.stop)

    def test_bluetooth_connect_and_traffic(self):
        diag.start()

        async def go():
            tx = await MeshCoreTransport.open(None, 115200, ble="AA:BB:CC:DD:EE:FF", pin="123456",
                                              log=lambda m: None)
            radio = self.factory.radios[-1]
            radio.inbox.append((tx.channel, P.build_chunk(0x4D2B, 0, b"y" * 20)))
            heard = []
            tx.subscribe(heard.append)
            for _ in range(100):
                if heard:
                    break
                await asyncio.sleep(0.02)
            await tx.send(P.build_done(0x4D2B))
            await tx.close()

        run(go())
        text = self.logged()
        for step in ("opening the radio: Bluetooth AA:BB:CC:DD:EE:FF",
                     "AA:BB:CC:DD:EE:FF is advertising (-61 dBm)",
                     "connect try 1 of 3",
                     "connected in",
                     "looking for #moss",
                     "#moss is in slot",
                     "ready on Bluetooth",
                     "← CHUNK #4d2b spore 1",
                     "→ DONE #4d2b",
                     "closing the link"):
            self.assertIn(step, text)
        self.assertNotIn("123456", text)                   # the PIN, never

    def test_a_failed_connect_shows_why(self):
        diag.start()
        self.factory.ble_error = ConnectionError("Failed to connect to device")

        async def go():
            with mock.patch("asyncio.sleep", mock.AsyncMock()):
                await MeshCoreTransport.open(None, 115200, ble="AA:BB:CC:DD:EE:FF", log=lambda m: None)

        with self.assertRaises(SystemExit):
            run(go())
        text = self.logged()
        self.assertIn("connect try 3 of 3 failed: ConnectionError: Failed to connect to device", text)
        self.assertIn("Traceback", text)

    def test_the_radio_not_advertising_is_pointed_out(self):
        diag.start()
        with mock.patch("moss.transport.scan_ble", mock.AsyncMock(return_value=[])):
            async def go():
                tx = await MeshCoreTransport.open(None, 115200, ble="AA:BB:CC:DD:EE:FF", log=lambda m: None)
                await tx.close()
            run(go())
        self.assertIn("wasn't seen advertising", self.logged())


if __name__ == "__main__":
    unittest.main()
