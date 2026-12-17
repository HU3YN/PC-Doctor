// "Before you start": what a technician must know before touching the PC,
// at the top of the run page. Drive encryption (have the recovery key before
// a BIOS update or a hardware change), the TPM and Secure Boot, Windows
// activation, System Restore and free space on the Windows drive. From the
// collector's specs.json safety (1.0.9); older runs show nothing.
import type { SafetyDrive, SafetyFacts } from "../api";
import { formatNumber } from "../format";
import { Icon } from "./Bits";

export type Tone = "warn" | "ok" | "plain";

export interface SafetyRow {
  label: string;
  value: string;
  tone: Tone;
}

const GB = 1024 ** 3;
// Same limits as the analysis' low-space check for the Windows drive.
const LOW_FREE_GB = 15;
const LOW_FREE_SHARE = 0.1;
const OLD_RESTORE_DAYS = 30;
const EDITIONS: Record<string, string> = {
  Core: "Home",
  CoreN: "Home N",
  CoreSingleLanguage: "Home Single Language",
  Professional: "Pro",
  ProfessionalN: "Pro N",
  ProfessionalWorkstation: "Pro for Workstations",
  ProfessionalEducation: "Pro Education",
  Enterprise: "Enterprise",
  Education: "Education",
};

function isNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

function joinLetters(letters: string[]): string {
  if (letters.length <= 1) return letters.join("");
  return `${letters.slice(0, -1).join(", ")} and ${letters[letters.length - 1]}`;
}

/** Drives whose data the recovery key guards: encrypted and not plainly off.
 *  A locked drive is encrypted even when Windows could not say how far. */
export function keyDrives(drives: SafetyDrive[]): SafetyDrive[] {
  return drives.filter(
    (d) => d.protection === "locked" || (d.encrypted === true && d.protection != null && d.protection !== "off"),
  );
}

export function encryptionRow(safety: SafetyFacts): SafetyRow {
  const label = "Drive encryption";
  const drives = safety.bitlocker?.drives ?? [];
  if (!safety.bitlocker || drives.length === 0) return { label, value: "Not read", tone: "plain" };
  const locked = keyDrives(drives);
  const unknown = drives.filter((d) => typeof d.encrypted !== "boolean" && d.protection !== "locked");
  const parts: string[] = [];
  if (locked.length > 0) {
    const suspended = locked.filter((d) => d.protection === "suspended").map((d) => d.drive);
    let text = `BitLocker on for ${joinLetters(locked.map((d) => d.drive))}`;
    if (suspended.length > 0) text += ` (suspended on ${joinLetters(suspended)}; it can come back on by itself)`;
    parts.push(text);
  }
  if (unknown.length > 0) parts.push(`not read for ${joinLetters(unknown.map((d) => d.drive))}`);
  if (locked.length === 0 && unknown.length < drives.length) {
    parts.unshift(unknown.length > 0 ? "Off on the other drives" : "Off on every fixed drive");
  }
  const value = parts.join("; ");
  const tone: Tone = locked.length > 0 ? "warn" : unknown.length > 0 ? "plain" : "ok";
  return { label, value: value.charAt(0).toUpperCase() + value.slice(1), tone };
}

export function tpmRow(safety: SafetyFacts): SafetyRow {
  const label = "TPM";
  const tpm = safety.tpm;
  if (!tpm || tpm.present == null) return { label, value: "Not read", tone: "plain" };
  if (!tpm.present) return { label, value: "None found (off in the BIOS, or not fitted)", tone: "plain" };
  const version = tpm.version ? `TPM ${tpm.version}` : "Present";
  if (tpm.ready === true) return { label, value: `${version}, ready`, tone: "ok" };
  if (tpm.ready === false) return { label, value: `${version}, not ready`, tone: "warn" };
  return { label, value: `${version} (readiness needs administrator rights)`, tone: "plain" };
}

export function firmwareRow(safety: SafetyFacts): SafetyRow {
  const label = "Firmware";
  const kind = safety.firmware === "uefi" ? "UEFI" : safety.firmware === "legacy" ? "Legacy BIOS (CSM)" : null;
  const boot =
    safety.secure_boot === true ? "Secure Boot on" : safety.secure_boot === false ? "Secure Boot off" : null;
  if (!kind && !boot) return { label, value: "Not read", tone: "plain" };
  return { label, value: [kind, boot].filter(Boolean).join(", "), tone: safety.secure_boot === true ? "ok" : "plain" };
}

export function activationRow(safety: SafetyFacts): SafetyRow {
  const label = "Windows activation";
  const activation = safety.activation;
  const edition = activation?.edition ? EDITIONS[activation.edition] ?? activation.edition : null;
  const withEdition = (text: string) => (edition ? `${text} (Windows ${edition})` : text);
  switch (activation?.status) {
    case "licensed":
      return { label, value: withEdition("Activated"), tone: "ok" };
    case "grace": {
      const graceDays = activation.grace_days;
      const days = !isNumber(graceDays)
        ? ""
        : graceDays < 1
          ? ", less than a day left"
          : `, about ${formatNumber(Math.round(graceDays))} days left`;
      return { label, value: withEdition(`Grace period${days}`), tone: "warn" };
    }
    case "unlicensed":
    case "notification":
      return { label, value: withEdition("Not activated"), tone: "warn" };
    case "non_genuine":
      return { label, value: withEdition("Not genuine"), tone: "warn" };
    default:
      return { label, value: edition ? `Not read (Windows ${edition})` : "Not read", tone: "plain" };
  }
}

export function restoreRow(safety: SafetyFacts): SafetyRow {
  const label = "System Restore";
  const restore = safety.system_restore;
  if (!restore || restore.enabled == null) return { label, value: "Not read", tone: "plain" };
  if (!restore.enabled) return { label, value: "Off: make a restore point before changing drivers", tone: "warn" };
  if (!restore.points_read || !isNumber(restore.restore_points)) {
    return { label, value: "On (listing restore points needs administrator rights)", tone: "plain" };
  }
  if (restore.restore_points === 0) return { label, value: "On, but no restore point", tone: "warn" };
  const count = `${formatNumber(restore.restore_points)} restore point${restore.restore_points === 1 ? "" : "s"}`;
  if (!isNumber(restore.newest_age_days)) return { label, value: `On, ${count}`, tone: "ok" };
  const age = Math.round(restore.newest_age_days);
  const newest = age < 1 ? "newest today" : `newest ${formatNumber(age)} day${age === 1 ? "" : "s"} old`;
  return { label, value: `On, ${count}, ${newest}`, tone: age >= OLD_RESTORE_DAYS ? "warn" : "ok" };
}

export function spaceRow(safety: SafetyFacts): SafetyRow | null {
  const space = safety.system_drive;
  if (!space || !isNumber(space.free_bytes)) return null;
  const letter = space.drive || "C:";
  const label = `Free space on ${letter}`;
  const free = space.free_bytes / GB;
  const size = isNumber(space.size_bytes) && space.size_bytes > 0 ? space.size_bytes : null;
  const value = size ? `${formatNumber(free)} GB of ${formatNumber(size / GB)} GB` : `${formatNumber(free)} GB`;
  const low = free < LOW_FREE_GB || (size !== null && space.free_bytes / size < LOW_FREE_SHARE);
  return { label, value: low ? `${value}: little room for updates and restore points` : value, tone: low ? "warn" : "ok" };
}

export function safetyRows(safety: SafetyFacts): SafetyRow[] {
  const rows = [encryptionRow(safety), tpmRow(safety), firmwareRow(safety), activationRow(safety), restoreRow(safety)];
  const space = spaceRow(safety);
  if (space) rows.push(space);
  return rows;
}

const TONE_ICON: Record<Tone, string> = { warn: "warning", ok: "ok", plain: "dash" };
const TONE_WORD: Record<Tone, string> = { warn: "Check", ok: "OK", plain: "" };

/** The run page's "Before you start" box. Renders nothing for runs from
 *  collectors that did not read these facts. */
export function BeforeYouStart({ safety }: { safety?: SafetyFacts | null }) {
  if (!safety) return null;
  const rows = safetyRows(safety);
  const locked = keyDrives(safety.bitlocker?.drives ?? []);
  return (
    <section className="section before-start" aria-labelledby="before-start">
      <div className="section-title">
        <h2 id="before-start">Before you start</h2>
        <span className="muted">read before any repair</span>
      </div>
      {locked.length > 0 && (
        <p className="notice warn">
          <Icon name="warning" />
          <span className="grow">
            <b>Get the BitLocker recovery key first.</b> {joinLetters(locked.map((d) => d.drive))}{" "}
            {locked.length === 1 ? "is" : "are"} encrypted. Make sure the customer has the recovery key before a BIOS
            or firmware update, or a motherboard, TPM or drive change; otherwise the data may be locked out.
          </span>
        </p>
      )}
      <dl className="kv safety-list">
        {rows.map((row) => (
          <div className={`contents tone-${row.tone}`} key={row.label}>
            <dt>{row.label}</dt>
            <dd>
              <span className={`safety-mark ${row.tone}`}>
                <Icon name={TONE_ICON[row.tone]} />
                {TONE_WORD[row.tone] && <span className="sr-only">{TONE_WORD[row.tone]}: </span>}
              </span>
              {row.value}
            </dd>
          </div>
        ))}
      </dl>
      {safety.elevated === false && (
        <p className="muted small prose">
          The collector ran without administrator rights, so some of these could not be read in full. Run PCDoctor.cmd
          and allow administrator rights for the whole picture.
        </p>
      )}
    </section>
  );
}
