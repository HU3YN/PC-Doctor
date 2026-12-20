// The live monitor: a PC streams its sensor readings (and, during a
// capture, frame times) into a session, and this page polls them about once
// a second. Tiles for the readings a technician watches, history charts, a
// graphics load test, and every sensor the PC reads.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { memo, useId, useMemo, useState } from "react";
import { Link, useParams } from "react-router-dom";

import { ApiError, api, type LiveBenchmark, type LiveTree, type LiveView } from "../api";
import { ErrorNotice, Icon, Loading, SeverityBadge, TableWrap } from "../components/Bits";
import { SENSOR_CHARTS, TimeChart, temperatureLimits } from "../components/Charts";
import { BenchPointer } from "../components/BenchLink";
import { GpuLoadTest } from "../components/GpuLoadTest";
import { SensorTree } from "../components/SensorTree";
import { formatDuration, formatNumber } from "../format";
import { Swap } from "../components/Motion";
import {
  COMBINED_POWER,
  EMPTY_HISTORY,
  TILES,
  current,
  extremes,
  lastSeconds,
  limitWords,
  meterScale,
  mergeHistory,
  thin,
  thinFrames,
  tileState,
  withFallback,
  type History,
  type Row,
  type TileSpec,
} from "../monitor";

function ago(seconds: number | null): string {
  if (seconds === null) return "nothing yet";
  const gone = Math.max(0, Math.round(Date.now() / 1000 - seconds));
  return gone < 2 ? "just now" : `${gone} s ago`;
}

export function LiveListPage() {
  const client = useQueryClient();
  const sessions = useQuery({ queryKey: ["live"], queryFn: api.liveSessions, refetchInterval: 5000 });
  const [label, setLabel] = useState("");
  const open = useMutation({
    mutationFn: () => api.openLive(label),
    onSuccess: () => client.invalidateQueries({ queryKey: ["live"] }),
  });
  // On the master itself the page is "localhost", which the PC being tested
  // cannot reach: use this computer's network address instead (as the QR code does).
  const info = useQuery({ queryKey: ["collector"], queryFn: api.collector });
  const local = ["localhost", "127.0.0.1"].includes(window.location.hostname);
  const lan = info.data?.lan_addresses[0];
  const port = window.location.port ? `:${window.location.port}` : "";
  const base = local && lan ? `${window.location.protocol}//${lan}${port}` : window.location.origin;
  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Monitor</h1>
          <p className="sub prose">
            Watch a PC&apos;s temperatures, loads, clocks and fans live, run a graphics load test, and watch
            frame times while a capture runs. Readings are kept for the session only (at most 6 hours); a
            capture&apos;s finished run is still uploaded as usual.
          </p>
        </div>
      </div>
      <HowToStart />
      <form
        className="card stack-12"
        onSubmit={(event) => {
          event.preventDefault();
          open.mutate();
        }}
      >
        <h2>Start a session for another PC</h2>
        <label className="field">
          Label (optional)
          <input
            className="w-label"
            maxLength={200}
            value={label}
            placeholder="bench 2, GPU swap"
            onChange={(e) => setLabel(e.target.value)}
          />
        </label>
        <ErrorNotice error={open.error} />
        <div>
          <button className="btn primary" disabled={open.isPending}>
            <Swap>{open.isPending ? "Starting..." : "Start a live session"}</Swap>
          </button>
        </div>
        {open.data && (
          <div className="notice">
            <div className="stack-8 grow">
              <p>
                On the PC being tested, run the capture collector with this address. It is shown only
                once, and it can only add samples to this session:
              </p>
              <TableWrap label="Collector command">
                <pre className="mono">
                  pcdoctor-capture --process Game.exe --live-url {base + open.data.samples_path}
                </pre>
              </TableWrap>
              <p className="small muted">
                Use HTTPS when the PC is not on your own network. The session ends after 6 hours.{" "}
                <Link to={`/live/${open.data.id}`}>Watch it</Link>
              </p>
            </div>
          </div>
        )}
      </form>
      <section className="section">
        <h2>Sessions</h2>
        {sessions.isLoading && <Loading what="Loading the sessions" />}
        <ErrorNotice error={sessions.error} />
        {sessions.data?.length === 0 && (
          <p className="muted">
            None open. Press Monitor this PC in the PC Doctor window, or start one above for another PC.
          </p>
        )}
        {sessions.data && sessions.data.length > 0 && (
          <TableWrap label="Live sessions">
            <table>
              <thead>
                <tr>
                  <th>Session</th>
                  <th className="num">Sensor readings</th>
                  <th className="num">Frames</th>
                  <th>Last sample</th>
                  <th>State</th>
                </tr>
              </thead>
              <tbody>
                {sessions.data.map((session) => (
                  <tr key={session.id}>
                    <td>
                      <Link className="row-title" to={`/live/${session.id}`}>
                        {session.label || "Untitled session"}
                      </Link>
                    </td>
                    <td className="num">{formatNumber(session.sensor_rows_total)}</td>
                    <td className="num">{formatNumber(session.frames_total)}</td>
                    <td className="muted">{ago(session.last_sample_at)}</td>
                    <td className="muted">{session.ended ? "Ended" : "Open"}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
        )}
      </section>
    </div>
  );
}

function HowToStart() {
  return (
    <div className="card stack-8">
      <h2>How to start monitoring</h2>
      <ul className="prose tight">
        <li>
          <b>This PC</b> (the one running PC Doctor): in the PC Doctor window, press <b>Monitor this PC</b>. It
          opens a session and this page shows it.
        </li>
        <li>
          <b>Another PC</b>: start a session below and run the capture collector there with the address it
          gives you (its <span className="mono">--live-url</span> option).
        </li>
      </ul>
    </div>
  );
}

// The page's history per session, kept while the dashboard is open, so it
// grows past the server's 10-minute buffer and survives leaving the page.
// Only the sessions looked at most recently are kept: each can hold hours
// of readings, and a technician may open dozens of sessions in a day.
const histories = new Map<string, History>();
export const HISTORIES_KEPT = 3;

export function keepHistory(id: string, history: History, kept: Map<string, History> = histories): void {
  kept.delete(id);
  kept.set(id, history);
  for (const old of kept.keys()) {
    if (kept.size <= HISTORIES_KEPT) break;
    kept.delete(old);
  }
}

/** The same tree as before: same time and the same sensors with the same figures. */
export function sameTree(a: LiveTree, b: LiveTree): boolean {
  if (a.t !== b.t || a.hardware.length !== b.hardware.length) return false;
  return a.hardware.every((part, i) => {
    const other = b.hardware[i]!;
    return (
      part.name === other.name &&
      part.sensors.length === other.sensors.length &&
      part.sensors.every((sensor, j) => {
        const next = other.sensors[j]!;
        return sensor.value === next.value && sensor.min === next.min && sensor.max === next.max && sensor.avg === next.avg && sensor.name === next.name;
      })
    );
  });
}

function since(history: History): string {
  const rows = history.rows;
  if (rows.length < 2) return "";
  return formatDuration(rows[rows.length - 1]!.t - rows[0]!.t);
}

/** One reading as a tile: the value now, its state against the analysis'
 *  limit, and its lowest and highest this session. */
function Tile({ spec, rows, limits, waiting }: { spec: TileSpec; rows: Row[]; limits: Record<string, number>; waiting: boolean }) {
  const range = extremes(rows, spec.key);
  const value = current(rows, spec.key);
  const warn = spec.warn ? limits[spec.warn] : undefined;
  const crit = spec.crit ? limits[spec.crit] : undefined;
  const state = tileState(value, warn, crit);
  if (!range) {
    return (
      <div className="readout dash monitor-tile">
        <div className="label">{spec.label}</div>
        <div className="value missing">{waiting ? "Waiting" : "Not read on this PC"}</div>
        <div className="against">{waiting ? "no readings yet" : "this PC does not report it"}</div>
      </div>
    );
  }
  const scale = meterScale(spec, warn, crit, range.max, value);
  const pct = (n: number) => `${Math.min(100, Math.max(0, (n / scale) * 100))}%`;
  return (
    <div className={`readout monitor-tile ${state ?? "dash"}`}>
      <div className="label">{spec.label}</div>
      <div className="value">
        {value === null ? <span className="missing">No reading now</span> : formatNumber(value)}
        {value !== null && <span className="unit">{spec.unit}</span>}
      </div>
      <div className="meter" aria-hidden="true">
        {value !== null && <div className="fill" style={{ width: pct(value) }} />}
        {warn !== undefined && <div className="tick" style={{ left: pct(warn) }} />}
      </div>
      <div className="tile-foot">
        {state === "passed" || state === "warning" || state === "critical" ? <SeverityBadge level={state} /> : null}
        <span className="small muted">
          low {formatNumber(range.min)} · high {formatNumber(range.max)}
        </span>
      </div>
      <div className="against">{limitWords(spec.unit, warn, crit)}</div>
    </div>
  );
}

// Redrawn only when the history or the limits change, not on every poll.
const Tiles = memo(function Tiles({
  rows,
  limits,
  waiting,
  only,
}: {
  rows: Row[];
  limits: Record<string, number>;
  waiting: boolean;
  only?: string[];
}) {
  const specs = TILES.filter((spec) => (only ? only.includes(spec.key) : true)).filter(
    // The combined power tile only when both parts are read.
    (spec) => spec.key !== COMBINED_POWER || extremes(rows, COMBINED_POWER) !== null,
  );
  return (
    <div className="cluster monitor">
      {specs.map((spec) => (
        <Tile key={spec.key} spec={spec} rows={rows} limits={limits} waiting={waiting} />
      ))}
    </div>
  );
});

function HistoryCharts({
  view,
  history,
  limits,
  benchmarks,
}: {
  view: LiveView;
  history: History;
  limits: Record<string, number>;
  benchmarks: LiveBenchmark[];
}) {
  const [range, setRange] = useState<"recent" | "all">("recent");
  const name = useId();
  const picked = useMemo(
    () => (range === "recent" ? lastSeconds(history.rows, 300) : thin(history.rows, 600)),
    [history.rows, range],
  );
  const zero = picked[0]?.t ?? 0;
  const rows = picked.map((row) => ({ ...row, t: row.t - zero }));
  const present = new Set(picked.flatMap((row) => Object.keys(row)));
  // The load tests (graphics or CPU), shaded where they ran.
  const shaded = benchmarks
    .filter((item) => item.t_start !== undefined && item.t_end !== undefined)
    .map((item): [number, number] => [item.t_start! + history.offset - zero, item.t_end! + history.offset - zero])
    .filter(([, to]) => to > 0);
  const frameStart = view.frames[0]?.t ?? 0;
  const frameRows = thinFrames(view.frames).map((frame) => ({ t: frame.t - frameStart, ms: frame.ms }));
  return (
    <section className="section stack-12" aria-labelledby={`${name}-charts`}>
      <div className="section-title">
        <h2 id={`${name}-charts`}>History</h2>
        <fieldset className="choice-row">
          <legend className="sr-only">Time range</legend>
          {(
            [
              ["recent", "Last 5 minutes"],
              ["all", "Whole session"],
            ] as const
          ).map(([key, label]) => (
            <label key={key} className="choice">
              <input type="radio" name={name} checked={range === key} onChange={() => setRange(key)} />
              {label}
            </label>
          ))}
        </fieldset>
      </div>
      {range === "all" && history.rows.length > 600 && (
        <p className="small muted">Each point is the average of a few seconds, so the whole session fits.</p>
      )}
      {shaded.length > 0 && <p className="small muted">Shaded: while a load test ran.</p>}
      <div className="charts">
        {frameRows.length > 0 && (
          <TimeChart
            title="Frame time"
            unit="ms"
            zeroBased
            rows={frameRows}
            series={[{ key: "ms", label: "Frame time", color: "var(--series-1)" }]}
            note="The newest frames of the capture. Lower and flatter is better; tall peaks are stutters."
          />
        )}
        {SENSOR_CHARTS.map((chart) => {
          const series = chart.series.filter((spec) => present.has(spec.key));
          if (series.length === 0) return null;
          const columns: Record<string, (number | null)[]> = {};
          for (const spec of series) columns[spec.key] = picked.map((row) => row[spec.key] ?? null);
          return (
            <TimeChart
              key={chart.title}
              title={chart.title}
              unit={chart.unit}
              zeroBased={chart.zeroBased}
              rows={rows}
              series={series}
              note={chart.note}
              shaded={shaded}
              limits={chart.unit === "°C" ? temperatureLimits(columns, limits) : undefined}
            />
          );
        })}
      </div>
    </section>
  );
}

const TEST_NAME: Record<string, string> = { gpu_webgl: "Graphics load test", cpu: "CPU load test" };

function SessionResults({ benchmarks }: { benchmarks: LiveBenchmark[] }) {
  if (benchmarks.length === 0) return null;
  return (
    <section className="section stack-8">
      <h2>Load test results in this session</h2>
      <TableWrap label="Load test results in this session">
        <table>
          <thead>
            <tr>
              <th>Test</th>
              <th className="num">Length</th>
              <th className="num">Average FPS</th>
              <th className="num">1% low FPS</th>
              <th className="num">Score</th>
              <th className="num">Errors</th>
              <th>Finished</th>
            </tr>
          </thead>
          <tbody>
            {[...benchmarks].reverse().map((item, index) => (
              <tr key={index}>
                <td>
                  {TEST_NAME[item.name] ?? item.name} <span className="muted small">v{item.version}</span>
                </td>
                <td className="num">{formatDuration(item.seconds)}</td>
                <td className="num">{formatNumber(item.avg_fps)}</td>
                <td className="num">{formatNumber(item.low_1pct_fps)}</td>
                <td className="num">{formatNumber(item.score)}</td>
                <td className="num">
                  {formatNumber(item.errors)}
                  {item.errors ? " (unstable)" : ""}
                </td>
                <td>{item.completed ? "Yes" : "Stopped early"}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </TableWrap>
    </section>
  );
}

/** How often the page asks for new readings: every second, every 5 seconds
 *  while the server cannot be reached or fails (it may be restarting, or
 *  the network dropped for a moment), and not at all once the session has
 *  ended, is gone (404) or the sign-in no longer works (401, 403). */
export function livePollEvery(ended: boolean, error: unknown): number | false {
  if (ended) return false;
  if (error instanceof ApiError && [401, 403, 404].includes(error.status)) return false;
  return error ? 5000 : 1000;
}

const UNDER_LOAD = ["gpu_temp_c", "gpu_hotspot_c", "gpu_clock_mhz", "gpu_fan_rpm", "gpu_power_w", "gpu_load_pct"];

export function LivePage() {
  const { id = "" } = useParams();
  const client = useQueryClient();
  const live = useQuery({
    queryKey: ["live", id],
    queryFn: async () => {
      const view = await api.live(id);
      const history = mergeHistory(histories.get(id) ?? EMPTY_HISTORY, view.sensors);
      keepHistory(id, history);
      // The PC sends its tree every 2 seconds and the page asks every
      // second: the same tree again keeps its object, so the 600-row
      // table is not redrawn for nothing.
      const before = client.getQueryData<{ view: LiveView }>(["live", id])?.view.tree;
      if (before && view.tree && sameTree(before, view.tree)) view.tree = before;
      return { view, history };
    },
    refetchInterval: (query) => livePollEvery(query.state.data?.view.ended ?? false, query.state.error),
    // Each poll is retried by the next one; a retry with a backoff here
    // would only delay noticing that the server is back.
    retry: false,
  });
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const limits = useMemo(() => withFallback(meta.data?.limits), [meta.data?.limits]);
  const close = useMutation({
    mutationFn: () => api.closeLive(id),
    onSuccess: () => client.invalidateQueries({ queryKey: ["live"] }),
  });
  const save = useMutation({
    mutationFn: (result: LiveBenchmark) => api.addLiveBenchmark(id, result),
    onSuccess: () => client.invalidateQueries({ queryKey: ["live", id] }),
  });
  if (live.isLoading) return <Loading what="Loading the session" />;
  // A failed poll after the page has data keeps everything on screen (a
  // graphics load test in progress too) and says so; polling goes on.
  if (!live.data) return <ErrorNotice error={live.error} />;
  const { view, history } = live.data;
  const benchmarks = view.benchmarks ?? [];
  const waiting = view.sensor_rows_total === 0 && !view.tree;
  const length = since(history);
  const sensorClock = () => {
    const kept = histories.get(id);
    return kept && Number.isFinite(kept.lastRaw) ? kept.lastRaw : null;
  };
  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <Link className="crumb" to="/live">
            Monitor
          </Link>
          <h1>{view.label || "Live session"}</h1>
          <p className="sub">
            {formatNumber(view.sensor_rows_total)} sensor readings
            {view.frames_total > 0 ? ` and ${formatNumber(view.frames_total)} frames` : ""} received · last
            sample {ago(view.last_sample_at)}
            {length ? ` · this page has ${length} of history` : ""}
            {view.ended ? " · the PC has finished sending" : ""}
          </p>
        </div>
        <button className="btn" onClick={() => close.mutate()} disabled={close.isPending || close.isSuccess}>
          <Swap>{close.isSuccess ? "Closed" : close.isPending ? "Closing..." : "Close this session"}</Swap>
        </button>
      </div>
      <ErrorNotice error={close.error} />
      {live.error && (
        <div className="notice warn" role="status">
          <Icon name="warning" />
          <p>
            The newest readings did not arrive: {live.error instanceof Error ? live.error.message : String(live.error)}{" "}
            {livePollEvery(false, live.error) === false
              ? "The page has stopped asking."
              : "The page keeps trying; what is shown is from the last good reading."}
          </p>
        </div>
      )}
      {waiting && view.frames_total === 0 && (
        <div className="notice">
          <Icon name="open" />
          <p>
            Waiting for the PC. Nothing has arrived yet: press Monitor this PC in the PC Doctor window, or start
            the capture collector with the address you were given.
          </p>
        </div>
      )}
      <section className="section stack-8" aria-labelledby="now">
        <div className="section-title">
          <h2 id="now" className="panel-label">
            Now
          </h2>
          <span className="muted small">
            colour by the analysis&apos; limits; the orange mark is where a warning starts
          </span>
        </div>
        <Tiles rows={history.rows} limits={limits} waiting={waiting} />
        <p className="muted small prose">
          A tile judges the reading of this moment. A diagnosis judges the temperature a part held for 10
          seconds or more, so one short peak here is not yet a fault. Low and high count from when this page
          started following the session (up to 10 minutes back).
        </p>
      </section>
      <GpuLoadTest
        cpuTestPlace={<BenchPointer fallback="the PC Doctor window" />}
        sensorClock={sensorClock}
        onResult={(result) => save.mutateAsync(result)}
        watch={
          history.rows.length > 0 ? (
            <div className="stack-8">
              <p className="small muted">Under load, live from the PC:</p>
              <Tiles rows={history.rows} limits={limits} waiting={waiting} only={UNDER_LOAD} />
            </div>
          ) : (
            <p className="small muted">
              No live readings: open this test from a monitored session to see temperatures here.
            </p>
          )
        }
      />
      <SessionResults benchmarks={benchmarks} />
      {view.frames_total > 0 && (
        <section className="section">
          <h2>The last 10 seconds of frames</h2>
          <TableWrap label="The last 10 seconds">
            <table>
              <thead>
                <tr>
                  <th className="num">Average, FPS</th>
                  <th className="num">1% low, FPS</th>
                  <th className="num">Worst frame, ms</th>
                </tr>
              </thead>
              <tbody>
                <tr>
                  <td className="num">{formatNumber(view.stats.avg_fps_last_10_s)}</td>
                  <td className="num">{formatNumber(view.stats.one_pct_low_fps_last_10_s)}</td>
                  <td className="num">{formatNumber(view.stats.worst_frame_ms_last_10_s)}</td>
                </tr>
              </tbody>
            </table>
          </TableWrap>
        </section>
      )}
      {(history.rows.length > 0 || view.frames.length > 0) && (
        <HistoryCharts view={view} history={history} limits={limits} benchmarks={benchmarks} />
      )}
      {view.tree && <SensorTree tree={view.tree} />}
    </div>
  );
}
