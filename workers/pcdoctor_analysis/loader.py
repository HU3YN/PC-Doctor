"""Load a collector run folder into memory.

A run folder is what the Windows collector writes (docs/run-format.md):

    manifest.json   what was collected, when, and with which tools
    specs.json      the PC's parts and Windows version
    events.json     hardware-related events from the Windows event log
    events_all.json every error and warning from the main logs (optional,
                    only when the technician asked for it; shown on the
                    dashboard, not used by the rules)
    disks.json      disk health and free space
    presentmon.csv  frame times (capture runs only)
    sensors.csv     temperatures, loads, clocks (capture runs only)

Every file is optional. A missing or damaged file becomes a note, never a
crash: a technician should still get whatever the rest of the run can tell.
"""

from __future__ import annotations

import json
import math
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from .presentmon import NEVER_THE_GAME, FrameData, PresentMonError, parse_presentmon_csv
from .sensors import SensorData, parse_sensors_csv

SUPPORTED_SCHEMA_VERSIONS = (1,)
# Real files are a few KB; events.json at most about 2 MB (11 queries, 200
# events each). JSON grows about 28 times in memory, so 20 MB each let four
# small files fill the worker (security audit, 2026-12-10).
MAX_JSON_BYTES = 1024 * 1024
MAX_EVENTS_JSON_BYTES = 4 * 1024 * 1024
# events_all.json: the collector keeps at most 2,000 events and 2.5 MB.
MAX_EVENTS_ALL_JSON_BYTES = 3 * 1024 * 1024
MAX_ALL_EVENTS = 2000


@dataclass
class RunData:
    manifest: dict[str, Any] = field(default_factory=dict)
    specs: dict[str, Any] = field(default_factory=dict)
    events: list[dict[str, Any]] = field(default_factory=list)
    events_collected: bool = False  # False = the event log was not read at all
    event_window_days: int | None = None
    disks: dict[str, Any] = field(default_factory=dict)
    # events_all.json (optional): None when the run has no such file. Shown
    # on the dashboard only; no rule reads it.
    all_events: list[dict[str, Any]] | None = None
    frames: FrameData | None = None
    sensors: SensorData | None = None
    notes: list[str] = field(default_factory=list)

    @property
    def captured_at(self) -> datetime | None:
        return parse_time(self.manifest.get("started_at"))

    # ---- small helpers the rules share

    def events_from(
        self, provider: str, ids: tuple[int, ...] | None = None
    ) -> list[dict[str, Any]]:
        """Events of one provider (exact name, case-insensitive), optionally by id."""
        wanted = provider.lower()
        out = []
        for event in self.events:
            if str(event.get("provider", "")).lower() != wanted:
                continue
            if ids is not None and event.get("id") not in ids:
                continue
            out.append(event)
        return out


def _clean_event(event: dict[str, Any]) -> dict[str, Any]:
    """An event id is a whole number. Anything else (a list, a string, true)
    becomes None, so the rules can look ids up in their tables safely."""
    event_id = event.get("id")
    if event_id is not None and (isinstance(event_id, bool) or not isinstance(event_id, int)):
        event = {**event, "id": None}
    return event


def parse_time(value: Any) -> datetime | None:
    """Parse an ISO-8601 time; None when missing or unreadable."""
    if not isinstance(value, str) or not value.strip():
        return None
    text = value.strip().replace("Z", "+00:00")
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=UTC)


IDLE_NOTE = "Collector: The PC looked idle when the capture started"
# Enough of the game's frames that the performance checks did run on them
# (Thresholds.min_frames_for_stats is 300).
_FRAMES_FOR_A_REAL_CAPTURE = 300


def _reword_idle_note(notes: list[str], frames: FrameData) -> None:
    """The collector warns when the PC looked idle at the start, saying the
    performance checks have nothing to judge. When the game's frames were
    captured after all, that is no longer true (review 2026-12-15: the note
    sat on a page that judged 47,286 frames), so say what happened instead."""
    if len(frames.frame_times_ms) < _FRAMES_FOR_A_REAL_CAPTURE:
        return
    for i, note in enumerate(notes):
        if note.startswith(IDLE_NOTE):
            name = frames.application.strip() or "the game"
            notes[i] = (
                "Collector: the game was not drawing yet when the capture started, so the "
                f"first seconds may be from before it was played. Frames from {name} were "
                "captured after that, and the performance checks ran on them."
            )


def _finite_float(text: str) -> float | None:
    value = float(text)
    return value if math.isfinite(value) else None


def _read_json(path: Path, notes: list[str], limit: int = MAX_JSON_BYTES) -> Any:
    if not path.is_file():
        return None
    if path.stat().st_size > limit:
        notes.append(f"{path.name} is too large to read and was skipped.")
        return None
    try:
        # utf-8-sig: Windows PowerShell 5.1 writes a byte-order mark.
        # NaN, Infinity and numbers too big for a float (1e999) are not JSON
        # and cannot be stored as JSON again: they read as null, so no rule
        # copies one into a finding.
        return json.loads(
            path.read_text(encoding="utf-8-sig", errors="replace"),
            parse_constant=lambda _name: None,
            parse_float=_finite_float,
        )
    # ValueError also covers a number too long to convert; RecursionError a
    # file nested thousands of levels deep. Both are damaged or hostile files.
    except (ValueError, RecursionError, OSError) as error:
        notes.append(f"{path.name} could not be read ({error.__class__.__name__}).")
        return None


def _as_dict(value: Any) -> dict[str, Any]:
    return value if isinstance(value, dict) else {}


def _as_list(value: Any) -> list[Any]:
    """PowerShell's ConvertTo-Json turns a one-item list into a bare object."""
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def normalize_specs(specs: dict[str, Any]) -> dict[str, Any]:
    """Make list-valued spec fields real lists (see _as_list)."""
    specs = dict(specs)
    for key in ("cpu", "gpu"):
        specs[key] = [x for x in _as_list(specs.get(key)) if isinstance(x, dict)]
    memory = _as_dict(specs.get("memory"))
    memory["modules"] = [x for x in _as_list(memory.get("modules")) if isinstance(x, dict)]
    specs["memory"] = memory
    return specs


def load_run_dir(path: str | Path) -> RunData:
    root = Path(path)
    if not root.is_dir():
        raise FileNotFoundError(f"Run folder not found: {root}")

    run = RunData()
    notes = run.notes

    run.manifest = _as_dict(_read_json(root / "manifest.json", notes))
    if not run.manifest:
        notes.append("manifest.json is missing, so the capture time and settings are unknown.")
    else:
        version = run.manifest.get("schema_version")
        if version not in SUPPORTED_SCHEMA_VERSIONS:
            notes.append(
                f"This run uses format version {version!r}, which this analyzer does not know. "
                "Results may be incomplete - update PC Doctor."
            )
        for warning in _as_list(run.manifest.get("warnings")):
            if isinstance(warning, str) and warning.strip():
                notes.append(f"Collector: {warning.strip()}")

    specs = _read_json(root / "specs.json", notes)
    run.specs = normalize_specs(_as_dict(specs))

    events_doc = _read_json(root / "events.json", notes, MAX_EVENTS_JSON_BYTES)
    if isinstance(events_doc, dict):
        run.events_collected = True
        run.events = [
            _clean_event(e) for e in _as_list(events_doc.get("events")) if isinstance(e, dict)
        ]
        window = events_doc.get("window_days")
        run.event_window_days = window if isinstance(window, int) else None
        for error in _as_list(events_doc.get("errors")):
            if isinstance(error, str) and error.strip():
                notes.append(f"Event log: {error.strip()}")

    all_doc = _read_json(root / "events_all.json", notes, MAX_EVENTS_ALL_JSON_BYTES)
    if isinstance(all_doc, dict):
        run.all_events = [
            _clean_event(e)
            for e in _as_list(all_doc.get("events"))[:MAX_ALL_EVENTS]
            if isinstance(e, dict)
        ]

    disks = _as_dict(_read_json(root / "disks.json", notes))
    if disks:
        disks["physical_disks"] = [
            d for d in _as_list(disks.get("physical_disks")) if isinstance(d, dict)
        ]
        disks["volumes"] = [v for v in _as_list(disks.get("volumes")) if isinstance(v, dict)]
    run.disks = disks

    capture = _as_dict(run.manifest.get("capture"))
    target = capture.get("target_process")
    presentmon = root / "presentmon.csv"
    if presentmon.is_file() and presentmon.stat().st_size > 0:
        try:
            run.frames = parse_presentmon_csv(
                presentmon, target if isinstance(target, str) else None
            )
            if run.frames.application.strip().lower() in NEVER_THE_GAME:
                # Only a launcher or Windows itself drew: judging its frames
                # as the game's gave "Stutter" for Rockstar's launcher helper
                # (collector 1.0.1 picked it and named it in the manifest, so
                # the analyzer took it as chosen by hand; owner's run of
                # 2026-12-07 20:48). The frame-time checks are skipped instead.
                notes.append(
                    f"Frame times: only {run.frames.application} drew in this capture - "
                    "a game launcher or part of Windows, not a game - so the frame-time "
                    "checks were skipped. Run the capture with the game in front."
                )
                run.frames = None
            else:
                notes.extend(run.frames.notes)
                _reword_idle_note(notes, run.frames)
        except PresentMonError as error:
            notes.append(f"Frame times: {error}")

    sensors = root / "sensors.csv"
    if sensors.is_file() and sensors.stat().st_size > 0:
        try:
            run.sensors = parse_sensors_csv(sensors)
            notes.extend(run.sensors.notes)
            if run.sensors.samples == 0:
                run.sensors = None
        except (OSError, ValueError) as error:
            notes.append(f"Sensors: could not read sensors.csv ({error}).")

    return run
