// Time-series charts for a run: frame times and sensor readings.
//
// One y-axis per chart (never two scales on one plot): readings with different
// units get their own small chart. A series keeps its color everywhere - CPU
// is always the first color, GPU the second. The crosshair tooltip lists every
// series at that moment, and the statistics table under the charts carries the
// same numbers for anyone who cannot read them off a line.
import {
  CartesianGrid,
  Line,
  LineChart,
  ReferenceArea,
  ReferenceLine,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis,
} from "recharts";

import type { FrameStats, Series } from "../api";
import { formatNumber } from "../format";

interface SeriesSpec {
  key: string;
  label: string;
  color: string;
}

// Axis numbers in the muted text colour: Recharts would paint them in the
// axis line's colour, which is too faint to read (1.9:1 on the panel).
export const AXIS_TICK = { fill: "var(--muted)" };

/** An axis tick: a decimal only where the tick has one. formatNumber drops
 * decimals from 100 up, so ticks at 109.5 and 110 both read "110". */
export function axisNumber(value: number): string {
  return value.toLocaleString(undefined, { maximumFractionDigits: 1 });
}

function clock(seconds: number): string {
  const whole = Math.max(0, Math.round(seconds));
  return `${Math.floor(whole / 60)}:${String(whole % 60).padStart(2, "0")}`;
}

interface TipProps {
  active?: boolean;
  label?: number | string;
  payload?: { dataKey?: string | number; value?: number | null }[];
  series: SeriesSpec[];
  unit: string;
}

function ChartTip({ active, label, payload, series, unit }: TipProps) {
  if (!active || !payload || payload.length === 0) return null;
  return (
    <div className="chart-tip">
      <div className="when">at {clock(Number(label))}</div>
      {series.map((spec) => {
        const item = payload.find((entry) => entry.dataKey === spec.key);
        if (!item || item.value === null || item.value === undefined) return null;
        return (
          <div className="line" key={spec.key}>
            <span>
              <span className="key" style={{ borderColor: spec.color }} />
              {spec.label}
            </span>
            <b>{formatNumber(item.value, unit)}</b>
          </div>
        );
      })}
    </div>
  );
}

interface TimeChartProps {
  title: string;
  unit: string;
  rows: Record<string, number | null>[];
  series: SeriesSpec[];
  note?: string;
  zeroBased?: boolean;
  /** One limit line (kept for callers that draw a single line). */
  limit?: LimitLine;
  /** Several limit lines, e.g. one per part on the temperatures chart. */
  limits?: LimitLine[];
  wide?: boolean;
  /** Stretches of the x-axis to shade, [from, to] in seconds. */
  shaded?: [number, number][];
}

export interface LimitLine {
  value: number;
  label: string;
  crossed?: boolean;
}

type LabelPosition = "insideTopRight" | "insideBottomRight";

/** Label positions for limit lines: highest line's label sits above it; a line
 *  close below its neighbour puts its label underneath so the two don't stack. */
function placeLimitLabels(lines: LimitLine[]): (LimitLine & { position: LabelPosition })[] {
  const sorted = [...lines].sort((a, b) => b.value - a.value);
  const placed: (LimitLine & { position: LabelPosition })[] = [];
  for (const line of sorted) {
    const prev = placed[placed.length - 1];
    const close = prev !== undefined && prev.value - line.value < 8;
    const position: LabelPosition = close && prev.position === "insideTopRight" ? "insideBottomRight" : "insideTopRight";
    placed.push({ ...line, position });
  }
  return placed;
}

export function TimeChart({ title, unit, rows, series, note, zeroBased, limit, limits, wide, shaded }: TimeChartProps) {
  const last = rows.length > 0 ? Number(rows[rows.length - 1]?.t ?? 0) : 0;
  const limitLines = placeLimitLabels([...(limit ? [limit] : []), ...(limits ?? [])]);
  return (
    <div className={wide ? "chart-box wide" : "chart-box"}>
      <div className="chart-head">
        <h3>
          {title}, <span className="unit">{unit}</span>
        </h3>
        {/* One series is named by the title; two or more always get a legend. */}
        {series.length > 1 && (
          <div className="legend">
            {series.map((spec) => (
              <span key={spec.key}>
                <span className="key" style={{ borderColor: spec.color }} />
                {spec.label}
              </span>
            ))}
          </div>
        )}
      </div>
      <div className="chart" role="img" aria-label={`${title} over the run, in ${unit}`}>
        <ResponsiveContainer width="100%" height="100%">
          <LineChart data={rows} margin={{ top: 8, right: 12, bottom: 0, left: 0 }}>
            <CartesianGrid stroke="var(--grid)" vertical={false} />
            <XAxis
              dataKey="t"
              type="number"
              domain={[0, last]}
              tickFormatter={clock}
              stroke="var(--axis)"
              tick={AXIS_TICK}
              tickLine={false}
              tickCount={7}
            />
            <YAxis
              width={46}
              stroke="var(--axis)"
              tick={AXIS_TICK}
              axisLine={false}
              tickLine={false}
              domain={zeroBased ? [0, "auto"] : ["auto", "auto"]}
              tickFormatter={axisNumber}
              allowDecimals={false}
            />
            <Tooltip
              content={<ChartTip series={series} unit={unit} />}
              cursor={{ stroke: "var(--axis)", strokeWidth: 1 }}
              isAnimationActive={false}
            />
            {/* Shaded stretches sit behind the lines, in the axis colour: context, not data. */}
            {(shaded ?? []).map(([from, to]) => (
              <ReferenceArea
                key={`${from}-${to}`}
                x1={from}
                x2={to}
                ifOverflow="hidden"
                fill="var(--axis)"
                fillOpacity={0.45}
                stroke="none"
              />
            ))}
            {/* extendDomain: a limit above (or below) the readings still shows. */}
            {limitLines.map((line) => (
              <ReferenceLine
                key={line.label}
                y={line.value}
                ifOverflow="extendDomain"
                stroke={line.crossed ? "var(--warning)" : "var(--axis)"}
                strokeDasharray="4 3"
                label={{ value: line.label, position: line.position, fill: "var(--muted)", fontSize: 12 }}
              />
            ))}
            {series.map((spec) => (
              <Line
                key={spec.key}
                dataKey={spec.key}
                name={spec.label}
                stroke={spec.color}
                strokeWidth={2}
                strokeLinejoin="round"
                strokeLinecap="round"
                dot={false}
                activeDot={{ r: 4, stroke: "var(--surface)", strokeWidth: 2 }}
                connectNulls={false}
                isAnimationActive={false}
              />
            ))}
          </LineChart>
        </ResponsiveContainer>
      </div>
      {note && <p className="muted small">{note}</p>}
    </div>
  );
}

/** Turn column arrays ({t: [...], a: [...]}) into one object per point. */
export function toRows(
  t: number[],
  columns: Record<string, (number | null)[] | undefined>,
): Record<string, number | null>[] {
  return t.map((time, index) => {
    const row: Record<string, number | null> = { t: time };
    for (const [key, values] of Object.entries(columns)) {
      if (values) row[key] = values[index] ?? null;
    }
    return row;
  });
}

// Sensor charts, grouped by unit. Colors follow the part, not the position:
// CPU is always --series-1 and GPU always --series-2.
export const SENSOR_CHARTS: { title: string; unit: string; zeroBased?: boolean; note?: string; series: SeriesSpec[] }[] = [
  {
    title: "Temperatures",
    unit: "°C",
    series: [
      { key: "cpu_temp_c", label: "CPU", color: "var(--series-1)" },
      { key: "gpu_temp_c", label: "GPU", color: "var(--series-2)" },
      { key: "gpu_hotspot_c", label: "GPU hot spot", color: "var(--series-3)" },
    ],
  },
  {
    title: "Load",
    unit: "%",
    zeroBased: true,
    series: [
      { key: "cpu_load_pct", label: "CPU (all cores)", color: "var(--series-1)" },
      { key: "gpu_load_pct", label: "GPU", color: "var(--series-2)" },
      { key: "cpu_core_max_load_pct", label: "Busiest CPU core", color: "var(--series-3)" },
    ],
  },
  {
    title: "Clock speed",
    unit: "MHz",
    series: [
      { key: "cpu_clock_mhz", label: "CPU", color: "var(--series-1)" },
      { key: "gpu_clock_mhz", label: "GPU", color: "var(--series-2)" },
    ],
  },
  {
    title: "CPU speed compared with normal",
    unit: "%",
    note: "100 is the CPU's normal speed. Above 100 is its short speed boost. Well under 100 during a game means something holds it back, such as heat or a power setting.",
    series: [{ key: "cpu_perf_pct", label: "CPU", color: "var(--series-1)" }],
  },
  {
    title: "Power",
    unit: "W",
    zeroBased: true,
    series: [
      { key: "cpu_power_w", label: "CPU", color: "var(--series-1)" },
      { key: "gpu_power_w", label: "GPU", color: "var(--series-2)" },
    ],
  },
  {
    title: "Memory in use",
    unit: "%",
    zeroBased: true,
    series: [
      { key: "ram_used_pct", label: "RAM", color: "var(--series-4)" },
      { key: "gpu_vram_used_pct", label: "Video memory", color: "var(--series-5)" },
    ],
  },
];

/** Limit lines for the temperatures chart: one per part whose peak comes
 *  within 15 °C of (or goes over) its own warning limit, so a cool run's chart
 *  is not squashed by an empty band up to the limit, and a part over its limit
 *  is never hidden behind another part's line. */
export function temperatureLimits(
  columns: Record<string, (number | null)[] | undefined>,
  limits: Record<string, number>,
): Required<LimitLine>[] {
  const parts: [string, string, string][] = [
    ["cpu_temp_c", "cpu_temp_warn_c", "CPU warning"],
    ["gpu_temp_c", "gpu_temp_warn_c", "GPU warning"],
    ["gpu_hotspot_c", "gpu_hotspot_warn_c", "GPU hot spot warning"],
  ];
  const lines: Required<LimitLine>[] = [];
  for (const [key, name, label] of parts) {
    const limit = limits[name];
    const values = (columns[key] ?? []).filter((value): value is number => value !== null && Number.isFinite(value));
    if (limit === undefined || !Number.isFinite(limit) || values.length === 0) continue;
    const peak = values.reduce((top, value) => Math.max(top, value), -Infinity);
    if (peak >= limit - 15) lines.push({ value: limit, label: `${label} ${formatNumber(limit)} °C`, crossed: peak >= limit });
  }
  return lines;
}

/** The frame-time chart's line without the long gaps (frames over a second
 *  apart: an alt-tab, a loading screen), which the frame-time numbers leave
 *  out, and where those gaps were, to shade.
 *
 *  The series keeps each bucket's average and slowest frame, so a bucket with
 *  a gap in it peaks at the gap (3,600 ms on a smooth run). Those buckets are
 *  left out of the line, which breaks there. Each gap is shaded from when its
 *  last frame before it was shown to when the next one was: the analysis
 *  gives when each gap ended, counted from the first frame, and the series'
 *  first time is that first frame on the chart's clock. */
export function frameGaps(
  frames: NonNullable<Series["frames"]>,
  stats: Pick<FrameStats, "long_gap_at_s" | "long_gap_ms_list"> | null | undefined,
): { avg_ms: (number | null)[]; max_ms: (number | null)[]; shaded: [number, number][] } {
  const ends = stats?.long_gap_at_s ?? [];
  const lengths = stats?.long_gap_ms_list ?? [];
  if (ends.length === 0 || ends.length !== lengths.length || frames.t.length === 0) {
    return { avg_ms: frames.avg_ms, max_ms: frames.max_ms, shaded: [] };
  }
  const start = frames.t[0] ?? 0;
  const shaded = ends.map((end, index): [number, number] => {
    const to = start + end;
    return [Math.max(start, to - (lengths[index] ?? 0) / 1000), to];
  });
  // Every frame at least as long as the shortest gap is a gap (the series
  // rounds to 3 decimals, hence the small allowance).
  const shortest = Math.min(...lengths) - 0.01;
  const inGap = frames.max_ms.map((worst) => worst >= shortest);
  return {
    avg_ms: frames.avg_ms.map((value, index) => (inGap[index] ? null : value)),
    max_ms: frames.max_ms.map((value, index) => (inGap[index] ? null : value)),
    shaded,
  };
}

export function RunCharts({
  series,
  limits = {},
  frameStats,
}: {
  series: Series;
  limits?: Record<string, number>;
  frameStats?: FrameStats | null;
}) {
  const charts = [];
  const frames = series.frames;
  if (frames && frames.t.length > 1) {
    const gaps = frameGaps(frames, frameStats);
    const note = [
      "Lower and flatter is better. Peaks in the slowest-frame line are stutters: single frames that took far longer than the ones around them.",
      gaps.shaded.length > 0
        ? "Shaded: times with no new frame for over a second, such as while another window was in front (alt-tab). They are left out of the line and not counted."
        : "",
    ]
      .filter(Boolean)
      .join(" ");
    charts.push(
      <TimeChart
        key="frames"
        title="Frame time"
        unit="ms"
        zeroBased
        wide
        rows={toRows(frames.t, { max_ms: gaps.max_ms, avg_ms: gaps.avg_ms })}
        series={[
          { key: "avg_ms", label: "Average", color: "var(--series-1)" },
          { key: "max_ms", label: "Slowest frame", color: "var(--series-2)" },
        ]}
        shaded={gaps.shaded}
        note={note}
      />,
    );
  }
  const sensors = series.sensors;
  if (sensors && sensors.t.length > 1) {
    for (const chart of SENSOR_CHARTS) {
      const present = chart.series.filter((spec) =>
        (sensors[spec.key] ?? []).some((value) => value !== null),
      );
      if (present.length === 0) continue;
      const columns: Record<string, (number | null)[] | undefined> = {};
      for (const spec of present) columns[spec.key] = sensors[spec.key];
      charts.push(
        <TimeChart
          key={chart.title}
          title={chart.title}
          unit={chart.unit}
          zeroBased={chart.zeroBased}
          rows={toRows(sensors.t, columns)}
          series={present}
          note={chart.note}
          limits={chart.unit === "°C" ? temperatureLimits(columns, limits) : undefined}
        />,
      );
    }
  }
  if (charts.length === 0) return null;
  return <div className="charts">{charts}</div>;
}
