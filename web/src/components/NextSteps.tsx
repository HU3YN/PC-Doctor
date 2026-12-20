// "What next" under the diagnosis: the one or two things a technician (or
// the PC's owner, through a private link) does after reading a result, so
// nobody has to hunt for them among the page's buttons.
import { Link } from "react-router-dom";

import type { RunDetail } from "../api";

export type NextStepsView = "master" | "shared" | "mine";

export function NextSteps({ run, view, shareKey = "" }: { run: RunDetail; view: NextStepsView; shareKey?: string }) {
  const problems = run.findings.filter((finding) => finding.severity !== "info").length;
  return (
    <section className="next-steps no-print" aria-labelledby="next-steps">
      <h2 id="next-steps" className="panel-label">
        What next
      </h2>
      <p className="muted small">
        {problems > 0
          ? `Work through ${problems === 1 ? "the problem" : `the ${problems} problems`} below, most serious first. Each one lists what to check, in order.`
          : "Nothing needs fixing. Print the result for the customer or for your records."}
      </p>
      <div className="row">
        {problems > 0 && (
          <a className="btn primary" href="#problems">
            Fix it: see the steps
          </a>
        )}
        {view === "master" && (
          <>
            <Link className={problems > 0 ? "btn" : "btn primary"} to={`/runs/${run.id}/report`}>
              Print for the customer
            </Link>
            <Link className="btn" to={`/worklog/new?run=${run.id}`}>
              Log this job
            </Link>
          </>
        )}
        {view === "shared" && (
          <>
            <Link className={problems > 0 ? "btn" : "btn primary"} to={`/r/${encodeURIComponent(shareKey)}/report`}>
              Print this result
            </Link>
            {problems > 0 && (
              <a className="btn" href="#check-again">
                Check again after a fix
              </a>
            )}
          </>
        )}
        {view === "mine" && (
          <button className={problems > 0 ? "btn" : "btn primary"} onClick={() => window.print()}>
            Print
          </button>
        )}
      </div>
    </section>
  );
}
