import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { RunDetail } from "../api";
import { KeyReadings, keyReadings, ruleStatus, shareVerdict } from "./KeyReadings";

const limits = {
  cpu_temp_warn_c: 90,
  cpu_temp_crit_c: 100,
  cpu_temp_sustained_c: 85,
  cpu_temp_sustained_share: 0.25,
  gpu_temp_warn_c: 87,
  gpu_temp_crit_c: 95,
  gpu_hotspot_warn_c: 100,
  gpu_hotspot_crit_c: 110,
  stutter_low_ratio_warn: 0.45,
  stutter_spikes_per_min_warn: 4,
  ram_used_warn_pct: 95,
};

const stat = (max: number, p95 = max) => ({ label: "", unit: "", min: 0, avg: 0, p95, max, samples: 10 });

const run = {
  findings: [
    {
      code: "thermal.cpu_hot",
      category: "thermal",
      severity: "critical",
      title: "",
      summary: "",
      next_checks: [],
      evidence: {},
      error_codes: [],
    },
  ],
  checks: [
    { code: "thermal.cpu_hot", category: "thermal", title: "CPU temperature", status: "found" },
    { code: "thermal.gpu_hot", category: "thermal", title: "GPU temperature", status: "passed" },
  ],
  frame_stats: { avg_fps: 100, fps_1pct_low: 60, spikes_per_min: 1.2 },
  sensor_stats: { cpu_temp_c: stat(101), gpu_temp_c: stat(70), ram_used_pct: stat(99, 80) },
  capture_facts: { displays: [{ refresh_hz: 143 }] },
} as unknown as RunDetail;

describe("ruleStatus", () => {
  it("takes the finding's severity, then the check, else not checked", () => {
    expect(ruleStatus("thermal.cpu_hot", run.findings, run.checks).status).toBe("critical");
    expect(ruleStatus("thermal.gpu_hot", run.findings, run.checks).status).toBe("passed");
    expect(ruleStatus("performance.stutter", run.findings, run.checks)).toEqual({
      status: "dash",
      word: "Not checked",
    });
  });
});

describe("keyReadings", () => {
  it("uses the API's limits and the analyzer's results", () => {
    const rows = keyReadings(run, limits);
    const cpu = rows.find((row) => row.label === "CPU temperature, peak");
    expect(cpu).toMatchObject({
      value: "101",
      status: "critical",
      against: "warning at 90 °C, or 85 °C for 25% of the run; critical at 100 °C",
    });
    // The meter runs to the critical limit (or the value, if higher) with a tick at the warning one.
    expect(cpu?.meter).toEqual({ value: 101, scale: 101, tick: 90 });
    expect(rows.find((row) => row.label === "Average FPS")?.against).toBe("screen runs at 144 Hz");
    expect(rows.find((row) => row.label === "1% low FPS")?.against).toBe("a problem below 45 FPS (45% of the average)");
    // RAM is judged on the 95th percentile, like the rule, not the peak.
    expect(rows.find((row) => row.label.startsWith("RAM"))?.value).toBe("80");
  });

  it("shows a dash, not a made-up number, when a limit is missing", () => {
    const rows = keyReadings(run, {});
    expect(rows.find((row) => row.label === "CPU temperature, peak")?.against).toBe("-");
  });

  it("renders status as an icon and a word", () => {
    render(<KeyReadings run={run} limits={limits} />);
    expect(screen.getByText("Critical")).toBeInTheDocument();
    expect(screen.getAllByText("OK").length).toBeGreaterThan(0);
  });

  it("tells the old-rules line only for runs judged with older rules", () => {
    const { rerender } = render(<KeyReadings run={run} limits={limits} />);
    expect(screen.queryByText(/Judged with older rules/)).toBeNull();
    rerender(<KeyReadings run={{ ...run, rules_outdated: true }} limits={limits} />);
    expect(screen.getByText("Judged with older rules. The limits shown are today's.")).toBeInTheDocument();
  });
});

const finding = (code: string, severity: string) => ({
  code,
  category: "",
  severity,
  title: "",
  summary: "",
  next_checks: [],
  evidence: {},
  error_codes: [],
});

const shared = (over: Partial<RunDetail>) =>
  ({
    findings: [],
    checks: [],
    frame_stats: null,
    sensor_stats: {},
    capture_facts: null,
    rules_outdated: false,
    ...over,
  }) as unknown as RunDetail;

const pick = (rows: ReturnType<typeof keyReadings>, label: string) => rows.find((row) => row.label === label);

describe("readings that share one rule", () => {
  const stutterFound = {
    findings: [finding("performance.stutter", "warning")],
    checks: [
      {
        code: "performance.stutter",
        category: "performance",
        title: "",
        status: "found",
      },
    ],
  } as Partial<RunDetail>;

  it("gives the stutter warning only to the reading that set it off", () => {
    // Spikes over the limit, 1% low fine (60% of the average).
    const rows = keyReadings(
      shared({
        ...stutterFound,
        frame_stats: {
          avg_fps: 100,
          fps_1pct_low: 60,
          spikes_per_min: 5,
        } as never,
      }),
      limits,
    );
    expect(pick(rows, "Frame-time spikes")?.status).toBe("warning");
    expect(pick(rows, "1% low FPS")?.status).toBe("passed");

    // 1% low under 45% of the average, spikes under the limit.
    const low = keyReadings(
      shared({
        ...stutterFound,
        frame_stats: {
          avg_fps: 100,
          fps_1pct_low: 40,
          spikes_per_min: 1,
        } as never,
      }),
      limits,
    );
    expect(pick(low, "1% low FPS")?.status).toBe("warning");
    expect(pick(low, "Frame-time spikes")?.status).toBe("passed");
  });

  it("gives the warning to the hitch reading when hitches at separate times set it off", () => {
    // The owner's eleventh run (2026-12-08): 180 FPS average, 1% low 121,
    // 1.1 spikes a minute, two hitches two minutes apart.
    const apart = { ...finding("performance.stutter", "warning"), evidence: { hitches_apart_at_s: [82.7, 203.3] } } as never;
    const rows = keyReadings(
      shared({
        ...stutterFound,
        findings: [apart],
        frame_stats: { avg_fps: 180, fps_1pct_low: 121, spikes_per_min: 1.1, hitch_count: 2 } as never,
      }),
      limits,
    );
    expect(pick(rows, "Hitches of 0.1 s or more")?.status).toBe("warning");
    expect(pick(rows, "Hitches of 0.1 s or more")?.value).toBe("2");
    expect(pick(rows, "1% low FPS")?.status).toBe("passed");
    expect(pick(rows, "Frame-time spikes")?.status).toBe("passed");
  });

  it("uses the rule's comparisons at the limits: spikes >=, 1% low strictly below", () => {
    const rows = keyReadings(
      shared({
        ...stutterFound,
        frame_stats: {
          avg_fps: 100,
          fps_1pct_low: 45,
          spikes_per_min: 4,
        } as never,
      }),
      limits,
    );
    expect(pick(rows, "Frame-time spikes")?.status).toBe("warning");
    expect(pick(rows, "1% low FPS")?.status).toBe("passed");
  });

  it("does not judge the 1% low when the average is under 20 FPS", () => {
    const frames = { avg_fps: 15, fps_1pct_low: 3, spikes_per_min: 6 } as never;
    const rows = keyReadings(shared({ ...stutterFound, frame_stats: frames }), limits);
    expect(pick(rows, "1% low FPS")).toMatchObject({
      status: "dash",
      word: "Not judged",
    });
    expect(pick(rows, "1% low FPS")?.against).toBe("not judged when the average is under 20 FPS");
    expect(pick(rows, "1% low FPS")?.meter?.tick).toBeUndefined();
    expect(pick(rows, "Frame-time spikes")?.status).toBe("warning");

    const passed = keyReadings(
      shared({
        checks: [
          {
            code: "performance.stutter",
            category: "performance",
            title: "",
            status: "passed",
          },
        ],
        frame_stats: {
          avg_fps: 15,
          fps_1pct_low: 3,
          spikes_per_min: 1,
        } as never,
      }),
      limits,
    );
    expect(pick(passed, "1% low FPS")?.word).toBe("Not judged");
    expect(pick(passed, "Frame-time spikes")?.status).toBe("passed");
  });

  it("keeps Not checked when the stutter rule did not run", () => {
    const rows = keyReadings(
      shared({
        checks: [
          {
            code: "performance.stutter",
            category: "performance",
            title: "",
            status: "no_data",
          },
        ],
        frame_stats: {
          avg_fps: 100,
          fps_1pct_low: 10,
          spikes_per_min: 9,
        } as never,
      }),
      limits,
    );
    expect(pick(rows, "1% low FPS")).toMatchObject({
      status: "dash",
      word: "Not checked",
    });
    expect(pick(rows, "Frame-time spikes")).toMatchObject({
      status: "dash",
      word: "Not checked",
    });
  });

  it("splits the GPU verdict between the core and the hot spot, each at its own level", () => {
    const gpuHot = (severity: string, core: number, spot: number) =>
      keyReadings(
        shared({
          findings: [finding("thermal.gpu_hot", severity)] as never,
          checks: [
            {
              code: "thermal.gpu_hot",
              category: "thermal",
              title: "",
              status: "found",
            },
          ],
          sensor_stats: { gpu_temp_c: stat(core), gpu_hotspot_c: stat(spot) },
        }),
        limits,
      );
    let rows = gpuHot("warning", 70, 100); // hot spot at its warning limit (>=)
    expect(pick(rows, "GPU temperature, peak")?.status).toBe("passed");
    expect(pick(rows, "GPU hot spot, peak")?.status).toBe("warning");
    rows = gpuHot("critical", 88, 110); // core warns, hot spot critical
    expect(pick(rows, "GPU temperature, peak")?.status).toBe("warning");
    expect(pick(rows, "GPU hot spot, peak")?.status).toBe("critical");
    rows = gpuHot("critical", 96, 90);
    expect(pick(rows, "GPU temperature, peak")?.status).toBe("critical");
    expect(pick(rows, "GPU hot spot, peak")?.status).toBe("passed");
  });

  it("keeps the rule's verdict on every reading when the numbers do not explain it", () => {
    // e.g. an old run judged with other limits: do not hide the finding.
    expect(shareVerdict({ status: "warning" }, [null, null])).toEqual([{ status: "warning" }, { status: "warning" }]);
    expect(shareVerdict({ status: "warning" }, ["warning", undefined])).toEqual([
      { status: "warning" },
      { status: "warning" },
    ]);
    // Never above the rule's own severity.
    expect(shareVerdict({ status: "warning" }, ["critical", null])).toEqual([
      { status: "warning" },
      { status: "passed" },
    ]);
  });
});
