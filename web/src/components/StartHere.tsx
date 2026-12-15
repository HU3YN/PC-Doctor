// "Start here": the one finding to deal with first and its first step, above
// the full list. Chosen the same way every time (no AI): the most serious
// finding, and among equally serious ones the likely cause before the
// symptoms it produces (a failed memory test before the blue screens it
// explains, a failing disk before the freezes).
import type { Finding } from "../api";
import { Icon } from "./Bits";

// Causes first, then what they usually cause. Codes not listed come after,
// in the analysis' own order.
const CAUSE_FIRST = [
  "memory.diagnostic_failed",
  "storage.disk_unhealthy",
  "storage.ssd_worn",
  "hardware.whea_fatal",
  "thermal.shutdown",
  "storage.io_errors",
  "thermal.cpu_throttling",
  "thermal.gpu_throttling",
  "thermal.cpu_hot",
  "thermal.gpu_hot",
  "hardware.whea_corrected",
  "driver.gpu_missing",
  "stability.bluescreen",
  "power.unexpected_shutdown",
  "gpu.driver_timeout",
  "storage.low_space",
  "memory.ram_exhausted",
  "gpu.vram_exhausted",
  "memory.single_channel",
  "memory.slow_speed",
  "memory.mixed_modules",
  "os.power_saver_plan",
  "cpu.firmware_speed_limit",
  "power.battery_worn",
  "storage.drive_hot",
  "driver.gpu_old",
  "display.refresh_below_max",
  "performance.long_freezes",
  "performance.stutter",
];

// Faults where files can be lost: say to back up before anything else.
const BACK_UP_FIRST = new Set([
  "memory.diagnostic_failed",
  "storage.disk_unhealthy",
  "storage.ssd_worn",
  "storage.io_errors",
  "hardware.whea_fatal",
]);

const RANK: Record<string, number> = { critical: 2, warning: 1, info: 0 };

/** What the severity words mean, in one line each. */
export const SEVERITY_MEANING: Record<string, string> = {
  critical: "Critical means something is failing or unstable: deal with it now.",
  warning: "Warning means worth fixing soon; the PC is safe to keep using meanwhile.",
  info: "A note is worth knowing, not a fault.",
};

export function pickStart(findings: Finding[]): Finding | null {
  const problems = findings.filter((finding) => finding.severity !== "info");
  if (problems.length === 0) return null;
  const order = (code: string) => {
    const at = CAUSE_FIRST.indexOf(code);
    return at === -1 ? CAUSE_FIRST.length : at;
  };
  return [...problems].sort(
    (a, b) => (RANK[b.severity] ?? 0) - (RANK[a.severity] ?? 0) || order(a.code) - order(b.code),
  )[0] ?? null;
}

export function StartHere({ findings }: { findings: Finding[] }) {
  const first = pickStart(findings);
  if (!first) return null;
  const others = findings.filter((finding) => finding.severity !== "info").length - 1;
  const step = first.next_checks[0];
  return (
    <section className={`start-here ${first.severity}`} aria-labelledby="start-here">
      <h2 id="start-here" className="panel-label">
        Start here
      </h2>
      <p className="start-title">{first.title}</p>
      {BACK_UP_FIRST.has(first.code) && !/back up/i.test(step ?? "") && (
        <p className="start-backup">
          <Icon name="warning" />
          <span>Back up your important files first: this kind of fault can lose them.</span>
        </p>
      )}
      {step && (
        <p>
          <b>Do this first:</b> {step}
        </p>
      )}
      <p className="muted small">
        {SEVERITY_MEANING[first.severity]}{" "}
        {others > 0
          ? `${others} more ${others === 1 ? "finding is" : "findings are"} listed below; deal with this one first, as ${others === 1 ? "the other one" : "some of them"} may be caused by it.`
          : "The details are below."}
      </p>
    </section>
  );
}
