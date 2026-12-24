"""The health summary of a run's PC: that run and the runs that go with it,
read into pcdoctor_analysis.verdict.

Runs sent with the same session id (one work-up: the launcher sends one id
with each of its uploads) are grouped by that alone. Only the master and a
member (among their own runs) fall back, for a run without one, to "same
PC": decided as the web's samePc (web/src/compare.ts) does: the same
CPU name (trimmed, any case) and the same motherboard, or, when neither run
names a motherboard, the same system model, within 48 hours. A guest's
share link never uses the hardware: two customers' identical laptops would
be merged. The verdict is worked out from the stored results on each request, with the
drive list and the network adapter's name read from the stored zip.
"""

from __future__ import annotations

import json
import zipfile
from collections.abc import Iterable
from datetime import UTC, datetime, timedelta
from pathlib import Path, PurePosixPath
from typing import Any

from pcdoctor_analysis.verdict import build_verdict, disks_from_json
from sqlalchemy import and_, or_, select
from sqlalchemy.orm import Session, selectinload
from sqlalchemy.sql.elements import ColumnElement

from ..models import Run

WINDOW = timedelta(hours=48)
MAX_RUNS = 50  # the newest of a busy window; plenty for one PC's work-up
# disks.json and manifest.json are small; a bigger one is not the collector's.
_FILE_LIMIT = 4 * 1024 * 1024


def _text(value: Any) -> str:
    return value.strip().lower() if isinstance(value, str) else ""


def device_of(run: Run) -> dict[str, Any]:
    device = (run.result or {}).get("device")
    return device if isinstance(device, dict) else {}


def same_pc_device(a: dict[str, Any], b: dict[str, Any]) -> bool:
    """web/src/compare.ts samePc, on two stored ``device`` dicts."""
    cpu = _text(a.get("cpu")), _text(b.get("cpu"))
    if not cpu[0] or cpu[0] != cpu[1]:
        return False
    board = _text(a.get("motherboard")), _text(b.get("motherboard"))
    if board[0] or board[1]:
        return board[0] == board[1]
    model = _text(a.get("system")), _text(b.get("system"))
    return bool(model[0]) and model[0] == model[1]


def run_time(run: Run) -> datetime:
    moment = run.captured_at or run.created_at
    return moment if moment.tzinfo else moment.replace(tzinfo=UTC)


def related_runs(
    db: Session,
    run: Run,
    *,
    same_pc: bool,
    allowed: ColumnElement[bool] | None = None,
) -> tuple[list[Run], str]:
    """The runs the summary is built from, oldest first, and how they were
    picked: "session" (the runs sent with this run's session id), "same_pc"
    (no session id: the same PC's runs within WINDOW, only when ``same_pc``
    is allowed) or "single" (this run alone). ``allowed`` narrows the
    candidates to what the caller may see."""
    query = (
        select(Run)
        .where(Run.id != run.id, Run.is_demo == run.is_demo)
        .options(selectinload(Run.findings))
        .order_by(Run.created_at.desc())
        .limit(MAX_RUNS)
    )
    if allowed is not None:
        query = query.where(allowed)
    if run.session_id:
        others = list(db.scalars(query.where(Run.session_id == run.session_id)))
        return sorted([run, *others], key=run_time), "session"
    if not same_pc:
        return [run], "single"
    moment = run_time(run)
    start, end = moment - WINDOW, moment + WINDOW
    query = query.where(
        # A run of another work-up belongs to that work-up's summary.
        Run.session_id.is_(None),
        or_(
            Run.captured_at.between(start, end),
            and_(Run.captured_at.is_(None), Run.created_at.between(start, end)),
        ),
    )
    device = device_of(run)
    others = [other for other in db.scalars(query) if same_pc_device(device, device_of(other))]
    return sorted([run, *others], key=run_time), "same_pc" if others else "single"


def _zip_json(archive: zipfile.ZipFile, wanted: str) -> Any:
    for info in archive.infolist():
        path = PurePosixPath(info.filename.replace("\\", "/"))
        if info.is_dir() or path.name.lower() != wanted or len(path.parts) > 2:
            continue
        if info.file_size > _FILE_LIMIT:
            return None
        try:
            return json.loads(archive.read(info).decode("utf-8-sig"))
        except (ValueError, UnicodeDecodeError, zipfile.BadZipFile, RuntimeError):
            return None
    return None


def zip_facts(path: Path) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """The drive list and the few facts the verdict uses, from a stored run.
    A missing or damaged file (or a PresentMon .csv upload) gives nothing."""
    try:
        with zipfile.ZipFile(path) as archive:
            disks = disks_from_json(_zip_json(archive, "disks.json"))
            manifest = _zip_json(archive, "manifest.json")
    except (OSError, zipfile.BadZipFile):
        return [], {}
    facts: dict[str, Any] = {}
    manifest = manifest if isinstance(manifest, dict) else {}
    network = manifest.get("network_test")
    adapter = network.get("adapter") if isinstance(network, dict) else None
    name = adapter.get("description") if isinstance(adapter, dict) else None
    if isinstance(name, str) and name.strip():
        facts["network_adapter"] = name.strip()[:120]
    disk_test = manifest.get("disk_test")
    letter = disk_test.get("drive_letter") if isinstance(disk_test, dict) else None
    if isinstance(letter, str) and len(letter.strip()) == 1 and letter.strip().isalpha():
        facts["disk_test_drive"] = letter.strip().upper()
    return disks, facts


def run_input(run: Run, runs_dir: Path) -> dict[str, Any]:
    result = run.result or {}
    disks, facts = zip_facts(runs_dir / run.file_name)
    return {
        "id": run.id,
        "mode": run.mode,
        "started_at": run_time(run),
        "findings": [
            {
                "code": f.code,
                "category": f.category,
                "severity": f.severity,
                "title": f.title,
                "summary": f.summary,
                "next_checks": f.next_checks or [],
                "evidence": f.evidence or {},
            }
            for f in run.findings
        ],
        "checks": result.get("checks") or [],
        "device": device_of(run),
        "disks": disks,
        "facts": facts,
    }


def verdict_for(
    runs: Iterable[Run], grouped_by: str, runs_dir: Path, labels: dict[str, str]
) -> dict[str, Any]:
    """The API's answer: the verdict, how its runs were picked, and the runs
    (with the label the caller may see for each)."""
    ordered = list(runs)
    return {
        "verdict": build_verdict(run_input(r, runs_dir) for r in ordered),
        "grouped_by": grouped_by,
        "runs": [
            {
                "id": r.id,
                "mode": r.mode,
                "started_at": run_time(r).isoformat(),
                "label": labels.get(r.id, r.label),
            }
            for r in ordered
        ],
    }
