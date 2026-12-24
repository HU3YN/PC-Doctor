"""The Test center: tests started from the dashboard on this PC.

The portable PC Doctor window (launcher/PCDoctor-Tray.ps1) runs every test
itself, with a hidden window. It shares one folder with this server, given as
PCDOCTOR_BENCH_DIR:

- ``status.json``: what it is doing, rewritten every second while busy and
  every 5 seconds when idle. This module reads it, checks every field and
  passes on only what it understood (never the file as it is).
- ``requests/``: one small JSON file per "start" or "stop". This module writes
  them; the window reads and deletes them, and checks them again itself.

Nothing here leaves the PC: the folder is on this PC and only this server and
the window use it.
"""

from __future__ import annotations

import contextlib
import json
import math
import os
import re
import time
import uuid
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

# The window rewrites status.json every 5 s when idle, so 15 s without a new
# one means it is not running (or has hung).
FRESH_SECONDS = 15.0
MAX_STATUS_BYTES = 256 * 1024
# The window copies status.json over the old file while this server has it
# open (it cannot replace it then): a read can catch it half written or
# locked for a moment, so a bad read is tried again this long after.
READ_TRIES = 3
RETRY_SECONDS = 0.05
MAX_HISTORY = 10
MAX_STEPS = 5
MAX_TARGETS = 4

KINDS = ("check", "disk", "network", "cpu", "power", "memory", "workup", "monitor")
PROGRESS_KINDS = ("check", "disk", "network", "memory", "cpu")
JOB_STATES = ("waiting_for_admin", "running", "uploading", "done", "failed", "stopped")
ACTIVE_STATES = ("waiting_for_admin", "running", "uploading")
STEP_IDS = ("check", "disk", "network", "cpu", "memory")
STEP_STATES = ("pending", "running", "passed", "failed", "skipped")
HISTORY_STATES = ("done", "failed", "stopped")
OUTCOMES = ("ok", "stopped", "error")
CHECK_STEPS = ("specs", "safety", "startup", "events", "disks", "upload")
DISK_TESTS = (
    "seq_read",
    "seq_write",
    "rand_read_qd1",
    "rand_write_qd1",
    "rand_read_qd32",
    "rand_write_qd32",
    "prepare",
)
NETWORK_TARGETS = ("router", "1.1.1.1", "8.8.8.8")
CPU_LOADS = ("vector", "vector4", "scalar")

_ID = re.compile(r"[A-Za-z0-9-]{1,64}")
_RUN_ID = re.compile(r"[A-Za-z0-9_-]{1,64}")
_RUN_URL = re.compile(r"/runs/[A-Za-z0-9_-]{1,64}")
_VERSION = re.compile(r"[0-9]{1,5}(\.[0-9]{1,5}){0,3}(-[A-Za-z0-9.]{1,20})?")
_ZIP = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.zip")
_PATTERN = re.compile(r"[A-Za-z0-9 _.-]{1,32}")
_ISO = re.compile(r"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d{1,7}))?(Z|[+-]\d{2}:\d{2})?")
# Control characters, lone surrogates and the Unicode direction overrides.
_CONTROL = re.compile(r"[\x00-\x1f\x7f-\x9f\ud800-\udfff\u202a-\u202e\u2066-\u2069]")
# A Windows path (C:\..., \\server\...) or a Unix one with two parts or more:
# it could hold the Windows user name. Messages are for the technician, who
# does not need the path; the window's own log keeps it.
_PATH = re.compile(r"(?:[A-Za-z]:[\\/]|\\\\|/(?:home|Users|root|tmp)/)[^\s\"'<>|]*")


# --- Reading status.json -------------------------------------------------


def _text(value: Any, limit: int) -> str | None:
    """Plain text for the page: no control characters, no paths, one line,
    at most ``limit`` characters. Anything that is not a string is None."""
    if not isinstance(value, str):
        return None
    cleaned = _PATH.sub("[folder]", _CONTROL.sub(" ", value))
    cleaned = " ".join(cleaned.split())
    if len(cleaned) > limit:
        cleaned = cleaned[: limit - 3].rstrip() + "..."
    return cleaned or None


def _match(value: Any, pattern: re.Pattern[str]) -> str | None:
    return value if isinstance(value, str) and pattern.fullmatch(value) else None


def _choice(value: Any, choices: tuple[str, ...]) -> str | None:
    return value if isinstance(value, str) and value in choices else None


def _number(value: Any, low: float = 0.0, high: float = 1e9) -> int | float | None:
    """A finite number in range, or None. True and False are not numbers here."""
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    if isinstance(value, float):
        if not math.isfinite(value):
            return None
        value = round(value, 3)
    return value if low <= value <= high else None


def _whole(value: Any, low: int = 0, high: int = 10**9) -> int | None:
    number = _number(value, low, high)
    if number is None:
        return None
    if isinstance(number, float):
        if not number.is_integer():
            return None
        number = int(number)
    return number


def _bool(value: Any) -> bool | None:
    return value if isinstance(value, bool) else None


def _time(value: Any) -> str | None:
    """An ISO 8601 time, given back in UTC as 2026-12-20T10:00:00Z."""
    moment = _parse_time(value)
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ") if moment else None


def _parse_time(value: Any) -> datetime | None:
    found = _ISO.fullmatch(value) if isinstance(value, str) else None
    if found is None:
        return None
    base, fraction, zone = found.group(1), found.group(2), found.group(3)
    # .NET writes 7 digits of fractions; Python takes up to 6.
    text = base + (f".{fraction[:6].ljust(6, '0')}" if fraction else "")
    text += "+00:00" if zone in (None, "Z") else zone
    try:
        moment = datetime.fromisoformat(text)
    except ValueError:
        return None
    return moment.astimezone(UTC)


def _live(kind: str, live: Any) -> dict[str, Any] | None:
    """Only the numbers (and fixed words) the Test center shows for this kind."""
    if not isinstance(live, dict):
        return None
    if kind == "check":
        return {"step": _choice(live.get("step"), CHECK_STEPS)}
    if kind == "disk":
        return {
            "test": _choice(live.get("test"), DISK_TESTS),
            "mb_s": _number(live.get("mb_s"), high=1e6),
            "iops": _number(live.get("iops"), high=1e8),
            "errors": _whole(live.get("errors")),
        }
    if kind == "network":
        targets = []
        raw = live.get("targets")
        for target in raw[:MAX_TARGETS] if isinstance(raw, list) else []:
            if not isinstance(target, dict):
                continue
            name = _choice(target.get("name"), NETWORK_TARGETS)
            if name is None:
                continue
            targets.append(
                {
                    "name": name,
                    "last_ms": _number(target.get("last_ms"), high=600_000),
                    "loss_pct": _number(target.get("loss_pct"), high=100),
                    "median_ms": _number(target.get("median_ms"), high=600_000),
                }
            )
        return {
            "targets": targets,
            "wifi_signal_pct": _number(live.get("wifi_signal_pct"), high=100),
        }
    if kind == "memory":
        return {
            "pass": _whole(live.get("pass"), high=100_000),
            "passes_min": _whole(live.get("passes_min"), high=100_000),
            "pattern": _match(live.get("pattern"), _PATTERN),
            "gb_s": _number(live.get("gb_s"), high=10_000),
            "gb_tested": _number(live.get("gb_tested"), high=1e7),
            "errors": _whole(live.get("errors")),
        }
    return {  # cpu (CPU load, Power and Monitor)
        "threads": _whole(live.get("threads"), high=4096),
        "units_per_s": _number(live.get("units_per_s"), high=1e15),
        "errors": _whole(live.get("errors")),
        "cpu_temp_c": _number(live.get("cpu_temp_c"), low=-50, high=150),
        "cpu_power_w": _number(live.get("cpu_power_w"), high=2000),
        "cpu_clock_mhz": _number(live.get("cpu_clock_mhz"), high=20_000),
        "load": _choice(live.get("load"), CPU_LOADS),
    }


def clean_progress(progress: Any) -> dict[str, Any] | None:
    """A collector's progress file (bench contract section 1), checked."""
    if not isinstance(progress, dict) or progress.get("v") != 1:
        return None
    kind = _choice(progress.get("kind"), PROGRESS_KINDS)
    if kind is None:
        return None
    done = progress.get("done") is True
    return {
        "v": 1,
        "kind": kind,
        "phase": _text(progress.get("phase"), 80),
        "percent": _number(progress.get("percent"), high=100),
        "elapsed_s": _whole(progress.get("elapsed_s"), high=7 * 24 * 3600) or 0,
        "remaining_s": _whole(progress.get("remaining_s"), high=7 * 24 * 3600),
        "live": _live(kind, progress.get("live")),
        "done": done,
        "outcome": _choice(progress.get("outcome"), OUTCOMES) if done else None,
        "message": _text(progress.get("message"), 300) if done else None,
        "zip": _match(progress.get("zip"), _ZIP) if done else None,
    }


def _run_link(item: dict[str, Any]) -> tuple[str | None, str | None]:
    run_id = _match(item.get("run_id"), _RUN_ID)
    run_url = _match(item.get("run_url"), _RUN_URL)
    if run_url is None and run_id is not None:
        run_url = f"/runs/{run_id}"
    return run_id, run_url


def _steps(raw: Any) -> list[dict[str, Any]] | None:
    if not isinstance(raw, list):
        return None
    steps = []
    seen: set[str] = set()
    for step in raw[: MAX_STEPS * 4]:
        if len(steps) == MAX_STEPS:
            break
        if not isinstance(step, dict):
            continue
        step_id = _choice(step.get("id"), STEP_IDS)
        if step_id is None or step_id in seen:
            continue
        seen.add(step_id)
        steps.append(
            {
                "id": step_id,
                "label": _text(step.get("label"), 80) or step_id,
                "state": _choice(step.get("state"), STEP_STATES) or "pending",
                "run_id": _match(step.get("run_id"), _RUN_ID),
                "progress": clean_progress(step.get("progress")),
            }
        )
    return steps


def _job(raw: Any) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    job_id = _match(raw.get("id"), _ID)
    kind = _choice(raw.get("kind"), KINDS)
    state = _choice(raw.get("state"), JOB_STATES)
    if job_id is None or kind is None or state is None:
        return None
    run_id, run_url = _run_link(raw)
    return {
        "id": job_id,
        "kind": kind,
        "label": _text(raw.get("label"), 80) or kind,
        "started_at": _time(raw.get("started_at")),
        "state": state,
        "progress": clean_progress(raw.get("progress")),
        "run_id": run_id,
        "run_url": run_url,
        "error": _text(raw.get("error"), 300),
        "steps": _steps(raw.get("steps")) if kind == "workup" else None,
    }


def _history(raw: Any) -> list[dict[str, Any]]:
    items = []
    for item in raw[:MAX_HISTORY] if isinstance(raw, list) else []:
        if not isinstance(item, dict):
            continue
        job_id = _match(item.get("id"), _ID)
        kind = _choice(item.get("kind"), KINDS)
        state = _choice(item.get("state"), HISTORY_STATES)
        if job_id is None or kind is None or state is None:
            continue
        run_id, run_url = _run_link(item)
        items.append(
            {
                "id": job_id,
                "kind": kind,
                "label": _text(item.get("label"), 80) or kind,
                "finished_at": _time(item.get("finished_at")),
                "state": state,
                "run_id": run_id,
                "run_url": run_url,
            }
        )
    return items


def clean_status(raw: Any) -> dict[str, Any] | None:
    """status.json (bench contract section 2), checked field by field. None
    when it is not a status file at all."""
    if not isinstance(raw, dict) or raw.get("v") != 1:
        return None
    updated = _time(raw.get("updated_at"))
    busy = _bool(raw.get("busy"))
    if updated is None or busy is None:
        return None
    job = _job(raw.get("job"))
    if job is not None and job["state"] in ACTIVE_STATES:
        busy = True
    return {
        "v": 1,
        "updated_at": updated,
        "app_version": _match(raw.get("app_version"), _VERSION),
        "busy": busy,
        "job": job,
        "history": _history(raw.get("history")),
    }


def _refuse_constant(name: str) -> Any:
    raise ValueError(f"{name} is not a number")


def bench_folder(configured: Path | None) -> Path | None:
    """The shared folder, when it is set, absolute and a real folder."""
    if configured is None or not str(configured) or not configured.is_absolute():
        return None
    try:
        if configured.is_symlink() or not configured.is_dir():
            return None
    except OSError:
        return None
    return configured


def read_status(folder: Path | None, now: datetime | None = None) -> dict[str, Any] | None:
    """The window's status, checked, or None when the folder is not set, the
    file is missing, unreadable, too large, not valid, or older than
    FRESH_SECONDS (the window is not running)."""
    folder = bench_folder(folder)
    if folder is None:
        return None
    path = folder / "status.json"
    raw: Any = None
    for attempt in range(READ_TRIES):
        if attempt:
            time.sleep(RETRY_SECONDS)
        try:
            if path.is_symlink() or not path.is_file():
                return None
            with path.open("rb") as handle:
                data = handle.read(MAX_STATUS_BYTES + 1)
        except OSError:
            continue
        if len(data) > MAX_STATUS_BYTES:
            return None
        try:
            raw = json.loads(data.decode("utf-8-sig"), parse_constant=_refuse_constant)
        except (UnicodeDecodeError, ValueError, RecursionError):
            raw = None
            continue
        break
    status = clean_status(raw)
    if status is None:
        return None
    moment = _parse_time(status["updated_at"])
    age = ((now or datetime.now(UTC)) - moment).total_seconds() if moment else math.inf
    if not -FRESH_SECONDS <= age <= FRESH_SECONDS:
        return None
    return status


# --- Writing requests ----------------------------------------------------


class NotRunning(Exception):
    """The window is not there to read the request."""


def write_request(folder: Path | None, request: dict[str, Any]) -> str:
    """Write one request file into requests/ and return its id.

    The file is first written under a name the window does not read
    (``.<id>.tmp``, created new: an existing file or link there is an error,
    never followed), readable and writable by this user only, then linked to
    ``<id>.json``, which also fails if that name exists, so a request is
    never half-written when the window sees it and never replaces another
    file."""
    folder = bench_folder(folder)
    if folder is None:
        raise NotRunning
    requests = folder / "requests"
    try:
        if requests.is_symlink() or not requests.is_dir():
            raise NotRunning
    except OSError as error:
        raise NotRunning from error
    request_id = str(uuid.uuid4())
    body = json.dumps(
        {"v": 1, "id": request_id, **request}, ensure_ascii=True, allow_nan=False
    ).encode("ascii")
    temporary = requests / f".{request_id}.tmp"
    final = requests / f"{request_id}.json"
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
    flags |= getattr(os, "O_NOFOLLOW", 0)
    descriptor = os.open(temporary, flags, 0o600)
    try:
        try:
            os.write(descriptor, body)
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
        try:
            os.link(temporary, final)
        except FileExistsError:
            raise
        except OSError:
            if os.name != "nt":
                raise
            os.rename(temporary, final)  # on Windows this never replaces a file
    finally:
        with contextlib.suppress(FileNotFoundError):
            temporary.unlink()
    return request_id


def now_iso() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
