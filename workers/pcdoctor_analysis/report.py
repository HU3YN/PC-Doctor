"""One diagnosis, one page: the PC Doctor app's results screen.

    python -m pcdoctor_analysis.report SESSION_DIR --html report.html [--json summary.json]

SESSION_DIR holds the run folders one diagnosis wrote (the check, the disk
test, the CPU load test, the memory test). Each is analysed, the parts
verdict is built from all of them together, and the answer is written as a
single HTML file with no scripts and no outside links, which the app shows
in its own window. Nothing is uploaded anywhere.
"""

from __future__ import annotations

import argparse
import json
import sys
from html import escape
from pathlib import Path
from typing import Any

from .analyze import analyze_run
from .loader import load_run_dir
from .verdict import build_verdict, disks_from_json

GIB = 1024**3

ACTION_WORD = {
    "replace": "Replace",
    "repair": "Fix",
    "update": "Update",
    "settings": "Change a setting",
    "ok": "OK",
    "not_tested": "Not tested",
}
ACTION_COLOUR = {
    "replace": "#b3261e",
    "repair": "#c25e00",
    "update": "#8a6d00",
    "settings": "#8a6d00",
    "ok": "#1b7a3a",
    "not_tested": "#666666",
}
MODE_WORD = {
    "quick": "Check (specs, drive health, crash history)",
    "disk_test": "Drive speed test",
    "stress": "CPU stress test",
    "memory_test": "Memory test",
    "network_test": "Network test",
}
DISK_TESTS = (
    ("seq_read", "Sequential read", "mb_per_s", "MB/s"),
    ("seq_write", "Sequential write", "mb_per_s", "MB/s"),
    ("rand_read_qd1", "Random 4K read", "iops", "IOPS"),
    ("rand_write_qd1", "Random 4K write", "iops", "IOPS"),
)
SENSORS = (
    "cpu_temp_c",
    "cpu_power_w",
    "cpu_clock_mhz",
    "cpu_load_pct",
    "gpu_temp_c",
    "gpu_hotspot_c",
    "gpu_power_w",
    "gpu_load_pct",
)


def _num(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    return float(value)


def _fmt(value: Any, digits: int = 0) -> str:
    number = _num(value)
    if number is None:
        return "-"
    return f"{number:,.{digits}f}"


def load_session(folder: Path) -> list[dict[str, Any]]:
    """Every run folder in the session, analysed, oldest first. A folder
    that cannot be read is skipped with a note instead of stopping the
    report."""
    runs: list[dict[str, Any]] = []
    for path in sorted(p for p in folder.iterdir() if p.is_dir()):
        if not (path / "manifest.json").is_file():
            continue
        try:
            data = load_run_dir(path)
            result = analyze_run(data)
        except Exception as error:  # one bad run must not lose the others
            runs.append({"folder": path.name, "error": str(error)[:300]})
            continue
        manifest = data.manifest
        captured = data.captured_at
        runs.append(
            {
                "folder": path.name,
                "manifest": manifest,
                "specs": data.specs,
                "disks_raw": data.disks,
                "result": result.to_dict(),
                "input": {
                    "id": path.name,
                    "mode": str(manifest.get("mode") or ""),
                    "started_at": captured.isoformat() if captured else "",
                    "findings": [f.to_dict() for f in result.findings],
                    "checks": [c.to_dict() for c in result.checks],
                    "device": result.device,
                    "disks": disks_from_json(data.disks),
                    "facts": _facts(manifest),
                },
            }
        )
    runs.sort(key=lambda r: str(r.get("input", {}).get("started_at") or ""))
    return runs


def _facts(manifest: dict[str, Any]) -> dict[str, Any]:
    facts: dict[str, Any] = {}
    disk_test = manifest.get("disk_test")
    letter = disk_test.get("drive_letter") if isinstance(disk_test, dict) else None
    if isinstance(letter, str) and len(letter.strip()) == 1 and letter.strip().isalpha():
        facts["disk_test_drive"] = letter.strip().upper()
    network = manifest.get("network_test")
    adapter = network.get("adapter") if isinstance(network, dict) else None
    name = adapter.get("description") if isinstance(adapter, dict) else None
    if isinstance(name, str) and name.strip():
        facts["network_adapter"] = name.strip()[:120]
    return facts


def summarise(runs: list[dict[str, Any]]) -> dict[str, Any]:
    good = [r for r in runs if "input" in r]
    verdict = build_verdict(r["input"] for r in good)
    device: dict[str, Any] = {}
    for run in good:
        device.update({k: v for k, v in run["result"]["device"].items() if v})
    return {
        "verdict": verdict,
        "device": device,
        "runs": good,
        "errors": [r for r in runs if "error" in r],
    }


# ------------------------------------------------------------------ HTML

CSS = """
body{font-family:Segoe UI,Arial,sans-serif;margin:0;padding:18px 22px;color:#1d1d1d;
background:#fff;font-size:14px}
h1{font-size:22px;margin:0 0 4px}
h2{font-size:16px;margin:22px 0 8px;border-bottom:1px solid #ddd;padding-bottom:4px}
.head{padding:12px 14px;border-left:6px solid #666;background:#f6f6f6}
.muted{color:#666}
table{border-collapse:collapse;width:100%}
td,th{text-align:left;padding:5px 8px;border-bottom:1px solid #eee;vertical-align:top}
th{width:30%;color:#444;font-weight:600}
.tag{display:inline-block;padding:1px 8px;color:#fff;font-weight:600;font-size:12px}
.part{margin:0 0 12px;padding:8px 10px;border:1px solid #e3e3e3}
.part ul{margin:4px 0 0 18px;padding:0}
.small{font-size:12px}
"""


def _tag(action: str) -> str:
    colour = ACTION_COLOUR.get(action, "#666666")
    word = ACTION_WORD.get(action, action)
    return f'<span class="tag" style="background:{colour}">{escape(word)}</span>'


def _rows(pairs: list[tuple[str, str]]) -> str:
    return "".join(f"<tr><th>{escape(k)}</th><td>{escape(v)}</td></tr>" for k, v in pairs if v)


def _specs_section(summary: dict[str, Any]) -> str:
    device = summary["device"]
    pairs = [
        ("Computer", str(device.get("system") or "")),
        ("Processor", str(device.get("cpu") or "")),
        ("Graphics", str(device.get("gpu") or "")),
        (
            "Memory",
            f"{_fmt(device.get('ram_gb'))} GB"
            + (f" in {device['ram_modules']} sticks" if _num(device.get("ram_modules")) else "")
            if _num(device.get("ram_gb"))
            else "",
        ),
        ("Motherboard", str(device.get("motherboard") or "")),
        ("Windows", str(device.get("os") or "")),
    ]
    drives: list[str] = []
    for run in reversed(summary["runs"]):
        disks = (
            run["disks_raw"].get("physical_disks") if isinstance(run["disks_raw"], dict) else None
        )
        if isinstance(disks, list) and disks:
            for disk in disks[:16]:
                if not isinstance(disk, dict):
                    continue
                size = _num(disk.get("size_bytes"))
                bits = [str(disk.get("name") or "Drive").strip()]
                if size:
                    bits.append(f"{size / 1e9:,.0f} GB")
                health = disk.get("health_status")
                if isinstance(health, str) and health:
                    bits.append(f"health: {health}")
                drives.append(", ".join(bits))
            break
    for index, text in enumerate(drives):
        pairs.append(("Drives" if index == 0 else "", text))
    body = "".join(f"<tr><th>{escape(k)}</th><td>{escape(v)}</td></tr>" for k, v in pairs if v)
    return f"<h2>Specs</h2><table>{body}</table>"


def _verdict_section(verdict: dict[str, Any]) -> str:
    parts = verdict.get("parts") or []
    problems = [p for p in parts if p.get("action") not in ("ok", "not_tested")]
    fine = [p for p in parts if p.get("action") == "ok"]
    untested = [p for p in parts if p.get("action") == "not_tested"]
    out = ["<h2>What to do</h2>"]
    if not problems:
        out.append("<p>Nothing needs replacing or fixing.</p>")
    for part in problems:
        steps = "".join(f"<li>{escape(str(s))}</li>" for s in part.get("steps") or [])
        out.append(
            f'<div class="part">{_tag(str(part.get("action")))} '
            f"<b>{escape(str(part.get('label') or ''))}</b> "
            f'<span class="muted small">({escape(str(part.get("confidence") or ""))}'
            " confidence)</span>"
            f"<div>{escape(str(part.get('why') or ''))}</div>"
            + (f"<ul>{steps}</ul>" if steps else "")
            + "</div>"
        )
    if fine:
        out.append(
            "<p>"
            + _tag("ok")
            + " "
            + escape(", ".join(str(p.get("label") or "") for p in fine))
            + "</p>"
        )
    if untested:
        out.append(
            "<p>"
            + _tag("not_tested")
            + " "
            + escape(", ".join(str(p.get("label") or "") for p in untested))
            + "</p>"
        )
    return "".join(out)


def _tests_section(summary: dict[str, Any]) -> str:
    rows: list[tuple[str, str]] = []
    for run in summary["runs"]:
        manifest = run["manifest"]
        disk = manifest.get("disk_test")
        if isinstance(disk, dict) and isinstance(disk.get("results"), dict):
            letter = disk.get("drive_letter") or ""
            for key, label, field, unit in DISK_TESTS:
                entry = disk["results"].get(key)
                if isinstance(entry, dict) and _num(entry.get(field)) is not None:
                    rows.append((f"Drive {letter}: {label}", f"{_fmt(entry[field])} {unit}"))
        memory = manifest.get("memory_test")
        if isinstance(memory, dict):
            tested = _num(memory.get("bytes_tested"))
            errors = _num(memory.get("errors_total"))
            rows.append(
                (
                    "Memory test",
                    f"{_fmt(errors)} errors, {_fmt((tested or 0) / GIB, 1)} GB tested, "
                    f"{_fmt(memory.get('passes_completed'))} passes",
                )
            )
        stress = manifest.get("stress_test")
        if isinstance(stress, dict):
            rows.append(
                (
                    "CPU stress test",
                    f"{_fmt(stress.get('errors'))} calculation errors in "
                    f"{_fmt(stress.get('seconds'))} s on {_fmt(stress.get('threads'))} threads, "
                    f"score {_fmt(stress.get('units_per_second'))}",
                )
            )
    if not rows:
        return ""
    return f"<h2>Test results</h2><table>{_rows(rows)}</table>"


def _sensors_section(summary: dict[str, Any]) -> str:
    # The run with the most sensor samples (the CPU stress test, when it ran).
    best: dict[str, Any] = {}
    for run in summary["runs"]:
        stats = run["result"].get("sensor_stats") or {}
        count = max(
            (s.get("samples") or 0 for s in stats.values() if isinstance(s, dict)), default=0
        )
        if count > max((s.get("samples") or 0 for s in best.values()), default=0):
            best = stats
    rows = []
    for key in SENSORS:
        stat = best.get(key)
        if not isinstance(stat, dict) or _num(stat.get("max")) is None:
            continue
        unit = str(stat.get("unit") or "")
        rows.append(
            f"<tr><th>{escape(str(stat.get('label') or key))}</th>"
            f"<td>{_fmt(stat.get('avg'))} {escape(unit)} average, "
            f"{_fmt(stat.get('max'))} {escape(unit)} highest</td></tr>"
        )
    if not rows:
        return (
            "<h2>Temperatures</h2><p class='muted'>No temperature readings: the CPU stress test "
            "did not run, or this PC does not report them.</p>"
        )
    return (
        "<h2>Temperatures and power (during the stress test)</h2><table>"
        + "".join(rows)
        + "</table>"
    )


def _findings_section(summary: dict[str, Any]) -> str:
    seen: set[str] = set()
    items: list[str] = []
    order = {"critical": 0, "warning": 1, "info": 2}
    findings = [f for run in summary["runs"] for f in run["result"].get("findings") or []]
    findings.sort(key=lambda f: order.get(str(f.get("severity")), 3))
    for finding in findings:
        title = str(finding.get("title") or "")
        if not title or title in seen:
            continue
        seen.add(title)
        severity = str(finding.get("severity") or "")
        colour = {"critical": "#b3261e", "warning": "#c25e00"}.get(severity, "#666666")
        items.append(
            f'<div class="part"><span class="tag" style="background:{colour}">'
            f"{escape(severity.capitalize() or 'Note')}</span> <b>{escape(title)}</b>"
            f"<div>{escape(str(finding.get('summary') or ''))}</div></div>"
        )
    if not items:
        return "<h2>Problems found</h2><p>No crashes, errors or warnings found.</p>"
    return "<h2>Problems found (crashes, errors, warnings)</h2>" + "".join(items)


def render_html(summary: dict[str, Any]) -> str:
    verdict = summary["verdict"]
    worst = str(verdict.get("worst_action") or "not_tested")
    ran = ", ".join(
        MODE_WORD.get(str(r["manifest"].get("mode") or ""), str(r["manifest"].get("mode") or ""))
        for r in summary["runs"]
    )
    errors = "".join(
        f"<p class='muted small'>Could not read {escape(e['folder'])}: {escape(e['error'])}</p>"
        for e in summary["errors"]
    )
    return (
        '<!DOCTYPE html><html><head><meta charset="utf-8">'
        '<meta http-equiv="X-UA-Compatible" content="IE=edge">'
        f"<title>PC Doctor report</title><style>{CSS}</style></head><body>"
        f'<div class="head" style="border-left-color:{ACTION_COLOUR.get(worst, "#666")}">'
        f"<h1>{escape(str(verdict.get('headline') or 'PC Doctor report'))}</h1>"
        f"<div>{escape(str(verdict.get('summary') or ''))}</div>"
        f"<div class='muted small'>Tests run: {escape(ran or 'none')}</div></div>"
        + errors
        + _verdict_section(verdict)
        + _specs_section(summary)
        + _sensors_section(summary)
        + _tests_section(summary)
        + _findings_section(summary)
        + "</body></html>"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m pcdoctor_analysis.report")
    parser.add_argument("session", type=Path, help="folder holding one diagnosis's run folders")
    parser.add_argument("--html", type=Path, required=True, help="where to write the report")
    parser.add_argument("--json", type=Path, help="also write the summary as JSON")
    args = parser.parse_args(argv)
    if not args.session.is_dir():
        print(f"Not a folder: {args.session}", file=sys.stderr)
        return 2
    summary = summarise(load_session(args.session))
    args.html.write_text(render_html(summary), encoding="utf-8")
    if args.json:
        slim = {"verdict": summary["verdict"], "device": summary["device"]}
        args.json.write_text(json.dumps(slim, indent=2, default=str), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
