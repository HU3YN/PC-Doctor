// The run page's "Key readings": the numbers a technician looks at first,
// each with the limit the analyzer judged it against and the result of that
// check. Limits come from the API (/api/meta "limits"), so the page never
// shows a number the rules do not use.
import type { Check, Finding, RunDetail } from "../api";
import { formatNumber, hzText } from "../format";
import { SeverityBadge } from "./Bits";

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
    : `warning ${formatNumber(w)} ${unit}, critical ${formatNumber(c)} ${unit}`;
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
    rows.push({
      label: "1% low FPS",
      value: formatNumber(frames.fps_1pct_low),
      unit: "FPS",
      against:
        ratio !== undefined
          ? `stutter below ${formatNumber(ratio * 100)}% of the average (${formatNumber(ratio * frames.avg_fps)} FPS)`
          : "-",
      ...status("performance.stutter"),
      meter:
        frames.avg_fps > 0
          ? { value: frames.fps_1pct_low, scale: frames.avg_fps, tick: ratio !== undefined ? ratio * frames.avg_fps : undefined }
          : undefined,
    });
    const perMin = limits.stutter_spikes_per_min_warn;
    rows.push({
      label: "Frame-time spikes",
      value: formatNumber(frames.spikes_per_min),
      unit: "per min",
      against: perMin !== undefined ? `stutter from ${formatNumber(perMin)} per min` : "-",
      ...status("performance.stutter"),
      meter:
        perMin !== undefined
          ? { value: frames.spikes_per_min, scale: Math.max(perMin * 2, frames.spikes_per_min), tick: perMin }
          : undefined,
    });
  }
  if (sensors.cpu_temp_c) {
    rows.push({
      label: "CPU temperature, peak",
      value: formatNumber(sensors.cpu_temp_c.max),
      unit: "°C",
      against: limitText(limits, "cpu_temp_warn_c", "cpu_temp_crit_c", "°C"),
      ...status("thermal.cpu_hot"),
      meter: tempMeter(sensors.cpu_temp_c.max, limits, "cpu_temp_warn_c", "cpu_temp_crit_c"),
    });
  }
  if (sensors.gpu_temp_c) {
    rows.push({
      label: "GPU temperature, peak",
      value: formatNumber(sensors.gpu_temp_c.max),
      unit: "°C",
      against: limitText(limits, "gpu_temp_warn_c", "gpu_temp_crit_c", "°C"),
      ...status("thermal.gpu_hot"),
      meter: tempMeter(sensors.gpu_temp_c.max, limits, "gpu_temp_warn_c", "gpu_temp_crit_c"),
    });
  }
  if (sensors.gpu_hotspot_c) {
    rows.push({
      label: "GPU hot spot, peak",
      value: formatNumber(sensors.gpu_hotspot_c.max),
      unit: "°C",
      against: limitText(limits, "gpu_hotspot_warn_c", "gpu_hotspot_crit_c", "°C"),
      ...status("thermal.gpu_hot"),
      meter: tempMeter(sensors.gpu_hotspot_c.max, limits, "gpu_hotspot_warn_c", "gpu_hotspot_crit_c"),
    });
  }
  if (sensors.ram_used_pct) {
    rows.push({
      label: "RAM in use (95th pct)",
      value: formatNumber(sensors.ram_used_pct.p95),
      unit: "%",
      against: limitText(limits, "ram_used_warn_pct", null, "%"),
      ...status("memory.ram_exhausted"),
      meter: { value: sensors.ram_used_pct.p95, scale: 100, tick: limits.ram_used_warn_pct },
    });
  }
  if (sensors.gpu_vram_used_pct) {
    rows.push({
      label: "Video memory (95th pct)",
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
        <span className="muted small">the tick on each bar is the limit the analysis uses</span>
      </div>
      <div className="cluster">
        {rows.map((row) => (
          <div key={row.label} className={`readout ${row.status}`}>
            <div className="label">{row.label}</div>
            <div className="value">
              {row.value}
              <span className="unit">{row.unit}</span>
            </div>
            {row.meter && <Meter meter={row.meter} />}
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
