import { describe, expect, it } from "vitest";

import type { LiveTree } from "./api";
import {
  COMBINED_POWER,
  EMPTY_HISTORY,
  FALLBACK_LIMITS,
  TILES,
  current,
  extremes,
  filterTree,
  lastSeconds,
  limitWords,
  mergeHistory,
  meterScale,
  sensorNumber,
  thin,
  thinFrames,
  tileState,
  treeText,
  withFallback,
  type Row,
} from "./monitor";

const reading = (t: number, values: Record<string, number>) => ({ t, values });

describe("tileState", () => {
  it("judges a reading like the rules: at or over a limit counts", () => {
    expect(tileState(86.9, 87, 95)).toBe("passed");
    expect(tileState(87, 87, 95)).toBe("warning");
    expect(tileState(95, 87, 95)).toBe("critical");
  });
  it("a reading with only a warning limit is never critical", () => {
    expect(tileState(99, 95)).toBe("warning");
  });
  it("no limit is plain, no reading is nothing", () => {
    expect(tileState(4500)).toBe("plain");
    expect(tileState(null, 87, 95)).toBeNull();
    expect(tileState(Number.NaN, 87, 95)).toBeNull();
  });
  it("says the limits in words", () => {
    expect(limitWords("°C", 87, 95)).toBe("warning at 87, critical at 95 °C");
    expect(limitWords("%", 95)).toBe("warning from 95 %");
    expect(limitWords("MHz")).toBe("no limit in the analysis");
  });
});

describe("limits", () => {
  it("the server's limits win over the fallback copy", () => {
    const limits = withFallback({ gpu_temp_warn_c: 80 });
    expect(limits.gpu_temp_warn_c).toBe(80);
    expect(limits.cpu_temp_warn_c).toBe(FALLBACK_LIMITS.cpu_temp_warn_c);
    expect(withFallback(undefined)).toEqual(FALLBACK_LIMITS);
  });
  it("every tile limit has a fallback", () => {
    for (const tile of TILES) {
      if (tile.warn) expect(FALLBACK_LIMITS[tile.warn]).toBeTypeOf("number");
      if (tile.crit) expect(FALLBACK_LIMITS[tile.crit]).toBeTypeOf("number");
    }
  });
});

describe("history", () => {
  it("adds only new rows from each poll and keeps more than the server's buffer", () => {
    let history = mergeHistory(EMPTY_HISTORY, [reading(1, { cpu_temp_c: 50 }), reading(2, { cpu_temp_c: 60 })]);
    history = mergeHistory(history, [reading(2, { cpu_temp_c: 60 }), reading(3, { cpu_temp_c: 55 })]);
    expect(history.rows.map((row) => row.t)).toEqual([1, 2, 3]);
    // The server dropped its oldest rows: the page still has them.
    history = mergeHistory(history, [reading(3, { cpu_temp_c: 55 }), reading(4, { cpu_temp_c: 52 })]);
    expect(history.rows.map((row) => row.t)).toEqual([1, 2, 3, 4]);
  });
  it("continues after a new capture whose clock starts again", () => {
    let history = mergeHistory(EMPTY_HISTORY, [reading(100, { a: 1 }), reading(200, { a: 2 })]);
    // The buffer still holds the old capture, then the new one from 0.
    history = mergeHistory(history, [reading(100, { a: 1 }), reading(200, { a: 2 }), reading(0, { a: 3 }), reading(1, { a: 4 })]);
    expect(history.rows.map((row) => [row.t, row.a])).toEqual([
      [100, 1],
      [200, 2],
      [201, 3],
      [202, 4],
    ]);
    history = mergeHistory(history, [reading(200, { a: 2 }), reading(0, { a: 3 }), reading(1, { a: 4 }), reading(2, { a: 5 })]);
    expect(history.rows.map((row) => row.t)).toEqual([100, 200, 201, 202, 203]);
  });
  it("is bounded", () => {
    const many = Array.from({ length: 50 }, (_, i) => reading(i, { a: i }));
    expect(mergeHistory(EMPTY_HISTORY, many, 10).rows).toHaveLength(10);
  });
  it("adds CPU + GPU power only where both are read", () => {
    const history = mergeHistory(EMPTY_HISTORY, [
      reading(1, { cpu_power_w: 100.25, gpu_power_w: 250 }),
      reading(2, { cpu_power_w: 90 }),
    ]);
    expect(history.rows[0]![COMBINED_POWER]).toBe(350.3);
    expect(history.rows[1]![COMBINED_POWER]).toBeUndefined();
  });
});

describe("min and max", () => {
  const rows = [
    { t: 1, gpu_temp_c: 60 },
    { t: 2, gpu_temp_c: 75 },
    { t: 3 },
    { t: 4, gpu_temp_c: 70 },
  ] as Row[];
  it("tracks the lowest, highest and newest of a column", () => {
    expect(extremes(rows, "gpu_temp_c")).toEqual({ min: 60, max: 75, last: 70 });
  });
  it("a column never read has none, not zero", () => {
    expect(extremes(rows, "gpu_fan_rpm")).toBeNull();
    expect(current(rows, "gpu_fan_rpm")).toBeNull();
  });
  it("the current value skips a row without it but not a stale one", () => {
    expect(current(rows, "gpu_temp_c")).toBe(70);
    const stale = [...rows, ...Array.from({ length: 6 }, (_, i) => ({ t: 5 + i }) as Row)];
    expect(current(stale, "gpu_temp_c")).toBeNull();
  });
});

describe("windows and thinning", () => {
  const rows = Array.from({ length: 1000 }, (_, i) => ({ t: i, a: i % 2 === 0 ? 10 : 20 }) as Row);
  it("keeps the last 5 minutes", () => {
    const recent = lastSeconds(rows, 300);
    expect(recent[0]!.t).toBe(699);
    expect(recent[recent.length - 1]!.t).toBe(999);
  });
  it("thins by averaging, never inventing a missing column", () => {
    const thinned = thin(rows, 100);
    expect(thinned).toHaveLength(100);
    expect(thinned[0]!.a).toBe(15);
    expect(thin([{ t: 0 } as Row, { t: 1 } as Row, { t: 2, b: 4 } as Row], 1)[0]).toEqual({ t: 0, b: 4 });
  });
});

const TREE: LiveTree = {
  t: 10,
  hardware: [
    {
      name: "Ryzen 7",
      kind: "Cpu",
      sensors: [
        { name: "Core (Tctl)", type: "Temperature", value: 71.25, unit: "°C", min: 40, max: 80, avg: 65 },
        { name: "Package", type: "Power", value: 88, unit: "W", min: 20, max: 120, avg: 70 },
      ],
    },
    {
      name: "Nuvoton NCT6799D",
      kind: "SuperIO",
      sensors: [
        { name: "+12V", type: "Voltage", value: 12.096, unit: "V", min: 12.0, max: 12.2, avg: 12.1 },
        { name: "CPU Fan", type: "Fan", value: 1250, unit: "RPM", min: null, max: null, avg: null },
      ],
    },
  ],
};

describe("all sensors", () => {
  it("filters by text and by type, dropping empty groups", () => {
    expect(filterTree(TREE, "fan", "all").hardware.map((part) => part.sensors.map((s) => s.name))).toEqual([["CPU Fan"]]);
    expect(filterTree(TREE, "", "temp").hardware).toHaveLength(1);
    expect(filterTree(TREE, "", "volt").hardware[0]!.sensors[0]!.name).toBe("+12V");
    // A chip's name matches all its sensors.
    expect(filterTree(TREE, "ryzen", "all").hardware[0]!.sensors).toHaveLength(2);
    expect(filterTree(TREE, "nothing like it", "all").hardware).toEqual([]);
  });
  it("shows small numbers with more decimals", () => {
    expect(sensorNumber(12.096)).toBe("12.1");
    expect(sensorNumber(1.2345)).toBe("1.235");
    expect(sensorNumber(1250)).toBe("1,250");
    expect(sensorNumber(null)).toBe("-");
  });
  it("copies a lined-up text snapshot", () => {
    const text = treeText(TREE, new Date("2026-12-15T10:00:00Z"));
    expect(text).toContain("PC Doctor sensor snapshot, 2026-12-15 10:00:00 UTC");
    const lines = text.split("\n");
    const header = lines.find((line) => line.includes("Current"))!;
    const row = lines.find((line) => line.includes("Core (Tctl)"))!;
    expect(row).toContain("71.3 °C");
    expect(header.indexOf("Current") + "Current".length).toBe(row.indexOf("71.3 °C") + "71.3 °C".length);
    expect(lines.find((line) => line.includes("CPU Fan"))).toMatch(/1,250 RPM\s+-\s+-\s+-$/);
  });
});

describe("meter scale", () => {
  const spec = (key: string) => TILES.find((tile) => tile.key === key)!;

  it("ends a percentage at 100 even when it has a warning limit", () => {
    // RAM warns at 95%: the meter used to end at 104.5, so a full 100% showed as 96% across.
    expect(meterScale(spec("ram_used_pct"), 95, undefined, 80, 100)).toBe(100);
    expect(meterScale(spec("gpu_vram_used_pct"), 97, undefined, 50, 50)).toBe(100);
  });

  it("ends past the critical or warning limit, or the highest reading, otherwise", () => {
    expect(meterScale(spec("cpu_temp_c"), 90, 100, 70, 70)).toBeCloseTo(105);
    expect(meterScale(spec("cpu_power_w"), undefined, undefined, 200, 150)).toBeCloseTo(230);
    expect(meterScale(spec("cpu_power_w"), undefined, undefined, 0, 0)).toBe(1);
  });
});

describe("frame chart thinning", () => {
  it("keeps every frame when there are few", () => {
    const frames = [{ t: 0, ms: 16 }, { t: 0.016, ms: 17 }];
    expect(thinFrames(frames, 600)).toBe(frames);
  });

  it("keeps the slowest frame of each run, so a stutter still shows", () => {
    const frames = Array.from({ length: 6000 }, (_, i) => ({ t: i / 100, ms: i === 4321 ? 250 : 10 }));
    const out = thinFrames(frames, 600);
    expect(out.length).toBeLessThanOrEqual(600);
    expect(Math.max(...out.map((frame) => frame.ms))).toBe(250);
    expect(out.find((frame) => frame.ms === 250)!.t).toBeCloseTo(43.21);
  });
});
