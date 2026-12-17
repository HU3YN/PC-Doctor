"""The job board: a stage on each work-log entry, moved with buttons."""

from __future__ import annotations

from datetime import UTC, date, datetime, timedelta

import pytest

from pcdoctor_api import db as database
from pcdoctor_api.models import WorkLogEntry

from .conftest import entry


def create(client, **fields) -> dict:
    response = client.post("/api/worklog", json=entry(**fields))
    assert response.status_code == 201, response.text
    return response.json()


def move(client, entry_id: int, body: object):
    return client.patch(f"/api/worklog/{entry_id}/stage", json=body)


def backdate(client, entry_id: int, *, stage_days: int, occurred_days: int = 0) -> None:
    """Make an entry look older: in its stage for `stage_days` days."""
    db = next(database.get_db())
    try:
        row = db.get(WorkLogEntry, entry_id)
        row.stage_since = datetime.now(UTC) - timedelta(days=stage_days, hours=1)
        if occurred_days:
            row.occurred_on = date.today() - timedelta(days=occurred_days)
        db.commit()
    finally:
        db.close()


def cards(client) -> dict[int, dict]:
    response = client.get("/api/worklog/board")
    assert response.status_code == 200, response.text
    return {c["id"]: c for c in response.json()["cards"]}


def test_a_new_open_job_is_checked_in_and_a_closed_one_picked_up(client):
    opened = create(client)
    closed = create(client, title="Old job", status="fixed")
    assert opened["stage"] == "checked_in" and opened["stage_since"]
    assert closed["stage"] == "picked_up"
    explicit = create(client, title="Came in today", stage="diagnosing")
    assert explicit["stage"] == "diagnosing"


def test_moving_a_job_changes_the_stage_and_restarts_its_clock(client):
    saved = create(client)
    backdate(client, saved["id"], stage_days=5)
    before = client.get(f"/api/worklog/{saved['id']}").json()
    moved = move(client, saved["id"], {"stage": "waiting_parts"})
    assert moved.status_code == 200
    body = moved.json()
    assert body["stage"] == "waiting_parts" and body["status"] == "open"
    assert body["stage_since"] > before["stage_since"]
    # Moving to the stage it is already in keeps the clock.
    again = move(client, saved["id"], {"stage": "waiting_parts"}).json()
    assert again["stage_since"] == body["stage_since"]


@pytest.mark.parametrize(
    "body",
    [
        {"stage": "lost"},
        {"stage": ""},
        {},
        {"stage": "ready", "extra": 1},
        {"stage": None},
        "ready",
    ],
)
def test_a_bad_move_is_refused(client, body):
    saved = create(client)
    assert move(client, saved["id"], body).status_code == 422
    assert client.get(f"/api/worklog/{saved['id']}").json()["stage"] == "checked_in"


def test_a_nul_in_the_stage_is_dropped(client):
    saved = create(client)
    assert move(client, saved["id"], {"stage": "re\x00ady"}).json()["stage"] == "ready"


def test_moving_a_missing_job_is_404(client):
    assert move(client, 999, {"stage": "ready"}).status_code == 404


def test_an_edit_without_a_stage_keeps_it(client):
    saved = create(client)
    move(client, saved["id"], {"stage": "ready"})
    changed = client.put(f"/api/worklog/{saved['id']}", json=entry(status="fixed"))
    assert changed.json()["stage"] == "ready"
    changed = client.put(f"/api/worklog/{saved['id']}", json=entry(stage="picked_up"))
    assert changed.json()["stage"] == "picked_up"
    assert client.put(f"/api/worklog/{saved['id']}", json=entry(stage="x")).status_code == 422


def test_the_board_has_ages_run_verdicts_and_marks_stuck_jobs(client, upload):
    run_id = upload("whea_bluescreens")["run"]["id"]
    fresh = create(client, title="Fresh", device="Ryzen 5 / RTX 3060", reference="J-7")
    stuck = create(client, title="Stuck", run_id=run_id)
    backdate(client, stuck["id"], stage_days=4, occurred_days=6)
    move(client, fresh["id"], {"stage": "waiting_customer"})

    body = client.get("/api/worklog/board").json()
    assert body["stuck_days"] == 3 and body["stages"]["ready"] == "Ready for pickup"
    assert list(body["stages"])[0] == "checked_in" and list(body["stages"])[-1] == "picked_up"
    by_id = {c["id"]: c for c in body["cards"]}
    assert by_id[fresh["id"]]["stage"] == "waiting_customer"
    assert by_id[fresh["id"]]["device"] == "Ryzen 5 / RTX 3060"
    assert by_id[fresh["id"]]["reference"] == "J-7"
    assert by_id[fresh["id"]]["stuck"] is False and by_id[fresh["id"]]["age_days"] == 0
    assert by_id[stuck["id"]]["stuck"] is True
    assert by_id[stuck["id"]]["days_in_stage"] == 4 and by_id[stuck["id"]]["age_days"] == 6
    assert by_id[stuck["id"]]["run_verdict"] in {"warning", "critical"}
    assert by_id[stuck["id"]]["run_label"]
    # Oldest job first.
    assert [c["id"] for c in body["cards"]] == [stuck["id"], fresh["id"]]


def test_picked_up_jobs_leave_the_board_after_a_week_and_are_never_stuck(client):
    recent = create(client, title="Recent")
    old = create(client, title="Old")
    for saved in (recent, old):
        move(client, saved["id"], {"stage": "picked_up"})
    backdate(client, recent["id"], stage_days=5)
    backdate(client, old["id"], stage_days=8)
    on_board = cards(client)
    assert recent["id"] in on_board and old["id"] not in on_board
    assert on_board[recent["id"]]["stuck"] is False
    # Still in the work log.
    assert client.get("/api/worklog?stage=picked_up").json()["total"] == 2


def test_the_board_never_shows_the_customer(client):
    saved = create(client)
    client.patch(f"/api/worklog/{saved['id']}/report", json={"customer": "Pat Example"})
    body = client.get("/api/worklog/board").json()
    assert "Pat Example" not in str(body)
    assert all("customer" not in card for card in body["cards"])


def test_the_board_needs_the_master(guest):
    assert guest.get("/api/worklog/board").status_code == 401
    assert guest.patch("/api/worklog/1/stage", json={"stage": "ready"}).status_code == 401


def test_meta_lists_the_stages(client):
    meta = client.get("/api/meta").json()
    assert meta["stages"]["waiting_parts"] == "Waiting for parts" and meta["stuck_days"] == 3


def test_export_and_import_keep_the_stage_and_its_clock(client):
    saved = create(client, title="On the shelf")
    move(client, saved["id"], {"stage": "ready"})
    backdate(client, saved["id"], stage_days=4)
    exported = client.get("/api/worklog/export").json()
    row = exported["entries"][0]
    assert row["stage"] == "ready" and row["stage_since"]
    assert "customer" not in row
    csv = client.get("/api/worklog/export?format=csv").text
    assert csv.splitlines()[0].endswith(",stage,stage_since")
    assert "Ready for pickup" in client.get("/api/worklog/export?format=md").text

    client.delete(f"/api/worklog/{saved['id']}")
    assert client.post("/api/worklog/import", json=exported).json()["imported"] == 1
    restored = client.get("/api/worklog").json()["items"][0]
    assert restored["stage"] == "ready"
    assert restored["stage_since"][:16] == row["stage_since"][:16]
    assert cards(client)[restored["id"]]["stuck"] is True


def test_import_of_an_old_export_without_a_stage(client):
    document = {
        "format": "pcdoctor-worklog",
        "version": 1,
        "entries": [
            {"title": "Old open job", "status": "open"},
            {"title": "Old fixed job", "status": "fixed"},
        ],
    }
    assert client.post("/api/worklog/import", json=document).json()["imported"] == 2
    stages = {e["title"]: e["stage"] for e in client.get("/api/worklog").json()["items"]}
    assert stages == {"Old open job": "checked_in", "Old fixed job": "picked_up"}


@pytest.mark.parametrize("value", ["yesterday", 12, ["2026-01-01"]])
def test_import_refuses_a_bad_stage_time(client, value):
    document = {
        "format": "pcdoctor-worklog",
        "entries": [{"title": "Job", "stage": "ready", "stage_since": value}],
    }
    response = client.post("/api/worklog/import", json=document)
    assert response.status_code == 400 and "stage_since" in response.json()["detail"]


def test_import_puts_a_future_stage_time_back_to_now(client):
    document = {
        "format": "pcdoctor-worklog",
        "entries": [{"title": "Job", "stage": "ready", "stage_since": "2999-01-01T00:00:00"}],
    }
    client.post("/api/worklog/import", json=document)
    saved = client.get("/api/worklog").json()["items"][0]
    assert saved["stage_since"] < "2999"


def test_a_job_checked_in_this_evening_is_in_since_today(client, monkeypatch):
    # 22:00 in New York is already the next day in UTC. The job came in today
    # (the shop's date), so it has been in for 0 days, not 1.
    import time

    from pcdoctor_api.routers import worklog

    if not hasattr(time, "tzset"):
        pytest.skip("needs time.tzset (not on Windows)")
    monkeypatch.setenv("TZ", "America/New_York")
    time.tzset()
    try:
        evening = datetime(2026, 12, 18, 3, 0, tzinfo=UTC)
        monkeypatch.setattr(worklog, "utcnow", lambda: evening)
        saved = create(client, occurred_on="2026-12-17")
        assert cards(client)[saved["id"]]["age_days"] == 0
    finally:
        monkeypatch.undo()
        time.tzset()


def test_an_old_export_does_not_fill_the_board_with_old_jobs(client):
    # A job fixed and collected months ago, from an export made before the
    # board, is not "picked up this week".
    document = {
        "format": "pcdoctor-worklog",
        "version": 1,
        "entries": [
            {"title": "Fixed in March", "status": "fixed", "occurred_on": "2026-03-02"},
            {"title": "Still open", "status": "open", "occurred_on": "2026-03-03"},
        ],
    }
    assert client.post("/api/worklog/import", json=document).json()["imported"] == 2
    on_board = {c["title"]: c for c in client.get("/api/worklog/board").json()["cards"]}
    assert "Fixed in March" not in on_board
    # The open one is still on the board, in since the day it came in.
    assert on_board["Still open"]["stage_since"][:10] == "2026-03-03"
    assert on_board["Still open"]["stuck"] is True
