"""Tests for dataset.py: the label definition, the generator, the split, real cases."""

from __future__ import annotations

import json

import numpy as np
import pytest
from pcdoctor_analysis import synth

import dataset as ds
from evaluate import rule_verdict

# ------------------------------------------------------------------ labels


@pytest.mark.parametrize(
    ("base", "frame", "expected"),
    [
        (16.7, 33.4, False),  # 60 FPS: 2x, but under 100 ms (not noticeable)
        (16.7, 100.0, True),  # 60 FPS: 100 ms counts
        (16.7, 67.0, False),  # the real 60 Hz capture's 67 ms frame: smooth
        (33.3, 66.6, False),  # 30 FPS: 2x, under 100 ms
        (60.0, 110.0, False),  # 17 FPS: over 100 ms, but under 2x
        (60.0, 120.0, True),  # 17 FPS: 2x and over 100 ms
        (4.17, 12.5, False),  # 240 FPS: 3x, under 100 ms
        (4.17, 100.0, True),  # 240 FPS: 100 ms
    ],
)
def test_stutter_frame_definition(base, frame, expected):
    assert bool(ds.stutter_frames(np.array([frame]), np.array([base]))[0]) is expected


def test_window_label_is_any_stutter_frame():
    base = np.full(ds.WINDOW, 16.7)
    frames = base.copy()
    assert ds.window_label(frames, base) == 0
    frames[100] = 40.0
    assert ds.window_label(frames, base) == 0
    frames[200] = 120.0
    assert ds.window_label(frames, base) == 1


def test_label_line_matches_the_rule_on_clear_cases():
    """On a steady series with clear spikes, the label and the real rule agree."""
    base = np.full(ds.WINDOW, 16.7)
    smooth = base * np.exp(np.random.default_rng(0).normal(0, 0.02, ds.WINDOW))
    spiky = smooth.copy()
    spiky[[100, 250, 400]] = 150.0
    assert ds.window_label(smooth, base) == 0 and rule_verdict(smooth) is False
    assert ds.window_label(spiky, base) == 1 and rule_verdict(spiky) is True


def test_rule_does_not_judge_short_windows():
    assert rule_verdict(np.full(100, 16.7)) is None


# --------------------------------------------------------------- generator


def test_generator_is_deterministic_and_prefix_stable():
    a = ds.make_synthetic(5, seed=3, n_frames=1024)
    b = ds.make_synthetic(20, seed=3, n_frames=1024)
    for x, y in zip(a, b[:5], strict=True):
        assert x.series_id == y.series_id and x.kind == y.kind
        np.testing.assert_array_equal(x.frame_ms, y.frame_ms)
    c = ds.make_synthetic(5, seed=4, n_frames=1024)
    assert not np.array_equal(a[0].frame_ms, c[0].frame_ms)


def test_every_kind_is_generated_and_in_range():
    series = ds.make_synthetic(len(ds.KINDS), seed=1, n_frames=2048)
    assert sorted(s.kind for s in series) == sorted(ds.KINDS)
    for s in series:
        assert s.frame_ms.min() >= ds.MIN_FRAME_MS
        # Only alt-tab series have frames over the long-gap line.
        assert (s.frame_ms.max() > ds.LONG_GAP_MS) == (s.kind == "alt_tab")
        # base frame times stay within 30-240 FPS (plus the +-10% drift), or
        # one refresh interval for the capped kinds (360 Hz down to 60 Hz * 0.985)
        assert s.base_ms.min() >= 1000 / 360 * 0.99 and s.base_ms.max() <= 1000 / 30 * 1.11


def test_hard_negatives_are_smooth_and_positives_have_stutter():
    series = ds.make_synthetic(len(ds.KINDS) * 30, seed=11, n_frames=2048)
    w = ds.to_windows(series)
    kinds = np.array(w.kinds)
    for kind in ds.HARD_NEGATIVE_KINDS:
        share = w.labels[kinds == kind].mean()
        assert share <= 0.01, f"{kind}: {share:.3f} of windows labeled stutter"
    for kind in ds.POSITIVE_KINDS:
        share = w.labels[kinds == kind].mean()
        # Not every window: events are random in place and size, some fall under the line.
        assert 0.1 <= share < 1.0, f"{kind}: {share:.3f}"


def _series_of(kind: str, count: int, seed: int, n_frames: int = 2048) -> list[ds.Series]:
    return [
        ds.synthetic_series(np.random.default_rng([seed, i]), kind, n_frames, f"{kind}-{i}")
        for i in range(count)
    ]


def test_capped_series_sit_on_one_refresh_interval_with_blips_under_the_line():
    for s in _series_of("capped_blips", 40, seed=21):
        interval = s.base_ms[0]
        assert np.all(s.base_ms == interval)
        assert any(abs(interval - 1000 / hz) / (1000 / hz) <= 0.016 for hz in ds.REFRESH_HZ)
        ratio = s.frame_ms / s.base_ms
        assert ratio.max() <= 1.95 + 1e-9  # blips are 1.3-1.95x; jitter stays well below
        assert not ds.stutter_frames(s.frame_ms, s.base_ms).any()
    w = ds.to_windows(_series_of("capped_blips", 40, seed=21))
    assert w.positives == 0
    # The blips are really there (the hard part of this hard negative).
    assert (
        sum(((s.frame_ms / s.base_ms) >= 1.3).sum() for s in _series_of("capped_blips", 40, 21))
        > 40
    )


def test_capped_stutter_frames_are_whole_intervals_over_the_line():
    for s in _series_of("capped_stutter", 40, seed=22):
        stutter = ds.stutter_frames(s.frame_ms, s.base_ms)
        assert 1 <= stutter.sum() <= 6
        k = s.frame_ms[stutter] / s.base_ms[stutter]
        np.testing.assert_allclose(k, np.floor(k), atol=0.031 * k.max())  # k * interval * (1..1.03)
        assert (s.frame_ms[stutter] - s.base_ms[stutter] >= ds.SPIKE_MIN_EXTRA_MS).all()
        # Everything that is not a stutter frame stays under 1.95x.
        assert (s.frame_ms[~stutter] / s.base_ms[~stutter]).max() <= 1.95 + 1e-9


def test_capped_blips_cover_the_real_60fps_capture():
    """The 60 fps capture of 2026-12-01: 1.7-1.95x blips, up to 43 per window, smooth.

    The generator must make blips that large and that dense, and still label
    them smooth, or the model learns that such windows are stutter.
    """
    series = _series_of("capped_blips", 60, seed=24)
    ratios = np.concatenate([s.frame_ms / s.base_ms for s in series])
    assert ((ratios >= 1.8) & (ratios < 2.0)).sum() > 100
    w = ds.to_windows(series)
    assert w.positives == 0
    blips_per_window = ((w.frames / np.median(w.frames, axis=1, keepdims=True)) >= 1.5).sum(axis=1)
    assert blips_per_window.max() >= 30
    assert (blips_per_window <= 2).any()  # sparse series still exist
    # Long-short runs: a blip two frames after another blip.
    long_ = ratios >= 1.3
    assert (long_[:-2] & long_[2:]).sum() > 50


def test_a_dense_60hz_window_just_under_2x_is_smooth():
    """Hard negative from the real capture: many 29-32 ms frames at 60 fps, none 2x."""
    base = np.full(ds.WINDOW, 1000 / 60)
    frames = base.copy()
    frames[5::12] = [29.8, 31.2, 32.5, 28.0] * (len(frames[5::12]) // 4) + [29.0] * (
        len(frames[5::12]) % 4
    )
    frames[6::12] = 4.8
    assert ds.window_label(frames, base) == 0


def test_a_real_vsync_shape_is_labeled_by_the_noticeable_line():
    """60 Hz capped: a 26 ms blip and a missed refresh (33.4 ms) are smooth; 100 ms is stutter."""
    base = np.full(ds.WINDOW, 1000 / 60)
    frames = base.copy()
    frames[[10, 200]] = [26.1, 27.5]
    frames[11] = 8.6
    assert ds.window_label(frames, base) == 0
    frames[300] = 2 * 1000 / 60
    assert ds.window_label(frames, base) == 0
    frames[400] = 6 * 1000 / 60
    assert ds.window_label(frames, base) == 1


def test_alt_tab_series_have_gaps_and_are_labeled_smooth():
    series = _series_of("alt_tab", 40, seed=23)
    for s in series:
        gaps = s.frame_ms > ds.LONG_GAP_MS
        assert 1 <= gaps.sum() <= 4
        assert (s.frame_ms[gaps] >= 1200).all() and (s.frame_ms[gaps] <= 5000).all()
    w = ds.to_windows(series)
    assert w.positives == 0
    assert w.frames.max() <= ds.LONG_GAP_MS


def test_new_kinds_are_deterministic_with_the_seed():
    for kind in ("capped_blips", "capped_stutter", "alt_tab"):
        a = _series_of(kind, 3, seed=31)
        b = _series_of(kind, 3, seed=31)
        c = _series_of(kind, 3, seed=32)
        for x, y in zip(a, b, strict=True):
            np.testing.assert_array_equal(x.frame_ms, y.frame_ms)
            np.testing.assert_array_equal(x.base_ms, y.base_ms)
        assert not np.array_equal(a[0].frame_ms, c[0].frame_ms)


# ---------------------------------------------------------------- long gaps


def test_long_gap_line_is_the_analyzers():
    from pcdoctor_analysis.model import Thresholds

    t = Thresholds()
    assert t.long_gap_ms == ds.LONG_GAP_MS
    assert (t.spike_ratio, t.spike_min_extra_ms) == (ds.SPIKE_RATIO, ds.SPIKE_MIN_EXTRA_MS)


def test_long_gaps_are_removed_before_windowing():
    rng = np.random.default_rng(0)
    frames = 16.7 * np.exp(rng.normal(0, 0.02, 3 * ds.WINDOW))
    base = np.full_like(frames, 16.7)
    frames[[100, 700, 1400]] = [2203.0, 1000.0, 2559.0]  # 1000.0 is not over the line: kept
    s = ds.Series("gappy", "alt_tab", frames, base)
    w = ds.to_windows([s], stride=1)
    assert len(w) == 3 * ds.WINDOW - 2 - ds.WINDOW + 1
    assert w.frames.max() == 1000.0  # the one frame at the line, as the analyzer keeps it
    assert not (w.frames > ds.LONG_GAP_MS).any()
    # 1000 ms is a stutter frame by the label (60x base); the gaps were not.
    labels = w.labels
    assert labels.any() and not labels.all()

    kept, kept_base = ds.drop_long_gaps(frames, base)
    assert len(kept) == len(kept_base) == len(frames) - 2
    # A series of nothing but long frames is kept whole, as compute_frame_stats does.
    only = np.full(10, 1500.0)
    assert len(ds.drop_long_gaps(only)[0]) == 10


def test_gap_removal_matches_the_analyzer_and_rule_sees_the_same_frames():
    """The model's windows and the analyzer's own frame statistics leave out the same frames."""
    from pcdoctor_analysis.presentmon import FrameData, compute_frame_stats

    rng = np.random.default_rng(1)
    frames = 16.7 * np.exp(rng.normal(0, 0.02, 2 * ds.WINDOW))
    frames[[50, 600]] = [1949.0, 2181.0]
    elapsed = np.concatenate([[0.0], np.cumsum(frames[:-1]) / 1000]).tolist()
    stats = compute_frame_stats(
        FrameData(application="x", frame_times_ms=frames.tolist(), elapsed_s=elapsed)
    )
    kept, _ = ds.drop_long_gaps(frames)
    assert stats.long_gap_count == 2 and stats.frames == len(kept)
    assert stats.frame_time_max_ms == kept.max()
    # And the rule on a gappy, otherwise smooth series: no stutter once the gaps are out.
    assert rule_verdict(kept[: ds.WINDOW]) is False


def test_unknown_kind_is_refused():
    with pytest.raises(ValueError):
        ds.synthetic_series(np.random.default_rng(0), "nope", 100, "x")


# ------------------------------------------------------------------ windows


def test_windows_shape_stride_and_short_series():
    series = ds.make_synthetic(3, seed=2, n_frames=2048)
    assert len(ds.to_windows(series)) == 3 * 4
    assert len(ds.to_windows(series, stride=ds.WINDOW // 2)) == 3 * 7
    w = ds.to_windows(series)
    assert w.frames.shape == (12, ds.WINDOW) and w.frames.dtype == np.float32
    short = ds.make_synthetic(1, seed=2, n_frames=ds.WINDOW - 1)
    assert len(ds.to_windows(short)) == 0


# -------------------------------------------------------------------- split


def test_split_is_by_series_with_no_leakage():
    config = ds.DataConfig(n_series=90, seed=5, n_frames=1024)
    series = ds.make_synthetic(config.n_series, config.seed, config.n_frames)
    train, val, test = ds.split_by_series(series, config.fractions, config.seed)
    ids = [{s.series_id for s in part} for part in (train, val, test)]
    assert not (ids[0] & ids[1]) and not (ids[0] & ids[2]) and not (ids[1] & ids[2])
    assert sum(len(i) for i in ids) == len(series)
    assert all(len(part) > 0 for part in (train, val, test))

    # And after cutting into (overlapping) windows, still no series in two parts.
    built = config.build()
    win_ids = {name: set(w.series_ids) for name, w in built.items()}
    assert not (win_ids["train"] & win_ids["val"])
    assert not (win_ids["train"] & win_ids["test"])
    assert not (win_ids["val"] & win_ids["test"])
    np.testing.assert_array_equal(config.test_windows().frames, built["test"].frames)


def test_split_does_not_depend_on_order():
    series = ds.make_synthetic(40, seed=6, n_frames=600)
    a = ds.split_by_series(series, seed=6)
    b = ds.split_by_series(series[::-1], seed=6)
    for x, y in zip(a, b, strict=True):
        assert {s.series_id for s in x} == {s.series_id for s in y}


def test_data_config_round_trips_through_json():
    config = ds.DataConfig(n_series=10, seed=9)
    again = ds.DataConfig.from_dict(json.loads(json.dumps(config.to_dict())))
    assert again == config


# --------------------------------------------------------------- real cases


def _case(root, name, sample, label):
    folder = sample.write(root / name)
    (folder / "label.json").write_text(json.dumps(label), encoding="utf-8")


def test_real_case_loader_with_fake_cases(tmp_path):
    # Real-format run folders, made by the analysis package's own sample generator.
    _case(tmp_path, "a_stutter", synth.stutter_vram(), {"expected": ["performance.stutter"]})
    _case(
        tmp_path, "b_smooth", synth.healthy(), {"expected": [], "must_not": ["performance.stutter"]}
    )
    # Says nothing about stutter: skipped.
    _case(tmp_path, "c_other", synth.healthy(), {"expected": ["thermal.cpu_hot"]})
    # No frame times at all: skipped.
    _case(tmp_path, "d_noframes", synth.whea_bluescreens(), {"expected": ["performance.stutter"]})

    cases = ds.load_real_cases(tmp_path)
    assert [(c.series_id, c.label) for c in cases] == [("real-a_stutter", 1), ("real-b_smooth", 0)]
    for c in cases:
        assert c.source == "real" and c.base_ms is None and len(c.frame_ms) > ds.WINDOW
        assert c.frame_ms.min() >= ds.MIN_FRAME_MS
    w = ds.to_windows(cases)
    assert len(w) > 0
    assert set(w.labels[np.array(w.series_ids) == "real-a_stutter"]) == {1}
    assert set(w.labels[np.array(w.series_ids) == "real-b_smooth"]) == {0}


def test_no_real_cases_is_fine(tmp_path):
    assert ds.load_real_cases(tmp_path) == []
    assert ds.load_real_cases(tmp_path / "missing") == []


def test_real_case_keeps_long_gaps_and_windows_leave_them_out(tmp_path, monkeypatch):
    """No 1000 ms clip any more: a 2.5 s alt-tab gap reaches to_windows and is removed there."""
    import pcdoctor_analysis
    from pcdoctor_analysis.loader import RunData
    from pcdoctor_analysis.presentmon import FrameData

    rng = np.random.default_rng(2)
    frames = (16.7 * np.exp(rng.normal(0, 0.02, 2 * ds.WINDOW))).tolist()
    frames[300] = 2559.0
    elapsed = np.concatenate([[0.0], np.cumsum(frames[:-1]) / 1000]).tolist()
    run = RunData(frames=FrameData(application="g", frame_times_ms=frames, elapsed_s=elapsed))
    monkeypatch.setattr(pcdoctor_analysis, "load_run_dir", lambda _folder: run)
    (tmp_path / "gap").mkdir()
    (tmp_path / "gap" / "label.json").write_text(json.dumps({"must_not": ["performance.stutter"]}))

    (case,) = ds.load_real_cases(tmp_path)
    assert case.frame_ms.max() == 2559.0
    w = ds.to_windows([case])
    assert len(w) == 1 and w.frames.max() < 100
    assert rule_verdict(w.frames[0]) is False
