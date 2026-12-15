import type { CaptureFacts as Facts, DisplayInfo } from "../api";
import { formatNumber, hzText } from "../format";
import { Icon, TableWrap } from "./Bits";

const SENSOR_SOURCES: Record<string, string> = {
  librehardwaremonitor: "LibreHardwareMonitor",
  librehardwaremonitorlib: "LibreHardwareMonitorLib through PawnIO",
  "windows+nvidia-smi": "Windows and nvidia-smi",
  windows: "Windows",
};

export function sensorSourceLabel(source: string): string {
  return SENSOR_SOURCES[source.toLowerCase()] ?? source;
}

type Driver = NonNullable<Facts["temperature_driver"]>;

export function driverText(driver: Driver): string | null {
  const name = [driver.name || "PawnIO", driver.version].filter(Boolean).join(" ");
  let what: string | null = null;
  if (driver.already_installed) what = "already installed, left in place";
  else if (driver.installed_by_collector && driver.removed) {
    what = "installed for this capture and removed afterwards";
  } else if (driver.installed_by_collector) what = "could not be removed - see the notes";
  else if (driver.asked) what = "offered, not allowed";
  if (!what) return null;
  return `${name} - ${what}`;
}

type Load = NonNullable<Facts["load_at_start"]>;

export function loadText(load: Load): string | null {
  if (load.busy === true) {
    const parts = [
      load.drawing_process ? `${load.drawing_process} drawing` : "busy",
      load.gpu_load_pct != null ? `GPU ${formatNumber(load.gpu_load_pct)}%` : null,
      load.cpu_load_pct != null ? `CPU ${formatNumber(load.cpu_load_pct)}%` : null,
    ].filter(Boolean);
    return parts.join(", ");
  }
  if (load.busy === false && load.game_in_front === false) {
    const minutes = load.waited_seconds ? Math.max(1, Math.round(load.waited_seconds / 60)) : 0;
    return `game not in front${minutes ? ` (waited ${minutes} min)` : ""}`;
  }
  if (load.busy === false) {
    const minutes = load.waited_seconds ? Math.max(1, Math.round(load.waited_seconds / 60)) : 0;
    return `idle${minutes ? ` (waited ${minutes} min)` : ""}`;
  }
  return null;
}

type FramesFrom = NonNullable<Facts["frames_from"]>;

function programText(name?: string | null, frames?: number | null, gpu?: number | null): string {
  const parts = [
    frames != null ? `${formatNumber(frames)} frames` : null,
    gpu != null ? `graphics card busy for ${formatNumber(gpu)} s` : null,
  ].filter(Boolean);
  return `${name || "unknown program"}${parts.length ? ` - ${parts.join(", ")}` : ""}`;
}

// Windows' own processes, which the collector never picks: the same list as
// $script:ShellProcesses in collector/PCDoctorCollector.psm1 (keep them equal).
export const SHELL_PROCESSES = new Set([
  "dwm.exe", "explorer.exe", "searchhost.exe", "searchapp.exe", "shellexperiencehost.exe",
  "startmenuexperiencehost.exe", "textinputhost.exe", "applicationframehost.exe",
  "systemsettings.exe", "lockapp.exe", "widgets.exe", "taskmgr.exe", "presentmon.exe",
  "windowsterminal.exe", "openconsole.exe", "conhost.exe", "cmd.exe", "powershell.exe", "pwsh.exe",
]);

/** A program that could have been picked and drew more frames than the kept
 *  one, when the pick was made by GPU time; null otherwise. Collector 1.0.2
 *  says so itself; for 1.0.1 runs it is worked out from the listed programs. */
export function moreFramesElsewhere(from: FramesFrom): string | null {
  if (from.picked_by != null) {
    if (from.picked_by !== "gpu_time" || !from.more_frames_elsewhere) return null;
    return from.more_frames_elsewhere.name || "Another program";
  }
  const kept = from.frames ?? 0;
  let best: { name?: string | null; frames?: number | null } | null = null;
  for (const other of from.other_programs ?? []) {
    if (other.name && SHELL_PROCESSES.has(other.name.toLowerCase())) continue;
    if ((other.frames ?? 0) > kept && (other.frames ?? 0) > (best?.frames ?? 0)) best = other;
  }
  return best ? best.name || "Another program" : null;
}

function Louder({ name }: { name: string }) {
  return (
    <div className="notice warn" role="note">
      <Icon name="warning" />
      <span className="grow">
        {name} drew more frames. The program kept is the one that used the GPU most; if it is not the game, capture
        again with <code className="nowrap">-Process</code> and the game&apos;s program name.
      </span>
    </div>
  );
}

function FramesFromRow({ from }: { from: FramesFrom }) {
  const others = from.other_programs ?? [];
  return (
    <div className="stack-4">
      <div>{programText(from.program, from.frames, from.gpu_busy_seconds)}</div>
      {others.length > 0 && (
        <details>
          <summary>Other programs drawing ({others.length}), their frames removed</summary>
          <ul>
            {others.map((o, i) => (
              <li key={i}>{programText(o.name, o.frames, o.gpu_busy_seconds)}</li>
            ))}
          </ul>
        </details>
      )}
    </div>
  );
}

function Screens({ displays }: { displays: DisplayInfo[] }) {
  if (displays.length === 0) return null;
  const hz = (value?: number | null) => (value ? hzText(value) : "-");
  // Windows only offers modes the screen accepts, so a screen list below what
  // Windows offers is incomplete (older runs recorded such numbers).
  const listed = (d: DisplayInfo) => {
    const value = d.monitor_max_refresh_hz;
    const offered = Math.max(d.max_refresh_hz ?? 0, d.max_refresh_hz_at_resolution ?? 0);
    return value && value >= offered ? value : null;
  };
  return (
    <TableWrap label="Screens">
      <table>
        <thead>
          <tr>
            <th>Screen</th>
            <th>Connected to</th>
            <th className="num">Resolution</th>
            <th className="num">Running at</th>
            <th className="num">Offered at this resolution</th>
            <th className="num">Offered, any mode</th>
            <th className="num">Listed by the screen</th>
          </tr>
        </thead>
        <tbody>
          {displays.map((d, i) => (
            <tr key={i}>
              <td>{d.monitor || "-"}</td>
              <td>{d.adapter || "-"}</td>
              <td className="num">{d.resolution || "-"}</td>
              <td className="num">
                <b>{hz(d.refresh_hz)}</b>
              </td>
              <td className="num">{hz(d.max_refresh_hz_at_resolution)}</td>
              <td className="num">{hz(d.max_refresh_hz)}</td>
              <td className="num">{hz(listed(d))}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </TableWrap>
  );
}

function Overhead({ overhead }: { overhead: NonNullable<Facts["overhead"]> }) {
  if (overhead.total_avg_total_pct == null) return null;
  const rows = (
    [
      ["PC Doctor collector", overhead.collector],
      ["PresentMon", overhead.presentmon],
      ["Temperature reader", overhead.temperature_reader],
    ] as const
  ).filter(([, part]) => part);
  return (
    <div className="stack-4">
      <div>About {formatNumber(overhead.total_avg_total_pct)}% of the CPU</div>
      {rows.length > 0 && (
        <details>
          <summary>Per program</summary>
          <dl className="evidence">
            {rows.map(([label, part]) => (
              <div key={label} className="contents">
                <dt>{label}</dt>
                <dd>
                  {formatNumber(part?.avg_total_pct)}% of the CPU ({formatNumber(part?.avg_core_pct)}% of one
                  core), {formatNumber(part?.cpu_seconds)} s of CPU time
                  {part?.peak_working_set_mb != null && `, up to ${formatNumber(part.peak_working_set_mb)} MB of memory`}
                </dd>
              </div>
            ))}
          </dl>
        </details>
      )}
    </div>
  );
}

/** The optional facts the collector records about the capture itself, closed
 *  under a technician's heading: the tools and drivers it used mean nothing
 *  to the owner of the PC. Renders nothing when a run has none of them. */
export function CaptureFacts({ facts }: { facts?: Facts | null }) {
  if (!facts) return null;
  const displays = facts.displays ?? [];
  const driver = facts.temperature_driver ? driverText(facts.temperature_driver) : null;
  const load = facts.load_at_start ? loadText(facts.load_at_start) : null;
  const source = facts.sensors_source ? sensorSourceLabel(facts.sensors_source) : null;
  const overhead = facts.overhead && facts.overhead.total_avg_total_pct != null ? facts.overhead : null;
  const from = facts.frames_from && facts.frames_from.program ? facts.frames_from : null;
  if (displays.length === 0 && !driver && !load && !source && !overhead && !from) return null;
  const louder = from ? moreFramesElsewhere(from) : null;
  return (
    <section className="section" data-testid="capture-facts" aria-labelledby="capture-facts">
      <details>
        <summary>
          <h2 id="capture-facts" className="inline-h2">
            How this capture was made
          </h2>{" "}
          <span className="muted">for a technician</span>
        </summary>
        {(load || source || driver || overhead || from) && (
          <dl className="kv">
            {from && (
              <>
                <dt>Frame times from</dt>
                <dd>
                  <FramesFromRow from={from} />
                </dd>
              </>
            )}
            {load && (
              <>
                <dt>Load at start</dt>
                <dd>{load}</dd>
              </>
            )}
            {source && (
              <>
                <dt>Sensors read with</dt>
                <dd>{source}</dd>
              </>
            )}
            {driver && (
              <>
                <dt>CPU temperature driver</dt>
                <dd>{driver}</dd>
              </>
            )}
            {overhead && (
              <>
                <dt>PC Doctor&apos;s own load</dt>
                <dd>
                  <Overhead overhead={overhead} />
                </dd>
              </>
            )}
          </dl>
        )}
        {displays.length > 0 && <Screens displays={displays} />}
      </details>
      {louder && <Louder name={louder} />}
    </section>
  );
}
