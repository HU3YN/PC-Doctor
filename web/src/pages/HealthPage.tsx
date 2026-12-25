// "Your PC's health": where a check or a workup ends. One plain page: what
// to replace, what to repair, what an update or a setting fixes, what works
// and what nobody tested yet. The run page keeps every detail.

import { useMutation, useQuery } from "@tanstack/react-query";
import { useEffect } from "react";
import { Link, useLocation, useNavigate, useParams } from "react-router-dom";

import { api, ApiError, type BenchInfo } from "../api";
import { ACTIVE_STATES, defaultOptions } from "../bench";
import { Gone, Icon, Loading } from "../components/Bits";
import { formatDateTime } from "../format";
import {
  actionWord,
  cleanVerdict,
  confidenceWord,
  detailsLink,
  groupParts,
  missingSteps,
  runName,
  testedByText,
  testFor,
  toneOf,
  type Group,
  type PartVerdict,
  type VerdictRun,
} from "../health";
import { rememberCheck } from "../myChecks";
import "./HealthPage.css";

const TONE_ICON: Record<Group["tone"], string> = {
  replace: "critical",
  repair: "warning",
  update: "info",
  ok: "ok",
  untested: "dash",
};

/** What the page can start on this PC: only when the PC Doctor window runs
 *  here, the API would accept a start from this browser and nothing runs. */
function canStartFrom(info: BenchInfo | undefined): { ok: boolean; busy: boolean } {
  const job = info?.status?.job;
  const busy = Boolean(info?.status?.busy || (job && ACTIVE_STATES.has(job.state)));
  return { ok: Boolean(info?.available && info.can_start && info.status), busy };
}

function useStart() {
  const navigate = useNavigate();
  return useMutation({
    mutationFn: ({ kind, options }: { kind: Parameters<typeof api.startBench>[0]; options: Parameters<typeof api.startBench>[1] }) =>
      api.startBench(kind, options),
    // The Test center watches it and opens this page again when it ends.
    onSuccess: (accepted) => navigate("/bench", { state: { started: accepted.request_id } }),
  });
}

function MissingTestButton({ part, bench, master }: { part: PartVerdict; bench: BenchInfo | undefined; master: boolean }) {
  const start = useStart();
  const test = testFor(part.part);
  if (test.type === "page") {
    if (test.masterOnly && !master) return null;
    return (
      <Link className="btn small" to={test.to}>
        {test.label}
      </Link>
    );
  }
  const { ok, busy } = canStartFrom(bench);
  if (!ok) return null;
  return (
    <span className="health-start">
      <button
        className="btn small"
        disabled={busy || start.isPending}
        onClick={() => start.mutate({ kind: test.kind, options: test.options })}
      >
        {start.isPending ? "Starting..." : test.label}
      </button>
      {busy && <span className="muted small">A test is running now.</span>}
      {start.error && <span className="health-error small">{start.error instanceof Error ? start.error.message : "Could not start it."}</span>}
    </span>
  );
}

function PartCard({
  part,
  tone,
  link,
  bench,
  master,
}: {
  part: PartVerdict;
  tone: Group["tone"];
  link: string | null;
  bench: BenchInfo | undefined;
  master: boolean;
}) {
  const sure = confidenceWord(part);
  const tested = testedByText(part.tested_by);
  return (
    <li className={`health-part ${tone}`}>
      <div className="health-part-head">
        <h3>{part.label}</h3>
        <span className={`health-tag ${tone}`}>
          <Icon name={TONE_ICON[tone]} />
          {sure ? `${sure}: ${actionWord(part.action).toLowerCase()}` : actionWord(part.action)}
        </span>
      </div>
      {part.why && <p className="health-why">{part.why}</p>}
      {part.steps.length > 0 && (
        <ol className="health-steps">
          {part.steps.map((step) => (
            <li key={step}>{step}</li>
          ))}
        </ol>
      )}
      <div className="health-part-foot">
        {tested && <span className="muted small">Checked by {tested}.</span>}
        {part.action === "not_tested" && <MissingTestButton part={part} bench={bench} master={master} />}
        {link && part.finding_codes.length > 0 && (
          <Link className="health-details small" to={link}>
            Details<span className="sr-only"> about {part.label}</span>
          </Link>
        )}
      </div>
    </li>
  );
}

function RunsUsed({ runs, shared }: { runs: VerdictRun[]; shared: boolean }) {
  if (runs.length === 0) return null;
  return (
    <details className="health-runs">
      <summary>
        Based on {runs.length} {runs.length === 1 ? "result" : "results"} from this PC
      </summary>
      <ul>
        {runs.map((run) => {
          const name = runName(run);
          const when = run.started_at ? formatDateTime(run.started_at) : "";
          return (
            <li key={run.id}>
              {!shared && /^[A-Za-z0-9_-]+$/.test(run.id) ? <Link to={`/runs/${run.id}`}>{name}</Link> : name}
              {when && <span className="muted small"> · {when}</span>}
            </li>
          );
        })}
      </ul>
    </details>
  );
}

export function HealthPage({ shared = false, mine = false }: { shared?: boolean; mine?: boolean }) {
  const params = useParams();
  const id = params.id ?? "";
  const key = params.key ?? "";
  const auth = useQuery({ queryKey: ["auth"], queryFn: api.authStatus });
  const master = auth.data?.role === "master";
  const verdict = useQuery({
    queryKey: shared ? ["shared-verdict", key] : mine ? ["my-verdict", id] : ["verdict", id],
    queryFn: async () =>
      cleanVerdict(await (shared ? api.sharedVerdict(key) : mine ? api.myRunVerdict(id) : api.runVerdict(id))),
  });
  // Only the master on the tested PC can start a test from here.
  const bench = useQuery({ queryKey: ["bench-health"], queryFn: api.bench, enabled: master, retry: false });
  const start = useStart();
  // A private link opens its own run only: which findings it has decides
  // the Details links (the run page shares this query).
  const sharedRun = useQuery({ queryKey: ["shared", key], queryFn: () => api.sharedRun(key), enabled: shared });

  // The PC Doctor window opens a check or diagnosis it sent here with
  // ?sent=1 (as the run page): remember it as this browser's check and take
  // the marker out of the address; the signed-in technician gets the full
  // run's summary instead.
  const navigate = useNavigate();
  const location = useLocation();
  const sent = shared && new URLSearchParams(location.search).get("sent") === "1";
  const loaded = sharedRun.data;
  useEffect(() => {
    if (!sent || !loaded || auth.isLoading) return;
    if (master) {
      navigate(`/runs/${encodeURIComponent(loaded.id)}/health`, { replace: true });
      return;
    }
    rememberCheck({ key, at: loaded.captured_at ?? loaded.created_at });
    navigate(location.pathname, { replace: true });
  }, [sent, loaded, key, navigate, location.pathname, auth.isLoading, master]);

  const runPage = shared ? `/r/${encodeURIComponent(key)}` : `/runs/${encodeURIComponent(id)}`;
  if (verdict.isLoading) return <Loading what="Putting the results together" />;
  if (verdict.error || !verdict.data) {
    const gone = verdict.error instanceof ApiError && verdict.error.status === 404;
    return shared ? (
      <Gone
        title="This link does not open a result"
        text="It may have been withdrawn, or the address is wrong."
        back="/"
        backLabel="Check a PC"
      />
    ) : (
      <Gone
        title={gone ? "Run not found" : "The health summary did not load"}
        text={
          gone
            ? "It may have been deleted, or the address is wrong."
            : verdict.error instanceof Error
              ? verdict.error.message
              : "Try again in a moment."
        }
        back={gone ? "/" : runPage}
        backLabel={gone ? (mine ? "My runs" : "All runs") : "All details"}
      />
    );
  }

  const { verdict: health, runs } = verdict.data;
  const tone = toneOf(health.worst_action);
  const groups = groupParts(health.parts);
  const steps = missingSteps(health.parts);
  const startable = canStartFrom(bench.data);
  const linkBase = shared
    ? { shareKey: key, sharedCodes: new Set((sharedRun.data?.findings ?? []).map((finding) => finding.code)) }
    : { runId: id };
  const reportLink = shared ? `/r/${encodeURIComponent(key)}/report` : master ? `/runs/${encodeURIComponent(id)}/report` : null;

  return (
    <div className="stack-24 health-page">
      <div className="page-head">
        <div>
          {!shared && (
            <Link to="/" className="crumb no-print">
              <span className="arrow" aria-hidden="true">&larr;</span> {mine ? "My runs" : "All runs"}
            </Link>
          )}
          <h1>Your PC&apos;s health</h1>
        </div>
        <div className="row no-print">
          <Link className="btn" to={runPage}>
            All details
          </Link>
          {reportLink ? (
            <Link className="btn" to={reportLink}>
              Print for the customer
            </Link>
          ) : (
            <button className="btn" onClick={() => window.print()}>
              Print
            </button>
          )}
        </div>
      </div>

      <section className={`health-top ${tone}`} aria-labelledby="health-headline">
        <span className="health-top-mark" aria-hidden="true">
          <Icon name={TONE_ICON[tone]} />
        </span>
        <div className="stack-8">
          <h2 id="health-headline" className="health-headline">
            {health.headline || "No result to show yet"}
          </h2>
          {health.summary && <p className="health-summary">{health.summary}</p>}
          <RunsUsed runs={runs} shared={shared} />
        </div>
      </section>

      {groups.length === 0 && (
        <div className="notice">
          <Icon name="info" />
          <span className="grow">Nothing was tested on this PC yet. Run Check this PC first.</span>
        </div>
      )}

      {groups.map((group) => (
        <section key={group.id} className={`section health-group ${group.tone}`} aria-labelledby={`health-${group.id}`}>
          <div className="section-title">
            <h2 id={`health-${group.id}`}>
              <span className={`health-dot ${group.tone}`} aria-hidden="true" />
              {group.title}
              <span className="health-count">{group.parts.length}</span>
            </h2>
            <span className="muted">{group.hint}</span>
          </div>
          {group.id === "not_tested" && startable.ok && steps.length > 1 && (
            <div className="health-run-all">
              <button
                className="btn primary"
                disabled={startable.busy || start.isPending}
                onClick={() => start.mutate({ kind: "workup", options: { ...defaultOptions("workup"), steps } })}
              >
                {start.isPending ? "Starting..." : "Run the missing tests"}
              </button>
              <span className="muted small">
                {startable.busy ? "A test is running now." : "One after another; this page opens again when they are done."}
              </span>
              {start.error && (
                <span className="health-error small">{start.error instanceof Error ? start.error.message : "Could not start them."}</span>
              )}
            </div>
          )}
          <ul className="health-parts">
            {group.parts.map((part) => (
              <PartCard
                key={part.part}
                part={part}
                tone={group.tone}
                link={detailsLink(part, linkBase)}
                bench={bench.data}
                master={master}
              />
            ))}
          </ul>
        </section>
      ))}

      <p className="muted small no-print">
        Every reading and every finding is on the <Link to={runPage}>full result</Link>.
      </p>
    </div>
  );
}
