import { describe, expect, it } from "vitest";

import type { Finding, RunDetail } from "./api";
import { checkCounts, firstSentence, inOrder, keyReadings, pcRows, reportChanges, reportGroups, testsRun } from "./report";

const stat = (avg: number, p95: number, max: number, unit = "°C") => ({ label: "", unit, min: 0, avg, p95, max, samples: 10 });

function finding(code: string, severity: Finding["severity"], extra: Partial<Finding> = {}): Finding {
  return { code, category: "cpu", severity, title: code, summary: `${code} summary.`, next_checks: [], evidence: {}, error_codes: [], ...extra };
}

function run(extra: Partial<RunDetail>): RunDetail {
  return {
    id: "r1",
    created_at: "2026-12-10T10:00:00Z",
    captured_at: null,
    mode: "quick",
    findings: [],
    checks: [],
    device: { cpu: "Ryzen 5 5600", gpu: "RTX 3060", motherboard: "B550", os: "Windows 11 Pro" },
    ram_gb: 16,
    frame_stats: null,
    sensor_stats: {},
    rules_version: "2026.12.13",
    ...extra,
  } as unknown as RunDetail;
}

describe("firstSentence", () => {
  it("stops at the first full stop before a new sentence", () => {
    expect(firstSentence("The CPU ran hot. Clean the cooler.")).toBe("The CPU ran hot.");
  });

  it("does not stop inside a number or before a lower-case word", () => {
    expect(firstSentence("It wrote 1.5 GB, e.g. the free RAM. Then more.")).toBe("It wrote 1.5 GB, e.g. the free RAM.");
  });

  it("keeps a summary of one sentence whole, tidied", () => {
    expect(firstSentence("  One   sentence without a stop ")).toBe("One sentence without a stop");
  });
});

describe("reportGroups", () => {
  it("splits findings into needs fixing and worth knowing, and lists passed checks", () => {
    const groups = reportGroups(
      run({
        findings: [finding("note", "info"), finding("warn", "warning"), finding("crit", "critical")],
        checks: [
          { code: "a", category: "x", title: "Disk health", status: "passed" },
          { code: "b", category: "x", title: "Temperatures", status: "found" },
          { code: "c", category: "x", title: "Frame times", status: "no_data" },
        ],
      }),
    );
    expect(groups.needsFixing.map((f) => f.code)).toEqual(["crit", "warn"]);
    expect(groups.worthKnowing.map((f) => f.code)).toEqual(["note"]);
    expect(groups.fine).toEqual(["Disk health"]);
  });
});

describe("testsRun", () => {
  it("names the check and the load and memory tests found in the run", () => {
    const tests = testsRun(
      run({
        findings: [
          finding("cpu.stress_errors", "info", { evidence: { kind: "cpu", seconds: 600, errors: 0, units_per_second: 12345 } }),
          finding("memory.test_errors", "critical", { evidence: { gb_tested: 12.5, passes_completed: 1, errors_total: 3 } }),
        ],
      }),
    );
    expect(tests).toEqual([
      "Quick health check: Windows, drives, event logs, drivers and temperatures",
      "CPU load test: 10 min, no calculation errors",
      "Memory test: 12.5 GB tested, 1 full pass, 3 errors",
    ]);
    // A clean run says how long it ran: one pass takes seconds on a modern PC.
    const clean = testsRun(
      run({
        findings: [
          finding("memory.test_errors", "info", {
            evidence: { gb_tested: 14.1, passes_completed: 19, duration_seconds: 184.2, errors_total: 0 },
          }),
        ],
      }),
    );
    expect(clean).toContain("Memory test: 14.1 GB tested, 19 full passes, in 3 min 4 s, no errors");
  });

  it("names the disk test and the network test, with or without their numbers", () => {
    expect(testsRun(run({ mode: "disk_test", capture_facts: { disk_test: { drive_letter: "D", verify_errors: 0 } } }))).toEqual([
      "Disk test: drive D:, read and write speeds, no data errors",
    ]);
    expect(testsRun(run({ mode: "disk_test" }))).toEqual(["Disk test: read and write speeds"]);
    expect(testsRun(run({ mode: "network_test", capture_facts: { network_test: { seconds: 120.3 } } }))).toEqual([
      "Network test: 2 min, pings to the router and the internet, DNS times",
    ]);
  });

  it("names the before-repair checks when the run has them", () => {
    expect(testsRun(run({ mode: "quick", capture_facts: { safety: { secure_boot: true } } }))).toEqual([
      "Quick health check: Windows, drives, event logs, drivers and temperatures",
      "Before the repair: drive encryption (BitLocker), Windows activation, System Restore, TPM and Secure Boot",
    ]);
  });

  it("says power test and game capture", () => {
    const tests = testsRun(
      run({
        mode: "capture",
        frame_stats: { duration_s: 300, application: "Cyberpunk2077.exe" } as RunDetail["frame_stats"],
        findings: [finding("cpu.stress_errors", "critical", { evidence: { kind: "power", seconds: 45, errors: 2 } })],
      }),
    );
    expect(tests[0]).toBe("Game capture: 5 min of Cyberpunk2077.exe, with temperatures and loads");
    expect(tests[1]).toBe("Power test: 45 s, 2 calculation errors");
  });

  it("ignores evidence that is not a number", () => {
    const tests = testsRun(run({ mode: "", findings: [finding("memory.test_errors", "info", { evidence: { gb_tested: "lots" } })] }));
    expect(tests).toEqual(["Memory test"]);
  });
});

describe("checkCounts", () => {
  it("counts what ran and what had no data", () => {
    const text = checkCounts(
      run({
        checks: [
          { code: "a", category: "x", title: "A", status: "passed" },
          { code: "b", category: "x", title: "B", status: "found" },
          { code: "c", category: "x", title: "C", status: "no_data" },
        ],
      }),
    );
    expect(text).toBe("2 checks ran: 1 passed, 1 found something. 1 had no data in this run and did not run.");
  });
});

describe("keyReadings and pcRows", () => {
  it("lists only the readings the run has", () => {
    const readings = keyReadings(run({ sensor_stats: { cpu_temp_c: stat(61.2, 80, 88) } }));
    expect(readings).toEqual([{ label: "CPU temperature", value: "88 °C highest, 61.2 average" }]);
    expect(keyReadings(run({}))).toEqual([]);
  });

  it("gives the CPU load test score with its load test version", () => {
    const score = (evidence: Record<string, unknown>) =>
      keyReadings(run({ findings: [finding("cpu.stress_errors", "info", { evidence })] })).find((r) => r.label === "CPU load test score")?.value;
    expect(score({ units_per_second: 18234.4, load_version: 2 })).toBe("18,234 work units per second (load test version 2)");
    expect(score({ units_per_second: 66613.5 })).toBe("66,614 work units per second");
  });

  it("leaves out parts that are not known", () => {
    expect(pcRows(run({ device: { cpu: "Ryzen 5 5600", gpu: "", os: null }, ram_gb: null }))).toEqual([["CPU", "Ryzen 5 5600"]]);
    expect(pcRows(run({})).map(([label]) => label)).toEqual(["CPU", "GPU", "RAM", "Board", "Windows"]);
  });
});

describe("reportChanges", () => {
  it("lists what was fixed, what is new and readings that moved", () => {
    const before = run({
      captured_at: "2026-12-01T10:00:00Z",
      findings: [finding("thermal.cpu_hot", "critical"), finding("disk.smart", "warning")],
      sensor_stats: { cpu_temp_c: stat(80, 90, 96) },
    });
    const after = run({
      captured_at: "2026-12-02T10:00:00Z",
      findings: [finding("disk.smart", "warning"), finding("os.restart_pending", "info")],
      sensor_stats: { cpu_temp_c: stat(60, 70, 74) },
    });
    const changes = reportChanges(before, after);
    expect(changes.fixed.map((f) => f.code)).toEqual(["thermal.cpu_hot"]);
    expect(changes.added.map((f) => f.code)).toEqual(["os.restart_pending"]);
    expect(changes.still.map((f) => f.code)).toEqual(["disk.smart"]);
    expect(changes.readings).toEqual(["CPU temperature, peak: 96 to 74 °C (better)"]);
    expect(inOrder(after, before)).toEqual([before, after]);
  });
});
