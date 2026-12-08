"""Where the hitches came from: the game's CPU work, the graphics card, or neither."""

from __future__ import annotations

from pcdoctor_analysis.model import Thresholds
from pcdoctor_analysis.presentmon import compute_frame_stats, hitch_sides, parse_presentmon_csv
from pcdoctor_analysis.rules import performance

from .conftest import make_frames, make_run

T = Thresholds()
BLOCK = 150  # smooth frames between two hitches


def _frames(hitch_cpu: float, hitch_gpu: float, *, hitches: int = 20, busy: bool = True):
    """A 10 ms game with a 200 ms hitch after every BLOCK frames, like the
    owner's GTA V capture. ``hitch_cpu`` / ``hitch_gpu`` are the busy shares of
    the hitch frames; the smooth frames are GPU-bound."""
    ft, cpu, gpu = [], [], []
    for _ in range(hitches):
        ft += [10.0] * BLOCK + [200.0]
        cpu += [4.0] * BLOCK + [200.0 * hitch_cpu]
        gpu += [9.5] * BLOCK + [200.0 * hitch_gpu]
    if not busy:
        return make_frames(ft)
    return make_frames(ft, cpu_busy_ms=cpu, gpu_busy_ms=gpu)


def _stutter(frames):
    findings = performance.stutter(make_run(frames=frames), T)
    assert findings is not None and len(findings) == 1, findings
    return findings[0]


def test_cpu_side_hitches_point_at_shaders_and_background_work():
    finding = _stutter(_frames(1.0, 0.025))
    ev = finding.evidence
    assert ev["hitch_count"] == 20
    assert (ev["hitches_cpu_side"], ev["hitches_gpu_side"], ev["hitches_other"]) == (20, 0, 0)
    assert "In 20 of the 20 hitches the game's own CPU work stalled" in finding.summary
    assert "most likely shader compilation" in finding.summary
    assert finding.next_checks[0].startswith("Play the same stretch of the game twice")
    assert finding.next_checks[1].startswith("Cap the frame rate in the graphics driver")
    assert "RAM was in use" in finding.next_checks[2]
    assert finding.next_checks[3].startswith("Check the drive the game is on")
    # The general checks they stand in for are not repeated.
    assert not any(c.startswith("Close background apps") for c in finding.next_checks)
    assert not any("one game only" in c for c in finding.next_checks)
    assert any(c.startswith("Also look at the other findings") for c in finding.next_checks)
    assert "—" not in finding.summary + " ".join(finding.next_checks)


def test_gpu_side_hitches_point_at_the_graphics_card():
    finding = _stutter(_frames(0.3, 0.97))
    ev = finding.evidence
    assert (ev["hitches_cpu_side"], ev["hitches_gpu_side"], ev["hitches_other"]) == (0, 20, 0)
    assert "graphics card itself was busy for most of the frame" in finding.summary
    assert "most likely took that long" in finding.summary
    assert "CPU work stalled" not in finding.summary
    assert "graphics card first" in finding.next_checks[0]


def test_waiting_hitches_are_counted_but_add_no_text():
    finding = _stutter(_frames(0.1, 0.05))
    ev = finding.evidence
    assert (ev["hitches_cpu_side"], ev["hitches_gpu_side"], ev["hitches_other"]) == (0, 0, 20)
    plain = _stutter(_frames(0.1, 0.05, busy=False))
    assert finding.summary == plain.summary
    assert finding.next_checks == plain.next_checks


def test_no_majority_means_no_extra_text():
    frames = _frames(1.0, 0.02, hitches=10)
    more = _frames(0.1, 0.05, hitches=10)
    frames = make_frames(
        frames.frame_times_ms + more.frame_times_ms,
        cpu_busy_ms=frames.cpu_busy_ms + more.cpu_busy_ms,
        gpu_busy_ms=frames.gpu_busy_ms + more.gpu_busy_ms,
    )
    finding = _stutter(frames)
    assert finding.evidence["hitches_cpu_side"] == 10
    assert finding.evidence["hitches_other"] == 10
    assert "CPU work stalled" not in finding.summary
    assert finding.next_checks[0].startswith("Look at the other findings first")


def test_without_busy_columns_nothing_new_is_said():
    finding = _stutter(_frames(1.0, 0.02, busy=False))
    assert finding.evidence["hitch_count"] == 20
    assert not any(key.startswith("hitches_") for key in finding.evidence)
    assert "CPU work stalled" not in finding.summary
    assert "graphics card itself" not in finding.summary
    assert finding.next_checks[0].startswith("Look at the other findings first")
    stats = compute_frame_stats(_frames(1.0, 0.02, busy=False), T)
    assert stats.hitches_cpu_side is None and stats.hitches_other is None


def test_one_busy_column_alone_is_not_enough():
    assert hitch_sides([200.0], [0], [200.0], None) is None
    assert hitch_sides([200.0], [0], None, [200.0]) is None
    assert hitch_sides([200.0], [0], [200.0], [5.0]) == (1, 0, 0)
    assert hitch_sides([200.0], [0], [150.0], [10.0]) == (0, 0, 1)  # 75%: under the line


def test_long_gaps_are_not_counted_as_hitches():
    frames = _frames(1.0, 0.02)
    frames = make_frames(
        frames.frame_times_ms + [2000.0] * 3,
        cpu_busy_ms=frames.cpu_busy_ms + [5.0] * 3,
        gpu_busy_ms=frames.gpu_busy_ms + [2000.0] * 3,
    )
    finding = _stutter(frames)
    assert finding.evidence["long_gap_count"] == 3
    assert finding.evidence["hitches_cpu_side"] == 20
    assert finding.evidence["hitches_gpu_side"] == 0


def _csv(tmp_path, header, rows):
    path = tmp_path / "presentmon.csv"
    lines = [",".join(header)] + [",".join(str(v) for v in row) for row in rows]
    path.write_text("\n".join(lines) + "\n")
    return path


def test_sides_from_a_presentmon_file_with_and_without_busy_columns(tmp_path):
    rows = []
    for _ in range(20):
        rows += [("game.exe", 10.0, 4.0, 9.5)] * BLOCK + [("game.exe", 200.0, 199.0, 5.0)]
    path = _csv(tmp_path, ["Application", "MsBetweenPresents", "MsCPUBusy", "MsGPUBusy"], rows)
    stats = compute_frame_stats(parse_presentmon_csv(path), T)
    assert (stats.hitches_cpu_side, stats.hitches_gpu_side, stats.hitches_other) == (20, 0, 0)

    old = _csv(tmp_path, ["Application", "MsBetweenPresents"], [r[:2] for r in rows])
    stats = compute_frame_stats(parse_presentmon_csv(old), T)
    assert stats.hitch_count == 20
    assert stats.hitches_cpu_side is None
