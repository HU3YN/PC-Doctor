"""Repair safety: what a technician must know before touching the PC.

From specs.json ``safety`` (collector 1.0.9, the quick check and the
capture; docs/run-format.md): drive encryption, Windows activation and
System Restore. None of these is a fault in the PC. They are here so that
nobody updates a BIOS on an encrypted laptop without the recovery key, or is
blamed afterwards for a Windows that was never activated. Every value is
checked before use: a run is untrusted.
"""

from __future__ import annotations

import math
import re
from typing import Any

from ..loader import RunData
from ..model import Finding, Severity, Thresholds
from . import rule

# Protection states that can ask for the recovery key at the next start
# after a firmware, TPM, motherboard or drive change. "suspended" comes back
# on by itself after the restart(s) it was suspended for.
_KEY_NEEDED = ("on", "locked", "suspended")
_NOT_ACTIVATED = ("unlicensed", "notification", "non_genuine")


def _safety(run: RunData) -> dict[str, Any] | None:
    safety = run.specs.get("safety") if isinstance(run.specs, dict) else None
    return safety if isinstance(safety, dict) else None


def _letters(drives: list[str]) -> str:
    if len(drives) == 1:
        return f"drive {drives[0]}"
    return "drives " + ", ".join(drives[:-1]) + f" and {drives[-1]}"


def _and(parts: list[str]) -> str:
    return parts[0] if len(parts) == 1 else ", ".join(parts[:-1]) + f" and {parts[-1]}"


def _drive(value: Any) -> str | None:
    if isinstance(value, str) and re.fullmatch(r"[A-Za-z]:", value):
        return value.upper()
    return None


_CONVERTING = ("encrypting", "decrypting")


def conversion_text(conversion: Any, percent: Any, where: str) -> str | None:
    """ "decrypting C: (36% still encrypted)" for a drive BitLocker is
    encrypting or decrypting right now; None for any other state."""
    if conversion not in _CONVERTING:
        return None
    text = f"{conversion} {where}"
    if isinstance(percent, bool) or not isinstance(percent, int | float):
        return text
    if not math.isfinite(percent) or not 0 <= percent <= 100:
        return text
    if conversion == "decrypting":
        return f"{text} ({percent:.0f}% still encrypted)"
    return f"{text} ({percent:.0f}% done)"


@rule(
    "safety.bitlocker_on",
    "os",
    "Drive encryption (BitLocker)",
    "A drive is encrypted with BitLocker or Windows device encryption: have the recovery "
    "key before a BIOS update or a motherboard, TPM or drive change (a note, not a fault).",
    "the drive encryption status from the collector (1.0.9)",
)
def bitlocker_on(run: RunData, t: Thresholds) -> list[Finding] | None:
    safety = _safety(run)
    bitlocker = safety.get("bitlocker") if safety else None
    if not isinstance(bitlocker, dict) or not isinstance(bitlocker.get("drives"), list):
        return None
    read = 0
    protected: list[str] = []
    suspended: list[str] = []
    converting: dict[str, str] = {}
    for entry in bitlocker["drives"][:26]:
        if not isinstance(entry, dict):
            continue
        letter = _drive(entry.get("drive"))
        encrypted = entry.get("encrypted")
        protection = entry.get("protection")
        if protection == "locked" and not isinstance(encrypted, bool):
            # A locked drive is encrypted; Windows cannot say how far while
            # it is locked.
            encrypted = True
        if letter is None or not isinstance(encrypted, bool):
            continue
        read += 1
        if encrypted and protection in _KEY_NEEDED:
            (suspended if protection == "suspended" else protected).append(letter)
            busy = conversion_text(entry.get("conversion"), entry.get("percent_encrypted"), letter)
            if busy:
                converting[letter] = busy
    if read == 0:
        return None
    every = protected + suspended
    if not every:
        return []
    which = _letters(every)
    summary = (
        f"{which[0].upper()}{which[1:]} {'is' if len(every) == 1 else 'are'} encrypted with "
        "BitLocker (or Windows device encryption). Make sure the customer has the BitLocker "
        "recovery key before a BIOS or firmware update, or a motherboard, TPM or drive change: "
        "without it, Windows can ask for the key at the next start and the data may be locked "
        "out for good."
    )
    decrypting = [d for d in every if converting.get(d, "").startswith("decrypting ")]
    if converting:
        summary += (
            " Right now BitLocker is "
            + _and(list(converting.values()))
            + (
                ". While it works the drive is busy and slower than normal, so a disk test run now "
                "is not a fair measure."
            )
        )
        if decrypting and len(decrypting) == len(every):
            summary += (
                " Once decryption finishes the drive is no longer encrypted and no key is "
                "needed; until then it still is."
            )
    elif suspended and not protected:
        summary += (
            " Protection is suspended right now. It can come back on by itself, after a set "
            "number of restarts or once Windows finishes setting up device encryption, so the "
            "key is still needed."
        )
    return [
        Finding(
            code="safety.bitlocker_on",
            category="os",
            severity=Severity.INFO,
            title=(
                f"BitLocker is decrypting {_letters(decrypting)}"
                if decrypting and len(decrypting) == len(every)
                else f"BitLocker is on for {which}"
            ),
            summary=summary,
            next_checks=[
                "Before any work, ask the customer for the recovery key (48 digits). With a "
                "Microsoft account it is at aka.ms/myrecoverykey, signed in as them; a work "
                "PC's IT department has it; otherwise it was printed or saved when BitLocker "
                "was set up.",
                "Before a BIOS update, suspend BitLocker (Control Panel > BitLocker Drive "
                "Encryption > Suspend protection) so the next start does not ask for the key.",
                "If the key cannot be found, back up the customer's files first, while Windows "
                "still starts.",
            ],
            evidence={
                "drives": every,
                "suspended": suspended,
                **({"converting": converting} if converting else {}),
            },
        )
    ]


_STATUS_TEXT = {
    "unlicensed": "it has no valid licence",
    "notification": "it is not activated and shows reminders",
    "non_genuine": "Windows found the licence not genuine",
}


@rule(
    "safety.windows_not_activated",
    "os",
    "Windows activation",
    "Windows is not activated (a warning) or runs in an activation grace period (a note): "
    "tell the customer before the repair, so it is not put down to the work.",
    "the activation status from the collector (1.0.9); never the product key",
)
def windows_not_activated(run: RunData, t: Thresholds) -> list[Finding] | None:
    safety = _safety(run)
    activation = safety.get("activation") if safety else None
    status = activation.get("status") if isinstance(activation, dict) else None
    if not isinstance(status, str) or status not in (*_NOT_ACTIVATED, "grace", "licensed"):
        return None
    if status == "licensed":
        return []
    next_checks = [
        "Open Settings > System > Activation for the reason and the error code.",
        "Tell the customer before you start, and note it on the job, so it is not put down to "
        "the repair.",
    ]
    if status == "grace":
        days = activation.get("grace_days")
        left = ""
        if (
            isinstance(days, int | float)
            and not isinstance(days, bool)
            and math.isfinite(days)
            and 0 <= days < 10000
        ):
            left = " with less than a day left" if days < 1 else f" with about {days:.0f} days left"
        return [
            Finding(
                code="safety.windows_not_activated",
                category="os",
                severity=Severity.INFO,
                title="Windows is in its activation grace period",
                summary=(
                    f"Windows runs on a grace period{left}: it is not fully activated yet. "
                    "This often follows a hardware change such as a new motherboard. When the "
                    "period ends, Windows asks to be activated."
                ),
                next_checks=next_checks,
                evidence={"status": status, "grace_days": days if left else None},
            )
        ]
    return [
        Finding(
            code="safety.windows_not_activated",
            category="os",
            severity=Severity.WARNING,
            title="Windows is not activated",
            summary=(
                f"Windows reports that {_STATUS_TEXT[status]}. Some settings are locked and a "
                "reminder stays on screen. A motherboard change can also undo activation on a PC "
                "whose licence is tied to its hardware."
            ),
            next_checks=[
                *next_checks,
                "If the PC came with Windows, the key stored in the firmware usually activates it "
                "again after a reinstall; otherwise the customer needs a licence.",
            ],
            evidence={"status": status},
        )
    ]


@rule(
    "safety.no_restore_point",
    "os",
    "System Restore",
    "System Restore is off, or there is no restore point from the last 30 days: make one "
    "before changing drivers or updates (a note, not a fault).",
    "the System Restore setting and restore points from the collector (1.0.9; the points "
    "need administrator rights)",
)
def no_restore_point(run: RunData, t: Thresholds) -> list[Finding] | None:
    safety = _safety(run)
    restore = safety.get("system_restore") if safety else None
    if not isinstance(restore, dict):
        return None
    enabled = restore.get("enabled")
    count = restore.get("restore_points")
    age = restore.get("newest_age_days")
    points_read = restore.get("points_read") is True
    count = count if isinstance(count, int) and not isinstance(count, bool) and count >= 0 else None
    age = (
        float(age)
        if isinstance(age, int | float)
        and not isinstance(age, bool)
        and math.isfinite(age)
        and age >= 0
        else None
    )
    steps = [
        "Make a restore point before you change drivers, updates or settings: Start > type "
        "'Create a restore point' > select the Windows drive > Configure > Turn on system "
        "protection (if it is off) > OK > Create.",
    ]
    if enabled is False:
        return [
            Finding(
                code="safety.no_restore_point",
                category="os",
                severity=Severity.INFO,
                title="System Restore is off",
                summary=(
                    "System Restore (system protection) is turned off, so Windows cannot be put "
                    "back to an earlier state if a driver or an update goes wrong during the "
                    "repair."
                ),
                next_checks=steps,
                evidence={"enabled": False},
            )
        ]
    if enabled is not True or not points_read or count is None:
        # On, but the points could not be listed (no administrator rights).
        return [] if enabled is True and not points_read else None
    if count == 0:
        return [
            Finding(
                code="safety.no_restore_point",
                category="os",
                severity=Severity.INFO,
                title="There is no restore point",
                summary=(
                    "System Restore is on but holds no restore point, so there is nothing to go "
                    "back to if a driver or an update goes wrong during the repair."
                ),
                next_checks=steps,
                evidence={"enabled": True, "restore_points": 0},
            )
        ]
    if age is not None and age >= t.restore_point_old_days:
        return [
            Finding(
                code="safety.no_restore_point",
                category="os",
                severity=Severity.INFO,
                title=f"The newest restore point is {age:.0f} days old",
                summary=(
                    f"The newest restore point is {age:.0f} days old. Going back to it would also "
                    "undo everything installed since, so a fresh one before the repair is safer."
                ),
                next_checks=steps,
                evidence={"enabled": True, "restore_points": count, "newest_age_days": age},
            )
        ]
    return []
