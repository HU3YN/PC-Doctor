// Side-by-side numbers for two runs of the same PC (the "Compare runs" page).
// Pure functions only, so the better/worse logic is easy to test.
import type { Finding, RunDetail } from "./api";
import { formatNumber, hzText } from "./format";

/** Which way is better for a reading: up, down, or neither (no judgement). */
export type Direction = "higher" | "lower" | "none";

export interface Change {
  /** B minus A, or null when either value is missing. */
  diff: number | null;
  /** The difference as text with its unit, e.g. "+12.3 FPS"; "-" when missing. */
  text: string;
  /** "better" / "worse" for B against A, "same" when the shown numbers match,
   *  null when there is nothing to judge (missing value or no direction). */
  verdict: "better" | "worse" | "same" | null;
}

/** Changes smaller than this count as "about the same", not better or worse:
 *  a few degrees or a few FPS move between two runs of the same game on the
 *  same PC with nothing changed, so calling them better or worse would only
 *  confuse. `pct` is a share of run A's value, `abs` is in the reading's unit.
 *  All the limits are here, in one place, so they are easy to find and tune. */
export const ABOUT_THE_SAME = {
  /** FPS (average, 1% low, 0.1% low): under 2% of the earlier value. */
  fps: { pct: 2 },
  /** Frame times in ms: under 5% (they jump around more than FPS). */
  frameTime: { pct: 5 },
  /** Temperatures: under 2 °C. */
  temperature: { abs: 2 },
  /** Spikes per minute: under half a spike a minute. */
  spikesPerMin: { abs: 0.5 },
} satisfies Record<string, Noise>;

/** How big a change must be before it counts (see ABOUT_THE_SAME). */
export interface Noise {
  pct?: number;
  abs?: number;
}

function tooSmall(a: number, diff: number, noise: Noise | undefined): boolean {
  if (!noise) return false;
  if (noise.abs !== undefined && Math.abs(diff) < noise.abs) return true;
  return noise.pct !== undefined && a !== 0 && (Math.abs(diff) / Math.abs(a)) * 100 < noise.pct;
}

/** How run B differs from run A for one reading. A difference that rounds to
 *  zero at the precision the page shows counts as "same", and so does one
 *  under the reading's `noise` limit (the text still shows the difference). */
export function compareValues(
  a: number | null | undefined,
  b: number | null | undefined,
  direction: Direction,
  unit = "",
  noise?: Noise,
): Change {
  if (a === null || a === undefined || b === null || b === undefined || Number.isNaN(a) || Number.isNaN(b)) {
    return { diff: null, text: "-", verdict: null };
  }
  const diff = b - a;
  const shown = formatNumber(Math.abs(diff));
  if (/^0([.,]0)?$/.test(shown)) {
    return { diff: 0, text: "no change", verdict: direction === "none" ? null : "same" };
  }
  const text = `${diff > 0 ? "+" : "-"}${shown}${unit ? ` ${unit}` : ""}`;
  if (direction === "none") return { diff, text, verdict: null };
  if (tooSmall(a, diff, noise)) return { diff, text, verdict: "same" };
  const up = diff > 0;
  const better = direction === "higher" ? up : !up;
  return { diff, text, verdict: better ? "better" : "worse" };
}

export interface CompareRow {
  label: string;
  /** The unit shown under the label and after the difference. */
  unit: string;
  direction: Direction;
  a: number | null;
  b: number | null;
  change: Change;
}

type Pick = (run: RunDetail) => number | null | undefined;

interface Spec {
  label: string;
  unit: string;
  /** Unit for the difference, when it is not the value's (percent -> points). */
  diffUnit?: string;
  direction: Direction;
  noise?: Noise;
  pick: Pick;
}

const sensor =
  (key: string, field: "min" | "avg" | "p95" | "max"): Pick =>
  (run) =>
    run.sensor_stats?.[key]?.[field];

const SPECS: Spec[] = [
  { label: "Average FPS", unit: "FPS", direction: "higher", noise: ABOUT_THE_SAME.fps, pick: (r) => r.frame_stats?.avg_fps },
  { label: "1% low FPS", unit: "FPS", direction: "higher", noise: ABOUT_THE_SAME.fps, pick: (r) => r.frame_stats?.fps_1pct_low },
  { label: "0.1% low FPS", unit: "FPS", direction: "higher", noise: ABOUT_THE_SAME.fps, pick: (r) => r.frame_stats?.fps_01pct_low },
  { label: "Median frame time", unit: "ms", direction: "lower", noise: ABOUT_THE_SAME.frameTime, pick: (r) => r.frame_stats?.frame_time_median_ms },
  { label: "99th percentile frame time", unit: "ms", direction: "lower", noise: ABOUT_THE_SAME.frameTime, pick: (r) => r.frame_stats?.frame_time_p99_ms },
  { label: "Worst frame", unit: "ms", direction: "lower", noise: ABOUT_THE_SAME.frameTime, pick: (r) => r.frame_stats?.frame_time_max_ms },
  { label: "Hitches (100 ms+)", unit: "count", diffUnit: "", direction: "lower", pick: (r) => r.frame_stats?.hitch_count },
  { label: "Spikes per minute", unit: "per min", direction: "lower", noise: ABOUT_THE_SAME.spikesPerMin, pick: (r) => r.frame_stats?.spikes_per_min },
  { label: "CPU temperature, peak", unit: "°C", direction: "lower", noise: ABOUT_THE_SAME.temperature, pick: sensor("cpu_temp_c", "max") },
  { label: "GPU temperature, peak", unit: "°C", direction: "lower", noise: ABOUT_THE_SAME.temperature, pick: sensor("gpu_temp_c", "max") },
  { label: "CPU load, average", unit: "%", diffUnit: "points", direction: "none", pick: sensor("cpu_load_pct", "avg") },
  { label: "GPU load, average", unit: "%", diffUnit: "points", direction: "none", pick: sensor("gpu_load_pct", "avg") },
  { label: "RAM in use (95th pct)", unit: "%", diffUnit: "points", direction: "none", pick: sensor("ram_used_pct", "p95") },
  {
    label: "Screen refresh",
    unit: "Hz",
    direction: "none",
    // As Windows names it (59.94 -> 60), so the difference matches what is shown.
    pick: (r) => {
      const hz = r.capture_facts?.displays?.[0]?.refresh_hz;
      return hz ? parseInt(hzText(hz), 10) : null;
    },
  },
];

const value = (pick: Pick, run: RunDetail): number | null => {
  const found = pick(run);
  return typeof found === "number" && !Number.isNaN(found) ? found : null;
};

/** The comparison table's rows, run B measured against run A. */
export function compareRows(a: RunDetail, b: RunDetail): CompareRow[] {
  return SPECS.map((spec) => {
    const left = value(spec.pick, a);
    const right = value(spec.pick, b);
    return {
      label: spec.label,
      unit: spec.unit,
      direction: spec.direction,
      a: left,
      b: right,
      change: compareValues(left, right, spec.direction, spec.diffUnit ?? spec.unit, spec.noise),
    };
  });
}

/** Whether two runs come from the same PC: the same CPU and the same
 *  motherboard (or, without a board name, the same PC model). The RAM and
 *  the graphics card may differ: changing them is a fix worth comparing. */
export function samePc(a: RunDetail, b: RunDetail): boolean {
  const text = (value: unknown) => (typeof value === "string" ? value.trim().toLowerCase() : "");
  const cpu = [text(a.device?.cpu), text(b.device?.cpu)];
  if (!cpu[0] || cpu[0] !== cpu[1]) return false;
  const board = [text(a.device?.motherboard), text(b.device?.motherboard)];
  if (board[0] || board[1]) return board[0] === board[1];
  const model = [text(a.device?.system), text(b.device?.system)];
  return Boolean(model[0]) && model[0] === model[1];
}

/** Reasons the two runs may not be a fair comparison, in plain words. */
export function compareWarnings(a: RunDetail, b: RunDetail, guest = false): string[] {
  const out: string[] = [];
  const differs = (x: unknown, y: unknown) =>
    typeof x === "string" && typeof y === "string" && x.trim() !== "" && y.trim() !== "" && x.trim() !== y.trim();
  const cpuA = a.device?.cpu ?? a.cpu;
  const cpuB = b.device?.cpu ?? b.cpu;
  const gpuA = a.device?.gpu ?? a.gpu;
  const gpuB = b.device?.gpu ?? b.gpu;
  if (differs(cpuA, cpuB) || differs(gpuA, gpuB)) {
    out.push(
      `These look like different PCs (A: ${cpuA ?? "unknown CPU"} with ${gpuA ?? "unknown GPU"}; B: ${cpuB ?? "unknown CPU"} with ${gpuB ?? "unknown GPU"}). Differences may come from the hardware, not the settings.`,
    );
  }
  const appA = a.frame_stats?.application;
  const appB = b.frame_stats?.application;
  if (differs(appA, appB)) {
    out.push(`The runs captured different programs (A: ${appA}; B: ${appB}), so the frame numbers are not like for like.`);
  }
  if (a.rules_version && b.rules_version && a.rules_version !== b.rules_version) {
    out.push(
      guest
        ? `The two checks were judged with different versions of PC Doctor's rules (A: ${a.rules_version}; B: ${b.rules_version}), so some findings may differ for that reason alone.`
        : `The runs were judged with different rules (A: ${a.rules_version}; B: ${b.rules_version}). Analyse the older one again so the findings match.`,
    );
  }
  return out;
}

const RANK: Record<string, number> = { critical: 0, warning: 1, info: 2 };

/** Findings, the most serious first. */
export function bySeverity(findings: Finding[]): Finding[] {
  return [...findings].sort((x, y) => (RANK[x.severity] ?? 3) - (RANK[y.severity] ?? 3));
}

/** The readings that sum up the frame rate in the summary, with short names. */
const FRAME_READINGS: Record<string, string> = {
  "Average FPS": "average",
  "1% low FPS": "1% low",
  "Hitches (100 ms+)": "hitches",
};

export interface FramePart {
  name: string;
  a: number;
  b: number;
  unit: string;
  verdict: "better" | "worse";
}

export interface CompareSummary {
  /** Findings of the later run whose kind (code) the earlier run did not have. */
  added: Finding[];
  /** Findings of the earlier run whose kind the later run no longer has. */
  gone: Finding[];
  /** Findings of the later run whose kind both runs have. */
  kept: Finding[];
  /** The frame rate from the earlier run to the later: null when it cannot be
   *  judged (then `why` says why). */
  frame: "better" | "worse" | "same" | "mixed" | null;
  why?: "no-frames" | "other-program";
  /** The frame readings that changed by more than ABOUT_THE_SAME. */
  parts: FramePart[];
}

/** What changed from `before` to `after`, from the data alone: which kinds of
 *  finding are new and which are gone (by finding code), and which way the
 *  main frame readings moved. No guesses about why. */
export function compareSummary(before: RunDetail, after: RunDetail): CompareSummary {
  const codesBefore = new Set(before.findings.map((finding) => finding.code));
  const codesAfter = new Set(after.findings.map((finding) => finding.code));
  const added = bySeverity(after.findings.filter((finding) => !codesBefore.has(finding.code)));
  const gone = bySeverity(before.findings.filter((finding) => !codesAfter.has(finding.code)));
  const kept = bySeverity(after.findings.filter((finding) => codesBefore.has(finding.code)));

  const appA = before.frame_stats?.application?.trim().toLowerCase();
  const appB = after.frame_stats?.application?.trim().toLowerCase();
  if (!before.frame_stats || !after.frame_stats) return { added, gone, kept, frame: null, why: "no-frames", parts: [] };
  if (appA && appB && appA !== appB) return { added, gone, kept, frame: null, why: "other-program", parts: [] };

  const rows = compareRows(before, after).filter((row) => row.label in FRAME_READINGS && row.change.verdict !== null);
  if (rows.length === 0) return { added, gone, kept, frame: null, why: "no-frames", parts: [] };
  const parts: FramePart[] = [];
  for (const row of rows) {
    const verdict = row.change.verdict;
    if ((verdict === "better" || verdict === "worse") && row.a !== null && row.b !== null) {
      parts.push({ name: FRAME_READINGS[row.label] ?? row.label, a: row.a, b: row.b, unit: row.unit === "count" ? "" : row.unit, verdict });
    }
  }
  const better = parts.some((part) => part.verdict === "better");
  const worse = parts.some((part) => part.verdict === "worse");
  const frame = better && worse ? "mixed" : better ? "better" : worse ? "worse" : "same";
  return { added, gone, kept, frame, parts };
}

/** One frame reading as words: "1% low 52.7 to 121 FPS". */
export function framePartText(part: FramePart): string {
  return `${part.name} ${formatNumber(part.a)} to ${formatNumber(part.b)}${part.unit ? ` ${part.unit}` : ""}`;
}

/** The frame-rate line of the summary, e.g. "better (1% low 52.7 to 121 FPS, hitches 8 to 2)". */
export function frameText(summary: CompareSummary): string {
  if (summary.frame === null) {
    return summary.why === "other-program"
      ? "not compared, the two captures are of different programs"
      : "not compared, a game capture is needed in both checks";
  }
  if (summary.frame === "same") return "about the same";
  const list = (parts: FramePart[]) => parts.map(framePartText).join(", ");
  if (summary.frame === "mixed") {
    const up = summary.parts.filter((part) => part.verdict === "better");
    const down = summary.parts.filter((part) => part.verdict === "worse");
    return `mixed (better: ${list(up)}; worse: ${list(down)})`;
  }
  return `${summary.frame} (${list(summary.parts)})`;
}
