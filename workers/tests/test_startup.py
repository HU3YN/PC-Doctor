"""The startup rules (rules/startup.py) on specs.json ``startup`` from the
collector's PCDoctorStartup.psm1."""

from __future__ import annotations

import copy
import json

from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.rules import all_rules, run_rules, startup

from .conftest import make_run

T = Thresholds()


def one(findings):
    assert findings is not None and len(findings) == 1, findings
    return findings[0]


def item(name, file, **fields):
    base = {
        "name": name,
        "source": "run",
        "scope": "user",
        "enabled": True,
        "file": file,
        "folder": "program_files",
        "found": True,
        "publisher": "Contoso Ltd",
        "signature": "valid",
        "microsoft": False,
    }
    base.update(fields)
    return base


# What a cluttered home PC looks like: Windows' own tray icon, a few
# well-behaved programs, game stores and chat apps, one updater in Temp,
# an unsigned tool and a leftover entry.
SAMPLE = {
    "source": "registry, startup folders, scheduled tasks, services",
    "error": None,
    "items_total": 9,
    "truncated": False,
    "items": [
        item("SecurityHealth", "SecurityHealthSystray.exe", folder="windows", microsoft=True),
        item("Steam", "steam.exe"),
        item("Discord", "Update.exe", folder="appdata"),
        item("MicrosoftEdgeAutoLaunch_0A1B", "msedge.exe", microsoft=True),
        item("Helper", "setup_helper.exe", folder="temp", signature="none"),
        item("Fan Tool", "fantool.exe", signature="none", publisher=None),
        item("Old Sync", "oldsync.exe", found=False, signature=None),
        item("Spotify", "Spotify.exe", folder="appdata", enabled=False),
        item("Contoso Service", "contososvc.exe", source="service", scope="machine"),
    ],
    "processes": {
        "sample_seconds": 1.0,
        "logical_processors": 8,
        "process_count": 180,
        "top": [{"name": "chrome", "instances": 22, "cpu_pct": 3.5, "memory_mb": 2100}],
    },
}


def run_with(startup_doc):
    return make_run(specs={"startup": startup_doc})


def changed(**fields):
    doc = copy.deepcopy(SAMPLE)
    doc.update(fields)
    return doc


def test_four_new_fault_types_are_registered_as_os():
    rules = {r.code: r for r in all_rules()}
    for code in (
        "os.many_startup_items",
        "os.startup_from_temp",
        "os.unsigned_startup",
        "os.startup_missing_file",
    ):
        assert rules[code].category == "os"


def test_no_startup_reading_is_not_checked():
    run = make_run(specs={})
    for function in (
        startup.many_startup_items,
        startup.startup_from_temp,
        startup.unsigned_startup,
        startup.startup_missing_file,
    ):
        assert function(run, T) is None
    # A reading that failed and listed nothing is not "passed" either.
    failed = run_with({"error": "the Run keys could not be read", "items": []})
    assert startup.startup_from_temp(failed, T) is None
    # An empty list that did read is a clean PC.
    assert startup.startup_from_temp(run_with({"error": None, "items": []}), T) == []


def test_items_are_checked_field_by_field():
    good = startup.item_from(item("A", "a.exe", folder="nowhere", signature="weird", enabled="yes"))
    assert good is not None
    assert good.folder == "unknown" and good.signature is None and good.enabled is None
    assert good.on  # unknown means on: Windows has not recorded it being turned off
    assert startup.item_from(item("A", "a.exe", source="driver")) is None
    assert startup.item_from("junk") is None
    long = startup.item_from(item("x" * 500, ["not", "text"], publisher=7))
    assert long.name == "x" * 120 and long.file is None and long.publisher is None


def test_look_reasons_explain_without_judging():
    items = {i["name"]: startup.item_from(i) for i in SAMPLE["items"]}
    assert startup.look_reasons(items["SecurityHealth"]) == []
    temp = startup.look_reasons(items["Helper"])
    assert temp[0].startswith("Starts from a Temp folder")
    assert "Not signed by its publisher" in temp
    assert startup.look_reasons(items["Old Sync"]) == ["The file it starts is not there any more"]
    assert startup.look_reasons(items["Steam"])[0].startswith(
        "Often not needed at start-up: a game"
    )
    # Matched on the name when the file is a generic updater.
    assert startup.look_reasons(items["Discord"])[0].startswith("Often not needed")
    assert startup.look_reasons(items["MicrosoftEdgeAutoLaunch_0A1B"])[0].startswith(
        "Often not needed at start-up: starts Edge"
    )
    downloads = startup.item_from(item("Tool", "tool.exe", folder="user_folder"))
    assert "Downloads" in startup.look_reasons(downloads)[0]
    invalid = startup.item_from(item("Bad", "bad.exe", signature="invalid"))
    assert startup.look_reasons(invalid) == ["Its signature does not check out"]
    text = json.dumps([startup.look_reasons(i) for i in items.values()]).lower()
    assert "malware" not in text and "virus" not in text


def test_many_startup_items_counts_what_is_on_and_not_windows_own():
    assert startup.many_startup_items(run_with(SAMPLE), T) == []
    extra = [item(f"Tool {n}", f"tool{n}.exe") for n in range(9)]
    # 6 on in the sample outside Windows (Spotify is off, the service and
    # SecurityHealth do not count) + 9 = 15.
    doc = changed(items=SAMPLE["items"] + extra)
    finding = one(startup.many_startup_items(run_with(doc), T))
    assert finding.severity == Severity.INFO
    assert finding.title == "15 programs start with Windows"
    assert finding.evidence["sign_in_items_on"] == 15
    assert finding.evidence["sign_in_items_off"] == 1
    assert finding.evidence["services"] == 1
    assert finding.evidence["commonly_not_needed"] == [
        "Steam",
        "Discord",
        "MicrosoftEdgeAutoLaunch_0A1B",
    ]
    assert "Steam (steam.exe)" in finding.summary
    assert "Task Manager" in finding.next_checks[0]
    # One fewer: quiet.
    fewer = changed(items=SAMPLE["items"] + extra[:-1])
    assert startup.many_startup_items(run_with(fewer), T) == []


def test_startup_from_temp_warns_and_leaves_run_once_alone():
    finding = one(startup.startup_from_temp(run_with(SAMPLE), T))
    assert finding.severity == Severity.WARNING
    assert finding.title == "A startup program runs from a Temp folder"
    assert "Helper (setup_helper.exe)" in finding.summary
    assert "not proof" in finding.summary and "malware" not in finding.summary.lower()
    assert finding.evidence == {"items": ["Helper"], "sources": ["run"], "unsigned": 1}
    installer = changed(items=[item("Setup", "setup.exe", folder="temp", source="run_once")])
    assert startup.startup_from_temp(run_with(installer), T) == []
    off = changed(items=[item("Setup", "setup.exe", folder="temp", enabled=False)])
    assert startup.startup_from_temp(run_with(off), T) == []
    # The file is gone (Temp was cleaned): a leftover entry, which the
    # missing-file note reports, not a program running from Temp.
    gone = changed(items=[item("Setup", "setup.exe", folder="temp", found=False)])
    assert startup.startup_from_temp(run_with(gone), T) == []
    assert one(startup.startup_missing_file(run_with(gone), T)).severity == Severity.INFO
    two = changed(items=[item("A", "a.exe", folder="temp"), item("B", "b.exe", folder="temp")])
    assert one(startup.startup_from_temp(run_with(two), T)).title.startswith("2 startup programs")


def test_unsigned_startup_is_a_note():
    finding = one(startup.unsigned_startup(run_with(SAMPLE), T))
    assert finding.severity == Severity.INFO
    assert finding.title == "2 startup programs are not signed"
    assert finding.evidence["items"] == ["Helper", "Fan Tool"]
    invalid = changed(items=[item("Bad", "bad.exe", signature="invalid")])
    finding = one(startup.unsigned_startup(run_with(invalid), T))
    assert "does not check out" in finding.summary
    assert finding.title == "A startup program is not signed"
    # Through the engine, which turns "1 startup item(s)" into the singular.
    findings, _, _ = run_rules(run_with(invalid), T)
    (engine,) = [f for f in findings if f.code == "os.unsigned_startup"]
    assert engine.summary.startswith("1 startup item runs a file"), engine.summary
    # Signed ones only: passed. No signature checked at all: not checked.
    assert startup.unsigned_startup(run_with(changed(items=[item("A", "a.exe")])), T) == []
    unchecked = changed(items=[item("A", "a.exe", signature=None)])
    assert startup.unsigned_startup(run_with(unchecked), T) is None


def test_startup_missing_file_is_a_note_for_what_is_on():
    finding = one(startup.startup_missing_file(run_with(SAMPLE), T))
    assert finding.severity == Severity.INFO
    assert finding.evidence["items"] == ["Old Sync"]
    off = changed(items=[item("Old", "old.exe", found=False, enabled=False)])
    assert startup.startup_missing_file(run_with(off), T) == []


def test_hostile_startup_documents_do_not_break_the_rules():
    for doc in (
        "junk",
        [],
        {"items": "junk"},
        {"items": [None, 1, "x", [], {}]},
        {"items": [{"source": "run", "name": {"a": 1}, "enabled": "no", "found": 0}]},
        {"items": [item("A", "a.exe")] * 1000},
    ):
        findings, _, errors = run_rules(run_with(doc))
        assert errors == []
        assert all(f.code.startswith("os.") or f.category != "os" for f in findings)


def test_the_sample_in_full_through_the_engine():
    findings, checks, errors = run_rules(run_with(SAMPLE))
    assert errors == []
    codes = {f.code for f in findings}
    assert {"os.startup_from_temp", "os.unsigned_startup", "os.startup_missing_file"} <= codes
    status = {c.code: c.status for c in checks}
    assert status["os.many_startup_items"] == "passed"


def test_lists_and_objects_in_text_fields_are_ignored():
    """Found by fuzz/test_fuzz_startup.py: a list as the source raised
    TypeError (unhashable) in the set lookup."""
    assert startup.item_from({"source": ["run"]}) is None
    parsed = startup.item_from({"source": "run", "folder": {"a": 1}, "signature": ["valid"]})
    assert parsed.folder == "unknown" and parsed.signature is None
