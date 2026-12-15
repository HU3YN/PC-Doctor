"""Phase 3: the queue worker, metrics, and shared rate limits."""

from __future__ import annotations

import hashlib
import json

import pytest
from pcdoctor_analysis import synth

from pcdoctor_api import metrics
from pcdoctor_api.config import get_settings
from pcdoctor_api.services import auth
from pcdoctor_api.worker import JOB_PREFIX, handle, process_job


def queue_job(name: str = "healthy", **overrides) -> dict:
    """Do what the Go upload service does: store the file, describe the job."""
    settings = get_settings()
    settings.spool.mkdir(parents=True, exist_ok=True)
    data = synth.build(name).zip_bytes()
    (settings.spool / "job-0001.zip").write_bytes(data)
    return {
        "id": "job-0001",
        "file": "job-0001.zip",
        "label": "bench 3",
        "share_hash": auth.token_hash("the-private-key"),
        "sha256": hashlib.sha256(data).hexdigest(),
        "queued_at": "2026-11-13T10:00:00Z",
        **overrides,
    }


def test_worker_stores_the_run_and_the_uploader_can_open_it(client, guest, session):
    job = queue_job("cpu_overheat")
    db = session
    state = process_job(db, get_settings(), job)
    assert state["status"] == "done"
    assert not (get_settings().spool / job["file"]).exists()  # the spool is emptied
    shared = guest.get("/api/shared/the-private-key")
    assert shared.status_code == 200 and shared.json()["id"] == state["run_id"]
    listed = client.get("/api/runs").json()["items"]
    assert listed[0]["label"] == "bench 3" and listed[0]["verdict"] != "ok"


def test_worker_keeps_the_first_link_when_the_same_file_comes_again(client, guest, session):
    settings = get_settings()
    first = process_job(session, settings, queue_job("cpu_overheat"))
    again = queue_job(
        "cpu_overheat", label="second person", share_hash=auth.token_hash("second-key")
    )
    assert process_job(session, settings, again)["run_id"] == first["run_id"]
    assert guest.get("/api/shared/the-private-key").json()["label"] == "bench 3"
    assert guest.get("/api/shared/second-key").json()["label"] == "second person"


def test_worker_refuses_jobs_that_do_not_add_up(client, session):
    db = session
    settings = get_settings()
    assert process_job(db, settings, queue_job(sha256="0" * 64))["error"].startswith(
        "The uploaded file was damaged"
    )
    assert process_job(db, settings, queue_job(file="../../etc/passwd"))["status"] == "failed"
    assert process_job(db, settings, queue_job(share_hash="short"))["status"] == "failed"
    assert (
        process_job(db, settings, {"file": "missing-file.zip", "share_hash": "a" * 64})["status"]
        == "failed"
    )
    job = queue_job()
    (settings.spool / job["file"]).write_bytes(b"not a run")
    job["sha256"] = hashlib.sha256(b"not a run").hexdigest()
    assert "not a PC Doctor run" in process_job(db, settings, job)["error"]
    assert client.get("/api/runs").json()["total"] == 0


class FakeRedis:
    def __init__(self) -> None:
        self.values: dict[str, int | str] = {}
        self.expiry: dict[str, int] = {}
        self._queued: list | None = None

    def pipeline(self, transaction=True):  # noqa: ANN001
        self._queued = []
        return self

    def execute(self):
        queued, self._queued = self._queued or [], None
        return [call() for call in queued]

    def set(self, key, value, ex=None, nx=False):  # noqa: ANN001
        def run():
            if nx and key in self.values:
                return None
            self.values[key] = value
            if ex:
                self.expiry[key] = ex
            return True

        return self._queued.append(run) if self._queued is not None else run()

    def incr(self, key):  # noqa: ANN001
        def run():
            self.values[key] = int(self.values.get(key, 0)) + 1
            return self.values[key]

        return self._queued.append(run) if self._queued is not None else run()

    def expire(self, key, seconds):  # noqa: ANN001
        pass


def test_worker_records_the_job_state_for_the_uploader(client):
    redis = FakeRedis()
    state = handle(redis, json.dumps(queue_job()), get_settings())
    assert json.loads(redis.values[JOB_PREFIX + "job-0001"]) == state and state["status"] == "done"
    assert handle(redis, b"not json", get_settings())["status"] == "failed"


@pytest.mark.parametrize("token", ["local-metrics", "short", "LOCAL-METRICS"])
def test_a_guessable_metrics_token_turns_metrics_off(client, guest, monkeypatch, token):
    monkeypatch.setenv("PCDOCTOR_METRICS_TOKEN", token)
    get_settings.cache_clear()
    assert (
        guest.get("/api/metrics", headers={"Authorization": f"Bearer {token}"}).status_code == 404
    )


def test_metrics_need_the_token_and_do_not_exist_without_one(client, guest, monkeypatch):
    assert guest.get("/api/metrics").status_code == 404
    monkeypatch.setenv("PCDOCTOR_METRICS_TOKEN", "scrape-me-with-a-long-token")
    get_settings.cache_clear()
    assert guest.get("/api/metrics").status_code == 401
    assert client.get("/api/metrics").status_code == 401  # even the master: token only
    client.get("/api/runs/some-private-id")
    body = guest.get(
        "/api/metrics", headers={"Authorization": "Bearer scrape-me-with-a-long-token"}
    ).text
    assert "pcdoctor_http_requests_total" in body
    assert 'route="/api/runs/{run_id}"' in body and "some-private-id" not in body


def test_rate_limits_can_be_shared_through_redis(client, monkeypatch):
    limiter = auth.RateLimiter("test", limit=2, window=60)
    limiter._redis = fake = FakeRedis()
    assert [limiter.allow("1.2.3.4") for _ in range(3)] == [True, True, False]
    assert limiter.allow("5.6.7.8")
    # Every counter got its expiry in the same transaction that created it.
    assert fake.expiry == {"pcdoctor:limit:test:1.2.3.4": 60, "pcdoctor:limit:test:5.6.7.8": 60}

    class Broken:
        def pipeline(self, transaction=True):  # noqa: ANN001
            raise ConnectionError

    limiter._redis = Broken()  # Redis down: keep limiting, in memory
    assert [limiter.allow("9.9.9.9") for _ in range(3)] == [True, True, False]
    _ = metrics


def test_worker_socket_timeout_outlasts_the_wait_for_a_job():
    # redis-py 8's default socket timeout (5 s) equals the 5 s wait for a job,
    # so an idle worker got TimeoutError, logged "Redis is not reachable" and
    # stopped marking itself alive (load test, 2026-12-08).
    pytest.importorskip("redis")
    from pcdoctor_api.worker import POLL_SECONDS, redis_client

    kwargs = redis_client("redis://localhost:6379/0").connection_pool.connection_kwargs
    assert kwargs["socket_timeout"] > POLL_SECONDS


def test_spool_sweep_removes_only_old_plain_files(tmp_path):
    # Files whose job never ran stayed in the spool for ever (audit, 2026-12-10).
    import os
    import time

    from pcdoctor_api.worker import sweep_spool

    old = time.time() - 2 * 24 * 3600
    stale = tmp_path / "abcdefgh12.zip"
    half_written = tmp_path / ".incoming-123"
    fresh = tmp_path / "ijklmnop34.zip"
    folder = tmp_path / "folder"
    for path in (stale, half_written, fresh):
        path.write_bytes(b"x")
    folder.mkdir()
    outside = tmp_path.parent / f"{tmp_path.name}-outside.txt"
    outside.write_bytes(b"keep")
    link = tmp_path / "link.zip"
    link.symlink_to(outside)
    for path in (stale, half_written, folder, outside):
        os.utime(path, (old, old))
    os.utime(link, (old, old), follow_symlinks=False)

    assert sweep_spool(tmp_path) == 2
    assert not stale.exists() and not half_written.exists()
    assert fresh.exists() and folder.exists() and link.is_symlink() and outside.exists()
    assert sweep_spool(tmp_path / "missing") == 0


def test_the_same_file_stored_by_another_process_meanwhile_is_a_duplicate(
    client, session, monkeypatch
):
    # Two processes (an API copy and an upload worker, or two workers) can
    # both find no stored run for a file and both insert it. The second got
    # a unique-constraint error: the guest's job failed with no link
    # (reproduced with three processes, 2026-12-10). Forced here by storing
    # the same file from another session between the check and the commit.
    from pcdoctor_api import db
    from pcdoctor_api.config import get_settings
    from pcdoctor_api.models import Run
    from pcdoctor_api.services import ingest

    data = synth.build("whea_bluescreens").zip_bytes()
    real_apply = ingest.apply_result
    raced = []

    def apply_after_another_process_stored_it(run, result):
        if not raced:
            raced.append(True)
            other = next(db.get_db())
            try:
                assert ingest.ingest(other, get_settings(), data, source="guest").created
            finally:
                other.close()
        real_apply(run, result)

    monkeypatch.setattr(ingest, "apply_result", apply_after_another_process_stored_it)
    second = ingest.ingest(session, get_settings(), data, source="guest")
    assert raced and second.created is False
    assert session.query(Run).count() == 1
    assert len(list(get_settings().runs_dir.iterdir())) == 1


def test_a_short_redis_drop_does_not_lose_the_job_state(client, monkeypatch):
    # Review 2026-12-15: a Redis error while storing the state escaped
    # handle() and stopped the worker; the state was lost.
    import redis

    from pcdoctor_api import worker

    monkeypatch.setattr(worker.time, "sleep", lambda _s: None)

    class Flaky:
        def __init__(self, failures):
            self.failures, self.saved = failures, {}

        def set(self, key, value, ex=None):
            if self.failures:
                self.failures -= 1
                raise redis.ConnectionError("gone for a moment")
            self.saved[key] = value

    flaky = Flaky(2)
    state = handle(flaky, json.dumps(queue_job()), get_settings())
    assert state["status"] == "done"
    assert json.loads(next(iter(flaky.saved.values())))["status"] == "done"
    down = Flaky(99)
    assert handle(down, json.dumps(queue_job()), get_settings())["status"] == "done"
    assert down.saved == {}
