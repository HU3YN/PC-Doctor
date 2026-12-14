import { describe, expect, it } from "vitest";

import type { RunDetail } from "./api";
import { compareRows, compareValues, compareWarnings, samePc } from "./compare";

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
