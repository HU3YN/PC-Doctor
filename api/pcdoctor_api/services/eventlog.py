"""The run page's "Event log": events_all.json from the stored zip.

events_all.json is optional (collector -AllEvents): every Critical, Error and
Warning event from the System, Application and Setup logs in the event
window, scrubbed by the collector. It is read here field by field, with its
own size limit, so nothing but those fields leaves the server. Each event
that the analysis knows gets a plain meaning, and the ones that fed a
finding of this run are marked.
"""

from __future__ import annotations

import json
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any

from pcdoctor_analysis import eventinfo

FILE_NAME = "events_all.json"
# The collector writes at most 2.5 MB (2,000 events); the analysis reads at
# most 3 MB (pcdoctor_analysis.loader.MAX_EVENTS_ALL_JSON_BYTES).
FILE_LIMIT = 3 * 1024 * 1024
# events.json, read only to tell which events the rules saw.
EVENTS_FILE_LIMIT = 4 * 1024 * 1024
MAX_EVENTS = 2000
MESSAGE_LIMIT = 1000
LEVELS = ("Critical", "Error", "Warning", "Information")


def _member(archive: zipfile.ZipFile, wanted: str) -> zipfile.ZipInfo | None:
    for info in archive.infolist():
        path = PurePosixPath(info.filename.replace("\\", "/"))
        if not info.is_dir() and path.name.lower() == wanted and len(path.parts) <= 2:
            return info
    return None


def has_event_log(path: Path) -> bool:
    """True when the stored zip holds an events_all.json."""
    try:
        with zipfile.ZipFile(path) as archive:
            return _member(archive, FILE_NAME) is not None
    except (OSError, zipfile.BadZipFile):
        return False


def _read(archive: zipfile.ZipFile, wanted: str, limit: int) -> dict[str, Any] | None:
    info = _member(archive, wanted)
    if info is None or info.file_size > limit:
        return None
    try:
        with archive.open(info) as source:
            data = source.read(limit + 1)
        if len(data) > limit:
            return None
        body = json.loads(data.decode("utf-8-sig", errors="replace"), parse_constant=lambda _: None)
    except (ValueError, RecursionError, zipfile.BadZipFile, RuntimeError, OSError, EOFError):
        return None
    return body if isinstance(body, dict) else None


def _list(value: Any) -> list[Any]:
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def _text(value: Any, limit: int) -> str:
    return value[:limit] if isinstance(value, str) else ""


def _id(value: Any) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int):
        return None
    return value


def _key(provider: str, number: int | None, time: str) -> tuple[str, int | None, str]:
    return (provider.lower(), number, time)


def read_event_log(path: Path, finding_codes: set[str]) -> dict[str, Any]:
    """The events of events_all.json, ready for the page. {"available": False}
    when the run has none (or it is damaged or too large)."""
    try:
        with zipfile.ZipFile(path) as archive:
            document = _read(archive, FILE_NAME, FILE_LIMIT)
            seen = _read(archive, "events.json", EVENTS_FILE_LIMIT) or {}
    except (OSError, zipfile.BadZipFile):
        return {"available": False}
    if document is None:
        return {"available": False}
    # Events the rules read (events.json), by provider, id and time.
    read_by_rules = set()
    for event in _list(seen.get("events")):
        if isinstance(event, dict):
            read_by_rules.add(
                _key(
                    _text(event.get("provider"), 200),
                    _id(event.get("id")),
                    _text(event.get("time"), 40),
                )
            )
    events = []
    raw = _list(document.get("events"))
    for event in raw[:MAX_EVENTS]:
        if not isinstance(event, dict):
            continue
        provider = _text(event.get("provider"), 200)
        number = _id(event.get("id"))
        time = _text(event.get("time"), 40)
        level = event.get("level")
        message = _text(event.get("message"), MESSAGE_LIMIT)
        rules = eventinfo.rule_codes(provider, number)
        used = sorted(set(rules) & finding_codes)
        events.append(
            {
                "time": time,
                "log": _text(event.get("log"), 60),
                "provider": provider,
                "id": number,
                "level": level if level in LEVELS else "",
                "message": message,
                "meaning": eventinfo.describe(provider, number, message),
                "used_by": used if used and _key(provider, number, time) in read_by_rules else [],
            }
        )
    window = document.get("window_days")
    errors = [_text(e, 300) for e in _list(document.get("errors"))[:20] if isinstance(e, str)]
    return {
        "available": True,
        "window_days": window if _id(window) is not None else None,
        "collected_at": _text(document.get("collected_at"), 40) or None,
        "truncated": document.get("truncated") is True or len(raw) > MAX_EVENTS,
        "events": events,
        "errors": errors,
    }
