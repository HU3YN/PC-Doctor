"""The Test center routes (routers/bench.py, services/bench.py)."""

from __future__ import annotations

import io
import json
import os
import stat
from datetime import UTC, datetime, timedelta

import pytest
from fastapi.testclient import TestClient

from pcdoctor_api.config import get_settings
from pcdoctor_api.routers import bench as bench_router
from pcdoctor_api.services import bench

LOCAL = {"host": "127.0.0.1:8080"}
NOT_THIS_PC = "Tests can only be started from the PC Doctor on this PC."


def _iso(moment: datetime) -> str:
    return moment.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%S.%f0Z")  # 7 digits, like .NET


def _status(**overrides) -> dict:
    return {
        "v": 1,
        "updated_at": _iso(datetime.now(UTC)),
        "app_version": "1.2.0",
        "busy": False,
        "job": None,
        "history": [],
        **overrides,
    }


@pytest.fixture
def folder(tmp_path, monkeypatch):
    """A bench folder as the PC Doctor window makes it, set for the server."""
    path = tmp_path / "bench"
    (path / "requests").mkdir(parents=True)
    (path / "jobs").mkdir()
    monkeypatch.setenv("PCDOCTOR_BENCH_DIR", str(path))
    get_settings.cache_clear()
    bench_router.request_limit.reset()
    yield path
    get_settings.cache_clear()


def write_status(folder, status) -> None:
    (folder / "status.json").write_text(
        status if isinstance(status, str) else json.dumps(status), encoding="utf-8"
    )


@pytest.fixture
def this_pc(client, folder):
    """The master's browser on this PC: loopback, a local Host, signed in."""
    with TestClient(client.app, client=("127.0.0.1", 50000), cookies=client.cookies) as browser:
        browser.headers.update(LOCAL)
        yield browser


def requests_in(folder) -> list[dict]:
    files = sorted((folder / "requests").iterdir())
    return [json.loads(f.read_text(encoding="ascii")) for f in files]


# --- GET /api/bench ------------------------------------------------------


def test_off_when_the_window_did_not_set_a_folder(client):
    assert client.get("/api/bench").json() == {
        "available": False,
        "can_start": False,
        "status": None,
    }


def test_available_only_while_the_status_is_fresh(this_pc, folder, client):
    assert this_pc.get("/api/bench").json()["available"] is False  # no status.json yet
    write_status(folder, _status())
    answer = this_pc.get("/api/bench").json()
    assert answer["available"] is True and answer["can_start"] is True
    assert answer["status"]["busy"] is False and answer["status"]["app_version"] == "1.2.0"
    assert answer["status"]["updated_at"].endswith("Z")
    # The master on another PC sees it, but cannot start anything.
    other = client.get("/api/bench").json()
    assert other["available"] is True and other["can_start"] is False
    # 16 s old: the window is not running (or hung).
    write_status(folder, _status(updated_at=_iso(datetime.now(UTC) - timedelta(seconds=16))))
    assert this_pc.get("/api/bench").json() == {
        "available": False,
        "can_start": False,
        "status": None,
    }
    write_status(folder, _status(updated_at=_iso(datetime.now(UTC) + timedelta(minutes=5))))
    assert this_pc.get("/api/bench").json()["available"] is False
    write_status(folder, _status(updated_at="2026-12-20T10:00:00+01:00"))  # long ago
    assert this_pc.get("/api/bench").json()["available"] is False


@pytest.mark.parametrize(
    "content",
    [
        "",
        "not json",
        "[]",
        '{"v": 2}',
        json.dumps(_status(busy="yes")),
        json.dumps(_status(updated_at="yesterday")),
        '{"v": 1, "busy": false, "updated_at": NaN}',
    ],
)
def test_a_broken_status_file_means_not_available(this_pc, folder, content):
    write_status(folder, content)
    assert this_pc.get("/api/bench").json()["available"] is False


@pytest.mark.parametrize("first", ["torn", "locked"])
def test_a_status_caught_mid_write_is_read_again(folder, monkeypatch, first):
    """The window copies status.json over the old one when the server has
    it open (it cannot replace it then), so a read can catch it half
    written, or locked for a moment. One such read used to make the Test
    center say the window was not running, mid-test."""
    whole = json.dumps(_status(busy=True)).encode()
    write_status(folder, whole.decode())
    real_open = bench.Path.open
    reads = []

    def flaky_open(self, *args, **kwargs):
        if self.name == "status.json" and not reads:
            reads.append(first)
            if first == "locked":
                raise PermissionError(13, "The process cannot access the file")
            return io.BytesIO(whole[: len(whole) // 2])
        return real_open(self, *args, **kwargs)

    monkeypatch.setattr(bench.Path, "open", flaky_open)
    monkeypatch.setattr(bench, "RETRY_SECONDS", 0.0)
    status = bench.read_status(folder)
    assert reads == [first]
    assert status is not None and status["busy"] is True


def test_a_huge_status_file_is_not_read(this_pc, folder):
    write_status(folder, _status(history=[{"label": "x" * 1000}] * 400))
    assert (folder / "status.json").stat().st_size > bench.MAX_STATUS_BYTES
    assert this_pc.get("/api/bench").json()["available"] is False


def test_a_folder_that_is_not_absolute_is_ignored(client, monkeypatch, tmp_path):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "bench").mkdir()
    write_status(tmp_path / "bench", _status())
    monkeypatch.setenv("PCDOCTOR_BENCH_DIR", "bench")
    get_settings.cache_clear()
    try:
        assert client.get("/api/bench").json()["available"] is False
    finally:
        get_settings.cache_clear()


def test_the_status_is_checked_field_by_field(this_pc, folder):
    progress = {
        "v": 1,
        "kind": "cpu",
        "phase": "Running\x00 the\nload C:\\Users\\huey\\AppData\\x.log",
        "percent": 42.123456,
        "elapsed_s": 30,
        "remaining_s": 270,
        "live": {
            "threads": 16,
            "units_per_s": 1.5e9,
            "errors": 0,
            "cpu_temp_c": 81.5,
            "cpu_power_w": float("inf"),  # written as Infinity: refused below
            "cpu_clock_mhz": "5200",
            "load": "vector",
            "computer": "HUEY-PC",
        },
        "done": False,
        "secret": "x",
    }
    raw = _status(
        busy=False,  # an active job makes it busy anyway
        app_version="1.2.0; rm -rf",
        job={
            "id": "1b2c3d4e-0000-4000-8000-000000000001",
            "kind": "cpu",
            "label": "CPU load test" + "!" * 200,
            "started_at": "2026-12-20T09:59:00Z",
            "state": "running",
            "progress": progress,
            "run_id": "../../etc",
            "run_url": "https://evil.example/runs/x",
            "error": None,
            "steps": [{"id": "check", "state": "running"}],
            "path": "C:\\Users\\huey",
        },
        history=[
            {
                "id": "a1",
                "kind": "disk",
                "label": "Disk test",
                "finished_at": "2026-12-20T09:00:00Z",
                "state": "done",
                "run_id": "abc_123",
                "run_url": "/runs/abc_123",
            },
            {"id": "a2", "kind": "disk", "state": "running"},  # not finished: dropped
            {"id": "a3", "kind": "rm -rf", "state": "done"},  # unknown kind: dropped
            {
                "id": "a4",
                "kind": "memory",
                "state": "failed",
                "run_id": "r9",
                "run_url": "/runs/r9?x=1",
            },
        ]
        + [{"id": f"h{n}", "kind": "check", "state": "done"} for n in range(20)],
        extra="ignored",
    )
    text = json.dumps(raw).replace('"cpu_power_w": Infinity', '"cpu_power_w": 1e999')
    write_status(folder, text)
    status = this_pc.get("/api/bench").json()["status"]
    assert set(status) == {"v", "updated_at", "app_version", "busy", "job", "history"}
    assert status["busy"] is True and status["app_version"] is None
    job = status["job"]
    assert set(job) == {
        "id",
        "kind",
        "label",
        "started_at",
        "state",
        "progress",
        "run_id",
        "run_url",
        "error",
        "steps",
    }
    assert len(job["label"]) == 80 and job["label"].endswith("...")
    assert job["run_id"] is None and job["run_url"] is None
    assert job["steps"] is None  # only a workup has steps
    shown = job["progress"]
    assert shown["phase"] == "Running the load [folder]"
    assert "huey" not in json.dumps(status) and "HUEY" not in json.dumps(status)
    assert shown["percent"] == 42.123
    assert shown["live"] == {
        "threads": 16,
        "units_per_s": 1.5e9,
        "errors": 0,
        "cpu_temp_c": 81.5,
        "cpu_power_w": None,
        "cpu_clock_mhz": None,
        "load": "vector",
    }
    assert "secret" not in shown and shown["outcome"] is None and shown["zip"] is None
    history = status["history"]
    assert len(history) <= bench.MAX_HISTORY
    assert history[0] == {
        "id": "a1",
        "kind": "disk",
        "label": "Disk test",
        "finished_at": "2026-12-20T09:00:00Z",
        "state": "done",
        "run_id": "abc_123",
        "run_url": "/runs/abc_123",
    }
    assert [h["id"] for h in history[:2]] == ["a1", "a4"]
    assert history[1]["run_url"] == "/runs/r9"  # built from the id, not the bad URL


def test_a_workup_keeps_its_steps_and_each_kind_its_own_numbers():
    finished = {
        "v": 1,
        "kind": "disk",
        "phase": "Done",
        "percent": 100,
        "elapsed_s": 61.0,
        "remaining_s": 0,
        "live": {"test": "seq_read", "mb_s": 3500.2, "iops": 12, "errors": 0, "x": 1},
        "done": True,
        "outcome": "ok",
        "message": "Saved to D:\\PCDoctor\\runs",
        "zip": "PCDoctor-disktest-20261219-155818.zip",
    }
    network = {
        "v": 1,
        "kind": "network",
        "phase": "Pinging",
        "percent": None,
        "elapsed_s": 5,
        "remaining_s": None,
        "live": {
            "targets": [
                {"name": "router", "last_ms": 2, "loss_pct": 0, "median_ms": 1.5},
                {"name": "192.168.1.1", "last_ms": 2},
                "junk",
            ],
            "wifi_signal_pct": 140,
            "ssid": "Shop WiFi",
        },
        "done": False,
    }
    status = bench.clean_status(
        _status(
            busy=True,
            job={
                "id": "w1",
                "kind": "workup",
                "label": "Full bench workup",
                "started_at": "2026-12-20T09:59:00.1234567+00:00",
                "state": "running",
                "progress": None,
                "steps": [
                    {"id": "check", "label": "Check", "state": "passed", "run_id": "r1"},
                    {"id": "disk", "label": "Disk", "state": "passed", "progress": finished},
                    {"id": "network", "state": "running", "progress": network},
                    {"id": "network", "state": "pending"},  # twice: dropped
                    {"id": "gpu", "state": "pending"},  # unknown: dropped
                    {"id": "memory", "state": "exploded"},
                ],
            },
        )
    )
    job = status["job"]
    assert job["started_at"] == "2026-12-20T09:59:00Z"
    assert [s["id"] for s in job["steps"]] == ["check", "disk", "network", "memory"]
    assert job["steps"][3]["state"] == "pending" and job["steps"][2]["label"] == "network"
    disk = job["steps"][1]["progress"]
    assert disk["live"] == {"test": "seq_read", "mb_s": 3500.2, "iops": 12, "errors": 0}
    assert disk["elapsed_s"] == 61 and disk["outcome"] == "ok"
    assert disk["message"] == "Saved to [folder]"
    assert disk["zip"] == "PCDoctor-disktest-20261219-155818.zip"
    net = job["steps"][2]["progress"]["live"]
    assert net == {
        "targets": [{"name": "router", "last_ms": 2, "loss_pct": 0, "median_ms": 1.5}],
        "wifi_signal_pct": None,
    }
    for bad_zip in ("..\\x.zip", "C:\\runs\\a.zip", "a/b.zip", "a.zip.exe"):
        assert bench.clean_progress({**finished, "zip": bad_zip})["zip"] is None
    memory = bench.clean_progress(
        {
            "v": 1,
            "kind": "memory",
            "live": {"pass": 2, "passes_min": 4, "pattern": "walking ones", "gb_s": 9.5},
        }
    )
    assert memory["live"]["pattern"] == "walking ones" and memory["live"]["errors"] is None
    assert memory["elapsed_s"] == 0 and memory["phase"] is None
    assert bench.clean_progress({"v": 1, "kind": "check", "live": {"step": "events"}})["live"] == {
        "step": "events"
    }
    assert bench.clean_progress({"v": 1, "kind": "gpu"}) is None
    assert (
        bench.clean_progress({"v": 1, "kind": "cpu", "live": {"errors": True}})["live"]["errors"]
        is None
    )


# --- Who may start and stop ----------------------------------------------


def test_a_guest_and_a_member_cannot_use_the_test_center(client, guest, folder):
    write_status(folder, _status())
    with TestClient(client.app, client=("127.0.0.1", 50000)) as stranger:
        stranger.headers.update(LOCAL)
        assert stranger.get("/api/bench").status_code == 401
        assert stranger.post("/api/bench/start", json={"kind": "check"}).status_code == 401
        assert stranger.post("/api/bench/stop", json={}).status_code == 401
        # A bad body from someone not signed in is still 401, not 422.
        assert stranger.post("/api/bench/start", json={"kind": "nope"}).status_code == 401
    member = _member_browser(client)
    assert member.get("/api/bench").status_code == 403
    assert member.post("/api/bench/start", json={"kind": "check"}).status_code == 403
    assert member.post("/api/bench/stop", json={}).status_code == 403
    assert requests_in(folder) == []


def _member_browser(client) -> TestClient:
    from pcdoctor_api import db
    from pcdoctor_api.models import Account
    from pcdoctor_api.services import auth

    database = next(db.get_db())
    try:
        account = Account(username="member1", password_hash="x", role="member")
        database.add(account)
        database.commit()
        token = auth.create_session(database, account)
    finally:
        database.close()
    browser = TestClient(client.app, client=("127.0.0.1", 50000))
    browser.cookies.set(auth.COOKIE, token)
    browser.headers.update(LOCAL)
    return browser


@pytest.mark.parametrize(
    "address, headers",
    [
        (("192.168.1.20", 50000), LOCAL),
        (("203.0.113.9", 50000), LOCAL),
        (("testclient", 50000), LOCAL),
        (("127.0.0.1", 50000), {**LOCAL, "X-Forwarded-For": "203.0.113.9"}),
        (("127.0.0.1", 50000), {**LOCAL, "X-Real-IP": ""}),
        (("127.0.0.1", 50000), {**LOCAL, "Forwarded": "for=1.2.3.4"}),
        (("127.0.0.1", 50000), {**LOCAL, "X-Forwarded-Host": "x"}),
        (("127.0.0.1", 50000), {"host": "evil.example:8080"}),  # DNS rebinding
        (("127.0.0.1", 50000), {"host": "192.168.1.20:8080"}),
    ],
)
def test_start_and_stop_only_from_this_pc(client, folder, address, headers):
    write_status(folder, _status())
    with TestClient(client.app, client=address, cookies=client.cookies) as browser:
        for path, body in (("/api/bench/start", {"kind": "check"}), ("/api/bench/stop", {})):
            answer = browser.post(path, json=body, headers=headers)
            assert answer.status_code == 403, (path, address, headers)
            assert answer.json()["detail"] == NOT_THIS_PC
        # Another PC gets 403 for a bad body too: the check comes first.
        bad = browser.post("/api/bench/start", json={"kind": "x"}, headers=headers)
        assert bad.status_code == 403
        # Reading is allowed, but it says it cannot start here.
        assert browser.get("/api/bench", headers=headers).json()["can_start"] is False
    assert requests_in(folder) == []


def test_ipv6_loopback_is_this_pc(client, folder):
    write_status(folder, _status())
    for address in ("::1", "::ffff:127.0.0.1"):
        with TestClient(client.app, client=(address, 50000), cookies=client.cookies) as browser:
            answer = browser.post("/api/bench/stop", json={}, headers={"host": "[::1]:8080"})
            assert answer.status_code == 202, answer.text


def test_a_trusted_proxy_turns_it_off(this_pc, folder, monkeypatch):
    write_status(folder, _status())
    monkeypatch.setenv("PCDOCTOR_TRUST_PROXY", "1")
    get_settings.cache_clear()
    assert this_pc.post("/api/bench/start", json={"kind": "check"}).status_code == 403
    assert this_pc.get("/api/bench").json()["can_start"] is False


# --- Starting and stopping -----------------------------------------------


def test_start_writes_one_request_file(this_pc, folder):
    write_status(folder, _status())
    answer = this_pc.post(
        "/api/bench/start", json={"kind": "disk", "options": {"drive": "d", "size_mb": 4096}}
    )
    assert answer.status_code == 202, answer.text
    reply = answer.json()
    assert set(reply) == {"accepted", "request_id"} and reply["accepted"] is True
    files = list((folder / "requests").iterdir())
    assert [f.name for f in files] == [f"{reply['request_id']}.json"]  # no .tmp left behind
    request = json.loads(files[0].read_text(encoding="ascii"))
    assert set(request) == {"v", "id", "action", "kind", "options", "requested_at"}
    assert request["v"] == 1 and request["id"] == reply["request_id"]
    assert request["action"] == "start" and request["kind"] == "disk"
    assert request["options"] == {"drive": "D", "size_mb": 4096}
    moment = datetime.strptime(request["requested_at"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)
    assert abs((datetime.now(UTC) - moment).total_seconds()) < 5
    if os.name == "posix":
        assert stat.S_IMODE(files[0].stat().st_mode) == 0o600


def test_options_left_out_are_left_to_the_window(this_pc, folder):
    write_status(folder, _status())
    for body in (
        {"kind": "check"},
        {"kind": "monitor", "options": {}},
        {"kind": "monitor", "options": {"temps": True}},
    ):
        assert this_pc.post("/api/bench/start", json=body).status_code == 202
    options = sorted((r["options"] for r in requests_in(folder)), key=len)
    assert options == [{}, {}, {"temps": True}]


@pytest.mark.parametrize(
    "body",
    [
        {"kind": "check"},
        {"kind": "monitor"},
        {"kind": "disk", "options": {"drive": "C", "size_mb": 1024}},
        {"kind": "network", "options": {"seconds": 1800}},
        {"kind": "cpu", "options": {"seconds": 60, "temps": True}},
        {"kind": "power", "options": {"seconds": 1800, "temps": False}},
        {"kind": "memory", "options": {"duration": "Standard"}},
        {"kind": "workup", "options": {"steps": ["check", "cpu", "memory"], "temps": True}},
        {"kind": "workup", "options": {"steps": ["check", "disk", "network", "cpu", "memory"]}},
    ],
)
def test_every_allowed_start(this_pc, folder, body):
    write_status(folder, _status())
    assert this_pc.post("/api/bench/start", json=body).status_code == 202
    [request] = requests_in(folder)
    assert request["kind"] == body["kind"] and request["options"] == body.get("options", {})


@pytest.mark.parametrize(
    "body",
    [
        {},
        {"kind": "format"},
        {"kind": "Check"},
        {"kind": "check", "options": {"anything": 1}},
        {"kind": "check", "extra": 1},
        {"kind": "check", "options": None},
        {"kind": "disk", "options": {"drive": "CD"}},
        {"kind": "disk", "options": {"drive": "C:"}},
        {"kind": "disk", "options": {"drive": "C\n"}},
        {"kind": "disk", "options": {"drive": "\x00"}},
        {"kind": "disk", "options": {"drive": "1"}},
        {"kind": "disk", "options": {"size_mb": 2048}},
        {"kind": "disk", "options": {"size_mb": "1024"}},
        {"kind": "disk", "options": {"size_mb": 1024.0}},
        {"kind": "disk", "options": {"path": "C:\\"}},
        {"kind": "network", "options": {"seconds": 121}},
        {"kind": "network", "options": {"seconds": True}},
        {"kind": "cpu", "options": {"seconds": 59}},
        {"kind": "cpu", "options": {"temps": "yes"}},
        {"kind": "cpu", "options": {"temps": 1}},
        {"kind": "power", "options": {"seconds": None}},
        {"kind": "memory", "options": {"duration": "quick"}},
        {"kind": "memory", "options": {"duration": "Extended"}},
        {"kind": "workup", "options": {"steps": []}},
        {"kind": "workup", "options": {"steps": ["memory", "check"]}},
        {"kind": "workup", "options": {"steps": ["check", "check"]}},
        {"kind": "workup", "options": {"steps": ["check", "gpu"]}},
        {"kind": "workup", "options": {"steps": "check"}},
        {"kind": "monitor", "options": {"seconds": 60}},
    ],
)
def test_bad_options_are_refused(this_pc, folder, body):
    write_status(folder, _status())
    assert this_pc.post("/api/bench/start", json=body).status_code == 422
    assert requests_in(folder) == []


def test_stop_takes_an_empty_body_only(this_pc, folder):
    write_status(folder, _status(busy=True))
    assert this_pc.post("/api/bench/stop", json={"kind": "x"}).status_code == 422
    answer = this_pc.post("/api/bench/stop", json={})
    assert answer.status_code == 202
    [request] = requests_in(folder)
    assert request == {"v": 1, "id": answer.json()["request_id"], "action": "stop"}


def test_no_start_while_busy(this_pc, folder):
    write_status(folder, _status(busy=True))
    answer = this_pc.post("/api/bench/start", json={"kind": "check"})
    assert answer.status_code == 409
    running = {"id": "j1", "kind": "memory", "state": "waiting_for_admin"}
    write_status(folder, _status(busy=False, job=running))  # an active job is busy
    assert this_pc.post("/api/bench/start", json={"kind": "check"}).status_code == 409
    finished = {"id": "j1", "kind": "memory", "state": "done", "run_id": "r1"}
    write_status(folder, _status(busy=False, job=finished))
    assert this_pc.post("/api/bench/start", json={"kind": "check"}).status_code == 202


def test_no_request_when_the_window_is_not_running(this_pc, folder):
    for path, body in (("/api/bench/start", {"kind": "check"}), ("/api/bench/stop", {})):
        assert this_pc.post(path, json=body).status_code == 503  # no status.json
    write_status(folder, _status(updated_at=_iso(datetime.now(UTC) - timedelta(minutes=1))))
    assert this_pc.post("/api/bench/start", json={"kind": "check"}).status_code == 503
    write_status(folder, _status())
    (folder / "requests").rmdir()
    assert this_pc.post("/api/bench/start", json={"kind": "check"}).status_code == 503


def test_start_and_stop_are_rate_limited(this_pc, folder):
    write_status(folder, _status())
    answers = [this_pc.post("/api/bench/stop", json={}).status_code for _ in range(11)]
    assert answers == [202] * 10 + [429]
    assert this_pc.post("/api/bench/start", json={"kind": "check"}).status_code == 429


# --- The request file itself ---------------------------------------------


def test_a_request_never_replaces_or_follows_a_file(tmp_path, monkeypatch):
    folder = tmp_path / "bench"
    (folder / "requests").mkdir(parents=True)
    target = tmp_path / "victim.txt"
    target.write_text("keep me", encoding="utf-8")
    fixed = "00000000-0000-4000-8000-000000000000"

    class Fixed:
        def __str__(self) -> str:
            return fixed

    monkeypatch.setattr(bench.uuid, "uuid4", Fixed)
    # A link waiting at the temporary name is not followed.
    (folder / "requests" / f".{fixed}.tmp").symlink_to(target)
    with pytest.raises(FileExistsError):
        bench.write_request(folder, {"action": "stop"})
    assert target.read_text(encoding="utf-8") == "keep me"
    (folder / "requests" / f".{fixed}.tmp").unlink()
    # A file already at the final name is not replaced.
    (folder / "requests" / f"{fixed}.json").write_text("first", encoding="utf-8")
    with pytest.raises(FileExistsError):
        bench.write_request(folder, {"action": "stop"})
    assert (folder / "requests" / f"{fixed}.json").read_text(encoding="utf-8") == "first"
    assert not (folder / "requests" / f".{fixed}.tmp").exists()


def test_a_linked_folder_is_not_used(tmp_path):
    real = tmp_path / "real"
    (real / "requests").mkdir(parents=True)
    write_status(real, _status())
    linked = tmp_path / "linked"
    linked.symlink_to(real, target_is_directory=True)
    assert bench.read_status(linked) is None
    with pytest.raises(bench.NotRunning):
        bench.write_request(linked, {"action": "stop"})
    other = tmp_path / "other"
    other.mkdir()
    (other / "requests").symlink_to(real / "requests", target_is_directory=True)
    with pytest.raises(bench.NotRunning):
        bench.write_request(other, {"action": "stop"})
    assert list((real / "requests").iterdir()) == []
