// What a member sees: their own runs, and nothing of anyone else's.
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Link } from "react-router-dom";

import { api } from "../api";
import { ErrorNotice, Loading, SeverityBadge, TableWrap } from "../components/Bits";
import { UploadZone } from "../components/UploadZone";
import { formatDateTime } from "../format";
import { deleteLater, useHidden } from "../components/Undo";

export function MemberHome() {
  const client = useQueryClient();
  const runs = useQuery({ queryKey: ["my-runs"], queryFn: api.myRuns });
  const hidden = useHidden();
  const remove = (id: string) =>
    deleteLater({
      key: `run:${id}`,
      text: "Deleted the run",
      commit: async (keepalive) => {
        await api.deleteMyRun(id, keepalive ? { keepalive } : undefined);
        await client.invalidateQueries({ queryKey: ["my-runs"] });
      },
      restore: () => void client.invalidateQueries({ queryKey: ["my-runs"] }),
    });
  const items = (runs.data?.items ?? []).filter((run) => !hidden.has(`run:${run.id}`));
  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>My runs</h1>
          <p className="sub">The PCs you have checked. Only you and the technician can see them.</p>
        </div>
        <Link className="btn" to="/device-tests">
          Device tests
        </Link>
      </div>
      <UploadZone />
      <ErrorNotice error={runs.error} />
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
                      onClick={() => remove(run.id)}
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
