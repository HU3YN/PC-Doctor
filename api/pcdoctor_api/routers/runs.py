"""Runs: upload, list, read, re-analyse, delete, and revoke private links."""

from __future__ import annotations

import asyncio
import json
import math
import re
import time
import zipfile
from pathlib import PurePosixPath
from typing import Annotated, Any

from fastapi import (
    APIRouter,
    BackgroundTasks,
    Depends,
    File,
    Form,
    HTTPException,
    Query,
    Request,
    Response,
    UploadFile,
)
from fastapi.responses import FileResponse
from pcdoctor_analysis import RULES_VERSION
from pcdoctor_analysis.rules import startup as startup_rules
from sqlalchemy import delete, func, or_, select
from sqlalchemy.orm import Session, selectinload
from starlette.concurrency import run_in_threadpool

from ..config import Settings, get_settings
from ..db import get_db
from ..deps import MAX_DB_INT, ClientKey, DbId, Master, MaybeAccount, SignedIn
from ..models import Run, ShareKey, WorkLogEntry
from ..schemas import (
    FindingOut,
    RunDetail,
    RunList,
    RunPatch,
    RunSummary,
    RunUploaded,
    SimilarCase,
    WorkLogBrief,
)
from ..services import auth as auth_service
from ..services import compare as compare_service
from ..services import eventlog, notify
from ..services import ingest as ingest_service
from ..services import verdict as verdict_service
from ..services.similarity import Query as SimilarityQuery
from ..services.similarity import find_similar

router = APIRouter(prefix="/api/runs", tags=["runs"])

Db = Annotated[Session, Depends(get_db)]
Config = Annotated[Settings, Depends(get_settings)]

# A session id the launcher makes up for one work-up ([guid]::NewGuid()):
# a lowercase GUID and nothing else, so no fixed or guessable value (16
# dashes, a word) can join everyone who sends it into one work-up. Empty is
# allowed: a run sent on its own has none.
SESSION_PATTERN = r"^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})?$"


def get_run(db: Session, run_id: str) -> Run:
    run = db.get(Run, run_id, options=[selectinload(Run.findings)])
    if run is None:
        raise HTTPException(status_code=404, detail="Run not found.")
    return run


async def read_limited(upload: UploadFile, limit_bytes: int) -> bytes:
    """Read an upload in one piece, refusing it before reading if it is over
    the limit. The form parser has already spooled the file to disk; reading
    it in chunks and joining them held it in memory twice."""

    def read() -> bytes | None:
        handle = upload.file
        handle.seek(0, 2)
        size = handle.tell()
        handle.seek(0)
        return None if size > limit_bytes else handle.read()

    data = await run_in_threadpool(read)
    if data is None:
        raise HTTPException(
            status_code=413,
            detail=f"The file is larger than the {limit_bytes // (1024 * 1024)} MB limit.",
        )
    return data


# One run upload is read and analysed at a time in this process. Uploads
# that wait here keep their file on disk (the form parser spooled it there);
# reading each into memory first took the API to 903 MB with three 105 MB
# runs sent at once, over the 768 MB pod limit (2026-12-10). The analysis has
# its own lock in services/ingest.py for the worker and re-analysis.
_ONE_UPLOAD_AT_A_TIME = asyncio.Semaphore(1)


def similarity_query_for(run: Run) -> SimilarityQuery:
    """What to look for in the work log, given what this run found."""
    problems = [f for f in run.findings if f.severity in ("critical", "warning")]
    codes: list[str] = []
    for finding in problems:
        codes.extend(finding.error_codes or [])
    # Codes, fault kinds and parts only: the wording of a finding's title is
    # ours, not the technician's, so matching on it would be noise.
    return SimilarityQuery(
        codes=codes,
        categories=sorted({f.category for f in problems}),
        parts=[p for p in (run.cpu, run.gpu) if p],
    )


_FACT_FILE_LIMIT = 1024 * 1024
_DISPLAY_KEYS = (
    "adapter",
    "resolution",
    "refresh_hz",
    "max_refresh_hz_at_resolution",
    "max_refresh_hz",
    "monitor",
    "monitor_max_refresh_hz",
)
_OVERHEAD_PROCESSES = ("collector", "presentmon", "temperature_reader")
_OVERHEAD_KEYS = ("cpu_seconds", "avg_core_pct", "avg_total_pct", "peak_working_set_mb")


_FACT_STRING_LIMIT = 200
_OTHER_PROGRAMS_LIMIT = 20
_BATTERY_KEYS = (
    "error",
    "report_time",
    "design_capacity_mwh",
    "full_charge_capacity_mwh",
    "cycle_count",
    "chemistry",
    "capacity_history_periods",
)
_BATTERY_ENTRY_KEYS = (
    "model",
    "manufacturer",
    "chemistry",
    "design_capacity_mwh",
    "full_charge_capacity_mwh",
    "cycle_count",
)
_BATTERY_PERIOD_KEYS = ("start", "end", "design_capacity_mwh", "full_charge_capacity_mwh")
_BATTERY_ESTIMATE_KEYS = (
    "active_seconds_full_charge",
    "active_seconds_design",
    "standby_seconds_full_charge",
    "standby_seconds_design",
    "period_end",
)
_BATTERY_USAGE_KEYS = (
    "entries",
    "on_battery",
    "on_ac",
    "active",
    "active_on_battery",
    "sleep",
    "other",
    "first_day",
    "last_day",
)


def _scalar(value: Any) -> Any:
    """A plain value from an uploaded file: strings are cut to 200 characters
    and NaN/Infinity (which Python's JSON reader accepts) become null."""
    if isinstance(value, str):
        return value[:_FACT_STRING_LIMIT]
    if isinstance(value, float):
        return value if math.isfinite(value) else None
    return value if isinstance(value, (int, bool)) else None


def _subset(source: Any, keys: tuple[str, ...]) -> dict[str, Any]:
    source = source if isinstance(source, dict) else {}
    return {k: _scalar(source.get(k)) for k in keys}


def _zip_json(archive: zipfile.ZipFile, wanted: str) -> dict[str, Any]:
    for info in archive.infolist():
        path = PurePosixPath(info.filename.replace("\\", "/"))
        if info.is_dir() or path.name.lower() != wanted or len(path.parts) > 2:
            continue
        if info.file_size > _FACT_FILE_LIMIT:
            return {}
        try:
            body = json.loads(archive.read(info))
        except (ValueError, zipfile.BadZipFile, RuntimeError):
            return {}
        return body if isinstance(body, dict) else {}
    return {}


def _battery_facts(report: dict[str, Any]) -> dict[str, Any]:
    """specs.json battery_report (collector 1.0.9), field by field: the run
    page's Battery section. At most 4 batteries and 13 history periods."""
    body = _subset(report, _BATTERY_KEYS)
    batteries = report.get("batteries")
    body["batteries"] = (
        [_subset(b, _BATTERY_ENTRY_KEYS) for b in batteries[:4] if isinstance(b, dict)]
        if isinstance(batteries, list)
        else []
    )
    history = report.get("capacity_history")
    periods = [
        _subset(p, _BATTERY_PERIOD_KEYS)
        for p in (history[-12:] if isinstance(history, list) else [])
        if isinstance(p, dict)
    ]
    first = report.get("capacity_history_first")
    body["capacity_history_first"] = (
        _subset(first, _BATTERY_PERIOD_KEYS) if isinstance(first, dict) else None
    )
    body["capacity_history"] = periods
    for key in ("life_estimate", "life_estimate_since_install"):
        part = report.get(key)
        body[key] = _subset(part, _BATTERY_ESTIMATE_KEYS) if isinstance(part, dict) else None
    usage = report.get("recent_usage")
    body["recent_usage"] = _subset(usage, _BATTERY_USAGE_KEYS) if isinstance(usage, dict) else None
    return body


_DISK_TEST_TEXT_KEYS = (
    "drive_letter",
    "media_type",
    "bus_type",
    "disk_name",
    "file_system",
    "stop_reason",
)
_DISK_TEST_NUMBER_KEYS = ("file_bytes", "seconds_per_test", "prepare_mb_per_s", "verify_errors")
_DISK_TEST_NAMES = (
    "seq_read",
    "seq_write",
    "rand_read_qd1",
    "rand_write_qd1",
    "rand_read_qd32",
    "rand_write_qd32",
)
_DISK_RESULT_KEYS = (
    "block_bytes",
    "queue_depth",
    "seconds",
    "mb_per_s",
    "iops",
    "latency_median_ms",
    "latency_p99_ms",
)
_DISK_HEALTH_NUMBER_KEYS = (
    "temperature_c",
    "wear_pct",
    "read_errors_uncorrected",
    "write_errors_uncorrected",
    "power_on_hours",
)
# Larger numbers lose digits in JavaScript (and 1e400 becomes Infinity).
_DISK_NUMBER_LIMIT = 2**53


def _disk_number(value: Any) -> int | float | None:
    """A disk test count, size, speed or time: a finite number from 0 up, or
    null (text, a boolean, a negative or a huge value from a damaged or
    hostile zip would show as NaN, a negative speed or Infinity)."""
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    if isinstance(value, float) and not math.isfinite(value):
        return None
    return value if 0 <= value <= _DISK_NUMBER_LIMIT else None


def _disk_numbers(source: dict[str, Any], keys: tuple[str, ...]) -> dict[str, Any]:
    return {k: _disk_number(source.get(k)) for k in keys}


def _disk_flag(value: Any) -> bool | None:
    return value if isinstance(value, bool) else None


def _disk_text(value: Any) -> str | None:
    return _scalar(value) if isinstance(value, str) else None


# The words the collector writes for a drive's BitLocker state
# (ConvertTo-PCDoctorBitLockerDrive); anything else reaches the page as null.
_BITLOCKER_PROTECTION = frozenset({"on", "off", "suspended", "locked"})
_BITLOCKER_CONVERSION = frozenset(
    {
        "decrypted",
        "encrypted",
        "encrypting",
        "decrypting",
        "encryption_paused",
        "decryption_paused",
    }
)


def _disk_bitlocker(state: Any) -> dict[str, Any] | None:
    """The tested drive's BitLocker state at the start or end of the disk
    test (``bitlocker_start`` / ``bitlocker_end``), or null."""
    if not isinstance(state, dict):
        return None
    protection, conversion = state.get("protection"), state.get("conversion")
    percent = _disk_number(state.get("percent_encrypted"))
    return {
        "protection": protection if protection in _BITLOCKER_PROTECTION else None,
        "conversion": conversion if conversion in _BITLOCKER_CONVERSION else None,
        "percent_encrypted": percent if percent is not None and percent <= 100 else None,
    }


def _disk_test_facts(test: dict[str, Any]) -> dict[str, Any]:
    """The disk test's numbers for the run page (manifest ``disk_test``)."""
    body: dict[str, Any] = {k: _disk_text(test.get(k)) for k in _DISK_TEST_TEXT_KEYS}
    body.update(_disk_numbers(test, _DISK_TEST_NUMBER_KEYS))
    body["cleaned_up"] = _disk_flag(test.get("cleaned_up"))
    for key in ("bitlocker_start", "bitlocker_end"):
        body[key] = _disk_bitlocker(test.get(key))
    results = test.get("results")
    results = results if isinstance(results, dict) else {}
    body["results"] = {
        name: _disk_numbers(results[name], _DISK_RESULT_KEYS)
        | {"completed": _disk_flag(results[name].get("completed"))}
        for name in _DISK_TEST_NAMES
        if isinstance(results.get(name), dict)
    }
    error = test.get("io_error")
    if isinstance(error, dict):
        body["io_error"] = {
            "test": _disk_text(error.get("test")),
            "code": _disk_number(error.get("code")),
            "message": _disk_text(error.get("message")),
        }
    else:
        body["io_error"] = None
    health = test.get("health")
    if isinstance(health, dict):
        body["health"] = {
            "health_status": _disk_text(health.get("health_status")),
            **_disk_numbers(health, _DISK_HEALTH_NUMBER_KEYS),
        }
    else:
        body["health"] = None
    return body


def capture_facts(path: Any) -> dict[str, Any]:
    """The few optional facts the run page shows beside the diagnosis: the
    screens, what the collector cost, the temperature driver, the load at the
    start, where the sensors came from, which program's frames were kept
    (with the names of the other drawing programs, collector 1.0.1 and
    later), the laptop battery report, and the disk test's and network
    test's numbers (collector 1.0.9). Read from the stored zip, field by
    field, so nothing else (and nothing identifying) leaves the server. Runs
    from older collectors lack them, and a missing or damaged file gives {}."""
    try:
        with zipfile.ZipFile(path) as archive:
            manifest = _zip_json(archive, "manifest.json")
            specs = _zip_json(archive, "specs.json")
    except (OSError, zipfile.BadZipFile):
        return {}
    facts: dict[str, Any] = {}
    displays = specs.get("displays")
    if isinstance(displays, list):
        facts["displays"] = [
            _subset(d, _DISPLAY_KEYS) for d in displays[:16] if isinstance(d, dict)
        ]
    report = specs.get("battery_report")
    if isinstance(report, dict):
        facts["battery"] = _battery_facts(report)
    safety = safety_facts(specs.get("safety"))
    if safety:
        facts["safety"] = safety
    capture = manifest.get("capture")
    capture = capture if isinstance(capture, dict) else {}
    overhead = capture.get("overhead")
    if isinstance(overhead, dict):
        body = _subset(overhead, ("seconds", "logical_processors", "total_avg_total_pct"))
        for name in _OVERHEAD_PROCESSES:
            part = overhead.get(name)
            body[name] = _subset(part, _OVERHEAD_KEYS) if isinstance(part, dict) else None
        facts["overhead"] = body
    driver = capture.get("temperature_driver")
    if isinstance(driver, dict):
        facts["temperature_driver"] = _subset(
            driver,
            ("name", "version", "already_installed", "asked", "installed_by_collector")
            + ("removed", "files_fetched"),
        )
    load = capture.get("load_at_start")
    if isinstance(load, dict):
        body = _subset(
            load,
            ("busy", "gpu_load_pct", "cpu_load_pct", "waited_seconds")
            + ("drawing_process", "drawing_3d_pct", "game_in_front"),
        )
        # Older collectors recorded whatever program was drawing; keep the name
        # only when it is the program being captured.
        target = capture.get("target_process")
        drawing = body["drawing_process"]
        if not (
            isinstance(drawing, str)
            and isinstance(target, str)
            and drawing.casefold() == target.casefold()
        ):
            body["drawing_process"] = None
        facts["load_at_start"] = body
    presentmon = capture.get("presentmon")
    if isinstance(presentmon, dict) and presentmon.get("used") is True:
        # Which program's frames were kept, and (collector 1.0.1 and later) the
        # programs whose frames were removed, so a wrong pick shows.
        body = _subset(
            presentmon, ("frames", "gpu_busy_seconds", "other_processes_removed", "picked_by")
        )
        louder = presentmon.get("more_frames_elsewhere")
        body["more_frames_elsewhere"] = (
            _subset(louder, ("name", "frames")) if isinstance(louder, dict) else None
        )
        target = capture.get("target_process")
        body["program"] = _scalar(target) if isinstance(target, str) else None
        others = presentmon.get("other_programs")
        body["other_programs"] = (
            [
                _subset(o, ("name", "frames", "gpu_busy_seconds"))
                for o in others[:_OTHER_PROGRAMS_LIMIT]
                if isinstance(o, dict)
            ]
            if isinstance(others, list)
            else None
        )
        facts["frames_from"] = body
    sensors = capture.get("sensors")
    if isinstance(sensors, dict) and isinstance(sensors.get("source"), str):
        facts["sensors_source"] = sensors["source"][:60]
    disk_test = manifest.get("disk_test")
    if isinstance(disk_test, dict):
        facts["disk_test"] = _disk_test_facts(disk_test)
    network = network_test_facts(manifest.get("network_test"))
    if network:
        facts["network_test"] = network
    startup = startup_facts(specs.get("startup"))
    if startup:
        facts["startup"] = startup
    return facts


_STARTUP_ITEMS_LIMIT = 150
_STARTUP_TOP_LIMIT = 20


def _typed(value: Any, kind: str) -> Any:
    """A value of the expected kind ("text", "flag", "int", "number" not below
    zero), else None."""
    value = _scalar(value)
    if kind == "text":
        return value if isinstance(value, str) else None
    if kind == "flag":
        return value if isinstance(value, bool) else None
    # Counts, shares and sizes: a negative or absurdly large one is a misread
    # (JavaScript would read 1e400 as Infinity).
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    if not 0 <= value <= 1e15:
        return None
    if kind == "int":
        return value if isinstance(value, int) or float(value).is_integer() else None
    return value


def startup_facts(startup: Any) -> dict[str, Any]:
    """specs.json ``startup`` (collector PCDoctorStartup.psm1): what starts
    with Windows and the busiest programs at the time of the check, field by
    field and type by type, with why each item is worth a look (the same
    words as the os.* startup rules). File names only: the collector keeps no
    folder, and nothing else could get through here."""
    if not isinstance(startup, dict):
        return {}
    entries = startup.get("items")
    items = []
    for entry in entries[:_STARTUP_ITEMS_LIMIT] if isinstance(entries, list) else []:
        parsed = startup_rules.item_from(entry)
        if parsed is None:
            continue
        items.append(
            {
                "name": _typed(parsed.name, "text"),
                "source": parsed.source,
                "scope": entry["scope"]
                if _typed(entry.get("scope"), "text") in ("machine", "user")
                else None,
                "enabled": parsed.enabled,
                "file": _typed(parsed.file, "text"),
                "folder": parsed.folder,
                "found": parsed.found,
                "publisher": parsed.publisher,
                "signature": parsed.signature,
                "microsoft": parsed.microsoft,
                "look": startup_rules.look_reasons(parsed),
            }
        )
    processes = startup.get("processes")
    body: dict[str, Any] | None = None
    if isinstance(processes, dict):
        top = processes.get("top")
        body = {
            "sample_seconds": _typed(processes.get("sample_seconds"), "number"),
            "logical_processors": _typed(processes.get("logical_processors"), "int"),
            "process_count": _typed(processes.get("process_count"), "int"),
            "top": [
                {
                    "name": _typed(p.get("name"), "text"),
                    "instances": _typed(p.get("instances"), "int"),
                    "cpu_pct": _typed(p.get("cpu_pct"), "number"),
                    "memory_mb": _typed(p.get("memory_mb"), "number"),
                }
                for p in (top[:_STARTUP_TOP_LIMIT] if isinstance(top, list) else [])
                if isinstance(p, dict) and isinstance(p.get("name"), str) and p["name"].strip()
            ],
        }
    return {
        "error": _typed(startup.get("error"), "text"),
        "items_total": _typed(startup.get("items_total"), "int"),
        "truncated": _typed(startup.get("truncated"), "flag"),
        "items": items,
        "processes": body,
    }


_NETWORK_TARGET_KEYS = (
    "name",
    "kind",
    "sent",
    "lost",
    "loss_pct",
    "min_ms",
    "median_ms",
    "p95_ms",
    "max_ms",
    "jitter_ms",
    "loss_bursts",
    "longest_loss_burst",
)
_NETWORK_DNS_KEYS = ("name", "server", "lookups", "failed", "min_ms", "median_ms", "max_ms")
_NETWORK_ADAPTER_KEYS = (
    "kind",
    "description",
    "link_speed_mbps",
    "driver_version",
    "driver_date",
    "driver_provider",
)
_NETWORK_WIFI_KEYS = (
    "read",
    "not_read_reason",
    "language",
    "signal_pct",
    "signal_pct_min",
    "signal_pct_avg",
    "rssi_dbm",
    "rssi_dbm_min",
    "band",
    "channel",
    "radio_type",
    "receive_rate_mbps",
    "transmit_rate_mbps",
    "roams",
    "samples_not_connected",
)


# The network facts' text and yes/no fields; every other one is a number.
# A value of the wrong type (a string where a number belongs, say) becomes
# null, so the run page never shows "NaN" for a hand-made zip.
_NETWORK_TEXT_KEYS = frozenset(
    ("name", "kind", "server", "description", "driver_version", "driver_date")
    + ("driver_provider", "not_read_reason", "language", "band", "radio_type")
)
_NETWORK_FLAG_KEYS = frozenset(("read", "stopped_early", "gateway_found"))


def _network_subset(source: Any, keys: tuple[str, ...]) -> dict[str, Any]:
    body = _subset(source, keys)
    for key, value in body.items():
        if key in _NETWORK_TEXT_KEYS:
            ok = isinstance(value, str)
        elif key in _NETWORK_FLAG_KEYS:
            ok = isinstance(value, bool)
        else:
            ok = isinstance(value, int | float) and not isinstance(value, bool)
        if not ok:
            body[key] = None
    return body


def network_test_facts(test: Any) -> dict[str, Any]:
    """The network test's numbers for the run page (collector
    Test-PCDoctorNetwork.ps1): per target loss and times, the DNS times, the
    adapter and the Wi-Fi facts. Field by field, like the rest: the run
    holds no SSID, BSSID or address, and none could get through here."""
    if not isinstance(test, dict):
        return {}
    targets = test.get("targets")
    wifi = test.get("wifi")
    return {
        **_network_subset(test, ("seconds", "stopped_early", "gateway_found")),
        "targets": [
            _network_subset(t, _NETWORK_TARGET_KEYS) for t in targets[:8] if isinstance(t, dict)
        ]
        if isinstance(targets, list)
        else [],
        "dns": _network_subset(test.get("dns"), _NETWORK_DNS_KEYS)
        if isinstance(test.get("dns"), dict)
        else None,
        "adapter": _network_subset(test.get("adapter"), _NETWORK_ADAPTER_KEYS)
        if isinstance(test.get("adapter"), dict)
        else None,
        "wifi": _network_subset(wifi, _NETWORK_WIFI_KEYS) if isinstance(wifi, dict) else None,
    }


# specs.json "safety" (collector 1.0.9): what to know before working on the
# PC. Each value is checked for type and for the words the collector writes;
# anything else becomes null, so a hand-made zip can neither show junk nor
# smuggle text (a recovery key, say) onto the page.
_PROTECTION_WORDS = frozenset(("on", "off", "suspended", "locked"))
_CONVERSION_WORDS = frozenset(
    ("decrypted", "encrypted", "encrypting", "decrypting")
    + ("encryption_paused", "decryption_paused")
)
_ACTIVATION_WORDS = frozenset(("licensed", "unlicensed", "grace", "notification", "non_genuine"))
_DRIVE_LETTER = re.compile(r"[A-Za-z]:")
_EDITION = re.compile(r"[A-Za-z][A-Za-z0-9]{0,39}")
_TPM_VERSIONS = frozenset(("1.2", "2.0"))


def _flag(value: Any) -> bool | None:
    return value if isinstance(value, bool) else None


def _word(value: Any, words: frozenset[str]) -> str | None:
    return value if isinstance(value, str) and value in words else None


def _letter(value: Any) -> str | None:
    if isinstance(value, str) and _DRIVE_LETTER.fullmatch(value):
        return value.upper()
    return None


def _count(value: Any, limit: float = _DISK_NUMBER_LIMIT) -> int | float | None:
    number = _disk_number(value)
    return number if number is not None and number <= limit else None


def safety_facts(safety: Any) -> dict[str, Any]:
    """The repair safety facts for the run page's "Before you start" box:
    BitLocker per drive, TPM, Secure Boot, firmware, activation, System
    Restore and free space on the Windows drive. {} when the run has none."""
    if not isinstance(safety, dict):
        return {}
    body: dict[str, Any] = {"elevated": _flag(safety.get("elevated"))}
    bitlocker = safety.get("bitlocker")
    if isinstance(bitlocker, dict) and isinstance(bitlocker.get("drives"), list):
        drives = []
        for entry in bitlocker["drives"][:26]:
            letter = _letter(entry.get("drive")) if isinstance(entry, dict) else None
            if letter is None:
                continue
            drives.append(
                {
                    "drive": letter,
                    "system": _flag(entry.get("system")),
                    "encrypted": _flag(entry.get("encrypted")),
                    "protection": _word(entry.get("protection"), _PROTECTION_WORDS),
                    "conversion": _word(entry.get("conversion"), _CONVERSION_WORDS),
                    "percent_encrypted": _count(entry.get("percent_encrypted"), 100),
                }
            )
        body["bitlocker"] = {
            "source": _word(bitlocker.get("source"), frozenset(("wmi", "shell"))),
            "drives": drives,
        }
    else:
        body["bitlocker"] = None
    tpm = safety.get("tpm")
    body["tpm"] = (
        {
            "present": _flag(tpm.get("present")),
            "ready": _flag(tpm.get("ready")),
            "version": _word(tpm.get("version"), _TPM_VERSIONS),
        }
        if isinstance(tpm, dict)
        else None
    )
    body["firmware"] = _word(safety.get("firmware"), frozenset(("uefi", "legacy")))
    body["secure_boot"] = _flag(safety.get("secure_boot"))
    activation = safety.get("activation")
    if isinstance(activation, dict):
        edition = activation.get("edition")
        body["activation"] = {
            "status": _word(activation.get("status"), _ACTIVATION_WORDS),
            "grace_days": _count(activation.get("grace_days"), 10000),
            "edition": edition
            if isinstance(edition, str) and _EDITION.fullmatch(edition)
            else None,
        }
    else:
        body["activation"] = None
    restore = safety.get("system_restore")
    body["system_restore"] = (
        {
            "enabled": _flag(restore.get("enabled")),
            "points_read": _flag(restore.get("points_read")),
            "restore_points": _count(restore.get("restore_points"), 100000),
            "newest_age_days": _count(restore.get("newest_age_days"), 100000),
        }
        if isinstance(restore, dict)
        else None
    )
    space = safety.get("system_drive")
    body["system_drive"] = (
        {
            "drive": _letter(space.get("drive")),
            "free_bytes": _count(space.get("free_bytes")),
            "size_bytes": _count(space.get("size_bytes")),
        }
        if isinstance(space, dict)
        else None
    )
    return body


def detail(db: Session, run: Run) -> RunDetail:
    result: dict[str, Any] = run.result or {}
    series = result.get("series") or {}
    similar: list[SimilarCase] = []
    query = similarity_query_for(run)
    if query.codes or query.categories:
        entries = list(db.scalars(select(WorkLogEntry)))
        linked = {e.id for e in entries if e.run_id == run.id}
        matches = find_similar([e for e in entries if e.id not in linked], query, limit=5)
        similar = [
            SimilarCase(
                entry=WorkLogBrief.model_validate(m.entry), score=m.score, reasons=m.reasons
            )
            for m in matches
        ]
    logged = db.scalars(
        select(WorkLogEntry)
        .where(WorkLogEntry.run_id == run.id)
        .order_by(WorkLogEntry.occurred_on.desc(), WorkLogEntry.id.desc())
    )
    return RunDetail(
        **RunSummary.model_validate(run).model_dump(),
        notes=run.notes,
        collector_version=run.collector_version,
        file_bytes=run.file_bytes,
        rules_outdated=run.rules_version != RULES_VERSION,
        findings=[FindingOut.model_validate(f) for f in run.findings],
        checks=result.get("checks") or [],
        device=result.get("device") or {},
        frame_stats=result.get("frame_stats"),
        sensor_stats=result.get("sensor_stats") or {},
        analysis_notes=result.get("notes") or [],
        has_frames=bool((series.get("frames") or {}).get("t")),
        has_sensors=bool((series.get("sensors") or {}).get("t")),
        similar_cases=similar,
        work_log=[WorkLogBrief.model_validate(e) for e in logged],
        capture_facts=capture_facts(get_settings().runs_dir / run.file_name),
        has_event_log=eventlog.has_event_log(get_settings().runs_dir / run.file_name),
    )


def _check_upload_limit(request: Request, settings: Settings, key: str) -> None:
    """Rate-limit a guest upload. The Discord bot, which uploads for a whole
    server from one address, may send the bot token to use its own higher
    limit. The token only picks the limit: the upload is still a guest upload."""
    given = request.headers.get(auth_service.BOT_TOKEN_HEADER)
    if given is not None:
        if not auth_service.is_bot_token(settings.bot_token, given):
            raise HTTPException(status_code=401, detail="The bot token is not right.")
        if not auth_service.bot_uploads.allow("bot"):
            raise HTTPException(
                status_code=429, detail="Too many uploads from the bot. Try again in an hour."
            )
        return
    if not auth_service.guest_uploads.allow(key):
        raise HTTPException(
            status_code=429, detail="Too many uploads from here. Try again in an hour."
        )


@router.post("", response_model=RunUploaded, status_code=201)
async def upload_run(
    request: Request,
    response: Response,
    background: BackgroundTasks,
    db: Db,
    settings: Config,
    account: MaybeAccount,
    key: ClientKey,
    file: Annotated[
        UploadFile, File(description="The .zip from the collector, or a PresentMon .csv")
    ],
    label: Annotated[str, Form(max_length=200)] = "",
    session: Annotated[
        str,
        Form(
            pattern=SESSION_PATTERN,
            description="The same random lowercase GUID on "
            "every upload of one work-up, so its health summary groups exactly those runs.",
        ),
    ] = "",
) -> RunUploaded:
    """Upload a run. Anyone may: a guest gets back a private key for that one
    run and can see nothing else; the master sees every run."""
    # Only the master's own uploads are "master" runs. Everyone else - no
    # account, or a member account - is limited and gets a private key.
    guest = account is None or account.role != "master"
    if guest:
        _check_upload_limit(request, settings, key)
    async with _ONE_UPLOAD_AT_A_TIME:
        data = await read_limited(file, settings.max_upload_mb * 1024 * 1024)
        try:
            # Unpacking and analysing takes a while: on a thread, so other
            # requests are not held up behind it.
            result = await run_in_threadpool(
                ingest_service.ingest,
                db,
                settings,
                data,
                label=label,
                source="guest" if guest else "master",
            )
        except ingest_service.UploadError as error:
            raise HTTPException(status_code=400, detail=str(error)) from None
        del data
    if result.created and session:
        result.run.session_id = session
        db.commit()
    if not result.created:
        response.status_code = 200
        if not guest and result.run.owner_id is not None:
            # The master sent in a file a member sent first: it is the
            # master's run now, so the member's "Delete" cannot remove it.
            result.run.owner_id = None
            db.commit()
    share_key = None
    summary = RunSummary.model_validate(result.run)
    if guest:
        # A fresh key for every upload; only its hash is kept. Earlier keys to
        # the same run keep working.
        share_key = auth_service.new_token()
        own_label = result.run.label if result.created else label.strip()[:200]
        add_share_key(
            db,
            result.run,
            auth_service.token_hash(share_key),
            own_label,
            account.id if account is not None else None,
            session or None,
        )
        if account is not None and result.created:
            result.run.owner_id = account.id
        db.commit()
        if result.created:
            background.add_task(notify.new_guest_run, settings, result.run)
        # Never echo a label someone else typed for the same file.
        summary = summary.model_copy(update={"label": own_label})
    return RunUploaded(run=summary, duplicate=not result.created, share_key=share_key)


def add_share_key(
    db: Session,
    run: Run,
    key_hash: str,
    label: str,
    account_id: int | None = None,
    session_id: str | None = None,
) -> None:
    db.add(
        ShareKey(
            run=run, key_hash=key_hash, label=label, account_id=account_id, session_id=session_id
        )
    )


@router.get("", response_model=RunList)
def list_runs(
    db: Db,
    _: Master,
    verdict: Annotated[str | None, Query(pattern="^(critical|warning|ok)$")] = None,
    limit: Annotated[int, Query(ge=1, le=200)] = 50,
    offset: Annotated[int, Query(ge=0, le=MAX_DB_INT)] = 0,
) -> RunList:
    query = select(Run)
    count = select(func.count()).select_from(Run)
    if verdict:
        query = query.where(Run.verdict == verdict)
        count = count.where(Run.verdict == verdict)
    runs = db.scalars(query.order_by(Run.created_at.desc()).limit(limit).offset(offset))
    return RunList(items=[RunSummary.model_validate(r) for r in runs], total=db.scalar(count) or 0)


# Runs analysed again per request, and the time one request may spend on
# them: a bigger backlog takes a few clicks, and no request comes near the
# 120 s proxy timeout in web/nginx.conf (a 5-minute capture takes about 1 s).
REANALYZE_BATCH = 100
REANALYZE_SECONDS = 30.0


@router.get("/reanalysis")
def outdated_runs(db: Db, _: Master) -> dict[str, Any]:
    """How many runs were analysed with older rules than this server's."""
    outdated = db.scalar(
        select(func.count()).select_from(Run).where(Run.rules_version != RULES_VERSION)
    )
    return {"outdated": outdated or 0, "rules_version": RULES_VERSION}


@router.post("/reanalysis")
def reanalyze_outdated(db: Db, settings: Config, _: Master) -> dict[str, Any]:
    """Run the current rules again over up to REANALYZE_BATCH outdated runs,
    oldest first, for at most REANALYZE_SECONDS. A run whose upload is gone is
    counted as missing, one that cannot be read as failed; both are left as
    they were. Neither counts toward the batch, so they cannot block the rest."""
    outdated = db.scalars(
        select(Run).where(Run.rules_version != RULES_VERSION).order_by(Run.created_at)
    ).all()
    done = failed = missing = 0
    started = time.monotonic()
    stopped = False
    for run in outdated:
        if not (settings.runs_dir / run.file_name).is_file():
            missing += 1  # counted even after the batch is full
            continue
        if stopped:
            continue
        if done >= REANALYZE_BATCH or time.monotonic() - started >= REANALYZE_SECONDS:
            stopped = True
            continue
        try:
            ingest_service.reanalyze(db, settings, run)
            done += 1
        except Exception:  # noqa: BLE001 - one bad upload must not stop the rest
            db.rollback()
            failed += 1
    remaining = db.scalar(
        select(func.count()).select_from(Run).where(Run.rules_version != RULES_VERSION)
    )
    return {"done": done, "failed": failed, "missing": missing, "remaining": remaining or 0}


@router.get("/{run_id}", response_model=RunDetail)
def read_run(run_id: str, db: Db, _: Master) -> RunDetail:
    return detail(db, get_run(db, run_id))


@router.get("/{run_id}/series")
def read_series(run_id: str, db: Db, _: Master) -> dict[str, Any]:
    """The chart data: frame times and sensor readings, already downsampled."""
    return (get_run(db, run_id).result or {}).get("series") or {}


def events_of(run: Run) -> dict[str, Any]:
    """events_all.json of a run (optional), with plain meanings and the
    events that fed a finding marked."""
    return eventlog.read_event_log(
        get_settings().runs_dir / run.file_name, {f.code for f in run.findings}
    )


@router.get("/{run_id}/events")
def read_events(run_id: str, db: Db, _: Master) -> dict[str, Any]:
    """Every error and warning the collector saved (collector -AllEvents)."""
    return events_of(get_run(db, run_id))


@router.patch("/{run_id}", response_model=RunDetail)
def update_run(run_id: str, patch: RunPatch, db: Db, _: Master) -> RunDetail:
    run = get_run(db, run_id)
    if patch.label is not None:
        run.label = patch.label.strip()
    if patch.notes is not None:
        run.notes = patch.notes.strip()
    db.commit()
    return detail(db, run)


@router.post("/{run_id}/reanalyze", response_model=RunDetail)
def reanalyze_run(run_id: str, db: Db, settings: Config, _: Master) -> RunDetail:
    run = get_run(db, run_id)
    try:
        ingest_service.reanalyze(db, settings, run)
    except ingest_service.UploadError as error:
        raise HTTPException(status_code=409, detail=str(error)) from None
    db.refresh(run)
    return detail(db, run)


@router.get("/{run_id}/download")
def download_run(run_id: str, db: Db, settings: Config, _: Master) -> FileResponse:
    run = get_run(db, run_id)
    path = settings.runs_dir / run.file_name
    if not path.is_file():
        raise HTTPException(status_code=404, detail="The original upload is no longer on disk.")
    return FileResponse(
        path, media_type="application/zip", filename=f"pcdoctor-run-{run.id[:8]}.zip"
    )


@router.get("/{run_id}/compare")
def compare_run(run_id: str, db: Db, _: Master) -> dict[str, Any]:
    """Where this run sits among runs of the same graphics card and game."""
    return compare_service.compare(db, get_run(db, run_id))


@router.get("/{run_id}/verdict")
def read_verdict(run_id: str, db: Db, settings: Config, _: Master) -> dict[str, Any]:
    """The health summary of this run's PC, one verdict per part: the runs
    of its session (one work-up), or for a run without one, the same PC's
    runs from 48 hours before or after it."""
    run = get_run(db, run_id)
    runs, grouped_by = verdict_service.related_runs(db, run, same_pc=True)
    return verdict_service.verdict_for(runs, grouped_by, settings.runs_dir, {})


@router.delete("/{run_id}", status_code=204)
def remove_run(run_id: str, db: Db, settings: Config, _: Master) -> None:
    ingest_service.delete_run(db, settings, get_run(db, run_id))


@router.get("/{run_id}/links")
def list_links(run_id: str, db: Db, _: Master) -> list[dict[str, Any]]:
    """The private links to this run. Only their labels and dates: the key
    itself was never stored, and its hash is not shown."""
    run = get_run(db, run_id)
    keys = db.scalars(select(ShareKey).where(ShareKey.run_id == run.id).order_by(ShareKey.id))
    return [
        {
            "id": key.id,
            "label": key.label,
            "created_at": key.created_at,
            "member": key.account_id is not None,
        }
        for key in keys
    ]


@router.delete("/{run_id}/links/{link_id}", status_code=204)
def revoke_link(run_id: str, link_id: DbId, db: Db, _: Master) -> None:
    """Revoke one private link. The run, and every other link to it, stay."""
    key = db.get(ShareKey, link_id)
    if key is None or key.run_id != run_id:
        raise HTTPException(status_code=404, detail="Link not found.")
    db.delete(key)
    db.commit()


mine = APIRouter(prefix="/api/me", tags=["member"])


def my_labels(db: Session, account_id: int) -> dict[str, str]:
    """For each run this account holds a link to, the label it typed (newest upload)."""
    keys = db.scalars(
        select(ShareKey).where(ShareKey.account_id == account_id).order_by(ShareKey.id)
    )
    return {key.run_id: key.label for key in keys}


@mine.get("/runs", response_model=RunList)
def my_runs(db: Db, account: SignedIn) -> RunList:
    """The runs this account uploaded - including a file somebody else had
    already uploaded. Members see these and nothing else, each with the label
    they typed themselves."""
    labels = my_labels(db, account.id)
    runs = list(
        db.scalars(
            select(Run)
            .where(or_(Run.owner_id == account.id, Run.id.in_(list(labels))))
            .order_by(Run.created_at.desc())
            .limit(200)
        )
    )
    items = [
        RunSummary.model_validate(r).model_copy(update={"label": labels.get(r.id, r.label)})
        for r in runs
    ]
    return RunList(items=items, total=len(items))


def own_run(db: Session, run_id: str, account_id: int) -> Run:
    run = get_run(db, run_id)
    if run.owner_id != account_id and run_id not in my_labels(db, account_id):
        # The same answer as for a run that does not exist: do not confirm it does.
        raise HTTPException(status_code=404, detail="Run not found.")
    return run


@mine.get("/runs/{run_id}", response_model=RunDetail)
def my_run(run_id: str, db: Db, account: SignedIn) -> RunDetail:
    run = own_run(db, run_id, account.id)
    full = detail(db, run)
    label = my_labels(db, account.id).get(run_id, run.label)
    return full.model_copy(
        update={"similar_cases": [], "work_log": [], "notes": "", "label": label}
    )


@mine.get("/runs/{run_id}/series")
def my_run_series(run_id: str, db: Db, account: SignedIn) -> dict[str, Any]:
    return (own_run(db, run_id, account.id).result or {}).get("series") or {}


@mine.get("/runs/{run_id}/events")
def my_run_events(run_id: str, db: Db, account: SignedIn) -> dict[str, Any]:
    return events_of(own_run(db, run_id, account.id))


@mine.get("/runs/{run_id}/verdict")
def my_run_verdict(run_id: str, db: Db, settings: Config, account: SignedIn) -> dict[str, Any]:
    """The health summary, from this member's own runs only (its session's,
    or the same PC's within 48 hours)."""
    run = own_run(db, run_id, account.id)
    labels = my_labels(db, account.id)
    allowed = or_(Run.owner_id == account.id, Run.id.in_(list(labels)))
    runs, grouped_by = verdict_service.related_runs(db, run, same_pc=True, allowed=allowed)
    return verdict_service.verdict_for(runs, grouped_by, settings.runs_dir, labels)


@mine.delete("/runs/{run_id}", status_code=204)
def remove_my_run(run_id: str, db: Db, settings: Config, account: SignedIn) -> None:
    """Delete a run this account uploaded first. For a run somebody else
    uploaded too (before or after), only this account's own links to it are
    removed: the others keep theirs."""
    run = own_run(db, run_id, account.id)
    others = db.scalar(
        select(ShareKey.id)
        .where(
            ShareKey.run_id == run_id,
            or_(ShareKey.account_id.is_(None), ShareKey.account_id != account.id),
        )
        .limit(1)
    )
    if run.owner_id == account.id and others is None:
        ingest_service.delete_run(db, settings, run)
        return
    if run.owner_id == account.id:
        run.owner_id = None
    db.execute(delete(ShareKey).where(ShareKey.run_id == run_id, ShareKey.account_id == account.id))
    db.commit()


shared = APIRouter(prefix="/api/shared", tags=["guest"])


def key_for(db: Session, key: str) -> ShareKey:
    found = db.scalar(
        select(ShareKey)
        .where(ShareKey.key_hash == auth_service.token_hash(key))
        .options(selectinload(ShareKey.run).selectinload(Run.findings))
    )
    if found is None:
        raise HTTPException(status_code=404, detail="This link is not valid (or no longer is).")
    return found


def run_for_key(db: Session, key: str) -> Run:
    return key_for(db, key).run


@shared.get("/{key}", response_model=RunDetail)
def read_shared_run(key: str, db: Db) -> RunDetail:
    """One run, for whoever holds its private key. Nothing from the work log
    and nothing about any other run is included, and the label is the one
    this key's uploader typed."""
    share = key_for(db, key)
    full = detail(db, share.run)
    return full.model_copy(
        update={"similar_cases": [], "work_log": [], "notes": "", "label": share.label}
    )


@shared.get("/{key}/series")
def read_shared_series(key: str, db: Db) -> dict[str, Any]:
    return (run_for_key(db, key).result or {}).get("series") or {}


@shared.get("/{key}/events")
def read_shared_events(key: str, db: Db) -> dict[str, Any]:
    """The run's own events, for whoever holds its private key (they sent them)."""
    return events_of(run_for_key(db, key))


@shared.get("/{key}/verdict")
def read_shared_verdict(key: str, db: Db, settings: Config) -> dict[str, Any]:
    """The health summary for whoever holds this run's private key: the run
    and the runs sent with the same session id (one work-up), never runs
    picked by hardware, which could be another customer's identical PC.
    Only a key whose upload carried that session id gets the other runs."""
    share = key_for(db, key)
    if share.session_id and share.session_id == share.run.session_id:
        runs, grouped_by = verdict_service.related_runs(db, share.run, same_pc=False)
    else:
        # This upload was not sent with the run's session (a copy of somebody
        # else's zip): the run alone, not the rest of their work-up.
        runs, grouped_by = [share.run], "single"
    labels = {r.id: "" for r in runs if r.id != share.run_id} | {share.run_id: share.label}
    return verdict_service.verdict_for(runs, grouped_by, settings.runs_dir, labels)
