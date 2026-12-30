"""The app's results page (pcdoctor_analysis.report) on synthetic runs."""

from __future__ import annotations

from pathlib import Path

from pcdoctor_analysis import report, synth


def _session(tmp_path: Path, *names: str) -> Path:
    for name in names:
        synth.build(name).write(tmp_path / name)
    return tmp_path


def test_report_names_the_failing_drive_and_the_crashes(tmp_path: Path) -> None:
    session = _session(tmp_path / "s", "failing_disk", "whea_bluescreens")
    out = tmp_path / "report.html"
    assert report.main([str(session), "--html", str(out), "--json", str(tmp_path / "s.json")]) == 0
    html = out.read_text(encoding="utf-8")
    assert "Replace" in html and "ST2000DM008" in html
    assert "blue screen" in html.lower()
    assert "Specs" in html and "<script" not in html.lower()


def test_report_escapes_text_and_skips_unreadable_runs(tmp_path: Path) -> None:
    session = _session(tmp_path / "s", "healthy")
    bad = session / "broken"
    bad.mkdir()
    (bad / "manifest.json").write_text("{not json", encoding="utf-8")
    summary = report.summarise(report.load_session(session))
    html = report.render_html(summary)
    assert "<h1>" in html
    summary["verdict"]["headline"] = "<script>x</script>"
    assert "<script>x" not in report.render_html(summary)


def test_report_refuses_a_missing_folder(tmp_path: Path) -> None:
    assert report.main([str(tmp_path / "nope"), "--html", str(tmp_path / "r.html")]) == 2
