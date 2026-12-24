// The test center's logic, kept apart from the page so it can be tested:
// what each test is, what it can be started with, how long it takes, which
// live numbers it shows and how the page keeps a short history of them.

import type {
  BenchInfo,
  BenchJob,
  BenchKind,
  BenchLive,
  BenchOptions,
  BenchProgress,
  BenchStatus,
  BenchStepId,
} from "./api";

// ------------------------------------------------------------------ tests

export type OptionChoice<T> = { value: T; label: string };

/** One card on the page. The choices are the only ones the window accepts. */
export interface TestDefinition {
  kind: BenchKind;
  title: string;
  blurb: string;
  /** What the technician watches for while it runs. */
  watch: string;
}

export const TESTS: TestDefinition[] = [
  {
    kind: "check",
    title: "Check this PC",
    blurb: "Specs, event log, startup programs, drives and safety settings, then the diagnosis.",
    watch: "Start here on every PC.",
  },
  {
    kind: "workup",
    title: "Full bench workup",
    blurb: "The tests you tick, one after another, each saved as its own run.",
    watch: "Leave it running and come back to the results.",
  },
  {
    kind: "cpu",
    title: "CPU load test",
    blurb: "Every thread at full load, every result checked for calculation errors.",
    watch: "Watch the temperature and the error count.",
  },
  {
    kind: "power",
    title: "Power test",
    blurb: "The CPU load test while the graphics load test runs on the Monitor page.",
    watch: "Shows a power supply that cannot hold full load.",
  },
  {
    kind: "memory",
    title: "Memory test",
    blurb: "Writes and checks patterns across the free memory, whole passes at a time.",
    watch: "Any error at all means a bad stick or setting.",
  },
  {
    kind: "disk",
    title: "Disk test",
    blurb: "Reads and writes a test file: sequential speed and small random reads and writes.",
    watch: "Slow or failed reads point at the drive.",
  },
  {
    kind: "network",
    title: "Network test",
    blurb: "Pings the router and two internet addresses side by side, with Wi-Fi signal.",
    watch: "Tells a bad Wi-Fi link from a bad internet line.",
  },
  {
    kind: "monitor",
    title: "Monitor",
    blurb: "Live temperatures, loads, clocks and power, every second, until you stop it.",
    watch: "Leave it open while you game or test by hand.",
  },
];

export const KIND_TITLE: Record<BenchKind, string> = Object.fromEntries(TESTS.map((test) => [test.kind, test.title])) as Record<
  BenchKind,
  string
>;

export const DISK_SIZES: OptionChoice<1024 | 4096>[] = [
  { value: 1024, label: "1 GB" },
  { value: 4096, label: "4 GB" },
];
export const NETWORK_SECONDS: OptionChoice<number>[] = [
  { value: 120, label: "2 min" },
  { value: 600, label: "10 min" },
  { value: 1800, label: "30 min" },
];
export const LOAD_SECONDS: OptionChoice<number>[] = [
  { value: 60, label: "1 min" },
  { value: 120, label: "2 min" },
  { value: 300, label: "5 min" },
  { value: 600, label: "10 min" },
  { value: 900, label: "15 min" },
  { value: 1800, label: "30 min" },
];
export const MEMORY_DURATIONS: OptionChoice<"Quick" | "Standard">[] = [
  { value: "Quick", label: "Quick, 3 min" },
  { value: "Standard", label: "Standard, 15 min" },
];
export const WORKUP_STEPS: OptionChoice<BenchStepId>[] = [
  { value: "check", label: "Check this PC" },
  { value: "disk", label: "Disk" },
  { value: "network", label: "Network" },
  { value: "cpu", label: "CPU load" },
  { value: "memory", label: "Memory" },
];

export function defaultOptions(kind: BenchKind): BenchOptions {
  switch (kind) {
    case "disk":
      return { drive: "C", size_mb: 1024 };
    case "network":
      return { seconds: 120 };
    case "cpu":
    case "power":
      return { seconds: 300, temps: true };
    case "memory":
      return { duration: "Quick" };
    case "workup":
      return { steps: ["check", "disk", "network", "cpu", "memory"], temps: true };
    default:
      return {};
  }
}

/** A drive letter the window can check: one letter, A to Z. */
export function cleanDrive(text: string): string | null {
  const letter = text.trim().replace(/:\\?$/, "").toUpperCase();
  return /^[A-Z]$/.test(letter) ? letter : null;
}

/** Only what the window accepts for this kind, in its order; null when a
 *  value is not allowed (a bad drive letter, no workup steps). */
export function optionsFor(kind: BenchKind, options: BenchOptions): BenchOptions | null {
  switch (kind) {
    case "disk": {
      const drive = cleanDrive(options.drive ?? "C");
      if (!drive) return null;
      return { drive, size_mb: options.size_mb === 4096 ? 4096 : 1024 };
    }
    case "network":
      return { seconds: NETWORK_SECONDS.some((c) => c.value === options.seconds) ? options.seconds : 120 };
    case "cpu":
    case "power":
      return {
        seconds: LOAD_SECONDS.some((c) => c.value === options.seconds) ? options.seconds : 300,
        temps: options.temps ?? true,
      };
    case "memory":
      return { duration: options.duration === "Standard" ? "Standard" : "Quick" };
    case "workup": {
      const steps = WORKUP_STEPS.map((c) => c.value).filter((id) => options.steps?.includes(id));
      if (steps.length === 0) return null;
      return { steps, temps: options.temps ?? true };
    }
    default:
      return {};
  }
}

// The window's own estimates (Get-WorkupPlan in the launcher): measured on a
// fast PC with a margin for slower ones. A workup runs its steps with the
// window's defaults: disk C: 1 GB, network 2 minutes, CPU 2 minutes, memory quick.
const STEP_SECONDS: Record<BenchStepId, number> = { check: 120, disk: 120, network: 180, cpu: 360, memory: 240 };

/** About how long a test takes, in seconds; null for one that runs until stopped. */
export function estimateSeconds(kind: BenchKind, options: BenchOptions): number | null {
  switch (kind) {
    case "check":
      return 120;
    case "disk":
      return options.size_mb === 4096 ? 300 : 120;
    case "network":
      return (options.seconds ?? 120) + 60;
    case "cpu":
    case "power":
      return (options.seconds ?? 300) + 60;
    case "memory":
      return options.duration === "Standard" ? 960 : 240;
    case "workup":
      return (options.steps ?? []).reduce((sum, id) => sum + STEP_SECONDS[id], 0);
    default:
      return null;
  }
}

export function aboutTime(seconds: number | null): string {
  if (seconds === null) return "Runs until you stop it";
  const minutes = Math.max(1, Math.round(seconds / 60));
  if (minutes < 60) return `About ${minutes} minute${minutes === 1 ? "" : "s"}`;
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  return `About ${hours} h${rest ? ` ${rest} min` : ""}`;
}

/** 0:07, 4:05, 1:02:03. */
export function clock(seconds: number | null | undefined): string {
  if (seconds === null || seconds === undefined || !Number.isFinite(seconds)) return "-";
  const total = Math.max(0, Math.floor(seconds));
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  const ss = String(s).padStart(2, "0");
  return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${ss}` : `${m}:${ss}`;
}

// ------------------------------------------------------------------ status

/** A start the window accepted, which the page waits to see. */
export interface Asked {
  id: string;
  at: number;
}

/** How long the page polls fast for a start it asked for: the window reads
 *  requests every second, so it shows well within this. */
export const ASKED_FOR_MS = 15000;

/** Whether the page still waits for the window to show this start. */
export function waitingFor(info: BenchInfo | undefined, asked: Asked | null, now: number): boolean {
  if (!asked || now - asked.at > ASKED_FOR_MS) return false;
  return info?.status?.job?.id !== asked.id;
}

/** Every second while a test runs or a start was just asked for, every 5
 *  seconds otherwise, never while the tab is hidden (the window keeps going;
 *  the page catches up on return). */
export function pollEvery(info: BenchInfo | undefined, hidden: boolean, asked: Asked | null = null, now = Date.now()): number | false {
  if (hidden) return false;
  return info?.status?.busy || waitingFor(info, asked, now) ? 1000 : 5000;
}

/** Tests start only from the PC being tested: the API refuses others. */
export function isThisPc(hostname: string): boolean {
  const host = hostname.replace(/^\[|\]$/g, "").toLowerCase();
  return host === "localhost" || host === "::1" || /^127(\.\d{1,3}){3}$/.test(host);
}

/** A run link from the window's status, only in the one shape it may have. */
export function safeRunUrl(url: string | null | undefined): string | null {
  return url && /^\/runs\/[A-Za-z0-9_-]+$/.test(url) ? url : null;
}

export const ACTIVE_STATES = new Set(["waiting_for_admin", "running", "uploading"]);

export type PageMode = "unavailable" | "idle" | "active" | "finished";

/** What the page shows: the live panel while a job runs, its result until
 *  the technician moves on (dismissed), otherwise the test cards. */
export function pageMode(info: BenchInfo | undefined, dismissed: string | null): PageMode {
  const status = info?.status;
  if (!info?.available || !status) return "unavailable";
  const job = status.job;
  if (!job) return "idle";
  if (status.busy || ACTIVE_STATES.has(job.state)) return "active";
  return job.id === dismissed ? "idle" : "finished";
}

/** The progress to show: the running workup step's, else the job's own. */
export function currentProgress(job: BenchJob): { progress: BenchProgress | null; step: number | null } {
  if (job.steps && job.steps.length > 0) {
    const index = job.steps.findIndex((step) => step.state === "running");
    if (index >= 0) return { progress: job.steps[index]?.progress ?? null, step: index };
  }
  return { progress: job.progress, step: null };
}

/** The workup's overall share done: finished steps plus the running one's part. */
export function workupPercent(job: BenchJob): number | null {
  const steps = job.steps;
  if (!steps || steps.length === 0) return null;
  let done = 0;
  for (const step of steps) {
    if (step.state === "passed" || step.state === "failed" || step.state === "skipped") done += 1;
    else if (step.state === "running") done += (step.progress?.percent ?? 0) / 100;
  }
  return Math.min(100, (done / steps.length) * 100);
}

export interface Smooth {
  elapsed: number;
  remaining: number | null;
  percent: number | null;
}

/** Between two polls the clock keeps moving: elapsed counts up, remaining
 *  down, and the bar creeps on, never more than 3 points past the last
 *  reading and never to 100 before the window says so. */
export function smooth(progress: BenchProgress | null, sinceMs: number): Smooth {
  if (!progress) return { elapsed: 0, remaining: null, percent: null };
  const dt = progress.done ? 0 : Math.max(0, Math.min(sinceMs, 5000)) / 1000;
  const elapsed = progress.elapsed_s + dt;
  const remaining = progress.remaining_s === null ? null : Math.max(0, progress.remaining_s - dt);
  let percent = progress.percent;
  if (percent !== null && !progress.done && progress.remaining_s && progress.remaining_s > 0) {
    const creep = (dt / progress.remaining_s) * (100 - percent);
    percent = Math.min(percent + Math.min(creep, 3), 99.5);
  }
  return { elapsed, remaining, percent: percent === null ? null : Math.max(0, Math.min(100, percent)) };
}

// ------------------------------------------------------------ live numbers

export type Tone = "ok" | "warning" | "critical" | "plain";

export interface Figure {
  key: string;
  label: string;
  value: number | null;
  unit: string;
  /** Shown instead of the number (the current disk test, "2 of 3"). */
  text?: string;
  digits: number;
  tone: Tone;
  /** A line under the number. */
  sub?: string;
  /** Kept for the small chart. */
  chart?: boolean;
}

export interface Limits {
  cpuWarn: number;
  cpuCrit: number;
}

const num = (value: number | null | undefined): number | null =>
  typeof value === "number" && Number.isFinite(value) ? value : null;

function errorsFigure(live: BenchLive): Figure {
  const errors = num(live.errors);
  return {
    key: "errors",
    label: "Errors",
    value: errors,
    unit: "",
    digits: 0,
    tone: errors === null ? "plain" : errors > 0 ? "critical" : "ok",
    sub: errors === null ? undefined : errors > 0 ? "Stop and look: this should be 0" : "None so far",
  };
}

export const DISK_TEST_NAMES: Record<string, string> = {
  prepare: "Writing the test file",
  seq_read: "Sequential read",
  seq_write: "Sequential write",
  rand_read_qd1: "Random read, 1 at a time",
  rand_write_qd1: "Random write, 1 at a time",
  rand_read_qd32: "Random read, 32 at once",
  rand_write_qd32: "Random write, 32 at once",
};

export const CHECK_STEPS: { id: string; label: string }[] = [
  { id: "specs", label: "Specs" },
  { id: "safety", label: "Safety settings" },
  { id: "startup", label: "Startup programs" },
  { id: "events", label: "Event log" },
  { id: "disks", label: "Drives" },
  { id: "upload", label: "Sending" },
];

export const TARGET_NAMES: Record<string, string> = {
  router: "Router",
  "1.1.1.1": "Internet 1.1.1.1",
  "8.8.8.8": "Internet 8.8.8.8",
};

/** The big numbers for one test's live block. Network and check have their
 *  own blocks; this covers CPU (and the monitor and power test), memory and disk. */
export function figures(kind: BenchProgress["kind"], live: BenchLive | null, limits: Limits): Figure[] {
  if (!live) return [];
  if (kind === "cpu") {
    const temp = num(live.cpu_temp_c);
    const clockMhz = num(live.cpu_clock_mhz);
    const threads = num(live.threads);
    return [
      {
        key: "cpu_temp_c",
        label: "CPU temperature",
        value: temp,
        unit: "°C",
        digits: 0,
        tone: temp === null ? "plain" : temp >= limits.cpuCrit ? "critical" : temp >= limits.cpuWarn ? "warning" : "ok",
        sub: temp === null ? "Not read on this PC" : `Warning at ${limits.cpuWarn} °C`,
        chart: true,
      },
      { key: "cpu_power_w", label: "CPU power", value: num(live.cpu_power_w), unit: "W", digits: 0, tone: "plain", chart: true },
      errorsFigure(live),
      {
        key: "cpu_clock_mhz",
        label: "CPU clock",
        value: clockMhz === null ? null : clockMhz / 1000,
        unit: "GHz",
        digits: 2,
        tone: "plain",
        chart: true,
      },
      {
        key: "units_per_s",
        label: "Work done",
        value: num(live.units_per_s),
        unit: "per s",
        digits: 0,
        tone: "plain",
        sub: threads === null ? undefined : `${threads} threads${live.load ? `, ${loadName(live.load)}` : ""}`,
        chart: true,
      },
    ];
  }
  if (kind === "memory") {
    const pass = num(live.pass);
    const passesMin = num(live.passes_min);
    return [
      {
        key: "pass",
        label: "Pass",
        value: pass,
        unit: "",
        text: pass === null ? undefined : passesMin ? `${pass} of ${passesMin}` : String(pass),
        digits: 0,
        tone: "plain",
        sub: live.pattern ? `Pattern: ${live.pattern}` : undefined,
      },
      { key: "gb_s", label: "Speed", value: num(live.gb_s), unit: "GB/s", digits: 1, tone: "plain", chart: true },
      { key: "gb_tested", label: "Tested", value: num(live.gb_tested), unit: "GB", digits: 1, tone: "plain" },
      errorsFigure(live),
    ];
  }
  if (kind === "disk") {
    const test = live.test ?? null;
    return [
      {
        key: "test",
        label: "Now running",
        value: null,
        unit: "",
        text: test ? (DISK_TEST_NAMES[test] ?? test) : undefined,
        digits: 0,
        tone: "plain",
      },
      { key: "mb_s", label: "Speed", value: num(live.mb_s), unit: "MB/s", digits: 0, tone: "plain", chart: true },
      { key: "iops", label: "Operations", value: num(live.iops), unit: "per s", digits: 0, tone: "plain", chart: true },
      errorsFigure(live),
    ];
  }
  return [];
}

function loadName(load: string): string {
  return load === "scalar" ? "plain maths" : load === "vector4" ? "wide maths" : "vector maths";
}

/** 4,850 / 4.85 / 12.0: grouped thousands, fixed decimals. */
export function figureText(value: number | null, digits: number): string {
  if (value === null) return "-";
  return value.toLocaleString("en-US", { minimumFractionDigits: digits, maximumFractionDigits: digits });
}

// ------------------------------------------------------- rolling history

/** The last few minutes of each live number, kept in the browser only. */
export const SAMPLES_KEPT = 180;

export interface LiveHistory {
  /** Which job and step the samples belong to; a new one starts afresh. */
  key: string;
  lastElapsed: number | null;
  series: Record<string, number[]>;
}

export const EMPTY_LIVE_HISTORY: LiveHistory = { key: "", lastElapsed: null, series: {} };

/** The numbers worth a small chart, by name. */
export function chartValues(progress: BenchProgress): Record<string, number> {
  const live = progress.live;
  const out: Record<string, number> = {};
  if (!live) return out;
  const put = (key: string, value: number | null | undefined) => {
    const n = num(value);
    if (n !== null) out[key] = n;
  };
  if (progress.kind === "cpu") {
    put("cpu_temp_c", live.cpu_temp_c);
    put("cpu_power_w", live.cpu_power_w);
    put("cpu_clock_mhz", num(live.cpu_clock_mhz) === null ? null : (live.cpu_clock_mhz as number) / 1000);
    put("units_per_s", live.units_per_s);
  } else if (progress.kind === "memory") {
    put("gb_s", live.gb_s);
  } else if (progress.kind === "disk") {
    put("mb_s", live.mb_s);
    put("iops", live.iops);
  } else if (progress.kind === "network") {
    for (const target of live.targets ?? []) put(`ping:${target.name}`, target.last_ms);
    put("wifi_signal_pct", live.wifi_signal_pct);
  }
  return out;
}

/** Add one reading. The same file read twice (polls are faster than the
 *  window writes) adds nothing; a new job or step starts a new history. */
export function addSample(history: LiveHistory, key: string, progress: BenchProgress | null): LiveHistory {
  if (!progress) return history.key === key ? history : { key, lastElapsed: null, series: {} };
  const base = history.key === key ? history : { key, lastElapsed: null, series: {} };
  if (base.lastElapsed !== null && progress.elapsed_s <= base.lastElapsed) return base;
  const series: Record<string, number[]> = { ...base.series };
  for (const [name, value] of Object.entries(chartValues(progress))) {
    const list = [...(series[name] ?? []), value];
    series[name] = list.length > SAMPLES_KEPT ? list.slice(list.length - SAMPLES_KEPT) : list;
  }
  return { key, lastElapsed: progress.elapsed_s, series };
}

/** The status's words for a finished job. */
export function outcomeOf(job: BenchJob): { word: string; tone: "ok" | "warning" | "critical"; icon: string } {
  if (job.state === "failed") return { word: "Did not finish", tone: "critical", icon: "critical" };
  if (job.state === "stopped") return { word: "Stopped", tone: "warning", icon: "warning" };
  if (job.steps?.some((step) => step.state === "failed")) return { word: "Finished, with a failed step", tone: "warning", icon: "warning" };
  return { word: "Finished", tone: "ok", icon: "ok" };
}

export const JOB_STATE_WORD: Record<string, string> = {
  waiting_for_admin: "Waiting for Windows",
  running: "Running",
  uploading: "Sending the result",
  done: "Finished",
  failed: "Did not finish",
  stopped: "Stopped",
};

export const STEP_STATE_WORD: Record<string, string> = {
  pending: "Waiting",
  running: "Running",
  passed: "Done",
  failed: "Failed",
  skipped: "Skipped",
};

export function isBusy(status: BenchStatus | null | undefined): boolean {
  return Boolean(status?.busy);
}
