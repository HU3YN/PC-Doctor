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
import {
  checkCounts,
  firstSentence,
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

function FindingItems({ findings }: { findings: Finding[] }) {
  return (
    <ul className="report-findings">
      {findings.map((finding) => (
        <li key={finding.code + finding.title}>
          <div className="report-finding-title">
            <span className={`report-tag ${finding.severity}`}>{SEVERITY_WORD[finding.severity] ?? finding.severity}</span>{" "}
            <b>{finding.title}</b>
          </div>
          <div className="report-means">
            <span className="report-means-label">What this means for you:</span> {firstSentence(finding.summary)}
          </div>
        </li>
      ))}
    </ul>
  );
}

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
  const tests = testsRun(run);
  const readings = keyReadings(run);
  const pc = pcRows(run);
  const changes = before ? reportChanges(before, run) : null;
  const set = (name: keyof Typed) => (value: string) => setTyped({ ...typed, [name]: value });
  const contact = shop?.contact.split("\n").filter((line) => line.trim() !== "") ?? [];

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

      <section className="report-block" aria-labelledby="report-pc">
        <h2 id="report-pc">The PC</h2>
        <div className="report-two">
          <dl className="report-kv">
            {pc.map(([label, value]) => (
              <div key={label}>
                <dt>{label}</dt>
                <dd>{value}</dd>
              </div>
            ))}
          </dl>
          <div className="report-summary">
            <div className={`report-verdict ${run.verdict}`}>
              <span className="report-verdict-word">
                {run.verdict === "critical" ? "Needs attention" : run.verdict === "warning" ? "Worth a look" : "No faults found"}
              </span>
              <span>{run.headline}</span>
            </div>
            <div className="report-muted">
              {before ? (
                <>
                  Before: checked {collected(before)}. After: checked {collected(run)}.
                </>
              ) : (
                <>Checked {collected(run)}.</>
              )}
            </div>
          </div>
        </div>
      </section>

      {!simple && (
        <section
          className={`report-block report-keep${typed.work.trim() || typed.notes.trim() ? "" : " report-empty"}`}
          aria-labelledby="report-work"
        >
          <h2 id="report-work">Work done and notes</h2>
          <Field label="Work done" value={typed.work} onChange={set("work")} multiline maxLength={20000} placeholder="e.g. Cleaned the dust out, replaced the thermal paste, updated the BIOS." />
          <Field label="Technician's notes" value={typed.notes} onChange={set("notes")} multiline maxLength={5000} placeholder="Anything the customer should know or do next." />
        </section>
      )}

      <section className="report-block" aria-labelledby="report-checked">
        <h2 id="report-checked">What was checked</h2>
        {tests.length > 0 && (
          <ul className="report-list">
            {tests.map((test) => (
              <li key={test}>{test}</li>
            ))}
          </ul>
        )}
        <p>{checkCounts(run)}</p>
      </section>

      {changes && before && (
        <section className="report-block" aria-labelledby="report-changes">
          <h2 id="report-changes">Before and after</h2>
          <ul className="report-list">
            <li>
              <b>No longer found:</b> {changes.fixed.length ? changes.fixed.map((f) => f.title).join("; ") : "none"}.
            </li>
            <li>
              <b>New in the second check:</b> {changes.added.length ? changes.added.map((f) => f.title).join("; ") : "none"}.
            </li>
            {changes.still.length > 0 && (
              <li>
                <b>Found both times:</b> {changes.still.map((f) => f.title).join("; ")}.
              </li>
            )}
            {changes.readings.map((line) => (
              <li key={line}>{line}</li>
            ))}
          </ul>
        </section>
      )}

      <section className="report-block" aria-labelledby="report-needs">
        <h2 id="report-needs">Needs fixing</h2>
        {groups.needsFixing.length > 0 ? (
          <FindingItems findings={groups.needsFixing} />
        ) : (
          <p>Nothing in this check needs fixing.</p>
        )}
      </section>

      {groups.worthKnowing.length > 0 && (
        <section className="report-block" aria-labelledby="report-worth">
          <h2 id="report-worth">Worth knowing</h2>
          <FindingItems findings={groups.worthKnowing} />
        </section>
      )}

      {groups.fine.length > 0 && (
        <section className="report-block" aria-labelledby="report-fine">
          <h2 id="report-fine">Checked and fine</h2>
          <ul className="report-fine">
            {groups.fine.map((title) => (
              <li key={title}>{title}</li>
            ))}
          </ul>
        </section>
      )}

      {readings.length > 0 && (
        <section className="report-block report-keep" aria-labelledby="report-readings">
          <h2 id="report-readings">Key readings</h2>
          <dl className="report-kv report-readings">
            {readings.map((reading) => (
              <div key={reading.label}>
                <dt>{reading.label}</dt>
                <dd>{reading.value}</dd>
              </div>
            ))}
          </dl>
        </section>
      )}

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
