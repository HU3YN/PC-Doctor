# fuzz

Property-based fuzz tests (Python, [Hypothesis](https://hypothesis.readthedocs.io))
for the code that reads files from strangers, plus one Go fuzz target in
`upload-service/`. **Fuzz only this project's own code, on your own machines.**
Nothing here talks to the network or to a service someone else runs.

## What is fuzzed

| Test file | Code under test | What must always hold |
|---|---|---|
| `test_fuzz_ingest.py` | `api/pcdoctor_api/services/ingest.py`, `unpack` | Only `UploadError` is raised; nothing is written outside the destination folder (an audit hook records every file opened for writing); only the allow-listed run file names appear, with no folders; the bytes written never pass `max_unpacked_mb` (set to 1 MB). Inputs: random bytes, random bytes after a zip signature, hand-built hostile zips (`../` and `..\` traversal, absolute and drive-letter paths, backslashes, duplicate and case-duplicate names, 201+ entries, a 2 MB zip bomb with a lying declared size, the encrypted flag bit, unsupported compression methods, bad CRCs, names that are not UTF-8), and a bare CSV over the limit |
| `test_fuzz_loader.py` | `workers/pcdoctor_analysis/loader.py` and `analyze.py` | A run folder with any bytes in any file loads and analyses without an exception, no check inside the rules engine crashes, the result can be stored as JSON (no NaN or inf), every finding has its required fields (code, category, severity, title, summary, next_checks, evidence, error_codes), and reading writes nothing. `test_loader_with_hostile_optional_fields` keeps the rest of a sample run valid and sets the optional fields added later (see below) to plausible or hostile values |
| `test_fuzz_presentmon.py` | `workers/pcdoctor_analysis/presentmon.py` | Returns `FrameData` or raises `PresentMonError`; frame times positive and finite; stats and chart series finite; frames over `long_gap_ms` are left out of the stats (never counted twice), and the gap list is finite |
| `test_fuzz_stutter_rules.py` | `workers/pcdoctor_analysis/rules/performance.py`: `stutter`, `one_burst`, `hitches_apart`, `burst_note` (rules 2026.12.4) | On frame sequences built from steady play, menus, single hitches, bursts, alt-tab gaps and small spikes: never raises; the stutter finding and the burst note never both appear; hitches at separate times always give the finding; one burst and hitches at separate times are never both true; a burst found stays within its limits (span, smooth play after it) |
| `test_fuzz_sensors.py` | `workers/pcdoctor_analysis/sensors.py` | Returns `SensorData` or raises `OSError`/`ValueError`; one value per sample in every column; readings in range; summary finite |
| `test_fuzz_startup.py` | `api/pcdoctor_api/routers/runs.py`, `startup_facts`, and `workers/pcdoctor_analysis/rules/startup.py` | On hostile `specs.startup`: never raises; only the documented keys, each of its documented type, no NaN or inf, at most 150 items and 20 busy programs; the four `os.*` startup rules never raise and their findings store as JSON |
| `test_fuzz_errortext.py` | `workers/pcdoctor_analysis/errortext.py`, `interpret` | Never raises, never invents a stop code or driver that is not in the text, stays fast on long repetitive text |
| `upload-service/archive_test.go`, `FuzzCleanRun` | `upload-service/archive.go`, `CleanRun` | Never panics, never emits a file name outside the known list, never accepts an upload with no files |

`strategies.py` builds the inputs (valid sample runs from
`workers/pcdoctor_analysis/synth.py`, broken a little; zips built byte by
byte so every field can lie). `harness.py` has the write-recording sandbox and
the checks every analysis result must pass.

### Optional fields added later

`strategies.with_optional_fields` sets the fields from `docs/run-format.md`
"Optional fields added later" on a seed document, each one missing, valid, or
hostile (wrong type, NaN/inf, huge numbers, empty or unicode strings, nested
junk): `specs.displays[]`, `memory.modules[].bank`,
`disks.physical_disks[].bus_type` and `.number`, `capture.load_at_start`
(with `drawing_process`, `drawing_3d_pct`), `capture.temperature_driver`,
`capture.overhead`, `capture.foreground`, `capture.presentmon.gpu_busy_seconds`,
`.other_programs`, `.picked_by` and `.more_frames_elsewhere`, and from
collector 1.0.7 and 1.0.8 `specs.device_problems`, `specs.page_file`,
`specs.restart_pending`, `specs.os.uptime_hours` and
`disks.volumes[].disk_number`, and from 1.0.9 `manifest.memory_test`,
`manifest.stress_test` and `manifest.disk_test` (with its `results`,
`io_error` and `health`) and `specs.startup` (with its `items` and
`processes`). `json_file` mixes these in, so every
loader test sees them. For the CSV files, `presentmon_modes_and_gaps` sets
`PresentMode` to values like `Composed: Flip` and junk, puts frame gaps over
1000 ms (and NaN, inf, negative) into the frame-time columns and cuts the
frames off early; `sensors_with_foreground` adds a `game_foreground` column of
1, 0, empty or junk. When a new optional field is added to the format, add it
to `with_optional_fields` in the same change.

## Running

From the repository root, with the venv active (`hypothesis` installed):

```sh
# Short run (the default "ci" profile: 100 inputs per property, about 10 s here)
pytest -c fuzz/pytest.ini fuzz

# Long run ("long" profile: 5,000 inputs per property, about 6 minutes here)
PCDOCTOR_FUZZ_PROFILE=long pytest -c fuzz/pytest.ini fuzz --hypothesis-show-statistics

# Any number of inputs per property
PCDOCTOR_FUZZ_EXAMPLES=20000 pytest -c fuzz/pytest.ini fuzz

# Go: fuzz the upload service's zip cleaner for 60 seconds
cd upload-service && go test -run xxx -fuzz=FuzzCleanRun -fuzztime=60s .
```

`--hypothesis-show-statistics` prints, per test, how many inputs ran
("N passing, M failing, and K invalid test cases"); that is where the counts
in the table below come from.

## When a test finds a crash

1. Hypothesis shrinks the input and prints it, plus a
   `@reproduce_failure(...)` line. It also saves it in `.hypothesis/` (git
   ignored), so the next run tries it first. Go saves the input under
   `upload-service/testdata/fuzz/FuzzCleanRun/`; keep that file, it becomes a
   permanent seed.
2. Write the smallest input as a normal regression test: `workers/tests/test_fuzz_regressions.py`
   for the parsers and rules, `api/tests/test_ingest_regressions.py` for
   `unpack`. Check that it fails before the fix.
3. Fix the code under test, not the property. Run the regression test, the
   unit tests, and the fuzz tests again.
4. If a bug cannot be fixed now, list it in `known_bugs.py` (type and message
   piece) so the fuzz tests keep looking for the *next* bug, and run with
   `PCDOCTOR_FUZZ_STRICT=1` to see it again. The list is empty today.
5. Add a row to the table below.

## Results

Measured on 2026-11-14 in the cloud build container (4 CPUs, Python 3.13,
Hypothesis 6.170.15, Go 1.24.7). "Inputs run" is passing plus failing test
cases from Hypothesis' statistics (invalid, filtered-out cases not counted),
or `execs` from the Go fuzzer.

| Run | Inputs run | Time | Crashes / wrong results found | Fixed |
|---|---|---|---|---|
| Short runs while writing the tests (default 100-200 per property) | not counted | under 1 min each | 9 (bugs 1-9 below) | 9 |
| Python, `long` profile, run 1 | 80,485 | 6 min 11 s | 1 new (bug 10) | 1 |
| Python, `long` profile, run 2 (after all fixes) | 80,704 | 5 min 34 s | 0 | - |
| Go, `FuzzCleanRun`, 60 s | 1,115,863 | 61 s | 0 | - |
| Python, `long` profile, 2026-12-02 (code as of a8aed9e; Hypothesis 6.170.27, Python 3.13.18) | 85,704 (19 properties; two ran out of new cases at 480 and 224) | 10 min 27 s (the Go run below shared the 4 CPUs for 2 min) | 0 | - |
| Go, `FuzzCleanRun`, 60 s, 2026-12-02 (go1.26.11) | 1,138,092 | 61 s | 0 | - |
| Python, `long` profile, `test_fuzz_stutter_rules.py` only, 2026-12-08 (rules 2026.12.3; Hypothesis 6.170.33, Python 3.13.18) | 5,000 (479 invalid not counted). Outcomes: 36% stutter by rate or lows, 24% hitches apart, 16% not judged, 13% smooth, 2% one burst | 4 min 23 s | 0 | - |
| The same after rules 2026.12.4 (play-time spans, note only when the verdict changed), 2026-12-08 | 5,000 (467 invalid not counted). Outcomes: 35% stutter by rate or lows, 24% hitches apart, 16% not judged, 13% smooth, 2% one burst | 4 min 30 s | 0 | - |
| `test_loader_with_hostile_optional_fields` only, 20,000 inputs, 2026-12-15, with the collector 1.0.7/1.0.8 fields added (rules 2026.12.13; Hypothesis 6.170.33, Python 3.13.18) | 13,563 before it stopped on the first failure | not timed | 1 new (bug 11) | 1 |
| The same after the fix | 19,986 (2,056 invalid not counted) | 20 min 51 s | 0 | - |
| `test_fuzz_ingest.py`, `long` profile, 2026-12-15 (after the huge-index refusal and the duplicate-file change) | 40,704 (9 properties; two ran out of new cases at 480 and 224) | 1 min 43 s | 0 | - |
| Go, `FuzzCleanRun`, 60 s, 2026-12-15 (go1.26.12, after the read-from-disk change) | 791,351 | 62 s | 0 | - |

The bugs, each with a regression test (`W` = `workers/tests/test_fuzz_regressions.py`,
`A` = `api/tests/test_ingest_regressions.py`):

1. `presentmon.py`: a field over the csv module's 131,072-character limit
   raised `_csv.Error`, which the loader did not catch, so the upload failed
   with a server error. Now a `PresentMonError`. (W)
2. `sensors.py`: the same for `sensors.csv`. Now a `ValueError`, which the
   loader turns into a note. (W)
3. `sensors.py`: `inf` was accepted as a number, so `elapsed_s` held
   infinity and the result could not be stored as JSON. (W)
4. `sensors.py`: a column named twice got two values per sample. (W)
5. `rules/storage.py` and `rules/system.py`, `_number`: a 400-digit integer
   in `disks.json` raised `OverflowError` (the "Drive temperature" check
   crashed), and `"1e999"`/`"nan"` became inf/NaN in the result. (W)
6. `loader.py`: an event `id` that is a list or object made the WHEA and
   storage checks crash (`unhashable type`). Non-integer ids are now `None`. (W)
7. `ingest.unpack`: a zip entry name that is not valid UTF-8 but flagged as
   UTF-8 raised `UnicodeDecodeError` (a 500, not a 400). (A)
8. `ingest.unpack`: damaged entries raised `BadZipFile` (bad CRC) while
   reading; the same path also let `NotImplementedError` (unsupported
   compression) and `zlib.error`/`OSError` (corrupt data) out.
   All are now `UploadError`, and the encrypted-entry check runs before any
   file is written. (A)
9. `ingest.unpack`: a bare PresentMon `.csv` was written whatever its size,
   ignoring `max_unpacked_mb`. (A)
10. `presentmon.py`: a frame time of `5e-324` (1000 / it is inf) or `1e308`
    (two of them sum to inf) put infinity into the frame statistics. Frame
    times outside 0.001 ms - 1 hour are now skipped. (W)
11. `loader.py`: JSON's non-standard `NaN` and `Infinity`, and numbers too
    big for a float (`1e999`), were read as NaN or infinity. Found
    2026-12-15 once the 1.0.7 fields were fuzzed: `page_file.automatic` of
    `NaN` went straight into the evidence of "Windows has no page file", so
    the result could not be stored as JSON. The loader now reads all three
    as `null`, for every file and field at once. (W)
12. `rules/startup.py`, `item_from`: a list or object as a startup item's
    `source`, `folder` or `signature` raised `TypeError` (unhashable) in the
    set lookup. Found 2026-12-16 by `test_fuzz_startup.py` before the
    feature was merged; these fields must now be text. (regression test in
    `workers/tests/test_startup.py`)
