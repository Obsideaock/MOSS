"""Diagnostic mode: MOSS says what it's doing, step by step, as it happens.

Turn it on in the menu (Settings → Diagnostic mode, or Diagnostic mode on a
Seed Vault), for one command with --debug, or with MOSS_DIAG=1 in the
environment. Then, as they happen:

  * every step of reaching the radio: the Bluetooth scan (every device seen,
    not only MeshCore ones), pairing and the PIN exchange, the link coming
    up, the radio describing itself, finding #moss, each reconnect and why
  * every datagram sent and heard on #moss, in words ("CHUNK #4d2b spore
    3", "NACK asks for 2 missing: 4, 7"), with signal strength
  * each stage of a request: asked, in line, finding it, spores arriving,
    repairs, checked
  * the full Python error behind any failure, not just its last line
  * the Bluetooth (bleak) library's own log

Everything also goes to a log file in ~/.moss/logs (the newest 10 are kept),
including the MeshCore library's log of every byte to and from the radio,
which would scroll too fast to read on screen. The file's name is printed
when MOSS exits, ready to send to whoever is helping.

Never written: the Bluetooth PIN, keys, and what's inside encrypted messages.
Search words and titles typed into MOSS can appear, so look over a log
before posting it publicly.

In code:

    from . import diag
    diag.say("bt", "connecting to", address)       # only shown in diagnostic mode
    diag.failed("bt", "pairing failed", exc)        # ...with the traceback
"""

from __future__ import annotations

import atexit
import logging
import logging.handlers
import os
import platform
import re
import sys
import time
import traceback
from pathlib import Path

KEEP = 10                       # log files kept in ~/.moss/logs
MAX_FILE = 10_000_000           # a long-running Seed Vault's log rolls over at this size (2 old parts kept)
LIBRARIES = ("meshcore", "bleak")

_state: dict = {"on": False, "file": None, "handlers": [], "announced": False, "saved": []}


def wanted(cfg: dict | None = None) -> bool:
    """Should diagnostic mode be on? MOSS_DIAG=1, or the saved setting."""
    env = os.environ.get("MOSS_DIAG", "").strip().lower()
    if env:
        return env not in ("0", "off", "no", "false")
    if cfg is None:
        from .config import load
        cfg = load()
    return bool(cfg.get("diagnostic"))


def on() -> bool:
    return _state["on"]


def log_file() -> Path | None:
    return _state["file"]


def logs_dir() -> Path:
    from .config import moss_home
    return moss_home() / "logs"


# ---------------------------------------------------------------- output

class _Format(logging.Formatter):
    """'14:02:07.315 bt        connecting to 44:1B:F6:FA:00:55 (try 1 of 3)'"""

    def __init__(self, colour: bool = False):
        super().__init__()
        self.colour = colour

    def format(self, record: logging.LogRecord) -> str:
        stamp = time.strftime("%H:%M:%S", time.localtime(record.created)) + f".{int(record.msecs):03d}"
        name = record.name
        area = name[5:] if name.startswith("moss.") else name.split(".")[0]
        msg = record.getMessage()
        if record.exc_info:
            msg += "\n" + "".join(traceback.format_exception(*record.exc_info)).rstrip()
        head = f"{stamp} {area:<9} "
        text = head + ("\n" + " " * len(head)).join(msg.splitlines() or [""])
        if self.colour:
            if record.levelno >= logging.ERROR:
                return f"\x1b[31m{text}\x1b[0m"
            if record.levelno >= logging.WARNING:
                return f"\x1b[33m{text}\x1b[0m"
            return f"\x1b[2m{text}\x1b[0m"
        return text


# The MeshCore library logs every frame from the radio. Its device-info frame
# carries the radio's Bluetooth PIN (bytes 4-7), and a private-key export the
# key itself: mask both, so a log is safe to send to someone.
_SECRETS = [
    (re.compile(r"(Received data: 0d[0-9a-f]{6})[0-9a-f]{8}"), r"\1<pin hidden>"),
    (re.compile(r"""(['"]ble_pin['"]\s*:\s*)\d+"""), r"\1'(hidden)'"),
    (re.compile(r"(Received data: 0e)[0-9a-f]+"), r"\1<private key hidden>"),
    (re.compile(r"(private key response: )[0-9a-f]+"), r"\1<hidden>"),
    (re.compile(r"(EventType\.PRIVATE_KEY, ).*"), r"\1<hidden>"),
]


def _redact(record: logging.LogRecord) -> bool:
    if record.name.startswith("meshcore"):
        msg = record.getMessage()
        clean = msg
        for pattern, repl in _SECRETS:
            clean = pattern.sub(repl, clean)
        if clean != msg:
            record.msg, record.args = clean, None
    return True


class _Console(logging.Handler):
    """Writes to whatever sys.stderr is *now*: the menu's spinners swap it
    for a stand-in that prints above the spinner, so lines come out clean."""

    def __init__(self):
        super().__init__(logging.DEBUG)
        self.addFilter(_redact)
        self.addFilter(_quiet_libraries)

    def emit(self, record: logging.LogRecord) -> None:
        try:
            stream = sys.stderr
            colour = getattr(stream, "isatty", lambda: False)() and os.environ.get("NO_COLOR") is None
            self.formatter = _Format(colour)
            stream.write(self.format(record) + "\n")
            stream.flush()
        except Exception:                                  # a log line must never break MOSS
            self.handleError(record)


def _quiet_libraries(record: logging.LogRecord) -> bool:
    """On screen, the MeshCore library's byte-by-byte chatter (it polls the
    radio every second) would bury everything else; it's in the file. So are
    lines marked file-only (note()): ones the screen already shows."""
    if not getattr(record, "screen", True):
        return False
    return not (record.name.startswith("meshcore") and record.levelno < logging.INFO)


def start(why: str = "") -> Path | None:
    """Turn diagnostic mode on for this run. Returns the log file (None if it
    couldn't be made; the screen still gets everything)."""
    if _state["on"]:
        return _state["file"]
    handlers: list[logging.Handler] = [_Console()]
    path = None
    try:
        folder = logs_dir()
        folder.mkdir(parents=True, exist_ok=True)
        old = sorted(folder.glob("diag-*.log"))
        for stale in old[:max(0, len(old) - (KEEP - 1))]:
            for part in folder.glob(stale.name + "*"):         # and its rolled-over parts
                part.unlink(missing_ok=True)
        path = folder / f"diag-{time.strftime('%Y%m%d-%H%M%S')}-{os.getpid()}.log"
        fh = logging.handlers.RotatingFileHandler(path, maxBytes=MAX_FILE, backupCount=2,
                                                  encoding="utf-8")
        fh.setLevel(logging.DEBUG)
        fh.addFilter(_redact)
        fh.setFormatter(_Format(False))
        handlers.append(fh)
    except OSError as exc:
        print(f"diagnostic mode: couldn't make a log file ({exc}); printing only", file=sys.stderr)
    for name in ("moss",) + LIBRARIES:
        lg = logging.getLogger(name)
        lg.setLevel(logging.DEBUG)
        lg.propagate = False                   # not twice through the root logger
        for h in handlers:
            lg.addHandler(h)
    _state.update(on=True, file=path, handlers=handlers)
    if path is not None:
        _state["saved"].append(path)
    _header(why)
    if not _state["announced"]:
        _state["announced"] = True
        atexit.register(_goodbye)
    return path


def stop() -> None:
    """Turn it off again (the menu's switch)."""
    if not _state["on"]:
        return
    say("diag", "diagnostic mode off")
    for name in ("moss",) + LIBRARIES:
        lg = logging.getLogger(name)
        for h in _state["handlers"]:
            lg.removeHandler(h)
        lg.setLevel(logging.WARNING)
        lg.propagate = True
    for h in _state["handlers"]:
        h.close()
    _state.update(on=False, handlers=[], file=None)


def _goodbye() -> None:
    """At exit: where the log is, ready to send to someone."""
    for path in _state["saved"]:
        try:
            if path.exists():
                print(f"\ndiagnostic log saved: {path}", file=sys.__stderr__)
        except Exception:
            pass


def _version(package: str) -> str:
    try:
        from importlib.metadata import version
        return version(package)
    except Exception:
        return "not installed"


def _packages() -> tuple[str, ...]:
    """MOSS's radio packages, and the one bleak uses for this system's Bluetooth."""
    system = {"win32": "winrt-Windows.Devices.Bluetooth",
              "darwin": "pyobjc-framework-CoreBluetooth"}.get(sys.platform, "dbus-fast")
    return ("meshcore", "bleak", system, "pyserial", "pycryptodome")


def _header(why: str) -> None:
    from . import __version__
    from .config import load
    lines = [f"diagnostic mode on{': ' + why if why else ''}",
             f"MOSS {__version__} · Python {platform.python_version()} · "
             f"{platform.system()} {platform.release()} ({platform.version()}) · {platform.machine()}",
             "packages: " + ", ".join(f"{p} {_version(p)}" for p in _packages()),
             "command: " + " ".join(redact(sys.argv))]
    cfg = load()
    lines.append("settings: " + ", ".join(f"{k}={cfg.get(k)!r}" for k in
                                          ("role", "port", "ble", "channel", "scope", "route", "branch")))
    if _state["file"]:
        lines.append(f"log file: {_state['file']}")
    for line in lines:
        say("diag", line)


def redact(argv: list[str]) -> list[str]:
    """A command line with any --pin value hidden."""
    out, hide = [], False
    for a in argv:
        if hide:
            out.append("****")
            hide = False
        elif a == "--pin":
            out.append(a)
            hide = True
        elif a.startswith("--pin="):
            out.append("--pin=****")
        else:
            out.append(a)
    return out


# ---------------------------------------------------------------- for the rest of MOSS

def logger(area: str) -> logging.Logger:
    return logging.getLogger(f"moss.{area}")


def say(area: str, *parts) -> None:
    """One step, in words. Costs nothing when diagnostic mode is off."""
    if _state["on"]:
        logger(area).debug(" ".join(str(p) for p in parts))


def note(area: str, *parts) -> None:
    """Into the log file only: messages already on screen, or too many to show."""
    if _state["on"]:
        logger(area).debug(" ".join(str(p) for p in parts), extra={"screen": False})


def warn(area: str, *parts) -> None:
    if _state["on"]:
        logger(area).warning(" ".join(str(p) for p in parts))


def failed(area: str, what: str, exc: BaseException | None = None) -> None:
    """Something went wrong: say what, with the whole traceback."""
    if not _state["on"]:
        return
    if exc is None:
        exc = sys.exc_info()[1]
    if exc is None:
        logger(area).error(what)
    else:
        logger(area).error(f"{what}: {type(exc).__name__}: {exc}",
                           exc_info=(type(exc), exc, exc.__traceback__))


# ---------------------------------------------------------------- datagrams in words

def _spans(numbers: list[int]) -> str:
    """[3, 4, 5, 9] (0-based) -> '4-6, 10' (spores counted from 1)."""
    out, run = [], []
    for n in sorted(set(numbers)):
        if run and n == run[-1] + 1:
            run.append(n)
            continue
        if run:
            out.append(f"{run[0] + 1}" if len(run) == 1 else f"{run[0] + 1}-{run[-1] + 1}")
        run = [n]
    if run:
        out.append(f"{run[0] + 1}" if len(run) == 1 else f"{run[0] + 1}-{run[-1] + 1}")
    return ", ".join(out)


def describe(raw: bytes) -> str:
    """A MOSS datagram in words, without anything that's encrypted."""
    from . import protocol as P
    from . import seal as S
    if not raw:
        return "empty datagram"
    names = {P.MANIFEST: "MANIFEST", P.CHUNK: "CHUNK", P.NACK: "NACK", P.DONE: "DONE",
             P.REQUEST: "REQUEST", P.STATUS: "STATUS", P.ERROR: "ERROR",
             S.HELLO: "HELLO", S.WHOIS: "WHOIS", S.SREQUEST: "SREQUEST (sealed request)",
             S.SCAPSULE: "SCAPSULE (sealed description)", S.SERROR: "SERROR (sealed error)",
             S.SACCEPT: "SACCEPT (upload accepted)", S.SRESULT: "SRESULT (upload result)",
             P.UCHUNK: "UCHUNK (upload spore)", P.UNACK: "UNACK", P.PING: "PING", P.PONG: "PONG"}
    kind = raw[0]
    text = names.get(kind, f"unknown type {kind}")
    tid = P.peek_tid(raw)
    if tid is not None and kind not in (P.PING, P.PONG, S.HELLO):
        text += f" #{tid:04x}"
    try:
        if kind in (P.CHUNK, P.UCHUNK):
            _, index, body = P.parse_chunk(raw)
            text += f" spore {index + 1} ({len(body)} B)"
        elif kind in (P.NACK, P.UNACK):
            _, missing = P.parse_nack(raw)
            text += f" asks for {len(missing)} missing: {_spans(missing)}"
        elif kind == P.STATUS:
            _, state, value = P.parse_status(raw)
            text += {P.ST_QUEUED: f" in line (position {value})", P.ST_FETCHING: " finding it",
                     P.ST_SENDING: f" sending {value} spores"}.get(state, f" state {state}")
        elif kind == P.REQUEST:
            _, k, _query = P.parse_request(raw)
            text += f" ({P.KIND_NAMES.get(k, k)}, unencrypted)"
        elif kind == P.ERROR:
            _, message = P.parse_error(raw)
            text += f": {message}"
        elif kind == P.PING:
            pid, seq, flags = P.parse_ping(raw)
            text += f" run {pid:04x} #{seq}" + (" (direct only)" if flags & P.PING_ZERO_HOP else "")
        elif kind == P.PONG:
            d = P.parse_pong(raw)
            text += (f" run {d['pid']:04x} #{d['seq']} from {d['name'] or '?'}: vault heard "
                     f"SNR {d['snr']} RSSI {d['rssi']}")
        elif kind == S.HELLO:
            v = S.hello_version(raw)
            name = raw[129:].split(b"\x00")[0].decode("utf-8", errors="replace") if len(raw) > 129 else ""
            text += f" from {name or '?'}" + (f" (MOSS {v[0]}, protocol {v[1]})" if v else "")
    except Exception:
        text += " (couldn't be read)"
    return f"{text} · {len(raw)} B"


def signal(info: dict) -> str:
    """'SNR 7.25, RSSI -97, direct' from a transport's last_signal."""
    if not info:
        return ""
    parts = []
    if info.get("snr") is not None:
        parts.append(f"SNR {info['snr']}")
    if info.get("rssi") is not None:
        parts.append(f"RSSI {info['rssi']}")
    hops = info.get("hops")
    if hops is not None:
        parts.append("direct" if hops in (0, 255) else f"{hops} hop{'s' if hops != 1 else ''}")
    return ", ".join(parts)
