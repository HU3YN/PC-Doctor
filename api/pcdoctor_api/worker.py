"""The analysis worker: takes jobs the upload service queued and does the
slow part (unpack, analyse, store).

    python -m pcdoctor_api.worker

Needs PCDOCTOR_REDIS_URL and the same database and data folder as the API.
Run as many copies as you like: each job is taken by exactly one of them.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import signal
import time
from datetime import datetime
from pathlib import Path
from typing import Any

from sqlalchemy import select
from sqlalchemy.orm import Session

from . import metrics
from .config import Settings, get_settings
from .db import get_db, migrate, utcnow
from .models import ShareKey
from .services import ingest, notify

JOBS_KEY = "pcdoctor:jobs"
# How long one wait for a job lasts, and the socket timeout, which must be
# longer: redis-py 8 sets a 5 s socket timeout by default, so an idle 5 s wait
# ended in TimeoutError. The worker then logged "Redis is not reachable",
# slept 3 s and never marked itself alive, so after 120 s of quiet the
# "worker down" alert fired on a healthy worker (found in a load test,
# 2026-12-08).
POLL_SECONDS = 5
SOCKET_TIMEOUT_SECONDS = 15


def redis_client(url: str) -> Any:
    import redis

    return redis.Redis.from_url(
        url, socket_timeout=SOCKET_TIMEOUT_SECONDS, socket_connect_timeout=5
    )


JOB_PREFIX = "pcdoctor:job:"
JOB_TTL_SECONDS = 24 * 3600
_SAFE_NAME = re.compile(r"[A-Za-z0-9_-]{8,64}\.zip")
_HASH = re.compile(r"[0-9a-f]{64}")


def process_job(db: Session, settings: Settings, job: dict[str, Any]) -> dict[str, str]:
    """Handle one job and return its final state. Never raises for a bad job:
    the queue is filled by another service, so its contents are checked too."""
    name = str(job.get("file") or "")
    share_hash = str(job.get("share_hash") or "")
    if not _SAFE_NAME.fullmatch(name) or not _HASH.fullmatch(share_hash):
        return {"status": "failed", "error": "The upload job was malformed."}
    path = settings.spool / name
    try:
        data = path.read_bytes()
    except OSError:
        return {"status": "failed", "error": "The uploaded file was no longer available."}
    try:
        if hashlib.sha256(data).hexdigest() != job.get("sha256"):
            return {"status": "failed", "error": "The uploaded file was damaged in storage."}
        label = str(job.get("label") or "")[:200]
        result = ingest.ingest(db, settings, data, label=label, source="guest")
        # The uploader holds the key; only its hash ever reaches us. A key of
        # its own for every upload, so an earlier link to the same run stays.
        own_label = result.run.label if result.created else label.strip()
        if db.scalar(select(ShareKey.id).where(ShareKey.key_hash == share_hash)) is None:
            db.add(ShareKey(run=result.run, key_hash=share_hash, label=own_label))
        db.commit()
        if result.created:
            notify.new_guest_run(settings, result.run)
    except ingest.UploadError as error:
        return {"status": "failed", "error": str(error)}
    finally:
        path.unlink(missing_ok=True)
    queued = job.get("queued_at")
    if isinstance(queued, str):
        try:
            waited = (
                utcnow() - datetime.fromisoformat(queued.replace("Z", "+00:00"))
            ).total_seconds()
            metrics.UPLOAD_TO_DIAGNOSIS.observe(max(0.0, waited))
        except ValueError:
            pass
    return {"status": "done", "run_id": result.run.id}


SPOOL_MAX_AGE_SECONDS = JOB_TTL_SECONDS
SWEEP_EVERY_SECONDS = 600


def sweep_spool(spool: Path, max_age: float = SPOOL_MAX_AGE_SECONDS) -> int:
    """Delete spool files older than ``max_age`` and return how many.

    The worker deletes each upload once its job is done, but a file whose job
    never runs stays: Redis lost the queue, a worker was stopped mid-job, or
    the upload service was stopped while writing (``.incoming-*``). After a
    day the job's state has expired too, so nobody is waiting for it. Only
    plain files are touched, never links or folders.
    """
    cutoff = time.time() - max_age
    removed = 0
    try:
        entries = list(os.scandir(spool))
    except OSError:
        return 0
    for entry in entries:
        try:
            if not entry.is_file(follow_symlinks=False):
                continue
            if entry.stat(follow_symlinks=False).st_mtime >= cutoff:
                continue
            os.unlink(entry.path)
            removed += 1
        except OSError:
            continue  # another worker got there first, or it is not ours to delete
    return removed


def handle(redis_client: Any, raw: bytes | str, settings: Settings) -> dict[str, str]:
    try:
        job = json.loads(raw)
        if not isinstance(job, dict):
            raise ValueError
    except ValueError:
        metrics.JOBS.labels("malformed").inc()
        return {"status": "failed", "error": "The upload job was malformed."}
    db = next(get_db())
    try:
        state = process_job(db, settings, job)
    except Exception as error:  # noqa: BLE001 - one bad job must not stop the worker
        db.rollback()
        print(f"worker: job failed unexpectedly: {error.__class__.__name__}: {error}", flush=True)
        state = {"status": "failed", "error": "The run could not be analysed."}
    finally:
        db.close()
    metrics.JOBS.labels(state["status"]).inc()
    job_id = str(job.get("id") or "")
    if re.fullmatch(r"[A-Za-z0-9_-]{8,64}", job_id):
        save_state(redis_client, JOB_PREFIX + job_id, json.dumps(state))
    return state


def save_state(redis_client: Any, key: str, value: str, tries: int = 5) -> bool:
    """Store a finished job's state for the status poll. The run is already
    saved; a short Redis drop must not stop the worker or lose the state
    (review 2026-12-15: it did both), so this retries for a few seconds."""
    import redis

    for attempt in range(tries):
        try:
            redis_client.set(key, value, ex=JOB_TTL_SECONDS)
            return True
        except redis.RedisError as error:
            if attempt == tries - 1:
                print(
                    f"worker: could not store the job state ({error.__class__.__name__}); "
                    "the run itself is saved",
                    flush=True,
                )
                return False
            time.sleep(0.5 * (attempt + 1))
    return False


def main() -> None:
    import redis
    from prometheus_client import start_http_server

    settings = get_settings()
    if not settings.redis_url:
        raise SystemExit("Set PCDOCTOR_REDIS_URL to run the worker.")
    settings.spool.mkdir(parents=True, exist_ok=True)
    if settings.auto_migrate:
        migrate()
    client = redis_client(settings.redis_url)
    start_http_server(9101)  # metrics, for Prometheus

    running = True

    def stop(*_: object) -> None:
        nonlocal running
        running = False  # finish the job in hand, then leave

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    print("PC Doctor worker: waiting for jobs", flush=True)
    next_sweep = 0.0
    while running:
        if time.monotonic() >= next_sweep:
            removed = sweep_spool(settings.spool)
            if removed:
                print(f"worker: removed {removed} old file(s) from the spool", flush=True)
            next_sweep = time.monotonic() + SWEEP_EVERY_SECONDS
        try:
            item = client.blpop([JOBS_KEY], timeout=POLL_SECONDS)
            metrics.WORKER_UP.set_to_current_time()
        except redis.RedisError as error:
            print(
                f"worker: Redis is not reachable ({error.__class__.__name__}); retrying", flush=True
            )
            time.sleep(3)
            continue
        if item is not None:
            state = handle(client, item[1], settings)
            print(f"worker: job {state['status']}", flush=True)


if __name__ == "__main__":
    main()
