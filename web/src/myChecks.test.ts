import { beforeEach, describe, expect, it } from "vitest";

import { beforeAndAfter, compareLink, forgetChecks, myChecks, otherChecks, rememberCheck } from "./myChecks";

describe("myChecks", () => {
  beforeEach(() => window.localStorage.clear());

  it("remembers checks, newest first, once each", () => {
    rememberCheck({ key: "a", at: "2026-12-01T10:00:00Z" });
    rememberCheck({ key: "b", at: "2026-12-02T10:00:00Z" });
    rememberCheck({ key: "a", at: "2026-12-01T10:00:00Z" });
    expect(myChecks().map((check) => check.key)).toEqual(["a", "b"]);
  });

  it("lists the other checks nearest in time first, earlier or later", () => {
    rememberCheck({ key: "old", at: "2026-12-01T10:00:00Z" });
    rememberCheck({ key: "mid", at: "2026-12-05T10:00:00Z" });
    rememberCheck({ key: "now", at: "2026-12-09T10:00:00Z" });
    expect(otherChecks("now", "2026-12-09T10:00:00Z").map((c) => c.key)).toEqual(["mid", "old"]);
    // The oldest check open: the later ones are offered, nearest first.
    expect(otherChecks("old", "2026-12-01T10:00:00Z").map((c) => c.key)).toEqual(["mid", "now"]);
    expect(otherChecks("mid", "2026-12-05T10:00:00Z").map((c) => c.key)).toEqual(["old", "now"]);
  });

  it("always puts the older check first as the before", () => {
    const older = { key: "a b", at: "2026-12-07T10:00:00Z" };
    const newer = { key: "c", at: "2026-12-08T10:00:00Z" };
    expect(beforeAndAfter(newer, older)).toEqual([older, newer]);
    expect(beforeAndAfter(older, newer)).toEqual([older, newer]);
    expect(compareLink(newer, older)).toBe("/compare?ka=a%20b&kb=c");
    expect(compareLink(older, newer)).toBe("/compare?ka=a%20b&kb=c");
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
