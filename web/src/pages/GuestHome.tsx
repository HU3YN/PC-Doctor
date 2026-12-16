// What someone without an account sees: check one PC, get its diagnosis.
// Three steps, each with its one action; beside them, what the collector
// reads and never reads (docs/privacy.md), since that is what someone asks
// before running a script from a stranger.
import { useQuery } from "@tanstack/react-query";
import { Link } from "react-router-dom";

import { api } from "../api";
import { installSentence } from "../collectorText";
import { Icon } from "../components/Bits";
import { CopyLink } from "../components/CopyLink";
import { UploadZone } from "../components/UploadZone";
import { onWindows } from "../platform";
import { sendsBack } from "../sendsBack";

export function GuestHome() {
  const automatic = sendsBack(window.location.hostname);
  const windows = onWindows();
  const collector = useQuery({ queryKey: ["collector"], queryFn: api.collector });
  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Check a PC</h1>
          <p className="sub">Find out what is wrong with a Windows PC. No account needed.</p>
        </div>
      </div>
      {!windows && (
        <div className="notice">
          <Icon name="info" />
          <span className="grow">
            The collector runs on Windows, so open this page on the PC you want to check
            {automatic ? (
              <>
                : <code>{window.location.origin}</code>
              </>
            ) : null}
            . If that PC will not start, <Link to="/wont-start">Won&apos;t start</Link> works from this device: pick what you
            see and get a checklist. A code from a blue screen can go into{" "}
            <Link to="/lookup">Look up a stop code</Link>.
          </span>
          {automatic && <CopyLink url={`${window.location.origin}/`} />}
        </div>
      )}
      <div className="two-col">
        <ol className="steps-big">
          <li>
            <h2>Download the collector</h2>
            <p>
              Right-click the zip, choose <b>Extract All...</b> and open the folder it makes (a USB stick
              is fine). It is a small read-only script. {installSentence(collector.data)}
            </p>
            <p>
              <a className="btn primary big" href="/api/collector.zip" download>
                Download the collector (.zip)
              </a>
            </p>
          </li>
          <li>
            <h2>Run it on the PC</h2>
            <p>
              Double-click <code>PCDoctor.cmd</code> and choose a quick check (about 20 seconds). For a problem in
              games, choose the <span className="nowrap">5-minute</span> capture and play while it runs.
            </p>
            {automatic && (
              <p>
                It asks whether to send the result here. Say yes and your diagnosis opens in the browser by
                itself.
              </p>
            )}
          </li>
          <li>
            <h2>{automatic ? "Or drop the result here" : "Drop the result here"}</h2>
            <p>
              The <code>.zip</code> it saves in its <code>runs</code> folder. You get a private link
              to your diagnosis.
            </p>
            <UploadZone />
          </li>
        </ol>
        <aside className="facts">
          <h2>What it reads</h2>
          <p>
            The parts and drivers, disk health, hardware errors from the last 30 days, and during a
            capture the game&apos;s frame times and the temperatures.
          </p>
          <h2>What it never reads</h2>
          <p>Names, serial numbers, files, network addresses or Wi-Fi names.</p>
          <h2>Who sees the result</h2>
          <p>You, through its private link, and the person who runs this PC Doctor. Nobody else.</p>
          <p className="muted small">
            PC will not start at all? See the <Link to="/wont-start">no-boot checklist</Link>.
          </p>
          <p className="muted small">
            Checking a laptop&apos;s screen, keyboard, speakers or camera? Open the{" "}
            <Link to="/device-tests">device tests</Link> on it.
          </p>
        </aside>
      </div>
    </div>
  );
}
