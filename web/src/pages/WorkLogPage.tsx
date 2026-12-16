import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useRef, useState } from "react";
import { Link, useNavigate } from "react-router-dom";

import { api } from "../api";
import { Chips, ErrorNotice, Icon, Loading, StatusBadge, TableWrap } from "../components/Bits";
import { formatDate, formatMinutes } from "../format";
import { useDebounced } from "../useDebounced";
import { Swap } from "../components/Motion";
import { useHidden } from "../components/Undo";

export function WorkLogPage() {
  const navigate = useNavigate();
  const client = useQueryClient();
  const [q, setQ] = useState("");
  const [category, setCategory] = useState("");
  const [status, setStatus] = useState("");
  const search = useDebounced(q, 250);
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const filters = { q: search, category, status };
  const log = useQuery({
    queryKey: ["worklog", filters],
    queryFn: () => api.workLog(filters),
    placeholderData: (previous) => previous,
  });
  const file = useRef<HTMLInputElement>(null);
  const importer = useMutation({
    mutationFn: async (chosen: File) => api.importWorkLog(JSON.parse(await chosen.text())),
    onSuccess: () => client.invalidateQueries(),
  });

  const hidden = useHidden(); // deleted, waiting out the undo time
  const items = (log.data?.items ?? []).filter((entry) => !hidden.has(`entry:${entry.id}`));
  const total = (log.data?.total ?? 0) - ((log.data?.items.length ?? 0) - items.length);
  const filtered = Boolean(search || category || status);
  const minutes = items.reduce((sum, entry) => sum + (entry.minutes_spent ?? 0), 0);

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Work log</h1>
          <p className="sub">
            Past jobs with the cause and the fix. Search it before the next similar job.
          </p>
        </div>
        <div className="row">
          <Link className="btn quiet" to="/board">
            Job board
          </Link>
          <a className="btn quiet" href="/api/worklog/export?format=md" download>
            Export notes (.md)
          </a>
          <a className="btn quiet" href="/api/worklog/export?format=csv" download>
            Export CSV
          </a>
          <a className="btn quiet" href="/api/worklog/export?format=json" download="pcdoctor-worklog.json">
            Back up (.json)
          </a>
          <button className="btn quiet" onClick={() => file.current?.click()} disabled={importer.isPending}>
            <Swap>{importer.isPending ? "Restoring..." : "Restore a backup"}</Swap>
          </button>
          <input
            ref={file}
            type="file"
            accept=".json"
            hidden
            onChange={(event) => {
              const chosen = event.target.files?.[0];
              if (chosen) importer.mutate(chosen);
              event.target.value = "";
            }}
          />
        </div>
      </div>

      <div className="stack-12">
        <div className="row">
          <input
            className="search"
            type="search"
            placeholder="Symptom, part, stop code or fix"
            aria-label="Search the work log"
            value={q}
            onChange={(event) => setQ(event.target.value)}
          />
          <select aria-label="Kind of fault" value={category} onChange={(event) => setCategory(event.target.value)} className="w-auto">
            <option value="">All kinds of fault</option>
            {Object.entries(meta.data?.categories ?? {}).map(([key, name]) => (
              <option key={key} value={key}>
                {name}
              </option>
            ))}
          </select>
          <select aria-label="Status" value={status} onChange={(event) => setStatus(event.target.value)} className="w-auto">
            <option value="">Any status</option>
            <option value="open">Open</option>
            <option value="fixed">Fixed</option>
            <option value="not_fixed">Not fixed</option>
          </select>
          {log.data && (
            <span className="muted small">
              {total} {total === 1 ? "entry" : "entries"}
              {minutes > 0 ? ` · ${formatMinutes(minutes)} logged` : ""}
            </span>
          )}
        </div>

        <ErrorNotice error={log.error ?? importer.error} />
        {importer.isSuccess && (
          <div className="notice good" role="status">
            <Icon name="ok" />
            <span className="grow">
              Restored {importer.data.imported} entries
              {importer.data.skipped > 0 ? `; ${importer.data.skipped} were already in the log` : ""}.
            </span>
          </div>
        )}
        {log.isLoading && <Loading what="Loading the work log" />}

        {log.isSuccess && items.length === 0 && (
          <div className="empty">
            {filtered ? (
              <>
                <h2>No entries match</h2>
                <p>Try fewer words, or set the filters back to all kinds and any status.</p>
              </>
            ) : (
              <>
                <h2>Your work log is empty</h2>
                <p>
                  Log a job in under a minute: a title is enough to start, and you can add the cause and
                  the fix when you know them.
                </p>
                <p className="mt-16">
                  <Link className="btn primary" to="/worklog/new">
                    + Log a job
                  </Link>
                </p>
              </>
            )}
          </div>
        )}

        {items.length > 0 && (
          <TableWrap label="Work log" className="card flush">
            <table>
              <thead>
                <tr>
                  <th className="status">Status</th>
                  <th>Job</th>
                  <th className="desk-only">Kind of fault</th>
                  <th className="num desk-only">Date</th>
                </tr>
              </thead>
              <tbody>
                {items.map((entry) => (
                  <tr key={entry.id} className="clickable" onClick={() => navigate(`/worklog/${entry.id}`)}>
                    <td className="status">
                      <StatusBadge status={entry.status} />
                    </td>
                    <td>
                      <Link
                        className="row-title"
                        to={`/worklog/${entry.id}`}
                        onClick={(event) => event.stopPropagation()}
                      >
                        {entry.title}
                      </Link>
                      {(entry.device || entry.is_demo) && (
                        <div className="cell-sub">
                          {[entry.device, entry.is_demo ? "Demo" : ""].filter(Boolean).join(" · ")}
                        </div>
                      )}
                      {/* Phones: the kind and date columns fold into one line here. */}
                      <div className="cell-sub phone-only">
                        {[meta.data?.categories[entry.category] ?? entry.category, formatDate(entry.occurred_on)]
                          .filter(Boolean)
                          .join(" · ")}
                      </div>
                      {(entry.fix || entry.root_cause) && (
                        <div className="small prose mt-4">
                          {entry.fix ? `Fix: ${entry.fix}` : `Cause: ${entry.root_cause}`}
                        </div>
                      )}
                      {entry.error_codes.length > 0 && (
                        <div className="mt-4">
                          <Chips items={entry.error_codes} code />
                        </div>
                      )}
                    </td>
                    <td className="small desk-only">{meta.data?.categories[entry.category] ?? entry.category}</td>
                    <td className="num small desk-only">{formatDate(entry.occurred_on)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
        )}
      </div>
    </div>
  );
}
