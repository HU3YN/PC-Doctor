# ml/frames - a frame-time stutter model (Phase 5 and 8)

A small PyTorch 1-D CNN that reads a window of 512 frame times and says
"stutter" or "smooth". It is compared with the rules engine's own
`performance.stutter` rule on the same windows, exported to ONNX, and timed.

**Status: plumbing only.** It is trained and scored on synthetic data, and
checked on 9 real labeled captures (one game, one PC): 9 of 9 on whole runs
(2026-12-13; the ninth was not in view when anything was tuned; 5 of 7 before
the one-burst rule below).
That is not a measured accuracy. See
[Plumbing checks, not results](#plumbing-checks-not-results),
[First real capture](#first-real-capture-one-case-not-an-accuracy-figure) and
[Not verified](#not-verified).

## Files

| File | What it does |
|---|---|
| `dataset.py` | Synthetic frame-time generator, the label definition, the real-case loader (`eval/cases/`), the split by series, and cutting series into windows (long gaps removed first) |
| `model.py` | `FrameCNN` (about 8,000 weights) and its input normalisation |
| `metrics.py` | Counts (N of M), precision and recall, the same for the model and the rule |
| `train.py` | Trains with a fixed seed. Writes `out/model.pt` and `out/model_card.json` |
| `evaluate.py` | Model **and** the real `performance.stutter` rule on the same held-out windows; `--real-only` |
| `export_onnx.py` | Writes `out/model.onnx` and checks ONNX Runtime matches PyTorch (synthetic windows plus a few edge cases: zeros, a flat window, one 950 ms hitch) |
| `benchmark.py` | PyTorch vs ONNX Runtime, CPU (and GPU if present), batch 1/8/64/256, median and p95; every engine's answers checked against PyTorch on the CPU |
| `tests/` | pytest, about 5-20 s on a CPU |

`out/` and `.venv/` are git-ignored.

## Set-up

Use a separate virtual environment here. Do not install torch into the repo's
shared `.venv`.

```bash
cd ml/frames
python -m venv .venv
# Linux:   . .venv/bin/activate        Windows:  .venv\Scripts\activate
pip install torch --index-url https://download.pytorch.org/whl/cpu   # CPU-only torch, ~200 MB
pip install -r requirements.txt -e ../../workers
```

Without the CPU index, `pip install torch` on Linux also downloads the CUDA
libraries, several GB. On Windows the default wheel is CPU-only. For a GPU,
use the CUDA index from pytorch.org instead.

## Run

**On Windows, one command** sets everything up and times it (GPU included
when there is an NVIDIA card), from the repository folder:

```powershell
powershell -ExecutionPolicy Bypass -File ml\frames\Run-Benchmark.ps1            # CUDA 12.8 PyTorch + onnxruntime-gpu
powershell -ExecutionPolicy Bypass -File ml\frames\Run-Benchmark.ps1 -CpuOnly   # smaller download, no GPU
```

It installs into `ml\frames\.venv` only, trains if there are no weights,
exports and checks ONNX, runs `benchmark.py --repeats 200`, and writes
`out\benchmark.md` (`summary.py`): a table for `docs/results.md` that names
the hardware only and lists any engine that could not run, with the reason.
ONNX Runtime asked for CUDA but unable to load it runs on the CPU and only
warns; the benchmark checks which engine really ran, so such timings are
never labelled GPU. Each timed engine's answers are also compared with
PyTorch on the CPU (within 0.01 of a logit, `max_abs_diff` in the report);
an engine that answers differently, for example from an `out/model.onnx`
exported from older weights, is listed as not run instead of timed. CI runs
it `-CpuOnly` on GitHub's Windows runner.

By hand, from `ml/frames/`:

```bash
python train.py                     # under a minute on a 4-core CPU; --series/--epochs to change size
python evaluate.py                  # synthetic held-out set, plus eval/cases if there are any
python evaluate.py --real-only      # only real captures - the only number worth quoting
python export_onnx.py               # out/model.onnx, exit code 1 if ONNX Runtime disagrees
python benchmark.py                 # out/benchmark.json; --repeats 200 for steadier numbers
python -m pytest -q                 # tests
```

`train.py --threads N` sets how many CPU threads PyTorch uses (default 2, so it
does not take over a shared machine). `benchmark.py --threads 1 2` sets which
thread counts are timed (default: 1 and all cores).

## How it works

### The label

The generator knows each frame's *base* time: what the frame would take with no
stutter. A frame is a **stutter frame** when it took **at least 2x the base,
at least 8 ms longer, and at least 100 ms in all**. A window is **stutter** if
it contains at least one stutter frame.

The first two are the numbers the rule uses for a spike (`spike_ratio`,
`spike_min_extra_ms` in `workers/pcdoctor_analysis/model.py`). The 100 ms
(`NOTICEABLE_MS`) is the owner's definition, given on 2026-12-01: stutter is a
noticeable frame drop, and only a hitch of around 100 ms is noticeable. Their
labels agree (single 53 and 67 ms frames at 60 Hz: smooth; 42 frames of
100-504 ms: stutter). Published studies, read only as search summaries, put a
just-noticeable single spike at about 50-75 ms, so 100 ms is at the strict
end. The rule judges a whole capture by spikes per minute, with no such
floor there; since rules 2026.12.2 and 2026.12.3 it also uses 100 ms hitches
for the one-burst and separate-hitches tests (docs/rules.md).

The rule has to *estimate* the base from the median of the previous 30
frames. The generator *knows* it. So the label is not "what the rule says". If
it were, the rule would score 100% and the comparison would be meaningless.

What follows from that:

- A change of frame rate (a new scene) is **not** stutter, because the base
  changes too. The rule still counts the first frame of the new level as one
  spike, and on a short window one spike is enough to fire it. That is where
  its false alarms on `fps_changes` come from.
- At 50 FPS and over the 100 ms floor decides, at any frame rate. On windows
  the rule also flags shorter 2x spikes (a missed refresh at 60 Hz, 33 ms),
  which the label calls smooth: most of its window false alarms now
  (`tiny_blip`, `pacing_judder`, `hitches` under 100 ms) are that.
- Windows are 512 frames because the rule will not judge fewer than 300. On a
  window of 2-17 s, one spike is over the rule's "4 per minute" line, so on
  these windows both mean "at least one felt spike".

### Synthetic kinds

Base frame rates are 30-240 FPS with a slow drift, log-normal jitter, and
sometimes sudden changes of frame rate. On top of that, each series is one kind:

- **Usually stutter:** `hitches` (isolated long frames), `periodic_spikes`,
  `bursts` (3-12 slow frames in a row). Event sizes are drawn around the line
  (up to 950 ms, under the long-gap line), so some fall below it and those
  windows are labeled smooth.
- **Usually stutter, capped:** `capped_stutter` - a fixed-cap series (below)
  with 1-6 frames that waited whole refresh intervals, at least 100 ms in all
  (6 intervals at 60 Hz, 36 at 360 Hz).
- **Hard negatives:** `noisy_smooth` (8-15% jitter), `fps_changes`,
  `tiny_blip` (one long frame under the line), `mild_pacing` (1.15-1.7x),
  `pacing_judder` (every 2nd-4th frame 1.6-3.5x long, kept under 100 ms: by
  the owner's definition uneven pacing is not stutter), `capped_blips` and
  `alt_tab` (below).
- `smooth`.

`capped_blips` is a game held at a V-sync or frame-limiter cap: the base is
flat at one refresh interval of 60, 120, 144, 165, 240 or 360 Hz (sometimes up
to 1.5% under, like a 59.94 Hz mode), jitter is small (0.5-4%), and single
frames come in 1.3-1.95x long, 0.5-90 per 1,000 frames depending on the
series. About a third are followed by a short frame that makes up the time
(the real 60 Hz capture has 26.1 ms then 8.6 ms), and some series have short
long-short runs (27.9, 4.4, 29.8, 4.8, 28.0 ms in the real 60 fps capture).
Under 2x, so smooth by the label. Until 2026-12-01 the blips stopped at 1.7x
and 8 per 1,000 frames, and the model called the real 60 fps capture
(1.7-1.95x, up to 43 per window) stutter. `alt_tab` is a smooth series (capped or not, half
each) with 1-4 single frames of 1.2-5 s: the player alt-tabbed away. It is
labeled by the frames around the gaps, so smooth.

### Long gaps

A frame over 1000 ms is a *long gap*, not a frame: the game stopped presenting
(alt-tab, minimised). The analyzer leaves these out of every frame statistic
and reports them separately (`Thresholds.long_gap_ms`, `compute_frame_stats`
in `workers/pcdoctor_analysis/presentmon.py`). `to_windows` does the same:
it removes them from each series before cutting windows (the frames either
side become neighbours), so training, `evaluate.py`, the real cases and the
rule in `evaluate.py` all see the same frames the analyzer judges. Callers of
the ONNX file must do the same before windowing. `LONG_GAP_MS` in
`dataset.py` is checked against `Thresholds` by a test. The old 1000 ms clip
is gone: a gap clipped to exactly 1000 ms looked like a one-second freeze to
the model and was no longer "over 1000 ms" for the analyzer's gap handling.
Frames are still raised to at least 0.5 ms (no log of 0).

### Split

Windows from one series look alike. The split is done on **whole series**
(hashed id -> train 70% / val 15% / test 15%), and only after that are series
cut into windows. The training windows overlap; validation and test windows
do not. `tests/test_dataset.py` checks that no series appears in two parts.

### Real cases

`load_real_cases` reads `eval/cases/<name>/` (a collector run folder plus
`label.json`, the format `eval/run_eval.py` uses). It reads frame times with
the analysis package's own loader, unclipped; long gaps are removed when the
series is cut into windows. The label is 1 if `performance.stutter` is
in `expected` and 0 if it is in `must_not`. Other cases are skipped. The label
covers the whole capture, so `evaluate.py --real-only` reports two views:

- **Per case:** the model says "stutter" if any window does, unless the flagged
  windows are one burst: within 60 s from the first's start to the last's end,
  with at least 2 minutes of windows after it, none flagged
  (`evaluate.whole_run_stutter`, the analyzer's one-burst rule, docs/rules.md).
  The rule runs once on the whole capture, as the analyzer does.
- **Per window:** each window inherits its case's label, which is rough.

Real cases are not used for training.

### The model

The input is raw milliseconds. The normalisation is inside the model, so the
ONNX file takes raw milliseconds too:

- channel 0 = `log(frame / window median)`: the shape, the same at any FPS
- channel 1 = `log(frame / 16.7 ms)`: the absolute size, needed for the 100 ms floor

Then three Conv1d layers with ReLU and one max-pool, global max and mean
pooling, and one linear layer that outputs a logit. `sigmoid(logit) >= 0.5`
means stutter. The loss is `BCEWithLogitsLoss` with `pos_weight` because
stutter windows are the minority, the optimiser is Adam, and the epoch with the
lowest validation loss is kept.

### The rule in `evaluate.py`

`rule_verdict` builds a `RunData` with a `FrameData` from the window's frame
times. It then calls the function registered as `performance.stutter` (looked
up by code in `pcdoctor_analysis.rules`), with default `Thresholds`. Nothing is
re-implemented. Like the model, the rule sees only the window, with no frames
before it.

## Plumbing checks, not results

**Every number below is a PLUMBING CHECK.** The scores come from synthetic
data that was written together with the label and the model. They prove the
scripts run and fit together. They are not the model's accuracy and must not
be quoted as results. The timings come from a shared 4-vCPU cloud VM with
other jobs running on it, so they prove that `benchmark.py` works and nothing
more.

Run of 2026-12-01, with the 100 ms "noticeable" floor and the wider capped
blips (defaults, 18 s on a 4-vCPU cloud container, CPU only, torch
2.15.0+cpu):

```text
train  6776 windows / val 704, 53 stutter / test 454, 69   (series split 70/15/15)
Synthetic test set: 454 windows from 57 series (PLUMBING CHECK - not a result)
  model  caught 69 of 69 stutter windows, false alarms on 1 of 385 smooth windows
  rule   caught 69 of 69 stutter windows, false alarms on 23 of 385 smooth windows
  (rule false alarms are mostly 2x spikes under 100 ms: 7 tiny_blip,
   7 pacing_judder, 5 hitches; the rule has no 100 ms floor)
ONNX Runtime vs PyTorch on 63 windows: max |difference| 3.81e-06 -> MATCH
```

Run of 2026-11-30, after the capped / alt-tab kinds and gap removal
(`train.py` defaults: 600 series, 8 epochs, seed 1234, 2 threads; 17-19 s on a
4-vCPU cloud container, CPU only; two runs gave identical weights):

```text
train  6776 windows, 1370 stutter / val 702, 66 / test 450, 87   (series split 70/15/15)
Synthetic test set: 450 windows from 57 series (PLUMBING CHECK - not a result)
  model  caught 87 of 87 stutter windows, false alarms on 1 of 363 smooth windows
  rule   caught 87 of 87 stutter windows, false alarms on 5 of 363 smooth windows
  model and rule agree on 444 of 450 windows
  (rule false alarms: 2 on fps_changes, 1 each on bursts, smooth, tiny_blip;
   model: 1 on pacing_judder; none on capped_blips 0/24 or alt_tab 0/42)
ONNX Runtime vs PyTorch on 63 windows: max |difference| 7.63e-06 (allowed 1e-4) -> MATCH
```

The benchmark was re-run on 2026-12-08 (docs/results.md, "Model speed");
the model's shape did not change. Run of 2026-11-14, before those changes:

```text
train  6810 windows, 1339 stutter / val 712, 158 / test 456, 123   (series split 70/15/15)
Synthetic test set: 456 windows from 57 series (PLUMBING CHECK - not a result)
  model  caught 123 of 123 stutter windows, false alarms on 3 of 333 smooth windows
  rule   caught 122 of 123 stutter windows, false alarms on 3 of 333 smooth windows
  model and rule agree on 449 of 456 windows
  (rule false alarms: 2 on fps_changes, 1 on smooth; model: 2 on bursts, 1 on hitches)
ONNX Runtime vs PyTorch on 64 windows: max |difference| 1.14e-05 (allowed 1e-4) -> MATCH
benchmark, CPU only (no GPU), median per call, batch 1 / 256:
  pytorch      1 thread  0.33 ms / 73 ms     2 threads 0.24 ms / 35 ms
  onnxruntime  1 thread  0.12 ms / 41 ms     2 threads 0.11 ms / 25 ms
```

On the same VM, an earlier PyTorch run with 4 threads was very slow and
erratic (around 100 ms for batch 1), because other jobs were using the cores.
This shows how much a shared machine distorts timings. It says nothing about
real PCs.

## First real capture (one case, not an accuracy figure)

`eval/cases/2026-11-29-gta5-60hz-alttab`: GTA V on the owner's PC, held at
about 60 Hz, labeled `must_not: performance.stutter`. Frames are 16.1 ms
median with single 1.5-1.7x blips (25-28 ms), two single frames of 53 and
67 ms (3-4x: stutter frames by the 2x definition), and four 1.9-2.6 s
alt-tab gaps. Cut into 28 windows of 512 frames.

The model trained before 2026-11-30 (synthetic data with no capped pacing and
no gaps, and gaps clipped to 1000 ms) flagged 10 of 28 windows, the rule 5;
on the 23 windows whose largest frame was at most 30 ms the model raised 5
alarms, the rule 0. What changed, and why: the generator had no fixed-cap
pacing, so a flat 16.7 ms series with 1.5x blips looked unlike anything
smooth it had seen; and a clipped alt-tab gap looked like a one-second
freeze. So the generator gained `capped_blips`, `capped_stutter` and
`alt_tab`, and long gaps are now removed before windowing, as the analyzer
removes them. Retrained with the defaults (600 series, 8 epochs, seed 1234):

| 28 windows (gaps removed) | model before | model after | rule |
|---|---|---|---|
| windows flagged | 8 | 3 | 2 |
| on the 26 windows with no frame over 30 ms | 6 | 1 (p 0.80) | 0 |
| on the 2 windows with the 53 / 67 ms frames | 2 | 2 | 2 |
| on the 3 windows that held an alt-tab gap | 1 | 0 | 0 |
| model and rule agree | 22 of 28 | 27 of 28 | - |

("Before" here is the old model on the new gap-free windows, to separate the
two changes; with the old clipped windows it flagged 10 and the rule 5.) The
one alarm left is a window with a short cluster of uneven frames (27.3, 10.0,
22.0, 27.5, 3.5 ms) that the generator does not make. The generator was not
tuned further to this capture, because it is the only real check there is.
Per case, the model still says "stutter" for the capture (it fires on the
53/67 ms windows and on that cluster); the rule on the whole capture, gaps
left to the analyzer, says no stutter. This is one capture of one game at one
cap, scored against a whole-capture label: it shows the two known failure
modes are gone on this capture, nothing more.

## Not verified

- **Nine real labeled captures**, one game (GTA V) on one PC, labels from
  the owner (`eval/cases/`; results in docs/results.md): 9 of 9 on whole
  runs (the ninth, 2026-12-13, added after the last change to the model or
  the rules). That is a check, not an accuracy for the model or the rule. The three
  golf runs of 2026-12-07 were never used to tune the label or the
  generator, but they were in view, the 180 FPS one among them, when the
  one-burst rule (part of the model's whole-run call) was chosen. The 165 FPS
  one is the smooth capped capture the capped-blip change needed.
- **GPU tested on one card.** On the owner's RTX 5080 (2026-12-13,
  docs/results.md) both CUDA paths ran with `Run-Benchmark.ps1`: PyTorch
  2.11.0+cu128 and ONNX Runtime 1.32.0 with `onnxruntime-gpu[cuda,cudnn]`.
  The first run, without those libraries, showed ONNX Runtime falling back
  to the CPU, which the benchmark caught. No other GPU tried.
- Timings measured on one real desktop only (the owner's Ryzen 7 9800X3D and
  RTX 5080, 2026-12-13, docs/results.md); no laptop yet.
- `benchmark.py` has run on Linux and on Windows (the owner's PC, and CI's
  Windows job); its macOS code has never run.
- Training is repeatable on the same machine with the same thread count. A
  different thread count or CPU can change the last decimals, and so the
  chosen epoch.
- Whether the label definition matches what players actually feel as stutter
  is an assumption. It uses the rule's 2x and 8 ms thresholds (themselves
  starting values, docs/rules.md) and adds the owner's 100 ms floor, which
  the rule's spikes-per-minute count does not have (its one-burst and
  separate-hitches tests, since rules 2026.12.2 and 2026.12.3, do use 100 ms
  hitches).
