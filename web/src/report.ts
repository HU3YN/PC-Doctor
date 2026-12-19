// The customer service report (pages/ReportPage.tsx): what goes on the one
// sheet a technician hands to a customer. Pure functions only, so the
// wording rules are easy to test. Nothing here makes a claim the analysis
// did not: a finding's plain line is the first sentence of its own summary.
import type { Check, Finding, RunDetail } from "./api";
import { bySeverity, compareRows, compareSummary } from "./compare";
import { formatDuration, formatNumber } from "./format";

/** The first sentence of a finding's summary, for "what this means for you".
 *  A full stop inside a number (1.5 GB) or before a lower-case word (e.g.
 *  this) does not end the sentence. Long first sentences are kept whole. */
export function firstSentence(text: string): string {
  const clean = text.replace(/\s+/g, " ").trim();
  const match = /^(.+?[.!?])(?=\s+["'(]?[A-Z0-9])/.exec(clean);
  return match?.[1] ?? clean;
}

export interface ReportGroups {
  /** Critical findings and warnings, the most serious first. */
  needsFixing: Finding[];
  /** Notes: not faults, but worth telling the customer. */
  worthKnowing: Finding[];
  /** Checks that ran and passed, by title. */
  fine: string[];
}

export function reportGroups(run: RunDetail): ReportGroups {
  const sorted = bySeverity(run.findings);
  return {
    needsFixing: sorted.filter((finding) => finding.severity !== "info"),
    worthKnowing: sorted.filter((finding) => finding.severity === "info"),
    fine: run.checks.filter((check: Check) => check.status === "passed").map((check) => check.title),
  };
}

function num(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) ? value : null;
}

function plural(count: number, word: string): string {
  return `${formatNumber(count)} ${word}${count === 1 ? "" : "s"}`;
}

/** What was run on the PC, in plain words, from the run itself: the kind of
 *  check, and the load and memory tests when their results are in it. */
export function testsRun(run: RunDetail): string[] {
  const tests: string[] = [];
  const frames = run.frame_stats;
  if (run.mode === "capture" && frames) {
    tests.push(`Game capture: ${formatDuration(frames.duration_s)} of ${frames.application}, with temperatures and loads`);
  } else if (run.mode === "capture") {
    tests.push("Capture: temperatures and loads while the PC was in use");
  } else if (run.mode === "quick") {
    tests.push("Quick health check: Windows, drives, event logs, drivers and temperatures");
  }
  const stress = run.findings.find((finding) => finding.code === "cpu.stress_errors");
  if (stress) {
    const name = stress.evidence.kind === "power" ? "Power test" : "CPU load test";
    const seconds = num(stress.evidence.seconds);
    const errors = num(stress.evidence.errors);
    const parts = [seconds !== null ? formatDuration(seconds) : null];
    if (errors !== null) parts.push(errors === 0 ? "no calculation errors" : plural(errors, "calculation error"));
    tests.push([name, parts.filter(Boolean).join(", ")].filter(Boolean).join(": "));
  }
  const memory = run.findings.find((finding) => finding.code === "memory.test_errors");
  if (memory) {
    const gb = num(memory.evidence.gb_tested);
    const passes = num(memory.evidence.passes_completed);
    const errors = num(memory.evidence.errors_total);
    const seconds = num(memory.evidence.duration_seconds);
    const parts: string[] = [];
    if (gb !== null) parts.push(`${formatNumber(gb)} GB tested`);
    if (passes !== null) parts.push(`${formatNumber(passes)} ${passes === 1 ? "full pass" : "full passes"}`);
    // How long it ran matters: one pass takes only seconds on a modern PC.
    if (seconds !== null) parts.push(`in ${formatDuration(seconds)}`);
    if (errors !== null) parts.push(errors === 0 ? "no errors" : plural(errors, "error"));
    tests.push(["Memory test", parts.join(", ")].filter(Boolean).join(": "));
  }
  const disk = run.capture_facts?.disk_test;
  if (run.mode === "disk_test" || disk) {
    const letter = disk?.drive_letter ? `drive ${disk.drive_letter}:` : null;
    const errors = num(disk?.verify_errors);
    const parts = [letter, "read and write speeds"];
    if (errors !== null) parts.push(errors === 0 ? "no data errors" : plural(errors, "data error"));
    tests.push(`Disk test: ${parts.filter(Boolean).join(", ")}`);
  }
  if (run.capture_facts?.safety) {
    tests.push("Before the repair: drive encryption (BitLocker), Windows activation, System Restore, TPM and Secure Boot");
  }
  const network = run.capture_facts?.network_test;
  if (run.mode === "network_test" || network) {
    const seconds = num(network?.seconds);
    const parts = [seconds !== null ? formatDuration(seconds) : null, "pings to the router and the internet, DNS times"];
    tests.push(`Network test: ${parts.filter(Boolean).join(", ")}`);
  }
  return tests;
}

/** "41 checks ran: 37 passed, 4 found something. 6 could not run (no data)." */
export function checkCounts(run: RunDetail): string {
  const passed = run.checks.filter((check) => check.status === "passed").length;
  const found = run.checks.filter((check) => check.status === "found").length;
  const skipped = run.checks.length - passed - found;
  let text = `${passed + found} checks ran: ${passed} passed, ${found} found something.`;
  if (skipped > 0) text += ` ${skipped} had no data in this run and did not run.`;
  return text;
}

export interface Reading {
  label: string;
  value: string;
}

/** The few readings a customer can follow. Only those in the run. */
export function keyReadings(run: RunDetail): Reading[] {
  const out: Reading[] = [];
  const stat = (key: string) => run.sensor_stats?.[key];
  const peak = (key: string, label: string) => {
    const value = stat(key);
    if (value) out.push({ label, value: `${formatNumber(value.max)} ${value.unit || "°C"} highest, ${formatNumber(value.avg)} average` });
  };
  peak("cpu_temp_c", "CPU temperature");
  peak("gpu_temp_c", "GPU temperature");
  const ram = stat("ram_used_pct");
  if (ram) out.push({ label: "Memory in use", value: `${formatNumber(ram.p95)}% most of the time` });
  const frames = run.frame_stats;
  if (frames) {
    out.push({ label: "Frame rate", value: `${formatNumber(frames.avg_fps)} FPS average, ${formatNumber(frames.fps_1pct_low)} FPS at the slowest 1%` });
    out.push({ label: "Hitches (100 ms or more)", value: formatNumber(frames.hitch_count) });
  }
  const stress = run.findings.find((finding) => finding.code === "cpu.stress_errors");
  const score = num(stress?.evidence.units_per_second);
  // Load test version 2 (2026-12-19) is a much heavier load: scores of
  // different versions are not comparable, so the version goes with it.
  const version = num(stress?.evidence.load_version);
  const versionText = version !== null ? ` (load test version ${version})` : "";
  if (score !== null) out.push({ label: "CPU load test score", value: `${formatNumber(Math.round(score))} work units per second${versionText}` });
  return out;
}

/** The PC, as on the run page. Rows without a value are left out. */
export function pcRows(run: RunDetail): [string, string][] {
  const rows: [string, unknown][] = [
    ["CPU", run.device.cpu ?? run.cpu],
    ["GPU", run.device.gpu ?? run.gpu],
    ["RAM", run.ram_gb ? `${run.ram_gb} GB` : null],
    ["Board", run.device.motherboard],
    ["Windows", run.device.os],
  ];
  return rows.filter((row): row is [string, string | number] => typeof row[1] === "string" ? row[1].trim() !== "" : typeof row[1] === "number").map(([label, value]) => [label, String(value)]);
}

export interface ReportChanges {
  /** Findings in the earlier check that are gone in the later one. */
  fixed: Finding[];
  /** Findings that are new in the later check. */
  added: Finding[];
  /** Findings in both. */
  still: Finding[];
  /** Readings that got better or worse, as "CPU temperature, peak: 94 to 71 °C (better)". */
  readings: string[];
}

/** What changed from `before` to `after`, only from the two runs' data. */
export function reportChanges(before: RunDetail, after: RunDetail): ReportChanges {
  const summary = compareSummary(before, after);
  const readings = compareRows(before, after)
    .filter((row) => row.change.verdict === "better" || row.change.verdict === "worse")
    .map((row) => {
      const unit = row.unit === "count" ? "" : ` ${row.unit}`;
      return `${row.label}: ${formatNumber(row.a)} to ${formatNumber(row.b)}${unit} (${row.change.verdict})`;
    });
  return { fixed: summary.gone, added: summary.added, still: summary.kept, readings };
}

/** The earlier of two runs first. */
export function inOrder(a: RunDetail, b: RunDetail): [RunDetail, RunDetail] {
  const at = (run: RunDetail) => Date.parse(run.captured_at ?? run.created_at);
  return at(a) <= at(b) ? [a, b] : [b, a];
}
