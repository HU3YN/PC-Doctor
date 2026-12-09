"""Read a PresentMon CSV and compute frame-time statistics.

PresentMon has renamed its columns across versions, so nothing here depends on
one exact header. The names below were read from PresentMon's own source
(CsvOutput.cpp) and its flags were run for real against 2.6.0 on Windows; see
docs/verified-facts.md.

    output mode              frame time           timestamp         GPU busy
    default (2.x, current)   MsBetweenPresents    TimeInSeconds     MsGPUBusy
    --v2_metrics             FrameTime            CPUStartTime      GPUBusy
    --v1_metrics and 1.x     msBetweenPresents    TimeInSeconds     msGPUActive

Lookup is case-insensitive, and the first name that exists wins.
"""

from __future__ import annotations

import csv
import io
from bisect import bisect_left, insort
from collections import Counter, deque
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from .model import Thresholds

FRAME_TIME_COLUMNS = ("msbetweenpresents", "frametime")
TIME_COLUMNS = (
    "timeinseconds",
    "cpustarttimeinseconds",
    "cpustarttime",
    "timeinms",
    "cpustarttimeinms",
)
GPU_BUSY_COLUMNS = ("msgpubusy", "gpubusy", "msgpuactive")
CPU_BUSY_COLUMNS = ("mscpubusy", "cpubusy")
DISPLAYED_COLUMNS = ("displayedtime", "msuntildisplayed")
DROPPED_COLUMNS = ("dropped",)
PRESENT_MODE_COLUMNS = ("presentmode",)

# Windows shell processes that present frames but are never the thing being
# tested. Compared case-insensitively.
SHELL_PROCESSES = frozenset(
    {
        "dwm.exe",
        "explorer.exe",
        "searchhost.exe",
        "searchapp.exe",
        "shellexperiencehost.exe",
        "startmenuexperiencehost.exe",
        "textinputhost.exe",
        "applicationframehost.exe",
        "systemsettings.exe",
        "lockapp.exe",
        "widgets.exe",
        "taskmgr.exe",
        "presentmon.exe",
        # The console the collector runs in.
        "windowsterminal.exe",
        "openconsole.exe",
        "conhost.exe",
        "cmd.exe",
        "powershell.exe",
        "pwsh.exe",
    }
)
# Game launchers and overlays: they draw, but are never the game. The same
# lists as $script:ShellProcesses and $script:LauncherProcesses in
# collector/PCDoctorCollector.psm1 (a test keeps them equal).
LAUNCHER_PROCESSES = frozenset(
    {
        "socialclubhelper.exe",
        "steam.exe",
        "steamwebhelper.exe",
        "epicgameslauncher.exe",
        "epicwebhelper.exe",
        "eadesktop.exe",
        "battle.net.exe",
        "upc.exe",
        "galaxyclient.exe",
        "discord.exe",
        "nvidia overlay.exe",
        "gamebar.exe",
    }
)
NEVER_THE_GAME = SHELL_PROCESSES | LAUNCHER_PROCESSES

LEVEL_SHIFT_FRAMES = 3
MAX_ROWS = 2_000_000  # ~2.3 hours at 240 fps; a guard, not a real limit
# A frame time outside these bounds is not a measurement: 0.001 ms would be a
# million frames a second (1000 / 5e-324 is infinity), and a single frame of
# more than an hour is a broken clock. Sums of such values overflow to inf.
MIN_FRAME_TIME_MS = 0.001
MAX_FRAME_TIME_MS = 3_600_000.0


class PresentMonError(ValueError):
    """The file is not a usable PresentMon capture."""


@dataclass
class FrameData:
    """Frame times of the one process (and swap chain) that was measured."""

    application: str
    frame_times_ms: list[float]
    elapsed_s: list[float]  # time of each frame since the first one
    gpu_busy_ms: list[float] | None = None
    cpu_busy_ms: list[float] | None = None
    dropped_frames: int | None = None
    other_applications: int = 0  # how many other presenting processes were in the file
    # Seconds from when PresentMon started recording to the first frame above,
    # read from the timestamp column; None when the file has no usable one.
    # PresentMon's documentation gives TimeInSeconds / TimeInMs as "relative
    # to when PresentMon started recording", and the collector starts
    # PresentMon together with the sensor log.
    start_s: float | None = None
    # How many of the frames used each PresentMode ("Composed: Flip",
    # "Hardware: Independent Flip", ...); None when the column is missing.
    present_modes: dict[str, int] | None = None
    notes: list[str] = field(default_factory=list)

    @property
    def duration_s(self) -> float:
        return sum(self.frame_times_ms) / 1000.0


def _to_float(value: str | None) -> float | None:
    if value is None:
        return None
    value = value.strip()
    if not value or value.upper() == "NA":
        return None
    try:
        number = float(value)
    except ValueError:
        return None
    if number != number or number in (float("inf"), float("-inf")):  # NaN / inf
        return None
    return number


def _pick(header: dict[str, str], candidates: tuple[str, ...]) -> str | None:
    for name in candidates:
        if name in header:
            return header[name]
    return None


def parse_presentmon_csv(
    source: str | Path | io.TextIOBase,
    target_process: str | None = None,
) -> FrameData:
    """Parse a PresentMon CSV.

    ``target_process`` is the process to analyse (for example ``game.exe``).
    Without it, the process that presented the most frames is used, ignoring
    Windows shell processes.
    """
    if isinstance(source, (str, Path)):
        # utf-8-sig strips the byte-order mark PowerShell likes to add.
        with open(source, newline="", encoding="utf-8-sig", errors="replace") as handle:
            return _parse(handle, target_process)
    return _parse(source, target_process)


def _parse(handle: Any, target_process: str | None) -> FrameData:
    try:
        return _parse_rows(handle, target_process)
    except csv.Error as error:
        # A damaged file (for example one field over the csv module's size
        # limit) is "not a usable capture", not a crash.
        raise PresentMonError(f"The PresentMon file is damaged ({error}).") from None


def _parse_rows(handle: Any, target_process: str | None) -> FrameData:
    reader = csv.reader(handle)
    try:
        raw_header = next(reader)
    except StopIteration:
        raise PresentMonError("The PresentMon file is empty.") from None

    header = {name.strip().lower(): name.strip() for name in raw_header}
    index = {name.strip().lower(): i for i, name in enumerate(raw_header)}

    ft_name = _pick(header, FRAME_TIME_COLUMNS)
    if ft_name is None:
        raise PresentMonError(
            "No frame-time column found (expected MsBetweenPresents or FrameTime). "
            f"Columns in the file: {', '.join(raw_header[:12])}"
        )

    def col(candidates: tuple[str, ...]) -> int | None:
        name = _pick(header, candidates)
        return index[name.lower()] if name else None

    i_ft = index[ft_name.lower()]
    i_app = index.get("application")
    i_pid = index.get("processid")
    i_swap = index.get("swapchainaddress")
    i_time = col(TIME_COLUMNS)
    i_gpu = col(GPU_BUSY_COLUMNS)
    i_cpu = col(CPU_BUSY_COLUMNS)
    i_disp = col(DISPLAYED_COLUMNS)
    i_drop = col(DROPPED_COLUMNS)
    i_mode = col(PRESENT_MODE_COLUMNS)

    # Only the columns used below are kept for each row: PresentMon writes
    # about 28, and keeping whole rows took 1 GB for an hour at 180 FPS, over
    # the deployment's 768 MB limit (measured 2026-12-09). In a kept row, a
    # cell the row was too short for is None.
    used = (i_ft, i_time, i_gpu, i_cpu, i_disp, i_drop, i_mode)
    keep = sorted({i for i in used if i is not None})
    slot = {old: new for new, old in enumerate(keep)}

    def at(index: int | None) -> int | None:
        return None if index is None else slot[index]

    n_ft, n_time, n_gpu, n_cpu = slot[i_ft], at(i_time), at(i_gpu), at(i_cpu)
    n_disp, n_drop, n_mode = at(i_disp), at(i_drop), at(i_mode)

    # One pass: keep the rows, grouped by (application, pid, swap chain).
    groups: dict[tuple[str, str, str], list[tuple[str | None, ...]]] = {}
    count = 0
    for row in reader:
        if not row or len(row) <= i_ft:
            continue
        count += 1
        if count > MAX_ROWS:
            raise PresentMonError(f"The PresentMon file has more than {MAX_ROWS:,} rows.")
        key = (
            row[i_app].strip() if i_app is not None and i_app < len(row) else "",
            row[i_pid].strip() if i_pid is not None and i_pid < len(row) else "",
            row[i_swap].strip() if i_swap is not None and i_swap < len(row) else "",
        )
        groups.setdefault(key, []).append(tuple(row[i] if i < len(row) else None for i in keep))

    if not groups:
        raise PresentMonError(
            "The PresentMon file has a header but no frames. Nothing was presenting "
            "during the capture - was the game running?"
        )

    frames_per_app: Counter[str] = Counter()
    gpu_ms_per_app: Counter[str] = Counter()
    for (app, _pid, _swap), rows in groups.items():
        frames_per_app[app] += len(rows)
        if n_gpu is not None:
            for row in rows:
                ms = _to_float(row[n_gpu])
                if ms is not None and 0 < ms < 10000:
                    gpu_ms_per_app[app] += ms

    notes: list[str] = []
    chosen_app = _choose_application(frames_per_app, target_process, notes, gpu_ms_per_app)

    # Within the chosen process, use its busiest swap chain so frames from two
    # windows are never interleaved.
    candidates = {k: v for k, v in groups.items() if k[0] == chosen_app}
    best_key = max(candidates, key=lambda k: len(candidates[k]))
    if len(candidates) > 1:
        notes.append(
            f"{chosen_app} had {len(candidates)} swap chains or instances; "
            "the busiest one was analysed."
        )
    rows = candidates[best_key]

    frame_times: list[float] = []
    times: list[float | None] = []
    gpu_busy: list[float] = []
    cpu_busy: list[float] = []
    modes: Counter[str] = Counter()
    dropped = 0
    dropped_known = n_disp is not None or n_drop is not None
    skipped = 0

    for row in rows:
        ft = _to_float(row[n_ft])
        if ft is None or not MIN_FRAME_TIME_MS <= ft <= MAX_FRAME_TIME_MS:
            skipped += 1  # unusable; the first frame of a capture has no previous present
            continue
        frame_times.append(ft)
        time_cell = row[n_time] if n_time is not None else None
        times.append(_to_float(time_cell) if time_cell is not None else None)
        gpu_cell = row[n_gpu] if n_gpu is not None else None
        if gpu_cell is not None:
            gpu_busy.append(_to_float(gpu_cell) or 0.0)
        cpu_cell = row[n_cpu] if n_cpu is not None else None
        if cpu_cell is not None:
            cpu_busy.append(_to_float(cpu_cell) or 0.0)
        mode_cell = row[n_mode] if n_mode is not None else None
        if mode_cell is not None:
            modes[mode_cell.strip()[:64]] += 1
        drop_cell = row[n_drop] if n_drop is not None else None
        disp_cell = row[n_disp] if n_disp is not None else None
        if drop_cell is not None:
            if drop_cell.strip() == "1":
                dropped += 1
        elif disp_cell is not None and disp_cell.strip().upper() == "NA":
            dropped += 1

    if not frame_times:
        raise PresentMonError(f"No valid frame times for {chosen_app or 'the capture'}.")
    if skipped > 1:
        notes.append(f"{skipped} rows without a usable frame time were skipped.")

    elapsed, start = _elapsed_seconds(frame_times, times)
    return FrameData(
        application=chosen_app,
        frame_times_ms=frame_times,
        elapsed_s=elapsed,
        start_s=start,
        present_modes=dict(modes) if i_mode is not None else None,
        gpu_busy_ms=gpu_busy if len(gpu_busy) == len(frame_times) else None,
        cpu_busy_ms=cpu_busy if len(cpu_busy) == len(frame_times) else None,
        dropped_frames=dropped if dropped_known else None,
        other_applications=len(frames_per_app) - 1,
        notes=notes,
    )


def _choose_application(
    frames_per_app: Counter[str],
    target_process: str | None,
    notes: list[str],
    gpu_ms_per_app: Counter[str] | None = None,
) -> str:
    """The program whose frames are judged: the named one, else the one that
    kept the GPU busiest (summed GPU-busy time per frame) and is not the
    Windows shell, the console or a game launcher; by frame count only when no
    GPU time was recorded. The collector chooses the same way from 1.0.1 (a
    browser redrawing at 360 Hz drew more frames than a game capped at 165
    FPS, 2026-12-02), so this matters only for files that still hold several
    programs (older collectors, captures made by hand)."""
    if target_process:
        wanted = target_process.strip().lower()
        for app in frames_per_app:
            if app.lower() == wanted or app.lower() == wanted + ".exe":
                return app
        notes.append(
            f"The target process {target_process} is not in the capture; "
            "the busiest process was analysed instead."
        )
    real = {a: n for a, n in frames_per_app.items() if a.lower() not in NEVER_THE_GAME}
    pool = real or dict(frames_per_app)
    if not real:
        notes.append(
            "Only Windows' own processes, the console or game launchers were captured - "
            "no game was presenting."
        )
    gpu = gpu_ms_per_app or Counter()
    if any(gpu[a] > 0 for a in pool):
        return max(pool, key=lambda a: (gpu[a], pool[a]))
    return max(pool, key=lambda a: pool[a])


def _elapsed_seconds(
    frame_times_ms: list[float], times: list[float | None]
) -> tuple[list[float], float | None]:
    """When each frame was presented, in seconds from the first frame, and
    the first frame's own timestamp in seconds (None when not known).

    A frame's time is the moment it was presented, so its frame time is the
    gap that ends there. The timestamp column is used only when it is
    complete, increasing, and agrees with the frame times (as seconds or as
    milliseconds). Otherwise the frame times are summed, which is always
    self-consistent.
    """
    total_s = sum(frame_times_ms) / 1000.0
    n = len(frame_times_ms)
    if n >= 2 and all(t is not None for t in times):
        ts = [t for t in times if t is not None]
        span = ts[-1] - ts[0]
        monotonic = all(b >= a for a, b in zip(ts, ts[1:], strict=False))
        if monotonic and span > 0:
            expected = total_s - frame_times_ms[0] / 1000.0
            for scale in (1.0, 0.001):  # column in seconds, or in milliseconds
                if expected > 0 and abs(span * scale - expected) <= 0.2 * expected + 0.05:
                    start = ts[0]
                    return [(t - start) * scale for t in ts], start * scale
    elapsed: list[float] = []
    running = 0.0
    for i, ft in enumerate(frame_times_ms):
        if i:
            running += ft / 1000.0
        elapsed.append(running)
    return elapsed, None


# --------------------------------------------------------------------- stats


def percentile(sorted_values: list[float], pct: float) -> float:
    """Percentile with linear interpolation. ``sorted_values`` must be sorted."""
    if not sorted_values:
        raise ValueError("percentile of an empty list")
    if len(sorted_values) == 1:
        return sorted_values[0]
    position = (len(sorted_values) - 1) * (pct / 100.0)
    low = int(position)
    high = min(low + 1, len(sorted_values) - 1)
    fraction = position - low
    return sorted_values[low] + (sorted_values[high] - sorted_values[low]) * fraction


# A hitch is put down to one side when that side was busy for at least this
# share of the frame's time (PresentMon's MsCPUBusy / MsGPUBusy).
HITCH_SIDE_SHARE = 0.8


def hitch_sides(
    frame_times_ms: list[float],
    hitch_idx: list[int],
    cpu_busy_ms: list[float] | None,
    gpu_busy_ms: list[float] | None,
) -> tuple[int, int, int] | None:
    """Count hitches by where the time went: (CPU side, GPU side, other).

    CPU side: the game's own CPU work for the frame took most of it (the
    graphics card sat waiting). GPU side: the graphics card was busy for most
    of it. Other: neither was, so the frame waited on something else (vsync,
    the present queue, Windows). None when either busy column is missing, as
    in older PresentMon files: then nothing can be said.
    """
    n = len(frame_times_ms)
    if cpu_busy_ms is None or gpu_busy_ms is None:
        return None
    if len(cpu_busy_ms) != n or len(gpu_busy_ms) != n:
        return None
    cpu = gpu = other = 0
    for i in hitch_idx:
        ft = frame_times_ms[i]
        cpu_share = cpu_busy_ms[i] / ft if ft > 0 else 0.0
        gpu_share = gpu_busy_ms[i] / ft if ft > 0 else 0.0
        if max(cpu_share, gpu_share) < HITCH_SIDE_SHARE:
            other += 1
        elif cpu_share >= gpu_share:
            cpu += 1
        else:
            gpu += 1
    return cpu, gpu, other


def find_spikes(frame_times_ms: list[float], thresholds: Thresholds) -> list[int]:
    """Indexes of frames that are spikes.

    A frame is a spike when it took more than ``spike_ratio`` times the median
    of the previous ``spike_window_frames`` frames and at least
    ``spike_min_extra_ms`` longer than that median. Comparing with the recent
    median (not the whole run) means a slow scene is not a spike, but a single
    long frame in a smooth scene is.

    A spike is left out of the window, so one long frame does not hide the
    next. But when ``LEVEL_SHIFT_FRAMES`` frames in a row are all "spikes",
    the game has simply become slower (a new scene, a throttling CPU): the
    first of them is kept as the spike and the window restarts at the new
    level. A burst of long frames therefore counts as one stutter event.
    """
    window = thresholds.spike_window_frames
    warmup = min(window, 10)
    spikes: list[int] = []
    recent: deque[float] = deque()  # the window, in arrival order
    ordered: list[float] = []  # the same frames, kept sorted for the median
    streak = 0  # consecutive spikes so far

    def push(value: float) -> None:
        recent.append(value)
        insort(ordered, value)
        if len(recent) > window:
            del ordered[bisect_left(ordered, recent.popleft())]

    for i, ft in enumerate(frame_times_ms):
        size = len(recent)
        is_spike = False
        if size >= warmup:
            middle = size // 2
            median = ordered[middle] if size % 2 else (ordered[middle - 1] + ordered[middle]) / 2
            is_spike = (
                ft > median * thresholds.spike_ratio
                and ft - median >= thresholds.spike_min_extra_ms
            )
        if not is_spike:
            streak = 0
            push(ft)
            continue
        streak += 1
        spikes.append(i)
        if streak >= LEVEL_SHIFT_FRAMES:
            # Not spikes after all, apart from the first: a new, slower level.
            del spikes[-(streak - 1) :]
            recent.clear()
            ordered.clear()
            for value in frame_times_ms[i - streak + 1 : i + 1]:
                push(value)
            streak = 0
    return spikes


@dataclass
class FrameStats:
    application: str
    frames: int
    duration_s: float
    avg_fps: float
    median_fps: float
    fps_1pct_low: float  # average FPS of the slowest 1% of frames
    fps_01pct_low: float  # average FPS of the slowest 0.1% of frames
    fps_p1: float  # FPS at the 99th-percentile frame time
    frame_time_avg_ms: float
    frame_time_median_ms: float
    frame_time_p95_ms: float
    frame_time_p99_ms: float
    frame_time_max_ms: float
    spike_count: int
    spikes_per_min: float
    hitch_count: int  # spikes of at least Thresholds.hitch_ms
    low_ratio: float  # fps_1pct_low / avg_fps; 1.0 is perfectly even
    dropped_frames: int | None
    gpu_busy_share: float | None  # share of frame time the GPU was working
    cpu_busy_share: float | None
    enough_frames: bool  # False = too short to trust the percentiles
    # Frames longer than Thresholds.long_gap_ms. Every number above leaves them out.
    long_gap_count: int = 0
    long_gap_total_s: float = 0.0
    long_gap_longest_ms: float = 0.0
    # When each long gap ended (its frame was presented), from the first frame.
    long_gap_at_s: list[float] = field(default_factory=list)
    long_gap_ms_list: list[float] = field(default_factory=list)
    frames_end_s: float = 0.0  # when the last frame was presented, from the first frame
    # Hitches by where the time went (see hitch_sides); None without the
    # MsCPUBusy / MsGPUBusy columns.
    hitches_cpu_side: int | None = None
    hitches_gpu_side: int | None = None
    hitches_other: int | None = None

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {}
        for key, value in self.__dict__.items():
            out[key] = round(value, 3) if isinstance(value, float) else value
        return out


def _low_average_fps(sorted_desc: list[float], share: float) -> float:
    """Average FPS over the slowest ``share`` of frames (at least one frame)."""
    count = max(1, int(len(sorted_desc) * share))
    slowest = sorted_desc[:count]
    return 1000.0 * len(slowest) / sum(slowest)


def compute_frame_stats(data: FrameData, thresholds: Thresholds | None = None) -> FrameStats:
    thresholds = thresholds or Thresholds()
    all_ft = data.frame_times_ms
    long_idx = [i for i, v in enumerate(all_ft) if v > thresholds.long_gap_ms]
    if len(long_idx) == len(all_ft):
        long_idx = []  # nothing but long frames: nothing left to judge, so keep them all
    if long_idx:
        skip = set(long_idx)
        keep = [i for i in range(len(all_ft)) if i not in skip]

        def pick(values: list[float] | None) -> list[float] | None:
            return None if values is None else [values[i] for i in keep if i < len(values)]

        ft = [all_ft[i] for i in keep]
        gpu_busy, cpu_busy = pick(data.gpu_busy_ms), pick(data.cpu_busy_ms)
    else:
        ft, gpu_busy, cpu_busy = all_ft, data.gpu_busy_ms, data.cpu_busy_ms
    n = len(ft)
    total_ms = sum(ft)
    ordered = sorted(ft)
    descending = ordered[::-1]
    spikes = find_spikes(ft, thresholds)
    hitch_idx = [i for i in spikes if ft[i] >= thresholds.hitch_ms]
    hitches = len(hitch_idx)
    sides = hitch_sides(ft, hitch_idx, cpu_busy, gpu_busy)
    duration_s = total_ms / 1000.0
    avg_fps = 1000.0 * n / total_ms
    median = percentile(ordered, 50)
    low_1 = _low_average_fps(descending, 0.01)

    def share(busy: list[float] | None) -> float | None:
        if not busy or total_ms <= 0:
            return None
        return min(1.0, sum(busy) / total_ms)

    return FrameStats(
        application=data.application,
        frames=n,
        duration_s=duration_s,
        avg_fps=avg_fps,
        median_fps=1000.0 / median,
        fps_1pct_low=low_1,
        fps_01pct_low=_low_average_fps(descending, 0.001),
        fps_p1=1000.0 / percentile(ordered, 99),
        frame_time_avg_ms=total_ms / n,
        frame_time_median_ms=median,
        frame_time_p95_ms=percentile(ordered, 95),
        frame_time_p99_ms=percentile(ordered, 99),
        frame_time_max_ms=ordered[-1],
        spike_count=len(spikes),
        spikes_per_min=len(spikes) / (duration_s / 60.0) if duration_s > 0 else 0.0,
        hitch_count=hitches,
        low_ratio=low_1 / avg_fps if avg_fps > 0 else 0.0,
        dropped_frames=data.dropped_frames,
        gpu_busy_share=share(gpu_busy),
        cpu_busy_share=share(cpu_busy),
        enough_frames=n >= thresholds.min_frames_for_stats,
        long_gap_count=len(long_idx),
        long_gap_total_s=sum(all_ft[i] for i in long_idx) / 1000.0,
        long_gap_longest_ms=max((all_ft[i] for i in long_idx), default=0.0),
        long_gap_at_s=[data.elapsed_s[i] for i in long_idx if i < len(data.elapsed_s)],
        long_gap_ms_list=[all_ft[i] for i in long_idx],
        frames_end_s=data.elapsed_s[-1] if data.elapsed_s else 0.0,
        hitches_cpu_side=sides[0] if sides else None,
        hitches_gpu_side=sides[1] if sides else None,
        hitches_other=sides[2] if sides else None,
    )
