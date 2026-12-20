// The customer service report: one printable sheet (A4 or Letter) a
// technician hands to the customer, made from a run, or from a before and
// after pair. The master's version has the shop's details (Account page),
// the customer's name and device, the work done and notes, all typed in here
// and saved with a work-log entry when one is linked. A guest's version
// ("Print this result") is the same diagnosis without any of that.
// The wording comes from report.ts; nothing is sent anywhere to print it.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useId, useState } from "react";
import { Link, useParams, useSearchParams } from "react-router-dom";

import { api, type Finding, type RunDetail, type ShopSettings, type WorkLogBrief, type WorkLogEntry } from "../api";
import { ErrorNotice, Gone, Icon, Loading } from "../components/Bits";
import { Swap } from "../components/Motion";
import { formatDate, formatDateTime, today } from "../format";
import { bySeverity } from "../compare";
import { customerFinding, customerSummary, isTestResult, testDetails, testLines } from "../customerReport";
import { termsIn } from "../glossary";
import {
  checkCounts,
  inOrder,
  keyReadings,
  pcRows,
  reportChanges,
  reportGroups,
  testsRun,
} from "../report";
import "./ReportPage.css";

const SEVERITY_WORD: Record<string, string> = { critical: "Critical", warning: "Warning", info: "Note" };

function collected(run: RunDetail): string {
  return run.captured_at ? formatDateTime(run.captured_at) : `${formatDateTime(run.created_at)} (uploaded)`;
}

/** "Needs attention": each finding in the customer's words, with its
 *  severity as a word (the tag prints in black and white too). */
function NeedsItems({ findings }: { findings: Finding[] }) {
  return (
    <ul className="report-findings">
      {findings.map((finding) => {
        const plain = customerFinding(finding);
        return (
          <li key={finding.code + finding.title}>
            <div className="report-finding-title">
              <span className={`report-tag ${finding.severity}`}>{SEVERITY_WORD[finding.severity] ?? finding.severity}</span>{" "}
              <b>{plain.title}</b>
            </div>
            <div className="report-means">
              <span className="report-means-label">What this means for you:</span> {plain.means}
            </div>
          </li>
        );
      })}
    </ul>
  );
}

/** "Worth knowing": one short line each. */
function WorthItems({ findings }: { findings: Finding[] }) {
  return (
    <ul className="report-worth">
      {findings.map((finding) => {
        const plain = customerFinding(finding);
        return (
          <li key={finding.code + finding.title}>
            <b>{plain.title}.</b> {plain.means}
          </li>
        );
      })}
    </ul>
  );
}

const TEST_WORD: Record<string, string> = { true: "Normal", false: "Problem", null: "Measured" };

/** A field typed on the screen that prints as plain text. Left empty, it is
 *  not printed at all. */
function Field({
  label,
  value,
  onChange,
  multiline = false,
  maxLength,
  placeholder,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  multiline?: boolean;
  maxLength: number;
  placeholder?: string;
}) {
  const id = useId();
  const empty = value.trim() === "";
  return (
    <div className={`report-field${empty ? " report-empty" : ""}${multiline ? " report-field-wide" : ""}`}>
      <label className="report-label" htmlFor={id}>
        {label}
      </label>
      {multiline ? (
        <textarea
          id={id}
          className="no-print"
          rows={3}
          value={value}
          maxLength={maxLength}
          placeholder={placeholder}
          onChange={(event) => onChange(event.target.value)}
        />
      ) : (
        <input
          id={id}
          className="no-print"
          value={value}
          maxLength={maxLength}
          placeholder={placeholder}
          onChange={(event) => onChange(event.target.value)}
        />
      )}
      <div className="print-only report-typed">{value}</div>
    </div>
  );
}

interface Typed {
  customer: string;
  device: string;
  work: string;
  notes: string;
}

function ReportSheet({
  run,
  before,
  shop,
  simple,
  typed,
  setTyped,
  entry,
}: {
  run: RunDetail;
  before: RunDetail | null;
  shop: ShopSettings | null;
  simple: boolean;
  typed: Typed;
  setTyped: (typed: Typed) => void;
  entry: WorkLogEntry | null;
}) {
  const groups = reportGroups(run);
  const worth = groups.worthKnowing.filter((finding) => !isTestResult(finding));
  const lines = testLines(run);
  const details = testDetails(run);
  const tests = testsRun(run);
  const readings = keyReadings(run);
  const pc = pcRows(run);
  const changes = before ? reportChanges(before, run) : null;
  const summary = customerSummary(run, { before, work: typed.work, notes: typed.notes, simple });
  const set = (name: keyof Typed) => (value: string) => setTyped({ ...typed, [name]: value });
  const contact = shop?.contact.split("\n").filter((line) => line.trim() !== "") ?? [];
  // The technical words the customer reads above "Details", explained there.
  const shown = [...groups.needsFixing, ...worth].map(customerFinding);
  // A test's own note in Details already explains some of them (ms, MB/s).
  const explained = details.map((group) => group.note ?? "").join(" ").toLowerCase();
  const words = termsIn([...shown.flatMap((f) => [f.title, f.means]), ...lines.map((line) => line.text)]).filter(
    (word) => !explained.includes((word.term.split(" ")[0] ?? "").toLowerCase()),
  );

  return (
    <article className="report-sheet" aria-labelledby="report-title">
      <header className="report-head">
        {!simple && (
          <div className="report-shop">
            {shop?.name ? <div className="report-shop-name">{shop.name}</div> : null}
            {contact.map((line, i) => (
              // Lines can repeat (blank ones too); the list never reorders.
              <div key={i}>{line}</div>
            ))}
          </div>
        )}
        <div className="report-title-block">
          <h1 id="report-title">{simple ? "PC check result" : "Service report"}
            {before ? ": before and after" : ""}</h1>
          <div>Date: {formatDate(today())}</div>
          {!simple && entry?.reference ? <div>Job number: {entry.reference}</div> : null}
        </div>
      </header>

      {!simple && (
        <div className="report-block report-who">
          <Field label="Customer" value={typed.customer} onChange={set("customer")} maxLength={200} placeholder="Name, as the customer wants it" />
          <Field label="Device" value={typed.device} onChange={set("device")} maxLength={300} placeholder="e.g. HP Pavilion desktop" />
        </div>
      )}

      {!simple && (
        <section className="report-block report-edit no-print" aria-labelledby="report-work">
          <h2 id="report-work">Work done and notes</h2>
          <p className="report-hint">
            These print in the summary below. Left empty, &quot;What we recommend&quot; is written from the findings.
          </p>
          <Field label="Work done" value={typed.work} onChange={set("work")} multiline maxLength={20000} placeholder="e.g. Cleaned the dust out, replaced the thermal paste, updated the BIOS." />
          <Field label="Technician's notes" value={typed.notes} onChange={set("notes")} multiline maxLength={5000} placeholder="Anything the customer should know or do next." />
        </section>
      )}

      <section className={`report-block report-summary report-keep ${run.verdict}`} aria-labelledby="report-summary">
        <h2 id="report-summary">
          Summary: <span className="report-verdict-word">{summary.verdict}</span>
        </h2>
        <dl className="report-said">
          <div>
            <dt>What we found</dt>
            <dd>{summary.found}</dd>
          </div>
          <div>
            <dt>What we did</dt>
            <dd className="report-typed">{summary.did}</dd>
          </div>
          <div>
            <dt>What we recommend</dt>
            <dd className="report-typed">{summary.recommend}</dd>
          </div>
        </dl>
      </section>

      {(groups.needsFixing.length > 0 || lines.length === 0) && (
        <section className="report-block" aria-labelledby="report-needs">
          <h2 id="report-needs">Needs attention</h2>
          {groups.needsFixing.length > 0 ? (
            <NeedsItems findings={groups.needsFixing} />
          ) : (
            <p>Nothing in this check needs fixing.</p>
          )}
        </section>
      )}

      {lines.length > 0 && (
        <section className="report-block report-keep" aria-labelledby="report-tests">
          <h2 id="report-tests">Test results</h2>
          <ul className="report-tests">
            {lines.map((line) => (
              <li key={line.area}>
                <span className={`report-tag ${line.ok === false ? "warning" : line.ok ? "ok" : ""}`}>{TEST_WORD[String(line.ok)]}</span>{" "}
                {line.text}
              </li>
            ))}
          </ul>
        </section>
      )}

      {changes && before && (
        <section className="report-block" aria-labelledby="report-changes">
          <h2 id="report-changes">Before and after</h2>
          <ul className="report-list">
            <li>
              <b>No longer found:</b> {changes.fixed.length ? changes.fixed.map((f) => customerFinding(f).title).join("; ") : "none"}.
            </li>
            <li>
              <b>New in the second check:</b> {changes.added.length ? changes.added.map((f) => customerFinding(f).title).join("; ") : "none"}.
            </li>
            {changes.still.length > 0 && (
              <li>
                <b>Found both times:</b> {changes.still.map((f) => customerFinding(f).title).join("; ")}.
              </li>
            )}
            {changes.readings.map((line) => (
              <li key={line}>{line}</li>
            ))}
          </ul>
        </section>
      )}

      {worth.length > 0 && (
        <section className="report-block" aria-labelledby="report-worth">
          <h2 id="report-worth">Worth knowing</h2>
          <WorthItems findings={worth} />
        </section>
      )}

      <section className="report-block report-keep" aria-labelledby="report-pc">
        <div className={readings.length ? "report-two" : undefined}>
          <div>
            <h2 id="report-pc">The PC</h2>
            <dl className={`report-kv${readings.length ? "" : " report-kv-wide"}`}>
              {pc.map(([label, value]) => (
                <div key={label}>
                  <dt>{label}</dt>
                  <dd>{value}</dd>
                </div>
              ))}
            </dl>
          </div>
          {readings.length > 0 && (
            <div>
              <h2 id="report-readings">Key readings</h2>
              <dl className="report-kv report-readings">
                {readings.map((reading) => (
                  <div key={reading.label}>
                    <dt>{reading.label}</dt>
                    <dd>{reading.value}</dd>
                  </div>
                ))}
              </dl>
            </div>
          )}
        </div>
      </section>

      <section className="report-block report-details" aria-labelledby="report-details">
        <h2 id="report-details">Details</h2>
        <div className="report-details-grid">
          <div className="report-detail">
            <h3>The check</h3>
            <p>
              {before ? (
                <>
                  Before: checked {collected(before)}. After: checked {collected(run)}.
                </>
              ) : (
                <>Checked {collected(run)}.</>
              )}{" "}
              Result: {run.headline}. {checkCounts(run)}
            </p>
            {tests.length > 0 && (
              <ul className="report-list">
                {tests.map((test) => (
                  <li key={test}>{test}</li>
                ))}
              </ul>
            )}
          </div>
          {details.map((group) => (
            <div className="report-detail" key={group.title}>
              <h3>{group.title}</h3>
              <dl className="report-kv report-numbers">
                {group.rows.map(([label, value]) => (
                  <div key={label}>
                    <dt>{label}</dt>
                    <dd>{value}</dd>
                  </div>
                ))}
              </dl>
              {group.note ? <p className="report-note">{group.note}</p> : null}
            </div>
          ))}
          {run.findings.length > 0 && (
            <div className="report-detail">
              <h3>As the check reported it</h3>
              <ul className="report-list">
                {bySeverity(run.findings).map((finding) => (
                  <li key={finding.code + finding.title}>
                    {SEVERITY_WORD[finding.severity] ?? finding.severity}: {finding.title}
                  </li>
                ))}
              </ul>
            </div>
          )}
          {words.length > 0 && (
            <div className="report-detail">
              <h3>Words used above</h3>
              <dl className="report-words">
                {words.map((word) => (
                  <div key={word.term}>
                    <dt>{word.term}</dt>
                    <dd>{word.meaning}</dd>
                  </div>
                ))}
              </dl>
            </div>
          )}
        </div>
        {groups.fine.length > 0 && (
          <div className="report-detail">
            <h3>Checked and fine ({groups.fine.length})</h3>
            <ul className="report-fine">
              {groups.fine.map((title) => (
                <li key={title}>{title}</li>
              ))}
            </ul>
          </div>
        )}
      </section>

      <footer className="report-foot">
        {!simple && shop?.footer ? (
          shop.footer.split("\n").map((line, i) => <div key={i}>{line}</div>)
        ) : null}
        <div className="report-muted">
          Made with PC Doctor from the PC&apos;s own check, rules {run.rules_version}.
          {simple ? "" : " Findings are what the check measured; they are not a guarantee."}
        </div>
      </footer>
    </article>
  );
}

/** The master's controls: which work-log entry the report is saved with. */
function SaveBar({
  run,
  entries,
  entryId,
  setEntryId,
  typed,
  categories,
  onSaved,
}: {
  run: RunDetail;
  entries: WorkLogBrief[];
  entryId: number | null;
  setEntryId: (id: number | null) => void;
  typed: Typed;
  categories: Record<string, string>;
  onSaved: (entry: WorkLogEntry) => void;
}) {
  const client = useQueryClient();
  const fields = { customer: typed.customer, device: typed.device, fix: typed.work, customer_note: typed.notes };
  const save = useMutation({
    mutationFn: async () => {
      if (entryId !== null) return api.saveReport(entryId, fields);
      const top = run.findings[0];
      const created = await api.createEntry({
        title: (run.label || run.headline || "PC check").slice(0, 200),
        occurred_on: null,
        status: "open",
        category: top && top.category in categories ? top.category : "other",
        device_type: "other",
        device: "",
        symptoms: "",
        steps: "",
        root_cause: "",
        fix: "",
        components: [],
        error_codes: [],
        reference: "",
        minutes_spent: null,
        run_id: run.id,
      });
      return api.saveReport(created.id, fields);
    },
    onSuccess: (entry) => {
      client.setQueryData(["entry", entry.id], entry);
      void client.invalidateQueries({ queryKey: ["worklog"] });
      void client.invalidateQueries({ queryKey: ["run"] });
      onSaved(entry);
    },
  });
  return (
    <div className="report-save no-print">
      {entries.length > 0 ? (
        <label className="field">
          Save with the work-log entry
          <select
            value={entryId ?? ""}
            onChange={(event) => setEntryId(event.target.value ? Number(event.target.value) : null)}
          >
            {entries.map((entry) => (
              <option key={entry.id} value={entry.id}>
                {entry.title} ({formatDate(entry.occurred_on)})
              </option>
            ))}
            <option value="">A new entry</option>
          </select>
        </label>
      ) : (
        <p className="muted small prose">
          No work-log entry is linked to this run yet. Saving makes one, linked to the run.
        </p>
      )}
      <div className="row">
        <button className="btn" onClick={() => save.mutate()} disabled={save.isPending}>
          <Swap>{save.isPending ? "Saving..." : entryId === null ? "Save as a new work-log entry" : "Save with the entry"}</Swap>
        </button>
        {save.isSuccess && (
          <span className="muted small" role="status">
            Saved. <Link to={`/worklog/${save.data.id}`}>Open the entry</Link>
          </span>
        )}
      </div>
      <p className="muted small prose">
        The customer&apos;s name is kept only in this dashboard&apos;s database, with the entry. It is left out of the
        work-log export, the search and similar jobs, and never sent to the AI helper. The work done is saved as the
        entry&apos;s fix.
      </p>
      <ErrorNotice error={save.error} />
    </div>
  );
}

function blankTyped(): Typed {
  return { customer: "", device: "", work: "", notes: "" };
}

function typedFrom(entry: WorkLogEntry | null): Typed {
  if (!entry) return blankTyped();
  return { customer: entry.customer ?? "", device: entry.device, work: entry.fix, notes: entry.customer_note ?? "" };
}

/** The master's report, with everything editable. Keyed by the entry, so
 *  picking another entry starts from what that entry holds. */
function MasterReport({
  run,
  before,
  entries,
  entryId,
  setEntryId,
  entry,
  back,
}: {
  run: RunDetail;
  before: RunDetail | null;
  entries: WorkLogBrief[];
  entryId: number | null;
  setEntryId: (id: number | null) => void;
  entry: WorkLogEntry | null;
  back: { to: string; label: string };
}) {
  const shop = useQuery({ queryKey: ["shop"], queryFn: api.shopSettings });
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const [typed, setTyped] = useState<Typed>(() => typedFrom(entry));
  const [saved, setSaved] = useState<WorkLogEntry | null>(null);
  const linked = saved ?? entry;
  return (
    <div className="report-page stack-16">
      <div className="page-head no-print">
        <div>
          <Link to={back.to} className="crumb">
            <span className="arrow" aria-hidden="true">&larr;</span> {back.label}
          </Link>
          <p className="sub">
            Type the customer&apos;s details and the work done on the sheet, then print it or save it as a PDF from
            the print window.
          </p>
        </div>
        <div className="row">
          <button className="btn primary" onClick={() => window.print()}>
            Print or save as PDF
          </button>
        </div>
      </div>
      {shop.data && !shop.data.name && (
        <div className="notice no-print">
          <Icon name="info" />
          <span className="grow">
            The shop&apos;s name and contact details are not set. Add them once on the{" "}
            <Link to="/account">Account page</Link> and every report shows them.
          </span>
        </div>
      )}
      <ErrorNotice error={shop.error} />
      <SaveBar
        run={run}
        entries={entries}
        entryId={saved ? saved.id : entryId}
        setEntryId={(id) => {
          setSaved(null);
          setEntryId(id);
        }}
        typed={typed}
        categories={meta.data?.categories ?? {}}
        onSaved={setSaved}
      />
      <ReportSheet run={run} before={before} shop={shop.data ?? null} simple={false} typed={typed} setTyped={setTyped} entry={linked} />
    </div>
  );
}

function SimpleReport({ run, before, back }: { run: RunDetail; before: RunDetail | null; back: { to: string; label: string } }) {
  return (
    <div className="report-page stack-16">
      <div className="page-head no-print">
        <div>
          <Link to={back.to} className="crumb">
            <span className="arrow" aria-hidden="true">&larr;</span> {back.label}
          </Link>
          <p className="sub">The result on one sheet, without the charts. Print it or save it as a PDF.</p>
        </div>
        <div className="row">
          <button className="btn primary" onClick={() => window.print()}>
            Print this result
          </button>
        </div>
      </div>
      <ReportSheet run={run} before={before} shop={null} simple typed={blankTyped()} setTyped={() => undefined} entry={null} />
    </div>
  );
}

/** Picks the entry, loads it, and shows the master's report once it is in. */
function MasterLoader({ run, before, back }: { run: RunDetail; before: RunDetail | null; back: { to: string; label: string } }) {
  const [params] = useSearchParams();
  const entries = [...run.work_log, ...(before?.work_log ?? []).filter((e) => !run.work_log.some((r) => r.id === e.id))];
  const asked = Number(params.get("entry"));
  const first = Number.isInteger(asked) && asked > 0 ? asked : (entries[0]?.id ?? null);
  const [entryId, setEntryId] = useState<number | null>(first);
  const entry = useQuery({
    queryKey: ["entry", entryId],
    queryFn: () => api.entry(entryId!),
    enabled: entryId !== null,
  });
  if (entryId !== null && entry.isLoading) return <Loading what="Loading the work-log entry" />;
  const known = entry.data && !entries.some((e) => e.id === entry.data.id) ? [entry.data, ...entries] : entries;
  return (
    <>
      {entry.error && <ErrorNotice error={entry.error} />}
      <MasterReport
        key={entryId ?? "new"}
        run={run}
        before={before}
        entries={known}
        entryId={entry.data ? entryId : null}
        setEntryId={setEntryId}
        entry={entry.data ?? null}
        back={back}
      />
    </>
  );
}

/** /runs/:id/report (master) and /r/:key/report (anyone with the link). */
export function ReportPage({ shared = false }: { shared?: boolean }) {
  const { id = "", key = "" } = useParams();
  const run = useQuery({
    queryKey: shared ? ["shared", key] : ["run", id],
    queryFn: () => (shared ? api.sharedRun(key) : api.run(id)),
  });
  if (run.isLoading) return <Loading what="Loading the report" />;
  if (run.error || !run.data) {
    return shared ? (
      <Gone title="This link does not open a result" text="It may have been deleted, or the address is wrong." back="/" backLabel="Check a PC" />
    ) : (
      <Gone title="Run not found" text="It may have been deleted, or the address is wrong." back="/" backLabel="All runs" />
    );
  }
  if (shared) return <SimpleReport run={run.data} before={null} back={{ to: `/r/${encodeURIComponent(key)}`, label: "Back to the result" }} />;
  return <MasterLoader run={run.data} before={null} back={{ to: `/runs/${run.data.id}`, label: "Back to the run" }} />;
}

/** /compare/report?a=&b= (master) or ?ka=&kb= (two private links): the
 *  later check is the report, with what changed since the earlier one. */
export function CompareReportPage() {
  const [params] = useSearchParams();
  const shared = params.has("ka") || params.has("kb");
  const a = (shared ? params.get("ka") : params.get("a")) ?? "";
  const b = (shared ? params.get("kb") : params.get("b")) ?? "";
  const load = (ref: string) => (shared ? api.sharedRun(ref) : api.run(ref));
  const runA = useQuery({ queryKey: [shared ? "shared" : "run", a], queryFn: () => load(a), enabled: Boolean(a) });
  const runB = useQuery({ queryKey: [shared ? "shared" : "run", b], queryFn: () => load(b), enabled: Boolean(b) });
  const auth = useQuery({ queryKey: ["auth"], queryFn: api.authStatus });
  const master = auth.data?.role === "master" && !shared;
  const back = { to: `/compare?${params.toString()}`.replace(/&?entry=[^&]*/, ""), label: "Back to the comparison" };
  if (!a || !b) return <Gone title="Two checks are needed" text="Open a before-and-after comparison first." back="/compare" backLabel="Before and after" />;
  if (runA.isLoading || runB.isLoading || auth.isLoading) return <Loading what="Loading the two checks" />;
  if (!runA.data || !runB.data) return <ErrorNotice error={runA.error ?? runB.error ?? "One of the two checks was not found."} />;
  const [before, after] = inOrder(runA.data, runB.data);
  return master ? (
    <MasterLoader run={after} before={before} back={back} />
  ) : (
    <SimpleReport run={after} before={before} back={back} />
  );
}
