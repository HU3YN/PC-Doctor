// What someone without an account sees: check one PC, get its diagnosis.
import { Link } from "react-router-dom";

import { UploadZone } from "../components/UploadZone";

export function GuestHome() {
  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Check a PC</h1>
          <p className="sub">Find out what is wrong with a Windows PC. No account needed.</p>
        </div>
      </div>
      <ol className="steps">
        <li>
          <div className="stack-8">
            <span>
              Download the collector and unpack it. It is a small read-only script: the one thing it
              can install is a temporary temperature driver, and only if you say yes.
            </span>
            <span>
              <a className="btn primary big" href="/api/collector.zip" download>
                Download the collector (.zip)
              </a>
            </span>
          </div>
        </li>
        <li>
          Double-click <code>PCDoctor.cmd</code> and choose a quick check (about 20 seconds) or a
          5-minute capture.
        </li>
        <li>
          <div className="stack-8">
            <span>
              Drop the <code>.zip</code> it saves in its <code>runs</code> folder here. You get a
              private link to your diagnosis.
            </span>
            <UploadZone />
          </div>
        </li>
      </ol>
      <p className="muted small prose">
        Only you can open your result, through its link. The collector never reads names, files or
        serial numbers. PC will not start at all? See the <Link to="/wont-start">no-boot checklist</Link>.
      </p>
    </div>
  );
}
