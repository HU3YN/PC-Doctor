// Side-by-side numbers for two runs of the same PC (the "Compare runs" page).
// Pure functions only, so the better/worse logic is easy to test.
import type { RunDetail } from "./api";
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

/** How run B differs from run A for one reading. A difference that rounds to
 *  zero at the precision the page shows counts as "same". */
export function compareValues(
  a: number | null | undefined,
  b: number | null | undefined,
  direction: Direction,
  unit = "",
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
  pick: Pick;
}

const sensor =
  (key: string, field: "min" | "avg" | "p95" | "max"): Pick =>
  (run) =>
    run.sensor_stats?.[key]?.[field];

const SPECS: Spec[] = [
  { label: "Average FPS", unit: "FPS", direction: "higher", pick: (r) => r.frame_stats?.avg_fps },
  { label: "1% low FPS", unit: "FPS", direction: "higher", pick: (r) => r.frame_stats?.fps_1pct_low },
  { label: "0.1% low FPS", unit: "FPS", direction: "higher", pick: (r) => r.frame_stats?.fps_01pct_low },
  { label: "Median frame time", unit: "ms", direction: "lower", pick: (r) => r.frame_stats?.frame_time_median_ms },
  { label: "99th percentile frame time", unit: "ms", direction: "lower", pick: (r) => r.frame_stats?.frame_time_p99_ms },
  { label: "Worst frame", unit: "ms", direction: "lower", pick: (r) => r.frame_stats?.frame_time_max_ms },
  { label: "Hitches (100 ms+)", unit: "count", diffUnit: "", direction: "lower", pick: (r) => r.frame_stats?.hitch_count },
  { label: "Spikes per minute", unit: "per min", direction: "lower", pick: (r) => r.frame_stats?.spikes_per_min },
  { label: "CPU temperature, peak", unit: "°C", direction: "lower", pick: sensor("cpu_temp_c", "max") },
  { label: "GPU temperature, peak", unit: "°C", direction: "lower", pick: sensor("gpu_temp_c", "max") },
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
      change: compareValues(left, right, spec.direction, spec.diffUnit ?? spec.unit),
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
