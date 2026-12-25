import { describe, expect, it } from "vitest";

import {
  cleanVerdict,
  confidenceWord,
  detailsLink,
  findingAnchor,
  groupParts,
  missingSteps,
  testedByText,
  testFor,
  toneOf,
  type PartVerdict,
} from "./health";
import { DESKTOP_CONFLICT, FAILING_DRIVE, LAPTOP_WIFI } from "./healthFixtures";

const part = (extra: Partial<PartVerdict>): PartVerdict => ({
  part: "memory",
  label: "Memory",
  action: "ok",
  confidence: "high",
  why: "",
  steps: [],
  finding_codes: [],
  run_ids: [],
  tested_by: [],
  ...extra,
});

describe("health", () => {
  it("groups parts in the page's order and leaves empty groups out", () => {
    const groups = groupParts(DESKTOP_CONFLICT.verdict.parts);
    expect(groups.map((g) => g.title)).toEqual(["Repair", "Update or change a setting", "Working", "Not tested"]);
    expect(groups[1]!.parts.map((p) => p.action)).toEqual(["update", "settings"]);
    expect(groupParts(FAILING_DRIVE.verdict.parts)[0]!.title).toBe("Replace");
  });

  it("puts updates before settings but keeps the API's order otherwise", () => {
    const parts = [part({ part: "a", action: "settings" }), part({ part: "b", action: "update" }), part({ part: "c", action: "update" })];
    expect(groupParts(parts)[0]!.parts.map((p) => p.part)).toEqual(["b", "c", "a"]);
  });

  it("says how sure it is in plain words, and nothing for working or untested parts", () => {
    expect(confidenceWord({ action: "replace", confidence: "high" })).toBe("Likely");
    expect(confidenceWord({ action: "repair", confidence: "medium" })).toBe("Possibly");
    expect(confidenceWord({ action: "repair", confidence: "low" })).toBe("Not certain");
    expect(confidenceWord({ action: "ok", confidence: "high" })).toBeNull();
    expect(confidenceWord({ action: "not_tested", confidence: "low" })).toBeNull();
  });

  it("colours the top by the worst action", () => {
    expect(toneOf("replace")).toBe("replace");
    expect(toneOf("settings")).toBe("update");
    expect(toneOf("ok")).toBe("ok");
    expect(toneOf("not_tested")).toBe("untested");
    expect(toneOf(undefined)).toBe("untested");
  });

  it("names the tests in a sentence", () => {
    expect(testedByText(["check"])).toBe("the PC check");
    expect(testedByText(["check", "disk_test", "cpu_test"])).toBe("the PC check, the disk test and the CPU load test");
    expect(testedByText(["cpu_test", "stress"])).toBe("the CPU load test");
    expect(testedByText(["new_thing"])).toBe("new thing");
    expect(testedByText([])).toBe("");
  });

  it("picks the test for an untested part, on the right drive", () => {
    expect(testFor("storage:D")).toMatchObject({ type: "bench", kind: "disk", options: { drive: "D", size_mb: 1024 } });
    expect(testFor("storage:Samsung SSD")).toMatchObject({ kind: "disk", options: { drive: "C" } });
    expect(testFor("memory")).toMatchObject({ kind: "memory", options: { duration: "Quick" } });
    expect(testFor("cooling")).toMatchObject({ kind: "cpu", options: { temps: true } });
    expect(testFor("power_supply")).toMatchObject({ kind: "power" });
    expect(testFor("network_adapter")).toMatchObject({ kind: "network" });
    expect(testFor("gpu")).toMatchObject({ type: "page", to: "/live", masterOnly: true });
    expect(testFor("display")).toMatchObject({ type: "page", to: "/device-tests", masterOnly: false });
    expect(testFor("drivers")).toMatchObject({ kind: "check" });
  });

  it("lists the missing tests once each, in workup order", () => {
    expect(missingSteps(LAPTOP_WIFI.verdict.parts)).toEqual(["disk", "network", "memory"]);
    expect(missingSteps(DESKTOP_CONFLICT.verdict.parts)).toEqual(["network"]);
  });

  it("links Details to the finding on a run page, never outside the app", () => {
    const disk = DESKTOP_CONFLICT.verdict.parts[0]!;
    expect(detailsLink(disk, { runId: "here" })).toBe("/runs/run-check#finding-storage-disk_errors");
    expect(detailsLink(disk, { shareKey: "k y", sharedCodes: new Set(["storage.disk_errors"]) })).toBe("/r/k%20y#finding-storage-disk_errors");
    // A private link opens its own run only: no link to a finding it does not have.
    expect(detailsLink(disk, { shareKey: "k y", sharedCodes: new Set(["other.code"]) })).toBeNull();
    expect(detailsLink(disk, { shareKey: "k y" })).toBeNull();
    expect(detailsLink(part({ run_ids: ["../x"], finding_codes: ["a.b"] }), { runId: "r1" })).toBe("/runs/r1#finding-a-b");
    expect(detailsLink(part({ run_ids: ["//evil"] }), { runId: "../x" })).toBeNull();
    expect(findingAnchor("storage.disk_errors")).toBe("finding-storage-disk_errors");
  });

  it("turns a reply of the wrong shape into an empty verdict", () => {
    expect(cleanVerdict(null).verdict.parts).toEqual([]);
    expect(cleanVerdict({ verdict: { parts: [{ part: "x", action: "explode" }, { part: "memory", action: "repair" }] } }).verdict).toMatchObject({
      worst_action: "repair",
      parts: [{ part: "memory", label: "memory", steps: [], confidence: "low" }],
    });
    expect(cleanVerdict(DESKTOP_CONFLICT)).toEqual(DESKTOP_CONFLICT);
  });
});
