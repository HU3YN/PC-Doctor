import { beforeEach, describe, expect, it } from "vitest";

import { earlierCheck, forgetChecks, myChecks, rememberCheck } from "./myChecks";

describe("myChecks", () => {
  beforeEach(() => window.localStorage.clear());

  it("remembers checks, newest first, once each", () => {
    rememberCheck({ key: "a", at: "2026-12-01T10:00:00Z" });
    rememberCheck({ key: "b", at: "2026-12-02T10:00:00Z" });
    rememberCheck({ key: "a", at: "2026-12-01T10:00:00Z" });
    expect(myChecks().map((check) => check.key)).toEqual(["a", "b"]);
  });

  it("finds the newest earlier check, never the same one", () => {
    rememberCheck({ key: "old", at: "2026-12-01T10:00:00Z" });
    rememberCheck({ key: "mid", at: "2026-12-05T10:00:00Z" });
    rememberCheck({ key: "now", at: "2026-12-09T10:00:00Z" });
    expect(earlierCheck("now", "2026-12-09T10:00:00Z")?.key).toBe("mid");
    expect(earlierCheck("old", "2026-12-01T10:00:00Z")).toBeUndefined();
  });

  it("forgets everything on request", () => {
    rememberCheck({ key: "a", at: "2026-12-01T10:00:00Z" });
    forgetChecks();
    expect(myChecks()).toEqual([]);
  });

  it("ignores damaged storage", () => {
    window.localStorage.setItem("pcdoctor.myChecks", "{not json");
    expect(myChecks()).toEqual([]);
    window.localStorage.setItem("pcdoctor.myChecks", JSON.stringify([{ key: 1 }, { key: "x", at: "soon" }]));
    expect(myChecks()).toEqual([]);
  });
});
