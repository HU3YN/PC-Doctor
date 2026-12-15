import { afterEach, describe, expect, it } from "vitest";

import { STEPS, TEST_VERSION, fpsStats, perSecond, saveResult, savedResults, score, stepAt, summarize, type Frame } from "./gpuTest";

describe("load steps", () => {
  it("splits the time evenly and never adapts", () => {
    expect(stepAt(0, 80)).toBe(0);
    expect(stepAt(9.99, 80)).toBe(0);
    expect(stepAt(10, 80)).toBe(1);
    expect(stepAt(79.9, 80)).toBe(STEPS.length - 1);
    expect(stepAt(200, 80)).toBe(STEPS.length - 1);
    expect(STEPS).toHaveLength(8);
    expect([...STEPS].sort((a, b) => a - b)).toEqual(STEPS);
  });
});

describe("frame statistics", () => {
  it("averages over time and takes the slowest 1% for the low", () => {
    const ms = [...Array<number>(198).fill(10), 50, 100];
    const stats = fpsStats(ms);
    expect(stats.avgFps).toBeCloseTo(93.9, 1);
    expect(stats.low1Fps).toBeCloseTo(13.3, 1); // the 2 slowest of 200: 75 ms on average
  });
  it("takes at least one frame for the low", () => {
    expect(fpsStats([10, 20]).low1Fps).toBe(50);
  });
  it("nothing measured is zero, and bad numbers are left out", () => {
    expect(fpsStats([])).toEqual({ avgFps: 0, low1Fps: 0 });
    expect(fpsStats([Number.NaN, -1, 10])).toEqual({ avgFps: 100, low1Fps: 100 });
  });
});

describe("score", () => {
  it("is scene draws per second", () => {
    const frames: Frame[] = [
      { at: 0.1, ms: 100, draws: 1 },
      { at: 0.2, ms: 100, draws: 2 },
      { at: 0.3, ms: 100, draws: 3 },
    ];
    expect(score(frames, 2)).toBe(3);
    expect(score(frames, 0)).toBe(0);
  });
  it("a faster card draws more and scores higher at the same steps", () => {
    const run = (fps: number) => {
      const frames: Frame[] = [];
      for (let i = 1; i <= fps * 80; i += 1) {
        const at = i / fps;
        frames.push({ at, ms: 1000 / fps, draws: STEPS[stepAt(at, 80)]! });
      }
      return summarize(frames, 80);
    };
    const slow = run(30);
    const fast = run(60);
    expect(fast.score).toBeGreaterThan(slow.score);
    expect(fast.score).toBe(Math.round((60 * 10 * STEPS.reduce((a, b) => a + b, 0)) / 80));
    expect(fast.avgFps).toBe(60);
  });
  it("counts frames in each whole second, leaving out the cut-short last one", () => {
    const frames: Frame[] = [0.2, 0.5, 1.1, 1.2, 1.3, 2.05].map((at) => ({ at, ms: 10, draws: 1 }));
    expect(perSecond(frames, 80)).toEqual([
      { t: 0, fps: 2, step: 1 },
      { t: 1, fps: 3, step: 1 },
    ]);
  });
});

describe("kept results", () => {
  afterEach(() => window.localStorage.clear());
  const result = {
    at: "2026-12-15T10:00:00Z",
    version: TEST_VERSION,
    minutes: 1,
    seconds: 60,
    avgFps: 120,
    low1Fps: 90,
    score: 500,
    completed: true,
    renderer: "Some GPU",
  };
  it("keeps the newest ten, newest first", () => {
    for (let i = 0; i < 12; i += 1) saveResult({ ...result, score: i });
    const kept = savedResults();
    expect(kept).toHaveLength(10);
    expect(kept[0]!.score).toBe(11);
  });
  it("ignores broken or foreign storage", () => {
    window.localStorage.setItem("pcdoctor.gpuTest", "{not json");
    expect(savedResults()).toEqual([]);
    window.localStorage.setItem("pcdoctor.gpuTest", JSON.stringify([{ at: 1 }, result]));
    expect(savedResults()).toEqual([result]);
  });
  it("still works when storage throws", () => {
    const original = Object.getOwnPropertyDescriptor(window, "localStorage");
    Object.defineProperty(window, "localStorage", {
      configurable: true,
      get() {
        throw new Error("blocked");
      },
    });
    try {
      expect(savedResults()).toEqual([]);
      expect(saveResult(result)).toEqual([result]);
    } finally {
      if (original) Object.defineProperty(window, "localStorage", original);
    }
  });
});
