// Live view of a capture while it runs: the collector streams frame times and
// sensor readings, and this page polls them about once a second.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { Link, useParams } from "react-router-dom";

import { api, type LiveView } from "../api";
import { ErrorNotice, Loading, TableWrap } from "../components/Bits";
import { SENSOR_CHARTS, TimeChart } from "../components/Charts";
import { formatNumber } from "../format";
import { Swap } from "../components/Motion";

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
          <h1>Live</h1>
          <p className="sub prose">
            Watch frame times and temperatures while a capture runs. The finished run is still uploaded
            as usual; nothing here is kept.
          </p>
        </div>
      </div>
      <form
        className="card stack-12"
        onSubmit={(event) => {
          event.preventDefault();
          open.mutate();
        }}
      >
        <h2>Start a live session</h2>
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
            None open. Start one above, then run the capture collector with the address it shows.
          </p>
        )}
        {sessions.data && sessions.data.length > 0 && (
          <TableWrap label="Live sessions">
            <table>
              <thead>
                <tr>
                  <th>Session</th>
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

function LiveCharts({ view }: { view: LiveView }) {
  // Times from the collector count from the start of its capture. The charts
  // show what is in the buffer, starting at its oldest sample.
  const start = Math.min(view.frames[0]?.t ?? Infinity, view.sensors[0]?.t ?? Infinity);
  const zero = Number.isFinite(start) ? start : 0;
  const frameRows = view.frames.map((frame) => ({ t: frame.t - zero, ms: frame.ms }));
  const sensorRows = view.sensors.map((row) => ({ t: row.t - zero, ...row.values }));
  const present = new Set(view.sensors.flatMap((row) => Object.keys(row.values)));
  return (
    <div className="charts">
      {frameRows.length > 0 && (
        <TimeChart
          title="Frame time"
          unit="ms"
          zeroBased
          rows={frameRows}
          series={[{ key: "ms", label: "Frame time", color: "var(--series-1)" }]}
          note="The newest frames in the buffer. Lower and flatter is better; tall peaks are stutters."
        />
      )}
      {SENSOR_CHARTS.map((chart) => {
        const series = chart.series.filter((spec) => present.has(spec.key));
        if (series.length === 0) return null;
        return (
          <TimeChart
            key={chart.title}
            title={chart.title}
            unit={chart.unit}
            zeroBased={chart.zeroBased}
            rows={sensorRows}
            series={series}
          />
        );
      })}
    </div>
  );
}

export function LivePage() {
  const { id = "" } = useParams();
  const client = useQueryClient();
  const live = useQuery({
    queryKey: ["live", id],
    queryFn: () => api.live(id),
    refetchInterval: (query) => (query.state.data?.ended || query.state.error ? false : 1000),
  });
  const close = useMutation({
    mutationFn: () => api.closeLive(id),
    onSuccess: () => client.invalidateQueries({ queryKey: ["live"] }),
  });
  if (live.isLoading) return <Loading what="Loading the session" />;
  if (live.error || !live.data) return <ErrorNotice error={live.error} />;
  const view = live.data;
  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <Link className="crumb" to="/live">
            Live sessions
          </Link>
          <h1>{view.label || "Live session"}</h1>
          <p className="sub">
            {view.frames_total} frames and {view.sensor_rows_total} sensor readings received · last
            sample {ago(view.last_sample_at)}
            {view.ended ? " · the collector has finished" : ""}
          </p>
        </div>
        <button className="btn" onClick={() => close.mutate()} disabled={close.isPending || close.isSuccess}>
          <Swap>{close.isSuccess ? "Closed" : close.isPending ? "Closing..." : "Close this session"}</Swap>
        </button>
      </div>
      <ErrorNotice error={close.error} />
      <section className="section">
        <h2>The last 10 seconds</h2>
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
      {view.frames_total === 0 && view.sensor_rows_total === 0 ? (
        <div className="empty">
          <h2>Waiting for the collector</h2>
          <p>Nothing has arrived yet. Start the capture with the address you were given.</p>
        </div>
      ) : (
        <section className="section">
          <h2>Charts</h2>
          <LiveCharts view={view} />
        </section>
      )}
    </div>
  );
}
