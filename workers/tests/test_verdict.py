"""The health summary (verdict.py): every fault type maps to a part and an
action, and one PC's runs combine into one plain answer per part."""

from __future__ import annotations

import copy
import json
from pathlib import Path

import pytest

from pcdoctor_analysis.model import CATEGORIES
from pcdoctor_analysis.rules import all_rules
from pcdoctor_analysis.verdict import (
    ACTIONS,
    CATEGORY_PART,
    MAPPINGS,
    PARTS,
    build_verdict,
    disks_from_json,
)

DATA = Path(__file__).parent / "verdict_runs"


def runs(name: str) -> list[dict]:
    return json.loads((DATA / f"{name}.json").read_text(encoding="utf-8"))["runs"]


def by_part(verdict: dict) -> dict[str, dict]:
    return {p["part"]: p for p in verdict["parts"]}


# ------------------------------------------------------------- the mapping


def test_every_rule_has_a_mapping_and_no_mapping_is_left_over():
    codes = {r.code for r in all_rules()}
    assert set(MAPPINGS) == codes, (
        f"no mapping: {sorted(codes - set(MAPPINGS))}; no rule: {sorted(set(MAPPINGS) - codes)}"
    )


@pytest.mark.parametrize("code", sorted(MAPPINGS))
def test_each_mapping_is_valid(code):
    mapping = MAPPINGS[code]
    assert mapping.part in PARTS or mapping.part == "by_category"
    assert mapping.action in ACTIONS[:4]
    assert all(c in ("low", "medium", "high") for c in mapping.confidence)
    assert mapping.info in ("clean", "note", "advice", "never")
    assert mapping.source in ("health", "test", "history", "setup", "measured")
    assert mapping.quality in ("low", "medium", "high")
    assert all(p in PARTS for p in mapping.covers)
    # "replace" only from the part's own report or a test of it.
    if mapping.action == "replace":
        assert mapping.source in ("health", "test"), code


def test_every_category_has_a_part():
    assert set(CATEGORIES) - {"performance", "no_fault_found", "other"} <= set(CATEGORY_PART)


def finding(code: str, severity: str, **evidence) -> dict:
    rule = next(r for r in all_rules() if r.code == code)
    return {
        "code": code,
        "category": rule.category,
        "severity": severity,
        "title": f"{rule.title} finding",
        "summary": f"{rule.detects} More words here.",
        "next_checks": [f"Step for {code}."],
        "evidence": evidence,
    }


def one_run(*findings: dict, mode: str = "quick", checks=None, device=None, **extra) -> dict:
    return {
        "id": extra.pop("id", "r1"),
        "mode": mode,
        "started_at": extra.pop("started_at", "2026-12-18T10:00:00Z"),
        "findings": list(findings),
        "checks": checks if checks is not None else [],
        "device": device or {"cpu": "Test CPU", "type": "desktop"},
        **extra,
    }


EVIDENCE = {
    "storage.slow_disk": {
        "drive_letter": "C",
        "disk_name": "Disk A",
        "kind": "nvme",
        "slow": ["x"],
    },
    "storage.disk_test_errors": {"drive_letter": "C", "disk_name": "Disk A", "verify_errors": 3},
    "storage.io_errors": {"disk_numbers": [0]},
    "storage.low_space": {"drive": "C"},
    "storage.disk_unhealthy": {"disk": "Disk A"},
    "storage.ssd_worn": {"disk": "Disk A"},
    "storage.drive_hot": {"disk": "Disk A"},
    "storage.windows_on_hdd": {"disk_number": 0},
}
DISKS = [{"number": 0, "name": "Disk A", "bus": "NVMe", "letters": ["C"], "system": True}]


@pytest.mark.parametrize("code", sorted(MAPPINGS))
@pytest.mark.parametrize("severity", ["critical", "warning", "info"])
def test_each_fault_type_lands_on_its_part(code, severity):
    mapping = MAPPINGS[code]
    item = finding(code, severity, **EVIDENCE.get(code, {}))
    verdict = build_verdict([one_run(item, disks=DISKS)])
    holding = [p for p in verdict["parts"] if code in p["finding_codes"]]
    assert holding, f"{code} ({severity}) is on no part"
    part = holding[0]
    expected = mapping.part
    if expected == "by_category":
        expected = CATEGORY_PART.get(item["category"], "motherboard_bios")
    assert part["part"].split(":")[0] == expected
    if expected == "storage":
        assert part["part"] == "storage:C"
        assert part["label"] == "Drive C: Disk A"
    if severity == "info":
        # A note never says replace or repair.
        assert part["action"] in ("settings", "update", "ok", "not_tested")
        if part["action"] in ("settings", "update"):
            assert part["confidence"] == "low"
    else:
        assert part["action"] in ACTIONS[:4]
        assert part["why"] and part["steps"]
        assert part["run_ids"] == ["r1"]


def test_expected_actions_for_the_clear_cases():
    cases = {
        ("storage.disk_unhealthy", "critical"): ("replace", "high"),
        ("storage.ssd_worn", "critical"): ("replace", "high"),
        ("storage.disk_test_errors", "critical"): ("replace", "high"),
        ("memory.test_errors", "critical"): ("replace", "high"),
        ("memory.diagnostic_failed", "critical"): ("replace", "high"),
        ("cpu.stress_errors", "critical"): ("replace", "medium"),
        ("power.battery_worn", "warning"): ("replace", "high"),
        ("thermal.cpu_hot", "critical"): ("repair", "high"),
        ("power.unexpected_shutdown", "critical"): ("repair", "medium"),
        ("driver.gpu_old", "warning"): ("update", "medium"),
        ("cpu.raptor_lake_bios", "critical"): ("update", "high"),
        ("memory.slow_speed", "warning"): ("settings", "medium"),
        ("os.power_saver_plan", "warning"): ("settings", "high"),
    }
    for (code, severity), (action, confidence) in cases.items():
        item = finding(code, severity, **EVIDENCE.get(code, {}))
        device = {"cpu": "X", "type": "laptop"}
        verdict = build_verdict([one_run(item, disks=DISKS, device=device)])
        part = next(p for p in verdict["parts"] if code in p["finding_codes"])
        assert (part["action"], part["confidence"]) == (action, confidence), code


def test_the_stress_and_memory_errors_say_or_its_settings():
    verdict = build_verdict([one_run(finding("cpu.stress_errors", "critical"), mode="stress")])
    assert "or its settings" in by_part(verdict)["cpu"]["why"]
    verdict = build_verdict([one_run(finding("memory.test_errors", "critical", errors_total=4))])
    assert "XMP/EXPO" in by_part(verdict)["memory"]["why"]


# ------------------------------------------------------ the real runs


def test_the_owners_desktop():
    verdict = build_verdict(runs("desktop"))
    parts = by_part(verdict)
    assert verdict["worst_action"] == "repair"
    assert verdict["counts"]["replace"] == 0
    assert verdict["headline"].startswith("2 parts need a repair or a closer look")
    # The disk errors are about a drive that is not in the PC now, and the
    # disk test of C: ran clean: said, and never "replace".
    disk3 = parts["storage:disk3"]
    assert disk3["action"] == "repair" and disk3["confidence"] == "low"
    assert "not in this PC now" in disk3["why"]
    assert "disk test of C: Samsung SSD 970 EVO Plus 2TB ran clean" in disk3["why"]
    assert parts["storage:C"]["action"] == "ok" and parts["storage:C"]["confidence"] == "high"
    assert set(parts["storage:C"]["tested_by"]) == {"check", "disk_test"}
    assert parts["storage:D"]["action"] == "ok" and parts["storage:D"]["confidence"] == "medium"
    # Startup: 15 programs and 2 missing entries, a low-confidence setting.
    startup = parts["startup_software"]
    assert startup["action"] == "settings"
    assert {"os.many_startup_items", "os.startup_missing_file"} <= set(startup["finding_codes"])
    # The Wi-Fi drops to the router: the network, with the adapter named.
    network = parts["network_adapter"]
    assert network["action"] == "repair"
    assert network["label"].startswith("Network: MediaTek Wi-Fi 6E")
    assert network["tested_by"] == ["network_test"]
    # Clean CPU and memory tests.
    assert parts["cpu"]["action"] == "ok" and parts["cpu"]["tested_by"] == ["cpu_test"]
    assert parts["memory"]["action"] == "ok" and parts["memory"]["tested_by"] == ["memory_test"]
    assert parts["cooling"]["action"] == "ok"
    assert verdict["counts"]["not_tested"] == 0
    assert "battery" not in parts  # a desktop
    # Ordered worst first.
    order = [p["action"] for p in verdict["parts"]]
    assert order == sorted(order, key=lambda a: ACTIONS.index(a))


def test_the_laptop():
    verdict = build_verdict(runs("laptop"))
    parts = by_part(verdict)
    # The slow disk test (a warning) asks for a repair, not a replacement.
    assert parts["storage:C"]["action"] == "repair"
    assert parts["battery"]["action"] == "ok"
    assert parts["power_supply"]["label"] == "Charger and power delivery"
    network = parts["network_adapter"]
    assert network["action"] == "repair"
    assert "network.old_adapter_driver" in network["finding_codes"]
    assert any("driver" in step.lower() for step in network["steps"])
    assert parts["drivers"]["action"] == "update" and parts["drivers"]["confidence"] == "low"
    # The newest check wins: BitLocker was decrypting by the second check.
    assert "BitLocker is decrypting drive C:" in parts["windows"]["notes"]
    assert "BitLocker is on for drive C:" not in parts["windows"]["notes"]


def test_a_check_alone_leaves_the_tested_parts_not_tested():
    quick = [r for r in runs("desktop") if r["mode"] == "quick"]
    verdict = build_verdict(quick)
    parts = by_part(verdict)
    for key, test in (("memory", "memory"), ("cpu", "cpu"), ("network_adapter", "network")):
        assert parts[key]["action"] == "not_tested", key
        assert parts[key]["suggested_test"] == test
        assert parts[key]["steps"]
    assert "So far: no hardware errors" in parts["memory"]["why"]
    assert parts["storage:C"]["action"] == "ok"
    assert parts["storage:C"]["confidence"] == "medium"
    assert "Not tested:" in verdict["summary"]


# ------------------------------------------------------- combining runs


def test_the_newest_run_of_a_check_wins():
    old = one_run(
        finding("os.startup_missing_file", "info"),
        id="old",
        started_at="2026-12-17T10:00:00Z",
        checks=[{"code": "os.startup_missing_file", "status": "found"}],
    )
    new = one_run(
        id="new",
        started_at="2026-12-18T10:00:00Z",
        checks=[{"code": "os.startup_missing_file", "status": "passed"}],
    )
    for order in ([old, new], [new, old]):
        part = by_part(build_verdict(order))["startup_software"]
        assert part["action"] == "ok"
        assert part["run_ids"] == ["new"]


def test_disk_tests_of_two_drives_both_count():
    disks = DISKS + [{"number": 1, "name": "Disk B", "bus": "SATA", "letters": ["D"]}]
    slow = finding("storage.slow_disk", "warning", drive_letter="D", disk_name="Disk B", slow=["x"])
    clean = finding("storage.slow_disk", "info", drive_letter="C", disk_name="Disk A", kind="nvme")
    first = one_run(slow, mode="disk_test", id="d", disks=disks, started_at="2026-12-18T10:00:00Z")
    second = one_run(
        clean, mode="disk_test", id="c", disks=disks, started_at="2026-12-18T11:00:00Z"
    )
    parts = by_part(build_verdict([first, second]))
    assert parts["storage:D"]["action"] == "repair"
    assert parts["storage:C"]["action"] == "ok" and parts["storage:C"]["confidence"] == "high"


def test_disk_errors_against_a_clean_disk_test_of_the_same_drive():
    errors = finding("storage.io_errors", "warning", disk_numbers=[0], newest_age_days=40)
    clean = finding("storage.slow_disk", "info", drive_letter="C", disk_name="Disk A", kind="nvme")
    verdict = build_verdict(
        [
            one_run(errors, disks=DISKS),
            one_run(
                clean, mode="disk_test", id="r2", disks=DISKS, started_at="2026-12-18T11:00:00Z"
            ),
        ]
    )
    part = by_part(verdict)["storage:C"]
    assert part["action"] == "repair"
    assert part["confidence"] == "low"  # medium, lowered by the clean test
    assert "But the disk test ran clean" in part["why"]
    assert "40 days old" in part["why"]
    assert part["run_ids"] == ["r1", "r2"]


def test_a_failing_drive_stays_replace_even_with_a_clean_disk_test():
    bad = finding("storage.disk_unhealthy", "critical", disk="Disk A")
    clean = finding("storage.slow_disk", "info", drive_letter="C", disk_name="Disk A", kind="nvme")
    verdict = build_verdict([one_run(bad, clean, mode="disk_test", disks=DISKS)])
    part = by_part(verdict)["storage:C"]
    assert (part["action"], part["confidence"]) == ("replace", "high")
    assert "reports itself failing" in part["why"]
    assert verdict["headline"] == "1 part likely needs replacing: drive C: Disk A"


def test_memory_errors_from_history_against_a_clean_memory_test():
    whea = finding("hardware.whea_corrected", "warning")
    whea["category"] = "memory"
    clean = finding("memory.test_errors", "info", errors_total=0, passes_completed=2, gb_tested=12)
    verdict = build_verdict([one_run(whea), one_run(clean, mode="memory_test", id="m")])
    part = by_part(verdict)["memory"]
    assert part["action"] == "repair" and part["confidence"] == "low"
    assert "memory test ran clean" in part["why"]


def test_a_memory_test_that_tested_too_little_is_not_clean():
    short = finding("memory.test_errors", "info", errors_total=0, gb_tested=0.1)
    part = by_part(build_verdict([one_run(short, mode="memory_test")]))["memory"]
    assert part["action"] == "not_tested"
    assert part["notes"] == ["PC Doctor memory test finding"]


def test_temperatures_from_a_quick_check_do_not_count_as_cooling_tested():
    checks = [{"code": "thermal.cpu_hot", "status": "passed"}]
    assert by_part(build_verdict([one_run(checks=checks)]))["cooling"]["action"] == "not_tested"
    stress = one_run(mode="stress", checks=checks)
    part = by_part(build_verdict([stress]))["cooling"]
    assert (part["action"], part["confidence"]) == ("ok", "high")


def test_usb_and_absent_disks_are_labelled_and_low_confidence():
    disks = DISKS + [{"number": 4, "name": "Stick", "bus": "USB", "letters": ["F"]}]
    usb = finding("storage.io_errors", "warning", disk_numbers=[4], removable_only=True)
    part = by_part(build_verdict([one_run(usb, disks=disks)]))["storage:F"]
    assert part["label"] == "USB drive F: Stick"
    assert part["confidence"] == "low"
    unknown = finding("storage.io_errors", "warning", disk_numbers=[])
    part = by_part(build_verdict([one_run(unknown, disks=disks)]))["storage:unknown"]
    assert part["action"] == "repair"


def test_nothing_at_all():
    verdict = build_verdict([])
    assert verdict["headline"] == "Nothing could be checked yet"
    assert verdict["worst_action"] == "not_tested"
    assert all(p["action"] == "not_tested" for p in verdict["parts"])


def test_all_good_and_the_headline_words():
    verdict = build_verdict(runs("desktop"))
    good = copy.deepcopy(runs("desktop"))
    for run in good:
        run["findings"] = [f for f in run["findings"] if f["severity"] == "info"]
        run["findings"] = [f for f in run["findings"] if not f["code"].startswith("os.")]
        for check in run["checks"]:
            check["status"] = "passed" if check["status"] == "found" else check["status"]
    verdict = build_verdict(good)
    assert verdict["headline"] == "No problems found in the parts that were tested"
    assert verdict["worst_action"] == "ok"
    assert verdict["summary"].endswith("parts tested fine.")


def test_the_output_shape():
    verdict = build_verdict(runs("laptop"))
    assert set(verdict) == {"headline", "summary", "worst_action", "counts", "parts"}
    assert set(verdict["counts"]) == set(ACTIONS)
    assert sum(verdict["counts"].values()) == len(verdict["parts"])
    for part in verdict["parts"]:
        assert {
            "part",
            "label",
            "action",
            "confidence",
            "why",
            "steps",
            "finding_codes",
            "run_ids",
            "tested_by",
        } <= set(part)
        assert part["why"]
        assert "—" not in part["why"]
    json.dumps(verdict)


def test_disks_from_json_takes_only_what_it_expects():
    document = {
        "physical_disks": [
            {"name": " Disk A ", "number": 0, "bus_type": "NVMe"},
            {"name": 5, "number": True},
            "junk",
        ],
        "volumes": [
            {"drive_letter": "c", "disk_number": 0, "is_system": True},
            {"drive_letter": "EVIL", "disk_number": 0},
            {"drive_letter": "D", "disk_number": "0"},
        ],
    }
    assert disks_from_json(document) == [
        {"number": 0, "name": "Disk A", "bus": "NVMe", "letters": ["C"], "system": True},
        {"number": None, "name": None, "bus": None, "letters": [], "system": False},
    ]
    assert disks_from_json(None) == []
    assert disks_from_json({"physical_disks": "x"}) == []


def test_a_newer_check_of_other_drives_keeps_an_older_drive_finding():
    # The failing drive was unplugged (or a run listed other drives): its
    # finding stays; a newer check of the same drive replaces it.
    bad = finding("storage.disk_unhealthy", "critical", disk="Disk A")
    other = [{"number": 1, "name": "Disk B", "bus": "SATA", "letters": ["D"]}]
    checks = [{"code": "storage.disk_unhealthy", "status": "passed"}]
    old = one_run(bad, id="old", disks=DISKS, checks=[], started_at="2026-12-18T09:00:00Z")
    newer = one_run(id="new", disks=other + DISKS[:0], checks=checks)
    parts = by_part(build_verdict([old, newer]))
    assert parts["storage:C"]["action"] == "replace"
    healed = one_run(id="new", disks=DISKS, checks=checks)
    parts = by_part(build_verdict([old, healed]))
    assert parts["storage:C"]["action"] == "ok"


def test_a_tests_own_passed_checks_do_not_contradict_its_findings():
    # The owner's Wi-Fi: lost pings, while the same network test's signal
    # check passed. That is not "another test ran clean".
    network = by_part(build_verdict(runs("desktop")))["network_adapter"]
    assert network["confidence"] == "medium"
    assert "ran clean" not in network["why"]


# ------------------------------------------------- found in review (r11)


def test_headline_names_an_unknown_drive_and_windows_properly():
    unknown = finding("storage.io_errors", "warning", disk_numbers=[])
    verdict = build_verdict([one_run(unknown, disks=DISKS)])
    assert verdict["headline"].endswith(": a drive (Windows did not say which)")
    crash = finding("stability.bluescreen", "warning")
    crash["category"] = "os"
    verdict = build_verdict([one_run(crash)])
    assert verdict["headline"] == "1 part needs a repair or a closer look: Windows"


def test_an_idle_check_does_not_undo_heat_found_under_load():
    passes = [
        {"code": code, "status": "passed"}
        for code in ("thermal.cpu_hot", "thermal.cpu_throttling", "thermal.gpu_hot")
    ]
    hot = one_run(finding("thermal.cpu_hot", "critical"), mode="stress", id="s")
    later = one_run(id="q", started_at="2026-12-18T11:00:00Z", checks=passes)
    cooling = by_part(build_verdict([hot, later]))["cooling"]
    assert (cooling["action"], cooling["run_ids"]) == ("repair", ["s"])
    # A hot graphics card in a game stays after a CPU test (the GPU idles).
    game = one_run(finding("thermal.gpu_hot", "critical"), mode="capture", id="g")
    stress = one_run(mode="stress", id="st", started_at="2026-12-18T11:00:00Z", checks=passes)
    assert by_part(build_verdict([game, stress]))["cooling"]["action"] == "repair"
    # A later load test that runs cool does clear it; so does a later quick
    # check after a quick check found it.
    cool = one_run(mode="stress", id="s2", started_at="2026-12-18T12:00:00Z", checks=passes)
    assert by_part(build_verdict([hot, later, cool]))["cooling"]["action"] == "ok"
    idle_hot = one_run(finding("thermal.cpu_hot", "warning"), id="q1")
    assert by_part(build_verdict([idle_hot, later]))["cooling"]["action"] == "not_tested"


def test_disk_numbers_are_read_in_the_run_that_wrote_them():
    # Disk 1 was the WD drive in the first run; a USB stick plugged in later
    # took number 1. The old disk errors are about the WD drive.
    first = [
        {"number": 0, "name": "Samsung", "bus": "NVMe", "letters": ["C"], "system": True},
        {"number": 1, "name": "WD", "bus": "SATA", "letters": ["D"]},
    ]
    second = [
        first[0],
        {"number": 2, "name": "WD", "bus": "SATA", "letters": ["D"]},
        {"number": 1, "name": "Stick", "bus": "USB", "letters": ["E"]},
    ]
    errors = finding("storage.io_errors", "warning", disk_numbers=[1])
    old = one_run(errors, id="a", disks=first, started_at="2026-12-18T09:00:00Z")
    new = one_run(id="b", disks=second, checks=[{"code": "storage.drive_hot", "status": "passed"}])
    parts = by_part(build_verdict([old, new]))
    assert parts["storage:D"]["action"] == "repair"
    assert "storage:E" not in parts


def test_a_newer_check_of_a_usb_drive_replaces_the_older_finding():
    disks = DISKS + [{"number": 1, "name": "Stick", "bus": "USB", "letters": ["F"]}]
    full = finding("storage.low_space", "warning", drive="F")
    old = one_run(full, id="old", disks=disks, started_at="2026-12-18T09:00:00Z")
    new = one_run(id="new", disks=disks, checks=[{"code": "storage.low_space", "status": "passed"}])
    parts = by_part(build_verdict([old, new]))
    assert "storage:F" not in parts  # fixed, and USB drives are not listed otherwise
    assert parts["storage:C"]["action"] == "ok"


def test_two_drives_of_the_same_model_are_two_parts_and_never_guessed():
    twins = [
        {"number": 0, "name": "Samsung 870", "bus": "SATA", "letters": ["C"], "system": True},
        {"number": 1, "name": "Samsung 870", "bus": "SATA", "letters": ["D"]},
    ]
    checks = [{"code": "storage.drive_hot", "status": "passed"}]
    parts = by_part(build_verdict([one_run(disks=twins, checks=checks)]))
    assert parts["storage:C"]["action"] == parts["storage:D"]["action"] == "ok"
    # The finding names only the model: which of the two is not known.
    bad = finding("storage.disk_unhealthy", "critical", disk="Samsung 870")
    verdict = build_verdict([one_run(bad, disks=twins, checks=checks)])
    parts = by_part(verdict)
    failing = parts["storage:Samsung 870"]
    assert failing["action"] == "replace"
    assert failing["label"] == "One of the 2 Samsung 870 drives (C: or D:)"
    assert verdict["headline"] == (
        "1 part likely needs replacing: one of the 2 Samsung 870 drives (C: or D:)"
    )
    assert parts["storage:C"]["action"] != "replace" and parts["storage:D"]["action"] != "replace"
    # Without drive letters they keep apart by disk number.
    bare = [dict(d, letters=[]) for d in twins]
    parts = by_part(build_verdict([one_run(disks=bare, checks=checks)]))
    assert parts["storage:disk0"]["label"] == "Drive Samsung 870 (disk 0)"
    assert "storage:disk1" in parts


def test_a_part_read_with_only_a_note_is_not_called_not_tested():
    laptop = {"cpu": "X", "type": "laptop"}
    worn = finding("power.battery_worn", "info", lost_pct=25)
    battery = by_part(build_verdict([one_run(worn, device=laptop)]))["battery"]
    assert (battery["action"], battery["confidence"]) == ("ok", "low")
    assert "not read" not in battery["why"]
    assert battery["why"] == "Laptop battery health finding."
    # A drive or a part that needs a test is still untested with only a note.
    short = finding("memory.test_errors", "info", errors_total=0, gb_tested=0.1)
    assert by_part(build_verdict([one_run(short)]))["memory"]["action"] == "not_tested"
    stopped = finding("storage.disk_test_errors", "info", drive_letter="C", disk_name="Disk A")
    part = by_part(build_verdict([one_run(stopped, mode="disk_test", disks=DISKS)]))["storage:C"]
    assert part["action"] == "not_tested"
