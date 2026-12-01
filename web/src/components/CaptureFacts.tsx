import type { CaptureFacts as Facts, DisplayInfo } from "../api";
import { formatNumber, hzText } from "../format";
import { TableWrap } from "./Bits";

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
  if (load.busy === false) {
    const minutes = load.waited_seconds ? Math.max(1, Math.round(load.waited_seconds / 60)) : 0;
    return `idle${minutes ? ` (waited ${minutes} min)` : ""}`;
  }
  return null;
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

/** The optional facts the collector records about the capture itself. Renders
 *  nothing when a run has none of them. */
export function CaptureFacts({ facts }: { facts?: Facts | null }) {
  if (!facts) return null;
  const displays = facts.displays ?? [];
  const driver = facts.temperature_driver ? driverText(facts.temperature_driver) : null;
  const load = facts.load_at_start ? loadText(facts.load_at_start) : null;
  const source = facts.sensors_source ? sensorSourceLabel(facts.sensors_source) : null;
  const overhead = facts.overhead && facts.overhead.total_avg_total_pct != null ? facts.overhead : null;
  if (displays.length === 0 && !driver && !load && !source && !overhead) return null;
  return (
    <section className="section" data-testid="capture-facts" aria-labelledby="capture-facts">
      <h2 id="capture-facts">About this capture</h2>
      {(load || source || driver || overhead) && (
        <dl className="kv">
          {load && (
            <>
              <dt>Load at start</dt>
              <dd>{load}</dd>
            </>
          )}
          {source && (
            <>
              <dt>Sensors read through</dt>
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
    </section>
  );
}
