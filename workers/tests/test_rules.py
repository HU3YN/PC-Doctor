"""Each rule: fires on its fault, stays quiet just under the line, and says
"no data" (None) instead of guessing when its input is missing."""

from __future__ import annotations

import pytest

from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.rules import (
    all_rules,
    events,
    performance,
    run_rules,
    storage,
    system,
    thermal,
)

from .conftest import event, make_frames, make_run, make_sensors

T = Thresholds()
GB = 1024**3
WHEA = "Microsoft-Windows-WHEA-Logger"
KP = "Microsoft-Windows-Kernel-Power"
WER = "Microsoft-Windows-WER-SystemErrorReporting"


def one(findings):
    assert findings is not None and len(findings) == 1, findings
    return findings[0]


# ------------------------------------------------------------ the registry


def test_rule_codes_are_unique_and_namespaced():
    rules = all_rules()
    codes = [r.code for r in rules]
    assert len(codes) == len(set(codes)) >= 32
    assert all("." in code for code in codes)
    from pcdoctor_analysis.model import CATEGORIES

    assert all(r.category in CATEGORIES for r in rules)


def test_counts_read_naturally():
    from pcdoctor_analysis.rules import tidy_plurals

    assert tidy_plurals("3 blue screen(s): 0x124") == "3 blue screens: 0x124"
    assert tidy_plurals("1 blue screen(s) and 2 other code(s)") == "1 blue screen and 2 other codes"
    assert (
        tidy_plurals("stopped responding 1 time(s) (3 event(s))")
        == "stopped responding 1 time (3 events)"
    )
    assert tidy_plurals("2 crash(es) where Windows") == "2 crashes where Windows"
    assert tidy_plurals("nothing to change (s)") == "nothing to change (s)"
    findings, _, _ = run_rules(make_run(events=[event(KP, 86), event(KP, 41, BugcheckCode=0)]))
    assert [f.title for f in findings] == [
        "Windows shut down for overheating 1 time",  # critical, so first
        "1 unexpected shutdown with no stop code",
    ]


def test_an_empty_run_checks_nothing_and_finds_nothing():
    findings, checks, errors = run_rules(make_run())
    assert findings == [] and errors == []
    assert {c.status for c in checks} == {"no_data"}


def test_a_broken_rule_does_not_stop_the_others(monkeypatch):
    from pcdoctor_analysis import rules as registry

    registry.all_rules()
    broken = registry._REGISTRY["thermal.cpu_hot"]

    def explode(run, t):
        raise RuntimeError("boom")

    monkeypatch.setitem(
        registry._REGISTRY,
        "thermal.cpu_hot",
        registry.Rule(**{**broken.__dict__, "function": explode}),
    )
    run = make_run(events=[event(KP, 86)])
    findings, checks, errors = run_rules(run)
    assert [f.code for f in findings] == ["thermal.shutdown"]
    assert any("boom" in e for e in errors)
    assert next(c for c in checks if c.code == "thermal.cpu_hot").status == "error"


def test_findings_are_sorted_worst_first_and_causes_before_symptoms():
    run = make_run(
        events=[event(KP, 86)],
        frames=make_frames(([10.0] * 100 + [200.0]) * 20),
        sensors=make_sensors(cpu_temp_c=[92.0] * 30, gpu_load_pct=[99.0] * 30),
    )
    codes = [f.code for f in run_rules(run)[0]]
    assert codes == [
        "thermal.shutdown",
        "thermal.cpu_hot",
        "performance.stutter",
        "performance.gpu_limited",
    ]


# ------------------------------------------------------------- performance


def test_stutter_needs_a_capture_long_enough_to_judge():
    assert performance.stutter(make_run(), T) is None
    assert performance.stutter(make_run(frames=make_frames([10.0] * 50)), T) is None


def test_stutter_quiet_on_smooth_frames_and_fires_on_spikes():
    assert performance.stutter(make_run(frames=make_frames([10.0] * 3000)), T) == []
    finding = one(
        performance.stutter(make_run(frames=make_frames(([10.0] * 150 + [120.0]) * 20)), T)
    )
    assert finding.severity is Severity.WARNING
    assert finding.evidence["spike_count"] == 20
    assert finding.evidence["hitch_count"] == 20


def test_stutter_fires_on_poor_lows_even_without_isolated_spikes():
    # A second of 100 FPS then a slow patch at 25 FPS, repeated: no single-frame spikes.
    frames = ([10.0] * 100 + [40.0] * 12) * 30
    finding = one(performance.stutter(make_run(frames=make_frames(frames)), T))
    assert finding.evidence["fps_1pct_low"] < 0.45 * finding.evidence["avg_fps"]


# One burst of hitches, then smooth play (rules 2026.12.2): the owner's GTA V
# golf run at 180 FPS had 8 hitches between 0:21 and 0:53 as the round loaded,
# after a menu at about 60 FPS, then four smooth minutes; labelled smooth.
MENU = [16.7] * 900  # 15 s of a menu or loading screen at 60 FPS
PLAY = 5.5  # 180 FPS


def _play(seconds: float) -> list[float]:
    return [PLAY] * int(seconds * 1000 / PLAY)


def _burst(hitches: int = 8, every_s: float = 3.0) -> list[float]:
    out: list[float] = []
    for _ in range(hitches):
        out += _play(every_s) + [200.0]
    return out


def test_one_burst_then_smooth_play_is_a_note_not_stutter():
    run = make_run(frames=make_frames(MENU + _play(5) + _burst() + _play(240)))
    stats = performance.compute_frame_stats(run.frames, T)
    assert performance._stutters(stats, T)  # by the whole-run numbers it would be stutter
    assert performance.stutter(run, T) == []
    burst = performance.one_burst(run, T)
    assert burst is not None and burst.hitches == 8 and burst.worst_ms == 200.0
    note = performance.burst_note(run, T)
    assert note is not None
    assert note.startswith("One burst of 8 hitches of 100 ms or more between 0:23 and 0:46")
    assert "4.0 minutes with none" in note


def test_a_burst_in_the_middle_counts_too():
    run = make_run(frames=make_frames(_play(120) + _burst(5, 0.2) + _play(150)))
    assert performance.one_burst(run, T) is not None
    assert performance.stutter(run, T) == []
    # Not stutter by the numbers anyway, so no note (code review, 2026-12-08).
    assert performance.burst_note(run, T) is None


def test_one_ordinary_hitch_gets_no_note():
    run = make_run(frames=make_frames(_play(80) + [300.0] + _play(220)))
    assert performance.stutter(run, T) == []
    assert performance.burst_note(run, T) is None


def test_a_pause_between_two_hitches_is_not_time_apart():
    # Code review, 2026-12-08: a hitch, 5 s of play, a 70 s pause (one long
    # frame, left out), 5 s of play, a hitch: 10 s apart in play, not 80.
    frames = _play(150) + [300.0] + _play(5) + [70_000.0] + _play(5) + [300.0] + _play(150)
    run = make_run(frames=make_frames(frames))
    assert performance.hitches_apart(run, T) is None


@pytest.mark.parametrize(
    "frames",
    [
        # hitches spread over more than a minute
        MENU + _burst(4, 3.0) + _play(70) + _burst(4, 3.0) + _play(240),
        # not two minutes of play after the burst
        MENU + _burst() + _play(90),
        # the play after the burst stutters on its own (spikes under 100 ms)
        MENU + _burst() + ([PLAY] * 150 + [40.0]) * 300,
        # a hitch before the burst, more than a minute earlier
        _play(5) + [200.0] + _play(80) + _burst() + _play(240),
    ],
    ids=["spread", "short-after", "stutter-after", "hitch-before"],
)
def test_not_one_burst_still_reported_as_stutter(frames):
    run = make_run(frames=make_frames(frames))
    assert performance.one_burst(run, T) is None
    if performance._stutters(performance.compute_frame_stats(run.frames, T), T):
        assert one(performance.stutter(run, T)).code == "performance.stutter"
    assert performance.burst_note(run, T) is None


def test_hitches_at_separate_times_are_stutter_however_few():
    # The owner's eleventh run (2026-12-08): two hitches of about 300 ms, two
    # minutes apart, at 180 FPS otherwise; labelled stutter ("it was noticeable").
    frames = _play(80) + [300.0] + _play(120) + [292.0] + _play(100)
    run = make_run(frames=make_frames(frames))
    assert not performance._stutters(performance.compute_frame_stats(run.frames, T), T)
    assert performance.hitches_apart(run, T) is not None
    finding = one(performance.stutter(run, T))
    assert "came at separate times (1:20 and 3:21)" in finding.summary
    assert finding.evidence["hitches_apart_count"] == 2
    assert len(finding.evidence["hitches_apart_at_s"]) == 2
    assert performance.burst_note(run, T) is None
    assert performance.long_gap_note(run, T) is None


def test_hitch_times_in_the_evidence_are_capped():
    frames: list[float] = []
    for _ in range(60):
        frames += _play(10) + [300.0]
    finding = one(performance.stutter(make_run(frames=make_frames(frames)), T))
    assert finding.evidence["hitches_apart_count"] == 60
    assert len(finding.evidence["hitches_apart_at_s"]) == 20


def test_one_hitch_alone_or_hitches_within_a_minute_are_not_apart():
    one_hitch = make_run(frames=make_frames(_play(80) + [300.0] + _play(220)))
    assert performance.hitches_apart(one_hitch, T) is None
    assert performance.stutter(one_hitch, T) == []
    close = make_run(frames=make_frames(_play(80) + [300.0] + _play(50) + [300.0] + _play(200)))
    assert performance.hitches_apart(close, T) is None
    assert performance.stutter(close, T) == []


def test_no_burst_note_without_hitches_or_frames():
    assert performance.burst_note(make_run(), T) is None
    assert performance.burst_note(make_run(frames=make_frames(_play(300))), T) is None


def test_gpu_limited_from_sensors_and_from_presentmon():
    assert performance.gpu_limited(make_run(), T) is None
    assert (
        performance.gpu_limited(make_run(sensors=make_sensors(gpu_load_pct=[80.0] * 20)), T) == []
    )
    by_sensor = one(
        performance.gpu_limited(make_run(sensors=make_sensors(gpu_load_pct=[98.0] * 20)), T)
    )
    assert by_sensor.severity is Severity.INFO
    frames = make_frames([10.0] * 400, gpu_busy_ms=[9.8] * 400)
    assert (
        one(performance.gpu_limited(make_run(frames=frames), T)).code == "performance.gpu_limited"
    )


def test_gpu_limited_does_not_say_more_ram_is_useless_next_to_a_ram_finding():
    # One stick: the single-channel warning says to add a second one, so the
    # GPU-limited note must not say more RAM will not help.
    busy = make_sensors(gpu_load_pct=[98.0] * 20)
    lone = make_run(specs=specs([module()]), sensors=busy)
    assert one(system.single_channel(lone, T)).severity is Severity.WARNING
    note = one(performance.gpu_limited(lone, T))
    assert not any("more RAM" in c for c in note.next_checks)
    assert any("RAM finding" in c for c in note.next_checks)
    slow = make_run(specs=specs([module(configured=2133)] * 2), sensors=busy)
    assert not any("more RAM" in c for c in one(performance.gpu_limited(slow, T)).next_checks)
    pair = make_run(specs=specs([module(), module()]), sensors=busy)
    assert any("more RAM" in c for c in one(performance.gpu_limited(pair, T)).next_checks)


def test_performance_steps_do_not_say_xmp_on_when_memory_errors_say_off():
    failed = [event("Microsoft-Windows-MemoryDiagnostics-Results", 1202)]
    frames = make_frames(([10.0] * 150 + [120.0]) * 20)
    for found in (failed, []):
        steps = one(performance.stutter(make_run(frames=frames, events=found), T)).next_checks
        assert any("XMP/EXPO on" in c for c in steps) is not bool(found), steps
    waiting = make_sensors(gpu_load_pct=[60.0] * 20, cpu_core_max_load_pct=[97.0] * 20)
    calm = one(performance.cpu_limited(make_run(sensors=waiting, events=[]), T))
    assert calm.next_checks[0].startswith("Check RAM first: turn on XMP/EXPO")
    errors = one(performance.cpu_limited(make_run(sensors=waiting, events=failed), T))
    assert "once the memory errors or crashes this run found are fixed" in errors.next_checks[0]


def test_cpu_limited_needs_a_waiting_gpu_and_a_busy_core():
    quiet = make_sensors(gpu_load_pct=[60.0] * 20, cpu_core_max_load_pct=[50.0] * 20)
    assert performance.cpu_limited(make_run(sensors=quiet), T) == []
    busy = make_sensors(gpu_load_pct=[60.0] * 20, cpu_core_max_load_pct=[97.0] * 20)
    assert one(performance.cpu_limited(make_run(sensors=busy), T)).severity is Severity.INFO
    gpu_bound = make_sensors(gpu_load_pct=[98.0] * 20, cpu_core_max_load_pct=[97.0] * 20)
    assert performance.cpu_limited(make_run(sensors=gpu_bound), T) == []
    assert (
        performance.cpu_limited(make_run(sensors=make_sensors(gpu_load_pct=[60.0] * 20)), T) is None
    )


# ----------------------------------------------------------------- thermal


@pytest.mark.parametrize(
    "temps, expected",
    [
        ([70.0] * 60, None),
        ([70.0] * 59 + [89.9], None),
        # A single 1-second peak used to warn (91 °C) or be critical (100 °C).
        # Since review 2026-12-15 the lines are judged on the level held for
        # 10 seconds, and a short peak is only a note (reviewer probe A: an
        # i9-13900K at 72 °C with one sample at 100 °C).
        ([70.0] * 59 + [91.0], Severity.INFO),
        ([70.0] * 59 + [100.0], Severity.INFO),
        ([70.0] * 40 + [92.0] * 12 + [70.0] * 8, Severity.WARNING),  # held 12 s
        ([86.0] * 20 + [70.0] * 40, Severity.WARNING),  # sustained: a third of the run hot
        ([86.0] * 10 + [70.0] * 50, None),  # hot for only a sixth of the run
        ([70.0] * 40 + [100.0] * 12 + [70.0] * 8, Severity.CRITICAL),  # held at the limit
    ],
)
def test_cpu_hot_thresholds(temps, expected):
    findings = thermal.cpu_hot(make_run(sensors=make_sensors(cpu_temp_c=temps)), T)
    if expected is None:
        assert findings == []
    else:
        assert one(findings).severity is expected


def test_cpu_hot_one_second_spike_is_a_note_without_shutdown_talk():
    temps = [72.0] * 60 + [100.0] + [72.0] * 59
    finding = one(thermal.cpu_hot(make_run(sensors=make_sensors(cpu_temp_c=temps)), T))
    assert finding.severity is Severity.INFO
    assert finding.evidence["cpu_temp_max_c"] == 100.0
    assert finding.evidence["cpu_temp_held_c"] == 72.0
    assert "shut" not in finding.summary
    assert finding.next_checks[0].startswith("Nothing to do now")


def test_cpu_hot_short_peaks_with_throttling_do_not_say_nothing_to_do():
    # Isolated 1-second peaks of 95 C, each with the clock down: the
    # throttling rule warns and says to check the cooling, so the peak note
    # in the same run must not say "nothing to do" and "not a cooling fault"
    # without pointing at it.
    temps = [70.0] * 300
    clocks = [4400.0 + (i % 20) * 10 for i in range(300)]
    for i in range(20, 300, 45):
        temps[i], clocks[i] = 95.0, 3500.0
    run = make_run(
        sensors=make_sensors(cpu_temp_c=temps, cpu_clock_mhz=clocks, cpu_load_pct=[100.0] * 300)
    )
    assert one(thermal.cpu_throttling(run, T)).severity is Severity.WARNING
    note = one(thermal.cpu_hot(run, T))
    assert note.severity is Severity.INFO
    assert not any("Nothing to do" in check for check in note.next_checks)
    assert "throttling" in note.summary


def test_cpu_hot_and_throttling_below_the_limit_is_a_warning_that_says_so():
    # 95 C and slowing down: a warning, not critical (many CPUs run in the 90s
    # and pull their boost back there by design; the throttling finding
    # reports the drop). Critical needs the 100 C limit held.
    sensors = make_sensors(
        cpu_temp_c=[80.0] * 20 + [95.0] * 20,
        cpu_clock_mhz=[4800.0 + i % 3 for i in range(20)] + [3600.0 + i % 3 for i in range(20)],
        cpu_load_pct=[90.0] * 40,
    )
    finding = one(thermal.cpu_hot(make_run(sensors=sensors), T))
    assert finding.severity is Severity.WARNING
    assert "throttling check also saw" in finding.summary and "shut" not in finding.summary
    at_limit = make_sensors(cpu_temp_c=[80.0] * 20 + [100.0] * 20, cpu_load_pct=[90.0] * 40)
    limit = one(thermal.cpu_hot(make_run(sensors=at_limit), T))
    assert limit.severity is Severity.CRITICAL and "slows itself down" in limit.summary
    # The same heat with the clock holding: a warning.
    holds = make_sensors(
        cpu_temp_c=[80.0] * 20 + [95.0] * 20,
        cpu_clock_mhz=[4800.0 + i % 3 for i in range(40)],
        cpu_load_pct=[90.0] * 40,
    )
    assert one(thermal.cpu_hot(make_run(sensors=holds), T)).severity is Severity.WARNING


def test_cpu_hot_without_a_temperature_sensor_is_no_data():
    assert thermal.cpu_hot(make_run(sensors=make_sensors(gpu_temp_c=[60.0] * 5)), T) is None


def test_cpu_throttling_compares_clock_when_hot_and_cool_under_load():
    sensors = make_sensors(
        cpu_temp_c=[70.0] * 20 + [95.0] * 20,
        cpu_clock_mhz=[4800.0] * 20 + [3400.0] * 20,
        cpu_load_pct=[90.0] * 40,
    )
    finding = one(thermal.cpu_throttling(make_run(sensors=sensors), T))
    assert finding.evidence["drop"] == pytest.approx(1 - 3400 / 4800, abs=1e-3)


def test_cpu_clock_dropping_at_idle_is_not_throttling():
    sensors = make_sensors(
        cpu_temp_c=[70.0] * 20 + [95.0] * 20,
        cpu_clock_mhz=[4800.0] * 20 + [3400.0] * 20,
        cpu_load_pct=[90.0] * 20 + [5.0] * 20,  # the "hot" half is idle
    )
    assert thermal.cpu_throttling(make_run(sensors=sensors), T) == []


def test_cpu_throttling_quiet_when_clock_holds_or_never_hot():
    # A clock that never moves used to "pass". It is not checked any more
    # (review 2026-12-15): on Ryzen that flat value is a P-state label from
    # LibreHardwareMonitor, not the real clock, so a flat line proves nothing.
    steady = make_sensors(cpu_temp_c=[70.0] * 20 + [95.0] * 20, cpu_clock_mhz=[4800.0] * 40)
    assert thermal.cpu_throttling(make_run(sensors=steady), T) is None
    holds = make_sensors(
        cpu_temp_c=[70.0] * 20 + [95.0] * 20,
        cpu_clock_mhz=[4800.0 + (i % 7) * 10 for i in range(40)],
    )
    assert thermal.cpu_throttling(make_run(sensors=holds), T) == []
    cool = make_sensors(cpu_temp_c=[60.0] * 40, cpu_clock_mhz=[4800.0] * 20 + [3000.0] * 20)
    assert thermal.cpu_throttling(make_run(sensors=cool), T) == []
    assert thermal.cpu_throttling(make_run(sensors=make_sensors(cpu_temp_c=[95.0] * 40)), T) is None


def test_cpu_throttling_ignores_a_flat_ryzen_clock_and_uses_the_counter():
    # Reviewer probe C: a Ryzen 9800X3D where LibreHardwareMonitor's
    # "Cores (Average)" reads 5225 MHz all run while the Windows performance
    # counter falls from 110% to 78% once the CPU is hot.
    temps = [80.0] * 60 + [94.0] * 60
    sensors = make_sensors(
        cpu_temp_c=temps,
        cpu_clock_mhz=[5225.0] * 120,
        cpu_perf_pct=[110.0] * 60 + [78.0] * 60,
        cpu_load_pct=[90.0] * 120,
    )
    finding = one(thermal.cpu_throttling(make_run(sensors=sensors), T))
    assert finding.evidence["clock_unit"] == "% of rated speed"
    # The same flat clock with no counter: not checked, never "passed".
    flat_only = make_sensors(
        cpu_temp_c=temps, cpu_clock_mhz=[5225.0] * 120, cpu_load_pct=[90.0] * 120
    )
    assert thermal.cpu_throttling(make_run(sensors=flat_only), T) is None


def test_cpu_throttling_works_from_windows_counters_alone():
    sensors = make_sensors(
        cpu_temp_c=[70.0] * 20 + [95.0] * 20, cpu_perf_pct=[120.0] * 20 + [80.0] * 20
    )
    assert one(thermal.cpu_throttling(make_run(sensors=sensors), T)).evidence["clock_unit"] != "MHz"


def test_gpu_hot_core_and_hot_spot():
    assert thermal.gpu_hot(make_run(sensors=make_sensors(gpu_temp_c=[80.0] * 10)), T) == []
    assert (
        one(thermal.gpu_hot(make_run(sensors=make_sensors(gpu_temp_c=[88.0] * 10)), T)).severity
        is Severity.WARNING
    )
    assert (
        one(thermal.gpu_hot(make_run(sensors=make_sensors(gpu_temp_c=[96.0] * 10)), T)).severity
        is Severity.CRITICAL
    )
    spot = make_sensors(gpu_temp_c=[75.0] * 10, gpu_hotspot_c=[104.0] * 10)
    assert one(thermal.gpu_hot(make_run(sensors=spot), T)).evidence["gpu_hotspot_max_c"] == 104.0


def gpu_specs(*names):
    return {"gpu": [{"name": n} for n in names]}


def test_gpu_hot_title_names_the_reading_that_tripped_it():
    # Before review 2026-12-15 a hot spot of 112 °C made a critical finding
    # titled with the 80 °C core temperature.
    spot = make_sensors(gpu_temp_c=[80.0] * 20, gpu_hotspot_c=[112.0] * 20)
    finding = one(thermal.gpu_hot(make_run(sensors=spot), T))
    assert finding.severity is Severity.CRITICAL
    assert finding.title == "GPU running hot: hot spot peak 112 °C"


def test_gpu_hot_spot_on_radeon_uses_amds_line():
    # Reviewer probe D2: an RX 6800 XT, hot spot 102 °C, core 78 °C: normal.
    run = make_run(
        specs=gpu_specs("AMD Radeon RX 6800 XT"),
        sensors=make_sensors(gpu_temp_c=[78.0] * 20, gpu_hotspot_c=[102.0] * 20),
    )
    assert thermal.gpu_hot(run, T) == []
    # Over 110 °C with a cool-ish core and no throttling: a warning.
    over = make_run(
        specs=gpu_specs("AMD Radeon RX 7900 XTX"),
        sensors=make_sensors(gpu_temp_c=[86.0] * 20, gpu_hotspot_c=[111.0] * 20),
    )
    finding = one(thermal.gpu_hot(over, T))
    assert finding.severity is Severity.WARNING and "110 °C" in finding.summary
    # Over 110 °C with a hot core: critical.
    hot = make_run(
        specs=gpu_specs("AMD Radeon RX 7900 XTX"),
        sensors=make_sensors(gpu_temp_c=[90.0] * 20, gpu_hotspot_c=[112.0] * 20),
    )
    assert one(thermal.gpu_hot(hot, T)).severity is Severity.CRITICAL
    # A Ryzen's built-in Radeon next to an NVIDIA card: the NVIDIA lines apply.
    nvidia = make_run(
        specs=gpu_specs("NVIDIA GeForce RTX 5080", "AMD Radeon(TM) Graphics"),
        sensors=make_sensors(gpu_temp_c=[78.0] * 20, gpu_hotspot_c=[102.0] * 20),
    )
    assert one(thermal.gpu_hot(nvidia, T)).severity is Severity.WARNING
    # An Intel CPU's built-in graphics next to a Radeon card: AMD's line.
    intel = make_run(
        specs=gpu_specs("Intel(R) UHD Graphics 770", "AMD Radeon RX 7800 XT"),
        sensors=make_sensors(gpu_temp_c=[78.0] * 20, gpu_hotspot_c=[102.0] * 20),
    )
    assert thermal.gpu_hot(intel, T) == []


def test_gpu_hot_spot_far_above_the_core_warns_on_any_card():
    # Reviewer probe D: RX 7900 XTX, hot spot 110 °C, core 80 °C. Within AMD's
    # range, but 30 °C above the core is a paste or mounting sign.
    run = make_run(
        specs=gpu_specs("AMD Radeon RX 7900 XTX"),
        sensors=make_sensors(gpu_temp_c=[80.0] * 20, gpu_hotspot_c=[110.0] * 20),
    )
    finding = one(thermal.gpu_hot(run, T))
    assert finding.severity is Severity.WARNING
    assert finding.title == "GPU hot spot runs 30 °C above the core temperature"
    assert finding.evidence["hotspot_above_core_c"] == 30.0
    # A one-sample jump in the gap does not count.
    blip = make_sensors(gpu_temp_c=[70.0] * 20, gpu_hotspot_c=[82.0] * 10 + [99.0] + [82.0] * 9)
    assert thermal.gpu_hot(make_run(sensors=blip), T) == []


def test_gpu_throttling():
    sensors = make_sensors(
        gpu_temp_c=[70.0] * 20 + [86.0] * 20,
        gpu_clock_mhz=[1900.0] * 20 + [1500.0] * 20,
        gpu_load_pct=[99.0] * 40,
    )
    assert one(thermal.gpu_throttling(make_run(sensors=sensors), T)).severity is Severity.WARNING


def test_thermal_shutdown_event():
    assert thermal.thermal_shutdown(make_run(), T) is None
    assert thermal.thermal_shutdown(make_run(events=[]), T) == []
    finding = one(thermal.thermal_shutdown(make_run(events=[event(KP, 86)]), T))
    assert finding.severity is Severity.CRITICAL and finding.error_codes == ["Kernel-Power-86"]


# ------------------------------------------------------------------ events

FATAL_CPU = "A fatal hardware error has occurred.\n\nReported by component: Processor Core\nError Source: Machine Check Exception\nError Type: Cache Hierarchy Error\nProcessor APIC ID: 4"
CORRECTED_PCI = "A corrected hardware error has occurred.\n\nComponent: PCI Express Root Port\nError Source: Advanced Error Reporting (PCI Express)\n\nBus:Device:Function: 0x0:0x1:0x1"
CORRECTED_MEM = "A corrected hardware error has occurred.\n\nComponent: Memory\nError Source: Corrected Machine Check"


def test_whea_fatal_names_the_component_and_points_at_the_cpu():
    run = make_run(events=[event(WHEA, 18, FATAL_CPU), event(WHEA, 18, FATAL_CPU)])
    finding = one(events.whea_fatal(run, T))
    assert finding.severity is Severity.CRITICAL
    assert finding.category == "cpu"
    assert finding.evidence["components"] == {"Processor Core": 2}
    assert finding.evidence["error_types"] == {"Cache Hierarchy Error": 2}
    assert finding.error_codes == ["WHEA-18"]
    assert events.whea_corrected(run, T) == []


def test_whea_corrected_is_a_warning_and_follows_the_component():
    pci = one(
        events.whea_corrected(make_run(events=[event(WHEA, 17, CORRECTED_PCI, "Warning")] * 3), T)
    )
    assert pci.severity is Severity.WARNING and pci.category == "motherboard"
    mem = one(
        events.whea_corrected(make_run(events=[event(WHEA, 47, CORRECTED_MEM, "Warning")]), T)
    )
    assert mem.category == "memory"
    assert events.whea_fatal(make_run(events=[event(WHEA, 47, CORRECTED_MEM, "Warning")]), T) == []


def test_whea_corrected_on_pcie_only_is_worded_gently():
    # Corrected PCIe errors also show up on healthy PCs (often with PCIe power
    # saving on): the text no longer says healthy hardware never makes them,
    # and suggests turning power saving off. The severity is unchanged.
    pci = one(
        events.whea_corrected(make_run(events=[event(WHEA, 17, CORRECTED_PCI, "Warning")] * 3), T)
    )
    assert pci.severity is Severity.WARNING and pci.evidence["pcie_only"] is True
    assert "healthy hardware does not" not in pci.summary
    assert "usually harmless" in pci.summary
    assert "Link State Power Management" in pci.next_checks[-1]
    mixed = [event(WHEA, 17, CORRECTED_PCI, "Warning"), event(WHEA, 47, CORRECTED_MEM, "Warning")]
    both = one(events.whea_corrected(make_run(events=mixed), T))
    assert both.evidence["pcie_only"] is False
    assert "healthy hardware does not" in both.summary


def test_whea_event_29_is_fatal_despite_its_warning_level():
    # Windows defines id 29 as "A fatal hardware error" at level Warning.
    run = make_run(events=[event(WHEA, 29, FATAL_CPU, "Warning")])
    assert one(events.whea_fatal(run, T)).evidence["count"] == 1
    assert events.whea_corrected(run, T) == []


def test_whea_is_classified_by_event_id_on_a_non_english_windows():
    german_fatal = "Schwerwiegender Hardwarefehler.\n\nGemeldet von Komponente: Prozessorkern"
    german_corrected = (
        "Ein korrigierter Hardwarefehler ist aufgetreten.\n\nKomponente: Arbeitsspeicher"
    )
    run = make_run(
        events=[event(WHEA, 18, german_fatal), event(WHEA, 47, german_corrected, "Warning")]
    )
    fatal = one(events.whea_fatal(run, T))
    assert fatal.evidence["components"] == {"Processor Core": 1} and fatal.category == "cpu"
    corrected = one(events.whea_corrected(run, T))
    assert corrected.evidence["components"] == {"Memory": 1} and corrected.category == "memory"


def test_whea_with_an_unknown_id_falls_back_to_wording_then_level():
    run = make_run(
        events=[
            event(WHEA, 900, "A corrected hardware error has occurred.", "Error"),
            event(WHEA, 901, "Something else entirely.", "Error"),
            event(WHEA, 902, "Something else entirely.", "Warning"),
        ]
    )
    assert one(events.whea_corrected(run, T)).evidence["count"] == 2
    assert one(events.whea_fatal(run, T)).evidence["count"] == 1


def test_whea_informational_records_are_ignored():
    run = make_run(events=[event(WHEA, 3, "A hardware event has occurred.", "Information")])
    assert events.whea_fatal(run, T) == [] and events.whea_corrected(run, T) == []


def test_event_rules_report_no_data_when_the_log_was_not_read():
    run = make_run()  # events=None -> not collected
    for function in (
        events.whea_fatal,
        events.whea_corrected,
        events.unexpected_shutdown,
        events.bluescreen,
        events.gpu_driver_timeout,
        events.storage_io_errors,
        events.firmware_speed_limit,
    ):
        assert function(run, T) is None


def test_unexpected_shutdown_counts_only_events_without_a_stop_code():
    run = make_run(
        events=[
            event(KP, 41, BugcheckCode=0, PowerButtonTimestamp=0),
            event(KP, 41, BugcheckCode=0, PowerButtonTimestamp=133456789),
            event(KP, 41, BugcheckCode=292),  # a blue screen: not this rule's business
        ]
    )
    finding = one(events.unexpected_shutdown(run, T))
    assert finding.evidence == {**finding.evidence, "count": 2, "power_button_held": 1}
    assert finding.severity is Severity.WARNING
    many = make_run(events=[event(KP, 41, BugcheckCode=0)] * 3)
    assert one(events.unexpected_shutdown(many, T)).severity is Severity.CRITICAL
    assert events.unexpected_shutdown(make_run(events=[event(KP, 41, BugcheckCode=292)]), T) == []


def bugcheck(code: int):
    text = f"0x{code:08x} (0x0000000000000000, 0x1, 0x2, 0x3)"
    return event(
        WER,
        1001,
        f"The computer has rebooted from a bugcheck.  The bugcheck was: {text}.",
        param1=text,
    )


def test_bluescreen_reads_the_stop_code_and_explains_it():
    finding = one(events.bluescreen(make_run(events=[bugcheck(0x116)]), T))
    assert finding.error_codes == ["0x116"]
    assert "VIDEO_TDR_FAILURE" in finding.title
    assert finding.category == "gpu"
    assert finding.severity is Severity.CRITICAL  # a hardware-likely code
    driver_only = one(events.bluescreen(make_run(events=[bugcheck(0xD1)]), T))
    assert driver_only.severity is Severity.WARNING and driver_only.category == "driver"


def test_bluescreen_several_codes_point_at_hardware():
    run = make_run(events=[bugcheck(0x1A), bugcheck(0x50), bugcheck(0x3B), bugcheck(0x1A)])
    finding = one(events.bluescreen(run, T))
    assert finding.evidence["codes"] == {"0x1A": 2, "0x50": 1, "0x3B": 1}
    assert finding.category == "memory"
    assert "several different stop codes" in finding.next_checks[0]


def test_bluescreen_reads_the_code_from_the_message_when_data_is_missing():
    message = "The computer has rebooted from a bugcheck.  The bugcheck was: 0x0000009f (0x3, 0x4, 0x5, 0x6)."
    finding = one(events.bluescreen(make_run(events=[event(WER, 1001, message)]), T))
    assert finding.error_codes == ["0x9F"]


def test_bluescreen_falls_back_to_kernel_power_and_names_suspected_drivers():
    fallback = one(events.bluescreen(make_run(events=[event(KP, 41, BugcheckCode=292)]), T))
    assert fallback.error_codes == ["0x124"]  # 292 decimal
    run = make_run(events=[bugcheck(0xD1), event(WER, 1019, SuspectedDriver="rtwlane.sys")])
    assert "rtwlane.sys" in one(events.bluescreen(run, T)).next_checks[0]


def test_bluescreen_unknown_code_and_unrecorded_code():
    unknown = one(events.bluescreen(make_run(events=[bugcheck(0xABCDE)]), T))
    assert unknown.error_codes == ["0xABCDE"] and unknown.category == "os"
    unrecorded = event(
        WER, 1006, "The computer has rebooted from a bugcheck. A dump was not saved."
    )
    assert "not recorded" in one(events.bluescreen(make_run(events=[unrecorded]), T)).title


def test_gpu_driver_timeout():
    assert events.gpu_driver_timeout(make_run(events=[]), T) == []
    finding = one(events.gpu_driver_timeout(make_run(events=[event("Display", 4101)] * 2), T))
    assert finding.evidence["count"] == 2


def test_storage_events_severity_depends_on_the_kind():
    retried = one(
        events.storage_io_errors(make_run(events=[event("disk", 153), event("storahci", 129)]), T)
    )
    assert retried.severity is Severity.WARNING
    assert set(retried.error_codes) == {"disk-153", "storahci-129"}
    bad_block = one(events.storage_io_errors(make_run(events=[event("disk", 7)]), T))
    assert bad_block.severity is Severity.CRITICAL
    ntfs = one(events.storage_io_errors(make_run(events=[event("Microsoft-Windows-Ntfs", 55)]), T))
    assert ntfs.error_codes == ["Ntfs-55"]
    assert events.storage_io_errors(make_run(events=[event("disk", 9999)]), T) == []


def test_memory_diagnostic():
    name = "Microsoft-Windows-MemoryDiagnostics-Results"
    assert events.memory_diagnostic_failed(make_run(events=[]), T) is None  # never run
    assert (
        events.memory_diagnostic_failed(make_run(events=[event(name, 1101), event(name, 1201)]), T)
        == []
    )
    assert (
        one(events.memory_diagnostic_failed(make_run(events=[event(name, 1202)]), T)).severity
        is Severity.CRITICAL
    )


def test_firmware_speed_limit():
    name = "Microsoft-Windows-Kernel-Processor-Power"
    assert events.firmware_speed_limit(make_run(events=[]), T) == []
    # One event used to warn whatever it said. Since review 2026-12-15 a short
    # or unstated limit is a note; only a long total, or a slow CPU measured in
    # the capture, warns.
    plain = one(events.firmware_speed_limit(make_run(events=[event(name, 37)]), T))
    assert plain.category == "cpu" and plain.severity is Severity.INFO


def limit_event(seconds, processor=5):
    return event(
        "Microsoft-Windows-Kernel-Processor-Power",
        37,
        f"The speed of processor {processor} in group 0 is being limited by system firmware. "
        f"The processor has been in this reduced performance state for {seconds} seconds since "
        "the last report.",
    )


def test_firmware_speed_limit_reads_how_long():
    # Reviewer probe B: one event of 0 seconds on a normal desktop.
    zero = one(events.firmware_speed_limit(make_run(events=[limit_event(0)]), T))
    assert zero.severity is Severity.INFO
    assert zero.evidence["longest_total_seconds"] == 0
    # Many processors each reporting the same short limit do not add up.
    cores = [limit_event(120, p) for p in range(16)]
    assert one(events.firmware_speed_limit(make_run(events=cores), T)).severity is Severity.INFO
    # One processor held back for 15 minutes in total: a warning.
    long = [limit_event(450), limit_event(450)]
    finding = one(events.firmware_speed_limit(make_run(events=long), T))
    assert finding.severity is Severity.WARNING
    assert finding.evidence["longest_total_seconds"] == 900


def test_firmware_speed_limit_warns_when_the_capture_measured_a_slow_cpu():
    slow = make_sensors(cpu_perf_pct=[70.0] * 30, cpu_load_pct=[80.0] * 30)
    run = make_run(events=[limit_event(30)], sensors=slow)
    finding = one(events.firmware_speed_limit(run, T))
    assert finding.severity is Severity.WARNING and "70%" in finding.summary
    # A slow counter while idle is normal power saving, not the limit.
    idle = make_sensors(cpu_perf_pct=[40.0] * 30, cpu_load_pct=[5.0] * 30)
    run = make_run(events=[limit_event(30)], sensors=idle)
    assert one(events.firmware_speed_limit(run, T)).severity is Severity.INFO


# ----------------------------------------------------------------- storage


def disk(**overrides):
    base = {
        "name": "Test SSD",
        "media_type": "SSD",
        "health_status": "Healthy",
        "reliability": {
            "temperature_c": 40,
            "wear_pct": 5,
            "read_errors_uncorrected": 0,
            "write_errors_uncorrected": 0,
        },
    }
    reliability = {**base["reliability"], **overrides.pop("reliability", {})}
    return {**base, **overrides, "reliability": reliability}


def disks(*items, volumes=()):
    return {"physical_disks": list(items), "volumes": list(volumes)}


def test_disk_health():
    assert storage.disk_unhealthy(make_run(), T) is None
    assert storage.disk_unhealthy(make_run(disks=disks(disk())), T) == []
    warning = one(storage.disk_unhealthy(make_run(disks=disks(disk(health_status="Warning"))), T))
    assert warning.severity is Severity.WARNING
    unhealthy = one(
        storage.disk_unhealthy(make_run(disks=disks(disk(health_status="Unhealthy"))), T)
    )
    assert unhealthy.severity is Severity.CRITICAL
    errors = disk(reliability={"read_errors_uncorrected": 12})
    assert (
        one(storage.disk_unhealthy(make_run(disks=disks(errors)), T)).severity is Severity.CRITICAL
    )


def test_disk_health_handles_missing_reliability_data():
    bare = {"name": "USB stick", "health_status": "Healthy", "reliability": None}
    assert storage.disk_unhealthy(make_run(disks=disks(bare)), T) == []
    assert storage.ssd_worn(make_run(disks=disks(bare)), T) is None
    assert storage.drive_hot(make_run(disks=disks(bare)), T) is None


@pytest.mark.parametrize(
    "wear, expected", [(79, None), (80, Severity.WARNING), (95, Severity.CRITICAL)]
)
def test_ssd_wear(wear, expected):
    findings = storage.ssd_worn(make_run(disks=disks(disk(reliability={"wear_pct": wear}))), T)
    assert (findings == []) if expected is None else (one(findings).severity is expected)


def test_drive_temperature_limits_differ_for_ssd_and_hdd():
    ssd = disk(reliability={"temperature_c": 60})
    hdd = disk(name="HDD", media_type="HDD", reliability={"temperature_c": 60})
    assert storage.drive_hot(make_run(disks=disks(ssd)), T) == []
    assert one(storage.drive_hot(make_run(disks=disks(hdd)), T)).evidence["limit_c"] == 55.0
    assert one(storage.drive_hot(make_run(disks=disks(disk(reliability={"temperature_c": 74}))), T))
    # 0 means "not reported" (seen on virtual disks), not zero degrees.
    assert (
        storage.drive_hot(make_run(disks=disks(disk(reliability={"temperature_c": 0}))), T) is None
    )


def test_drive_hot_advice_follows_the_drive_type():
    # Reviewer probe E2: a 2.5-inch SATA SSD at 71 °C used to get NVMe text and
    # M.2 heatsink advice.
    sata = disk(name="Samsung SSD 870 EVO 1TB", bus_type="SATA", reliability={"temperature_c": 71})
    finding = one(storage.drive_hot(make_run(disks=disks(sata)), T))
    assert finding.evidence["drive_kind"] == "ssd"
    assert "NVMe" not in finding.summary
    assert finding.next_checks[0].startswith("Check airflow over the drive")
    nvme = disk(bus_type="NVMe", reliability={"temperature_c": 71})
    finding = one(storage.drive_hot(make_run(disks=disks(nvme)), T))
    assert "NVMe" in finding.summary and "M.2 heatsink" in finding.next_checks[0]
    # A USB enclosure reporting "Unspecified": the type is not guessed.
    usb = disk(media_type="Unspecified", bus_type="USB", reliability={"temperature_c": 71})
    finding = one(storage.drive_hot(make_run(disks=disks(usb)), T))
    assert finding.evidence["drive_kind"] == "unknown"
    assert "NVMe" not in finding.summary and "USB enclosure" in finding.next_checks[0]


def volume(letter, size_gb, free_gb, system=False, number=None):
    out = {
        "drive_letter": letter,
        "size_bytes": size_gb * GB,
        "free_bytes": free_gb * GB,
        "is_system": system,
    }
    if number is not None:
        out["disk_number"] = number
    return out


def test_low_space_on_a_big_data_drive_is_a_note_and_hdds_get_no_ssd_text():
    # Reviewer probe E: a 4 TB hard disk with 300 GB free warned "almost full"
    # and said "A nearly full SSD also gets slower".
    hdd = disk(name="WDC WD40EZAZ", media_type="HDD", bus_type="SATA", number=1)
    ssd = disk(name="Samsung SSD 980", bus_type="NVMe", number=0)
    big = disks(
        ssd, hdd, volumes=[volume("C", 930, 412, True, 0), volume("D", 3726, 300, number=1)]
    )
    finding = one(storage.low_space(make_run(disks=big), T))
    assert finding.severity is Severity.INFO
    assert "SSD" not in finding.summary
    assert not any("SSD" in c for c in finding.next_checks)
    # Under the 50 GB floor it warns, and on an SSD it says why that matters.
    tight = disks(
        ssd, hdd, volumes=[volume("C", 930, 412, True, 0), volume("D", 466, 30, number=0)]
    )
    finding = one(storage.low_space(make_run(disks=tight), T))
    assert finding.severity is Severity.WARNING
    assert "nearly full SSD" in finding.summary


def test_low_space():
    roomy = disks(volumes=[volume("C", 500, 200, True), volume("D", 1000, 150)])
    assert storage.low_space(make_run(disks=roomy), T) == []
    full_data = one(storage.low_space(make_run(disks=disks(volumes=[volume("D", 1000, 50)])), T))
    assert full_data.evidence["drive"] == "D"
    # 12 GB free on a 100 GB Windows drive is 12% - over the share line, under the 15 GB line.
    tight_system = one(
        storage.low_space(make_run(disks=disks(volumes=[volume("C", 100, 12, True)])), T)
    )
    assert tight_system.evidence["is_system"] is True
    assert storage.low_space(make_run(disks=disks(volumes=[volume("D", 100, 12)])), T) == []


def test_low_space_ignores_small_and_letterless_partitions():
    recovery = disks(volumes=[volume("", 500, 1), volume("R", 1, 0.05)])
    assert storage.low_space(make_run(disks=recovery), T) is None


# ------------------------------------------------------------------ system


def specs(modules, **extra):
    return {
        "memory": {
            "modules": modules,
            "slots_total": 4,
            "total_bytes": sum(m["capacity_bytes"] for m in modules),
        },
        **extra,
    }


def module(gb=16, rated=3600, configured=3600, part="KIT-A", kind="DDR4", bank=None):
    return {
        "bank": bank,
        "capacity_bytes": gb * GB,
        "speed_mhz": rated,
        "configured_speed_mhz": configured,
        "part_number": part,
        "type": kind,
    }


def test_single_channel():
    assert system.single_channel(make_run(), T) is None
    assert system.single_channel(make_run(specs=specs([module(), module()])), T) == []
    assert (
        one(system.single_channel(make_run(specs=specs([module()])), T)).severity
        is Severity.WARNING
    )
    laptop = specs([module()], system={"type": "laptop"})
    assert one(system.single_channel(make_run(specs=laptop), T)).severity is Severity.INFO
    one_slot = specs([module()])
    one_slot["memory"]["slots_total"] = 1
    assert system.single_channel(make_run(specs=one_slot), T) == []


def _banks(*banks):
    return make_run(specs=specs([module(bank=b) for b in banks]))


def test_single_channel_same_channel_fires():
    finding = one(system.single_channel(_banks("P0 CHANNEL A", "P0 CHANNEL A"), T))
    assert finding.severity is Severity.WARNING
    assert "look like" in finding.title
    assert "A2 and B2" in " ".join(finding.next_checks)
    assert finding.evidence["modules"] == 2
    assert one(system.single_channel(_banks("ChannelA-DIMM0", "ChannelA-DIMM1"), T))
    laptop = make_run(
        specs=specs([module(bank="CHANNEL 0"), module(bank="CHANNEL 0")], system={"type": "laptop"})
    )
    assert one(system.single_channel(laptop, T)).severity is Severity.INFO


def test_single_channel_owner_real_pair_passes():
    assert system.single_channel(_banks("P0 CHANNEL A", "P0 CHANNEL B"), T) == []
    assert (
        system.single_channel(
            _banks("P0 CHANNEL A", "P0 CHANNEL A", "P0 CHANNEL B", "P0 CHANNEL B"), T
        )
        == []
    )
    assert system.single_channel(_banks("P0 CHANNEL A", "P1 CHANNEL A"), T) == []


def test_single_channel_ignores_unreliable_labels():
    assert system.single_channel(_banks("BANK 0", "BANK 1"), T) == []
    assert system.single_channel(_banks("BANK 0", "BANK 0"), T) == []
    assert system.single_channel(_banks(None, None), T) == []
    assert system.single_channel(_banks("", "  "), T) == []
    assert system.single_channel(_banks("P0 CHANNEL A", None), T) == []
    assert system.single_channel(_banks("P0 CHANNEL A", "BANK 1"), T) == []
    assert system.single_channel(_banks("CHANNEL A", "CHANNEL 0"), T) == []
    assert system.single_channel(_banks("CHANNEL AB", "CHANNEL AB"), T) == []
    one_null = specs([module(bank=None)])
    assert one(system.single_channel(make_run(specs=one_null), T)).evidence["modules"] == 1


def test_single_module_written_as_an_object_not_a_list():
    # ConvertTo-Json collapses a one-item array; the loader must undo that.
    run = make_run(specs={"memory": {"modules": module(), "slots_total": 2}})
    assert one(system.single_channel(run, T)).evidence["modules"] == 1


def test_slow_ram_speed():
    assert system.slow_speed(make_run(specs=specs([module(), module()])), T) == []
    below = one(system.slow_speed(make_run(specs=specs([module(configured=2133)] * 2)), T))
    assert "rated for 3600" in below.title
    default = one(
        system.slow_speed(make_run(specs=specs([module(rated=0, configured=2666)] * 2)), T)
    )
    assert "default" in default.title
    ddr5 = specs([module(rated=4800, configured=4800, kind="DDR5")] * 2)
    assert one(system.slow_speed(make_run(specs=ddr5), T))
    laptop = specs([module(rated=2666, configured=2666)] * 2, system={"type": "laptop"})
    assert system.slow_speed(make_run(specs=laptop), T) == []  # laptops ship at default speed
    assert system.slow_speed(make_run(specs=specs([module(configured=0)])), T) is None


def test_slow_ram_speed_does_not_say_xmp_on_when_memory_errors_say_off():
    # Windows Memory Diagnostic found errors and says to turn XMP off: the
    # RAM speed note in the same run must not say to turn it on.
    slow = specs([module(configured=2133)] * 2)
    failed = [event("Microsoft-Windows-MemoryDiagnostics-Results", 1202)]
    run = make_run(specs=slow, events=failed)
    assert any(
        "XMP/EXPO off" in c for c in one(events.memory_diagnostic_failed(run, T)).next_checks
    )
    note = one(system.slow_speed(run, T))
    assert not any("turn on XMP" in c for c in note.next_checks)
    assert "Leave XMP / EXPO off" in note.next_checks[0]
    assert "leave the profile off" in note.summary
    # No memory fault: the usual advice.
    calm = one(system.slow_speed(make_run(specs=slow, events=[]), T))
    assert "turn on XMP" in calm.next_checks[0]


def test_mixed_modules():
    assert system.mixed_modules(make_run(specs=specs([module(), module()])), T) == []
    assert one(system.mixed_modules(make_run(specs=specs([module(), module(part="KIT-B")])), T))
    assert one(system.mixed_modules(make_run(specs=specs([module(), module(gb=8)])), T))
    assert system.mixed_modules(make_run(specs=specs([module()])), T) == []


def test_ram_and_vram_exhaustion_use_the_95th_percentile():
    brief = make_sensors(ram_used_pct=[60.0] * 99 + [99.0])  # one sample is not "full"
    assert system.ram_exhausted(make_run(sensors=brief), T) == []
    assert one(system.ram_exhausted(make_run(sensors=make_sensors(ram_used_pct=[97.0] * 30)), T))
    assert (
        system.vram_exhausted(make_run(sensors=make_sensors(gpu_vram_used_pct=[90.0] * 30)), T)
        == []
    )
    assert one(
        system.vram_exhausted(make_run(sensors=make_sensors(gpu_vram_used_pct=[99.0] * 30)), T)
    )
    assert system.ram_exhausted(make_run(), T) is None


def test_gpu_driver_missing_and_old():
    basic = {
        "gpu": [{"name": "Microsoft Basic Display Adapter", "driver_date": "2006-06-21T00:00:00Z"}]
    }
    assert one(system.gpu_driver_missing(make_run(specs=basic), T)).severity is Severity.WARNING
    assert (
        system.gpu_driver_old(make_run(specs=basic), T) is None
    )  # the fallback driver's date is meaningless
    current = {"gpu": [{"name": "RTX 3070", "driver_date": "2026-09-01T00:00:00Z"}]}
    assert system.gpu_driver_missing(make_run(specs=current), T) == []
    assert system.gpu_driver_old(make_run(specs=current), T) == []
    old = {
        "gpu": {"name": "RTX 3070", "driver_date": "2024-01-15T00:00:00Z", "driver_version": "31.0"}
    }
    assert one(system.gpu_driver_old(make_run(specs=old), T)).evidence["age_months"] == 34


def test_windows_inbox_drivers_are_not_called_old():
    # Seen on a real Windows machine: "Microsoft Hyper-V Video", dated 2006-06-21.
    hyperv = {"gpu": [{"name": "Microsoft Hyper-V Video", "driver_date": "2006-06-21T00:00:00Z"}]}
    assert system.gpu_driver_old(make_run(specs=hyperv), T) is None
    inbox_date = {"gpu": [{"name": "Some Adapter", "driver_date": "2006-06-21T00:00:00Z"}]}
    assert system.gpu_driver_old(make_run(specs=inbox_date), T) is None


def test_ram_layout_rules_skip_virtual_machines_and_placeholder_part_numbers():
    # Seen on a real Hyper-V machine: two "modules" of 1 GB and 7 GB, part number "None".
    vm = specs(
        [module(gb=1, part="None"), module(gb=7, part="None")],
        system={"manufacturer": "Microsoft Corporation", "model": "Virtual Machine"},
    )
    for rule_function in (system.single_channel, system.slow_speed, system.mixed_modules):
        assert rule_function(make_run(specs=vm), T) is None
    placeholders = specs([module(part="None"), module(part="To Be Filled By O.E.M.")])
    assert system.mixed_modules(make_run(specs=placeholders), T) == []


def test_power_plan():
    assert system.power_saver_plan(make_run(), T) is None
    balanced = {"power_plan": "Balanced", "power_plan_guid": "381b4222-f694-41f0-9685-ff5bb260df2e"}
    assert system.power_saver_plan(make_run(specs=balanced), T) == []
    # Matched by GUID, so it works on a non-English Windows too.
    saver = {
        "power_plan": "Energiesparmodus",
        "power_plan_guid": "A1841308-3541-4FAB-BC81-F71556F20B4A",
    }
    assert one(system.power_saver_plan(make_run(specs=saver), T)).code == "os.power_saver_plan"


def _screen(refresh, offered, monitor_max=None, **extra):
    display = {
        "adapter": "NVIDIA GeForce RTX 5080",
        "resolution": "2560x1440",
        "refresh_hz": refresh,
        "max_refresh_hz_at_resolution": offered,
        "max_refresh_hz": offered,
        "monitor": "Example 27Q",
        "monitor_max_refresh_hz": monitor_max,
    }
    display.update(extra)
    return make_run(specs={"displays": [display]})


def test_refresh_rate_left_at_default():
    finding = one(system.refresh_below_max(_screen(59, 360, 360), T))
    assert finding.code == "display.refresh_below_max"
    assert finding.severity == Severity.WARNING
    assert finding.title == "Example 27Q runs at 60 Hz, but can do 360 Hz"
    assert "Choose a refresh rate" in " ".join(finding.next_checks)
    assert finding.evidence["refresh_hz"] == 59


def test_refresh_rate_at_max_or_same_mode_passes():
    assert system.refresh_below_max(_screen(60, 60), T) == []
    assert system.refresh_below_max(_screen(59, 60), T) == []  # same mode, no false alarm
    assert system.refresh_below_max(_screen(144, 165, 165), T) == []  # 1.15x, 21 Hz
    assert system.refresh_below_max(_screen(100, 119), T) == []  # under 20 Hz more


def test_refresh_rate_cable_or_port_limit():
    finding = one(system.refresh_below_max(_screen(59, 60, 360), T))
    assert finding.title == "Example 27Q can do 360 Hz, but Windows only offers 60 Hz"
    assert "likely" in finding.summary
    assert "DisplayPort" in " ".join(finding.next_checks)
    # An EDID that lists nothing higher proves nothing.
    assert system.refresh_below_max(_screen(59, 60, None), T) == []
    assert system.refresh_below_max(_screen(59, 60, 60), T) == []


def test_refresh_rate_ignores_incomplete_screen_list():
    # Real run 2026-12-01: an ASUS XG27ACDNG at 360 Hz whose WMI mode list
    # stopped at 75 Hz.
    assert system.refresh_below_max(_screen(360, 360, 75, monitor="XG27ACDNG"), T) == []
    # Left at 60 Hz, the finding uses Windows' number and drops the wrong one.
    finding = one(system.refresh_below_max(_screen(59, 360, 75, monitor="XG27ACDNG"), T))
    assert finding.title == "XG27ACDNG runs at 60 Hz, but can do 360 Hz"
    assert "75" not in finding.summary
    assert finding.evidence["monitor_max_refresh_hz"] is None
    # Below the highest rate offered at any resolution is just as incomplete.
    assert system.refresh_below_max(_screen(59, 60, 144, max_refresh_hz=165), T) == []


def test_refresh_rate_hz_names():
    assert system._hz_text(59) == "60 Hz"
    assert system._hz_text(119) == "120 Hz"
    assert system._hz_text(143) == "144 Hz"
    assert system._hz_text(239) == "240 Hz"
    assert system._hz_text(165) == "165 Hz"


def test_refresh_rate_no_data():
    assert system.refresh_below_max(make_run(), T) is None
    assert system.refresh_below_max(make_run(specs={"displays": []}), T) is None
    assert system.refresh_below_max(_screen(None, None), T) is None
    assert system.refresh_below_max(_screen(59, None, 360), T) is None
    vm = make_run(
        specs={
            "system": {"manufacturer": "VMware, Inc.", "model": "VMware Virtual Platform"},
            "displays": [{"refresh_hz": 59, "max_refresh_hz_at_resolution": 360}],
        }
    )
    assert system.refresh_below_max(vm, T) is None


def test_battery_wear():
    assert system.battery_worn(make_run(specs={"battery": None}), T) is None
    fresh = {"battery": {"design_capacity_mwh": 80000, "full_charge_capacity_mwh": 76000}}
    assert system.battery_worn(make_run(specs=fresh), T) == []
    worn = {"battery": {"design_capacity_mwh": 80000, "full_charge_capacity_mwh": 40000}}
    assert one(system.battery_worn(make_run(specs=worn), T)).evidence["capacity_lost_pct"] == 50.0
    assert system.battery_worn(make_run(specs={"battery": {"design_capacity_mwh": 0}}), T) is None


def test_every_finding_has_text_a_person_can_act_on():
    from pcdoctor_analysis import synth
    from pcdoctor_analysis.analyze import analyze_run_dir

    seen = set()
    for sample in synth.build_all():
        import tempfile

        with tempfile.TemporaryDirectory() as folder:
            sample.write(folder)
            for finding in analyze_run_dir(folder).findings:
                seen.add(finding.code)
                assert len(finding.title) > 10 and len(finding.summary) > 60
                assert finding.next_checks, finding.code
                assert "\n" not in finding.title
    assert len(seen) >= 20


# ---------------------------------------------------------- long gaps


def _gap_run(*, stop_at_s=None, capture_s=300.0, gaps=(2200.0, 1900.0, 2200.0, 2600.0)):
    """16 ms frames with long gaps at about 107, 217, 233 and 242 s."""
    times = [16.0] * 6000  # ~96 s
    frames = []
    for gap in gaps:
        frames += times[: 650 if gap == gaps[0] else 1000] + [gap]
    run = make_run(frames=make_frames(frames + [16.0] * 1000))
    run.manifest["capture"] = {"actual_seconds": capture_s}
    return run


def test_long_gaps_are_not_counted_into_the_stutter_numbers():
    run = _gap_run()
    assert performance.stutter(run, T) == []
    finding = one(performance.long_freezes(run, T))
    assert finding.code == "performance.long_freezes"
    # No foreground record: could be alt-tabs, so information only.
    assert finding.severity is Severity.INFO
    assert finding.evidence["long_gap_count"] == 4
    assert finding.evidence["long_gap_longest_s"] == 2.6
    assert finding.evidence["long_gap_total_s"] == 8.9
    assert finding.evidence["fps_1pct_low"] > 50
    assert "4 gaps of 1.9 to 2.6 s" in finding.summary
    assert "real freeze" in finding.summary


def test_long_gaps_say_when_frames_stopped_early():
    run = _gap_run(capture_s=600.0)
    finding = one(performance.long_freezes(run, T))
    assert "Frames stop at" in finding.summary
    assert "closed or in the background" in finding.summary
    assert finding.evidence["capture_s"] == 600.0


def test_gaps_are_listed_on_the_stutter_finding_when_it_fires_anyway():
    frames = ([10.0] * 150 + [120.0]) * 20 + [2000.0, 2000.0]
    run = make_run(frames=make_frames(frames))
    finding = one(performance.stutter(run, T))
    assert "Also: 2 gaps of about 2 s" in finding.summary
    assert finding.evidence["long_gap_count"] == 2
    assert performance.long_freezes(run, T) == []


def test_stuttery_series_still_fires_and_no_gaps_means_no_extra_text():
    frames = ([10.0] * 100 + [40.0] * 12) * 30
    run = make_run(frames=make_frames(frames))
    finding = one(performance.stutter(run, T))
    assert "Also:" not in finding.summary and "Frames stop" not in finding.summary
    assert "long_gap_count" not in finding.evidence
    assert performance.long_freezes(run, T) == []
    assert performance.long_freezes(make_run(), T) is None


# ------------------------------------------- alt-tabs and the foreground flag

# Gaps like the owner's GTA V capture: 1.9-2.6 s, at about 2:30, 4:20, 4:35, 4:44.
REAL_GAPS = ((150.0, 2200.0), (260.0, 1950.0), (275.0, 2180.0), (284.0, 2560.0))


def _analyze(sample, tmp_path):
    from pcdoctor_analysis.analyze import analyze_run_dir

    return analyze_run_dir(sample.write(tmp_path / "run"))


def _code(result, code):
    return [f for f in result.findings if f.code == code]


def _away_during(*spans):
    """game_foreground per second: 0 inside any (start, end) span, else 1."""
    return lambda s: 0 if any(a <= s <= b for a, b in spans) else 1


def test_gaps_that_were_all_alt_tabs_are_not_freezes(tmp_path):
    from pcdoctor_analysis import synth

    spans = [(a, a + ms / 1000.0) for a, ms in REAL_GAPS]
    sample = synth.gap_capture(gaps=REAL_GAPS, foreground=_away_during(*spans))
    result = _analyze(sample, tmp_path)
    assert _code(result, "performance.long_freezes") == []
    status = {c.code: c.status for c in result.checks}
    assert status["performance.long_freezes"] == "passed"
    note = next(n for n in result.notes if "alt-tab" in n)
    assert "4 gaps of 1.9 to 2.6 s, at 2:30, 4:20, 4:35 and 4:44" in note
    assert "not counted as freezes" in note
    assert result.verdict == "ok"


def test_alt_tab_detection_allows_a_couple_of_seconds_of_clock_offset(tmp_path):
    from pcdoctor_analysis import synth

    # The window was switched 2 s after the frames say the gap ended.
    sample = synth.gap_capture(gaps=((150.0, 2000.0),), foreground=_away_during((154, 154)))
    assert _code(_analyze(sample, tmp_path), "performance.long_freezes") == []


def test_one_gap_with_the_game_on_screen_is_a_likely_freeze(tmp_path):
    from pcdoctor_analysis import synth

    spans = [(a, a + ms / 1000.0) for a, ms in REAL_GAPS[1:]]
    sample = synth.gap_capture(gaps=REAL_GAPS, foreground=_away_during(*spans))
    result = _analyze(sample, tmp_path)
    finding = one(_code(result, "performance.long_freezes"))
    assert finding.severity is Severity.WARNING
    assert finding.title == "1 likely freeze with the game on screen (longest 2.2 s)"
    assert "One gap of 2.2 s, at 2:30, while the game was on screen" in finding.summary
    assert "likely a real freeze" in finding.summary
    assert "3 other gaps came while another window had the foreground" in finding.summary
    assert "4:20" not in finding.summary
    assert finding.evidence["freeze_at_s"] == [150.0]
    assert finding.evidence["long_gap_alt_tab_count"] == 3
    assert finding.evidence["long_gap_on_screen_count"] == 1
    assert result.verdict == "warning"


def test_without_the_foreground_column_gaps_stay_hedged_info(tmp_path):
    from pcdoctor_analysis import synth

    result = _analyze(synth.gap_capture(gaps=REAL_GAPS), tmp_path)
    finding = one(_code(result, "performance.long_freezes"))
    assert finding.severity is Severity.INFO
    assert "an alt-tab, a loading screen or a pause menu looks like this" in finding.summary
    assert "at 2:30, 4:20, 4:35 and 4:44" in finding.summary
    assert "long_gap_alt_tab_count" not in finding.evidence
    assert result.verdict == "ok"


def test_unknown_foreground_samples_are_not_proof_of_a_freeze(tmp_path):
    from pcdoctor_analysis import synth

    flags = lambda s: None if 145 <= s <= 160 else 1  # noqa: E731
    result = _analyze(synth.gap_capture(gaps=REAL_GAPS[:1], foreground=flags), tmp_path)
    assert one(_code(result, "performance.long_freezes")).severity is Severity.INFO


def test_frames_stopping_with_the_game_in_the_background_say_switched_away(tmp_path):
    from pcdoctor_analysis import synth

    sample = synth.gap_capture(
        gaps=((100.0, 2000.0),),
        frames_until_s=251.0,
        foreground=lambda s: 0 if s >= 252 else 1,
    )
    finding = one(_code(_analyze(sample, tmp_path), "performance.long_freezes"))
    assert finding.severity is Severity.WARNING  # the 1:40 gap was on screen
    assert "Frames stop at 4:11 - you switched away from the game for the last 49 s" in (
        finding.summary
    )
    assert "closed or in the background" not in finding.summary


def test_frames_stopping_with_every_gap_an_alt_tab_go_into_the_note(tmp_path):
    from pcdoctor_analysis import synth

    sample = synth.gap_capture(
        gaps=((100.0, 2000.0),),
        frames_until_s=251.0,
        foreground=lambda s: 0 if s >= 252 or 99 <= s <= 102 else 1,
    )
    result = _analyze(sample, tmp_path)
    assert _code(result, "performance.long_freezes") == []
    note = next(n for n in result.notes if "alt-tab" in n)
    assert "you switched away from the game for the last 49 s" in note


def test_frames_starting_late_are_placed_on_the_capture_clock(tmp_path):
    from pcdoctor_analysis import synth

    # Like the owner's capture: the game's first frame came 45 s in.
    sample = synth.gap_capture(gaps=REAL_GAPS, frames_from_s=45.0)
    result = _analyze(sample, tmp_path)
    finding = one(_code(result, "performance.long_freezes"))
    assert "at 2:30, 4:20, 4:35 and 4:44" in finding.summary
    assert "Frames start only at 0:45" in finding.summary
    assert "Frames stop" not in finding.summary
    assert finding.evidence["frames_start_s"] == pytest.approx(45.0, abs=0.1)
    assert result.series["frames"]["t"][0] == pytest.approx(45.0, abs=0.1)


# ------------------------------------------------------ composed presentation


def test_composed_presentation_fires_on_mostly_composed_frames(tmp_path):
    from pcdoctor_analysis import synth

    sample = synth.gap_capture(seconds=60, present_mode="Composed: Flip")
    result = _analyze(sample, tmp_path)
    finding = one(_code(result, "performance.composed_presentation"))
    assert finding.severity is Severity.INFO
    assert '"Composed: Flip"' in finding.summary
    assert "desktop compositor" in finding.summary
    assert any("Optimizations for windowed games" in c for c in finding.next_checks)
    assert finding.evidence["composed_share_pct"] == 100.0


def test_composed_presentation_threshold_and_mode_names():
    def run_with(modes):
        frames = make_frames([16.0] * 400, present_modes=modes)
        return make_run(frames=frames)

    rule = performance.composed_presentation
    assert one(rule(run_with({"Composed: Copy with GPU GDI": 320, "Hardware: Legacy Flip": 80}), T))
    assert rule(run_with({"Composed: Flip": 310, "Hardware: Independent Flip": 90}), T) == []
    # A multiplane overlay is not the compositor, despite the word.
    assert rule(run_with({"Hardware Composed: Independent Flip": 400}), T) == []
    # Unknown values do not count either way.
    assert rule(run_with({"Other": 400}), T) is None


def test_composed_presentation_passes_on_independent_flip(tmp_path):
    from pcdoctor_analysis import synth

    result = _analyze(synth.gap_capture(seconds=60), tmp_path)
    assert _code(result, "performance.composed_presentation") == []
    status = {c.code: c.status for c in result.checks}
    assert status["performance.composed_presentation"] == "passed"


def test_composed_presentation_needs_the_present_mode_column():
    assert performance.composed_presentation(make_run(frames=make_frames([16.0] * 400)), T) is None
    assert performance.composed_presentation(make_run(), T) is None


def _intel(name: str, bios_date: str | None, kind: str = "desktop") -> dict:
    return {
        "cpu": [{"name": name}],
        "bios": {"version": "1.0", "release_date": bios_date},
        "system": {"type": kind},
    }


def test_intel_13th_14th_gen_on_a_bios_from_before_the_fix():
    old = one(
        system.raptor_lake_bios(
            make_run(specs=_intel("Intel(R) Core(TM) i9-13900K", "2024-06-01T00:00:00Z")), T
        )
    )
    assert old.severity is Severity.WARNING and old.evidence["bios_date"] == "2024-06-01"
    assert "0x12B" in old.summary and old.next_checks
    assert one(
        system.raptor_lake_bios(
            make_run(specs=_intel("Intel(R) Core(TM) i5-14600KF", "2023-11-02T00:00:00Z")), T
        )
    )
    # A BIOS from after the fix, laptops, low-power T parts, other CPUs: nothing to say.
    assert (
        system.raptor_lake_bios(
            make_run(specs=_intel("Intel(R) Core(TM) i9-13900K", "2025-02-10T00:00:00Z")), T
        )
        == []
    )
    assert (
        system.raptor_lake_bios(
            make_run(specs=_intel("13th Gen Intel(R) Core(TM) i7-13700H", "2023-01-01T00:00:00Z")),
            T,
        )
        == []
    )
    assert (
        system.raptor_lake_bios(
            make_run(specs=_intel("Intel(R) Core(TM) i9-13900T", "2023-01-01T00:00:00Z")), T
        )
        == []
    )
    assert (
        system.raptor_lake_bios(
            make_run(specs=_intel("Intel(R) Core(TM) i7-12700K", "2023-01-01T00:00:00Z")), T
        )
        == []
    )
    assert (
        system.raptor_lake_bios(
            make_run(specs=_intel("AMD Ryzen 7 9800X3D 8-Core Processor", "2023-01-01T00:00:00Z")),
            T,
        )
        == []
    )
    assert (
        system.raptor_lake_bios(
            make_run(
                specs=_intel("Intel(R) Core(TM) i9-14900HX", "2023-01-01T00:00:00Z", "laptop")
            ),
            T,
        )
        is None
    )
    # No BIOS date: it cannot tell, so it does not guess.
    assert (
        system.raptor_lake_bios(make_run(specs=_intel("Intel(R) Core(TM) i9-13900K", None)), T)
        is None
    )


def test_windows_10_past_end_of_support():
    def run_with(caption: str):
        return make_run(specs={"os": {"caption": caption}})

    note = one(system.windows_10_end_of_support(run_with("Microsoft Windows 10 Pro"), T))
    assert note.severity is Severity.INFO and "14 October 2025" in note.summary
    assert system.windows_10_end_of_support(run_with("Microsoft Windows 11 Home"), T) == []
    assert (
        system.windows_10_end_of_support(run_with("Microsoft Windows 10 Enterprise LTSC"), T) == []
    )
    assert system.windows_10_end_of_support(make_run(specs={}), T) is None


def test_disk_numbers_come_from_english_text_and_from_the_device_path():
    from pcdoctor_analysis.rules.events import _DISK_NUMBER

    def numbers(message):
        return [int(a or b) for a, b in _DISK_NUMBER.findall(message)]

    assert numbers(
        "The IO operation at logical block address 0x1 for Disk 2 (PDO name: x) was retried."
    ) == [2]
    # Ids 7 and 51 name the drive by its device path, in every Windows language.
    assert numbers("The device, \\Device\\Harddisk1\\DR1, has a bad block.") == [1]
    assert numbers("Das Gerät \\Device\\Harddisk3\\DR3 hat einen fehlerhaften Block.") == [3]
    assert numbers("no drive named here") == []


def test_windows_on_hdd_with_the_disk_number():
    c_on = {**volume("C", 930, 400, True), "disk_number": 1}
    ssd, hdd = disk(name="Fast SSD", number=0), disk(name="Old HDD", media_type="HDD", number=1)
    found = one(storage.windows_on_hdd(make_run(disks=disks(ssd, hdd, volumes=[c_on])), T))
    assert found.severity is Severity.INFO
    assert "(Old HDD)" in found.summary
    assert found.evidence == {"disk": "Old HDD", "disk_number": 1}
    c_on_ssd = {**c_on, "disk_number": 0}
    assert storage.windows_on_hdd(make_run(disks=disks(ssd, hdd, volumes=[c_on_ssd])), T) == []
    # A disk number with no such disk, or a type Windows did not know: not checked.
    c_gone = {**c_on, "disk_number": 7}
    assert storage.windows_on_hdd(make_run(disks=disks(ssd, hdd, volumes=[c_gone])), T) is None
    odd = disk(media_type="Unspecified", number=1)
    assert storage.windows_on_hdd(make_run(disks=disks(ssd, odd, volumes=[c_on])), T) is None


def test_windows_on_hdd_without_the_disk_number():
    c_drive = volume("C", 930, 400, True)
    hdd = disk(name="Old HDD", media_type="HDD")
    usb_ssd = disk(name="Stick", bus_type="USB")
    # Every internal disk is a hard disk: certain, even with a USB SSD plugged in.
    found = one(storage.windows_on_hdd(make_run(disks=disks(hdd, usb_ssd, volumes=[c_drive])), T))
    assert "(Old HDD)" in found.summary
    assert storage.windows_on_hdd(make_run(disks=disks(disk(), volumes=[c_drive])), T) == []
    # An SSD and a hard disk, and no way to tell which holds Windows: not checked.
    assert storage.windows_on_hdd(make_run(disks=disks(disk(), hdd, volumes=[c_drive])), T) is None
    assert storage.windows_on_hdd(make_run(), T) is None


def test_device_problems():
    def specs(*devices):
        return make_run(specs={"device_problems": list(devices)})

    assert system.device_problem(make_run(), T) is None
    assert system.device_problem(specs(), T) == []
    # Disabled by the user and unplugged are not faults.
    off = {"name": None, "class": "Bluetooth", "problem_code": 22}
    gone = {"name": None, "class": "USB", "problem_code": 45}
    assert system.device_problem(specs(off, gone), T) == []
    gpu = {"name": "NVIDIA GeForce RTX 3070", "class": "Display", "problem_code": 43}
    nameless = {"name": None, "class": None, "problem_code": 28}
    sound = {"name": None, "class": "MEDIA", "problem_code": 10}
    found = one(system.device_problem(specs(gpu, nameless, sound, off), T))
    assert found.severity is Severity.WARNING
    assert found.title == "3 device(s) with a problem in Device Manager"
    assert "NVIDIA GeForce RTX 3070 was stopped by Windows" in found.summary
    assert "one device with no name has no driver installed (code 28)" in found.summary
    assert "one sound device cannot start (code 10)" in found.summary
    assert found.error_codes == ["Code 10", "Code 28", "Code 43"]
    assert any("code 43" in step for step in found.next_checks)
    assert any("Hardware Ids" in step for step in found.next_checks)
    # Only a missing driver for a non-core device: a note.
    assert one(system.device_problem(specs(nameless), T)).severity is Severity.INFO
    restart = one(system.device_problem(specs({"class": "USB", "problem_code": 14}), T))
    assert restart.next_checks[0].startswith("Restart the PC")
    assert (
        "has a problem (code 99)"
        in one(system.device_problem(specs({"class": "System", "problem_code": 99}), T)).summary
    )


def test_no_page_file():
    def specs(page):
        return make_run(specs={"page_file": page})

    assert system.no_page_file(make_run(), T) is None
    assert system.no_page_file(specs({"files": 1, "total_mb": 4096, "automatic": True}), T) == []
    found = one(system.no_page_file(specs({"files": 0, "total_mb": None, "automatic": False}), T))
    assert found.severity is Severity.WARNING
    assert "Automatically manage paging file size" in found.next_checks[0]
    # The Windows setting could not be read: no page file in use is still clear.
    assert one(system.no_page_file(specs({"files": 0, "automatic": None}), T))
    # Managed by Windows but none in use: unclear, not checked.
    assert system.no_page_file(specs({"files": 0, "automatic": True}), T) is None
    assert system.no_page_file(specs({"automatic": False}), T) is None


def test_long_uptime():
    def run(hours):
        return make_run(specs={"os": {"uptime_hours": hours}})

    assert system.long_uptime(make_run(), T) is None
    assert system.long_uptime(run(None), T) is None
    assert system.long_uptime(run(5.0), T) == []
    assert system.long_uptime(run(6.9 * 24), T) == []
    found = one(system.long_uptime(run(15 * 24 + 3), T))
    assert found.severity is Severity.INFO
    assert found.title == "Windows has not restarted for 15 days"
    assert "Fast Startup" in found.summary
    assert found.evidence == {"days_since_start": 15.1}


def test_restart_pending():
    assert system.restart_pending(make_run(), T) is None
    assert system.restart_pending(make_run(specs={"restart_pending": None}), T) is None
    assert system.restart_pending(make_run(specs={"restart_pending": False}), T) == []
    found = one(system.restart_pending(make_run(specs={"restart_pending": True}), T))
    assert found.severity is Severity.INFO
    assert "Restart, not Shut down" in found.next_checks[0]


def _stress_run(**fields):
    run = make_run()
    run.manifest["mode"] = "stress"
    base = {
        "kind": "cpu",
        "seconds": 300.4,
        "threads": 16,
        "units_per_second": 812.5,
        "errors": 0,
        "errors_per_thread": [0] * 16,
        "first_error_seconds": None,
    }
    run.manifest["stress_test"] = {**base, **fields}
    return run


def test_stress_errors():
    from pcdoctor_analysis.rules import stress

    assert stress.stress_errors(make_run(), T) is None
    for junk in (
        "x",
        [],
        {"errors": "3", "seconds": 300},
        {"errors": 1, "seconds": 0},
        {"errors": -1, "seconds": 5},
        {"errors": 1.5, "seconds": 5},
        {"errors": float("nan"), "seconds": 5},
        {"errors": True, "seconds": 5},
    ):
        run = make_run()
        run.manifest["stress_test"] = junk
        assert stress.stress_errors(run, T) is None, junk

    clean = one(stress.stress_errors(_stress_run(), T))
    assert clean.severity is Severity.INFO and clean.code == "cpu.stress_errors"
    assert "no calculation errors in 5 minutes" in clean.title
    assert "812 work units" in clean.summary
    assert "stopped early" not in clean.summary
    assert "stopped early" in one(stress.stress_errors(_stress_run(stopped_early=True), T)).summary

    per_thread = [0] * 16
    per_thread[3], per_thread[9] = 2, 1
    bad = one(
        stress.stress_errors(
            _stress_run(errors=3, errors_per_thread=per_thread, first_error_seconds=41.2), T
        )
    )
    assert bad.severity is Severity.CRITICAL and bad.category == "cpu"
    assert bad.title == "CPU load test found 3 calculation error(s)"
    assert "on 2 of 16 threads" in bad.summary and "after 41 seconds" in bad.summary
    assert any("XMP" in step for step in bad.next_checks)
    assert bad.evidence["errors"] == 3 and bad.evidence["threads_with_errors"] == 2

    power = one(
        stress.stress_errors(_stress_run(kind="power", errors=1, peak_cpu_power_w=142.0), T)
    )
    assert power.title.startswith("Power test found 1 calculation error")
    assert power.evidence["peak_cpu_power_w"] == 142.0
    # Through run_rules the plural is tidied.
    findings, _, _ = run_rules(_stress_run(errors=1), T)
    assert any(f.title == "CPU load test found 1 calculation error" for f in findings)
    # A hostile per-thread list is ignored, not trusted.
    odd = one(
        stress.stress_errors(_stress_run(errors=2, errors_per_thread=["a", None, -3, 1e99]), T)
    )
    assert odd.severity is Severity.CRITICAL and "threads_with_errors" not in odd.evidence
    assert " threads" not in odd.summary


def test_a_load_test_run_is_not_judged_as_a_game_capture():
    # The monitor's load tests (mode "stress") have sensors but no frames. A
    # CPU load test leaves the graphics card idle and a power test runs it
    # flat out, so the frame-rate checks and the idle-capture note would
    # tell the technician to start a game or lower the render scale.
    from pcdoctor_analysis.analyze import analyze_run

    for kind, gpu in (("cpu", 2.0), ("cpu", 40.0), ("power", 99.0)):
        run = _stress_run(kind=kind)
        run.sensors = make_sensors(
            gpu_load_pct=[gpu] * 30,
            cpu_load_pct=[100.0] * 30,
            cpu_core_max_load_pct=[100.0] * 30,
        )
        assert performance.gpu_limited(run, T) is None, kind
        assert performance.cpu_limited(run, T) is None, kind
        result = analyze_run(run, T)
        assert not any(f.code.startswith("performance.") for f in result.findings), kind
        assert not any("idle" in note for note in result.notes), kind
        assert any(f.code == "cpu.stress_errors" for f in result.findings)


def test_stress_errors_names_the_load_test_version():
    # Load test version 2 (2026-12-19) is a much heavier load than version 1,
    # whose runs carry no load_version: the scores are not comparable.
    from pcdoctor_analysis.rules import stress

    old = one(stress.stress_errors(_stress_run(), T))
    assert old.evidence["load_version"] == 1
    assert "(load test version 1)" in old.summary
    assert "load" not in old.evidence and "load_lanes" not in old.evidence
    new = one(stress.stress_errors(_stress_run(load_version=2, load="vector4", load_lanes=4), T))
    assert new.evidence["load_version"] == 2
    assert new.evidence["load"] == "vector4" and new.evidence["load_lanes"] == 4
    assert "812 work units per second (load test version 2)." in new.summary
    assert any("same load test version" in step for step in new.next_checks)
    # Junk is left out, not passed on.
    odd = one(stress.stress_errors(_stress_run(load_version="2", load="turbo", load_lanes=4096), T))
    assert "load_version" not in odd.evidence
    assert "load" not in odd.evidence and "load_lanes" not in odd.evidence
    assert "load test version" not in odd.summary
    assert "load_version" not in one(stress.stress_errors(_stress_run(load_version=0), T)).evidence


def test_stress_errors_does_not_trust_a_per_thread_list_that_disagrees():
    from pcdoctor_analysis.rules import stress

    # More threads with errors than threads, or a list that does not add up
    # to the total: no "on 5 of 2 threads" in the text.
    wrong = one(
        stress.stress_errors(_stress_run(errors=5, threads=2, errors_per_thread=[1] * 5), T)
    )
    assert "of 2 threads" not in wrong.summary
    assert "threads_with_errors" not in wrong.evidence
    short = one(stress.stress_errors(_stress_run(errors=9, errors_per_thread=[1, 1] + [0] * 14), T))
    assert "threads_with_errors" not in short.evidence
    # A clean total with errors in the list stays a clean result, and the list
    # is not passed on as evidence of anything.
    clean = one(stress.stress_errors(_stress_run(errors_per_thread=[3] + [0] * 15), T))
    assert clean.severity is Severity.INFO
    assert "threads_with_errors" not in clean.evidence
    # A first-error time on a clean run, a negative score or thread count.
    odd = one(
        stress.stress_errors(
            _stress_run(first_error_seconds=12.0, units_per_second=-5, threads=-1), T
        )
    )
    assert odd.severity is Severity.INFO
    assert "first_error_seconds" not in odd.evidence
    assert "Score" not in odd.summary
    assert "threads" not in odd.evidence
    # The reference itself came out two ways at the start: one error at 0 s.
    start = one(
        stress.stress_errors(
            _stress_run(errors=1, errors_per_thread=[1] + [0] * 15, first_error_seconds=0.0), T
        )
    )
    assert start.severity is Severity.CRITICAL
    assert "on 1 of 16 threads" in start.summary and "after 0 seconds" in start.summary
