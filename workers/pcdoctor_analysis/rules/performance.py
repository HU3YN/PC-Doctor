"""Frame-time and bottleneck rules."""

from __future__ import annotations

from dataclasses import dataclass, replace
from statistics import median
from typing import Any

from ..loader import RunData
from ..model import Finding, Severity, Thresholds
from ..presentmon import FrameData, FrameStats, compute_frame_stats, find_spikes
from . import rule


def _clock(seconds: float) -> str:
    """Seconds into the capture as m:ss (107 -> 1:47)."""
    whole = int(round(seconds))
    return f"{whole // 60}:{whole % 60:02d}"


def _join(items: list[str]) -> str:
    if len(items) <= 1:
        return "".join(items)
    return ", ".join(items[:-1]) + " and " + items[-1]


def _capture_seconds(run: RunData) -> float | None:
    """How long the capture ran: the manifest's figure, else the sensor log's."""
    capture = run.manifest.get("capture")
    actual = capture.get("actual_seconds") if isinstance(capture, dict) else None
    if isinstance(actual, (int, float)) and not isinstance(actual, bool) and actual > 0:
        return float(actual)
    if run.sensors is not None and run.sensors.elapsed_s:
        return max(run.sensors.elapsed_s) or None
    return None


# How far either side of a gap to look at the foreground flag, in seconds.
# The frame and sensor clocks both start at the capture start (see
# frames_offset_s), but not to the millisecond; this absorbs an offset of a
# couple of seconds and the 1-second sampling.
_FOREGROUND_SLACK_S = 2.0


def frames_offset_s(run: RunData) -> float:
    """Seconds from the capture start to the first analysed frame.

    There is no shared clock between PresentMon and the sensor log. Both are
    started together by the collector, and PresentMon's timestamp column
    (TimeInSeconds / TimeInMs) counts from when it started recording, so the
    first frame's timestamp is taken as its time into the capture, the same
    clock as sensors.csv's elapsed_s. On the owner's GTA V capture this lines
    up: each of the four long gaps sits on 1-2 sensor samples where the GPU
    load drops to 0-2%. Without a timestamp, or when the number does not fit
    in the capture, the frames are assumed to start with the capture (0).
    """
    frames = run.frames
    if frames is None or frames.start_s is None or frames.start_s < 0:
        return 0.0
    total = _capture_seconds(run)
    span = frames.elapsed_s[-1] if frames.elapsed_s else 0.0
    if total is not None and frames.start_s + span > total + 2 * _FOREGROUND_SLACK_S:
        return 0.0
    return frames.start_s


def _foreground_in(run: RunData, low: float, high: float) -> str:
    """Whether the game had the foreground window between two capture times.

    "away" when any sample says another window had it, "on_screen" when every
    sample in the window says the game had it, "unknown" otherwise (an older
    collector without the column, or no samples there).
    """
    sensors = run.sensors
    flags = sensors.foreground if sensors is not None else None
    if not flags:
        return "unknown"
    seen = [f for t, f in zip(sensors.elapsed_s, flags, strict=False) if low <= t <= high]
    if any(f is False for f in seen):
        return "away"
    if seen and all(f is True for f in seen):
        return "on_screen"
    return "unknown"


def _has_foreground(run: RunData) -> bool:
    return run.sensors is not None and bool(run.sensors.foreground)


@dataclass
class _Gap:
    start_s: float  # time into the capture
    length_s: float
    where: str  # "on_screen" | "away" | "unknown", see _foreground_in


def _gaps(run: RunData, stats: FrameStats) -> list[_Gap]:
    offset = frames_offset_s(run)
    out = []
    for ended, ms in zip(stats.long_gap_at_s, stats.long_gap_ms_list, strict=False):
        end = offset + ended
        start = end - ms / 1000.0
        where = _foreground_in(run, start - _FOREGROUND_SLACK_S, end + _FOREGROUND_SLACK_S)
        out.append(_Gap(start, ms / 1000.0, where))
    return out


def _describe(gaps: list[_Gap]) -> str:
    """ "4 gaps of 1.9 to 2.6 s, at 2:30, 4:20, 4:35 and 4:44" """
    lengths = [g.length_s for g in gaps]
    low, high = min(lengths), max(lengths)
    if len(gaps) == 1:
        size = f"one gap of {high:.1f} s"
    elif round(low) == round(high):
        size = f"{len(gaps)} gaps of about {round(high):.0f} s"
    else:
        size = f"{len(gaps)} gaps of {low:.1f} to {high:.1f} s"
    shown = [_clock(g.start_s) for g in gaps[:8]]
    if len(gaps) > 8:
        shown.append(f"{len(gaps) - 8} more")
    return f"{size}, at {_join(shown)}"


def _gap_sentences(gaps: list[_Gap]) -> list[str]:
    """One sentence per kind of gap, likely freezes first. Empty if none."""
    on = [g for g in gaps if g.where == "on_screen"]
    unknown = [g for g in gaps if g.where == "unknown"]
    away = [g for g in gaps if g.where == "away"]
    out = []
    if on:
        out.append(
            f"{_describe(on)}, while the game was on screen (it had the foreground window), "
            "so this was likely a real freeze rather than an alt-tab - though a loading screen "
            "can look the same."
        )
    if unknown:
        out.append(
            f"{_describe(unknown)} - an alt-tab, a loading screen or a pause menu looks like "
            "this, and so does a real freeze; if the game froze then, that is the bigger problem."
        )
    if away:
        out.append(
            f"{_describe(away)}, while another window had the foreground (an alt-tab), so "
            f"{'it is' if len(away) == 1 else 'they are'} not counted as a freeze."
        )
    return [x[0].upper() + x[1:] for x in out]


def _edge_text(run: RunData, stats: FrameStats, t: Thresholds) -> list[str]:
    """Says when frames start well after the capture began, or stop well before
    it ended, and - when the collector recorded it - whether another window
    had the foreground then."""
    out: list[str] = []
    offset = frames_offset_s(run)
    if offset >= t.frames_stop_early_s:
        if _foreground_in(run, 0.0, offset) == "away":
            why = "another window had the foreground before that"
        else:
            why = (
                f"for the first {offset:.0f} s the game was not drawing (not started yet, "
                "loading, or in the background)"
            )
        out.append(f"Frames start only at {_clock(offset)} - {why}.")
    total = _capture_seconds(run)
    if total is None or stats.frames_end_s <= 0:
        return out
    end = offset + stats.frames_end_s
    left = total - end
    if left < t.frames_stop_early_s:
        return out
    after = _foreground_in(run, end, total)
    if after == "away":
        why = f"you switched away from the game for the last {left:.0f} s"
    elif after == "on_screen" and _foreground_in(run, end + _FOREGROUND_SLACK_S, total) == (
        "on_screen"
    ):
        why = (
            f"the game still had the foreground for the last {left:.0f} s but drew no new "
            "frames, so it may have hung (or showed a still screen)"
        )
    else:
        why = f"the game was closed or in the background for the last {left:.0f} s"
    out.append(f"Frames stop at {_clock(end)} - {why}.")
    return out


def _gap_evidence(run: RunData, stats: FrameStats, t: Thresholds) -> dict[str, Any]:
    out: dict[str, Any] = {}
    if stats.long_gap_count:
        gaps = _gaps(run, stats)
        out["long_gap_count"] = stats.long_gap_count
        out["long_gap_total_s"] = round(stats.long_gap_total_s, 1)
        out["long_gap_longest_s"] = round(stats.long_gap_longest_ms / 1000.0, 1)
        out["long_gap_at_s"] = [round(g.start_s, 1) for g in gaps]
        if _has_foreground(run):
            out["long_gap_on_screen_count"] = sum(g.where == "on_screen" for g in gaps)
            out["long_gap_alt_tab_count"] = sum(g.where == "away" for g in gaps)
    offset = frames_offset_s(run)
    if offset >= t.frames_stop_early_s:
        out["frames_start_s"] = round(offset, 1)
    total = _capture_seconds(run)
    end = offset + stats.frames_end_s
    if total is not None and total - end >= t.frames_stop_early_s:
        out["frames_end_s"] = round(end, 1)
        out["capture_s"] = round(total, 1)
    return out


def _stutters(stats: FrameStats, t: Thresholds) -> bool:
    many_spikes = stats.spikes_per_min >= t.stutter_spikes_per_min_warn
    poor_lows = stats.low_ratio < t.stutter_low_ratio_warn and stats.avg_fps >= 20
    return many_spikes or poor_lows


@dataclass
class Burst:
    """All of a run's hitches in one short stretch, with smooth play after."""

    start_s: float  # seconds into the capture of the first and last hitch
    end_s: float
    hitches: int
    worst_ms: float
    after_s: float  # seconds of play judged after it


def _subset(data: FrameData, idx: list[int]) -> FrameData:
    def pick(values: list[float] | None) -> list[float] | None:
        return None if values is None else [values[i] for i in idx if i < len(values)]

    return replace(
        data,
        frame_times_ms=[data.frame_times_ms[i] for i in idx],
        elapsed_s=[data.elapsed_s[i] for i in idx],
        gpu_busy_ms=pick(data.gpu_busy_ms),
        cpu_busy_ms=pick(data.cpu_busy_ms),
    )


def _play_clock(frame_times_ms: list[float]) -> list[float]:
    """Seconds of play before each frame was presented, long gaps already left
    out: the clock the burst limits are measured on, so a pause or an alt-tab
    between two hitches does not count as time apart, the same as the time
    after a burst and the frame-time model's windows (code review,
    2026-12-08)."""
    clock, running = [], 0.0
    for i, ft in enumerate(frame_times_ms):
        if i:
            running += ft / 1000.0
        clock.append(running)
    return clock


def _hitch_times(run: RunData, t: Thresholds) -> tuple[FrameData, list[int]] | None:
    """The frames with long gaps left out, and the indexes of the hitches in
    them; None without enough frames."""
    data = run.frames
    if data is None:
        return None
    keep = [i for i, v in enumerate(data.frame_times_ms) if v <= t.long_gap_ms]
    if len(keep) < t.min_frames_for_stats or len(data.elapsed_s) < len(data.frame_times_ms):
        return None
    frames = _subset(data, keep)
    ft = frames.frame_times_ms
    return frames, [i for i in find_spikes(ft, t) if ft[i] >= t.hitch_ms]


def hitches_apart(run: RunData, t: Thresholds) -> list[float] | None:
    """Capture times of the hitches when they do not all fit in one burst
    (``burst_max_span_s``), else None. Noticeable hitches at separate times
    during play are stutter however few there are: the owner labelled a run
    with two hitches of about 300 ms, two minutes apart, stutter
    (2026-12-08), while one burst as a round or mission loads is not."""
    found = _hitch_times(run, t)
    if found is None:
        return None
    frames, hitches = found
    if len(hitches) < 2:
        return None
    play = _play_clock(frames.frame_times_ms)
    if play[hitches[-1]] - play[hitches[0]] <= t.burst_max_span_s:
        return None
    offset = frames_offset_s(run)
    return [offset + frames.elapsed_s[i] for i in hitches]


def one_burst(run: RunData, t: Thresholds) -> Burst | None:
    """The run's hitches as one burst followed by smooth play, or None.

    A burst: every hitch (a spike of ``hitch_ms`` or more) within
    ``burst_max_span_s``. Smooth play after it: at least
    ``burst_min_after_s`` of frames from ``burst_pad_s`` after the last hitch
    that would not be called stutter on their own. Before the burst and after
    it together: no hitch and fewer spikes a minute than the stutter limit. The
    1% low is judged on the part after the burst only, because the part before
    can be a menu or loading screen at a steady lower frame rate, which pulls
    the 1% low down without being stutter. Long gaps are left out as in the
    frame statistics.
    """
    found = _hitch_times(run, t)
    if found is None:
        return None
    frames, hitches = found
    ft, el = frames.frame_times_ms, frames.elapsed_s
    if not hitches:
        return None
    play = _play_clock(ft)
    first, last = play[hitches[0]], play[hitches[-1]]
    if last - first > t.burst_max_span_s:
        return None
    after = [i for i in range(len(ft)) if play[i] > last + t.burst_pad_s]
    before = [i for i in range(len(ft)) if play[i] < first - t.burst_pad_s]
    after_frames = _subset(frames, after)
    if after_frames.duration_s < t.burst_min_after_s:
        return None
    after_stats = compute_frame_stats(after_frames, t)
    if not after_stats.enough_frames or _stutters(after_stats, t) or after_stats.hitch_count:
        return None
    rest = compute_frame_stats(_subset(frames, before + after), t)
    if rest.hitch_count or rest.spikes_per_min >= t.stutter_spikes_per_min_warn:
        return None
    offset = frames_offset_s(run)
    return Burst(
        start_s=offset + el[hitches[0]],
        end_s=offset + el[hitches[-1]],
        hitches=len(hitches),
        worst_ms=max(ft[i] for i in hitches),
        after_s=after_frames.duration_s,
    )


def _stutter_reported(run: RunData, stats: FrameStats, t: Thresholds) -> bool:
    """Whether performance.stutter fires: stutter by the numbers and not one
    burst followed by smooth play, or noticeable hitches at separate times."""
    if not stats.enough_frames:
        return False
    if hitches_apart(run, t) is not None:
        return True
    return _stutters(stats, t) and one_burst(run, t) is None


def burst_note(run: RunData, t: Thresholds) -> str | None:
    """A note for the report when the run's hitches were one burst followed by
    smooth play (and so not reported as stutter). None otherwise."""
    if run.frames is None:
        return None
    stats = compute_frame_stats(run.frames, t)
    # Only when the burst changed the verdict: a run that would not have been
    # called stutter anyway (one ordinary hitch) gets no note (code review,
    # 2026-12-08).
    if not stats.enough_frames or not _stutters(stats, t) or _stutter_reported(run, stats, t):
        return None
    burst = one_burst(run, t)
    if burst is None:
        return None
    when = (
        f"at {_clock(burst.start_s)}"
        if _clock(burst.start_s) == _clock(burst.end_s)
        else f"between {_clock(burst.start_s)} and {_clock(burst.end_s)}"
    )
    plural = "hitch" if burst.hitches == 1 else "hitches"
    return (
        f"One burst of {burst.hitches} {plural} of {t.hitch_ms:.0f} ms or more {when} "
        f"(the worst {burst.worst_ms:.0f} ms), then {burst.after_s / 60:.1f} minutes with "
        "none. A single burst like this usually comes as a level, round or mission loads "
        "in, so it is not counted as stutter. If it comes back at the same spot every "
        "time, or the game stutters elsewhere, capture again while it happens."
    )


_STUTTER_CHECKS = [
    "Look at the other findings first: full RAM or VRAM, overheating, a single RAM stick "
    "and a busy CPU all cause stutter.",
    "Close background apps (browsers, launchers, RGB and monitoring tools) and retest.",
    "Check whether it is one game only: shader compilation stutter is the game, not the PC.",
    "Make sure the game is on an SSD and the drive is healthy and not nearly full.",
    "Update the GPU driver and chipset driver; turn XMP/EXPO on if RAM runs at default speed.",
]
# When most hitches were the game's CPU work stalling: these go first and
# stand in for the general checks they repeat.
_CPU_HITCH_CHECKS = [
    "Play the same stretch of the game twice. If the second pass is smooth, it was most "
    "likely shader compilation, which is the game and not the PC.",
    "Cap the frame rate in the graphics driver (NVIDIA Control Panel or AMD Software: Max "
    "Frame Rate) a little below the average FPS and play the same part again. Some games "
    "stall on the CPU only when they run uncapped.",
    "Check what else was running: close background apps (browsers, launchers, updaters, "
    "RGB and monitoring tools) and look at how much RAM was in use.",
    "Check the drive the game is on: an SSD, healthy and not nearly full.",
]
_NO_XMP_ON = "Update the GPU driver and chipset driver."
_CPU_HITCH_REPLACES = set(_STUTTER_CHECKS[1:4])
_GPU_HITCH_CHECKS = [
    "Look at the other findings for the graphics card first: full video memory (VRAM) or a "
    "hot card cause exactly this.",
    "Make sure the graphics card's power cables are pushed fully in and no undervolt or "
    "power limit is set.",
    "Do a clean install of the graphics driver.",
]
_HITCH_SIDE_TEXT = {
    "cpu": "In {n} of the {of} hitches the game's own CPU work stalled while the graphics "
    "card sat waiting. This is most likely shader compilation or the game loading in a new "
    "area (DX12 games build their shaders the first time a place is seen), or something else "
    "on the PC taking the CPU or the disk at that moment.",
    "gpu": "In {n} of the {of} hitches the graphics card itself was busy for most of the frame, "
    "so the card most likely took that long: full video memory, overheating, its power limit "
    "or the driver are the usual reasons.",
}


def _side_count(stats: FrameStats, side: str) -> int:
    return (stats.hitches_cpu_side if side == "cpu" else stats.hitches_gpu_side) or 0


def _hitch_side(stats: FrameStats) -> str | None:
    """Which side ("cpu" or "gpu") more than half the hitches were on, if any."""
    if not stats.hitch_count:
        return None
    for side in ("cpu", "gpu"):
        if _side_count(stats, side) * 2 > stats.hitch_count:
            return side
    return None


def _hitch_side_evidence(stats: FrameStats) -> dict[str, int]:
    if not stats.hitch_count or stats.hitches_cpu_side is None:
        return {}
    return {
        "hitches_cpu_side": stats.hitches_cpu_side,
        "hitches_gpu_side": stats.hitches_gpu_side or 0,
        "hitches_other": stats.hitches_other or 0,
    }


@rule(
    "performance.stutter",
    "performance",
    "Frame-time stutter",
    "Uneven frame times: spikes, hitches, or 1% lows far below the average. "
    "Gaps over 1 second are reported separately (see performance.long_freezes). "
    "Hitches of 100 ms or more at separate times (not all within a minute) are stutter "
    "however few. One burst of hitches within a minute, followed by at least two "
    "minutes of smooth play, is a level or round loading in and is noted, not "
    "reported as stutter.",
    "a PresentMon capture",
)
def stutter(run: RunData, t: Thresholds) -> list[Finding] | None:
    if run.frames is None:
        return None
    stats = compute_frame_stats(run.frames, t)
    if not stats.enough_frames:
        return None
    apart = hitches_apart(run, t)
    if apart is None and (not _stutters(stats, t) or one_burst(run, t) is not None):
        return []  # smooth, or one burst then smooth play (burst_note says it)

    parts = [
        f"Average {stats.avg_fps:.0f} FPS, but the slowest 1% of frames ran at "
        f"{stats.fps_1pct_low:.0f} FPS."
    ]
    if stats.spike_count:
        parts.append(
            f"{stats.spike_count} frames took more than twice as long as the frames around "
            f"them ({stats.spikes_per_min:.1f} per minute)."
        )
    if stats.hitch_count:
        parts.append(
            f"{stats.hitch_count} of those were hitches of {t.hitch_ms:.0f} ms or more; "
            f"the worst frame took {stats.frame_time_max_ms:.0f} ms."
        )
    if apart is not None and not _stutters(stats, t):
        shown = _join([_clock(s) for s in apart[:6]]) + (" and more" if len(apart) > 6 else "")
        parts.append(
            f"Few for the length of the run, but they came at separate times ({shown}), "
            "not in one burst as a level or round loads, and each one is a drop the "
            "player notices."
        )
    parts.append("That is what the player feels as stutter, even when the FPS counter looks fine.")
    side = _hitch_side(stats)
    if side is not None:
        parts.append(
            _HITCH_SIDE_TEXT[side].format(n=_side_count(stats, side), of=stats.hitch_count)
        )
    gaps = _gaps(run, stats)
    if gaps:
        sentences = _gap_sentences(gaps)
        sentences[0] = "Also: " + sentences[0][0].lower() + sentences[0][1:]
        parts.extend(sentences)
        parts.append("These are left out of the numbers above.")
    parts.extend(_edge_text(run, stats, t))

    checks = list(_STUTTER_CHECKS)
    if side == "cpu":
        checks = _CPU_HITCH_CHECKS + [c for c in checks if c not in _CPU_HITCH_REPLACES]
    elif side == "gpu":
        checks = _GPU_HITCH_CHECKS + checks
    if side in ("cpu", "gpu"):
        # Moved down the list, so "first" would no longer be true.
        checks = [
            c.replace("Look at the other findings first:", "Also look at the other findings:")
            for c in checks
        ]
    if any(g.where == "unknown" for g in gaps):
        checks.append(_FREEZE_CHECKS[0])
    from .system import _xmp_off_advised, no_xmp_advice  # late: system registers its own rules

    if no_xmp_advice(run) or _xmp_off_advised(run, t):
        # Memory errors or crashes in this run say to turn XMP off, or the
        # laptop has no XMP to turn on.
        checks = [_NO_XMP_ON if c == _STUTTER_CHECKS[-1] else c for c in checks]
    if apart is not None and not _stutters(stats, t):
        # The hitches are the reason, not the 1% low (which can look fine):
        # the title says so (review 2026-12-15: the page called the quoted
        # 1% low OK while the title gave it as the problem).
        when = _join([_clock(s) for s in apart[:3]]) + (" and later" if len(apart) > 3 else "")
        title = f"Stutter: {len(apart)} hitches of {t.hitch_ms:.0f} ms or more, at {when}"
    else:
        title = (
            f"Stutter: 1% low is {stats.fps_1pct_low:.0f} FPS against "
            f"{stats.avg_fps:.0f} FPS average"
        )
    return [
        Finding(
            code="performance.stutter",
            category="performance",
            severity=Severity.WARNING,
            title=title,
            summary=" ".join(parts),
            next_checks=checks,
            evidence={
                "application": stats.application,
                "avg_fps": round(stats.avg_fps, 1),
                "fps_1pct_low": round(stats.fps_1pct_low, 1),
                "fps_01pct_low": round(stats.fps_01pct_low, 1),
                "spike_count": stats.spike_count,
                "spikes_per_min": round(stats.spikes_per_min, 2),
                "hitch_count": stats.hitch_count,
                "worst_frame_ms": round(stats.frame_time_max_ms, 1),
                **_hitch_side_evidence(stats),
                **_gap_evidence(run, stats, t),
                # Set when hitches at separate times are a reason for the
                # finding; the dashboard's hitch reading shows it.
                # At most the first 20 times, plus the count: a hostile upload
                # with thousands of hitches stays small (security review,
                # 2026-12-09).
                **(
                    {
                        "hitches_apart_at_s": [round(s, 1) for s in apart[:20]],
                        "hitches_apart_count": len(apart),
                    }
                    if apart
                    else {}
                ),
            },
        )
    ]


_FREEZE_CHECKS = [
    "Note what was on screen at those times (a loading screen, a pause menu, an alt-tab). "
    "If it was one of those, this is harmless.",
    "If the game really froze: check the drive the game is on (health, free space) and how "
    "much RAM was in use at those moments.",
]
_ON_SCREEN_CHECKS = [
    "Think back to those times: if a loading screen was showing, this is harmless.",
    "Otherwise treat it as a freeze: check the drive the game is on (health, free space), "
    "how much RAM was in use then, and the other findings.",
    "Play the same part again and see whether it freezes at the same spot.",
]


def long_gap_note(run: RunData, t: Thresholds) -> str | None:
    """A short note for the report when every long gap was an alt-tab, so
    performance.long_freezes stays quiet but the reader still learns why the
    frames had holes. None otherwise (or when the stutter finding says it)."""
    if run.frames is None:
        return None
    stats = compute_frame_stats(run.frames, t)
    gaps = _gaps(run, stats)
    if not gaps or any(g.where != "away" for g in gaps):
        return None
    if _stutter_reported(run, stats, t):
        return None  # the stutter finding already says it
    return " ".join(
        [
            "The frames had "
            + _describe(gaps)
            + ", each while another window had the foreground (alt-tabs), so they are not "
            "counted as freezes and are left out of the frame-time numbers.",
            *_edge_text(run, stats, t),
        ]
    )


@rule(
    "performance.long_freezes",
    "performance",
    "Long gaps in the frames",
    "Frames more than 1 second apart while the game was not alt-tabbed away: a loading "
    "screen or pause menu, or a real freeze. A warning only when the game provably had the "
    "foreground window; left out of the stutter numbers and reported here instead.",
    "a PresentMon capture (and the foreground flag in sensors.csv to tell alt-tabs apart)",
)
def long_freezes(run: RunData, t: Thresholds) -> list[Finding] | None:
    if run.frames is None:
        return None
    stats = compute_frame_stats(run.frames, t)
    gaps = _gaps(run, stats)
    on = [g for g in gaps if g.where == "on_screen"]
    unknown = [g for g in gaps if g.where == "unknown"]
    away = [g for g in gaps if g.where == "away"]
    shown = on or unknown
    if not shown:
        return []  # no gaps, or every one was an alt-tab (see long_gap_note)
    if not on and _stutter_reported(run, stats, t):
        return []  # performance.stutter already carries the gaps in its text
    parts = _gap_sentences(shown)
    if on and unknown:
        parts.append(
            f"{len(unknown)} more gap(s) could not be matched to the foreground record "
            "(left out here)."
        )
    if away:
        parts.append(
            f"{len(away)} other gap(s) came while another window had the foreground "
            "(alt-tabs, not counted)."
        )
    if stats.enough_frames:
        # "Smooth" only when the slowest 1% is close to the average; the
        # owner's GTA V capture had 61 FPS average but 31 for the slowest 1%.
        smooth = stats.avg_fps > 0 and stats.fps_1pct_low >= 0.8 * stats.avg_fps
        parts.append(
            ("Without the gaps the frames were smooth: " if smooth else "Without the gaps: ")
            + f"{stats.avg_fps:.0f} FPS average, {stats.fps_1pct_low:.0f} FPS for the slowest 1%."
        )
    parts.extend(_edge_text(run, stats, t))
    count = len(shown)
    longest = max(g.length_s for g in shown)
    if on:
        # The collector saw the game in the foreground through the gap: an
        # alt-tab is ruled out, so this is a likely freeze.
        severity = Severity.WARNING
        title = (
            f"{count} likely freeze{'s' if count != 1 else ''} with the game on screen "
            f"(longest {longest:.1f} s)"
        )
        checks = list(_ON_SCREEN_CHECKS)
    else:
        # Not known whether the game was on screen. On the owner's real
        # capture every such gap was an alt-tab, so this is information,
        # not a warning.
        severity = Severity.INFO
        title = (
            f"{count} long gap{'s' if count != 1 else ''} in the frames (longest {longest:.1f} s)"
        )
        checks = list(_FREEZE_CHECKS)
    return [
        Finding(
            code="performance.long_freezes",
            category="performance",
            severity=severity,
            title=title,
            summary=" ".join(parts),
            next_checks=checks,
            evidence={
                "application": stats.application,
                "avg_fps": round(stats.avg_fps, 1),
                "fps_1pct_low": round(stats.fps_1pct_low, 1),
                "freeze_at_s": [round(g.start_s, 1) for g in on],
                **_gap_evidence(run, stats, t),
            },
        )
    ]


_COMPOSED_PREFIX = "composed"
# Values PresentMon writes that say nothing about the path the frames took.
_UNKNOWN_MODES = frozenset({"", "na", "other", "unknown"})


@rule(
    "performance.composed_presentation",
    "performance",
    "Frames through the desktop compositor",
    "Most of the game's frames went through Windows' desktop compositor (windowed or "
    "borderless without independent flip), which adds some input lag.",
    "the PresentMode column of a PresentMon capture",
)
def composed_presentation(run: RunData, t: Thresholds) -> list[Finding] | None:
    frames = run.frames
    if frames is None or frames.present_modes is None:
        return None
    known = {m: n for m, n in frames.present_modes.items() if m.lower() not in _UNKNOWN_MODES}
    total = sum(known.values())
    if total < t.min_frames_for_stats:
        return None
    # "Composed: Flip", "Composed: Copy with GPU GDI", "Composed: Copy with CPU
    # GDI", "Composed: Composition Atlas". "Hardware Composed: Independent
    # Flip" (a multiplane overlay) starts with "Hardware" and is not counted.
    composed = {m: n for m, n in known.items() if m.lower().startswith(_COMPOSED_PREFIX)}
    share = sum(composed.values()) / total
    if share < t.composed_share:
        return []
    main = max(composed, key=lambda m: composed[m])
    return [
        Finding(
            code="performance.composed_presentation",
            category="performance",
            severity=Severity.INFO,
            title=f'The game\'s frames went through the Windows compositor ({share:.0%} "{main}")',
            summary=(
                f"PresentMon saw {share:.0%} of {frames.application or 'the game'}'s frames "
                f'presented as "{main}": they went through Windows\' desktop compositor '
                "instead of straight to the screen. That usually means the game ran in a "
                "window, or borderless without independent flip. It likely adds some input lag "
                "and can limit frame pacing; it is a setting, not a fault."
            ),
            next_checks=[
                "Use exclusive fullscreen in the game's settings, or borderless fullscreen.",
                'Keep "Optimizations for windowed games" on: Settings > System > Display > '
                "Graphics > Default graphics settings.",
                "Close overlays (recording, chat, performance overlays) - they can stop the "
                "game from getting independent flip.",
            ],
            evidence={
                "application": frames.application,
                "composed_share_pct": round(share * 100.0, 1),
                "present_modes": dict(sorted(known.items(), key=lambda kv: -kv[1])[:6]),
            },
        )
    ]


def load_test(run: RunData) -> bool:
    """The run is the monitor's CPU load test or power test (mode ``stress``):
    the load came from the test, not a game, so the GPU load says nothing
    about what limits a frame rate. A CPU load test leaves the graphics card
    idle, and a power test runs it flat out on purpose."""
    return bool(run.manifest) and run.manifest.get("mode") == "stress"


def idle_capture(run: RunData, t: Thresholds) -> float | None:
    """The median GPU load when a capture caught an idle PC (no frame times and
    the graphics card barely used), else None. The owner's first real capture
    was like this: 3% GPU load for five minutes, and both "limited" checks
    claimed to have passed."""
    if run.frames is not None or not (run.sensors and run.sensors.has("gpu_load_pct", 10)):
        return None
    if load_test(run):
        return None  # a CPU load test leaves the graphics card idle on purpose
    load = median(run.sensors.values("gpu_load_pct"))
    return load if load < t.idle_gpu_load_pct else None


def _gpu_load(run: RunData) -> float | None:
    """Typical GPU load during the run (median), from sensors or PresentMon."""
    if run.sensors and run.sensors.has("gpu_load_pct", 10):
        return median(run.sensors.values("gpu_load_pct"))
    if run.frames is not None and run.frames.gpu_busy_ms:
        share = compute_frame_stats(run.frames).gpu_busy_share
        return share * 100.0 if share is not None else None
    return None


@rule(
    "performance.gpu_limited",
    "performance",
    "GPU-limited performance",
    "The graphics card is the limit on frame rate (normal in most games).",
    "GPU load from sensors, or GPU busy time from PresentMon",
)
def gpu_limited(run: RunData, t: Thresholds) -> list[Finding] | None:
    if load_test(run):
        return None  # no game: nothing's frame rate to be limited
    if idle_capture(run, t) is not None:
        return None  # nothing was being played: no verdict either way
    load = _gpu_load(run)
    if load is None:
        return None
    if load < t.gpu_limited_load_pct:
        return []
    from . import system  # late: system registers its own rules

    if system.single_channel(run, t) or system.slow_speed(run, t):
        # The RAM finding in this run says to add a stick or turn XMP on;
        # "more RAM will not help" next to it reads as a contradiction.
        hardware = (
            "A faster CPU will not raise the frame rate here. The RAM finding in this run "
            "is still worth fixing: it mostly helps the 1% lows and CPU-heavy scenes."
        )
    else:
        hardware = "A faster CPU or more RAM will not raise the frame rate here."
    return [
        Finding(
            code="performance.gpu_limited",
            category="performance",
            severity=Severity.INFO,
            title=f"GPU-limited: the graphics card ran at {load:.0f}% load",
            summary=(
                f"The graphics card was working flat out ({load:.0f}% load for most of the run), "
                "so it sets the frame rate. This is the normal, healthy state in a demanding game "
                "- it is not a fault."
            ),
            next_checks=[
                "For more FPS: lower resolution or render scale, shadows, ray tracing; or turn "
                "on DLSS / FSR / XeSS.",
                hardware,
            ],
            evidence={"gpu_load_median_pct": round(load, 1)},
        )
    ]


@rule(
    "performance.cpu_limited",
    "performance",
    "CPU-limited performance",
    "The processor is the limit on frame rate while the graphics card waits.",
    "GPU and CPU load from sensors",
)
def cpu_limited(run: RunData, t: Thresholds) -> list[Finding] | None:
    sensors = run.sensors
    if sensors is None or not sensors.has("gpu_load_pct", 10):
        return None
    if load_test(run):
        return None  # no game: nothing's frame rate to be limited
    if idle_capture(run, t) is not None:
        return None  # nothing was being played: no verdict either way
    has_core = sensors.has("cpu_core_max_load_pct", 10)
    if not has_core and not sensors.has("cpu_load_pct", 10):
        return None
    gpu = median(sensors.values("gpu_load_pct"))
    column = "cpu_core_max_load_pct" if has_core else "cpu_load_pct"
    cpu = median(sensors.values(column))
    if gpu >= t.cpu_limited_gpu_load_below_pct or cpu < t.cpu_limited_core_load_pct:
        return []
    what = "busiest CPU core" if has_core else "CPU"
    from .system import (  # late: system registers its own rules
        _xmp_off_advised,
        no_xmp_advice,
        soldered_memory,
    )

    if soldered_memory(run):
        ram_step = ""  # soldered RAM: nothing to add, move or speed up
    elif no_xmp_advice(run):
        ram_step = (
            "Check RAM: a laptop with one plug-in stick and a free slot gains from a matching "
            "second stick. Laptop memory speed is set by the laptop maker; there is no XMP to "
            "turn on."
        )
    elif _xmp_off_advised(run, t):
        ram_step = (
            "Check RAM first: use two sticks, and turn XMP/EXPO on once the memory "
            "errors or crashes this run found are fixed - slow or single-channel RAM "
            "makes a CPU limit much worse."
        )
    else:
        ram_step = (
            "Check RAM first: turn on XMP/EXPO and use two sticks - slow or "
            "single-channel RAM makes a CPU limit much worse."
        )

    return [
        Finding(
            code="performance.cpu_limited",
            category="performance",
            severity=Severity.INFO,
            title=f"CPU-limited: GPU at {gpu:.0f}% while the {what} sat at {cpu:.0f}%",
            summary=(
                f"The graphics card had headroom ({gpu:.0f}% load) while the {what} was at "
                f"{cpu:.0f}%. The processor could not prepare frames fast enough, so the GPU "
                "waited. A CPU limit usually shows as lower FPS than the GPU could deliver and "
                "more stutter."
            ),
            next_checks=[
                step
                for step in (
                    ram_step,
                    "Close background programs and check for thermal throttling on the CPU.",
                    "Lower CPU-heavy settings (crowd density, view distance, physics) or raise "
                    "resolution - raising resolution costs nothing while the CPU is the limit.",
                    "If the CPU is old for the graphics card, a CPU upgrade is the real fix.",
                )
                if step
            ],
            evidence={
                "gpu_load_median_pct": round(gpu, 1),
                f"{column}_median": round(cpu, 1),
            },
        )
    ]
