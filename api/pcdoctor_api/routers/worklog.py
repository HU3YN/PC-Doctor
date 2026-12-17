"""The work log: what was wrong, what was checked, what fixed it."""

from __future__ import annotations

from datetime import UTC, date, datetime, time, timedelta
from typing import Annotated, Any

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import PlainTextResponse
from pcdoctor_analysis.model import CATEGORIES
from pydantic import ValidationError
from sqlalchemy import or_, select
from sqlalchemy.orm import Session, selectinload

from ..db import get_db, utcnow
from ..deps import DbId, require_master
from ..models import Run, WorkLogEntry
from ..schemas import (
    PICKED_UP_SHOWN_DAYS,
    STAGES,
    STUCK_DAYS,
    Board,
    BoardCard,
    ImportResult,
    ServiceReportFields,
    SimilarCase,
    SimilarQuery,
    StageMove,
    WorkLogBrief,
    WorkLogCreate,
    WorkLogList,
    WorkLogOut,
    WorkLogUpdate,
)
from ..services import export as export_service
from ..services.privacy import privacy_warnings
from ..services.similarity import Query as SimilarityQuery
from ..services.similarity import code_key, find_similar, tokenize

# The work log is the master's private record: every endpoint needs a sign-in.
router = APIRouter(prefix="/api/worklog", tags=["work log"], dependencies=[Depends(require_master)])

Db = Annotated[Session, Depends(get_db)]


def get_entry(db: Session, entry_id: int) -> WorkLogEntry:
    entry = db.get(WorkLogEntry, entry_id)
    if entry is None:
        raise HTTPException(status_code=404, detail="Work-log entry not found.")
    return entry


def out(entry: WorkLogEntry) -> WorkLogOut:
    data = WorkLogOut.model_validate(entry)
    data.run_label = (entry.run.label or entry.run.headline) if entry.run else None
    data.privacy_warnings = privacy_warnings(
        entry.title,
        entry.device,
        entry.symptoms,
        entry.steps,
        entry.root_cause,
        entry.fix,
        entry.reference,
    )
    return data


def apply(db: Session, entry: WorkLogEntry, fields: WorkLogCreate | WorkLogUpdate) -> None:
    if fields.run_id and db.get(Run, fields.run_id) is None:
        raise HTTPException(status_code=422, detail="The linked run does not exist.")
    data = fields.model_dump()
    data["occurred_on"] = data["occurred_on"] or date.today()
    stage = data.pop("stage")
    for name, value in data.items():
        setattr(entry, name, value)
    if stage is None:
        # Not sent (an older form or export): keep the stage the entry has.
        stage = entry.stage or ("checked_in" if entry.status == "open" else "picked_up")
    set_stage(entry, stage)


def set_stage(entry: WorkLogEntry, stage: str) -> None:
    if stage != entry.stage or entry.stage_since is None:
        entry.stage = stage
        entry.stage_since = utcnow()


def days_between(start: datetime | date | None, now: datetime) -> int:
    if start is None:
        return 0
    if isinstance(start, datetime):
        return max(0, (now - start).days)
    # A plain date is the shop's calendar day (date.today() above, or the
    # browser's), so count in local time: 22:00 in New York is already
    # tomorrow in UTC.
    return max(0, (now.astimezone().date() - start).days)


def card(entry: WorkLogEntry, now: datetime) -> BoardCard:
    in_stage = days_between(entry.stage_since, now)
    run = entry.run
    return BoardCard(
        id=entry.id,
        title=entry.title,
        device=entry.device,
        reference=entry.reference,
        occurred_on=entry.occurred_on,
        status=entry.status,
        stage=entry.stage,
        stage_since=entry.stage_since,
        age_days=days_between(entry.occurred_on, now),
        days_in_stage=in_stage,
        stuck=entry.stage != "picked_up" and in_stage > STUCK_DAYS,
        is_demo=entry.is_demo,
        run_id=entry.run_id,
        run_label=(run.label or run.headline) if run else None,
        run_verdict=run.verdict if run else None,
    )


def parse_stage_since(value: object) -> datetime | None:
    """The time a job entered its stage, from an export. Missing is fine."""
    if value is None or value == "":
        return None
    if not isinstance(value, str):
        raise ValueError("not a date and time")
    when = datetime.fromisoformat(value)
    if when.tzinfo is None:
        when = when.replace(tzinfo=UTC)
    return min(when, utcnow())  # never in the future


def searchable_text(entry: WorkLogEntry) -> str:
    return " ".join(
        [
            entry.title,
            entry.device,
            entry.symptoms,
            entry.steps,
            entry.root_cause,
            entry.fix,
            entry.reference,
            " ".join(entry.components or []),
            " ".join(entry.error_codes or []),
            CATEGORIES.get(entry.category, ""),
        ]
    ).lower()


@router.get("", response_model=WorkLogList)
def list_entries(
    db: Db,
    q: Annotated[str, Query(max_length=200, description="Words that must all appear")] = "",
    category: str | None = None,
    status: str | None = None,
    stage: str | None = None,
    device_type: str | None = None,
    code: Annotated[
        str | None, Query(max_length=40, description="An error code, e.g. 0x124")
    ] = None,
    limit: Annotated[int, Query(ge=1, le=500)] = 100,
    offset: Annotated[int, Query(ge=0)] = 0,
) -> WorkLogList:
    query = select(WorkLogEntry)
    if category:
        query = query.where(WorkLogEntry.category == category)
    if status:
        query = query.where(WorkLogEntry.status == status)
    if stage:
        query = query.where(WorkLogEntry.stage == stage)
    if device_type:
        query = query.where(WorkLogEntry.device_type == device_type)
    entries = list(
        db.scalars(query.order_by(WorkLogEntry.occurred_on.desc(), WorkLogEntry.id.desc()))
    )
    if code:
        wanted = code_key(code)
        entries = [e for e in entries if wanted in {code_key(c) for c in e.error_codes or []}]
    words = [w for w in q.lower().split() if w]
    if words:
        # Every word must appear somewhere in the entry. Word stems are tried
        # too, so "fans" finds an entry that says "fan".
        def matches(entry: WorkLogEntry) -> bool:
            text = searchable_text(entry)
            return all(w in text or any(t in text for t in tokenize(w)) for w in words)

        entries = [e for e in entries if matches(e)]
    return WorkLogList(items=[out(e) for e in entries[offset : offset + limit]], total=len(entries))


@router.get("/board", response_model=Board)
def board(db: Db) -> Board:
    """Jobs by stage, oldest first in each. Picked-up jobs stay a few days."""
    now = utcnow()
    shown_since = now - timedelta(days=PICKED_UP_SHOWN_DAYS)
    entries = db.scalars(
        select(WorkLogEntry)
        .options(selectinload(WorkLogEntry.run))
        .where(or_(WorkLogEntry.stage != "picked_up", WorkLogEntry.stage_since >= shown_since))
        .order_by(WorkLogEntry.occurred_on, WorkLogEntry.id)
    ).all()
    cards = [card(e, now) for e in entries]
    return Board(
        stages=STAGES,
        stuck_days=STUCK_DAYS,
        picked_up_shown_days=PICKED_UP_SHOWN_DAYS,
        cards=cards,
    )


@router.post("", response_model=WorkLogOut, status_code=201)
def create_entry(fields: WorkLogCreate, db: Db) -> WorkLogOut:
    entry = WorkLogEntry()
    apply(db, entry, fields)
    db.add(entry)
    db.commit()
    return out(entry)


@router.post("/similar", response_model=list[SimilarCase])
def similar_entries(query: SimilarQuery, db: Db) -> list[SimilarCase]:
    """Earlier entries that look like this problem, with the reasons they match."""
    entries = list(db.scalars(select(WorkLogEntry)))
    matches = find_similar(
        entries,
        SimilarityQuery(
            text=query.text,
            codes=query.codes,
            categories=[query.category] if query.category else [],
            parts=query.parts,
        ),
        limit=query.limit,
        exclude_id=query.exclude_id,
    )
    return [
        SimilarCase(entry=WorkLogBrief.model_validate(m.entry), score=m.score, reasons=m.reasons)
        for m in matches
    ]


@router.get("/export")
def export_entries(
    db: Db,
    format: Annotated[str, Query(pattern="^(json|csv|md)$")] = "json",
    include_demo: bool = False,
) -> Any:
    query = select(WorkLogEntry).order_by(WorkLogEntry.occurred_on.desc(), WorkLogEntry.id.desc())
    if not include_demo:
        query = query.where(WorkLogEntry.is_demo.is_(False))
    entries = list(db.scalars(query))
    stamp = date.today().isoformat()
    if format == "csv":
        return PlainTextResponse(
            export_service.to_csv(entries),
            media_type="text/csv; charset=utf-8",
            headers={"Content-Disposition": f'attachment; filename="pcdoctor-worklog-{stamp}.csv"'},
        )
    if format == "md":
        return PlainTextResponse(
            export_service.to_markdown(entries),
            media_type="text/markdown; charset=utf-8",
            headers={"Content-Disposition": f'attachment; filename="pcdoctor-worklog-{stamp}.md"'},
        )
    return export_service.to_json(entries)


@router.post("/import", response_model=ImportResult)
def import_entries(document: dict[str, Any], db: Db) -> ImportResult:
    """Load entries from a JSON export. Entries already in the log are skipped."""
    if document.get("format") != "pcdoctor-worklog" or not isinstance(
        document.get("entries"), list
    ):
        raise HTTPException(status_code=400, detail="This is not a PC Doctor work-log export.")
    existing = {(e.occurred_on, e.title, e.symptoms) for e in db.scalars(select(WorkLogEntry))}
    imported = skipped = 0
    for number, raw in enumerate(document["entries"], 1):
        if not isinstance(raw, dict):
            raise HTTPException(status_code=400, detail=f"Entry {number} is not an object.")
        try:
            stage_since = parse_stage_since(raw.get("stage_since"))
        except ValueError:
            raise HTTPException(
                status_code=400,
                detail=f"Entry {number}: stage_since: not a date and time.",
            ) from None
        try:
            fields = WorkLogCreate.model_validate({**raw, "run_id": None})
        except ValidationError as error:
            message = error.errors()[0]
            where = ".".join(str(part) for part in message["loc"])
            raise HTTPException(
                status_code=400,
                detail=f"Entry {number}: {where}: {message['msg']}",
            ) from None
        key = (fields.occurred_on or date.today(), fields.title, fields.symptoms)
        if key in existing:
            skipped += 1
            continue
        entry = WorkLogEntry()
        apply(db, entry, fields)
        if stage_since is None:
            # An export from before the board: the job has been where it is
            # since the day it came in, not since today. Otherwise every old
            # closed job would show as picked up this week.
            stage_since = min(datetime.combine(entry.occurred_on, time(), UTC), utcnow())
        entry.stage_since = stage_since
        db.add(entry)
        existing.add(key)
        imported += 1
    db.commit()
    return ImportResult(imported=imported, skipped=skipped)


@router.get("/{entry_id}", response_model=WorkLogOut)
def read_entry(entry_id: DbId, db: Db) -> WorkLogOut:
    return out(get_entry(db, entry_id))


@router.put("/{entry_id}", response_model=WorkLogOut)
def update_entry(entry_id: DbId, fields: WorkLogUpdate, db: Db) -> WorkLogOut:
    entry = get_entry(db, entry_id)
    apply(db, entry, fields)
    entry.is_demo = False  # once edited it is the user's own entry
    db.commit()
    db.refresh(entry)
    return out(entry)


@router.patch("/{entry_id}/report", response_model=WorkLogOut)
def save_report(entry_id: DbId, fields: ServiceReportFields, db: Db) -> WorkLogOut:
    """Save what was typed on the customer service report with this entry:
    the customer's name, the device, the work done (the entry's fix) and the
    notes for the customer. Fields that are not sent stay as they are."""
    entry = get_entry(db, entry_id)
    for name, value in fields.model_dump(exclude_unset=True).items():
        if value is not None:
            setattr(entry, name, value)
    entry.is_demo = False
    db.commit()
    db.refresh(entry)
    return out(entry)


@router.patch("/{entry_id}/stage", response_model=WorkLogOut)
def move_stage(entry_id: DbId, move: StageMove, db: Db) -> WorkLogOut:
    """Move a job on the board. The status (fixed or not) is left as it is."""
    entry = get_entry(db, entry_id)
    set_stage(entry, move.stage)
    db.commit()
    db.refresh(entry)
    return out(entry)


@router.delete("/{entry_id}", status_code=204)
def delete_entry(entry_id: DbId, db: Db) -> None:
    db.delete(get_entry(db, entry_id))
    db.commit()
