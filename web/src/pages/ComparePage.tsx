// Two runs side by side (master only): the key numbers with the change from A
// to B in words, and what the analysis found in each. Made for tuning one PC,
// e.g. the same game uncapped and then with a frame cap.
import { useQuery } from "@tanstack/react-query";
import { Link, useSearchParams } from "react-router-dom";

import { api, type Finding, type RunDetail } from "../api";
import { ErrorNotice, Icon, Loading, SeverityBadge, TableWrap } from "../components/Bits";
import { compareRows, compareWarnings, type Change } from "../compare";
import { formatDateTime, formatDuration, formatNumber } from "../format";

function EmptyCompare({ title }: { title: string }) {
  return (
    <div className="page-head">
      <div>
        <h1>{title}</h1>
        <p className="sub">
          Pick two runs to compare: open a run from the <Link to="/">runs list</Link> and use Compare with... at the
          top of the page.
        </p>
      </div>
    </div>
  );
}

function RunHead({ side, run, href, unnamed }: { side: "A" | "B"; run: RunDetail; href: string; unnamed: string }) {
  const when = run.captured_at
    ? `Collected ${formatDateTime(run.captured_at)}`
    : `Uploaded ${formatDateTime(run.created_at)}`;
  const frames = run.frame_stats;
  return (
    <div className={`compare-run ${run.verdict}`}>
      <div className="panel-label">Run {side}</div>
      <h2 className="compare-run-title">
        <Link to={href}>{run.label || unnamed}</Link>
      </h2>
      <div className="muted small">
        {when}
        {frames ? ` · ${formatDuration(frames.duration_s)} of ${frames.application}` : ""}
        {run.is_demo ? " · demo data" : ""}
      </div>
      <div className="row">
        <SeverityBadge level={run.verdict} />
        <span>{run.headline}</span>
      </div>
    </div>
  );
}

function ChangeCell({ change }: { change: Change }) {
  return (
    <td className="num">
      <span className={change.diff === null ? "muted" : undefined}>{change.text}</span>
      {(change.verdict === "better" || change.verdict === "worse") && (
        <span className={`change-word ${change.verdict}`}>
          <Icon name={change.verdict === "better" ? "ok" : "warning"} />
          {change.verdict}
        </span>
      )}
    </td>
  );
}

const RANK: Record<string, number> = { critical: 0, warning: 1, info: 2 };

function FindingList({ side, run, other }: { side: "A" | "B"; run: RunDetail; other: RunDetail }) {
  const codes = new Set(other.findings.map((finding) => finding.code));
  const items = [...run.findings].sort((x, y) => (RANK[x.severity] ?? 3) - (RANK[y.severity] ?? 3));
  return (
    <div className="stack-8">
      <h3>
        Run {side} <span className="muted small">({items.length === 0 ? "nothing found" : `${items.length} found`})</span>
      </h3>
      {items.length === 0 ? (
        <p className="muted small">No findings in this run.</p>
      ) : (
        <ul className="compare-findings">
          {items.map((finding: Finding) => (
            <li key={finding.code + finding.title}>
              <SeverityBadge level={finding.severity} />
              <span>
                {finding.title}
                {!codes.has(finding.code) && <span className="cell-sub"> only in run {side}</span>}
              </span>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

export function ComparePage() {
  const [params, setParams] = useSearchParams();
  // Two private links (a guest's before and after) or two run ids (the master).
  const shared = params.has("ka") || params.has("kb");
  const a = (shared ? params.get("ka") : params.get("a")) ?? "";
  const b = (shared ? params.get("kb") : params.get("b")) ?? "";
  const load = (ref: string) => (shared ? api.sharedRun(ref) : api.run(ref));
  const runA = useQuery({ queryKey: [shared ? "shared" : "run", a], queryFn: () => load(a), enabled: Boolean(a) });
  const runB = useQuery({ queryKey: [shared ? "shared" : "run", b], queryFn: () => load(b), enabled: Boolean(b) });
  const href = (ref: string, run: RunDetail) => (shared ? `/r/${encodeURIComponent(ref)}` : `/runs/${run.id}`);

  if (!a || !b) return <EmptyCompare title="Compare runs" />;
  if (runA.isLoading || runB.isLoading) return <Loading what="Loading the two runs" />;
  if (runA.error || runB.error || !runA.data || !runB.data) {
    const which = runA.error || !runA.data ? "Run A" : "Run B";
    return (
      <div className="stack-12">
        <ErrorNotice error={runA.error ?? runB.error ?? `${which} was not found. It may have been deleted.`} />
        <EmptyCompare title="These two runs cannot be compared" />
      </div>
    );
  }
  const left = runA.data;
  const right = runB.data;
  const rows = compareRows(left, right);
  const warnings = compareWarnings(left, right, shared);
  if (a === b) warnings.unshift("Both sides are the same run, so nothing changes. Pick a different run for B.");
  const noFrames = !left.frame_stats || !right.frame_stats;
  const leftFirst = Date.parse(left.captured_at ?? left.created_at) <= Date.parse(right.captured_at ?? right.created_at);

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <Link to={shared ? href(b, right) : "/"} className="crumb">
            <span className="arrow" aria-hidden="true">&larr;</span> {shared ? "Back to the result" : "All runs"}
          </Link>
          <h1>{shared ? "Before and after" : "Compare runs"}</h1>
          <p className="sub">The change column is run B measured against run A.</p>
        </div>
        <div className="row">
          <button className="btn" onClick={() => setParams(shared ? { ka: b, kb: a } : { a: b, b: a })}>
            Swap A and B
          </button>
        </div>
      </div>

      <div className="compare-head">
        <RunHead side="A" run={left} href={href(a, left)} unnamed={shared ? (leftFirst ? "Before" : "After") : "Unlabelled run"} />
        <RunHead side="B" run={right} href={href(b, right)} unnamed={shared ? (leftFirst ? "After" : "Before") : "Unlabelled run"} />
      </div>

      {warnings.map((text) => (
        <div key={text} className="notice warn">
          <Icon name="warning" />
          <span className="grow">{text}</span>
        </div>
      ))}

      <section className="section" aria-labelledby="readings">
        <div className="section-title">
          <h2 id="readings">Readings</h2>
          <span className="muted">loads, RAM and refresh rate are shown without a judgement</span>
        </div>
        {noFrames && (
          <p className="muted small prose">
            Frame numbers come from a 5-minute capture with a game running; a run without one shows a dash for them.
          </p>
        )}
        <TableWrap label="Readings of run A and run B">
          <table className="compare-table">
            <thead>
              <tr>
                <th>Reading</th>
                <th className="num">Run A</th>
                <th className="num">Run B</th>
                <th className="num">Change</th>
              </tr>
            </thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.label}>
                  <td>
                    {row.label}
                    <div className="cell-sub">
                      {row.unit}
                      {row.direction === "higher" ? ", higher is better" : row.direction === "lower" ? ", lower is better" : ""}
                    </div>
                  </td>
                  <td className="num">{formatNumber(row.a)}</td>
                  <td className="num">{formatNumber(row.b)}</td>
                  <ChangeCell change={row.change} />
                </tr>
              ))}
            </tbody>
          </table>
        </TableWrap>
      </section>

      <section className="section" aria-labelledby="compare-findings">
        <div className="section-title">
          <h2 id="compare-findings">Findings</h2>
          <span className="muted">what the analysis reported in each run</span>
        </div>
        <div className="compare-head">
          <FindingList side="A" run={left} other={right} />
          <FindingList side="B" run={right} other={left} />
        </div>
      </section>
    </div>
  );
}
