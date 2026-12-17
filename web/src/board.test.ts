import { describe, expect, it } from "vitest";

import type { BoardCard } from "./api";
import { ageText, columns, DEFAULT_STAGES, days, jobNumber, nextStage, waitingText } from "./board";

function card(overrides: Partial<BoardCard>): BoardCard {
  return {
    id: 1,
    title: "No POST",
    device: "",
    reference: "",
    occurred_on: "2026-12-10",
    status: "open",
    stage: "checked_in",
    stage_since: null,
    age_days: 0,
    days_in_stage: 0,
    stuck: false,
    is_demo: false,
    run_id: null,
    run_label: null,
    run_verdict: null,
    ...overrides,
  };
}

describe("board", () => {
  it("puts each job in its stage's column, in board order", () => {
    const cols = columns(DEFAULT_STAGES, [
      card({ id: 1, stage: "ready" }),
      card({ id: 2, stage: "checked_in" }),
      card({ id: 3, stage: "ready" }),
    ]);
    expect(cols.map((c) => c.stage)).toEqual(Object.keys(DEFAULT_STAGES));
    expect(cols[0]?.cards.map((c) => c.id)).toEqual([2]);
    expect(cols[4]?.cards.map((c) => c.id)).toEqual([1, 3]);
  });

  it("never loses a job in a stage it does not know", () => {
    const cols = columns(DEFAULT_STAGES, [card({ id: 9, stage: "on_the_moon" })]);
    expect(cols[0]?.cards.map((c) => c.id)).toEqual([9]);
  });

  it("moves one step back or forward, and stops at the ends", () => {
    expect(nextStage(DEFAULT_STAGES, "checked_in", 1)).toBe("diagnosing");
    expect(nextStage(DEFAULT_STAGES, "diagnosing", -1)).toBe("checked_in");
    expect(nextStage(DEFAULT_STAGES, "checked_in", -1)).toBeNull();
    expect(nextStage(DEFAULT_STAGES, "picked_up", 1)).toBeNull();
    expect(nextStage(DEFAULT_STAGES, "unknown", 1)).toBeNull();
  });

  it("uses the shop's job number, else the entry number", () => {
    expect(jobNumber({ id: 42, reference: "J-0042" })).toBe("J-0042");
    expect(jobNumber({ id: 42, reference: "" })).toBe("#42");
    expect(jobNumber({ id: 7 })).toBe("#7");
  });

  it("says how long in plain words", () => {
    expect(days(0)).toBe("today");
    expect(days(1)).toBe("1 day");
    expect(days(5)).toBe("5 days");
    const now = new Date(2026, 11, 17, 15, 0);
    expect(ageText({ occurred_on: "2026-12-17" }, now)).toBe("In since today");
    expect(ageText({ occurred_on: "2026-12-14" }, now)).toBe("In for 3 days");
    expect(waitingText({ days_in_stage: 0 })).toBe("");
    expect(waitingText({ days_in_stage: 4 })).toBe("4 days in this stage");
  });

  it("counts the days in by the calendar here, not the server's clock", () => {
    // 23:30 on the day the job came in: still today, whatever UTC says.
    expect(ageText({ occurred_on: "2026-12-17" }, new Date(2026, 11, 17, 23, 30))).toBe("In since today");
    expect(ageText({ occurred_on: "2026-12-17" }, new Date(2026, 11, 18, 0, 5))).toBe("In for 1 day");
    // Across the change to summer time, a day is still a day.
    expect(ageText({ occurred_on: "2026-03-01" }, new Date(2026, 3, 1, 9, 0))).toBe("In for 31 days");
    // A date in the future (a typo) is not a negative age.
    expect(ageText({ occurred_on: "2026-12-20" }, new Date(2026, 11, 17, 9, 0))).toBe("In since today");
  });
});
