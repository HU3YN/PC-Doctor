import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link, useNavigate } from "react-router-dom";

import { api } from "../api";
import { ErrorNotice, Icon, Loading, SeverityBadge, TableWrap } from "../components/Bits";
import { UploadZone } from "../components/UploadZone";
import { BenchPointer } from "../components/BenchLink";
import { formatDateTime, formatNumber, shortCpu } from "../format";
import { Swap } from "../components/Motion";
import { useHidden } from "../components/Undo";

function GettingStarted() {
  const client = useQueryClient();
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const demo = useMutation({ mutationFn: api.loadDemo, onSuccess: () => client.invalidateQueries() });
  return (
    <div className="empty">
      <h2>No runs yet</h2>
      {meta.data?.launcher && (
        <div className="notice">
          <Icon name="info" />
          <span className="grow">
            <b>To check this PC:</b> click <b>Check this PC</b> in{" "}
            <BenchPointer fallback="the PC Doctor window" />. The result opens here by itself.
          </span>
        </div>
      )}
      {meta.data?.launcher && <h3 className="mt-16">To check another PC</h3>}
      <ol className="steps">
        <li>
          <a href="/api/collector.zip">Download the collector</a> and unzip it on the PC you want to check (a USB stick works).
        </li>
        <li>
          Double-click <code>PCDoctor.cmd</code> and pick a quick check or a 5-minute game capture.
        </li>
        <li>
          Drop the <code>.zip</code> it makes onto this page.
        </li>
      </ol>
      <p className="mt-16">
        <button className="btn" onClick={() => demo.mutate()} disabled={demo.isPending}>
          <Swap>{demo.isPending ? "Loading the demo data..." : "Load demo data to look around"}</Swap>
        </button>
      </p>
      <p className="muted small mt-4">Demo runs are made up, marked "Demo", and removed with one click at the bottom of the page.</p>
      <ErrorNotice error={demo.error} />
    </div>
  );
}

/** Runs analysed with older rules than the server's: one click runs the
 *  current rules over them (up to 100 or 30 seconds per click, see REANALYZE_BATCH). */
function OutdatedRuns() {
  const client = useQueryClient();
  const outdated = useQuery({ queryKey: ["outdated-runs"], queryFn: api.outdatedRuns });
  const again = useMutation({
    mutationFn: api.reanalyzeOutdated,
    onSuccess: () => client.invalidateQueries(),
  });
  const count = outdated.data?.outdated ?? 0;
  const result = again.data;
  if (count === 0 && !result) return null;
  return (
    <div className={count > 0 ? "notice warn" : "notice"}>
      <Icon name={count > 0 ? "warning" : "ok"} />
      <span className="grow">
        {count > 0
          ? `${count} ${count === 1 ? "run was" : "runs were"} analysed with older rules than this server's (${outdated.data?.rules_version}).`
          : "Every run is analysed with the current rules."}
        {result && (result.failed > 0 || result.missing > 0)
          ? ` ${result.missing} could not be analysed again because the upload is no longer on disk, ${result.failed} because it could not be read.`
          : ""}
      </span>
      {count > 0 && !(result && result.done === 0) && (
        <button className="btn small" onClick={() => again.mutate()} disabled={again.isPending}>
          <Swap>{again.isPending ? "Analysing..." : "Analyse them again"}</Swap>
        </button>
      )}
      <ErrorNotice error={again.error} />
    </div>
  );
}

export function RunsPage() {
  const navigate = useNavigate();
  const runs = useQuery({ queryKey: ["runs"], queryFn: api.runs });
  const hidden = useHidden(); // deleted, waiting out the undo time
  const items = (runs.data?.items ?? []).filter((run) => !hidden.has(`run:${run.id}`));

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Runs</h1>
          <p className="sub">
            {items.length > 0
              ? `${items.length} ${items.length === 1 ? "run" : "runs"}, newest first. Open one for the findings and the numbers behind them.`
              : "Drop a collector zip below to analyse a PC."}
          </p>
        </div>
        <Link className="btn" to="/device-tests">
          Device tests
        </Link>
      </div>
      <UploadZone />
      <OutdatedRuns />
      <ErrorNotice error={runs.error} />
      {runs.isLoading && <Loading what="Loading runs" />}
      {runs.isSuccess && items.length === 0 && <GettingStarted />}
      {items.length > 0 && (
        <TableWrap label="Runs" className="card flush">
          <table>
            <thead>
              <tr>
                <th className="status">Result</th>
                <th>Diagnosis</th>
                <th className="desk-only">PC</th>
                <th className="num desk-only">Average FPS</th>
                <th className="num desk-only">1% low FPS</th>
                <th className="num desk-only">Uploaded</th>
              </tr>
            </thead>
            <tbody>
              {items.map((run) => (
                <tr key={run.id} className="clickable" onClick={() => navigate(`/runs/${run.id}`)}>
                  <td className="status">
                    <SeverityBadge level={run.verdict} />
                  </td>
                  <td>
                    <Link
                      className="row-title"
                      to={`/runs/${run.id}`}
                      onClick={(event) => event.stopPropagation()}
                    >
                      {run.headline}
                    </Link>
                    <div className="cell-sub">
                      {[run.label, run.mode === "capture" ? "Capture" : run.mode === "quick" ? "Quick check" : "", run.is_demo ? "Demo" : ""]
                        .filter(Boolean)
                        .join(" · ")}
                    </div>
                    {/* Phones: the PC, FPS and date columns fold into one line here. */}
                    <div className="cell-sub phone-only">
                      {[
                        run.cpu ? shortCpu(run.cpu) : null,
                        run.gpu,
                        run.avg_fps != null ? `${formatNumber(run.avg_fps)} FPS (1% low ${formatNumber(run.fps_1pct_low)})` : null,
                        formatDateTime(run.created_at),
                      ]
                        .filter(Boolean)
                        .join(" · ")}
                    </div>
                  </td>
                  <td className="desk-only">
                    {run.cpu ? shortCpu(run.cpu) : <span className="muted">Unknown CPU</span>}
                    <div className="cell-sub">{[run.gpu, run.ram_gb ? `${run.ram_gb}\u00a0GB` : null].filter(Boolean).join("\u00a0· ")}</div>
                  </td>
                  <td className="num desk-only">{formatNumber(run.avg_fps)}</td>
                  <td className="num desk-only">{formatNumber(run.fps_1pct_low)}</td>
                  <td className="num muted desk-only">{formatDateTime(run.created_at)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableWrap>
      )}
    </div>
  );
}
