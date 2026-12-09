"""Edge cases of the stutter rules (rules 2026.12.4): where the burst and
"hitches apart" limits sit exactly, bursts at the very start and end of a
run, long gaps next to hitches, and the capture clock when the frames start
after the capture did.

Frame times are chosen so every sum is exact in binary floating point (a
smooth frame of 7.8125 ms is 2**-7 s, a hitch of 125 ms is 2**-3 s), so a
span of "exactly 60 s" really is 60.0 and the limits can be tested on the
line rather than near it.
"""

from __future__ import annotations

from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.presentmon import compute_frame_stats
from pcdoctor_analysis.rules import performance

from .conftest import make_frames, make_run

T = Thresholds()
S = 7.8125  # a smooth frame: 2**-7 s, 128 FPS
H = 125.0  # a hitch: 2**-3 s
GAP = 2000.0  # a long gap (alt-tab): over long_gap_ms, left out of the play clock
PER_S = 128  # smooth frames a second


def smooth(frames: int) -> list[float]:
    return [S] * frames


def burst(hitches: int = 10) -> list[float]:
    """Hitches half a second apart: 64 smooth frames then a hitch, repeated."""
    out: list[float] = []
    for _ in range(hitches):
        out += smooth(64) + [H]
    return out


# Smooth frames after a burst's last hitch: the first 256 (2 s, burst_pad_s)
# are left out, the rest are the play judged after it.
AFTER_EXACTLY_120 = 256 + 120 * PER_S
# Smooth frames between two hitches for exactly 60 s of play between them:
# the frames between plus the second hitch, 7664 * 2**-7 + 2**-3 = 60.0.
APART_EXACTLY_60 = 7664


def _burst_run(after: int, *, gap_after: bool = False, **frame_kwargs):
    """Two seconds of play, a burst of 10 hitches, then ``after`` smooth
    frames (optionally behind one long gap). By the whole-run numbers it is
    stutter: 10 spikes in a bit over two minutes."""
    frames = smooth(2 * PER_S) + burst() + ([GAP] if gap_after else []) + smooth(after)
    return make_run(frames=make_frames(frames, **frame_kwargs))


def _apart_run(between: int, *, gap_between: bool = False, **frame_kwargs):
    """10 s of play, a hitch, ``between`` smooth frames (optionally with one
    long gap among them), a second hitch, then 125 s of play."""
    middle = smooth(between)
    if gap_between:
        middle = middle[: between // 2] + [GAP] + middle[between // 2 :]
    frames = smooth(10 * PER_S) + [H] + middle + [H] + smooth(125 * PER_S)
    return make_run(frames=make_frames(frames, **frame_kwargs))


def _only(findings):
    assert findings is not None and len(findings) == 1, findings
    return findings[0]


# ------------------------------------------------------------ the play clock


def test_play_clock_starts_at_zero_and_skips_the_first_frame_time():
    # The first frame's time is the wait before it, which is not in the capture.
    assert performance._play_clock([500.0, 250.0, 125.0]) == [0.0, 0.25, 0.375]
    assert performance._play_clock([]) == []


def test_hitch_times_leave_out_long_gaps_but_keep_a_frame_of_exactly_1000_ms():
    frames = smooth(400) + [1000.0] + smooth(200) + [1000.5] + smooth(200)
    found = performance._hitch_times(make_run(frames=make_frames(frames)), T)
    assert found is not None
    kept, hitches = found
    assert len(kept.frame_times_ms) == 801  # only the 1000.5 ms frame is a long gap
    assert hitches == [400]  # 1000 ms is not a long gap ("more than 1 s"), so it is a hitch
    stats = compute_frame_stats(make_run(frames=make_frames(frames)).frames, T)
    assert stats.long_gap_count == 1 and stats.hitch_count == 1  # the same split


# --------------------------------------------------------- hitch thresholds


def test_a_frame_of_exactly_hitch_ms_is_a_hitch_and_just_under_is_not():
    exactly = compute_frame_stats(make_frames(smooth(200) + [100.0] + smooth(200)), T)
    assert exactly.spike_count == 1 and exactly.hitch_count == 1
    under = compute_frame_stats(make_frames(smooth(200) + [99.9] + smooth(200)), T)
    assert under.spike_count == 1 and under.hitch_count == 0


def test_a_100_ms_frame_that_is_not_a_spike_is_not_a_hitch():
    # In a slow scene (60 ms frames) 100 ms is under twice the recent median.
    stats = compute_frame_stats(make_frames([60.0] * 200 + [100.0] + [60.0] * 200), T)
    assert stats.spike_count == 0 and stats.hitch_count == 0


def test_two_hitches_of_exactly_100_ms_over_a_minute_apart_are_stutter():
    frames = smooth(10 * PER_S) + [100.0] + smooth(70 * PER_S) + [100.0] + smooth(125 * PER_S)
    run = make_run(frames=make_frames(frames))
    assert performance.hitches_apart(run, T) is not None
    assert _only(performance.stutter(run, T)).evidence["hitch_count"] == 2


def test_a_hitch_in_the_first_ten_frames_is_not_seen():
    # find_spikes needs ten frames before it can judge one (its warm-up).
    assert compute_frame_stats(make_frames(smooth(9) + [H] + smooth(400)), T).hitch_count == 0
    assert compute_frame_stats(make_frames(smooth(10) + [H] + smooth(400)), T).hitch_count == 1


# ----------------------------------------------------- hitches apart: 60 s


def test_hitches_exactly_60_s_apart_in_play_are_one_burst():
    run = _apart_run(APART_EXACTLY_60)
    assert performance.hitches_apart(run, T) is None  # "within 60 s" includes 60
    burst_found = performance.one_burst(run, T)
    assert burst_found is not None and burst_found.hitches == 2
    assert performance.stutter(run, T) == []


def test_hitches_just_over_60_s_apart_are_stutter():
    run = _apart_run(APART_EXACTLY_60 + 1)  # 60.0078125 s
    apart = performance.hitches_apart(run, T)
    assert apart is not None and len(apart) == 2
    assert performance.one_burst(run, T) is None
    finding = _only(performance.stutter(run, T))
    assert "came at separate times (0:10 and 1:10)" in finding.summary
    assert finding.evidence["hitches_apart_at_s"] == [round(s, 1) for s in apart]
    assert performance.burst_note(run, T) is None


def test_a_long_gap_between_hitches_does_not_count_as_time_apart_at_the_line():
    # Exactly 60 s of play plus a 2 s alt-tab: 62 s on the capture clock, 60 in play.
    run = _apart_run(APART_EXACTLY_60, gap_between=True)
    assert performance.hitches_apart(run, T) is None
    assert performance.stutter(run, T) == []


def test_hitches_apart_across_a_long_gap_are_reported_on_the_capture_clock():
    run = _apart_run(APART_EXACTLY_60 + 1, gap_between=True)
    apart = performance.hitches_apart(run, T)
    assert apart is not None
    # 60.0078125 s of play between them, plus the 2 s gap on the capture clock.
    assert apart[1] - apart[0] == 62.0078125
    finding = _only(performance.stutter(run, T))
    assert finding.evidence["hitches_apart_at_s"] == [round(s, 1) for s in apart]
    assert finding.evidence["long_gap_count"] == 1


# ------------------------------------------- smooth play after a burst: 120 s


def test_exactly_120_s_of_smooth_play_after_a_burst_is_enough():
    run = _burst_run(AFTER_EXACTLY_120)
    assert performance._stutters(compute_frame_stats(run.frames, T), T)
    found = performance.one_burst(run, T)
    assert found is not None
    assert found.hitches == 10 and found.worst_ms == H and found.after_s == 120.0
    assert performance.stutter(run, T) == []
    note = performance.burst_note(run, T)
    assert note is not None
    assert note.startswith("One burst of 10 hitches of 100 ms or more between 0:03 and 0:08")
    assert "2.0 minutes with none" in note


def test_just_under_120_s_of_smooth_play_after_a_burst_is_stutter():
    run = _burst_run(AFTER_EXACTLY_120 - 1)  # 119.99 s
    assert performance.one_burst(run, T) is None
    finding = _only(performance.stutter(run, T))
    assert finding.evidence["hitch_count"] == 10
    assert "hitches_apart_at_s" not in finding.evidence  # one burst, not apart
    assert performance.burst_note(run, T) is None


def test_a_long_gap_right_after_a_burst_does_not_count_as_smooth_play():
    short = _burst_run(AFTER_EXACTLY_120 - 1, gap_after=True)
    assert performance.one_burst(short, T) is None
    assert _only(performance.stutter(short, T)).evidence["long_gap_count"] == 1

    enough = _burst_run(AFTER_EXACTLY_120, gap_after=True)
    found = performance.one_burst(enough, T)
    assert found is not None and found.after_s == 120.0
    assert performance.stutter(enough, T) == []
    note = performance.burst_note(enough, T)
    assert note is not None and "between 0:03 and 0:08" in note  # the gap comes after
    # Not stutter, so the gap (no foreground record) is long_freezes' to report.
    gap = _only(performance.long_freezes(enough, T))
    assert gap.severity is Severity.INFO
    assert gap.evidence["long_gap_count"] == 1
    assert performance.long_gap_note(enough, T) is None  # not an alt-tab on record


# ------------------------------------------------ bursts at the start and end


def test_a_burst_in_the_first_frames_then_smooth_play_is_a_note():
    # The first hitch is the 11th frame, the first one find_spikes can judge.
    run = make_run(frames=make_frames(smooth(10) + [H] + burst(9) + smooth(122 * PER_S)))
    found = performance.one_burst(run, T)
    assert found is not None and found.hitches == 10
    assert found.start_s == 9 * S / 1000 + H / 1000
    assert performance.stutter(run, T) == []
    note = performance.burst_note(run, T)
    assert note is not None and note.startswith(
        "One burst of 10 hitches of 100 ms or more between 0:00 and 0:06"
    )


def test_a_burst_at_the_very_end_is_stutter_with_no_note():
    # Nothing after the last hitch (the last frame is one): not one burst.
    frames = smooth(60 * PER_S) + burst()
    run = make_run(frames=make_frames(frames))
    assert run.frames.frame_times_ms[-1] == H
    assert performance.hitches_apart(run, T) is None
    assert performance.one_burst(run, T) is None
    finding = _only(performance.stutter(run, T))
    assert finding.evidence["hitch_count"] == 10
    assert "hitches_apart_at_s" not in finding.evidence
    assert "separate times" not in finding.summary
    assert performance.burst_note(run, T) is None


# ----------------------------------------------------- min_frames_for_stats


def _few_frames(count: int, extra_gap: bool = False):
    # 4 FPS (250 ms frames) so 300 frames span 75 s; hitches of 1 s at
    # frames 20 and 280, 65.75 s apart in play.
    frames = [250.0] * count
    frames[20] = frames[280] = 1000.0
    if extra_gap:
        frames.insert(150, GAP)
    return make_run(frames=make_frames(frames))


def test_exactly_min_frames_for_stats_is_enough():
    run = _few_frames(T.min_frames_for_stats)
    assert compute_frame_stats(run.frames, T).enough_frames
    assert performance._hitch_times(run, T) is not None
    assert performance.hitches_apart(run, T) is not None
    assert _only(performance.stutter(run, T)).evidence["hitch_count"] == 2


def test_one_frame_under_min_frames_for_stats_is_no_data():
    run = _few_frames(T.min_frames_for_stats - 1)
    assert performance._hitch_times(run, T) is None
    assert performance.hitches_apart(run, T) is None
    assert performance.stutter(run, T) is None


def test_a_long_gap_does_not_count_towards_min_frames_for_stats():
    # 300 frames on file, one a long gap: 299 left to judge.
    short = _few_frames(T.min_frames_for_stats - 1, extra_gap=True)
    assert len(short.frames.frame_times_ms) == T.min_frames_for_stats
    assert performance.stutter(short, T) is None
    assert performance.hitches_apart(short, T) is None
    # 301 on file, 300 left: enough, in both the statistics and the hitch times.
    enough = _few_frames(T.min_frames_for_stats, extra_gap=True)
    assert performance.hitches_apart(enough, T) is not None
    assert _only(performance.stutter(enough, T)).evidence["long_gap_count"] == 1


# ------------------------------------------------------- the capture clock


def test_burst_note_times_are_on_the_capture_clock():
    # The frames start 30 s into the capture (FrameData.start_s).
    run = _burst_run(AFTER_EXACTLY_120, start_s=30.0)
    assert performance.frames_offset_s(run) == 30.0
    found = performance.one_burst(run, T)
    assert found is not None
    assert found.start_s == 30.0 + 2.6171875
    note = performance.burst_note(run, T)
    assert note is not None and "between 0:33 and 0:38" in note


def test_hitches_apart_at_s_is_on_the_capture_clock():
    run = _apart_run(APART_EXACTLY_60 + 1, start_s=30.0)
    unshifted = performance.hitches_apart(_apart_run(APART_EXACTLY_60 + 1), T)
    apart = performance.hitches_apart(run, T)
    assert apart == [30.0 + s for s in unshifted]
    finding = _only(performance.stutter(run, T))
    assert finding.evidence["hitches_apart_at_s"] == [round(s, 1) for s in apart]
    assert finding.evidence["hitches_apart_at_s"][0] == 40.1
    assert "came at separate times (0:40 and 1:40)" in finding.summary


# ------------------------------------------- evidence: hitches_apart_at_s


def test_hitches_apart_at_s_only_when_hitches_are_apart():
    # Stutter by the numbers (spikes under 100 ms all through): no hitches at all.
    spiky = make_run(frames=make_frames((smooth(150) + [40.0]) * 300))
    finding = _only(performance.stutter(spiky, T))
    assert finding.evidence["hitch_count"] == 0
    assert "hitches_apart_at_s" not in finding.evidence


def test_hitches_apart_and_stutter_by_the_numbers_keeps_the_evidence_not_the_sentence():
    # Many hitches spread over more than a minute: stutter both ways.
    frames = smooth(2 * PER_S) + (smooth(5 * PER_S) + [H]) * 20 + smooth(10 * PER_S)
    run = make_run(frames=make_frames(frames))
    assert performance._stutters(compute_frame_stats(run.frames, T), T)
    apart = performance.hitches_apart(run, T)
    assert apart is not None and len(apart) == 20
    finding = _only(performance.stutter(run, T))
    assert len(finding.evidence["hitches_apart_at_s"]) == 20
    assert "Few for the length of the run" not in finding.summary
