"""Fuzz the stutter rules on realistic frame sequences (rules 2026.12.4).

The file fuzz tests rarely reach the one-burst and separate-hitches paths:
those need hundreds of frames with hitches in particular places. Here the
frames are built from pieces a real capture has (steady play at some frame
rate, a slower menu, single hitches, a burst of hitches, alt-tab gaps over
1 s, the odd small spike), and the rules must:

* never raise;
* agree with each other: the stutter finding and the burst note never both
  appear; hitches at separate times always give the finding; one burst and
  hitches at separate times are never both true;
* keep the burst within its limits when they find one.
"""

from __future__ import annotations

import math

from hypothesis import event, given
from hypothesis import strategies as st
from pcdoctor_analysis.loader import RunData
from pcdoctor_analysis.model import Thresholds
from pcdoctor_analysis.presentmon import FrameData
from pcdoctor_analysis.rules import performance

T = Thresholds()


def _steady(fps: float, seconds: float) -> list[float]:
    ms = 1000.0 / fps
    return [ms] * max(1, int(seconds * fps))


piece = st.one_of(
    st.tuples(
        st.just("play"), st.sampled_from([60.0, 144.0, 165.0, 180.0]), st.floats(1, 150)
    ),
    st.tuples(st.just("menu"), st.sampled_from([30.0, 60.0]), st.floats(1, 30)),
    st.tuples(st.just("hitch"), st.floats(100, 900), st.just(0.0)),
    st.tuples(st.just("burst"), st.integers(2, 10), st.floats(0.1, 8)),
    st.tuples(st.just("gap"), st.floats(1001, 5000), st.just(0.0)),
    st.tuples(st.just("spike"), st.floats(20, 99), st.just(0.0)),
)


def build(pieces: list[tuple]) -> list[float]:
    frames: list[float] = []
    for kind, a, b in pieces:
        if kind in ("play", "menu"):
            frames += _steady(a, b)
        elif kind == "burst":
            for _ in range(int(a)):
                frames += _steady(165.0, b) + [250.0]
        else:  # hitch, gap, spike: one long frame
            frames.append(a)
    return frames


def run_of(frames: list[float]) -> RunData:
    elapsed, running = [], 0.0
    for i, ft in enumerate(frames):
        if i:
            running += ft / 1000.0
        elapsed.append(running)
    return RunData(
        frames=FrameData(
            application="game.exe", frame_times_ms=frames, elapsed_s=elapsed
        )
    )


@given(st.lists(piece, min_size=1, max_size=12))
def test_stutter_rules_agree(pieces: list[tuple]) -> None:
    run = run_of(build(pieces))
    findings = performance.stutter(run, T)
    note = performance.burst_note(run, T)
    burst = performance.one_burst(run, T)
    apart = performance.hitches_apart(run, T)
    performance.long_freezes(run, T)
    performance.long_gap_note(run, T)

    fired = bool(findings)
    event(
        "one burst (note)"
        if burst is not None
        else "hitches apart (stutter)"
        if apart is not None
        else "stutter by rate or lows"
        if fired
        else "not judged"
        if findings is None
        else "smooth"
    )
    assert not (fired and note), "a stutter finding and a burst note at once"
    assert not (burst is not None and apart is not None)
    if apart is not None:
        assert fired, "hitches at separate times without a stutter finding"
        assert len(apart) >= 2 and apart == sorted(apart)
        assert apart[-1] - apart[0] > T.burst_max_span_s
    if burst is not None:
        assert not fired
        assert burst.hitches >= 1
        # Capture-clock times: gaps between the hitches can make the span
        # longer than the limit, which is measured in play time.
        assert burst.start_s <= burst.end_s
        assert burst.after_s >= T.burst_min_after_s
        assert burst.worst_ms >= T.hitch_ms
        assert all(
            math.isfinite(x) for x in (burst.start_s, burst.end_s, burst.after_s)
        )
    if note is not None:
        assert burst is not None
