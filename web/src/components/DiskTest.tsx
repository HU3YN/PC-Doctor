import type { DiskTestFacts } from "../api";
import { formatNumber } from "../format";
import { TableWrap } from "./Bits";

/** The tests in the order the collector runs them. */
export const DISK_TESTS: ReadonlyArray<readonly [string, string]> = [
  ["seq_read", "Sequential read, 1 MiB"],
  ["seq_write", "Sequential write, 1 MiB"],
  ["rand_read_qd1", "Random read 4 KiB, QD1"],
  ["rand_write_qd1", "Random write 4 KiB, QD1"],
  ["rand_read_qd32", "Random read 4 KiB, QD32"],
  ["rand_write_qd32", "Random write 4 KiB, QD32"],
];

/** Milliseconds with enough digits to tell an NVMe drive (0.05 ms) from a
 *  hard disk (8 ms). */
export function msText(value?: number | null): string {
  if (value == null || !Number.isFinite(value)) return "-";
  const digits = value < 1 ? 3 : value < 10 ? 2 : 1;
  return value.toLocaleString(undefined, { minimumFractionDigits: digits, maximumFractionDigits: digits });
}

function wholeText(value?: number | null): string {
  if (value == null || !Number.isFinite(value)) return "-";
  return Math.round(value).toLocaleString();
}

/** What the drive is, in a few words: "D: Samsung SSD 980, SSD on NVMe, 1 GB test file". */
export function driveText(test: DiskTestFacts): string {
  const letter = test.drive_letter ? `${test.drive_letter}:` : "Drive";
  const kind = [test.media_type, test.bus_type].filter((part) => part && part !== "Unspecified").join(" on ");
  const size = test.file_bytes ? `${formatNumber(test.file_bytes / 1024 ** 3)} GB test file` : null;
  return [`${letter}${test.disk_name ? ` ${test.disk_name}` : ""}`, kind || null, size].filter(Boolean).join(", ");
}

/** "decrypting C: (36% still encrypted)" when BitLocker was encrypting or
 *  decrypting the drive at the start or end of the test, else null. */
export function bitLockerBusyText(test: DiskTestFacts): string | null {
  const letter = test.drive_letter ? `${test.drive_letter}:` : "the drive";
  for (const state of [test.bitlocker_start, test.bitlocker_end]) {
    const conversion = state?.conversion;
    if (conversion !== "encrypting" && conversion !== "decrypting") continue;
    const percent = state?.percent_encrypted;
    if (percent == null || !Number.isFinite(percent)) return `${conversion} ${letter}`;
    const left = conversion === "decrypting" ? "still encrypted" : "done";
    return `${conversion} ${letter} (${Math.round(percent)}% ${left})`;
  }
  return null;
}

/** The PC Doctor disk test's numbers, one row per test. Renders nothing for a
 *  run without a disk test. */
export function DiskTest({ test }: { test?: DiskTestFacts | null }) {
  if (!test) return null;
  const results = test.results ?? {};
  const rows = DISK_TESTS.filter(([name]) => results[name]);
  const health = test.health;
  const busy = bitLockerBusyText(test);
  const healthParts = health
    ? [
        health.health_status ? `Windows says ${health.health_status}` : null,
        health.temperature_c != null ? `${formatNumber(health.temperature_c)} °C` : null,
        health.wear_pct != null ? `${formatNumber(health.wear_pct)}% worn` : null,
        health.power_on_hours != null ? `${wholeText(health.power_on_hours)} hours powered on` : null,
        health.read_errors_uncorrected ? `${wholeText(health.read_errors_uncorrected)} uncorrected read errors` : null,
        health.write_errors_uncorrected ? `${wholeText(health.write_errors_uncorrected)} uncorrected write errors` : null,
      ].filter(Boolean)
    : [];
  return (
    <section className="section" data-testid="disk-test" aria-labelledby="disk-test">
      <h2 id="disk-test">Disk test</h2>
      <p className="muted">{driveText(test)}</p>
      {healthParts.length > 0 && <p>Health: {healthParts.join(", ")}</p>}
      {busy && (
        <p>
          <b>BitLocker was {busy} during the test.</b> The drive was busy, so these speeds are lower than normal.
          Test again when BitLocker has finished.
        </p>
      )}
      {test.verify_errors ? (
        <p role="alert">
          <b>{wholeText(test.verify_errors)} block(s) read back with the wrong data.</b>
        </p>
      ) : null}
      {test.io_error?.message && (
        <p role="alert">
          <b>The test stopped on an error:</b> {test.io_error.message}
        </p>
      )}
      {test.stop_reason === "stopped" && <p className="muted">Stopped before the end; these are the tests that ran.</p>}
      {rows.length > 0 ? (
        <TableWrap label="Disk test results">
          <table>
            <thead>
              <tr>
                <th>Test</th>
                <th className="num">MB/s</th>
                <th className="num">IOPS</th>
                <th className="num">Median ms</th>
                <th className="num">99th percentile ms</th>
              </tr>
            </thead>
            <tbody>
              {rows.map(([name, label]) => {
                const row = results[name] ?? {};
                return (
                  <tr key={name}>
                    <td>{label}</td>
                    <td className="num">
                      <b>{formatNumber(row.mb_per_s)}</b>
                    </td>
                    <td className="num">{wholeText(row.iops)}</td>
                    <td className="num">{msText(row.latency_median_ms)}</td>
                    <td className="num">{msText(row.latency_p99_ms)}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </TableWrap>
      ) : (
        <p className="muted">No speed test finished.</p>
      )}
    </section>
  );
}
