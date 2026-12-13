import { describe, expect, it } from "vitest";

import type { Finding } from "../api";
import { pickStart } from "./StartHere";

const finding = (code: string, severity: Finding["severity"]): Finding => ({
  code,
  category: "other",
  severity,
  title: code,
  summary: "",
  next_checks: [`first step for ${code}`],
  evidence: {},
  error_codes: [],
});

describe("pickStart", () => {
  it("puts the cause before the symptom it explains", () => {
    // The analysis lists the blue screens first; the failed memory test explains them.
    const start = pickStart([finding("stability.bluescreen", "critical"), finding("memory.diagnostic_failed", "critical")]);
    expect(start?.code).toBe("memory.diagnostic_failed");
  });

  it("never puts a warning above a critical finding", () => {
    const start = pickStart([finding("memory.diagnostic_failed", "warning"), finding("performance.stutter", "critical")]);
    expect(start?.code).toBe("performance.stutter");
  });

  it("keeps the analysis order for codes it does not rank", () => {
    expect(pickStart([finding("new.rule_a", "warning"), finding("new.rule_b", "warning")])?.code).toBe("new.rule_a");
  });

  it("has nothing to start with when there are only notes", () => {
    expect(pickStart([finding("performance.gpu_limited", "info")])).toBeNull();
    expect(pickStart([])).toBeNull();
  });
});
