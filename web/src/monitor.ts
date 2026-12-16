// The live monitor's logic: which readings get a tile, how each is judged,
// the history the page keeps while it is open, and the "All sensors" table.
// Pure functions, so they can be tested without a browser.
import type { LiveTree, LiveTreeSensor } from "./api";
import { formatNumber } from "./format";

/** The analyzer's limits as the dashboard uses them when /api/meta has none
 *  (an older server). The real values live in one place:
 *  workers/pcdoctor_analysis/model.py, class Thresholds. /api/meta "limits"
 *  sends them, and those always win over these. */
export const FALLBACK_LIMITS: Record<string, number> = {
  cpu_temp_warn_c: 90,
  cpu_temp_crit_c: 100,
  gpu_temp_warn_c: 87,
  gpu_temp_crit_c: 95,
  gpu_hotspot_warn_c: 100,
  gpu_hotspot_crit_c: 110,
  ram_used_warn_pct: 95,
  vram_used_warn_pct: 97,
};

export function withFallback(limits: Record<string, number> | undefined): Record<string, number> {
  return { ...FALLBACK_LIMITS, ...(limits ?? {}) };
}

/** A made-up column: CPU and GPU power added up, for the power test. */
export const COMBINED_POWER = "cpu_gpu_power_w";

export interface TileSpec {
  key: string;
  label: string;
  unit: string;
  /** Names of the limits in /api/meta, when the analysis judges this reading. */
  warn?: string;
  crit?: string;
  /** Where the meter ends when there is no limit (a percentage ends at 100). */
  scale?: number;
}

// The sensor columns are the collector's $script:SensorColumns
// (collector/PCDoctorCollector.psm1). cpu_core_max_load_pct and cpu_perf_pct
// are shown in the charts only.
export const TILES: TileSpec[] = [
  { key: "cpu_temp_c", label: "CPU temperature", unit: "°C", warn: "cpu_temp_warn_c", crit: "cpu_temp_crit_c" },
  { key: "cpu_load_pct", label: "CPU load", unit: "%", scale: 100 },
  { key: "cpu_clock_mhz", label: "CPU clock", unit: "MHz" },
  { key: "cpu_power_w", label: "CPU power", unit: "W" },
  { key: "gpu_temp_c", label: "GPU temperature", unit: "°C", warn: "gpu_temp_warn_c", crit: "gpu_temp_crit_c" },
  { key: "gpu_hotspot_c", label: "GPU hot spot", unit: "°C", warn: "gpu_hotspot_warn_c", crit: "gpu_hotspot_crit_c" },
  { key: "gpu_load_pct", label: "GPU load", unit: "%", scale: 100 },
  { key: "gpu_clock_mhz", label: "GPU clock", unit: "MHz" },
  { key: "gpu_power_w", label: "GPU power", unit: "W" },
  { key: "gpu_fan_rpm", label: "GPU fan", unit: "RPM" },
  { key: "gpu_vram_used_pct", label: "Video memory in use", unit: "%", warn: "vram_used_warn_pct", scale: 100 },
  { key: "ram_used_pct", label: "RAM in use", unit: "%", warn: "ram_used_warn_pct", scale: 100 },
  { key: COMBINED_POWER, label: "CPU + GPU power", unit: "W" },
];

/** "critical" | "warning" | "passed" (under its limits) | "plain" (no limit). */
export type TileState = "critical" | "warning" | "passed" | "plain";

/** The same comparison as the rules (>= the limit). A reading with only a
 *  warning limit (RAM, video memory) is never critical. */
export function tileState(value: number | null | undefined, warn?: number, crit?: number): TileState | null {
  if (value === null || value === undefined || !Number.isFinite(value)) return null;
  if (warn === undefined && crit === undefined) return "plain";
  if (crit !== undefined && value >= crit) return "critical";
  if (warn !== undefined && value >= warn) return "warning";
  return "passed";
}

export function limitWords(unit: string, warn?: number, crit?: number): string {
  if (warn === undefined) return "no limit in the analysis";
  return crit === undefined
    ? `warning from ${formatNumber(warn)} ${unit}`
    : `warning at ${formatNumber(warn)}, critical at ${formatNumber(crit)} ${unit}`;
}

/** One reading row: the collector's seconds and every column it read. */
export type Row = { t: number } & Record<string, number>;

/** Adds the combined power column where both parts were read. */
export function withCombined(values: Record<string, number>): Record<string, number> {
  const cpu = values.cpu_power_w;
  const gpu = values.gpu_power_w;
  if (cpu === undefined || gpu === undefined) return values;
  return { ...values, [COMBINED_POWER]: Math.round((cpu + gpu) * 10) / 10 };
}

/** The page's own history. The server keeps only the newest 10 minutes,
 *  so each poll's rows are added to what the page already has. */
export interface History {
  rows: Row[];
  /** The newest collector time taken in, before `offset`. */
  lastRaw: number;
  /** Added to collector times after its clock started again. */
  offset: number;
}

export const EMPTY_HISTORY: History = { rows: [], lastRaw: -Infinity, offset: 0 };

/** Adds the rows of one poll that the history does not have yet. Only the
 *  newest stretch of rows whose times keep rising counts: when the collector
 *  starts again in the same session its clock starts again too, and the
 *  older capture's rows still in the buffer are skipped. The new capture
 *  then continues after the old one on the chart. */
export function mergeHistory(
  history: History,
  incoming: { t: number; values: Record<string, number> }[],
  limit = 30000,
): History {
  let start = incoming.length - 1;
  while (start > 0 && incoming[start - 1]!.t < incoming[start]!.t) start -= 1;
  const run = start >= 0 ? incoming.slice(start) : [];
  if (run.length === 0) return history;
  let { lastRaw, offset } = history;
  const newest = run[run.length - 1]!.t;
  if (history.rows.length > 0 && newest < lastRaw - 30) {
    offset = history.rows[history.rows.length - 1]!.t + 1 - run[0]!.t;
    lastRaw = -Infinity;
  }
  const fresh = run
    .filter((row) => row.t > lastRaw)
    .map((row) => ({ ...withCombined(row.values), t: row.t + offset }) as Row);
  if (fresh.length === 0) return history;
  const merged = history.rows.concat(fresh);
  return { rows: merged.length > limit ? merged.slice(-limit) : merged, lastRaw: newest, offset };
}

export interface Extremes {
  min: number;
  max: number;
  last: number;
}

/** Lowest, highest and newest value of a column, or null when never read. */
export function extremes(rows: Row[], key: string): Extremes | null {
  let min = Infinity;
  let max = -Infinity;
  let last: number | null = null;
  for (const row of rows) {
    const value = row[key];
    if (value === undefined || !Number.isFinite(value)) continue;
    if (value < min) min = value;
    if (value > max) max = value;
    last = value;
  }
  return last === null ? null : { min, max, last };
}

/** The newest value of a column, if the newest few readings have it (a
 *  sensor that stopped answering a while ago is not "current"). */
export function current(rows: Row[], key: string, lookBack = 5): number | null {
  for (let i = rows.length - 1; i >= Math.max(0, rows.length - lookBack); i -= 1) {
    const value = rows[i]![key];
    if (value !== undefined && Number.isFinite(value)) return value;
  }
  return null;
}

/** Rows of the last `seconds`, counted back from the newest one. */
export function lastSeconds(rows: Row[], seconds: number): Row[] {
  if (rows.length === 0) return rows;
  const from = rows[rows.length - 1]!.t - seconds;
  let start = rows.length;
  while (start > 0 && rows[start - 1]!.t >= from) start -= 1;
  return rows.slice(start);
}

/** At most `points` rows: each is the average of a run of neighbours
 *  (a column missing from a whole run stays missing, not 0). */
export function thin(rows: Row[], points: number): Row[] {
  if (rows.length <= points) return rows;
  const size = Math.ceil(rows.length / points);
  const out: Row[] = [];
  for (let i = 0; i < rows.length; i += size) {
    const chunk = rows.slice(i, i + size);
    const sums: Record<string, [number, number]> = {};
    for (const row of chunk) {
      for (const [key, value] of Object.entries(row)) {
        if (key === "t" || !Number.isFinite(value)) continue;
        const entry = (sums[key] ??= [0, 0]);
        entry[0] += value;
        entry[1] += 1;
      }
    }
    const row: Row = { t: chunk[0]!.t } as Row;
    for (const [key, [sum, count]] of Object.entries(sums)) row[key] = sum / count;
    out.push(row);
  }
  return out;
}

/** Where a tile's meter ends. A percentage always ends at 100 (its limit
 *  shows as the mark inside); otherwise a little past the critical limit,
 *  the warning limit or the highest reading so far. */
export function meterScale(spec: TileSpec, warn: number | undefined, crit: number | undefined, max: number, value: number | null): number {
  const end = spec.scale ?? (crit ? crit * 1.05 : warn ? warn * 1.1 : max * 1.15);
  return Math.max(end, value ?? 0) || 1;
}

/** At most `points` frames for the frame-time chart. Each kept point is the
 *  slowest frame of its run of neighbours, so a stutter stays visible as a
 *  peak instead of being averaged away; drawing every one of 6000 frames
 *  each second made the page stall. */
export function thinFrames(frames: { t: number; ms: number }[], points = 600): { t: number; ms: number }[] {
  if (frames.length <= points) return frames;
  const size = Math.ceil(frames.length / points);
  const out: { t: number; ms: number }[] = [];
  for (let i = 0; i < frames.length; i += size) {
    let worst = frames[i]!;
    for (let j = i + 1; j < Math.min(frames.length, i + size); j += 1) {
      if (frames[j]!.ms > worst.ms) worst = frames[j]!;
    }
    out.push(worst);
  }
  return out;
}

/** Times on the charts count from the start of what the page holds. */
export function fromZero(rows: Row[], zero: number): Record<string, number | null>[] {
  return rows.map((row) => ({ ...row, t: row.t - zero }));
}

// ------------------------------------------------------------- all sensors

/** The type filter's groups, and which sensor types each one shows. */
export const TREE_GROUPS: { key: string; label: string; types: string[] }[] = [
  { key: "all", label: "Everything", types: [] },
  { key: "temp", label: "Temperatures", types: ["Temperature"] },
  { key: "volt", label: "Voltages", types: ["Voltage", "Current"] },
  { key: "fan", label: "Fans", types: ["Fan", "Control"] },
  { key: "power", label: "Power", types: ["Power", "Energy"] },
  { key: "clock", label: "Clocks", types: ["Clock", "Frequency"] },
  { key: "load", label: "Loads", types: ["Load", "Level", "Data", "SmallData", "Throughput"] },
];

/** The tree with only the sensors that match the filter text (sensor or
 *  hardware name, any case) and the type group. Hardware left empty is dropped. */
export function filterTree(tree: LiveTree, text: string, group: string): LiveTree {
  const wanted = TREE_GROUPS.find((item) => item.key === group)?.types ?? [];
  const needle = text.trim().toLowerCase();
  const hardware = tree.hardware
    .map((part) => {
      const partMatches = needle !== "" && part.name.toLowerCase().includes(needle);
      const sensors = part.sensors.filter(
        (sensor) =>
          (wanted.length === 0 || wanted.includes(sensor.type)) &&
          (needle === "" || partMatches || sensor.name.toLowerCase().includes(needle)),
      );
      return { ...part, sensors };
    })
    .filter((part) => part.sensors.length > 0);
  return { ...tree, hardware };
}

/** A value as the table shows it: up to 3 decimals for small numbers
 *  (voltages), fewer for big ones. */
export function sensorNumber(value: number | null | undefined): string {
  if (value === null || value === undefined || !Number.isFinite(value)) return "-";
  const size = Math.abs(value);
  const digits = size >= 100 ? 0 : size >= 10 ? 1 : 3;
  return SENSOR_FORMATS[digits]!.format(value);
}

// One formatter per precision, made once: toLocaleString with options builds
// a new one on every call, which for 600 sensors x 4 figures every second
// was the biggest single cost of the page.
const SENSOR_FORMATS: Record<number, Intl.NumberFormat> = Object.fromEntries(
  [0, 1, 3].map((digits) => [digits, new Intl.NumberFormat("en-US", { maximumFractionDigits: digits, minimumFractionDigits: 0 })]),
);

/** A plain-text snapshot of the table, for a ticket or a report. Columns are
 *  padded with spaces so it lines up in a fixed-width font. */
export function treeText(tree: LiveTree, when: Date = new Date()): string {
  const lines = [`PC Doctor sensor snapshot, ${when.toISOString().replace("T", " ").slice(0, 19)} UTC`, ""];
  const cell = (sensor: LiveTreeSensor, value: number | null | undefined) =>
    value === null || value === undefined ? "-" : `${sensorNumber(value)} ${sensor.unit}`.trim();
  for (const part of tree.hardware) {
    lines.push(part.name);
    const rows = part.sensors.map((sensor) => [
      `  ${sensor.name}`,
      cell(sensor, sensor.value),
      cell(sensor, sensor.min),
      cell(sensor, sensor.max),
      cell(sensor, sensor.avg),
    ]);
    const head = ["  Sensor", "Current", "Min", "Max", "Average"];
    const widths = head.map((title, index) => Math.max(title.length, ...rows.map((row) => row[index]!.length)));
    const pad = (row: string[]) =>
      row.map((text, index) => (index === 0 ? text.padEnd(widths[index]!) : text.padStart(widths[index]!))).join("  ").trimEnd();
    lines.push(pad(head), ...rows.map(pad), "");
  }
  return lines.join("\n").trimEnd() + "\n";
}
