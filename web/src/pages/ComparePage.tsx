// Two runs side by side: the master's "Compare runs", or a guest's "Before and
// after" (two private links). A plain summary of what changed comes first,
// then the key numbers with the change from A to B in words, and what the
// analysis found in each. Made for tuning or fixing one PC.
import { useQueries, useQuery } from "@tanstack/react-query";
import { Link, useSearchParams } from "react-router-dom";

import { api, type Finding, type RunDetail } from "../api";
import { ErrorNotice, Icon, Loading, SeverityBadge, TableWrap } from "../components/Bits";
import {
  bySeverity,
  compareRows,
  compareSummary,
  compareWarnings,
  frameText,
  samePc,
  type Change,
} from "../compare";
import { formatDateTime, formatDuration, formatNumber } from "../format";
import { compareLink, myChecks, type MyCheck } from "../myChecks";

function EmptyCompare({ title, master }: { title: string; master: boolean }) {
  return (
    <div className="page-head">
      <div>
        <h1>{title}</h1>
        <p className="sub">
          {master ? (
            <>
              Pick two runs to compare: open a run from the <Link to="/">runs list</Link> and use Compare with... at
              the top of the page.
            </>
          ) : (
            <>
              A link may be incomplete, or a check was deleted. See the <Link to="/compare">checks from this browser</Link>{" "}
              that can be compared.
            </>
          )}
        </p>
      </div>
    </div>
  );
}

const SEVERITY_WORD: Record<string, string> = { critical: "critical", warning: "warning", info: "note" };

/** A short name for the PC a run came from: its processor and graphics card. */
function pcName(run: RunDetail): string {
  const cpu = run.device?.cpu ?? run.cpu;
  const gpu = run.device?.gpu ?? run.gpu;
  return [cpu, gpu].filter((part) => typeof part === "string" && part.trim() !== "").join(" with ") || "Unknown PC";
}

/** For a guest on /compare without two links: the checks uploaded or sent
 *  from this browser (myChecks), grouped by PC, with a before-and-after
 *  link between each check and the one before it. Only the same PC is ever
 *  paired, and the runs are read by their private links from this server
 *  only, as the result pages do. */
function RememberedChecks() {
  const checks = myChecks();
  const runs = useQueries({
    queries: checks.map((check) => ({
      queryKey: ["shared", check.key],
      queryFn: () => api.sharedRun(check.key),
      retry: false,
    })),
  });
  const intro = (
    <div className="page-head">
      <div>
        <h1>Before and after</h1>
        <p className="sub">
          Compare two checks of the same PC, for example before and after a fix. Only checks uploaded or sent from
          this browser are listed here.
        </p>
      </div>
    </div>
  );
  if (checks.length === 0) {
    return (
      <div className="stack-24">
        {intro}
        <p className="prose">
          This browser has not sent any checks yet. <Link to="/">Check a PC</Link>, fix something, then check it again
          from this browser: the two results can then be compared here.
        </p>
      </div>
    );
  }
  if (runs.some((query) => query.isPending)) return <Loading what="Loading the checks from this browser" />;

  const found: { check: MyCheck; run: RunDetail }[] = [];
  checks.forEach((check, index) => {
    const run = runs[index]?.data;
    if (run) found.push({ check, run });
  });
  const missing = checks.length - found.length;
  // One group per PC, each in time order (the oldest first).
  const groups: { check: MyCheck; run: RunDetail }[][] = [];
  for (const item of found) {
    const group = groups.find((members) => members[0] && samePc(members[0].run, item.run));
    if (group) group.push(item);
    else groups.push([item]);
  }
  for (const group of groups) group.sort((x, y) => Date.parse(x.check.at) - Date.parse(y.check.at));

  return (
    <div className="stack-24">
      {intro}
      {groups.map((group) => (
        <section key={group[0]?.check.key} className="section" aria-label={`Checks of ${pcName(group[0]!.run)}`}>
          <div className="section-title">
            <h2>{pcName(group[0]!.run)}</h2>
            <span className="muted">
              {group.length === 1 ? "1 check" : `${group.length} checks`}, the oldest first
            </span>
          </div>
          <ol className="remembered-checks">
            {group.map((item, index) => {
              const previous = group[index - 1];
              return (
                <li key={item.check.key}>
                  <div className="stack-8 remembered-what">
                    <div>
                      <Link to={`/r/${encodeURIComponent(item.check.key)}`}>
                        {item.run.label || `Check collected ${formatDateTime(item.check.at)}`}
                      </Link>
                      {item.run.label && <div className="muted small">Collected {formatDateTime(item.check.at)}</div>}
                    </div>
                    <div className="row">
                      <SeverityBadge level={item.run.verdict} />
                      <span>{item.run.headline}</span>
                    </div>
                  </div>
                  {previous && (
                    <Link className="btn small" to={compareLink(previous.check, item.check)}>
                      Compare with the one before
                    </Link>
                  )}
                </li>
              );
            })}
          </ol>
          {group.length === 1 && (
            <p className="muted small">Only one check of this PC so far, so there is nothing to compare it with yet.</p>
          )}
        </section>
      ))}
      {missing > 0 && (
        <p className="muted small">
          {missing === 1 ? "1 check" : `${missing} checks`} from this browser could not be opened. They may have been
          deleted.
        </p>
      )}
    </div>
  );
}

/** "What changed": new and gone findings (by finding code) and which way the
 *  frame rate moved, from `before` to `after`. Only what the data says. */
function WhatChanged({
  before,
  after,
  names,
  note,
}: {
  before: RunDetail;
  after: RunDetail;
  names: { before: string; after: string };
  note: string;
}) {
  const summary = compareSummary(before, after);
  const list = (findings: Finding[]) =>
    findings.length === 0
      ? "none"
      : findings.map((finding) => `${finding.title} (${SEVERITY_WORD[finding.severity] ?? finding.severity})`).join("; ");
  const newFrameFinding = summary.added.some((finding) => finding.category === "performance");
  return (
    <section className="section compare-summary" aria-labelledby="what-changed">
      <div className="section-title">
        <h2 id="what-changed">What changed</h2>
        <span className="muted">{note}</span>
      </div>
      <ul className="summary-lines">
        <li>
          <strong>New in {names.after}:</strong> {list(summary.added)}.
        </li>
        <li>
          <strong>Gone:</strong> {list(summary.gone)}.
        </li>
        {summary.kept.length > 0 && (
          <li>
            <strong>In both:</strong> {list(summary.kept)}.
          </li>
        )}
        <li>
          <strong>Frame rate:</strong> {frameText(summary)}.
        </li>
      </ul>
      {newFrameFinding && (summary.frame === "better" || summary.frame === "same") && (
        <p className="muted small prose">
          {names.after} has a frame-rate finding that {names.before} does not, even though the average, 1% low and
          hitch numbers did not get worse. Findings also look at when hitches happen, not only how many there are.
          Each finding says what it saw.
        </p>
      )}
    </section>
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
      {change.verdict === "same" && change.diff !== 0 && <span className="change-word same">about the same</span>}
    </td>
  );
}

function FindingList({ side, run, other }: { side: "A" | "B"; run: RunDetail; other: RunDetail }) {
  const codes = new Set(other.findings.map((finding) => finding.code));
  const items = bySeverity(run.findings);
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
  const auth = useQuery({ queryKey: ["auth"], queryFn: api.authStatus });
  const master = auth.data?.role === "master";

  // Without two runs: the master picks them from the runs list; anyone else
  // gets the checks remembered in this browser.
  if (!a || !b) return master ? <EmptyCompare title="Compare runs" master /> : <RememberedChecks />;
  if (runA.isLoading || runB.isLoading) return <Loading what="Loading the two runs" />;
  if (runA.error || runB.error || !runA.data || !runB.data) {
    const which = runA.error || !runA.data ? "Run A" : "Run B";
    return (
      <div className="stack-12">
        <ErrorNotice error={runA.error ?? runB.error ?? `${which} was not found. It may have been deleted.`} />
        <EmptyCompare title="These two runs cannot be compared" master={master} />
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
          <p className="sub">
            The change column is run B measured against run A. A change too small to matter is shown as about the same.
          </p>
        </div>
        <div className="row">
          <button className="btn" onClick={() => setParams(shared ? { ka: b, kb: a } : { a: b, b: a })}>
            Swap A and B
          </button>
          <Link className="btn" to={`/compare/report?${new URLSearchParams(shared ? { ka: a, kb: b } : { a, b })}`}>
            {shared ? "Print this result" : "Service report"}
          </Link>
        </div>
      </div>

      {shared ? (
        <WhatChanged
          before={leftFirst ? left : right}
          after={leftFirst ? right : left}
          names={{ before: "Before", after: "After" }}
          note={leftFirst ? "Before is run A, the older check; After is run B" : "Before is run B, the older check; After is run A"}
        />
      ) : (
        <WhatChanged before={left} after={right} names={{ before: "run A", after: "run B" }} note="from run A to run B" />
      )}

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
