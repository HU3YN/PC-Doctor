"""Regression tests for bugs the fuzz tests in fuzz/ found (2026-11-14).

Each test is the smallest input that showed the bug. See fuzz/README.md.
"""

from __future__ import annotations

import io
import json

import pytest

from pcdoctor_analysis import analyze_run_dir, load_run_dir, synth
from pcdoctor_analysis.presentmon import (
    PresentMonError,
    compute_frame_stats,
    parse_presentmon_csv,
)
from pcdoctor_analysis.rules import storage, system
from pcdoctor_analysis.sensors import parse_sensors_csv

HUGE_FIELD = '"' + "a" * 140_000 + '"'  # over the csv module's 131072 field limit


def crashed_checks(result) -> list[str]:
    return [note for note in result.notes if " failed: " in note]


def test_presentmon_field_over_csv_limit_is_a_presentmon_error(tmp_path):
    path = tmp_path / "presentmon.csv"
    path.write_text(f"MsBetweenPresents\n{HUGE_FIELD}\n")
    with pytest.raises(PresentMonError):
        parse_presentmon_csv(path)


def test_sensors_field_over_csv_limit_is_a_value_error(tmp_path):
    path = tmp_path / "sensors.csv"
    path.write_text(f"elapsed_s,cpu_temp_c\n0,{HUGE_FIELD}\n")
    with pytest.raises(ValueError):
        parse_sensors_csv(path)


def test_run_with_damaged_csv_files_is_a_note_not_a_crash(tmp_path):
    (tmp_path / "presentmon.csv").write_text(f"MsBetweenPresents\n{HUGE_FIELD}\n")
    (tmp_path / "sensors.csv").write_text(f"elapsed_s\n{HUGE_FIELD}\n")
    run = load_run_dir(tmp_path)
    assert run.frames is None and run.sensors is None
    assert any(note.startswith("Frame times:") for note in run.notes)
    assert any(note.startswith("Sensors:") for note in run.notes)


def test_sensors_infinite_elapsed_time_is_dropped(tmp_path):
    path = tmp_path / "sensors.csv"
    path.write_text("elapsed_s,cpu_temp_c\ninf,50\n-inf,51\n1e999,52\n")
    data = parse_sensors_csv(path)
    assert data.elapsed_s == [0.0, 1.0, 2.0]  # the row number stands in


def test_sensors_duplicate_column_has_one_value_per_sample(tmp_path):
    path = tmp_path / "sensors.csv"
    path.write_text("elapsed_s,gpu_temp_c,gpu_temp_c\n0,50,60\n")
    data = parse_sensors_csv(path)
    assert data.samples == 1
    assert len(data.series["gpu_temp_c"]) == 1


@pytest.mark.parametrize("module", [storage, system])
@pytest.mark.parametrize(
    "value",
    [pytest.param(10**400, id="400-digit-int"), "1e999", "-inf", "nan", float("inf")],
)
def test_rule_numbers_are_finite_or_none(module, value):
    assert module._number(value) is None


def test_huge_drive_temperature_does_not_crash_the_check(tmp_path):
    disks = {"physical_disks": [{"name": "SSD", "reliability": {"temperature_c": 10**400}}]}
    (tmp_path / "disks.json").write_text(json.dumps(disks))
    result = analyze_run_dir(tmp_path)
    assert crashed_checks(result) == []


def test_infinite_volume_size_stays_out_of_the_result(tmp_path):
    disks = {"volumes": [{"drive_letter": "C", "size_bytes": "1e999", "free_bytes": "1"}]}
    (tmp_path / "disks.json").write_text(json.dumps(disks))
    result = analyze_run_dir(tmp_path)
    assert crashed_checks(result) == []
    json.dumps(result.to_dict(), allow_nan=False)


@pytest.mark.parametrize("bad_id", [[], {}, [41], True, "41"])
def test_event_id_that_is_not_a_number_does_not_crash_the_checks(tmp_path, bad_id):
    events = {
        "window_days": 30,
        "events": [
            {
                "time": "2026-10-11T13:12:00Z",
                "provider": provider,
                "id": bad_id,
                "level": "Error",
                "message": "A fatal hardware error has occurred.",
            }
            for provider in ("Microsoft-Windows-WHEA-Logger", "disk", "Ntfs")
        ],
    }
    (tmp_path / "events.json").write_text(json.dumps(events))
    result = analyze_run_dir(tmp_path)
    assert crashed_checks(result) == []
    json.dumps(result.to_dict(), allow_nan=False)


@pytest.mark.parametrize("frame_time", ["5e-324", "1E-310", "1e308"])
def test_absurd_frame_times_are_skipped(frame_time):
    # 1000 / 5e-324 is inf, and two frames of 1e308 ms sum to inf: the frame
    # statistics then held inf and the result could not be stored as JSON.
    text = f"Application,MsBetweenPresents\ngame.exe,{frame_time}\ngame.exe,16.6\ngame.exe,{frame_time}\n"
    data = parse_presentmon_csv(io.StringIO(text, newline=""))
    assert data.frame_times_ms == [16.6]
    json.dumps(compute_frame_stats(data).to_dict(), allow_nan=False)


# Security audit, 2026-12-10: small uploads that unpacked into huge memory use.


def test_sensors_with_too_many_rows_is_a_value_error(tmp_path):
    from pcdoctor_analysis.sensors import MAX_SENSOR_ROWS

    path = tmp_path / "sensors.csv"
    path.write_text("elapsed_s\n" + "1\n" * (MAX_SENSOR_ROWS + 1))
    with pytest.raises(ValueError, match="rows"):
        parse_sensors_csv(path)
    path.write_text("elapsed_s\n" + "1\n" * MAX_SENSOR_ROWS)
    assert parse_sensors_csv(path).samples == MAX_SENSOR_ROWS


def test_a_run_with_a_huge_sensor_file_still_loads_without_it(tmp_path):
    from pcdoctor_analysis.sensors import MAX_SENSOR_ROWS

    (tmp_path / "manifest.json").write_text('{"schema_version": 1}')
    (tmp_path / "sensors.csv").write_text(
        "elapsed_s,cpu_load_pct\n" + "1,5\n" * (MAX_SENSOR_ROWS + 10)
    )
    run = load_run_dir(tmp_path)
    assert run.sensors is None


def test_oversized_json_files_are_skipped(tmp_path):
    from pcdoctor_analysis.loader import MAX_EVENTS_JSON_BYTES, MAX_JSON_BYTES

    (tmp_path / "manifest.json").write_text('{"schema_version": 1}')
    (tmp_path / "specs.json").write_text("[" + "{}," * (MAX_JSON_BYTES // 3) + "{}]")
    (tmp_path / "events.json").write_text("[" + "{}," * (MAX_EVENTS_JSON_BYTES // 3) + "{}]")
    run = load_run_dir(tmp_path)
    assert any("specs.json is too large" in note for note in run.notes)
    assert any("events.json is too large" in note for note in run.notes)
    assert run.events == []


def test_presentmon_reader_does_not_keep_every_row(tmp_path):
    # It kept every row's cells until the program was chosen: 1.3 GB at the
    # 2,000,000-row limit, over the 768 MB pods (2026-12-10). Now it counts in
    # one pass and reads the chosen swap chain's numbers in a second. On these
    # 150,000 rows: 51.6 MB peak before, 8.3 MB after.
    import tracemalloc

    from pcdoctor_analysis.presentmon import parse_presentmon_csv

    lines = [
        "Application,ProcessID,SwapChainAddress,TimeInSeconds,MsBetweenPresents,"
        "MsGPUActive,MsCPUBusy,PresentMode,Dropped"
    ]
    for i in range(150_000):
        app = ("game.exe", "chat.exe", "browser.exe")[i % 3]
        lines.append(
            f"{app},{i % 3},0xA,{i / 500:.5f},6.94,{3 + i % 7},2.5,Hardware: Independent Flip,0"
        )
    path = tmp_path / "presentmon.csv"
    path.write_text("\n".join(lines) + "\n")
    tracemalloc.start()
    try:
        data = parse_presentmon_csv(path)
        peak = tracemalloc.get_traced_memory()[1]
    finally:
        tracemalloc.stop()
    assert len(data.frame_times_ms) == 50_000
    assert peak < 20 * 2**20, f"peak {peak / 2**20:.1f} MB"


def test_presentmon_reader_reads_a_stream_twice_and_strips_the_bom(tmp_path):
    import io

    from pcdoctor_analysis.presentmon import parse_presentmon_csv

    text = "Application,MsBetweenPresents\ngame.exe,7\ngame.exe,8\nchat.exe,16\n"
    from_stream = parse_presentmon_csv(io.StringIO(text))
    path = tmp_path / "pm.csv"
    path.write_bytes(b"\xef\xbb\xbf" + text.encode())
    from_file = parse_presentmon_csv(path)
    assert from_stream.frame_times_ms == from_file.frame_times_ms == [7.0, 8.0]


def test_nan_and_infinity_in_json_read_as_null(tmp_path):
    # Fuzz find 2026-12-15: page_file.automatic = NaN reached the evidence of
    # os.no_page_file, and the result could not be stored as JSON.
    sample = synth.build("healthy")
    sample.write(tmp_path)
    specs = json.loads((tmp_path / "specs.json").read_text(encoding="utf-8"))
    specs["page_file"] = {"automatic": "__NAN__", "files": 0, "total_mb": "__BIG__"}
    text = json.dumps(specs).replace('"__NAN__"', "NaN").replace('"__BIG__"', "1e999")
    (tmp_path / "specs.json").write_text(text, encoding="utf-8")
    result = analyze_run_dir(tmp_path)
    json.dumps(result.to_dict(), allow_nan=False)
    finding = next(f for f in result.findings if f.code == "os.no_page_file")
    assert finding.evidence["managed_by_windows"] is None


def test_a_huge_integer_in_the_load_and_memory_tests_is_ignored():
    # Fuzz find 2026-12-16: "seconds": 10**400 in stress_test made
    # float() raise OverflowError, and the check crashed.
    from pcdoctor_analysis.rules import memtest, stress

    assert stress._number(10**400) is None
    assert memtest._number(10**400) is None
    assert stress._number(12) == 12.0
