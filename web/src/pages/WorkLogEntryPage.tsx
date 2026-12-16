import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link, useNavigate, useParams } from "react-router-dom";

import { api } from "../api";
import { DEFAULT_STAGES } from "../board";
import { Chips, ErrorNotice, Icon, Loading, SimilarCases, StatusBadge } from "../components/Bits";
import { formatDate, formatMinutes } from "../format";
import { deleteLater } from "../components/Undo";

function TextSection({ title, text }: { title: string; text: string }) {
  if (!text) return null;
  return (
    <div className="entry-section">
      <h2>{title}</h2>
      <p className="entry-text">{text}</p>
    </div>
  );
}

export function WorkLogEntryPage() {
  const { id = "" } = useParams();
  const entryId = Number(id);
  const navigate = useNavigate();
  const client = useQueryClient();
  const entry = useQuery({ queryKey: ["entry", entryId], queryFn: () => api.entry(entryId) });
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const data = entry.data;
  const move = useMutation({
    mutationFn: (stage: string) => api.moveStage(entryId, stage),
    onSuccess: (saved) => {
      client.setQueryData(["entry", entryId], saved);
      void client.invalidateQueries({ queryKey: ["board"] });
      void client.invalidateQueries({ queryKey: ["worklog"] });
    },
  });
  const similar = useQuery({
    queryKey: ["similar-to", entryId],
    enabled: Boolean(data),
    queryFn: () =>
      api.similar({
        text: `${data!.title} ${data!.symptoms}`,
        codes: data!.error_codes,
        category: data!.category,
        parts: data!.components,
        exclude_id: entryId,
        limit: 4,
      }),
  });
  // Delete with undo: back to the work log at once, sent to the server
  // after the undo time unless undone (components/Undo.tsx).
  const remove = (title: string) => {
    deleteLater({
      key: `entry:${entryId}`,
      text: `Deleted "${title}"`,
      commit: async (keepalive) => {
        await api.deleteEntry(entryId, keepalive ? { keepalive } : undefined);
        const gone = (key: readonly unknown[]) =>
          key[1] === entryId && ["entry", "similar-to"].includes(String(key[0]));
        client.removeQueries({ predicate: (query) => gone(query.queryKey) });
        await client.invalidateQueries({ predicate: (query) => !gone(query.queryKey) });
      },
      restore: () => void client.invalidateQueries({ queryKey: ["worklog"] }),
    });
    navigate("/worklog");
  };


  if (entry.isLoading) return <Loading what="Loading the entry" />;
  if (entry.error || !data)
    return (
      <div className="stack-12">
        <ErrorNotice error={entry.error ?? "This entry is not in the work log. It may have been deleted."} />
        <p>
          <Link to="/worklog">Back to the work log</Link>
        </p>
      </div>
    );

  const hasText = Boolean(data.symptoms || data.steps || data.root_cause || data.fix || data.customer_note);

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <Link to="/worklog" className="crumb">
            <span className="arrow" aria-hidden="true">&larr;</span> Work log
          </Link>
          <h1>{data.title}</h1>
          <p className="sub">
            {formatDate(data.occurred_on)}
            {data.is_demo ? " · demo data" : ""}
          </p>
        </div>
        <div className="row">
          <StatusBadge status={data.status} />
          <Link className="btn" to={`/worklog/${data.id}/tag`}>
            Check-in slip
          </Link>
          {data.run_id && (
            <Link className="btn" to={`/runs/${data.run_id}/report?entry=${data.id}`}>
              Service report
            </Link>
          )}
          <Link className="btn primary" to={`/worklog/${data.id}/edit`}>
            Edit
          </Link>
          <button
            className="btn danger"
            onClick={() => remove(data.title)}
          >
            Delete
          </button>
        </div>
      </div>

      <ErrorNotice error={move.error} />
      {data.privacy_warnings.length > 0 && (
        <div className="notice warn">
          <Icon name="warning" />
          <span className="grow">
            <b>Check for customer data.</b> {data.privacy_warnings.join(" ")} The work log is for the
            machine and the fix - never who owns it.
          </span>
        </div>
      )}

      <div className="two-col">
        <div className="stack-24">
          <dl className="kv">
            {data.stage && (
              <>
                <dt>
                  <label htmlFor="entry-stage">Stage</label>
                </dt>
                <dd>
                  <select
                    id="entry-stage"
                    className="w-auto"
                    value={data.stage}
                    disabled={move.isPending}
                    onChange={(event) => move.mutate(event.target.value)}
                  >
                    {Object.entries(meta.data?.stages ?? DEFAULT_STAGES).map(([key, name]) => (
                      <option key={key} value={key}>
                        {name}
                      </option>
                    ))}
                  </select>{" "}
                  <Link to="/board" className="small">
                    Job board
                  </Link>
                </dd>
              </>
            )}
            <dt>Kind of fault</dt>
            <dd>{meta.data?.categories[data.category] ?? data.category}</dd>
            <dt>Machine</dt>
            <dd>{meta.data?.device_types[data.device_type] ?? data.device_type}</dd>
            {data.device && (
              <>
                <dt>Build</dt>
                <dd>{data.device}</dd>
              </>
            )}
            {data.error_codes.length > 0 && (
              <>
                <dt>Error codes</dt>
                <dd>
                  <Chips items={data.error_codes} code />
                </dd>
              </>
            )}
            {data.components.length > 0 && (
              <>
                <dt>Parts involved</dt>
                <dd>{data.components.join(", ")}</dd>
              </>
            )}
            {data.minutes_spent ? (
              <>
                <dt>Time spent</dt>
                <dd>{formatMinutes(data.minutes_spent)}</dd>
              </>
            ) : null}
            {data.reference && (
              <>
                <dt>Job number</dt>
                <dd className="mono">{data.reference}</dd>
              </>
            )}
            {data.customer && (
              <>
                <dt>Customer</dt>
                <dd>{data.customer}</dd>
              </>
            )}
            {data.run_id && (
              <>
                <dt>Diagnosed from</dt>
                <dd>
                  <Link to={`/runs/${data.run_id}`}>{data.run_label || "PC Doctor run"}</Link>
                </dd>
              </>
            )}
          </dl>

          {hasText ? (
            <div className="stack">
              <TextSection title="Symptoms" text={data.symptoms} />
              <TextSection title="What I checked" text={data.steps} />
              <TextSection title="Root cause" text={data.root_cause} />
              <TextSection title="Fix" text={data.fix} />
              <TextSection title="Notes for the customer" text={data.customer_note ?? ""} />
            </div>
          ) : (
            <p className="muted">No symptoms, checks or fix yet. Edit this entry to add what you found.</p>
          )}
        </div>

        <section className="section">
          <div className="section-title">
            <h2>Similar jobs</h2>
          </div>
          <SimilarCases
            cases={similar.data ?? []}
            empty="No similar jobs in the log yet. They appear here once you log jobs with matching symptoms, codes or parts."
          />
        </section>
      </div>
    </div>
  );
}
