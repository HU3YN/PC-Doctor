import { describe, expect, it } from "vitest";

import { looksLikeStopCode } from "./lookup";

describe("looksLikeStopCode", () => {
  it("takes numbers and names in capitals as stop codes", () => {
    for (const code of ["0x124", "124", "0x0000007E", "VIDEO_TDR_FAILURE", "WHEA", " 0xEF "]) {
      expect(looksLikeStopCode(code)).toBe(true);
    }
  });
  it("takes everything else as words", () => {
    for (const words of ["my computer keeps freezing", "freezing", "restarts under load", "", "   "]) {
      expect(looksLikeStopCode(words)).toBe(false);
    }
  });
});
