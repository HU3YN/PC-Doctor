"""safety.*: what to know before working on the PC (specs.json safety)."""

from __future__ import annotations

from typing import Any

import pytest

from pcdoctor_analysis.loader import RunData
from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.rules import all_rules, run_rules, safety

T = Thresholds()


def drive(letter: str = "C:", encrypted: Any = True, protection: Any = "on") -> dict[str, Any]:
    return {
        "drive": letter,
        "system": letter == "C:",
        "encrypted": encrypted,
        "protection": protection,
        "conversion": "encrypted" if encrypted else "decrypted",
        "percent_encrypted": 100 if encrypted else 0,
    }


def safe_run(**fields: Any) -> RunData:
    body: dict[str, Any] = {
        "elevated": True,
        "bitlocker": {"source": "wmi", "drives": [drive("C:", False, "off")]},
        "tpm": {"present": True, "ready": True, "version": "2.0", "source": "wmi"},
        "firmware": "uefi",
        "secure_boot": True,
        "activation": {
            "status": "licensed",
            "license_status": 1,
            "grace_days": None,
            "edition": "Professional",
        },
        "system_restore": {
            "enabled": True,
            "points_read": True,
            "restore_points": 3,
            "newest_restore_point": "2026-12-10T10:00:00Z",
            "newest_age_days": 6.0,
        },
        "system_drive": {"drive": "C:", "free_bytes": 120 * 10**9, "size_bytes": 500 * 10**9},
    }
    body.update(fields)
    return RunData(manifest={"mode": "quick"}, specs={"safety": body})


def one(findings):
    assert findings is not None and len(findings) == 1
    return findings[0]


def test_three_rules_are_registered():
    codes = {r.code for r in all_rules()}
    assert {"safety.bitlocker_on", "safety.windows_not_activated", "safety.no_restore_point"} <= (
        codes
    )


@pytest.mark.parametrize("specs", [{}, {"safety": None}, {"safety": "on"}, {"safety": [1]}])
def test_no_safety_facts_means_not_checked(specs):
    run = RunData(specs=specs)
    for function in (safety.bitlocker_on, safety.windows_not_activated, safety.no_restore_point):
        assert function(run, T) is None


def test_a_safe_pc_passes_every_check():
    findings, checks, errors = run_rules(safe_run())
    assert errors == []
    assert not [f for f in findings if f.code.startswith("safety.")]
    status = {c.code: c.status for c in checks if c.code.startswith("safety.")}
    assert status == {
        "safety.bitlocker_on": "passed",
        "safety.windows_not_activated": "passed",
        "safety.no_restore_point": "passed",
    }


def test_bitlocker_on_is_a_note_with_the_recovery_key_first():
    run = safe_run(bitlocker={"source": "wmi", "drives": [drive("C:"), drive("D:", False, "off")]})
    found = one(safety.bitlocker_on(run, T))
    assert found.severity is Severity.INFO
    assert found.title == "BitLocker is on for drive C:"
    assert "recovery key" in found.summary
    assert "BIOS" in found.summary and "locked out" in found.summary
    assert "recovery key" in found.next_checks[0]
    assert found.evidence == {"drives": ["C:"], "suspended": []}


def test_bitlocker_lists_every_encrypted_drive_and_says_when_suspended():
    run = safe_run(
        bitlocker={
            "source": "shell",
            "drives": [drive("C:", True, "suspended"), drive("d:", True, "suspended")],
        }
    )
    found = one(safety.bitlocker_on(run, T))
    assert found.title == "BitLocker is on for drives C: and D:"
    assert found.summary.startswith("Drives C: and D: are encrypted")
    assert "suspended" in found.summary
    three = safe_run(bitlocker={"drives": [drive("C:"), drive("D:"), drive("E:", True, "locked")]})
    assert one(safety.bitlocker_on(three, T)).title == "BitLocker is on for drives C:, D: and E:"


def test_bitlocker_off_or_unknown():
    off = safe_run(bitlocker={"drives": [drive("C:", True, "off"), drive("D:", False, "off")]})
    assert safety.bitlocker_on(off, T) == []
    unknown = safe_run(bitlocker={"drives": [drive("C:", None, None)]})
    assert safety.bitlocker_on(unknown, T) is None
    assert safety.bitlocker_on(safe_run(bitlocker=None), T) is None
    assert safety.bitlocker_on(safe_run(bitlocker={"drives": []}), T) is None


@pytest.mark.parametrize(
    "junk",
    [
        {"drives": "C:"},
        {"drives": [None, 3, "C:"]},
        {"drives": [drive("C:\\Users\\x")]},
        {"drives": [drive(7)]},  # type: ignore[arg-type]
        {"drives": [drive("CC")]},
        {"drives": [drive("C:", "yes", "on")]},
        {"drives": [drive("\u00e9:")]},
    ],
)
def test_bitlocker_ignores_junk(junk):
    assert safety.bitlocker_on(safe_run(bitlocker=junk), T) is None


def test_not_activated_is_a_warning():
    for status, words in (
        ("unlicensed", "no valid licence"),
        ("notification", "not activated"),
        ("non_genuine", "not genuine"),
    ):
        found = one(safety.windows_not_activated(safe_run(activation={"status": status}), T))
        assert found.severity is Severity.WARNING
        assert found.title == "Windows is not activated"
        assert words in found.summary
        assert "Activation" in found.next_checks[0]


def test_grace_period_is_a_note_with_the_days_left():
    run = safe_run(activation={"status": "grace", "grace_days": 29.6})
    found = one(safety.windows_not_activated(run, T))
    assert found.severity is Severity.INFO
    assert "about 30 days left" in found.summary
    for days in (None, "x", True, float("nan"), -1, 1e9):
        run = safe_run(activation={"status": "grace", "grace_days": days})
        found = one(safety.windows_not_activated(run, T))
        assert "days left" not in found.summary
        assert found.evidence["grace_days"] is None


@pytest.mark.parametrize("activation", [None, {}, {"status": None}, {"status": 1}, {"status": "x"}])
def test_activation_unknown_is_not_checked(activation):
    assert safety.windows_not_activated(safe_run(activation=activation), T) is None


def test_system_restore_off():
    run = safe_run(system_restore={"enabled": False, "points_read": False})
    found = one(safety.no_restore_point(run, T))
    assert found.severity is Severity.INFO
    assert found.title == "System Restore is off"
    assert "Create a restore point" in found.next_checks[0]


def test_no_restore_point_and_an_old_one():
    none = safe_run(system_restore={"enabled": True, "points_read": True, "restore_points": 0})
    assert one(safety.no_restore_point(none, T)).title == "There is no restore point"
    old = safe_run(
        system_restore={
            "enabled": True,
            "points_read": True,
            "restore_points": 2,
            "newest_age_days": 45.2,
        }
    )
    found = one(safety.no_restore_point(old, T))
    assert found.title == "The newest restore point is 45 days old"
    assert found.evidence["newest_age_days"] == 45.2
    fresh = safe_run(
        system_restore={
            "enabled": True,
            "points_read": True,
            "restore_points": 2,
            "newest_age_days": 29.0,
        }
    )
    assert safety.no_restore_point(fresh, T) == []


def test_restore_points_unreadable_without_administrator_rights():
    on = safe_run(system_restore={"enabled": True, "points_read": False, "restore_points": None})
    assert safety.no_restore_point(on, T) == []
    unknown = safe_run(system_restore={"enabled": None, "points_read": False})
    assert safety.no_restore_point(unknown, T) is None


@pytest.mark.parametrize(
    "restore",
    [
        None,
        "on",
        {"enabled": "yes", "points_read": True, "restore_points": 0},
        {"enabled": True, "points_read": True, "restore_points": "0"},
        {"enabled": True, "points_read": True, "restore_points": True},
        {"enabled": True, "points_read": True, "restore_points": -1},
    ],
)
def test_restore_junk_is_not_checked(restore):
    assert safety.no_restore_point(safe_run(system_restore=restore), T) is None


@pytest.mark.parametrize("age", ["old", True, float("inf"), float("nan"), -3])
def test_restore_junk_age_is_ignored(age):
    run = safe_run(
        system_restore={
            "enabled": True,
            "points_read": True,
            "restore_points": 2,
            "newest_age_days": age,
        }
    )
    assert safety.no_restore_point(run, T) == []


def test_a_locked_drive_counts_even_when_its_encryption_could_not_be_read():
    # Win32_EncryptableVolume cannot read the conversion state of a locked
    # data drive, so older collectors sent encrypted null with protection
    # "locked". A locked drive is encrypted: it needs its key.
    run = safe_run(bitlocker={"drives": [drive("C:", False, "off"), drive("D:", None, "locked")]})
    found = one(safety.bitlocker_on(run, T))
    assert found.title == "BitLocker is on for drive D:"
    assert found.evidence["drives"] == ["D:"]


def test_suspended_protection_is_not_promised_back_after_one_restart():
    # Suspended can last until someone resumes it (or until device
    # encryption is set up), not only to the next restart.
    run = safe_run(bitlocker={"drives": [drive("C:", True, "suspended")]})
    found = one(safety.bitlocker_on(run, T))
    assert "turns itself back on after a restart" not in found.summary
    assert "can come back on by itself" in found.summary


def test_grace_period_under_a_day_does_not_say_zero_days():
    for days in (0, 0.3, 0.49):
        run = safe_run(activation={"status": "grace", "grace_days": days})
        found = one(safety.windows_not_activated(run, T))
        assert "about 0 days" not in found.summary
        assert "less than a day left" in found.summary
