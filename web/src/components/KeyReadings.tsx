// The run page's "Key readings": the numbers a technician looks at first,
// each with the limit the analyzer judged it against and the result of that
// check. Limits come from the API (/api/meta "limits"), so the page never
// shows a number the rules do not use.
import type { Check, Finding, FrameStats, RunDetail } from "../api";
import { formatNumber, hzText } from "../format";
import { SeverityBadge } from "./Bits";
import { CountUp } from "./Motion";

export interface Reading {
  label: string;
  value: string;
  unit: string;
  against: string;
  /** "critical" | "warning" | "info" | "passed" | "dash" (not checked or not judged) */
  status: string;
  word?: string;
  /** For the meter: where the value sits on 0..scale, and the limit's tick. */
  meter?: { value: number; scale: number; tick?: number };
}

/** A meter's scale: a little past the critical limit (or the warning one),
 *  and never shorter than the value itself. */
function scaleFor(value: number, warn?: number, crit?: number): number {
  const top = crit ?? (warn !== undefined ? warn * 1.15 : value);
  return Math.max(top, value) || 1;
}

function tempMeter(value: number, limits: Record<string, number>, warn: string, crit: string) {
  return { value, scale: scaleFor(value, limits[warn], limits[crit]), tick: limits[warn] };
}

const RANK: Record<string, number> = { critical: 3, warning: 2, info: 1 };

/** What the analyzer said about one rule: its worst finding, passed, or not checked. */
export function ruleStatus(code: string, findings: Finding[], checks: Check[]): { status: string; word?: string } {
  const hits = findings.filter((finding) => finding.code === code);
  if (hits.length > 0) {
    const worst = hits.reduce((a, b) => ((RANK[b.severity] ?? 0) > (RANK[a.severity] ?? 0) ? b : a));
    return { status: worst.severity };
  }
  const check = checks.find((item) => item.code === code);
  if (check?.status === "passed") return { status: "passed" };
  if (check?.status === "found") return { status: "warning" };
  return { status: "dash", word: "Not checked" };
}

function limitText(limits: Record<string, number>, warn: string, crit: string | null, unit: string): string {
  const w = limits[warn];
  const c = crit ? limits[crit] : undefined;
  if (w === undefined) return "-";
  return c === undefined
    ? `warning from ${formatNumber(w)} ${unit}`
    : `warning at ${formatNumber(w)} ${unit}, critical at ${formatNumber(c)} ${unit}`;
}

type Verdict = { status: string; word?: string };

/** A reading's own part of a rule: a severity when its condition is met, null
 *  when it is not, "not_judged" when the rule ignores this reading for this
 *  run, undefined when it cannot be told (a limit is missing). */
type Part = "critical" | "warning" | null | "not_judged" | undefined;

const NOT_JUDGED: Verdict = { status: "dash", word: "Not judged" };

/** Splits one rule's verdict between the readings that share it, so a reading
 *  only shows the rule's severity when its own numbers set the rule off.
 *  Never above the rule's own severity, and when the split cannot be told (a
 *  missing limit, or no reading's numbers explain the finding, e.g. an old run
 *  judged with other limits) every reading keeps the rule's verdict. */
export function shareVerdict(base: Verdict, parts: Part[]): Verdict[] {
  if (base.status === "dash") return parts.map(() => base);
  const fired = base.status !== "passed";
  if (!fired) return parts.map((part) => (part === "not_judged" ? NOT_JUDGED : base));
  if (parts.some((part) => part === undefined) || !parts.some((part) => part === "critical" || part === "warning")) {
    return parts.map((part) => (part === "not_judged" ? NOT_JUDGED : base));
  }
  return parts.map((part): Verdict => {
    if (part === "not_judged") return NOT_JUDGED;
    if (part === null || part === undefined) return { status: "passed" };
    return (RANK[part] ?? 0) < (RANK[base.status] ?? 0) ? { status: part } : base;
  });
}

/** The rule's warning/critical comparison for a peak, as in rules/thermal.py gpu_hot (>=). */
function peakPart(value: number, warn?: number, crit?: number): Part {
  if (warn === undefined || crit === undefined) return undefined;
  if (value >= crit) return "critical";
  if (value >= warn) return "warning";
  return null;
}

/** rules/performance.py _stutters: the 1% low only counts when the average is at least this. */
const STUTTER_LOW_MIN_AVG_FPS = 20;

/** The whole of rules/thermal.py cpu_hot: a peak, or a share of the run at a lower line. */
function cpuLimitText(limits: Record<string, number>): string {
  const warn = limits.cpu_temp_warn_c;
  const crit = limits.cpu_temp_crit_c;
  const line = limits.cpu_temp_sustained_c;
  const share = limits.cpu_temp_sustained_share;
  if (warn === undefined || crit === undefined || line === undefined || share === undefined) return "-";
  return `warning at ${formatNumber(warn)} °C, or ${formatNumber(line)} °C for ${formatNumber(share * 100)}% of the run; critical at ${formatNumber(crit)} °C`;
}

export function keyReadings(run: RunDetail, limits: Record<string, number>): Reading[] {
  const rows: Reading[] = [];
  const frames = run.frame_stats;
  const sensors = run.sensor_stats;
  const status = (code: string) => ruleStatus(code, run.findings, run.checks);

  if (frames) {
    const rates = [...new Set((run.capture_facts?.displays ?? []).map((d) => d.refresh_hz).filter(Boolean))];
    rows.push({
      label: "Average FPS",
      value: formatNumber(frames.avg_fps),
      unit: "FPS",
      against: rates.length === 1 && rates[0] ? `screen runs at ${hzText(rates[0])}` : "-",
      status: "dash",
      word: "Not judged",
      meter:
        rates.length === 1 && rates[0]
          ? { value: frames.avg_fps, scale: Math.max(frames.avg_fps, Math.round(rates[0])) }
          : undefined,
    });
    const ratio = limits.stutter_low_ratio_warn;
    const perMin = limits.stutter_spikes_per_min_warn;
    // The same comparisons as rules/performance.py _stutters:
    //   many_spikes = spikes_per_min >= stutter_spikes_per_min_warn
    //   poor_lows = low_ratio < stutter_low_ratio_warn and avg_fps >= 20
    const lowJudged = frames.avg_fps >= STUTTER_LOW_MIN_AVG_FPS;
    const lowRatio =
      (frames as FrameStats & { low_ratio?: number }).low_ratio ??
      (frames.avg_fps > 0 ? frames.fps_1pct_low / frames.avg_fps : 0);
    // Rules 2026.12.3: hitches of 100 ms+ at separate times (not one burst)
    // are stutter however few; the finding then lists their times.
    const stutterFinding = run.findings.find((finding) => finding.code === "performance.stutter");
    const apartAt = stutterFinding?.evidence?.hitches_apart_at_s;
    const hitchesApart = Array.isArray(apartAt) && apartAt.length >= 2;
    const [lowVerdict = NOT_JUDGED, spikeVerdict = NOT_JUDGED, hitchVerdict = NOT_JUDGED] = shareVerdict(
      status("performance.stutter"),
      [
        !lowJudged ? "not_judged" : ratio === undefined ? undefined : lowRatio < ratio ? "warning" : null,
        perMin === undefined ? undefined : frames.spikes_per_min >= perMin ? "warning" : null,
        hitchesApart ? "warning" : null,
      ],
    );
    rows.push({
      label: "1% low FPS",
      value: formatNumber(frames.fps_1pct_low),
      unit: "FPS",
      against:
        ratio === undefined
          ? "-"
          : lowJudged
            ? `a problem below ${formatNumber(ratio * frames.avg_fps)} FPS (${formatNumber(ratio * 100)}% of the average)`
            : `not judged when the average is under ${STUTTER_LOW_MIN_AVG_FPS} FPS`,
      ...lowVerdict,
      meter:
        frames.avg_fps > 0
          ? {
              value: frames.fps_1pct_low,
              scale: frames.avg_fps,
              tick: ratio !== undefined && lowJudged ? ratio * frames.avg_fps : undefined,
            }
          : undefined,
    });
    rows.push({
      label: "Frame-time spikes",
      value: formatNumber(frames.spikes_per_min),
      unit: "per min",
      against: perMin !== undefined ? `a problem from ${formatNumber(perMin)} per min` : "-",
      ...spikeVerdict,
      meter:
        perMin !== undefined
          ? { value: frames.spikes_per_min, scale: Math.max(perMin * 2, frames.spikes_per_min), tick: perMin }
          : undefined,
    });
    if (frames.hitch_count !== undefined && frames.hitch_count !== null) {
      rows.push({
        label: "Hitches of 0.1 s or more",
        value: formatNumber(frames.hitch_count),
        unit: "",
        // Two in one burst are only a note (rules/performance.py _stutters).
        against: "a problem from 2 at separate times",
        ...hitchVerdict,
      });
    }
  }
  if (sensors.cpu_temp_c) {
    rows.push({
      label: "CPU temperature, peak",
      value: formatNumber(sensors.cpu_temp_c.max),
      unit: "°C",
      against: cpuLimitText(limits),
      // The run data has no share-of-time number, so this keeps the rule's own verdict.
      ...status("thermal.cpu_hot"),
      meter: tempMeter(sensors.cpu_temp_c.max, limits, "cpu_temp_warn_c", "cpu_temp_crit_c"),
    });
  }
  // rules/thermal.py gpu_hot fires on the core or the hot spot: core >= gpu_temp_warn_c or
  // hotspot >= gpu_hotspot_warn_c, critical when either is >= its critical limit (peaks).
  const core = sensors.gpu_temp_c;
  const spot = sensors.gpu_hotspot_c;
  const gpuParts: Part[] = [];
  if (core) gpuParts.push(peakPart(core.max, limits.gpu_temp_warn_c, limits.gpu_temp_crit_c));
  if (spot) gpuParts.push(peakPart(spot.max, limits.gpu_hotspot_warn_c, limits.gpu_hotspot_crit_c));
  const gpuVerdicts = shareVerdict(status("thermal.gpu_hot"), gpuParts);
  if (core) {
    rows.push({
      label: "GPU temperature, peak",
      value: formatNumber(core.max),
      unit: "°C",
      against: limitText(limits, "gpu_temp_warn_c", "gpu_temp_crit_c", "°C"),
      ...(gpuVerdicts[0] ?? NOT_JUDGED),
      meter: tempMeter(core.max, limits, "gpu_temp_warn_c", "gpu_temp_crit_c"),
    });
  }
  if (spot) {
    rows.push({
      label: "GPU hot spot, peak",
      value: formatNumber(spot.max),
      unit: "°C",
      against: limitText(limits, "gpu_hotspot_warn_c", "gpu_hotspot_crit_c", "°C"),
      ...(gpuVerdicts[core ? 1 : 0] ?? NOT_JUDGED),
      meter: tempMeter(spot.max, limits, "gpu_hotspot_warn_c", "gpu_hotspot_crit_c"),
    });
  }
  if (sensors.ram_used_pct) {
    rows.push({
      label: "RAM in use, usual peak",
      value: formatNumber(sensors.ram_used_pct.p95),
      unit: "%",
      against: limitText(limits, "ram_used_warn_pct", null, "%"),
      ...status("memory.ram_exhausted"),
      meter: { value: sensors.ram_used_pct.p95, scale: 100, tick: limits.ram_used_warn_pct },
    });
  }
  if (sensors.gpu_vram_used_pct) {
    rows.push({
      label: "Video memory, usual peak",
      value: formatNumber(sensors.gpu_vram_used_pct.p95),
      unit: "%",
      against: limitText(limits, "vram_used_warn_pct", null, "%"),
      ...status("gpu.vram_exhausted"),
      meter: { value: sensors.gpu_vram_used_pct.p95, scale: 100, tick: limits.vram_used_warn_pct },
    });
  }
  return rows;
}

function Meter({ meter }: { meter: NonNullable<Reading["meter"]> }) {
  const pct = (value: number) => `${Math.min(100, Math.max(0, (value / meter.scale) * 100))}%`;
  return (
    <div className="meter" aria-hidden="true">
      <div className="fill" style={{ width: pct(meter.value) }} />
      {meter.tick !== undefined && <div className="tick" style={{ left: pct(meter.tick) }} />}
    </div>
  );
}

/** The key readings as an instrument cluster: label, big number, a meter
 *  with the limit's tick, the result as a light and a word, the limit. */
export function KeyReadings({ run, limits }: { run: RunDetail; limits: Record<string, number> }) {
  const rows = keyReadings(run, limits);
  if (rows.length === 0) return null;
  return (
    <section aria-labelledby="key-readings" className="stack-8">
      <div className="section-title">
        <h2 id="key-readings" className="panel-label">
          Key readings
        </h2>
        <span className="muted small">the mark on each bar is where a reading becomes a problem</span>
      </div>
      {run.rules_outdated && <p className="muted small">Judged with older rules. The limits shown are today's.</p>}
      <div className="cluster">
        {rows.map((row) => (
          <div key={row.label} className={`readout ${row.status}`}>
            <div className="label">{row.label}</div>
            <div className="value">
              <CountUp value={row.value} />
              <span className="unit">{row.unit}</span>
            </div>
            {row.meter ? <Meter meter={row.meter} /> : <div className="meter-space" aria-hidden="true" />}
            <div>
              <SeverityBadge level={row.status} word={row.word} />
            </div>
            <div className="against">{row.against === "-" ? "no limit" : row.against}</div>
          </div>
        ))}
      </div>
    </section>
  );
}
