import { describe, expect, it } from "vitest";

import {
  EMPTY_LIVE_HISTORY,
  SAMPLES_KEPT,
  aboutTime,
  addSample,
  cleanDrive,
  clock,
  currentProgress,
  estimateSeconds,
  figures,
  isThisPc,
  optionsFor,
  outcomeOf,
  pageMode,
  pollEvery,
  safeRunUrl,
  smooth,
  workupPercent,
} from "./bench";
import { ADMIN, CPU, DONE, IDLE, UNAVAILABLE, WORKUP, WORKUP_DONE, job, progress } from "./benchFixtures";

const LIMITS = { cpuWarn: 90, cpuCrit: 100 };

describe("bench options", () => {
  it("sends only what the window accepts", () => {
    expect(optionsFor("disk", { drive: " d: ", size_mb: 4096 })).toEqual({ drive: "D", size_mb: 4096 });
    expect(optionsFor("disk", { drive: "CD" })).toBeNull();
    expect(optionsFor("disk", { drive: "1" })).toBeNull();
    expect(optionsFor("network", { seconds: 999 })).toEqual({ seconds: 120 });
    expect(optionsFor("cpu", { seconds: 900, temps: false })).toEqual({ seconds: 900, temps: false });
    expect(optionsFor("power", {})).toEqual({ seconds: 300, temps: true });
    expect(optionsFor("memory", { duration: "Standard" })).toEqual({ duration: "Standard" });
    expect(optionsFor("check", { seconds: 60 })).toEqual({});
    expect(optionsFor("monitor", { drive: "C" })).toEqual({});
  });

  it("keeps workup steps in the window's order and refuses none", () => {
    expect(optionsFor("workup", { steps: ["memory", "check"], temps: false })).toEqual({ steps: ["check", "memory"], temps: false });
    expect(optionsFor("workup", { steps: [] })).toBeNull();
  });

  it("reads a drive letter", () => {
    expect(cleanDrive("e")).toBe("E");
    expect(cleanDrive("E:\\")).toBe("E");
    expect(cleanDrive("")).toBeNull();
  });

  it("estimates time from the window's own figures", () => {
    expect(estimateSeconds("disk", { size_mb: 4096 })).toBe(300);
    expect(estimateSeconds("cpu", { seconds: 600 })).toBe(660);
    expect(estimateSeconds("memory", { duration: "Standard" })).toBe(960);
    expect(estimateSeconds("workup", { steps: ["check", "memory"] })).toBe(360);
    expect(estimateSeconds("monitor", {})).toBeNull();
    expect(aboutTime(null)).toBe("Runs until you stop it");
    expect(aboutTime(20)).toBe("About 1 minute");
    expect(aboutTime(660)).toBe("About 11 minutes");
    expect(aboutTime(5400)).toBe("About 1 h 30 min");
  });

  it("formats a clock", () => {
    expect(clock(7)).toBe("0:07");
    expect(clock(245.9)).toBe("4:05");
    expect(clock(3723)).toBe("1:02:03");
    expect(clock(null)).toBe("-");
    expect(clock(-5)).toBe("0:00");
  });
});

describe("bench status", () => {
  it("polls every second while busy, every 5 idle, never hidden", () => {
    expect(pollEvery(CPU, false)).toBe(1000);
    expect(pollEvery(IDLE, false)).toBe(5000);
    expect(pollEvery(undefined, false)).toBe(5000);
    expect(pollEvery(CPU, true)).toBe(false);
  });

  it("polls every second right after a start until the window shows it", () => {
    const asked = { id: "job-1", at: 1000 };
    // The window reads requests every second: waiting 5 s showed nothing.
    expect(pollEvery(IDLE, false, asked, 2000)).toBe(1000);
    expect(pollEvery(DONE, false, { id: "other", at: 1000 }, 2000)).toBe(1000);
    // Shown (CPU and DONE are job-1): back to the usual pace.
    expect(pollEvery(DONE, false, asked, 2000)).toBe(5000);
    // Never shown (the window dropped it): not for ever.
    expect(pollEvery(IDLE, false, asked, 1000 + 16000)).toBe(5000);
    expect(pollEvery(IDLE, true, asked, 2000)).toBe(false);
  });

  it("knows this PC from another", () => {
    expect(isThisPc("127.0.0.1")).toBe(true);
    expect(isThisPc("localhost")).toBe(true);
    expect(isThisPc("[::1]")).toBe(true);
    expect(isThisPc("192.168.1.20")).toBe(false);
    expect(isThisPc("127.0.0.1.evil.example")).toBe(false);
  });

  it("trusts only plain run links", () => {
    expect(safeRunUrl("/runs/abc_1-2")).toBe("/runs/abc_1-2");
    expect(safeRunUrl("https://evil.example/runs/a")).toBeNull();
    expect(safeRunUrl("/runs/../account")).toBeNull();
    expect(safeRunUrl("//evil.example")).toBeNull();
    expect(safeRunUrl(null)).toBeNull();
  });

  it("picks what the page shows", () => {
    expect(pageMode(undefined, null)).toBe("unavailable");
    expect(pageMode(UNAVAILABLE, null)).toBe("unavailable");
    expect(pageMode(IDLE, null)).toBe("idle");
    expect(pageMode(CPU, null)).toBe("active");
    expect(pageMode(ADMIN, null)).toBe("active");
    expect(pageMode(DONE, null)).toBe("finished");
    expect(pageMode(DONE, "job-1")).toBe("idle");
  });

  it("follows the running workup step", () => {
    const workup = WORKUP.status!.job!;
    const { progress: now, step } = currentProgress(workup);
    expect(step).toBe(2);
    expect(now?.live?.cpu_temp_c).toBe(81);
    expect(workupPercent(workup)).toBeCloseTo(62.5);
    expect(workupPercent(CPU.status!.job!)).toBeNull();
  });

  it("moves the clock on between polls without running ahead", () => {
    const p = progress("cpu", { percent: 50, elapsed_s: 100, remaining_s: 100 });
    expect(smooth(p, 0)).toEqual({ elapsed: 100, remaining: 100, percent: 50 });
    const later = smooth(p, 2000);
    expect(later.elapsed).toBe(102);
    expect(later.remaining).toBe(98);
    expect(later.percent).toBeCloseTo(51);
    // a poll that never comes back does not push the bar on forever
    expect(smooth(p, 60000).elapsed).toBe(105);
    const nearly = progress("cpu", { percent: 99, elapsed_s: 100, remaining_s: 1 });
    expect(smooth(nearly, 5000).percent).toBe(99.5);
    expect(smooth(null, 1000)).toEqual({ elapsed: 0, remaining: null, percent: null });
    const done = progress("cpu", { percent: 100, elapsed_s: 300, remaining_s: 0, done: true });
    expect(smooth(done, 4000).elapsed).toBe(300);
  });

  it("names the outcome", () => {
    expect(outcomeOf(DONE.status!.job!).word).toBe("Finished");
    expect(outcomeOf(WORKUP_DONE.status!.job!).word).toBe("Finished, with a failed step");
    expect(outcomeOf(job({ state: "stopped" })).tone).toBe("warning");
    expect(outcomeOf(job({ state: "failed" })).tone).toBe("critical");
  });
});

describe("bench live numbers", () => {
  it("shows CPU numbers with the temperature judged against the limits", () => {
    const list = figures("cpu", { cpu_temp_c: 92, cpu_power_w: 140, cpu_clock_mhz: 4850, units_per_s: 1000, errors: 0, threads: 16 }, LIMITS);
    expect(list.map((f) => f.key)).toEqual(["cpu_temp_c", "cpu_power_w", "errors", "cpu_clock_mhz", "units_per_s"]);
    expect(list[0]?.tone).toBe("warning");
    expect(list[3]?.value).toBeCloseTo(4.85);
    expect(list[2]?.tone).toBe("ok");
    expect(figures("cpu", { cpu_temp_c: 101, errors: 3 }, LIMITS)[2]?.tone).toBe("critical");
    expect(figures("cpu", { cpu_temp_c: null }, LIMITS)[0]?.sub).toBe("Not read on this PC");
  });

  it("drops numbers that are not finite", () => {
    expect(figures("disk", { mb_s: Number.NaN, iops: Infinity, test: "seq_read" }, LIMITS).map((f) => f.value)).toEqual([null, null, null, null]);
    expect(figures("disk", { test: "seq_read" }, LIMITS)[0]?.text).toBe("Sequential read");
  });

  it("shows memory passes as 2 of 3", () => {
    expect(figures("memory", { pass: 2, passes_min: 3 }, LIMITS)[0]?.text).toBe("2 of 3");
    expect(figures("memory", null, LIMITS)).toEqual([]);
  });

  it("keeps a rolling history per job and step, once per reading", () => {
    const a = progress("cpu", { elapsed_s: 1, live: { cpu_temp_c: 60 } });
    let h = addSample(EMPTY_LIVE_HISTORY, "j:1", a);
    h = addSample(h, "j:1", a); // the same file read twice
    h = addSample(h, "j:1", { ...a, elapsed_s: 2, live: { cpu_temp_c: 61, cpu_power_w: 100 } });
    expect(h.series.cpu_temp_c).toEqual([60, 61]);
    expect(h.series.cpu_power_w).toEqual([100]);
    expect(addSample(h, "j:2", a).series).toEqual({ cpu_temp_c: [60] });
    for (let i = 3; i < SAMPLES_KEPT + 20; i++) h = addSample(h, "j:1", { ...a, elapsed_s: i, live: { cpu_temp_c: i } });
    expect(h.series.cpu_temp_c).toHaveLength(SAMPLES_KEPT);
    const net = addSample(EMPTY_LIVE_HISTORY, "n", progress("network", { elapsed_s: 1, live: { targets: [{ name: "router", last_ms: 3, loss_pct: 0, median_ms: 3 }], wifi_signal_pct: 70 } }));
    expect(net.series).toEqual({ "ping:router": [3], wifi_signal_pct: [70] });
  });
});
