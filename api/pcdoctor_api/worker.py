"""The analysis worker: takes jobs the upload service queued and does the
slow part (unpack, analyse, store).

    python -m pcdoctor_api.worker

Needs PCDOCTOR_REDIS_URL and the same database and data folder as the API.
Run as many copies as you like: each job is taken by exactly one of them.

A job is not popped off the queue but moved (BLMOVE) to this worker's own
processing list, and removed from it once its state is saved. A worker that
is killed mid-job leaves it there; the next worker to start or sweep finds
the list of a worker that stopped saying it is alive and settles the job:
"done" if the run was saved before the kill, otherwise "failed" with a
message to upload again. It is not re-run: the job may be what killed the
worker (out of memory, say), and re-running it would kill the next one.
"""

from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import secrets
import signal
import socket
import threading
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
# pcdoctor:jobs:processing:<worker>  the job a worker has in hand
# pcdoctor:worker:<worker>           set while that worker is alive
PROCESSING_PREFIX = "pcdoctor:jobs:processing:"
ALIVE_PREFIX = "pcdoctor:worker:"
# A worker renews its alive key every ALIVE_EVERY_SECONDS, from a thread, so
# a long job does not let it lapse. Its processing list is taken over only
# after the key has been gone for ALIVE_TTL_SECONDS.
ALIVE_TTL_SECONDS = 120
ALIVE_EVERY_SECONDS = 15
# How often a worker looks for jobs that stopped workers left.
RECOVER_EVERY_SECONDS = 60
STOPPED_MID_JOB = (
    "The analysis stopped before it finished (the worker was restarted). Upload the run again."
)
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
_JOB_ID = re.compile(r"[A-Za-z0-9_-]{8,64}")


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


def handle(
    redis_client: Any, raw: bytes | str, settings: Settings, processing: str | None = None
) -> dict[str, str]:
    """Run one job and save its state. With ``processing`` (the list the job
    was moved to), the job is removed from it once the state is saved; if the
    state could not be saved it stays, for recover_jobs to settle later."""
    import redis

    state, saved = _run_and_save(redis_client, raw, settings)
    if processing is not None and saved:
        try:
            redis_client.lrem(processing, 1, raw)
        except redis.RedisError as error:  # recover_jobs removes it later
            print(
                f"worker: could not clear a finished job ({error.__class__.__name__})", flush=True
            )
    return state


def _run_and_save(
    redis_client: Any, raw: bytes | str, settings: Settings
) -> tuple[dict[str, str], bool]:
    try:
        job = json.loads(raw)
        if not isinstance(job, dict):
            raise ValueError
    except ValueError:
        metrics.JOBS.labels("malformed").inc()
        return {"status": "failed", "error": "The upload job was malformed."}, True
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
    if re.fullmatch(_JOB_ID, job_id):
        return state, save_state(redis_client, JOB_PREFIX + job_id, json.dumps(state))
    return state, True  # nobody can ask about it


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


def new_worker_id() -> str:
    """Unique for every start, so a restarted worker never takes over (or
    mistakes for its own) the list it left behind."""
    host = re.sub(r"[^A-Za-z0-9_.-]", "-", socket.gethostname())[:40] or "worker"
    return f"{host}-{os.getpid()}-{secrets.token_hex(4)}"


def mark_alive(redis_client: Any, worker_id: str) -> None:
    redis_client.set(ALIVE_PREFIX + worker_id, "1", ex=ALIVE_TTL_SECONDS)


def settle_stopped_job(
    redis_client: Any, raw: bytes | str, settings: Settings
) -> dict[str, str] | None:
    """Give a job that a stopped worker had in hand its final state, and
    return it (None when there was nothing to settle). Never re-runs it."""
    try:
        job = json.loads(raw)
    except ValueError:
        return None
    if not isinstance(job, dict):
        return None
    job_id = str(job.get("id") or "")
    if not _JOB_ID.fullmatch(job_id):
        return None
    current = redis_client.get(JOB_PREFIX + job_id)
    if current is None:
        return None  # expired: nobody is waiting for it
    try:
        if json.loads(current).get("status") != "queued":
            return None  # settled before the worker stopped
    except (ValueError, AttributeError):
        pass
    share_hash = str(job.get("share_hash") or "")
    run_id = None
    if _HASH.fullmatch(share_hash):
        db = next(get_db())
        try:
            # The key is committed with the run, so if it is there the run
            # was saved and the uploader's link works.
            run_id = db.scalar(select(ShareKey.run_id).where(ShareKey.key_hash == share_hash))
        finally:
            db.close()
    if run_id is not None:
        state = {"status": "done", "run_id": run_id}
    else:
        state = {"status": "failed", "error": STOPPED_MID_JOB}
    name = str(job.get("file") or "")
    if _SAFE_NAME.fullmatch(name):
        (settings.spool / name).unlink(missing_ok=True)
    metrics.JOBS.labels(state["status"]).inc()
    save_state(redis_client, JOB_PREFIX + job_id, json.dumps(state))
    return state


def recover_jobs(redis_client: Any, settings: Settings, worker_id: str) -> int:
    """Settle the jobs left in processing lists: those of workers that are no
    longer alive, and this worker's own (call it between jobs, when its own
    list should be empty). Returns how many were settled.

    Each job is first moved into this worker's list with LMOVE, so two
    workers recovering at once never settle the same job, and one that is
    stopped while recovering leaves it for the next."""
    mine = PROCESSING_PREFIX + worker_id
    settled = 0
    for key in list(redis_client.scan_iter(match=PROCESSING_PREFIX + "*")):
        name = key.decode() if isinstance(key, bytes) else str(key)
        owner = name[len(PROCESSING_PREFIX) :]
        if owner != worker_id:
            if redis_client.exists(ALIVE_PREFIX + owner):
                continue
            while redis_client.lmove(name, mine, "LEFT", "RIGHT") is not None:
                pass
    for raw in redis_client.lrange(mine, 0, -1):
        if settle_stopped_job(redis_client, raw, settings) is not None:
            settled += 1
        redis_client.lrem(mine, 1, raw)
    return settled


def keep_alive(redis_client: Any, worker_id: str, stopped: threading.Event) -> None:
    while not stopped.wait(ALIVE_EVERY_SECONDS):
        try:
            mark_alive(redis_client, worker_id)
        except Exception:  # noqa: BLE001 - the main loop reports Redis trouble
            continue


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
    worker_id = new_worker_id()
    processing = PROCESSING_PREFIX + worker_id
    stopped = threading.Event()
    threading.Thread(target=keep_alive, args=(client, worker_id, stopped), daemon=True).start()

    running = True

    def stop(*_: object) -> None:
        nonlocal running
        running = False  # finish the job in hand, then leave

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    print("PC Doctor worker: waiting for jobs", flush=True)
    next_sweep = next_recovery = 0.0
    while running:
        try:
            mark_alive(client, worker_id)
            if time.monotonic() >= next_sweep:
                removed = sweep_spool(settings.spool)
                if removed:
                    print(f"worker: removed {removed} old file(s) from the spool", flush=True)
                next_sweep = time.monotonic() + SWEEP_EVERY_SECONDS
            if time.monotonic() >= next_recovery:
                try:
                    settled = recover_jobs(client, settings, worker_id)
                except redis.RedisError:
                    raise
                except Exception as error:  # noqa: BLE001 - try again at the next sweep
                    print(f"worker: could not settle stopped jobs ({error!r})", flush=True)
                    settled = 0
                if settled:
                    print(f"worker: settled {settled} job(s) a stopped worker left", flush=True)
                next_recovery = time.monotonic() + RECOVER_EVERY_SECONDS
            raw = client.blmove(JOBS_KEY, processing, POLL_SECONDS, "LEFT", "RIGHT")
            metrics.WORKER_UP.set_to_current_time()
        except redis.RedisError as error:
            print(
                f"worker: Redis is not reachable ({error.__class__.__name__}); retrying", flush=True
            )
            time.sleep(3)
            continue
        if raw is not None:
            state = handle(client, raw, settings, processing)
            print(f"worker: job {state['status']}", flush=True)
    stopped.set()
    with contextlib.suppress(redis.RedisError):
        client.delete(ALIVE_PREFIX + worker_id)  # nothing in hand: no need to wait for it


if __name__ == "__main__":
    main()
