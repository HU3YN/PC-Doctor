// Realistic GET /api/bench replies for the tests (idle, each kind running,
// a workup with steps, waiting for Windows, finished). Test-only.
import type { BenchInfo, BenchJob, BenchProgress, BenchStatus } from "./api";

export const HISTORY: BenchStatus["history"] = [
  { id: "h1", kind: "check", label: "Check this PC", finished_at: "2026-12-20T09:12:00Z", state: "done", run_id: "abc123", run_url: "/runs/abc123" },
  { id: "h2", kind: "memory", label: "Memory test", finished_at: "2026-12-20T08:40:00Z", state: "stopped", run_id: "mem7", run_url: "/runs/mem7" },
  { id: "h3", kind: "disk", label: "Disk test (C:, 1 GB)", finished_at: "2026-12-19T17:05:00Z", state: "failed", run_id: null, run_url: null },
];

export function status(job: BenchJob | null, busy = job !== null && ["running", "waiting_for_admin", "uploading"].includes(job.state)): BenchInfo {
  return {
    available: true,
    can_start: true,
    status: { v: 1, updated_at: "2026-12-20T10:00:00Z", app_version: "1.9.0", busy, job, history: HISTORY },
  };
}

export const IDLE = status(null);
export const UNAVAILABLE: BenchInfo = { available: false, can_start: false, status: null };

export function progress(kind: BenchProgress["kind"], extra: Partial<BenchProgress>): BenchProgress {
  return { v: 1, kind, phase: "", percent: null, elapsed_s: 0, remaining_s: null, live: null, done: false, ...extra };
}

export function job(extra: Partial<BenchJob>): BenchJob {
  return {
    id: "job-1",
    kind: "cpu",
    label: "CPU load test",
    started_at: "2026-12-20T09:58:00Z",
    state: "running",
    progress: null,
    run_id: null,
    run_url: null,
    error: null,
    steps: null,
    ...extra,
  };
}

export const CPU = status(
  job({
    progress: progress("cpu", {
      phase: "Full load on every thread",
      percent: 41,
      elapsed_s: 123,
      remaining_s: 177,
      live: { threads: 16, units_per_s: 51234, errors: 0, cpu_temp_c: 78.4, cpu_power_w: 142.6, cpu_clock_mhz: 4850, load: "vector" },
    }),
  }),
);

export const CPU_HOT = status(
  job({
    progress: progress("cpu", {
      phase: "Full load on every thread",
      percent: 70,
      elapsed_s: 210,
      remaining_s: 90,
      live: { threads: 16, units_per_s: 40100, errors: 2, cpu_temp_c: 96, cpu_power_w: 155, cpu_clock_mhz: 3900, load: "vector" },
    }),
  }),
);

export const MEMORY = status(
  job({
    kind: "memory",
    label: "Memory test",
    progress: progress("memory", {
      phase: "Pass 2: walking ones",
      percent: 58,
      elapsed_s: 104,
      remaining_s: 76,
      live: { pass: 2, passes_min: 3, pattern: "walking ones", gb_s: 18.4, gb_tested: 41.6, errors: 0 },
    }),
  }),
);

export const DISK = status(
  job({
    kind: "disk",
    label: "Disk test (C:, 1 GB)",
    progress: progress("disk", {
      phase: "Random reads, 32 at once",
      percent: 66,
      elapsed_s: 52,
      remaining_s: 27,
      live: { test: "rand_read_qd32", mb_s: 1843, iops: 471800, errors: 0 },
    }),
  }),
);

export const NETWORK = status(
  job({
    kind: "network",
    label: "Network test (2 minutes)",
    progress: progress("network", {
      phase: "Pinging three addresses",
      percent: 35,
      elapsed_s: 42,
      remaining_s: 78,
      live: {
        targets: [
          { name: "router", last_ms: 2.4, loss_pct: 0, median_ms: 2.1 },
          { name: "1.1.1.1", last_ms: 14, loss_pct: 0, median_ms: 13 },
          { name: "8.8.8.8", last_ms: null, loss_pct: 6.5, median_ms: 19 },
        ],
        wifi_signal_pct: 34,
      },
    }),
  }),
);

export const CHECK = status(
  job({
    kind: "check",
    label: "Check this PC",
    progress: progress("check", { phase: "Reading the event log", percent: 55, elapsed_s: 11, remaining_s: 9, live: { step: "events" } }),
  }),
);

export const MONITOR = status(
  job({
    kind: "monitor",
    label: "Monitor",
    progress: progress("cpu", {
      phase: "monitoring",
      elapsed_s: 600,
      live: { threads: 16, units_per_s: null, errors: null, cpu_temp_c: 46, cpu_power_w: 31, cpu_clock_mhz: 4300, load: null },
    }),
  }),
);

export const ADMIN = status(job({ kind: "memory", label: "Memory test", state: "waiting_for_admin" }));

export const WORKUP = status(
  job({
    id: "workup-1",
    kind: "workup",
    label: "Full bench workup",
    steps: [
      { id: "check", label: "Check this PC", state: "passed", run_id: "r1", progress: null },
      { id: "disk", label: "Disk test (C:, 1 GB)", state: "passed", run_id: "r2", progress: null },
      {
        id: "cpu",
        label: "CPU load test (2 minutes)",
        state: "running",
        run_id: null,
        progress: progress("cpu", {
          phase: "Full load on every thread",
          percent: 50,
          elapsed_s: 60,
          remaining_s: 60,
          live: { threads: 16, units_per_s: 50000, errors: 0, cpu_temp_c: 81, cpu_power_w: 140, cpu_clock_mhz: 4700, load: "vector" },
        }),
      },
      { id: "memory", label: "Memory test (quick, 3 minutes)", state: "pending", run_id: null, progress: null },
    ],
  }),
);

export const WORKUP_ADMIN = status(
  job({
    id: "workup-2",
    kind: "workup",
    label: "Full bench workup",
    state: "waiting_for_admin",
    steps: [
      { id: "check", label: "Check this PC", state: "pending", run_id: null, progress: null },
      { id: "memory", label: "Memory test (quick, 3 minutes)", state: "pending", run_id: null, progress: null },
    ],
  }),
);

export const DONE = status(
  job({
    state: "done",
    run_id: "run42",
    run_url: "/runs/run42",
    progress: progress("cpu", {
      phase: "Done",
      percent: 100,
      elapsed_s: 300,
      remaining_s: 0,
      done: true,
      outcome: "ok",
      message: "5 minutes at full load, no calculation errors.",
      zip: "PCDoctor-stress-20261220-100000.zip",
    }),
  }),
  false,
);

export const WORKUP_DONE = status(
  job({
    id: "workup-1",
    kind: "workup",
    label: "Full bench workup",
    state: "done",
    steps: [
      { id: "check", label: "Check this PC", state: "passed", run_id: "r1", progress: null },
      { id: "disk", label: "Disk test (C:, 1 GB)", state: "passed", run_id: "r2", progress: null },
      { id: "cpu", label: "CPU load test (2 minutes)", state: "failed", run_id: "r3", progress: null },
      { id: "memory", label: "Memory test (quick, 3 minutes)", state: "skipped", run_id: null, progress: null },
    ],
  }),
  false,
);
