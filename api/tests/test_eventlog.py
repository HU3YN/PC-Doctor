"""The run page's "Event log": events_all.json (optional), read from the
stored zip, with plain meanings and the events the diagnosis used marked."""

from __future__ import annotations

import json

from pcdoctor_analysis import synth

from pcdoctor_api.services import eventlog, ingest

from .test_runs import post, zip_of


def _event(provider, number, time, level="Error", message="text", log="System"):
    return {
        "time": time,
        "log": log,
        "provider": provider,
        "id": number,
        "level": level,
        "message": message,
    }


def _run_with_all_events(client, all_events: dict | bytes, sample: str = "failing_disk"):
    files = {name: text.encode() for name, text in synth.build(sample).files.items()}
    files["events_all.json"] = (
        all_events if isinstance(all_events, bytes) else json.dumps(all_events).encode()
    )
    response = post(client, zip_of(files))
    assert response.status_code == 201, response.text
    return response.json()


def test_the_file_is_on_every_allow_list():
    assert "events_all.json" in ingest.RUN_FILES


def test_events_come_with_meanings_and_the_used_ones_are_marked(client):
    seen = json.loads(synth.build("failing_disk").files["events.json"])["events"][1]
    document = {
        "window_days": 30,
        "collected_at": "2026-10-30T10:00:00Z",
        "truncated": False,
        "events": [
            # The same event the rules read from events.json: used.
            _event(seen["provider"], seen["id"], seen["time"]),
            # A disk event the rules never saw (not in events.json): not marked.
            _event("disk", 7, "2026-10-01T00:00:00Z"),
            _event("Service Control Manager", 7000, "2026-10-02T00:00:00Z", log="System"),
            _event("Application Error", 1000, "2026-10-03T00:00:00Z", log="Application"),
            "junk",
            _event("x" * 500, True, 12, level="Bad", message="m" * 5000),
        ],
        "errors": ["Could not read Setup events: access denied"],
    }
    run = _run_with_all_events(client, document)["run"]
    assert client.get(f"/api/runs/{run['id']}").json()["has_event_log"] is True
    body = client.get(f"/api/runs/{run['id']}/events").json()
    assert body["available"] is True and body["window_days"] == 30
    assert body["errors"] == ["Could not read Setup events: access denied"]
    events = body["events"]
    assert len(events) == 5  # the string is dropped
    assert events[0]["used_by"] == ["storage.io_errors"]
    assert "bad block" in events[0]["meaning"]
    assert events[1]["used_by"] == [] and events[1]["meaning"]
    assert events[2]["meaning"] is None and events[3]["meaning"] is None
    odd = events[4]
    assert odd["id"] is None and odd["time"] == "" and odd["level"] == ""
    assert len(odd["provider"]) == 200 and len(odd["message"]) == eventlog.MESSAGE_LIMIT
    assert set(odd) == {"time", "log", "provider", "id", "level", "message", "meaning", "used_by"}


def test_a_run_without_the_file_has_no_event_log(client, upload):
    run = upload("failing_disk")["run"]
    assert client.get(f"/api/runs/{run['id']}").json()["has_event_log"] is False
    assert client.get(f"/api/runs/{run['id']}/events").json() == {"available": False}


def test_a_damaged_or_too_large_file_reads_as_none(client, monkeypatch):
    run = _run_with_all_events(client, b"{not json")["run"]
    assert client.get(f"/api/runs/{run['id']}/events").json() == {"available": False}
    monkeypatch.setattr(eventlog, "FILE_LIMIT", 10)
    run = _run_with_all_events(client, {"events": []}, sample="healthy")["run"]
    assert client.get(f"/api/runs/{run['id']}/events").json() == {"available": False}


def test_events_are_capped(client, monkeypatch):
    monkeypatch.setattr(eventlog, "MAX_EVENTS", 3)
    events = [_event("disk", 7, f"2026-10-0{i}T00:00:00Z") for i in range(1, 6)]
    run = _run_with_all_events(client, {"events": events})["run"]
    body = client.get(f"/api/runs/{run['id']}/events").json()
    assert len(body["events"]) == 3 and body["truncated"] is True


def test_a_guest_reads_only_the_events_of_their_own_link(client, guest):
    files = {name: text.encode() for name, text in synth.build("healthy").files.items()}
    files["events_all.json"] = json.dumps(
        {"events": [_event("Display", 4101, "2026-10-01T00:00:00Z", level="Warning")]}
    ).encode()
    sent = guest.post("/api/runs", files={"file": ("run.zip", zip_of(files), "application/zip")})
    assert sent.status_code == 201
    key, run_id = sent.json()["share_key"], sent.json()["run"]["id"]
    body = guest.get(f"/api/shared/{key}/events").json()
    assert body["events"][0]["meaning"].startswith("The graphics driver")
    assert guest.get(f"/api/runs/{run_id}/events").status_code == 401
    assert guest.get("/api/shared/" + "A" * 43 + "/events").status_code == 404


def test_kernel_power_41_is_marked_for_the_rule_that_read_it(client):
    """A Kernel-Power 41 with a stop code is not an unexpected shutdown, and
    when BugCheck events name the crashes the blue-screen rule reads those,
    not the 41s (review 2026-12-15: both were marked for both rules)."""
    files = {name: text.encode() for name, text in synth.build("whea_bluescreens").files.items()}
    seen = json.loads(files["events.json"])
    crash_41 = next(
        e for e in seen["events"] if e["provider"].endswith("Kernel-Power") and e["id"] == 41
    )
    bugcheck = next(e for e in seen["events"] if e["provider"].endswith("SystemErrorReporting"))
    silent_41 = {**crash_41, "time": "2026-10-20T08:00:00Z", "data": {"BugcheckCode": "0"}}
    seen["events"].append(silent_41)
    files["events.json"] = json.dumps(seen).encode()
    files["events_all.json"] = json.dumps(
        {
            "events": [
                _event(e["provider"], e["id"], e["time"], level="Critical")
                for e in (crash_41, silent_41, bugcheck)
            ]
        }
    ).encode()
    response = post(client, zip_of(files))
    assert response.status_code == 201, response.text
    run = response.json()["run"]
    codes = {f["code"] for f in client.get(f"/api/runs/{run['id']}").json()["findings"]}
    assert {"power.unexpected_shutdown", "stability.bluescreen"} <= codes
    events = client.get(f"/api/runs/{run['id']}/events").json()["events"]
    assert [e["used_by"] for e in events] == [
        [],
        ["power.unexpected_shutdown"],
        ["stability.bluescreen"],
    ]
