"""The health summary endpoints: which runs go into one verdict, and who
may see it."""

from __future__ import annotations

import uuid

from fastapi.testclient import TestClient
from pcdoctor_analysis import synth

SESSION = str(uuid.uuid4())


def send(browser, name: str, session: str = "", label: str = "") -> dict:
    data = {"label": label}
    if session:
        data["session"] = session
    response = browser.post(
        "/api/runs",
        files={"file": (f"{name}.zip", synth.build(name).zip_bytes(), "application/zip")},
        data=data,
    )
    assert response.status_code in (200, 201), response.text
    return response.json()


def parts(body: dict) -> dict[str, dict]:
    return {p["part"]: p for p in body["verdict"]["parts"]}


def test_master_without_a_session_groups_the_same_pc_within_48_hours(client):
    disk = send(client, "failing_disk")["run"]["id"]
    ram = send(client, "bad_ram")["run"]["id"]
    send(client, "neglected_office_pc")  # another PC
    body = client.get(f"/api/runs/{disk}/verdict").json()
    assert body["grouped_by"] == "same_pc"
    assert {r["id"] for r in body["runs"]} == {disk, ram}
    assert set(body["runs"][0]) == {"id", "mode", "started_at", "label"}
    verdict = body["verdict"]
    assert set(verdict) == {"headline", "summary", "worst_action", "counts", "parts"}
    assert verdict["worst_action"] == "replace"
    assert parts(body)["memory"]["action"] == "replace"  # Windows Memory Diagnostic failed
    drives = [p for p in verdict["parts"] if p["part"].startswith("storage:")]
    assert any(p["action"] == "replace" for p in drives)  # the disk reports itself failing
    assert verdict["headline"].startswith("2 parts likely need replacing")


def test_a_session_groups_exactly_its_own_runs(client):
    first = send(client, "failing_disk", session=SESSION)["run"]["id"]
    second = send(client, "power_loss", session=SESSION)["run"]["id"]
    outside = send(client, "bad_ram")["run"]["id"]  # same PC, same hours, no session
    other = send(client, "stutter_vram", session=str(uuid.uuid4()))["run"]["id"]
    body = client.get(f"/api/runs/{first}/verdict").json()
    assert body["grouped_by"] == "session"
    assert {r["id"] for r in body["runs"]} == {first, second}
    # A run without a session leaves out runs of another work-up.
    body = client.get(f"/api/runs/{outside}/verdict").json()
    assert {r["id"] for r in body["runs"]} == {outside}
    assert other not in {r["id"] for r in body["runs"]}


def test_a_bad_session_id_is_refused(client):
    for bad in ("short", "x" * 65, "has spaces in it, too many", "../../etc/passwd-12345"):
        response = client.post(
            "/api/runs",
            files={"file": ("h.zip", synth.build("healthy").zip_bytes(), "application/zip")},
            data={"session": bad},
        )
        assert response.status_code == 422, bad


def test_a_share_link_never_groups_by_hardware(client, guest):
    mine = send(guest, "failing_disk", label="mine")
    send(client, "bad_ram", label="another customer")  # the same PC model, same hours
    body = guest.get(f"/api/shared/{mine['share_key']}/verdict").json()
    assert body["grouped_by"] == "single"
    assert [r["id"] for r in body["runs"]] == [mine["run"]["id"]]
    assert body["runs"][0]["label"] == "mine"
    assert parts(body)["memory"]["action"] == "not_tested"


def test_a_share_link_groups_its_own_session(client, guest):
    first = send(guest, "failing_disk", session=SESSION, label="step 1")
    second = send(guest, "bad_ram", session=SESSION, label="step 2")
    send(guest, "power_loss", label="no session")
    body = guest.get(f"/api/shared/{first['share_key']}/verdict").json()
    assert body["grouped_by"] == "session"
    assert {r["id"] for r in body["runs"]} == {first["run"]["id"], second["run"]["id"]}
    # Only the key's own label: other uploads' labels are not shown.
    labels = {r["id"]: r["label"] for r in body["runs"]}
    assert labels == {first["run"]["id"]: "step 1", second["run"]["id"]: ""}
    assert guest.get("/api/shared/not-a-key/verdict").status_code == 404


def test_a_member_sees_only_their_own_runs(client):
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
    member = TestClient(client.app)
    member.cookies.set(auth.COOKIE, token)
    own = send(member, "failing_disk")["run"]["id"]
    send(client, "bad_ram")  # the master's run of the same PC
    body = member.get(f"/api/me/runs/{own}/verdict").json()
    assert [r["id"] for r in body["runs"]] == [own]
    master_run = client.get("/api/runs").json()["items"]
    others = [r["id"] for r in master_run if r["id"] != own]
    assert member.get(f"/api/me/runs/{others[0]}/verdict").status_code == 404
    assert member.get(f"/api/runs/{own}/verdict").status_code == 403


def test_a_run_whose_upload_is_gone_still_gets_a_verdict(client):
    from pcdoctor_api.config import get_settings

    run_id = send(client, "failing_disk")["run"]["id"]
    (get_settings().runs_dir / f"{run_id}.zip").unlink()
    body = client.get(f"/api/runs/{run_id}/verdict").json()
    # Without disks.json the drives are not named, but the finding still lands.
    assert any(
        p["part"].startswith("storage:") and p["action"] == "replace"
        for p in body["verdict"]["parts"]
    )
    assert client.get("/api/runs/nope/verdict").status_code == 404
