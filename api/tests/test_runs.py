from __future__ import annotations

import io
import zipfile

import pytest
from pcdoctor_analysis import RULES_VERSION, synth

from pcdoctor_api.config import get_settings


def zip_of(files: dict[str, bytes]) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, content in files.items():
            archive.writestr(name, content)
    return buffer.getvalue()


def post(client, data: bytes, name: str = "run.zip"):
    return client.post("/api/runs", files={"file": (name, data, "application/octet-stream")})


def test_health(client):
    body = client.get("/api/health").json()
    assert body["status"] == "ok" and body["rules_version"] == RULES_VERSION


def test_upload_stores_the_run_its_findings_and_the_file(client, upload):
    body = upload("cpu_overheat", label="bench 3")
    assert body["duplicate"] is False
    run = body["run"]
    assert run["label"] == "bench 3" and run["verdict"] == "warning"
    assert run["cpu"].startswith("Intel") and run["avg_fps"] > 50 and run["mode"] == "capture"

    detail = client.get(f"/api/runs/{run['id']}").json()
    codes = [f["code"] for f in detail["findings"]]
    assert sorted(codes) == sorted(synth.build("cpu_overheat").expected)
    assert detail["findings"][0]["code"] == "thermal.cpu_hot"  # stored in the analysed order
    assert detail["has_frames"] and detail["has_sensors"] and not detail["rules_outdated"]
    assert detail["frame_stats"]["frames"] > 1000
    assert {c["status"] for c in detail["checks"]} <= {"found", "passed", "no_data"}
    assert (get_settings().runs_dir / f"{run['id']}.zip").is_file()


def test_upload_response_codes_new_is_201_duplicate_is_200(client):
    data = synth.build("healthy").zip_bytes()
    first, second = post(client, data), post(client, data)
    assert (first.status_code, second.status_code) == (201, 200)
    assert second.json()["duplicate"] is True
    assert second.json()["run"]["id"] == first.json()["run"]["id"]
    assert client.get("/api/runs").json()["total"] == 1


def test_series_is_small_enough_to_chart_and_keeps_the_spikes(client, upload):
    run_id = upload("stutter_vram")["run"]["id"]
    series = client.get(f"/api/runs/{run_id}/series").json()
    frames = series["frames"]
    assert 100 < len(frames["t"]) <= 1200
    assert len(frames["t"]) == len(frames["avg_ms"]) == len(frames["max_ms"])
    assert max(frames["max_ms"]) > 100  # the hitches survive downsampling
    assert len(series["sensors"]["t"]) == len(series["sensors"]["gpu_vram_used_pct"]) == 120


def test_quick_run_has_no_series(client, upload):
    run_id = upload("failing_disk")["run"]["id"]
    detail = client.get(f"/api/runs/{run_id}").json()
    assert not detail["has_frames"] and detail["frame_stats"] is None and detail["mode"] == "quick"
    assert client.get(f"/api/runs/{run_id}/series").json() == {}


def test_a_bare_presentmon_csv_is_accepted(client):
    csv = synth.build("healthy").files["presentmon.csv"].encode()
    response = post(client, csv, "capture.csv")
    assert response.status_code == 201
    detail = client.get(f"/api/runs/{response.json()['run']['id']}").json()
    assert detail["avg_fps"] > 100 and detail["mode"] == "capture"
    assert any("manifest.json is missing" in note for note in detail["analysis_notes"])


def test_a_zipped_folder_is_accepted_and_unknown_files_are_dropped(client):
    sample = synth.build("power_loss")
    files = {f"PCDoctor-run-20261101/{name}": text.encode() for name, text in sample.files.items()}
    files["PCDoctor-run-20261101/passwords.txt"] = b"not part of a run"
    files["PCDoctor-run-20261101/deep/er/specs.json"] = b"{}"  # too deep: ignored
    response = post(client, zip_of(files))
    assert response.status_code == 201
    run_id = response.json()["run"]["id"]
    with zipfile.ZipFile(get_settings().runs_dir / f"{run_id}.zip") as stored:
        assert sorted(stored.namelist()) == sorted(sample.files)  # only known files, flat


def test_path_traversal_names_cannot_escape(client, tmp_path):
    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items() if name != "presentmon.csv"}
    files["../../evil.json"] = b"{}"
    files["/etc/cron.d/manifest.json"] = b"{}"
    assert post(client, zip_of(files)).status_code == 201
    assert not (tmp_path / "evil.json").exists()
    assert not list(tmp_path.rglob("evil.json"))


@pytest.mark.parametrize(
    "data, message",
    [
        (b"", "empty"),
        (b"just some text", "not a PC Doctor run"),
        (b"PK\x03\x04 broken", "damaged"),
        (zip_of({"readme.txt": b"hello"}), "No PC Doctor files"),
    ],
)
def test_bad_uploads_get_a_clear_400(client, data, message):
    response = post(client, data)
    assert response.status_code == 400 and message in response.json()["detail"]
    assert client.get("/api/runs").json()["total"] == 0
    assert not list(get_settings().runs_dir.glob("*.zip"))


def test_upload_larger_than_the_limit_is_refused(client, monkeypatch):
    monkeypatch.setenv("PCDOCTOR_MAX_UPLOAD_MB", "1")
    get_settings.cache_clear()
    response = post(client, b"x" * (1024 * 1024 + 10))
    assert response.status_code == 413


def test_a_zip_that_unpacks_too_large_is_refused(client, monkeypatch):
    monkeypatch.setenv("PCDOCTOR_MAX_UNPACKED_MB", "1")
    get_settings.cache_clear()
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("presentmon.csv", b"0" * (3 * 1024 * 1024))  # compresses to almost nothing
    response = post(client, buffer.getvalue())
    assert response.status_code == 400 and "over the limit" in response.json()["detail"]


def test_list_filter_and_order(client, upload):
    upload("healthy")
    upload("whea_bluescreens")
    upload("cpu_overheat")
    everything = client.get("/api/runs").json()
    assert everything["total"] == 3
    stamps = [r["created_at"] for r in everything["items"]]
    assert stamps == sorted(stamps, reverse=True)
    critical = client.get("/api/runs?verdict=critical").json()
    assert critical["total"] == 1 and "fatal hardware" in critical["items"][0]["headline"]
    assert client.get("/api/runs?verdict=nonsense").status_code == 422
    assert len(client.get("/api/runs?limit=2").json()["items"]) == 2


def test_times_come_back_with_a_utc_offset(client, upload):
    run = upload("healthy")["run"]
    assert run["captured_at"].startswith("2026-11-01T18:00:00")
    assert run["captured_at"].endswith(("Z", "+00:00"))
    assert run["created_at"].endswith(("Z", "+00:00"))


def test_patch_label_and_notes(client, upload):
    run_id = upload("healthy")["run"]["id"]
    body = client.patch(
        f"/api/runs/{run_id}", json={"label": "  after repaste ", "notes": "ok"}
    ).json()
    assert body["label"] == "after repaste" and body["notes"] == "ok"
    assert (
        client.patch(f"/api/runs/{run_id}", json={"notes": "only notes"}).json()["label"]
        == "after repaste"
    )
    assert client.patch(f"/api/runs/{run_id}", json={"label": "x" * 201}).status_code == 422


def test_reanalyze_download_and_delete(client, upload):
    run_id = upload("bad_ram")["run"]["id"]
    again = client.post(f"/api/runs/{run_id}/reanalyze")
    assert again.status_code == 200 and len(again.json()["findings"]) == 4  # replaced, not doubled

    download = client.get(f"/api/runs/{run_id}/download")
    assert download.status_code == 200 and download.content[:2] == b"PK"

    assert client.delete(f"/api/runs/{run_id}").status_code == 204
    assert client.get(f"/api/runs/{run_id}").status_code == 404
    assert not list(get_settings().runs_dir.glob("*.zip"))
    assert client.get("/api/stats?include_demo=true").json()["findings_by_code"] == {}  # cascade


def test_reanalyze_reports_a_missing_file_instead_of_crashing(client, upload):
    run_id = upload("healthy")["run"]["id"]
    (get_settings().runs_dir / f"{run_id}.zip").unlink()
    assert client.post(f"/api/runs/{run_id}/reanalyze").status_code == 409
    assert client.get(f"/api/runs/{run_id}/download").status_code == 404


def test_unknown_run_is_404(client):
    for method, path in [
        ("get", "/api/runs/nope"),
        ("get", "/api/runs/nope/series"),
        ("delete", "/api/runs/nope"),
        ("post", "/api/runs/nope/reanalyze"),
    ]:
        assert getattr(client, method)(path).status_code == 404


def test_capture_facts_are_exposed_field_by_field_and_empty_for_old_runs(client):
    import json

    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items()}
    manifest = json.loads(files["manifest.json"])
    manifest["capture"] = {
        "target_process": "gta5.EXE",
        "overhead": {"seconds": 60, "total_avg_total_pct": 1.5, "collector": None, "secret": "x"},
        "temperature_driver": {"name": "PawnIO", "version": "2.2.0.0", "removed": True},
        "load_at_start": {
            "busy": True,
            "drawing_process": "GTA5.exe",
            "game_in_front": True,
            "user": "bob",
        },
        "sensors": {"source": "librehardwaremonitor"},
    }
    files["manifest.json"] = json.dumps(manifest).encode()
    specs = json.loads(files["specs.json"])
    specs["displays"] = [{"adapter": "GPU", "refresh_hz": 59, "resolution": "2560x1440", "x": 1}]
    files["specs.json"] = json.dumps(specs).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    facts = client.get(f"/api/runs/{run_id}").json()["capture_facts"]
    assert facts["displays"][0]["refresh_hz"] == 59 and "x" not in facts["displays"][0]
    assert facts["overhead"]["total_avg_total_pct"] == 1.5 and "secret" not in facts["overhead"]
    assert facts["temperature_driver"]["removed"] is True
    assert facts["load_at_start"]["drawing_process"] == "GTA5.exe"
    assert facts["load_at_start"]["game_in_front"] is True
    assert "user" not in facts["load_at_start"]
    assert facts["sensors_source"] == "librehardwaremonitor"

    old = synth.build("failing_disk")
    old_files = {n: t.encode() for n, t in old.files.items()}
    old_files["manifest.json"] = b"{}"
    old_files["specs.json"] = b"{}"
    old_id = post(client, zip_of(old_files)).json()["run"]["id"]
    assert client.get(f"/api/runs/{old_id}").json()["capture_facts"] == {}


def _facts_for(client, capture, displays=None):
    import json

    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items()}
    manifest = json.loads(files["manifest.json"])
    manifest["capture"] = capture
    files["manifest.json"] = json.dumps(manifest).encode()
    if displays is not None:
        specs = json.loads(files["specs.json"])
        specs["displays"] = displays
        files["specs.json"] = json.dumps(specs).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    return client.get(f"/api/runs/{run_id}").json()["capture_facts"]


def test_capture_facts_cap_strings_and_null_non_finite_numbers(client):
    long = "x" * 5000
    facts = _facts_for(
        client,
        {"temperature_driver": {"name": long, "version": long}, "overhead": {"seconds": 1e999}},
        [{"adapter": long, "monitor": long, "resolution": long, "refresh_hz": float("nan")}],
    )
    assert facts["temperature_driver"]["name"] == "x" * 200
    assert facts["temperature_driver"]["version"] == "x" * 200
    display = facts["displays"][0]
    assert display["adapter"] == display["monitor"] == display["resolution"] == "x" * 200
    assert display["refresh_hz"] is None
    assert facts["overhead"]["seconds"] is None


def test_capture_facts_battery_report_field_by_field(client):
    import json

    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items()}
    specs = json.loads(files["specs.json"])
    period = {"start": "2026-06-01", "end": "2026-06-08", "design_capacity_mwh": 57000}
    specs["battery_report"] = {
        "error": None,
        "design_capacity_mwh": 57000,
        "full_charge_capacity_mwh": 41000,
        "cycle_count": 412,
        "serial_number": "4711",
        "batteries": [{"model": "DELL 1VX1H93", "serial": "4711"}] * 6,
        "capacity_history": [dict(period, full_charge_capacity_mwh=50000 + i) for i in range(20)],
        "capacity_history_first": dict(period, full_charge_capacity_mwh=57000),
        "life_estimate": {"active_seconds_full_charge": 7800, "app": "x"},
        "life_estimate_since_install": "junk",
        "recent_usage": {"entries": 5, "on_battery": 3, "apps": ["game.exe"]},
    }
    files["specs.json"] = json.dumps(specs).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    battery = client.get(f"/api/runs/{run_id}").json()["capture_facts"]["battery"]
    assert battery["full_charge_capacity_mwh"] == 41000 and battery["cycle_count"] == 412
    assert "4711" not in json.dumps(battery)
    assert len(battery["batteries"]) == 4 and battery["batteries"][0]["model"] == "DELL 1VX1H93"
    assert len(battery["capacity_history"]) == 12
    assert battery["capacity_history"][-1]["full_charge_capacity_mwh"] == 50019
    assert battery["capacity_history_first"]["full_charge_capacity_mwh"] == 57000
    assert battery["life_estimate"]["active_seconds_full_charge"] == 7800
    assert "app" not in battery["life_estimate"]
    assert battery["life_estimate_since_install"] is None
    assert battery["recent_usage"]["entries"] == 5 and "apps" not in battery["recent_usage"]


def test_capture_facts_frames_from_names_the_kept_and_the_other_programs(client):
    facts = _facts_for(
        client,
        {
            "target_process": "GTA5.exe",
            "presentmon": {
                "used": True,
                "frames": 49500,
                "gpu_busy_seconds": 121.4,
                "other_processes_removed": 22,
                "secret": "x",
                "other_programs": [
                    {"name": "chrome.exe", "frames": 107982, "gpu_busy_seconds": 24.8, "x": 1},
                    "junk",
                ]
                + [{"name": f"p{i}.exe", "frames": i} for i in range(30)],
            },
        },
    )
    body = facts["frames_from"]
    assert body["program"] == "GTA5.exe"
    assert body["frames"] == 49500 and body["gpu_busy_seconds"] == 121.4
    assert "secret" not in body
    assert body["other_programs"][0] == {
        "name": "chrome.exe",
        "frames": 107982,
        "gpu_busy_seconds": 24.8,
    }
    assert len(body["other_programs"]) == 19  # the first 20 entries, "junk" dropped
    assert body["picked_by"] is None and body["more_frames_elsewhere"] is None  # a 1.0.1 run
    new = _facts_for(
        client,
        {
            "target_process": "GTA5.exe",
            "presentmon": {
                "used": True,
                "frames": 10,
                "picked_by": "gpu_time",
                "more_frames_elsewhere": {"name": "chrome.exe", "frames": 99, "x": 1},
            },
        },
    )
    assert new["frames_from"]["picked_by"] == "gpu_time"
    assert new["frames_from"]["more_frames_elsewhere"] == {"name": "chrome.exe", "frames": 99}
    # A 1.0.0 run: no list. A run without frame times: no entry.
    old = _facts_for(client, {"target_process": "x.exe", "presentmon": {"used": True, "frames": 5}})
    assert old["frames_from"]["other_programs"] is None
    assert "frames_from" not in _facts_for(client, {"presentmon": {"used": False}})
    junk = _facts_for(client, {"presentmon": {"used": True, "other_programs": "junk"}})
    assert junk["frames_from"]["other_programs"] is None
    assert junk["frames_from"]["program"] is None


def test_capture_facts_drawing_process_only_when_it_is_the_target(client):
    other = _facts_for(
        client,
        {"target_process": "game.exe", "load_at_start": {"busy": True, "drawing_process": "x.exe"}},
    )
    assert other["load_at_start"]["drawing_process"] is None
    assert other["load_at_start"]["busy"] is True
    no_target = _facts_for(client, {"load_at_start": {"drawing_process": "game.exe"}})
    assert no_target["load_at_start"]["drawing_process"] is None
    same = _facts_for(
        client, {"target_process": "Game.EXE", "load_at_start": {"drawing_process": "game.exe"}}
    )
    assert same["load_at_start"]["drawing_process"] == "game.exe"


def _make_outdated(*run_ids: str) -> None:
    from sqlalchemy import text

    from pcdoctor_api import db

    with db.get_engine().begin() as connection:
        for run_id in run_ids:
            connection.execute(
                text("UPDATE runs SET rules_version = 'old' WHERE id = :id"), {"id": run_id}
            )


def test_reanalyze_all_outdated_runs(client, upload):
    first = upload("bad_ram")["run"]["id"]
    second = upload("healthy")["run"]["id"]
    current = upload("cpu_overheat")["run"]["id"]
    assert client.get("/api/runs/reanalysis").json() == {
        "outdated": 0,
        "rules_version": RULES_VERSION,
    }
    _make_outdated(first, second)
    (get_settings().runs_dir / f"{second}.zip").unlink()  # its upload is gone
    assert client.get("/api/runs/reanalysis").json()["outdated"] == 2

    result = client.post("/api/runs/reanalysis").json()
    # The missing one is skipped and stays as it was; the other is current again.
    assert result == {"done": 1, "failed": 0, "missing": 1, "remaining": 1}
    assert client.get(f"/api/runs/{first}").json()["rules_outdated"] is False
    assert client.get(f"/api/runs/{second}").json()["rules_outdated"] is True
    assert len(client.get(f"/api/runs/{first}").json()["findings"]) == 4  # replaced, not doubled
    assert client.get(f"/api/runs/{current}").json()["rules_outdated"] is False


def test_reanalyze_all_works_in_batches(client, upload, monkeypatch):
    from pcdoctor_api.routers import runs as runs_router

    monkeypatch.setattr(runs_router, "REANALYZE_BATCH", 1)
    ids = [
        upload(name)["run"]["id"] for name in ("healthy", "bad_ram")
    ]  # one sample twice is one run
    _make_outdated(*ids)
    assert client.post("/api/runs/reanalysis").json() == {
        "done": 1,
        "failed": 0,
        "missing": 0,
        "remaining": 1,
    }
    assert client.post("/api/runs/reanalysis").json()["remaining"] == 0


def test_reanalyze_counts_every_missing_upload_and_skips_failures(client, upload, monkeypatch):
    from pcdoctor_api.routers import runs as runs_router

    monkeypatch.setattr(runs_router, "REANALYZE_BATCH", 1)
    broken, good, later, gone = (
        upload(name)["run"]["id"] for name in ("healthy", "bad_ram", "cpu_overheat", "failing_disk")
    )
    _make_outdated(broken, good, later, gone)
    (get_settings().runs_dir / f"{broken}.zip").write_bytes(b"not a zip")
    (get_settings().runs_dir / f"{gone}.zip").unlink()
    # The unreadable run is tried first but does not use up the batch, and the
    # missing one after the batch is full is still counted.
    assert client.post("/api/runs/reanalysis").json() == {
        "done": 1,
        "failed": 1,
        "missing": 1,
        "remaining": 3,
    }
    assert client.get(f"/api/runs/{good}").json()["rules_outdated"] is False
    assert client.post("/api/runs/reanalysis").json()["done"] == 1
    assert client.get(f"/api/runs/{later}").json()["rules_outdated"] is False


def test_reanalyze_stops_at_the_time_limit(client, upload, monkeypatch):
    from pcdoctor_api.routers import runs as runs_router

    ids = [upload(name)["run"]["id"] for name in ("healthy", "bad_ram")]
    _make_outdated(*ids)
    monkeypatch.setattr(runs_router, "REANALYZE_SECONDS", 0.0)
    assert client.post("/api/runs/reanalysis").json() == {
        "done": 0,
        "failed": 0,
        "missing": 0,
        "remaining": 2,
    }


def test_capture_facts_carry_the_disk_test_numbers_field_by_field(client):
    import json

    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items()}
    manifest = json.loads(files["manifest.json"])
    manifest["mode"] = "disk_test"
    manifest["disk_test"] = {
        "drive_letter": "D",
        "file_bytes": 1073741824,
        "media_type": "HDD",
        "bus_type": "SATA",
        "disk_name": "x" * 5000,
        "verify_errors": 0,
        "secret": "x",
        "results": {
            "seq_read": {"mb_per_s": 161.2, "iops": 161, "latency_p99_ms": float("inf"), "x": 1},
            "rand_read_qd1": "junk",
            "other": {"mb_per_s": 1},
        },
        "io_error": {"test": "seq_write", "code": 23, "message": "Data error", "path": "C:\\x"},
        "health": {"temperature_c": 38, "wear_pct": None, "serial": "ABC"},
    }
    files["manifest.json"] = json.dumps(manifest).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    body = client.get(f"/api/runs/{run_id}").json()
    test = body["capture_facts"]["disk_test"]
    assert test["drive_letter"] == "D" and test["media_type"] == "HDD"
    assert test["disk_name"] == "x" * 200 and "secret" not in test
    assert set(test["results"]) == {"seq_read"}
    assert test["results"]["seq_read"]["mb_per_s"] == 161.2
    assert test["results"]["seq_read"]["latency_p99_ms"] is None
    assert "x" not in test["results"]["seq_read"]
    assert test["io_error"] == {"test": "seq_write", "code": 23, "message": "Data error"}
    assert test["health"]["temperature_c"] == 38 and "serial" not in test["health"]
    assert any(f["code"] == "storage.disk_test_errors" for f in body["findings"])


def test_disk_test_numbers_that_are_not_numbers_reach_the_page_as_null(client):
    """A hostile zip: text, negative, boolean and huge values in the disk
    test's number fields must not reach the run page, which would show NaN,
    a negative speed or Infinity (JavaScript reads 1e400 as Infinity)."""
    import json

    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items()}
    manifest = json.loads(files["manifest.json"])
    manifest["mode"] = "disk_test"
    manifest["disk_test"] = {
        "drive_letter": "D",
        "file_bytes": "1 GB",
        "seconds_per_test": -10,
        "verify_errors": "many",
        "prepare_mb_per_s": 10**400,
        "cleaned_up": "yes",
        "results": {
            "seq_read": {
                "mb_per_s": "fast",
                "iops": -5,
                "latency_median_ms": True,
                "latency_p99_ms": 0.6,
                "completed": 1,
            },
        },
        "io_error": {"test": 5, "code": "23", "message": "Data error"},
        "health": {"temperature_c": "hot", "wear_pct": 3, "power_on_hours": -1},
    }
    files["manifest.json"] = json.dumps(manifest).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    test = client.get(f"/api/runs/{run_id}").json()["capture_facts"]["disk_test"]
    for key in (
        "file_bytes",
        "seconds_per_test",
        "verify_errors",
        "prepare_mb_per_s",
        "cleaned_up",
    ):
        assert test[key] is None, key
    row = test["results"]["seq_read"]
    for key in ("mb_per_s", "iops", "latency_median_ms", "completed"):
        assert row[key] is None, key
    assert row["latency_p99_ms"] == 0.6
    assert test["io_error"] == {"test": None, "code": None, "message": "Data error"}
    assert test["health"]["temperature_c"] is None and test["health"]["wear_pct"] == 3
    assert test["health"]["power_on_hours"] is None


def test_disk_test_bitlocker_state_is_passed_through_with_type_checks(client):
    """BitLocker decrypting the drive during the test (a real laptop,
    2026-12-18): the page gets the state, and only known words and a
    percentage from 0 to 100."""
    import json

    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items()}
    manifest = json.loads(files["manifest.json"])
    manifest["mode"] = "disk_test"
    manifest["disk_test"] = {
        "drive_letter": "C",
        "media_type": "SSD",
        "bus_type": "NVMe",
        "results": {"seq_read": {"seconds": 10, "ios": 2416, "mb_per_s": 253.3}},
        "bitlocker_start": {
            "protection": "suspended",
            "conversion": "decrypting",
            "percent_encrypted": 36,
            "recovery_key": "123456-...",
        },
        "bitlocker_end": {"protection": "<b>", "conversion": 3, "percent_encrypted": 250},
    }
    files["manifest.json"] = json.dumps(manifest).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    body = client.get(f"/api/runs/{run_id}").json()
    test = body["capture_facts"]["disk_test"]
    assert test["bitlocker_start"] == {
        "protection": "suspended",
        "conversion": "decrypting",
        "percent_encrypted": 36,
    }
    assert test["bitlocker_end"] == {
        "protection": None,
        "conversion": None,
        "percent_encrypted": None,
    }
    slow = next(f for f in body["findings"] if f["code"] == "storage.slow_disk")
    assert slow["severity"] == "info" and "BitLocker" in slow["title"]
    # Older runs have neither field.
    del manifest["disk_test"]["bitlocker_start"], manifest["disk_test"]["bitlocker_end"]
    files["manifest.json"] = json.dumps(manifest).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    test = client.get(f"/api/runs/{run_id}").json()["capture_facts"]["disk_test"]
    assert test["bitlocker_start"] is None and test["bitlocker_end"] is None


def test_a_network_test_run_is_diagnosed_and_its_numbers_shown(client):
    import json

    def target(name, kind, lost=0):
        return {
            "name": name,
            "kind": kind,
            "sent": 120,
            "received": 120 - lost,
            "lost": lost,
            "loss_pct": round(lost * 100 / 120, 1),
            "min_ms": 1.0,
            "median_ms": 3.0,
            "p95_ms": 9.0,
            "max_ms": 40.0,
            "jitter_ms": 1.2,
            "loss_bursts": 1 if lost else 0,
            "longest_loss_burst": lost,
            "lost_at_seconds": list(range(lost)),
            "address": "192.168.1.1",
        }

    manifest = {
        "schema_version": 1,
        "run_id": "6f1c7a52-6c0e-4c1e-9d65-2f8b4c1d0a11",
        "collector": {"name": "pcdoctor-collector-ps", "version": "1.0.9"},
        "started_at": "2026-12-16T10:00:00Z",
        "finished_at": "2026-12-16T10:02:05Z",
        "mode": "network_test",
        "label": "Network test (2 min)",
        "network_test": {
            "requested_seconds": 120,
            "seconds": 120.3,
            "stopped_early": False,
            "gateway_found": True,
            "targets": [
                target("router", "gateway", lost=9),
                target("1.1.1.1", "internet", lost=9),
                target("8.8.8.8", "internet", lost=10),
            ],
            "dns": {
                "name": "www.msftconnecttest.com",
                "server": "router",
                "lookups": 5,
                "failed": 0,
                "times_ms": [9, 10, 11, 12, 13],
                "median_ms": 11.0,
            },
            "adapter": {
                "kind": "wifi",
                "description": "Intel(R) Wi-Fi 6 AX201 160MHz",
                "driver_date": "2019-01-10",
                "driver_version": "21.10.1.2",
                "mac": "aa:bb:cc:dd:ee:ff",
            },
            "wifi": {
                "read": True,
                "signal_pct_avg": 28.0,
                "signal_pct": 30,
                "band": "2.4 GHz",
                "channel": 6,
                "ssid": "SmithFamilyNet",
            },
        },
    }
    run_id = post(client, zip_of({"manifest.json": json.dumps(manifest).encode()})).json()["run"][
        "id"
    ]
    body = client.get(f"/api/runs/{run_id}").json()
    codes = {f["code"]: f["severity"] for f in body["findings"]}
    assert codes["network.packet_loss"] == "warning"
    assert codes["network.weak_wifi"] == "warning"
    assert codes["network.old_adapter_driver"] == "warning"
    facts = body["capture_facts"]["network_test"]
    assert [t["name"] for t in facts["targets"]] == ["router", "1.1.1.1", "8.8.8.8"]
    assert facts["targets"][0]["loss_pct"] == 7.5
    assert facts["wifi"]["band"] == "2.4 GHz" and facts["dns"]["median_ms"] == 11.0
    text = json.dumps(body["capture_facts"])
    for secret in ("192.168.1.1", "aa:bb:cc", "SmithFamilyNet"):
        assert secret not in text


def test_network_facts_of_the_wrong_type_become_null():
    # A hand-made zip with strings where numbers belong showed "NaN of NaN"
    # on the run page, and true showed as 1.
    from pcdoctor_api.routers.runs import network_test_facts

    facts = network_test_facts(
        {
            "seconds": "abc",
            "stopped_early": "no",
            "gateway_found": 1,
            "targets": [{"name": 5, "kind": "gateway", "sent": "30", "lost": 2, "median_ms": True}],
            "dns": {"name": "www.msftconnecttest.com", "lookups": "5", "failed": 0},
            "adapter": {"kind": "wifi", "link_speed_mbps": "fast", "driver_date": 2019},
            "wifi": {"read": "false", "roams": "many", "band": 3, "channel": 6, "signal_pct": 1.5},
        }
    )
    assert facts["seconds"] is None and facts["stopped_early"] is None
    assert facts["gateway_found"] is None
    target = facts["targets"][0]
    assert target["name"] is None and target["sent"] is None and target["median_ms"] is None
    assert target["kind"] == "gateway" and target["lost"] == 2
    assert facts["dns"]["lookups"] is None and facts["dns"]["failed"] == 0
    assert facts["dns"]["name"] == "www.msftconnecttest.com"
    assert facts["adapter"]["link_speed_mbps"] is None and facts["adapter"]["driver_date"] is None
    assert facts["adapter"]["kind"] == "wifi"
    wifi = facts["wifi"]
    assert wifi["read"] is None and wifi["roams"] is None and wifi["band"] is None
    assert wifi["channel"] == 6 and wifi["signal_pct"] == 1.5


_SAFETY = {
    "elevated": False,
    "bitlocker": {
        "source": "shell",
        "drives": [
            {
                "drive": "c:",
                "system": True,
                "encrypted": True,
                "protection": "on",
                "conversion": "encrypted",
                "percent_encrypted": None,
                "recovery_key": "123456-123456-123456-123456-123456-123456-123456-123456",
                "volume_id": "{1234-abcd}",
            }
        ],
    },
    "tpm": {"present": True, "ready": None, "version": "2.0", "source": "devices"},
    "firmware": "uefi",
    "secure_boot": True,
    "activation": {
        "status": "notification",
        "license_status": 5,
        "grace_days": None,
        "edition": "Professional",
        "product_key": "XXXXX-XXXXX-XXXXX-XXXXX-3V66T",
    },
    "system_restore": {
        "enabled": True,
        "points_read": False,
        "restore_points": None,
        "newest_restore_point": None,
        "newest_age_days": None,
    },
    "system_drive": {"drive": "C:", "free_bytes": 41_000_000_000, "size_bytes": 476_000_000_000},
}


def test_capture_facts_carry_the_safety_facts_and_findings(client):
    import json

    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items()}
    specs = json.loads(files["specs.json"])
    specs["safety"] = _SAFETY
    files["specs.json"] = json.dumps(specs).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    body = client.get(f"/api/runs/{run_id}").json()
    safety = body["capture_facts"]["safety"]
    assert safety["elevated"] is False
    assert safety["bitlocker"]["source"] == "shell"
    assert safety["bitlocker"]["drives"] == [
        {
            "drive": "C:",
            "system": True,
            "encrypted": True,
            "protection": "on",
            "conversion": "encrypted",
            "percent_encrypted": None,
        }
    ]
    assert safety["tpm"] == {"present": True, "ready": None, "version": "2.0"}
    assert safety["firmware"] == "uefi" and safety["secure_boot"] is True
    assert safety["activation"] == {
        "status": "notification",
        "grace_days": None,
        "edition": "Professional",
    }
    assert safety["system_restore"]["enabled"] is True
    assert safety["system_drive"]["free_bytes"] == 41_000_000_000
    text = json.dumps(body["capture_facts"])
    assert "123456" not in text and "3V66T" not in text and "abcd" not in text
    codes = {f["code"] for f in body["findings"]}
    assert {"safety.bitlocker_on", "safety.windows_not_activated"} <= codes


def test_safety_facts_of_the_wrong_type_or_word_become_null():
    from pcdoctor_api.routers.runs import safety_facts

    assert safety_facts(None) == {} and safety_facts("on") == {} and safety_facts([]) == {}
    facts = safety_facts(
        {
            "elevated": "yes",
            "bitlocker": {
                "source": "registry",
                "drives": [
                    {"drive": "C:", "encrypted": "true", "protection": "ON", "conversion": 1},
                    {"drive": "C:\\Users\\Sam", "encrypted": True},
                    {"drive": 3},
                    "D:",
                    {"drive": "E:", "percent_encrypted": 250, "system": 1},
                ]
                * 10,
            },
            "tpm": {"present": 1, "ready": "no", "version": "3.0"},
            "firmware": "UEFI",
            "secure_boot": "on",
            "activation": {"status": "Licensed", "grace_days": -4, "edition": "Pro <b>"},
            "system_restore": {
                "enabled": 1,
                "points_read": "yes",
                "restore_points": "4",
                "newest_age_days": float("nan"),
            },
            "system_drive": {"drive": "Windows", "free_bytes": -1, "size_bytes": True},
        }
    )
    assert facts["elevated"] is None
    assert facts["bitlocker"]["source"] is None
    drives = facts["bitlocker"]["drives"]
    assert len(drives) <= 26
    assert {d["drive"] for d in drives} == {"C:", "E:"}
    first = drives[0]
    assert first["encrypted"] is None and first["protection"] is None
    assert first["conversion"] is None
    e = next(d for d in drives if d["drive"] == "E:")
    assert e["percent_encrypted"] is None and e["system"] is None
    assert facts["tpm"] == {"present": None, "ready": None, "version": None}
    assert facts["firmware"] is None and facts["secure_boot"] is None
    assert facts["activation"] == {"status": None, "grace_days": None, "edition": None}
    restore = facts["system_restore"]
    assert restore == {
        "enabled": None,
        "points_read": None,
        "restore_points": None,
        "newest_age_days": None,
    }
    assert facts["system_drive"] == {"drive": None, "free_bytes": None, "size_bytes": None}
    junk_parts = safety_facts({"bitlocker": {"drives": "C:"}, "tpm": "yes", "activation": 1})
    assert junk_parts["bitlocker"] is None and junk_parts["tpm"] is None
    assert junk_parts["activation"] is None and junk_parts["system_restore"] is None


def _startup_facts_for(client, startup):
    import json

    sample = synth.build("healthy")
    files = {name: text.encode() for name, text in sample.files.items()}
    specs = json.loads(files["specs.json"])
    specs["startup"] = startup
    files["specs.json"] = json.dumps(specs).encode()
    run_id = post(client, zip_of(files)).json()["run"]["id"]
    return client.get(f"/api/runs/{run_id}").json()


def test_capture_facts_carry_the_startup_list_field_by_field_with_reasons(client):
    item = {
        "name": "Helper",
        "source": "run",
        "scope": "user",
        "enabled": True,
        "file": "setup_helper.exe",
        "folder": "temp",
        "found": True,
        "publisher": "Contoso",
        "signature": "none",
        "microsoft": False,
        "path": "C:\\Users\\Sam\\AppData\\Local\\Temp\\setup_helper.exe",
        "command": "--secret",
    }
    body = _startup_facts_for(
        client,
        {
            "error": None,
            "items_total": 2,
            "truncated": False,
            "items": [item, {"name": "Steam", "source": "run", "file": "steam.exe"}, "junk"],
            "processes": {
                "sample_seconds": 1.01,
                "logical_processors": 8,
                "process_count": 150,
                "top": [
                    {
                        "name": "chrome",
                        "instances": 20,
                        "cpu_pct": 4.5,
                        "memory_mb": 2048,
                        "cmd": "x",
                    },
                    {"name": "", "instances": 1},
                ],
            },
        },
    )
    startup = body["capture_facts"]["startup"]
    assert "Sam" not in str(startup) and "secret" not in str(startup)
    helper, steam = startup["items"]
    assert helper["file"] == "setup_helper.exe" and helper["folder"] == "temp"
    assert set(helper) == {
        "name", "source", "scope", "enabled", "file", "folder", "found",
        "publisher", "signature", "microsoft", "look",
    }  # fmt: skip
    assert helper["look"][0].startswith("Starts from a Temp folder")
    assert "Not signed by its publisher" in helper["look"]
    assert steam["folder"] == "unknown" and steam["enabled"] is None
    assert steam["look"][0].startswith("Often not needed at start-up")
    assert startup["processes"]["top"] == [
        {"name": "chrome", "instances": 20, "cpu_pct": 4.5, "memory_mb": 2048}
    ]
    assert startup["items_total"] == 2 and startup["truncated"] is False
    assert any(f["code"] == "os.startup_from_temp" for f in body["findings"])


def test_startup_facts_of_the_wrong_type_reach_the_page_as_null(client):
    body = _startup_facts_for(
        client,
        {
            "error": 5,
            "items_total": "many",
            "truncated": "no",
            "items": [
                {"name": 7, "source": "run", "scope": "everyone", "enabled": "yes",
                 "file": ["a"], "folder": "C:\\x", "found": 1, "signature": "ok",
                 "microsoft": "true", "publisher": {"a": 1}}
            ] * 400,
            "processes": {
                "sample_seconds": -1,
                "logical_processors": 2.5,
                "process_count": 10**400,
                "top": [{"name": "x", "instances": True, "cpu_pct": "high", "memory_mb": 1e999}] * 50,
            },
        },
    )  # fmt: skip
    startup = body["capture_facts"]["startup"]
    assert startup["error"] is None and startup["items_total"] is None
    assert startup["truncated"] is None
    assert len(startup["items"]) == 150
    first = startup["items"][0]
    assert first == {
        "name": None, "source": "run", "scope": None, "enabled": None, "file": None,
        "folder": "unknown", "found": None, "publisher": None, "signature": None,
        "microsoft": False, "look": [],
    }  # fmt: skip
    processes = startup["processes"]
    assert processes["sample_seconds"] is None and processes["logical_processors"] is None
    assert processes["process_count"] is None
    assert len(processes["top"]) == 20
    assert processes["top"][0] == {
        "name": "x",
        "instances": None,
        "cpu_pct": None,
        "memory_mb": None,
    }


def test_startup_facts_are_absent_for_runs_without_them(client):
    body = _startup_facts_for(client, "junk")
    assert "startup" not in body["capture_facts"]
