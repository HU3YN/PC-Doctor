import { describe, expect, it } from "vitest";

import type { Finding, RunDetail } from "./api";
import { customerFinding, customerSummary, isTestResult, testDetails, testLines, testNames } from "./customerReport";

function finding(code: string, severity: Finding["severity"], extra: Partial<Finding> = {}): Finding {
  return { code, category: code.split(".")[0] ?? "", severity, title: code, summary: `${code} summary.`, next_checks: [], evidence: {}, error_codes: [], ...extra };
}

function run(extra: Partial<RunDetail>): RunDetail {
  return {
    id: "r1",
    created_at: "2026-12-19T16:00:00Z",
    captured_at: null,
    mode: "quick",
    verdict: "ok",
    headline: "No faults found",
    findings: [],
    checks: [],
    device: { cpu: "Ryzen 7", os: "Windows 11 Pro" },
    ram_gb: 32,
    frame_stats: null,
    sensor_stats: {},
    rules_version: "2026.12.24",
    ...extra,
  } as unknown as RunDetail;
}

// Shaped like the runs from a real desktop and laptop (2026-12-19).
const DISK_ERRORS = finding("storage.io_errors", "warning", {
  title: "4 disk error events in the event log",
  summary: "Windows logged storage errors in the last 30 days: 2x an I/O operation that had to be retried. Resets and retries mean a drive stopped answering.",
  evidence: { count: 4, newest_age_days: 11, absent_only: true, removable_only: false },
});
const STARTUP = finding("os.many_startup_items", "info", { title: "15 programs start with Windows", evidence: { sign_in_items_on: 15 } });
const MISSING = finding("os.startup_missing_file", "info", {
  title: "2 startup entries point at missing files",
  evidence: { items: ["AMDInstallUEP", "P508PowerAgent_sdk"] },
});
const WIFI_DRIVER = finding("network.old_adapter_driver", "warning", {
  category: "driver",
  title: "Network driver is 6 years old: Intel(R) Wi-Fi 6 AX201 160MHz",
  evidence: { kind: "wifi", age_months: 74 },
});
const NO_RESTORE = finding("safety.no_restore_point", "info", {
  title: "System Restore is off",
  summary: "System Restore (system protection) is turned off, so Windows cannot be put back to an earlier state if a driver or an update goes wrong during the repair.",
  evidence: { enabled: false },
});
const FIRMWARE = finding("cpu.firmware_speed_limit", "info", { title: "Firmware lowered the CPU's speed to save power (11 events)", evidence: { laptop: true, count: 11 } });
const DISK_RESULTS = {
  seq_read: { mb_per_s: 2677.2, iops: 2553, latency_median_ms: 0.378, latency_p99_ms: 0.462 },
  seq_write: { mb_per_s: 1452.4, iops: 1385 },
  rand_read_qd1: { mb_per_s: 42.4, iops: 10347, latency_median_ms: 0.088, latency_p99_ms: 0.174 },
  rand_read_qd32: { mb_per_s: 1250.5, iops: 305293 },
};
const SLOW_DISK_OK = finding("storage.slow_disk", "info", {
  title: "Disk test of C: (Samsung SSD 970 EVO Plus 2TB): normal speed for an NVMe SSD",
  summary: "PC Doctor's disk test measured C: sequential read 2677 MB/s; random 4 KiB read (QD1) 42 MB/s (10347 IOPS).",
  evidence: { drive_letter: "C", disk_name: "Samsung SSD 970 EVO Plus 2TB", results: DISK_RESULTS, floors: { seq_read_mb_s: 800 } },
});
const DISK_FACTS = { drive_letter: "C", disk_name: "Samsung SSD 970 EVO Plus 2TB", verify_errors: 0, results: DISK_RESULTS };
const NET_FACTS = {
  seconds: 119,
  targets: [
    { name: "router", kind: "gateway", sent: 120, lost: 0, median_ms: 5, p95_ms: 19, jitter_ms: 3.8 },
    { name: "1.1.1.1", kind: "internet", sent: 120, lost: 0, median_ms: 15.5, p95_ms: 28, jitter_ms: 6.5 },
    { name: "8.8.8.8", kind: "internet", sent: 120, lost: 0, median_ms: 16, p95_ms: 32, jitter_ms: 7.1 },
  ],
  dns: { lookups: 5, failed: 0, median_ms: 19.8 },
  wifi: { read: true, signal_pct_avg: 83, signal_pct_min: 83, band: "5 GHz" },
};
const NET_OK = finding("network.packet_loss", "info", { title: "The network test lost no pings that matter (router 5.0 ms, internet 16 ms)" });
const CPU_OK = finding("cpu.stress_errors", "info", {
  title: "CPU load test: no calculation errors in 5 minutes",
  evidence: { kind: "cpu", seconds: 300.9, errors: 0, threads: 16, threads_with_errors: 0, units_per_second: 5909.1, peak_cpu_power_w: 113.8 },
});
const MEM_OK = finding("memory.test_errors", "info", {
  title: "The memory test ran clean (22 passes, 12.4 GB)",
  evidence: { errors_total: 0, passes_completed: 22, gb_tested: 12.4, duration_seconds: 186.2 },
});

describe("customerFinding", () => {
  it("puts the desktop's findings in plain words, from their own evidence", () => {
    expect(customerFinding(DISK_ERRORS)).toEqual({
      title: "A drive reported errors",
      means: "Windows recorded 4 drive errors in the last 30 days, the newest 11 days ago. The drive involved is not connected now: often a USB drive or card reader.",
    });
    expect(customerFinding(STARTUP).title).toBe("15 programs start with Windows");
    expect(customerFinding(MISSING).title).toBe("2 leftover startup entries");
  });

  it("puts the laptop's findings in plain words", () => {
    expect(customerFinding(WIFI_DRIVER).title).toBe("The Wi-Fi driver is 6 years old");
    expect(customerFinding(WIFI_DRIVER).means).toMatch(/drop the connection/);
    expect(customerFinding(NO_RESTORE).means).not.toMatch(/during the repair/);
    expect(customerFinding(FIRMWARE).title).toBe("The laptop slows its processor to save power");
    // On a desktop, or as a warning, the technician's wording stays.
    expect(customerFinding({ ...FIRMWARE, evidence: { laptop: false } }).title).toBe(FIRMWARE.title);
  });

  it("keeps the title and first sentence of a finding it has no wording for", () => {
    const other = finding("storage.low_space", "warning", { title: "C: is almost full", summary: "C: has 4 GB free. Delete files." });
    expect(customerFinding(other)).toEqual({ title: "C: is almost full", means: "C: has 4 GB free." });
  });

  it("gives an action only where the customer can do something", () => {
    expect(customerFinding(finding("os.restart_pending", "info")).action).toMatch(/^Restart the PC/);
    expect(customerFinding(STARTUP).action).toBeUndefined();
  });
});

describe("isTestResult", () => {
  it("treats a clean bench test as a result, a failed one as a finding", () => {
    expect(isTestResult(SLOW_DISK_OK)).toBe(true);
    expect(isTestResult({ ...SLOW_DISK_OK, severity: "warning" })).toBe(false);
    expect(isTestResult(STARTUP)).toBe(false);
  });
});

describe("testLines", () => {
  it("gives the storage test one plain line with the main numbers", () => {
    expect(testLines(run({ mode: "disk_test", findings: [SLOW_DISK_OK], capture_facts: { disk_test: DISK_FACTS } }))).toEqual([
      {
        area: "Storage",
        text: "Storage, drive C: (Samsung SSD 970 EVO Plus 2TB): reads 2,677 MB/s, writes 1,452 MB/s, no errors. Normal speed for this kind of drive.",
        ok: true,
      },
    ]);
  });

  it("says when the drive is slow or gave back bad data", () => {
    const slow = { ...SLOW_DISK_OK, severity: "warning" as const, evidence: { ...SLOW_DISK_OK.evidence, slow: ["reads"] } };
    expect(testLines(run({ mode: "disk_test", findings: [slow] }))[0]).toMatchObject({ ok: false, text: expect.stringMatching(/Much slower/) });
    const bad = testLines(run({ mode: "disk_test", capture_facts: { disk_test: { ...DISK_FACTS, verify_errors: 3 } } }))[0];
    expect(bad).toMatchObject({ ok: false, text: expect.stringContaining("3 data errors") });
  });

  it("does not judge a speed the rules did not judge", () => {
    expect(testLines(run({ mode: "disk_test", capture_facts: { disk_test: DISK_FACTS } }))[0]?.ok).toBeNull();
  });

  it("gives the network, CPU and memory tests a line each", () => {
    expect(testLines(run({ mode: "network_test", findings: [NET_OK], capture_facts: { network_test: NET_FACTS } }))).toEqual([
      {
        area: "Network",
        text: "Network, 1 min 59 s: no pings lost, replies from the internet in 15.5 ms, Wi-Fi signal 83%. The connection was steady while it was tested.",
        ok: true,
      },
    ]);
    expect(testLines(run({ mode: "stress", findings: [CPU_OK] }))).toEqual([
      { area: "Processor", text: "Processor: 5 min 1 s at full load on all 16 threads, no calculation errors.", ok: true },
    ]);
    expect(testLines(run({ mode: "memory_test", findings: [MEM_OK] }))).toEqual([
      { area: "Memory", text: "Memory: 12.4 GB tested 22 times over 3 min 6 s, no errors.", ok: true },
    ]);
  });

  it("reads an older network run's numbers from the finding", () => {
    const old = { ...NET_OK, evidence: { targets: { router: { sent: 60, lost: 6 }, "1.1.1.1": { sent: 60, lost: 0, median_ms: 20 } } } };
    const warn = finding("network.weak_wifi", "warning");
    expect(testLines(run({ mode: "network_test", findings: [old, warn] }))[0]).toEqual({
      area: "Network",
      text: "Network: 6 of 120 pings lost, replies from the internet in 20 ms.",
      ok: false,
    });
  });

  it("names errors from the CPU and memory tests", () => {
    const cpu = { ...CPU_OK, severity: "critical" as const, evidence: { ...CPU_OK.evidence, errors: 2 } };
    expect(testLines(run({ findings: [cpu] }))[0]).toMatchObject({ ok: false, text: expect.stringContaining("2 calculation errors (a working processor makes none)") });
    const mem = { ...MEM_OK, severity: "critical" as const, evidence: { ...MEM_OK.evidence, errors_total: 1 } };
    expect(testLines(run({ findings: [mem] }))[0]).toMatchObject({ ok: false, text: expect.stringContaining("1 error (working memory has none)") });
  });

  it("is empty for a run without bench tests", () => {
    expect(testLines(run({ findings: [STARTUP] }))).toEqual([]);
  });
});

describe("testDetails", () => {
  it("keeps the exact numbers, with plain labels and the short words explained", () => {
    const [storage] = testDetails(run({ mode: "disk_test", findings: [SLOW_DISK_OK], capture_facts: { disk_test: DISK_FACTS } }));
    expect(storage!.title).toBe("Storage test, drive C:");
    expect(storage!.rows).toContainEqual(["Reading large files", "2,677 MB/s"]);
    expect(storage!.rows).toContainEqual(["Small reads, one at a time (QD1)", "42.4 MB/s, 10,347 IOPS, typical 0.09 ms, slowest 1 in 100: 0.17 ms"]);
    expect(storage!.rows).toContainEqual(["Data read back and checked", "no errors"]);
    expect(storage!.note).toMatch(/IOPS: reads or writes per second/);
    const [network] = testDetails(run({ mode: "network_test", capture_facts: { network_test: NET_FACTS } }));
    expect(network!.rows[0]).toEqual(["Your router", "0 of 120 lost, typical 5 ms, slowest 1 in 20: 19 ms, jitter 3.8 ms"]);
    expect(network!.rows).toContainEqual(["Name lookups (DNS)", "5 done, none failed, typical 19.8 ms"]);
    expect(network!.note).toMatch(/Jitter/);
    const [cpu, memory] = testDetails(run({ findings: [CPU_OK, MEM_OK] }));
    expect(cpu!.rows).toContainEqual(["Processor power, highest", "114 W"]);
    expect(memory!.rows).toContainEqual(["Full passes", "22"]);
  });
});

describe("customerSummary", () => {
  const desktop = run({ verdict: "warning", findings: [DISK_ERRORS, STARTUP, MISSING], capture_facts: { safety: {} } });

  it("says what was found, done and recommended for the desktop", () => {
    const summary = customerSummary(desktop);
    expect(summary.verdict).toBe("Worth a look");
    expect(summary.found).toBe("We found 1 thing that needs attention: A drive reported errors.");
    expect(summary.did).toBe(
      "We ran a health check (Windows, drives, drivers, event logs) and the before-repair checks (encryption, activation, System Restore).",
    );
    // The errors were on a drive that is not connected: no backup warning.
    expect(summary.recommend).toBe('We recommend fixing the item under "Needs attention"; ask us if you would like us to do it.');
  });

  it("uses what the technician typed", () => {
    const summary = customerSummary(desktop, { work: "Reseated the SATA cable.\n\nDisabled 6 startup programs.", notes: "Bring the USB drive in." });
    expect(summary.did).toMatch(/event logs\) and .* Reseated the SATA cable. Disabled 6 startup programs.$/);
    expect(summary.recommend).toBe("Bring the USB drive in.");
  });

  it("asks for a backup when a drive inside the PC has a problem, and is plainer for a guest", () => {
    const failing = { ...DISK_ERRORS, severity: "critical" as const, evidence: { count: 9 } };
    const summary = customerSummary(run({ verdict: "critical", findings: [failing] }), { simple: true });
    expect(summary.found).toBe("We found 1 thing that needs attention, and it is urgent: A drive reported errors.");
    expect(summary.recommend).toBe("Have the urgent items fixed first. Back up your important files, since a drive problem can lose data.");
  });

  it("says no faults for the laptop, and counts the small things", () => {
    const summary = customerSummary(run({ findings: [FIRMWARE, NO_RESTORE, finding("os.restart_pending", "info")] }));
    expect(summary.found).toBe('We found no faults. 3 small things are under "Worth knowing".');
    expect(summary.recommend).toBe("Restart the PC (Start, Power, Restart) to finish the Windows updates.");
  });

  it("names the bench tests that came out normal", () => {
    const bench = run({ mode: "stress", findings: [CPU_OK, MEM_OK] });
    expect(customerSummary(bench).found).toBe("We found no faults: the processor and memory tests came out normal.");
    expect(customerSummary(bench).did).toBe("We ran a 5 min 1 s processor load test and a memory test.");
    expect(customerSummary(bench).recommend).toBe("Nothing needs fixing.");
    expect(testNames(run({ mode: "disk_test" }))).toEqual(["a storage speed and error test"]);
  });

  it("lists at most three things and says how many more", () => {
    const many = ["a", "b", "c", "d", "e"].map((code) => finding(`x.${code}`, "warning", { title: code.toUpperCase() }));
    expect(customerSummary(run({ findings: many })).found).toBe("We found 5 things that need attention: A; B; C; and 2 more.");
  });

  it("says what is gone since the first check", () => {
    const before = run({ captured_at: "2026-12-01T10:00:00Z", findings: [STARTUP, MISSING] });
    const after = run({ captured_at: "2026-12-02T10:00:00Z", findings: [] });
    expect(customerSummary(after, { before }).found).toBe("2 things found in the first check are gone. We found no faults.");
  });
});
