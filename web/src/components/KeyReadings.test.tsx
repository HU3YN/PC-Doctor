import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { RunDetail } from "../api";
import { KeyReadings, keyReadings, ruleStatus } from "./KeyReadings";

const limits = {
  cpu_temp_warn_c: 90,
  cpu_temp_crit_c: 100,
  gpu_temp_warn_c: 87,
  gpu_temp_crit_c: 95,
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
    expect(cpu).toMatchObject({ value: "101", status: "critical", against: "warning 90 °C, critical 100 °C" });
    // The meter runs to the critical limit (or the value, if higher) with a tick at the warning one.
    expect(cpu?.meter).toEqual({ value: 101, scale: 101, tick: 90 });
    expect(rows.find((row) => row.label === "Average FPS")?.against).toBe("screen runs at 144 Hz");
    expect(rows.find((row) => row.label === "1% low FPS")?.against).toBe(
      "stutter below 45% of the average (45 FPS)",
    );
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
});
