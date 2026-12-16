"""events_all.json (optional): the loader reads it on its own limit, and the
event meanings the dashboard shows come from what the rules already know."""

from __future__ import annotations

import json

from pcdoctor_analysis import analyze_run_dir, eventinfo
from pcdoctor_analysis.loader import MAX_ALL_EVENTS, MAX_EVENTS_ALL_JSON_BYTES, load_run_dir


def _event(**extra):
    return {
        "time": "2026-12-01T10:00:00Z",
        "log": "System",
        "provider": "disk",
        "id": 7,
        "level": "Error",
        "message": "The device, \\Device\\Harddisk1\\DR1, has a bad block.",
        **extra,
    }


def test_a_run_without_the_file_has_none(tmp_path):
    (tmp_path / "manifest.json").write_text(json.dumps({"schema_version": 1}))
    run = load_run_dir(tmp_path)
    assert run.all_events is None
    assert run.notes == []


def test_the_file_is_read_and_capped(tmp_path):
    events = [_event(id=7), _event(id=[1]), "junk"] + [_event()] * (MAX_ALL_EVENTS + 10)
    (tmp_path / "events_all.json").write_text(json.dumps({"window_days": 30, "events": events}))
    run = load_run_dir(tmp_path)
    assert run.all_events is not None
    assert len(run.all_events) <= MAX_ALL_EVENTS
    assert run.all_events[0]["id"] == 7
    assert run.all_events[1]["id"] is None  # not a whole number
    # It is shown on the dashboard only: the rules read events.json.
    assert run.events == [] and not run.events_collected


def test_a_one_event_file_from_powershell_is_a_list(tmp_path):
    (tmp_path / "events_all.json").write_text(json.dumps({"events": _event()}))
    assert len(load_run_dir(tmp_path).all_events or []) == 1


def test_a_file_over_its_limit_is_skipped_with_a_note(tmp_path):
    padding = "x" * (MAX_EVENTS_ALL_JSON_BYTES + 10)
    (tmp_path / "events_all.json").write_text(json.dumps({"events": [], "pad": padding}))
    run = load_run_dir(tmp_path)
    assert run.all_events is None
    assert any("events_all.json is too large" in note for note in run.notes)


def test_the_file_does_not_change_the_diagnosis(tmp_path):
    (tmp_path / "events.json").write_text(json.dumps({"window_days": 30, "events": []}))
    before = analyze_run_dir(tmp_path)
    (tmp_path / "events_all.json").write_text(json.dumps({"events": [_event()] * 50}))
    after = analyze_run_dir(tmp_path)
    assert [f.code for f in after.findings] == [f.code for f in before.findings]


def test_meanings_come_from_what_the_rules_know():
    blue = eventinfo.describe(
        "Microsoft-Windows-WER-SystemErrorReporting", 1001, "The bugcheck was: 0x00000124 (0x0)."
    )
    assert blue is not None and "WHEA_UNCORRECTABLE_ERROR" in blue
    assert "bad block" in (eventinfo.describe("disk", 7) or "")
    assert "Processor Core" in (eventinfo.describe("Microsoft-Windows-WHEA-Logger", 18) or "")
    assert "corrected" in (eventinfo.describe("Microsoft-Windows-WHEA-Logger", 19) or "")
    assert eventinfo.describe("Display", 4101) is not None
    assert eventinfo.describe("microsoft-windows-kernel-power", 41) is not None
    # Unknown events and odd ids get no meaning, never a guess.
    assert eventinfo.describe("Service Control Manager", 7000) is None
    assert eventinfo.describe("disk", "7") is None
    assert eventinfo.describe("disk", True) is None


def test_rule_codes_name_real_checks():
    from pcdoctor_analysis.rules import all_rules

    known = {rule.code for rule in all_rules()}
    pairs = [
        ("Microsoft-Windows-WHEA-Logger", 18),
        ("Microsoft-Windows-WHEA-Logger", 19),
        ("Microsoft-Windows-Kernel-Power", 41),
        ("Microsoft-Windows-Kernel-Power", 86),
        ("Microsoft-Windows-WER-SystemErrorReporting", 1001),
        ("Microsoft-Windows-MemoryDiagnostics-Results", 1102),
        ("Microsoft-Windows-Kernel-Processor-Power", 37),
        ("Display", 4101),
        ("stornvme", 129),
        ("Ntfs", 55),
    ]
    for provider, number in pairs:
        codes = eventinfo.rule_codes(provider, number)
        assert codes and set(codes) <= known, (provider, number)
    assert eventinfo.rule_codes("Microsoft-Windows-MemoryDiagnostics-Results", 1101) == ()
    assert eventinfo.rule_codes("Application Error", 1000) == ()


def test_kernel_power_41_goes_to_the_rule_that_reads_it():
    kp = "Microsoft-Windows-Kernel-Power"
    wer = "Microsoft-Windows-WER-SystemErrorReporting"
    crash = {"provider": kp, "id": 41, "time": "t1", "data": {"BugcheckCode": "292"}}
    silent = {"provider": kp, "id": 41, "time": "t2", "data": {"BugcheckCode": "0"}}
    bare = {"provider": kp, "id": 41, "time": "t3"}
    alone = eventinfo.codes_by_event([crash, silent, bare, "junk"])
    assert alone[(kp.lower(), 41, "t1")] == ("stability.bluescreen",)
    assert alone[(kp.lower(), 41, "t2")] == ("power.unexpected_shutdown",)
    assert alone[(kp.lower(), 41, "t3")] == ("power.unexpected_shutdown",)
    # With a BugCheck event the blue-screen rule reads that one instead.
    named = eventinfo.codes_by_event([crash, {"provider": wer, "id": 1001, "time": "t4"}])
    assert (kp.lower(), 41, "t1") not in named
    assert named[(wer.lower(), 1001, "t4")] == ("stability.bluescreen",)
