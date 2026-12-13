import { describe, expect, it } from "vitest";

import type { Finding } from "./api";
import { stepsPerFinding } from "./steps";

const finding = (code: string, next_checks: string[]): Finding =>
  ({ code, next_checks }) as unknown as Finding;

describe("stepsPerFinding", () => {
  it("lists a shared step once, at the first finding", () => {
    const out = stepsPerFinding([
      finding("a", ["Clean the dust.", "Check the cooler."]),
      finding("b", ["Check the  cooler.", "Replace the paste."]),
      finding("c", ["clean the dust.", "check the cooler."]),
    ]);
    expect(out).toEqual([
      { steps: ["Clean the dust.", "Check the cooler."], repeated: 0 },
      { steps: ["Replace the paste."], repeated: 1 },
      { steps: [], repeated: 2 },
    ]);
  });

  it("keeps a repeat inside one finding's own list once", () => {
    expect(stepsPerFinding([finding("a", ["One.", "One."])])).toEqual([{ steps: ["One."], repeated: 1 }]);
  });
});
