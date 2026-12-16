"""Fuzz the startup facts and rules on hostile specs.json ``startup``.

The run page's facts (api/pcdoctor_api/routers/runs.py, startup_facts) and
the os.* startup rules (workers/pcdoctor_analysis/rules/startup.py) read a
field anyone can write in an uploaded zip. Their contract: never raise, give
only the documented keys with values of the documented types, never let
NaN or Infinity through, and stay within the item caps.
"""

from __future__ import annotations

import json

import strategies
from hypothesis import given
from hypothesis import strategies as st
from pcdoctor_analysis.loader import RunData
from pcdoctor_analysis.model import Thresholds
from pcdoctor_analysis.rules import startup as startup_rules
from pcdoctor_api.routers.runs import startup_facts

ITEM_KEYS = {
    "name",
    "source",
    "scope",
    "enabled",
    "file",
    "folder",
    "found",
    "publisher",
    "signature",
    "microsoft",
    "look",
}


def _optional(value, kind) -> bool:
    return value is None or isinstance(value, kind)


@given(st.one_of(strategies._startup(), strategies.junk))
def test_startup_facts_are_typed_and_capped(document) -> None:
    facts = startup_facts(document)
    json.dumps(facts, allow_nan=False)
    if not isinstance(document, dict):
        assert facts == {}
        return
    assert set(facts) == {"error", "items_total", "truncated", "items", "processes"}
    assert len(facts["items"]) <= 150
    for item in facts["items"]:
        assert set(item) == ITEM_KEYS
        assert item["source"] in startup_rules.SOURCES
        assert item["folder"] in startup_rules.FOLDERS | {"unknown"}
        assert _optional(item["enabled"], bool) and _optional(item["found"], bool)
        assert isinstance(item["microsoft"], bool)
        assert all(isinstance(reason, str) for reason in item["look"])
    if facts["processes"] is not None:
        assert len(facts["processes"]["top"]) <= 20
        for row in facts["processes"]["top"]:
            assert isinstance(row["name"], str)
            for key in ("instances", "cpu_pct", "memory_mb"):
                value = row[key]
                assert value is None or (not isinstance(value, bool) and value >= 0)


@given(st.one_of(strategies._startup(), strategies.junk))
def test_startup_rules_never_raise(document) -> None:
    run = RunData(specs={"startup": document})
    for function in (
        startup_rules.many_startup_items,
        startup_rules.startup_from_temp,
        startup_rules.unsigned_startup,
        startup_rules.startup_missing_file,
    ):
        findings = function(run, Thresholds())
        if findings:
            json.dumps([f.to_dict() for f in findings], allow_nan=False)
