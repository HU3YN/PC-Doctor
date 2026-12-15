import { describe, expect, it } from "vitest";

import type { RunDetail } from "./api";
import { ABOUT_THE_SAME, compareRows, compareSummary, compareValues, compareWarnings, frameText, samePc } from "./compare";

describe("compareValues", () => {
  it("calls more FPS better and less FPS worse", () => {
    expect(compareValues(100, 112.5, "higher", "FPS")).toEqual({ diff: 12.5, text: "+12.5 FPS", verdict: "better" });
    expect(compareValues(100, 90, "higher", "FPS")).toMatchObject({ text: "-10 FPS", verdict: "worse" });
  });

  it("calls shorter frame times better and longer ones worse", () => {
    expect(compareValues(8.4, 6.1, "lower", "ms")).toMatchObject({ text: "-2.3 ms", verdict: "better" });
    expect(compareValues(6.1, 8.4, "lower", "ms")).toMatchObject({ text: "+2.3 ms", verdict: "worse" });
  });

  it("shows no change when a value is missing", () => {
    expect(compareValues(null, 50, "higher", "FPS")).toEqual({ diff: null, text: "-", verdict: null });
    expect(compareValues(50, undefined, "lower", "ms")).toEqual({ diff: null, text: "-", verdict: null });
  });

  it("gives loads a difference but no judgement", () => {
    expect(compareValues(60, 85, "none", "points")).toEqual({ diff: 25, text: "+25 points", verdict: null });
  });

  it("treats a difference that rounds to zero as the same", () => {
    expect(compareValues(60.01, 60.02, "higher", "FPS")).toMatchObject({ text: "no change", verdict: "same" });
    expect(compareValues(50, 50, "none", "points")).toMatchObject({ text: "no change", verdict: null });
  });
});

const stat = (avg: number, p95: number, max: number) => ({ label: "", unit: "", min: 0, avg, p95, max, samples: 10 });

function run(extra: Partial<RunDetail>): RunDetail {
  return {
    findings: [],
    device: { cpu: "Ryzen 7 7800X3D", gpu: "RTX 4070" },
    frame_stats: null,
    sensor_stats: {},
    rules_version: "1.0",
    ...extra,
  } as unknown as RunDetail;
}

describe("compareRows", () => {
  it("reads frame stats, sensors and the first display", () => {
    const a = run({
      frame_stats: { avg_fps: 200, fps_1pct_low: 90, hitch_count: 4 } as RunDetail["frame_stats"],
      sensor_stats: { gpu_temp_c: stat(60, 70, 74), gpu_load_pct: stat(99, 100, 100) },
      capture_facts: { displays: [{ refresh_hz: 164.9 }] },
    });
    const b = run({
      frame_stats: { avg_fps: 165, fps_1pct_low: 140, hitch_count: 0 } as RunDetail["frame_stats"],
      sensor_stats: { gpu_temp_c: stat(55, 62, 66), gpu_load_pct: stat(70, 80, 90) },
      capture_facts: { displays: [{ refresh_hz: 165 }] },
    });
    const rows = Object.fromEntries(compareRows(a, b).map((row) => [row.label, row]));
    expect(rows["Average FPS"]?.change.verdict).toBe("worse");
    expect(rows["1% low FPS"]?.change.verdict).toBe("better");
    expect(rows["Hitches (100 ms+)"]?.change).toMatchObject({ text: "-4", verdict: "better" });
    expect(rows["GPU temperature, peak"]?.change).toMatchObject({ text: "-8 °C", verdict: "better" });
    expect(rows["GPU load, average"]?.change).toMatchObject({ text: "-29 points", verdict: null });
    expect(rows["Screen refresh"]).toMatchObject({ a: 165, b: 165 });
    expect(rows["CPU temperature, peak"]?.change.text).toBe("-");
  });
});

describe("compareWarnings", () => {
  it("is quiet for the same PC, program and rules", () => {
    expect(compareWarnings(run({}), run({}))).toEqual([]);
  });

  it("warns about another PC, another program and other rules", () => {
    const a = run({ frame_stats: { application: "GTA5.exe" } as RunDetail["frame_stats"] });
    const b = run({
      device: { cpu: "Core i5-12400F", gpu: "RTX 4070" },
      frame_stats: { application: "cs2.exe" } as RunDetail["frame_stats"],
      rules_version: "1.1",
    });
    const text = compareWarnings(a, b).join("\n");
    expect(text).toMatch(/different PCs/);
    expect(text).toMatch(/different programs/);
    expect(text).toMatch(/different rules/);
    // A guest cannot analyse a run again; the guest wording does not ask them to.
    const guest = compareWarnings(a, b, true).join("\n");
    expect(guest).toMatch(/different versions of PC Doctor's rules/);
    expect(guest).not.toMatch(/Analyse/);
  });
});


describe("samePc", () => {
  const pc = (device: Record<string, string | null>) => run({ device });
  it("needs the same CPU and board, and allows a new GPU or more RAM", () => {
    const before = pc({ cpu: "Ryzen 7 9800X3D", gpu: "RTX 4070", motherboard: "ASUS X870", ram_gb: "32" });
    expect(samePc(before, pc({ cpu: "ryzen 7 9800x3d ", gpu: "RTX 5080", motherboard: "ASUS X870", ram_gb: "64" }))).toBe(true);
    expect(samePc(before, pc({ cpu: "Ryzen 7 9800X3D", gpu: "RTX 4070", motherboard: "MSI B650" }))).toBe(false);
    expect(samePc(before, pc({ cpu: "Core i5-12400F", gpu: "RTX 4070", motherboard: "ASUS X870" }))).toBe(false);
  });
  it("uses the PC model when there is no board name, and refuses with nothing to go on", () => {
    expect(samePc(pc({ cpu: "A", system: "Dell XPS 15" }), pc({ cpu: "A", system: "Dell XPS 15" }))).toBe(true);
    expect(samePc(pc({ cpu: "A", system: "Dell XPS 15" }), pc({ cpu: "A", system: "HP Envy" }))).toBe(false);
    expect(samePc(pc({ cpu: "A" }), pc({ cpu: "A" }))).toBe(false);
    expect(samePc(pc({ cpu: null }), pc({ cpu: null }))).toBe(false);
  });
});

describe("about the same", () => {
  it("calls an FPS change under 2% about the same", () => {
    expect(ABOUT_THE_SAME.fps.pct).toBe(2);
    expect(compareValues(100, 101.9, "higher", "FPS", ABOUT_THE_SAME.fps)).toMatchObject({ text: "+1.9 FPS", verdict: "same" });
    expect(compareValues(100, 98.1, "higher", "FPS", ABOUT_THE_SAME.fps)).toMatchObject({ verdict: "same" });
    expect(compareValues(100, 102, "higher", "FPS", ABOUT_THE_SAME.fps)).toMatchObject({ verdict: "better" });
    expect(compareValues(100, 97, "higher", "FPS", ABOUT_THE_SAME.fps)).toMatchObject({ verdict: "worse" });
  });

  it("calls a temperature change under 2 degrees about the same", () => {
    expect(compareValues(70, 71.9, "lower", "°C", ABOUT_THE_SAME.temperature)).toMatchObject({ verdict: "same" });
    expect(compareValues(70, 72, "lower", "°C", ABOUT_THE_SAME.temperature)).toMatchObject({ verdict: "worse" });
    expect(compareValues(70, 67.5, "lower", "°C", ABOUT_THE_SAME.temperature)).toMatchObject({ verdict: "better" });
  });

  it("applies the limits in the table, but not to hitch counts", () => {
    const a = run({
      frame_stats: { avg_fps: 171.4, fps_1pct_low: 52.7, hitch_count: 3, frame_time_median_ms: 5.55 } as RunDetail["frame_stats"],
      sensor_stats: { cpu_temp_c: stat(40, 45, 47.4) },
    });
    const b = run({
      frame_stats: { avg_fps: 173, fps_1pct_low: 121.1, hitch_count: 2, frame_time_median_ms: 5.6 } as RunDetail["frame_stats"],
      sensor_stats: { cpu_temp_c: stat(40, 45, 47.9) },
    });
    const rows = Object.fromEntries(compareRows(a, b).map((row) => [row.label, row.change.verdict]));
    expect(rows["Average FPS"]).toBe("same");
    expect(rows["1% low FPS"]).toBe("better");
    expect(rows["Median frame time"]).toBe("same");
    expect(rows["CPU temperature, peak"]).toBe("same");
    expect(rows["Hitches (100 ms+)"]).toBe("better");
  });
});

const finding = (code: string, title: string, severity = "warning", category = "storage") =>
  ({ code, title, severity, category, summary: "", next_checks: [], evidence: {}, error_codes: [] }) as RunDetail["findings"][number];

describe("compareSummary", () => {
  // The two real checks a reviewer compared: no faults before; after, disk
  // events and a stutter finding, while the frame numbers got better.
  const before = run({
    frame_stats: { application: "GTA5.exe", avg_fps: 171.366, fps_1pct_low: 52.706, hitch_count: 8 } as RunDetail["frame_stats"],
  });
  const after = run({
    findings: [
      finding("performance.stutter", "Stutter: 2 hitches of 100 ms or more, at 1:23 and 3:23", "warning", "performance"),
      finding("storage.io_errors", "4 disk error events in the event log"),
    ],
    frame_stats: { application: "GTA5.exe", avg_fps: 179.534, fps_1pct_low: 121.079, hitch_count: 2 } as RunDetail["frame_stats"],
  });

  it("lists what is new and gone by finding code, the most serious first", () => {
    const summary = compareSummary(before, after);
    expect(summary.added.map((f) => f.code)).toEqual(["performance.stutter", "storage.io_errors"]);
    expect(summary.gone).toEqual([]);
    expect(compareSummary(after, before).gone.map((f) => f.code)).toEqual(["performance.stutter", "storage.io_errors"]);
  });

  it("matches findings by code, not by title", () => {
    const a = run({ findings: [finding("storage.io_errors", "4 disk error events in the event log")] });
    const b = run({
      findings: [finding("storage.io_errors", "2 disk error events on the USB drive Backup"), finding("x.new", "New", "critical")],
    });
    const summary = compareSummary(a, b);
    expect(summary.kept.map((f) => f.title)).toEqual(["2 disk error events on the USB drive Backup"]);
    expect(summary.added.map((f) => f.code)).toEqual(["x.new"]);
    expect(summary.gone).toEqual([]);
  });

  it("says the frame rate got better, with the numbers that moved", () => {
    const summary = compareSummary(before, after);
    expect(summary.frame).toBe("better");
    expect(frameText(summary)).toBe("better (average 171 to 180 FPS, 1% low 52.7 to 121 FPS, hitches 8 to 2)");
    expect(frameText(compareSummary(after, before))).toMatch(/^worse \(average 180 to 171 FPS/);
  });

  it("calls small moves about the same and mixed moves mixed", () => {
    const fs = (avg: number, low: number, hitches: number) =>
      run({ frame_stats: { application: "x", avg_fps: avg, fps_1pct_low: low, hitch_count: hitches } as RunDetail["frame_stats"] });
    expect(frameText(compareSummary(fs(100, 60, 1), fs(101, 60.5, 1)))).toBe("about the same");
    const mixed = compareSummary(fs(100, 60, 1), fs(120, 50, 1));
    expect(mixed.frame).toBe("mixed");
    expect(frameText(mixed)).toBe("mixed (better: average 100 to 120 FPS; worse: 1% low 60 to 50 FPS)");
  });

  it("does not judge the frame rate without two captures of the same program", () => {
    expect(compareSummary(run({}), after)).toMatchObject({ frame: null, why: "no-frames" });
    const other = run({ frame_stats: { application: "cs2.exe", avg_fps: 300 } as RunDetail["frame_stats"] });
    const summary = compareSummary(before, other);
    expect(summary).toMatchObject({ frame: null, why: "other-program" });
    expect(frameText(summary)).toMatch(/different programs/);
  });
});
