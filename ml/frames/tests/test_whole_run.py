"""The model's call for a whole capture from its windows (evaluate.whole_run_stutter)."""

from __future__ import annotations

import numpy as np
import pytest

from evaluate import whole_run_stutter

W = 3.0  # seconds per window, about 512 frames at 170 FPS


def calls(flagged: list[int], windows: int = 100) -> tuple[np.ndarray, np.ndarray]:
    flags = np.zeros(windows, dtype=bool)
    flags[flagged] = True
    return flags, np.full(windows, W)


def test_no_flagged_window_is_smooth():
    assert whole_run_stutter(*calls([])) is False


@pytest.mark.parametrize(
    "flagged",
    [
        [54],  # the capped mission run: one window, the mission-start burst
        [5, 9, 15, 17],  # the 180 FPS golf run: 4 windows in the first minute
    ],
)
def test_one_burst_then_two_smooth_minutes_is_smooth(flagged):
    assert whole_run_stutter(*calls(flagged)) is False


@pytest.mark.parametrize(
    "flagged",
    [
        [5, 40],  # two bursts far apart
        [5, 6, 7, 30],  # spread over more than a minute (26 windows x 3 s)
        [70],  # one burst, but under two minutes after it (29 windows x 3 s)
        list(range(0, 100, 5)),  # flagged all through
    ],
)
def test_otherwise_any_flagged_window_is_stutter(flagged):
    assert whole_run_stutter(*calls(flagged)) is True


def test_the_limits_are_inclusive():
    # 20 windows of 3 s = exactly 60 s from the first's start to the last's end,
    # and 40 windows = exactly 120 s after it.
    flags, seconds = calls([0, 19], windows=60)
    assert whole_run_stutter(flags, seconds) is False
    flags, seconds = calls([0, 20], windows=61)
    assert whole_run_stutter(flags, seconds) is True
    flags, seconds = calls([0], windows=40)
    assert whole_run_stutter(flags, seconds) is True


def test_frames_after_the_last_window_count_as_time_after_the_burst():
    # 39 windows of 3 s after the burst = 117 s; the 3 s of frames that did not
    # fill a window bring it to 120 s, as the analyzer counts them.
    flags, seconds = calls([0], windows=40)
    assert whole_run_stutter(flags, seconds, tail_s=3.0) is False
    assert whole_run_stutter(flags, seconds, tail_s=2.9) is True
