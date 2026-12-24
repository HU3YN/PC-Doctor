import { useMutation, useQueries, useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useRef, useState } from "react";
import { Link, useLocation, useNavigate, useParams } from "react-router-dom";

import { api, type Check, type Finding, type RunDetail, type Troubleshooting } from "../api";
import { CaseCard, ErrorNotice, Gone, Icon, Loading, RunSkeleton, SeverityBadge, SimilarCases, TableWrap } from "../components/Bits";
import { BatteryReport } from "../components/BatteryReport";
import { BeforeYouStart } from "../components/BeforeYouStart";
import { CaptureFacts } from "../components/CaptureFacts";
import { CompareWith } from "../components/CompareWith";
import { RunCharts } from "../components/Charts";
import { KeyReadings } from "../components/KeyReadings";
import { formatDateTime, formatDuration, formatEvidence, formatNumber, humanizeKey } from "../format";
import { Swap } from "../components/Motion";
import { deleteLater } from "../components/Undo";
import { StartHere } from "../components/StartHere";
import { NextSteps } from "../components/NextSteps";
import { stepsPerFinding, type StepsToShow } from "../steps";
import { compareLink, forgetChecks, myChecks, otherChecks, rememberCheck, type MyCheck } from "../myChecks";
import { samePc } from "../compare";
import { Words } from "../components/Words";
import { UploadZone } from "../components/UploadZone";
import { CopyLink } from "../components/CopyLink";
import { EventLog } from "../components/EventLog";
import { DiskTest } from "../components/DiskTest";
import { NetworkTest } from "../components/NetworkTest";
import { StartupPrograms } from "../components/StartupPrograms";
import { findingAnchor } from "../health";

function FindingRow({
  finding,
  shown,
  categories,
  anchor,
}: {
  finding: Finding;
  shown: StepsToShow;
  categories: Record<string, string>;
  /** The id the health page's "Details" links jump to (first of each code). */
  anchor?: string;
}) {
  const evidence = Object.entries(finding.evidence);
  return (
    <li className="finding" id={anchor}>
      <div>
        <SeverityBadge level={finding.severity} />
      </div>
      <div className="what">
        <h3>{finding.title}</h3>
        <div className="meta">
          <span className="chip">{categories[finding.category] ?? finding.category}</span>
        </div>
        <p className="summary">{finding.summary}</p>
        {finding.next_checks.length > 0 && (
          <div>
            <div className="next-title">What to check next</div>
            {shown.steps.length > 0 && (
              <ol>
                {shown.steps.map((step) => (
                  <li key={step}>{step}</li>
                ))}
              </ol>
            )}
            {shown.repeated > 0 && (
              <p className="muted small steps-above">
                {shown.steps.length > 0
                  ? `Plus ${shown.repeated} step${shown.repeated === 1 ? "" : "s"} already listed above.`
                  : "The steps for this are already listed above."}
              </p>
            )}
          </div>
        )}
        {(evidence.length > 0 || finding.error_codes.length > 0) && (
          <details>
            <summary>The numbers behind this</summary>
            <dl className="evidence">
              {finding.error_codes.length > 0 && (
                <div className="contents">
                  <dt>Event codes</dt>
                  <dd className="mono">{finding.error_codes.join(", ")}</dd>
                </div>
              )}
              {evidence.map(([key, value]) => (
                <div key={key} className="contents">
                  <dt>{humanizeKey(key)}</dt>
                  <dd>{formatEvidence(value)}</dd>
                </div>
              ))}
            </dl>
          </details>
        )}
      </div>
    </li>
  );
}

function Findings({
  id,
  title,
  aside,
  findings,
  categories,
}: {
  id: string;
  title: string;
  aside?: string;
  findings: Finding[];
  categories: Record<string, string>;
}) {
  if (findings.length === 0) return null;
  const shown = stepsPerFinding(findings);
  return (
    <section className="section" aria-labelledby={id}>
      <div className="section-title">
        <h2 id={id}>{title}</h2>
        {aside && <span className="muted">{aside}</span>}
      </div>
      <ul className="findings">
        {findings.map((finding, index) => (
          <FindingRow
            key={finding.code + finding.title}
            anchor={findings.findIndex((other) => other.code === finding.code) === index ? findingAnchor(finding.code) : undefined}
            finding={finding}
            shown={shown[index] ?? { steps: finding.next_checks, repeated: 0 }}
            categories={categories}
          />
        ))}
      </ul>
    </section>
  );
}

/** Runs deleted in this tab. Their page is still on screen for a moment
 *  after the delete; a query that is cleared while it is mounted would fetch
 *  again and get a 404, so these ids never fetch. */
const deletedRuns = new Set<string>();

const CHECK_ICON: Record<Check["status"], string> = { passed: "ok", found: "warning", no_data: "dash", error: "no" };

function Checks({ checks }: { checks: Check[] }) {
  const passed = checks.filter((check) => check.status === "passed");
  const found = checks.filter((check) => check.status === "found");
  const skipped = checks.filter((check) => check.status === "no_data" || check.status === "error");
  return (
    <section className="section" aria-labelledby="checks">
      <div className="section-title">
        <h2 id="checks">What was checked</h2>
        <span className="muted">
          {found.length} found something · {passed.length} passed · {skipped.length} not checked
        </span>
      </div>
      <details>
        <summary>See all {checks.length} checks</summary>
        {skipped.length > 0 && (
          <p className="muted small prose">
            &quot;Not checked&quot; means this run does not have the data the check needs. It says nothing bad about
            the PC. A Game capture (5 minutes while you play), allowed to run as administrator, fills most of them in.
          </p>
        )}
        <ul className="checks">
          {[...found, ...passed, ...skipped].map((check) => (
            <li key={check.code} className={`check ${check.status}`}>
              <Icon name={CHECK_ICON[check.status]} />
              <span>
                {check.title}
                {check.status === "found" && " - found"}
                {check.status === "no_data" && " - not checked"}
                {check.status === "error" && " - failed to run"}
              </span>
            </li>
          ))}
        </ul>
      </details>
    </section>
  );
}

function SensorTable({ run }: { run: RunDetail }) {
  const rows = Object.entries(run.sensor_stats);
  if (rows.length === 0) return null;
  return (
    <details>
      <summary>Every sensor reading, lowest to highest</summary>
      <TableWrap label="Sensor readings over the whole capture">
        <table>
          <thead>
            <tr>
              <th>Sensor</th>
              <th className="num">Lowest</th>
              <th className="num">Average</th>
              <th className="num">95% of the time below</th>
              <th className="num">Highest</th>
              <th>Unit</th>
            </tr>
          </thead>
          <tbody>
            {rows.map(([key, stat]) => (
              <tr key={key}>
                <td>{stat.label}</td>
                <td className="num">{formatNumber(stat.min)}</td>
                <td className="num">{formatNumber(stat.avg)}</td>
                <td className="num">{formatNumber(stat.p95)}</td>
                <td className="num">
                  <b>{formatNumber(stat.max)}</b>
                </td>
                <td className="muted">{stat.unit}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </TableWrap>
    </details>
  );
}

function List({ title, items }: { title: string; items: string[] }) {
  if (items.length === 0) return null;
  return (
    <div>
      <strong>{title}</strong>
      <ol className="list">
        {items.map((item) => (
          <li key={item}>{item}</li>
        ))}
      </ol>
    </div>
  );
}

// The AI troubleshooter. Shown to the master only, and only when a key is set.
function Troubleshooter({ runId, categories }: { runId: string; categories: Record<string, string> }) {
  const [question, setQuestion] = useState("");
  const assist = useQuery({ queryKey: ["assist"], queryFn: api.assist, staleTime: Infinity });
  const ask = useMutation<Troubleshooting, Error>({ mutationFn: () => api.troubleshoot(runId, question) });
  if (!assist.data?.available) return null;
  const answer = ask.data;
  return (
    <section className="section no-print" aria-labelledby="troubleshooter">
      <h2 id="troubleshooter">Ask the troubleshooter</h2>
      <p className="muted small prose">
        Sends this run&apos;s findings, and your matching earlier jobs, to the AI provider. It suggests the most
        likely cause and how to confirm it. A second opinion to check, not a verdict.
      </p>
      <form
        className="row"
        onSubmit={(event) => {
          event.preventDefault();
          ask.mutate();
        }}
      >
        <input
          className="grow"
          value={question}
          maxLength={2000}
          placeholder="Optional question, e.g. could this be the PSU?"
          aria-label="Question for the troubleshooter"
          onChange={(event) => setQuestion(event.target.value)}
        />
        <button className="btn" disabled={ask.isPending}>
          <Swap>{ask.isPending ? "Asking the AI provider..." : "Find the likely cause"}</Swap>
        </button>
      </form>
      <ErrorNotice error={ask.error} />
      {answer && (
        <div className="stack-12">
          <div>
            <strong>{answer.likely_cause || "No clear cause."}</strong>
            <div className="muted small">
              {categories[answer.category] ?? answer.category} - confidence: {answer.confidence}
            </div>
          </div>
          {answer.because.length > 0 && (
            <div>
              <strong>Based on</strong>
              <ul className="list">
                {answer.because.map((reason) => (
                  <li key={reason.finding + reason.why}>
                    <code>{reason.finding}</code>: {reason.why}
                  </li>
                ))}
              </ul>
            </div>
          )}
          <List title="Check next, in order" items={answer.steps} />
          <List title="Also rule out" items={answer.rule_out} />
          <List title="Data that would help" items={answer.missing} />
        </div>
      )}
    </section>
  );
}

/** Where this run sits among runs of the same graphics card and game (master only). */
function Comparison({ runId }: { runId: string }) {
  const answer = useQuery({
    queryKey: ["compare", runId],
    queryFn: () => api.compare(runId),
    enabled: !deletedRuns.has(runId),
  });
  if (answer.isLoading) return null;
  if (answer.error) return <ErrorNotice error={answer.error} />;
  const data = answer.data;
  if (!data) return null;
  const shown = data.groups.filter((group) => group.metrics.length > 0);
  return (
    <section className="section no-print" aria-labelledby="comparison">
      <div className="section-title">
        <h2 id="comparison">Compared with the same build</h2>
        <span className="muted">
          {data.gpu ?? "Unknown graphics card"} in {data.application ?? "an unknown game"}
        </span>
      </div>
      <p className="muted small prose">
        Only your own stored runs count, and nothing is shown with fewer than {data.minimum} of them.
      </p>
      {shown.length === 0 && <p className="prose">{data.reason}</p>}
      {shown.map((group) => (
        <div key={group.title} className="stack-8">
          <h3>
            {group.title} <span className="muted small">({group.runs} other runs)</span>
          </h3>
          <TableWrap label={group.title}>
            <table>
              <thead>
                <tr>
                  <th>Reading</th>
                  <th className="num">This run</th>
                  <th className="num">Lower quartile</th>
                  <th className="num">Median</th>
                  <th className="num">Upper quartile</th>
                  <th className="num">Better than</th>
                  <th>Unit</th>
                </tr>
              </thead>
              <tbody>
                {group.metrics.map((metric) => (
                  <tr key={metric.key}>
                    <td>
                      {metric.label}
                      <div className="cell-sub">{metric.higher_is_better ? "higher is better" : "lower is better"}</div>
                    </td>
                    <td className="num">
                      <b>{formatNumber(metric.value)}</b>
                    </td>
                    <td className="num">{formatNumber(metric.q1)}</td>
                    <td className="num">{formatNumber(metric.median)}</td>
                    <td className="num">{formatNumber(metric.q3)}</td>
                    <td className="num">
                      {metric.better_than_pct}% of {metric.peers}
                    </td>
                    <td className="muted">{metric.unit}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
        </div>
      ))}
    </section>
  );
}

/** The private links to this run (master only): who was given one, and a way
 *  to revoke a single link without deleting the run. */
function PrivateLinks({ runId }: { runId: string }) {
  const client = useQueryClient();
  const links = useQuery({
    queryKey: ["run-links", runId],
    queryFn: () => api.runLinks(runId),
    enabled: !deletedRuns.has(runId),
  });
  const revoke = useMutation({
    mutationFn: (linkId: number) => api.revokeRunLink(runId, linkId),
    onSuccess: () => client.invalidateQueries({ queryKey: ["run-links", runId] }),
  });
  if (links.error) return <ErrorNotice error={links.error} />;
  const items = links.data ?? [];
  if (items.length === 0) return null;
  return (
    <section className="section no-print" aria-labelledby="private-links">
      <h2 id="private-links">Private links</h2>
      <p className="muted small prose">
        Everyone who uploaded this file got their own link to it. Revoking one stops that link working; the run
        and the other links stay.
      </p>
      <TableWrap label="Private links table">
        <table>
          <thead>
            <tr>
              <th>Label they typed</th>
              <th>Made</th>
              <th>By</th>
              <th>
                <span className="sr-only">Action</span>
              </th>
            </tr>
          </thead>
          <tbody>
            {items.map((link) => (
              <tr key={link.id}>
                <td>{link.label || <span className="muted">no label</span>}</td>
                <td>{formatDateTime(link.created_at)}</td>
                <td>{link.member ? "a signed-in member" : "a guest"}</td>
                <td className="num">
                  <button
                    className="btn danger small"
                    disabled={revoke.isPending}
                    onClick={() => {
                      if (window.confirm("Revoke this link? Whoever has it will no longer be able to open the run."))
                        revoke.mutate(link.id);
                    }}
                  >
                    Revoke link
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </TableWrap>
      <ErrorNotice error={revoke.error} />
    </section>
  );
}

/** The PC as a short key/value list, beside the verdict. */
function PcSpec({ run }: { run: RunDetail }) {
  const rows: [string, string | number | null | undefined][] = [
    ["CPU", run.device.cpu],
    ["GPU", run.device.gpu],
    ["RAM", run.ram_gb ? `${run.ram_gb} GB` : null],
    ["Board", run.device.motherboard],
    ["Windows", run.device.os],
  ];
  const shown = rows.filter(([, value]) => value !== null && value !== undefined && value !== "");
  if (shown.length === 0) return null;
  return (
    <dl className="kv" aria-label="This PC">
      {shown.map(([label, value]) => (
        <div key={label} className="contents">
          <dt>{label}</dt>
          <dd>{value}</dd>
        </div>
      ))}
    </dl>
  );
}

function countText(critical: number, warning: number, notes: number): string {
  const parts = [];
  if (critical) parts.push(`${critical} critical`);
  if (warning) parts.push(`${warning} ${warning === 1 ? "warning" : "warnings"}`);
  if (notes) parts.push(`${notes} ${notes === 1 ? "note" : "notes"}`);
  return parts.join(", ");
}

// A closed <details> prints closed. Open them all for printing, so the
// evidence is on paper, and close the ones that were closed afterwards.
function usePrintOpensDetails() {
  useEffect(() => {
    let opened: HTMLDetailsElement[] = [];
    const before = () => {
      opened = Array.from(document.querySelectorAll("details:not([open])"));
      opened.forEach((item) => (item.open = true));
    };
    const after = () => opened.forEach((item) => (item.open = false));
    window.addEventListener("beforeprint", before);
    window.addEventListener("afterprint", after);
    return () => {
      window.removeEventListener("beforeprint", before);
      window.removeEventListener("afterprint", after);
    };
  }, []);
}

/** The technical words this result uses, each with a plain meaning. */
function WordsOnThisPage({ run }: { run: RunDetail }) {
  const texts = [run.headline];
  for (const finding of run.findings) {
    texts.push(finding.title, finding.summary, ...finding.next_checks);
    if (finding.error_codes.length > 0) texts.push("event codes");
  }
  // The key readings and charts show these labels without a finding behind them.
  if (run.frame_stats) texts.push("FPS, 1% low FPS, frame-time spikes, hitches");
  if (run.sensor_stats.gpu_vram_used_pct) texts.push("video memory");
  if (run.sensor_stats.gpu_hotspot_c) texts.push("hot spot");
  if (Object.keys(run.sensor_stats).length > 0) texts.push("CPU GPU RAM");
  return <Words texts={texts} id="words" section />;
}

/** For a guest's private link: run the check again after a fix, and compare
 *  with the nearest other check of this PC made in this browser, earlier or
 *  later (a zip dropped in may have been collected before this one). */
function CheckAgain({ shareKey, run }: { shareKey: string; run: RunDetail }) {
  const [forgotten, setForgotten] = useState(false);
  const at = run.captured_at ?? run.created_at;
  const others = forgotten ? [] : otherChecks(shareKey, at);
  // Offered only for the same PC, so a browser shared by several people
  // never leads one of them to another's run.
  const loaded = useQueries({
    queries: others.map((check) => ({
      queryKey: ["shared", check.key],
      queryFn: () => api.sharedRun(check.key),
      retry: false,
    })),
  });
  // The nearest one of the same PC; wait while a nearer one is still loading.
  let offer: MyCheck | undefined;
  for (const [index, check] of others.entries()) {
    const query = loaded[index];
    if (!query || query.isPending) break;
    if (query.data && samePc(query.data, run)) {
      offer = check;
      break;
    }
  }
  const here: MyCheck = { key: shareKey, at };
  const kept = !forgotten && myChecks().length > 0;
  return (
    <section className="section no-print" aria-labelledby="check-again">
      <div className="section-title">
        <h2 id="check-again">Fixed something? Check again</h2>
      </div>
      {offer && (
        <div className="notice">
          <Icon name="info" />
          <span className="grow">
            This browser also sent a check of this PC, {`collected ${formatDateTime(offer.at)} (${Date.parse(offer.at) <= Date.parse(at) ? "before" : "after"} this one).`} See what changed between them.
          </span>
          <Link className="btn small" to={compareLink(offer, here)}>
            Before and after
          </Link>
        </div>
      )}
      <p className="muted small prose">
        Run the same collector again on that PC (PCDoctor.cmd). If you let it send the result, it opens in your
        browser by itself; if not, drop its new zip here. This browser keeps the links to the checks sent from it, so
        the new result can be compared with this one.
      </p>
      <UploadZone />
      {kept && (
        <p className="muted small">
          <button
            className="btn quiet small"
            onClick={() => {
              forgetChecks();
              setForgotten(true);
            }}
          >
            Forget the checks uploaded from this browser
          </button>{" "}
          On a shared computer, do this before you leave.
        </p>
      )}
    </section>
  );
}

/** The diagnosis of one run. With `shared`, it is a guest's private link:
 *  the same diagnosis, without the master's tools or work log. */
export function RunPage({ shared = false, mine = false }: { shared?: boolean; mine?: boolean }) {
  // A member looking at their own run sees what a guest sees through a link.
  const limited = shared || mine;
  const { id = "", key = "" } = useParams();
  const navigate = useNavigate();
  const client = useQueryClient();
  usePrintOpensDetails();
  const run = useQuery({
    queryKey: shared ? ["shared", key] : mine ? ["my-run", id] : ["run", id],
    queryFn: () => (shared ? api.sharedRun(key) : mine ? api.myRun(id) : api.run(id)),
    enabled: shared || !deletedRuns.has(id),
  });
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const auth = useQuery({ queryKey: ["auth"], queryFn: api.authStatus, enabled: shared });
  const master = auth.data?.role === "master";
  const hasCharts = Boolean(run.data?.has_frames || run.data?.has_sensors);
  const series = useQuery({
    queryKey: shared ? ["shared-series", key] : mine ? ["my-series", id] : ["series", id],
    queryFn: () => (shared ? api.sharedSeries(key) : mine ? api.mySeries(id) : api.series(id)),
    enabled: hasCharts && (shared || !deletedRuns.has(id)),
  });
  const [editing, setEditing] = useState(false);
  const [label, setLabel] = useState("");
  // Saving or cancelling a rename removes the field that had the focus: give
  // it back to the Rename button, or a keyboard user starts again at the top.
  const renameButton = useRef<HTMLButtonElement>(null);
  const wasEditing = useRef(false);
  useEffect(() => {
    if (wasEditing.current && !editing) renameButton.current?.focus();
    wasEditing.current = editing;
  }, [editing]);

  // The collector (or the PC Doctor window) that uploaded this check opens
  // it once with ?sent=1: remember it like an upload from the drop box, then
  // take the marker out of the address so a copied link never carries it.
  const location = useLocation();
  const sent = shared && new URLSearchParams(location.search).get("sent") === "1";
  const loaded = run.data;
  // The PC Doctor window uploads its check without a sign-in, so it opens
  // the customer's link; the signed-in technician goes to the full run
  // instead (work log, service report, rename), the link staying valid.
  useEffect(() => {
    if (!sent || !loaded || auth.isLoading) return;
    // Both land on the plain health summary; this page is one click away.
    if (master) {
      navigate(`/runs/${loaded.id}/health`, { replace: true });
      return;
    }
    rememberCheck({ key, at: loaded.captured_at ?? loaded.created_at });
    navigate(`${location.pathname}/health`, { replace: true });
  }, [sent, loaded, key, navigate, location.pathname, auth.isLoading, master]);

  // A "Details" link from the health page names a finding: scroll to it
  // once the run is on screen (the browser cannot, it was not there yet).
  const hash = location.hash;
  useEffect(() => {
    if (!loaded || !hash.startsWith("#finding-")) return;
    const target = document.getElementById(decodeURIComponent(hash.slice(1)));
    if (!target) return;
    target.scrollIntoView?.({ block: "start" });
    target.classList.add("finding-picked");
  }, [loaded, hash]);

  const refresh = (data: RunDetail) => {
    client.setQueryData(["run", id], data);
    void client.invalidateQueries({ queryKey: ["runs"] });
  };
  const rename = useMutation({
    mutationFn: () => api.updateRun(id, { label }),
    onSuccess: (data) => {
      refresh(data);
      setEditing(false);
    },
  });
  const reanalyze = useMutation({
    mutationFn: () => api.reanalyzeRun(id),
    onSuccess: (data) => {
      refresh(data);
      void client.invalidateQueries({ queryKey: ["series", id] });
    },
  });
  // Delete with undo: back to the list at once, sent to the server after
  // the undo time unless undone (components/Undo.tsx).
  const remove = (name: string) => {
    deleteLater({
      key: `run:${id}`,
      text: `Deleted "${name}"`,
      commit: async (keepalive) => {
        await api.deleteRun(id, keepalive ? { keepalive } : undefined);
        // Forget the run's own queries instead of refreshing them: each would
        // fetch a 404.
        const gone = (key: readonly unknown[]) =>
          key[1] === id && ["run", "series", "compare", "run-links", "events"].includes(String(key[0]));
        deletedRuns.add(id);
        client.removeQueries({ predicate: (query) => gone(query.queryKey) });
        await client.invalidateQueries({ predicate: (query) => !gone(query.queryKey) });
      },
      restore: () => void client.invalidateQueries({ queryKey: ["runs"] }),
    });
    navigate("/");
  };

  if (run.isLoading) return <RunSkeleton />;
  if (run.error || !run.data) {
    const message = run.error instanceof Error ? run.error.message : "";
    // The API's 404 text repeats the heading, so say what to do instead.
    const why = message && message !== "Run not found." ? message : "It may have been deleted, or the address is wrong.";
    return shared ? (
      <Gone title="This link does not open a result" text={why} back="/" backLabel="Check a PC" />
    ) : (
      <Gone title="Run not found" text={why} back="/" backLabel={mine ? "My runs" : "All runs"} />
    );
  }
  const data = run.data;
  const categories = meta.data?.categories ?? {};
  const limits = meta.data?.limits ?? {};
  const problems = data.findings.filter((finding) => finding.severity !== "info");
  const notes = data.findings.filter((finding) => finding.severity === "info");
  const ran = data.checks.filter((check) => check.status === "passed" || check.status === "found").length;
  const counts = countText(data.critical_count, data.warning_count, notes.length);
  const when = data.captured_at
    ? `Collected ${formatDateTime(data.captured_at)}`
    : `Uploaded ${formatDateTime(data.created_at)}`;

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          {!limited && (
            <Link to="/" className="crumb no-print">
              <span className="arrow" aria-hidden="true">&larr;</span> All runs
            </Link>
          )}
          {limited ? (
            <h1>Your PC&apos;s diagnosis</h1>
          ) : editing ? (
            <form
              className="row"
              onSubmit={(event) => {
                event.preventDefault();
                rename.mutate();
              }}
            >
              <input
                autoFocus
                className="w-label"
                value={label}
                maxLength={200}
                onChange={(event) => setLabel(event.target.value)}
                placeholder="Label, e.g. bench 3 after repaste"
                aria-label="Run label"
              />
              <button className="btn primary" disabled={rename.isPending}>
                Save
              </button>
              <button type="button" className="btn" onClick={() => setEditing(false)}>
                Cancel
              </button>
            </form>
          ) : (
            <div className="row title-row">
              <h1>{data.label || "Unlabelled run"}</h1>
              <button
                ref={renameButton}
                className="btn quiet small"
                onClick={() => {
                  setLabel(data.label);
                  setEditing(true);
                }}
              >
                Rename
              </button>
            </div>
          )}
          <p className="sub">
            {when}
            {data.mode === "capture" && data.frame_stats
              ? ` · ${formatDuration(data.frame_stats.duration_s)} of ${data.frame_stats.application}`
              : ""}
            {data.mode === "quick" ? " · quick health check" : ""}
            {data.is_demo ? " · demo data (made up)" : ""}
          </p>
          {shared && <p className="print-only small">{window.location.href}</p>}
        </div>
        <div className="row no-print">
          <Link className="btn primary" to={shared ? `/r/${encodeURIComponent(key)}/health` : `/runs/${encodeURIComponent(data.id)}/health`}>
            Health summary
          </Link>
          {!limited && <CompareWith runId={data.id} />}
          {!limited && (
            <Link className="btn" to={`/worklog/new?run=${data.id}`}>
              Log this job
            </Link>
          )}
          {!limited && (
            <Link className="btn" to={`/runs/${data.id}/report`}>
              Service report
            </Link>
          )}
          {!limited && (
            <Link className="btn" to={`/device-tests?run=${encodeURIComponent(data.id)}`}>
              Device tests
            </Link>
          )}
          {shared && (
            <Link className="btn" to={`/r/${encodeURIComponent(key)}/report`}>
              Print this result
            </Link>
          )}
          {mine && (
            <button className="btn" onClick={() => window.print()}>
              Print
            </button>
          )}
          {!limited && (
            <a className="btn" href={`/api/runs/${data.id}/download`}>
              Download the run (.zip)
            </a>
          )}
          {!limited && (
            <button
              className="btn danger"
              onClick={() => remove(data.label || data.headline)}
            >
              Delete
            </button>
          )}
        </div>
      </div>

      <ErrorNotice error={rename.error ?? reanalyze.error} />

      <div className={`verdict ${data.verdict}`}>
        <div>
          <SeverityBadge level={data.verdict} />
          <p className="headline">{data.headline}</p>
          <p className="counts">
            {counts ? `${counts} · ` : ""}
            {ran} of {data.checks.length} checks ran
          </p>
        </div>
        <PcSpec run={data} />
      </div>

      {shared && master && (
        <div className="notice no-print">
          <Icon name="info" />
          <span className="grow">This is the customer&apos;s view of the run. The full run has the work log and the service report.</span>
          <Link className="btn small" to={`/runs/${data.id}`}>
            Open the full run
          </Link>
        </div>
      )}

      {shared && !master && (
        <div className="notice">
          <Icon name="info" />
          <span className="grow">
            This page is private to this link. Keep the link to come back; nobody else&apos;s results are visible
            from here.
          </span>
          <CopyLink />
        </div>
      )}

      {data.rules_outdated && !limited && (
        <div className="notice warn">
          <Icon name="warning" />
          <span className="grow">This run was analysed with older rules. Analyse it again to apply the current ones.</span>
          <button className="btn small" onClick={() => reanalyze.mutate()} disabled={reanalyze.isPending}>
            <Swap>{reanalyze.isPending ? "Analysing..." : "Analyse again"}</Swap>
          </button>
        </div>
      )}

      <BeforeYouStart safety={data.capture_facts?.safety} />

      <StartHere findings={data.findings} />

      <NextSteps run={data} view={shared ? "shared" : mine ? "mine" : "master"} shareKey={key} />

      <KeyReadings run={data} limits={limits} />

      <Findings id="problems" title="What is wrong" aside="most serious first" findings={problems} categories={categories} />

      {!limited && data.work_log.length > 0 && (
        <section className="section no-print" aria-labelledby="logged">
          <h2 id="logged">Logged from this run</h2>
          <div className="stack-8">
            {data.work_log.map((entry) => (
              <CaseCard key={entry.id} entry={entry} />
            ))}
          </div>
        </section>
      )}

      {!limited && data.similar_cases.length > 0 && (
        <section className="section no-print" aria-labelledby="seen-before">
          <div className="section-title">
            <h2 id="seen-before">You have seen this before</h2>
            <span className="muted">from your work log</span>
          </div>
          <SimilarCases cases={data.similar_cases} />
        </section>
      )}

      <Findings id="notes" title="Worth knowing" aside="not faults" findings={notes} categories={categories} />

      <WordsOnThisPage run={data} />

      {shared && <CheckAgain shareKey={key} run={data} />}

      {hasCharts && (
        <section className="section" aria-labelledby="during">
          <div className="section-title">
            <h2 id="during">During the capture</h2>
            {data.frame_stats && (
              <span className="muted">
                {formatNumber(data.frame_stats.frames)} frames of {data.frame_stats.application}
              </span>
            )}
          </div>
          {series.isLoading && <Loading what="Loading the charts" />}
          <ErrorNotice error={series.error} />
          {series.data && <RunCharts series={series.data} limits={limits} frameStats={data.frame_stats} />}
          <SensorTable run={data} />
        </section>
      )}

      <BatteryReport report={data.capture_facts?.battery} />

      <DiskTest test={data.capture_facts?.disk_test} />

      <NetworkTest test={data.capture_facts?.network_test} />

      <StartupPrograms startup={data.capture_facts?.startup} />

      <CaptureFacts facts={data.capture_facts} />

      {data.has_event_log && (
        <EventLog
          queryKey={shared ? ["shared-events", key] : mine ? ["my-events", id] : ["events", id]}
          load={() => (shared ? api.sharedEvents(key) : mine ? api.myRunEvents(id) : api.runEvents(id))}
          findingTitles={Object.fromEntries(data.findings.map((finding) => [finding.code, finding.title]))}
        />
      )}

      <Checks checks={data.checks} />

      {data.analysis_notes.length > 0 && (
        <section className="section" aria-labelledby="run-notes">
          <h2 id="run-notes">Notes about this run</h2>
          <ul className="list">
            {data.analysis_notes.map((note) => (
              <li key={note}>{note}</li>
            ))}
          </ul>
        </section>
      )}

      {!limited && <Troubleshooter runId={data.id} categories={categories} />}
      {!limited && data.frame_stats && <Comparison runId={data.id} />}
      {!limited && <PrivateLinks runId={data.id} />}
    </div>
  );
}
