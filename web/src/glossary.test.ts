import { describe, expect, it } from "vitest";

import { TERMS, termsIn } from "./glossary";

describe("termsIn", () => {
  it("finds only the terms that appear", () => {
    const found = termsIn(["Turn XMP/EXPO off in the BIOS and retest.", "1% low is 48 FPS"]).map((t) => t.term);
    expect(found).toEqual(["1% low", "BIOS", "XMP / EXPO", "FPS"]);
  });

  it("does not match inside other words or the wrong case", () => {
    expect(termsIn(["a smart move", "biosphere", "expose the slot"])).toEqual([]);
  });

  it("explains the bench tests' short words", () => {
    const found = termsIn(["random 4 KiB read (QD1) 42 MB/s (10347 IOPS)", "jitter 3.8 ms over 120 pings, DNS 19 ms"]).map((t) => t.term);
    expect(found).toEqual(["MB/s", "ms (milliseconds)", "Ping", "Jitter", "IOPS", "Queue depth (QD1, QD32)", "DNS"]);
    expect(termsIn(["sums", "MB/second", "qd"])).toEqual([]);
  });

  it("has one entry per term, each with a meaning", () => {
    expect(new Set(TERMS.map((t) => t.term)).size).toBe(TERMS.length);
    for (const entry of TERMS) expect(entry.meaning.length).toBeGreaterThan(10);
  });
});
