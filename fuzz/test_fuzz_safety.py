"""Fuzz the repair safety facts: the API's safety_facts (the run page's
"Before you start" box) and the safety.* rules.

For ANY specs.json "safety" value:

* safety_facts returns a dict that is plain JSON (no NaN or Infinity), each
  field of the type the web page expects, and text only from the words the
  collector writes, so nothing else in the upload (a recovery key, a product
  key, a path) can reach the page;
* the safety rules never raise, and return None or findings of their own code.
"""

from __future__ import annotations

import json
import math
import re

import strategies
from hypothesis import given
from hypothesis import strategies as st
from pcdoctor_analysis.loader import RunData
from pcdoctor_analysis.model import Thresholds
from pcdoctor_analysis.rules import safety as rules
from pcdoctor_api.routers.runs import safety_facts

WORDS = {
    "source": {"wmi", "shell"},
    "protection": {"on", "off", "suspended", "locked"},
    "conversion": {
        "decrypted",
        "encrypted",
        "encrypting",
        "decrypting",
        "encryption_paused",
        "decryption_paused",
    },
    "version": {"1.2", "2.0"},
    "firmware": {"uefi", "legacy"},
    "status": {"licensed", "unlicensed", "grace", "notification", "non_genuine"},
}

any_safety = st.one_of(strategies.safety(), strategies.junk)


def _number(value: object) -> bool:
    return value is None or (
        isinstance(value, int | float)
        and not isinstance(value, bool)
        and math.isfinite(value)
        and value >= 0
    )


def _flag(value: object) -> bool:
    return value is None or isinstance(value, bool)


@given(any_safety)
def test_safety_facts_are_typed_and_carry_only_known_words(value: object) -> None:
    facts = safety_facts(value)
    assert isinstance(facts, dict)
    json.dumps(facts, allow_nan=False)
    if not facts:
        return
    assert _flag(facts["elevated"]) and _flag(facts["secure_boot"])
    assert facts["firmware"] in WORDS["firmware"] | {None}
    bitlocker = facts["bitlocker"]
    if bitlocker is not None:
        assert bitlocker["source"] in WORDS["source"] | {None}
        assert len(bitlocker["drives"]) <= 26
        for drive in bitlocker["drives"]:
            assert re.fullmatch(r"[A-Z]:", drive["drive"])
            assert _flag(drive["system"]) and _flag(drive["encrypted"])
            assert drive["protection"] in WORDS["protection"] | {None}
            assert drive["conversion"] in WORDS["conversion"] | {None}
            assert _number(drive["percent_encrypted"])
            assert (
                drive["percent_encrypted"] is None or drive["percent_encrypted"] <= 100
            )
    if facts["tpm"] is not None:
        assert _flag(facts["tpm"]["present"]) and _flag(facts["tpm"]["ready"])
        assert facts["tpm"]["version"] in WORDS["version"] | {None}
    if facts["activation"] is not None:
        assert facts["activation"]["status"] in WORDS["status"] | {None}
        assert _number(facts["activation"]["grace_days"])
        edition = facts["activation"]["edition"]
        assert edition is None or re.fullmatch(r"[A-Za-z][A-Za-z0-9]{0,39}", edition)
    restore = facts["system_restore"]
    if restore is not None:
        assert _flag(restore["enabled"]) and _flag(restore["points_read"])
        assert _number(restore["restore_points"]) and _number(
            restore["newest_age_days"]
        )
    space = facts["system_drive"]
    if space is not None:
        assert space["drive"] is None or re.fullmatch(r"[A-Z]:", space["drive"])
        assert _number(space["free_bytes"]) and _number(space["size_bytes"])


@given(any_safety)
def test_safety_rules_never_raise(value: object) -> None:
    run = RunData(specs={"safety": value})
    for code, function in (
        ("safety.bitlocker_on", rules.bitlocker_on),
        ("safety.windows_not_activated", rules.windows_not_activated),
        ("safety.no_restore_point", rules.no_restore_point),
    ):
        result = function(run, Thresholds())
        assert result is None or isinstance(result, list)
        for finding in result or []:
            assert finding.code == code
            json.dumps(finding.evidence, allow_nan=False)
