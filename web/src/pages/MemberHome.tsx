// What a member sees: their own runs, and nothing of anyone else's.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link } from "react-router-dom";

import { api } from "../api";
import { ErrorNotice, Loading, SeverityBadge, TableWrap } from "../components/Bits";
import { UploadZone } from "../components/UploadZone";
import { formatDateTime } from "../format";

export function MemberHome() {
  const client = useQueryClient();
  const runs = useQuery({ queryKey: ["my-runs"], queryFn: api.myRuns });
  const remove = useMutation({
    mutationFn: (id: string) => api.deleteMyRun(id),
    onSuccess: () => client.invalidateQueries({ queryKey: ["my-runs"] }),
  });
  const items = runs.data?.items ?? [];
  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>My runs</h1>
          <p className="sub">The PCs you have checked. Only you and the technician can see them.</p>
        </div>
      </div>
      <UploadZone />
      <ErrorNotice error={runs.error ?? remove.error} />
      {runs.isLoading && <Loading what="Loading your runs" />}
      {runs.isSuccess && items.length === 0 && (
        <div className="empty">
          <h2>No runs yet</h2>
          <ol className="steps">
            <li>
              <a href="/api/collector.zip" download>
                Download the collector (.zip)
              </a>{" "}
              and unpack it on the PC you are checking.
            </li>
            <li>
              Double-click <code>PCDoctor.cmd</code> and choose a quick check or a 5-minute capture.
            </li>
            <li>
              Drop the <code>.zip</code> it saves in its <code>runs</code> folder above.
            </li>
          </ol>
        </div>
      )}
      {items.length > 0 && (
        <TableWrap label="My runs" className="card flush">
          <table>
            <thead>
              <tr>
                <th className="status">Result</th>
                <th>Diagnosis</th>
                <th>PC</th>
                <th>Uploaded</th>
                <th>
                <span className="sr-only">Action</span>
              </th>
              </tr>
            </thead>
            <tbody>
              {items.map((run) => (
                <tr key={run.id}>
                  <td className="status">
                    <SeverityBadge level={run.verdict} />
                  </td>
                  <td>
                    <Link className="row-title" to={`/runs/${run.id}`}>
                      {run.headline}
                    </Link>
                    {run.label && <div className="cell-sub">{run.label}</div>}
                  </td>
                  <td>{[run.cpu, run.gpu].filter(Boolean).join(" · ") || "Unknown"}</td>
                  <td className="muted">{formatDateTime(run.created_at)}</td>
                  <td>
                    <button
                      className="btn quiet small"
                      disabled={remove.isPending}
                      onClick={() => {
                        if (window.confirm("Delete this run? This cannot be undone.")) remove.mutate(run.id);
                      }}
                    >
                      Delete
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </TableWrap>
      )}
    </div>
  );
}
