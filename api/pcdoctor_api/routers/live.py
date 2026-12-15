"""Live view of a capture while it runs (see services/live.py)."""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field
from starlette.concurrency import run_in_threadpool

from ..deps import Master
from ..services import auth as auth_service
from ..services import live

router = APIRouter(prefix="/api/live", tags=["live"])


class NewSession(BaseModel):
    label: str = Field(default="", max_length=200)


@router.post("", status_code=201)
def open_session(body: NewSession, _: Master) -> dict[str, Any]:
    """Start a live session. The token is shown once; only its hash is kept."""
    session, token = live.store.create(body.label.strip())
    return {
        **session.summary(),
        "token": token,
        "samples_path": f"/api/live/{token}/samples",
    }


@router.get("")
def list_sessions(_: Master) -> list[dict[str, Any]]:
    return [session.summary() for session in live.store.list()]


@router.get("/{session_id}")
def read_session(session_id: str, _: Master) -> dict[str, Any]:
    session = live.store.get(session_id)
    if session is None:
        raise HTTPException(status_code=404, detail="That live session has ended or expired.")
    return live.view(session)


@router.delete("/{session_id}", status_code=204)
def close_session(session_id: str, _: Master) -> None:
    if not live.store.delete(session_id):
        raise HTTPException(status_code=404, detail="That live session has ended or expired.")


@router.post("/{session_id}/benchmark", status_code=201)
def add_benchmark(session_id: str, body: dict[str, Any], _: Master) -> dict[str, Any]:
    """Keep a load test's result with the session: the graphics load test runs
    in the master's browser, which has no token. Checked like a "benchmark"
    line from the collector."""
    result = live.parse_benchmark(body)
    if result is None:
        raise HTTPException(status_code=400, detail="That is not a load test result.")
    if not live.store.add_benchmark(session_id, result):
        raise HTTPException(status_code=404, detail="That live session has ended or expired.")
    return result


@router.post("/{token}/samples")
async def add_samples(token: str, request: Request) -> dict[str, Any]:
    """Add samples to a live session. The token can add, and read nothing back:
    the answer only says how many lines were taken."""
    # Check the token before counting it: a counter per made-up token would
    # let anyone grow the limiter without bound and skip the limit by
    # changing the token (security audit, 2026-12-10). Only valid sessions,
    # at most live.MAX_SESSIONS, get a counter.
    if not await run_in_threadpool(live.store.knows, token):
        raise HTTPException(
            status_code=404, detail="This live link is not valid (or no longer is)."
        )
    if not live.ingest_limit.allow(auth_service.token_hash(token)):
        raise HTTPException(status_code=429, detail="Too many batches. Send about one a second.")
    declared = request.headers.get("content-length", "")
    if declared.isdigit() and int(declared) > live.MAX_BATCH_BYTES:
        raise HTTPException(status_code=413, detail="The batch is too large.")
    body = bytearray()
    async for chunk in request.stream():
        body += chunk
        if len(body) > live.MAX_BATCH_BYTES:
            raise HTTPException(status_code=413, detail="The batch is too large.")
    try:
        batch = live.parse_batch(bytes(body))
    except live.SampleError as error:
        raise HTTPException(status_code=400, detail=str(error)) from None
    session = await run_in_threadpool(live.store.add, token, batch)
    if session is None:
        # The same answer for a wrong token and an expired one.
        raise HTTPException(
            status_code=404, detail="This live link is not valid (or no longer is)."
        )
    return {
        "accepted": batch.accepted,
        "rejected": batch.rejected,
        "ended": session.ended,
    }
