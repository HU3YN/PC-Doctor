// The run page's Battery section: Windows' own battery report from a laptop
// (collector 1.0.9, specs.json battery_report). A small chart of the full
// charge capacity against the design capacity per period, and the facts.
//
// Chart conventions as in Charts.tsx: one y-axis, colours from --series-N
// (full charge is --series-1, design --series-2), a legend for two series,
// a crosshair tooltip with every series, and the same numbers in a table.
import {
  CartesianGrid,
  Line,
  LineChart,
  ReferenceLine,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from "recharts";

import type { BatteryPeriod, BatteryReport as Report } from "../api";
import { formatNumber } from "../format";
import { TableWrap } from "./Bits";
import { AXIS_TICK, axisNumber } from "./Charts";

const SERIES = [
  { key: "full", label: "Full charge", color: "var(--series-1)" },
  { key: "design", label: "Design", color: "var(--series-2)" },
] as const;

export interface BatteryRow {
  label: string;
  /** Wh, or null when that period had no reading. */
  full: number | null;
  design: number | null;
  /** The report's very first period, shown before a gap. */
  first?: boolean;
}

function wh(mwh: number | null | undefined): number | null {
  return mwh != null && Number.isFinite(mwh) && mwh > 0 ? Math.round(mwh / 100) / 10 : null;
}

/** "2026-06-01" -> "1 Jun"; anything else as it came. */
export function periodLabel(start: string | null | undefined): string {
  if (!start) return "?";
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(start);
  if (!match) return start.slice(0, 10);
  const month = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, 1)).toLocaleString("en-GB", {
    month: "short",
    timeZone: "UTC",
  });
  return `${Number(match[3])} ${month}`;
}

/** The chart's rows, oldest first: the first period (when the collector kept
 *  it apart from the last 12), then the last periods. */
export function batteryRows(report: Report): BatteryRow[] {
  const toRow = (period: BatteryPeriod, first = false): BatteryRow => ({
    label: periodLabel(period.start),
    full: wh(period.full_charge_capacity_mwh),
    design: wh(period.design_capacity_mwh),
    ...(first ? { first: true } : {}),
  });
  const rows = (report.capacity_history ?? []).map((period) => toRow(period));
  if (report.capacity_history_first) rows.unshift(toRow(report.capacity_history_first, true));
  return rows.filter((row) => row.full !== null || row.design !== null);
}

/** Full charge as a share of design, rounded, or null. */
export function healthPct(report: Report): number | null {
  const design = report.design_capacity_mwh;
  const full = report.full_charge_capacity_mwh;
  if (design == null || full == null || !(design > 0) || !Number.isFinite(full)) return null;
  return Math.round((full / design) * 100);
}

/** 7800 -> "2 h 10 min". */
export function runtimeText(seconds: number | null | undefined): string | null {
  if (seconds == null || !Number.isFinite(seconds) || seconds <= 0) return null;
  const minutes = Math.round(seconds / 60);
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  if (hours === 0) return `${rest} min`;
  return rest === 0 ? `${hours} h` : `${hours} h ${rest} min`;
}

export function runtimeLine(report: Report): string | null {
  const estimate = report.life_estimate ?? report.life_estimate_since_install;
  if (!estimate) return null;
  const now = runtimeText(estimate.active_seconds_full_charge);
  const fresh = runtimeText(estimate.active_seconds_design);
  if (now && fresh) return `about ${now} now, ${fresh} when new (screen on)`;
  if (now) return `about ${now} (screen on)`;
  return null;
}

export function usageLine(report: Report): string | null {
  const usage = report.recent_usage;
  if (!usage || !usage.entries) return null;
  const parts = [
    usage.on_battery != null ? `${usage.on_battery} on battery` : null,
    usage.on_ac != null ? `${usage.on_ac} on the charger` : null,
    usage.sleep != null ? `${usage.sleep} asleep` : null,
  ].filter(Boolean);
  const span = usage.first_day && usage.last_day ? ` from ${usage.first_day} to ${usage.last_day}` : "";
  return `${usage.entries} entries${span}${parts.length ? `: ${parts.join(", ")}` : ""}`;
}

interface TipProps {
  active?: boolean;
  label?: string | number;
  payload?: { dataKey?: string | number; value?: number | null }[];
}

function BatteryTip({ active, label, payload }: TipProps) {
  if (!active || !payload || payload.length === 0) return null;
  return (
    <div className="chart-tip">
      <div className="when">from {label}</div>
      {SERIES.map((spec) => {
        const item = payload.find((entry) => entry.dataKey === spec.key);
        if (!item || item.value == null) return null;
        return (
          <div className="line" key={spec.key}>
            <span>
              <span className="key" style={{ borderColor: spec.color }} />
              {spec.label}
            </span>
            <b>{formatNumber(item.value, "Wh")}</b>
          </div>
        );
      })}
    </div>
  );
}

function CapacityChart({ rows, design }: { rows: BatteryRow[]; design: number | null }) {
  return (
    <div className="chart-box">
      <div className="chart-head">
        <h3>
          Capacity by period, <span className="unit">Wh</span>
        </h3>
        <div className="legend">
          {SERIES.map((spec) => (
            <span key={spec.key}>
              <span className="key" style={{ borderColor: spec.color }} />
              {spec.label}
            </span>
          ))}
        </div>
      </div>
      <div className="chart" role="img" aria-label="Battery full charge capacity against design capacity, in Wh, per period">
        <ResponsiveContainer width="100%" height="100%">
          <LineChart data={rows} margin={{ top: 8, right: 12, bottom: 0, left: 0 }}>
            <CartesianGrid stroke="var(--grid)" vertical={false} />
            <XAxis dataKey="label" stroke="var(--axis)" tick={AXIS_TICK} tickLine={false} interval="preserveStartEnd" />
            <YAxis
              width={46}
              stroke="var(--axis)"
              tick={AXIS_TICK}
              axisLine={false}
              tickLine={false}
              domain={[0, "auto"]}
              tickFormatter={axisNumber}
            />
            <Tooltip content={<BatteryTip />} cursor={{ stroke: "var(--axis)", strokeWidth: 1 }} isAnimationActive={false} />
            {design !== null && (
              <ReferenceLine
                y={Math.round(design * 6) / 10}
                ifOverflow="extendDomain"
                stroke="var(--axis)"
                strokeDasharray="4 3"
                label={{ value: "60% of design", position: "insideBottomRight", fill: "var(--muted)", fontSize: 12 }}
              />
            )}
            {SERIES.map((spec) => (
              <Line
                key={spec.key}
                dataKey={spec.key}
                name={spec.label}
                stroke={spec.color}
                strokeWidth={2}
                strokeLinejoin="round"
                strokeLinecap="round"
                dot={rows.length < 3}
                activeDot={{ r: 4, stroke: "var(--surface)", strokeWidth: 2 }}
                connectNulls={false}
                isAnimationActive={false}
              />
            ))}
          </LineChart>
        </ResponsiveContainer>
      </div>
      <p className="muted small">
        Lower full charge means less run time. Batteries are usually replaced below about 60-70% of their design
        capacity.
        {rows.some((row) => row.first) && " The first point is the oldest period in the report; later points are its last periods."}
      </p>
    </div>
  );
}

/** Renders nothing for a run without a battery report (desktops, older collectors). */
export function BatteryReport({ report }: { report?: Report | null }) {
  if (!report) return null;
  const health = healthPct(report);
  const rows = batteryRows(report);
  const battery = report.batteries?.[0];
  const name = [battery?.manufacturer, battery?.model].filter(Boolean).join(" ");
  const runtime = runtimeLine(report);
  const usage = usageLine(report);
  const design = wh(report.design_capacity_mwh);
  if (health === null && rows.length === 0 && !report.error) return null;
  return (
    <section className="section" aria-labelledby="battery">
      <div className="section-title">
        <h2 id="battery">Battery</h2>
        <span className="muted">from Windows&apos; battery report</span>
      </div>
      {report.error && health === null && <p className="muted">The battery report could not be read: {report.error}.</p>}
      {health !== null && (
        <dl className="kv">
          <dt>Health</dt>
          <dd>
            {health}% of its design capacity ({formatNumber(wh(report.full_charge_capacity_mwh), "Wh")} of{" "}
            {formatNumber(design, "Wh")})
          </dd>
          {report.cycle_count != null && (
            <>
              <dt>Charge cycles</dt>
              <dd>{formatNumber(report.cycle_count)}</dd>
            </>
          )}
          {runtime && (
            <>
              <dt>Run time on a full charge</dt>
              <dd>{runtime}</dd>
            </>
          )}
          {name && (
            <>
              <dt>Battery</dt>
              <dd>
                {name}
                {report.chemistry ? ` (${report.chemistry})` : ""}
                {(report.batteries?.length ?? 0) > 1 ? `, and ${(report.batteries?.length ?? 1) - 1} more` : ""}
              </dd>
            </>
          )}
          {usage && (
            <>
              <dt>Recent use</dt>
              <dd>{usage}</dd>
            </>
          )}
        </dl>
      )}
      {rows.length > 1 && (
        <div className="stack-4">
          <CapacityChart rows={rows} design={design} />
          <details>
            <summary>Capacity by period as a table</summary>
            <TableWrap label="Battery capacity by period">
              <table>
                <thead>
                  <tr>
                    <th>From</th>
                    <th className="num">Full charge</th>
                    <th className="num">Design</th>
                    <th className="num">Health</th>
                  </tr>
                </thead>
                <tbody>
                  {rows.map((row, index) => (
                    <tr key={`${row.label}-${index}`}>
                      <td>{row.label}</td>
                      <td className="num">{formatNumber(row.full, "Wh")}</td>
                      <td className="num">{formatNumber(row.design, "Wh")}</td>
                      <td className="num">
                        {row.full !== null && row.design ? `${Math.round((row.full / row.design) * 100)}%` : "-"}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </TableWrap>
          </details>
        </div>
      )}
    </section>
  );
}
