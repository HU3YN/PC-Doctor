// The check-in slip and claim tag for a job: one printed sheet. The top is
// the slip the customer signs at the counter (job number, date in, the
// machine, what is wrong, the shop's details); the strip below the cut line
// is the tag that stays on the machine. Same print styles as the service
// report (ReportPage.css). The customer's name is printed only when it was
// saved with a service report; otherwise there is a line to write it on.
// Nothing is sent anywhere to print it.
import { useQuery } from "@tanstack/react-query";
import { Link, useParams } from "react-router-dom";

import { api, type ShopSettings, type WorkLogEntry } from "../api";
import { DEFAULT_STAGES, jobNumber } from "../board";
import { ErrorNotice, Gone, Icon, Loading } from "../components/Bits";
import { formatDate } from "../format";
import "./ReportPage.css";

function WriteIn({ label, value, lines = 1 }: { label: string; value?: string; lines?: number }) {
  return (
    <div className="report-field">
      {label && <span className="report-label">{label}</span>}
      {value ? (
        <div className="report-typed">{value}</div>
      ) : (
        Array.from({ length: lines }, (_, i) => <div key={i} className="tag-line" aria-hidden="true" />)
      )}
    </div>
  );
}

export function TagSheet({
  entry,
  shop,
  deviceType,
}: {
  entry: WorkLogEntry;
  shop: ShopSettings | null;
  deviceType: string;
}) {
  const number = jobNumber(entry);
  const contact = shop?.contact.split("\n").filter((line) => line.trim() !== "") ?? [];
  const machine = [deviceType, entry.device].filter(Boolean).join(": ");
  return (
    <article className="report-sheet tag-sheet" aria-labelledby="tag-title">
      <header className="report-head">
        <div className="report-shop">
          {shop?.name ? <div className="report-shop-name">{shop.name}</div> : null}
          {contact.map((line, i) => (
            <div key={i}>{line}</div>
          ))}
        </div>
        <div className="report-title-block">
          <h1 id="tag-title">Check-in slip</h1>
          <div className="tag-number mono">{number}</div>
          <div>Date in: {formatDate(entry.occurred_on)}</div>
        </div>
      </header>

      <section className="report-block report-keep">
        <dl className="report-kv">
          <div>
            <dt>Job</dt>
            <dd>{entry.title}</dd>
          </div>
          <div>
            <dt>Machine</dt>
            <dd>{machine || "-"}</dd>
          </div>
        </dl>
      </section>

      <section className="report-block report-keep" aria-labelledby="tag-symptoms">
        <h2 id="tag-symptoms">What is wrong</h2>
        {entry.symptoms ? <p className="report-typed">{entry.symptoms}</p> : <WriteIn label="" lines={3} />}
      </section>

      <section className="report-block report-keep">
        <div className="report-who">
          <WriteIn label="Left with the machine (charger, cables, bag)" lines={2} />
          <WriteIn label="Condition (marks, cracks, missing keys)" lines={2} />
        </div>
      </section>

      <section className="report-block report-keep">
        <div className="report-who">
          <WriteIn label="Customer" value={entry.customer} />
          <WriteIn label="Phone or email to reach you" />
        </div>
        <p className="report-muted">
          Back up anything you cannot lose before handing the machine in. Bring this slip, or quote the job number,
          to collect it.
        </p>
        <div className="report-who tag-sign">
          <WriteIn label="Customer signature" />
          <WriteIn label="Date" />
        </div>
      </section>

      {shop?.footer ? <footer className="report-foot report-typed">{shop.footer}</footer> : null}

      <div className="tag-cut" aria-label="Claim tag: cut along this line and keep it on the machine">
        <div className="tag-stub">
          <div>
            <div className="report-label">Claim tag</div>
            <div className="tag-number mono">{number}</div>
          </div>
          <dl className="report-kv">
            <div>
              <dt>Date in</dt>
              <dd>{formatDate(entry.occurred_on)}</dd>
            </div>
            <div>
              <dt>Machine</dt>
              <dd>{machine || "-"}</dd>
            </div>
            <div>
              <dt>Job</dt>
              <dd>{entry.title}</dd>
            </div>
          </dl>
        </div>
      </div>
    </article>
  );
}

/** /worklog/:id/tag (master only). */
export function ClaimTagPage() {
  const { id = "" } = useParams();
  const entryId = Number(id);
  const entry = useQuery({ queryKey: ["entry", entryId], queryFn: () => api.entry(entryId) });
  const shop = useQuery({ queryKey: ["shop"], queryFn: api.shopSettings });
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  if (entry.isLoading) return <Loading what="Loading the job" />;
  if (entry.error || !entry.data)
    return (
      <Gone
        title="Job not found"
        text="This entry is not in the work log. It may have been deleted."
        back="/board"
        backLabel="Job board"
      />
    );
  const data = entry.data;
  const stages = meta.data?.stages ?? DEFAULT_STAGES;
  return (
    <div className="report-page stack-16">
      <div className="page-head no-print">
        <div>
          <Link to={`/worklog/${data.id}`} className="crumb">
            <span className="arrow" aria-hidden="true">&larr;</span> Back to the entry
          </Link>
          <p className="sub">
            Print it, have the customer sign the top, and cut off the claim tag for the machine.
            {data.stage ? ` Now: ${stages[data.stage] ?? data.stage}.` : ""}
          </p>
        </div>
        <div className="row">
          <button className="btn primary" onClick={() => window.print()}>
            Print the slip
          </button>
        </div>
      </div>
      {shop.data && !shop.data.name && (
        <div className="notice no-print">
          <Icon name="info" />
          <span className="grow">
            The shop&apos;s name and contact details are not set. Add them once on the{" "}
            <Link to="/account">Account page</Link> and every slip shows them.
          </span>
        </div>
      )}
      <ErrorNotice error={shop.error} />
      <TagSheet
        entry={data}
        shop={shop.data ?? null}
        deviceType={meta.data?.device_types[data.device_type] ?? ""}
      />
    </div>
  );
}
