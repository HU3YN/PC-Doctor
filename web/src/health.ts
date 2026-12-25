// "Your PC's health": the one plain page a check or a workup ends on. The
// API (GET /api/runs/{id}/verdict, workers/pcdoctor_analysis/verdict.py)
// turns the findings of one PC's recent runs into parts and what to do with
// each; this file only sorts and words them for the page.

import type { BenchKind, BenchOptions, RunSummary } from "./api";
import { defaultOptions } from "./bench";

export type PartAction = "replace" | "repair" | "update" | "settings" | "ok" | "not_tested";
export type PartConfidence = "high" | "medium" | "low";

/** One part of the PC and what to do with it. */
export interface PartVerdict {
  /** "storage:C", "memory", "cpu", "cooling", "gpu", "power_supply", ... */
  part: string;
  /** Plain name of the device, e.g. "Drive C: Samsung SSD 970 EVO Plus 2TB". */
  label: string;
  action: PartAction;
  confidence: PartConfidence;
  why: string;
  steps: string[];
  finding_codes: string[];
  run_ids: string[];
  /** "check", "disk_test", "network_test", "memory_test", "cpu_test", ... */
  tested_by: string[];
}

export interface HealthVerdict {
  headline: string;
  summary: string;
  worst_action: PartAction;
  counts: Partial<Record<PartAction, number>>;
  parts: PartVerdict[];
}

export interface VerdictRun {
  id: string;
  mode: RunSummary["mode"];
  started_at: string | null;
  label: string;
}

export interface VerdictResponse {
  verdict: HealthVerdict;
  runs: VerdictRun[];
}

/** Most urgent first; the API ranks the same way. */
export const ACTION_ORDER: PartAction[] = ["replace", "repair", "update", "settings", "ok", "not_tested"];

export interface Group {
  id: string;
  title: string;
  hint: string;
  tone: "replace" | "repair" | "update" | "ok" | "untested";
  actions: PartAction[];
  parts: PartVerdict[];
}

const GROUPS: Omit<Group, "parts">[] = [
  {
    id: "replace",
    title: "Replace",
    hint: "These parts are likely failing. Back up first, then replace them.",
    tone: "replace",
    actions: ["replace"],
  },
  {
    id: "repair",
    title: "Repair",
    hint: "The part itself is probably fine; it needs cleaning, reseating or a closer look.",
    tone: "repair",
    actions: ["repair"],
  },
  {
    id: "update",
    title: "Update or change a setting",
    hint: "Nothing to buy: an update or a setting fixes these.",
    tone: "update",
    actions: ["update", "settings"],
  },
  { id: "ok", title: "Working", hint: "Tested and nothing wrong found.", tone: "ok", actions: ["ok"] },
  {
    id: "not_tested",
    title: "Not tested",
    hint: "No test has looked at these yet, so nothing can be said about them.",
    tone: "untested",
    actions: ["not_tested"],
  },
];

const RANK: Record<PartConfidence, number> = { high: 0, medium: 1, low: 2 };

/** The page's groups in order, empty ones left out. Within a group the API's
 *  order is kept (it ranks by severity), except that "update" comes before
 *  "settings". */
export function groupParts(parts: PartVerdict[]): Group[] {
  return GROUPS.map((group) => ({
    ...group,
    parts: parts
      .map((part, index) => ({ part, index }))
      .filter(({ part }) => group.actions.includes(part.action))
      .sort((a, b) => group.actions.indexOf(a.part.action) - group.actions.indexOf(b.part.action) || a.index - b.index)
      .map(({ part }) => part),
  })).filter((group) => group.parts.length > 0);
}

/** How sure the page is, in words a customer reads. */
export function confidenceWord(part: Pick<PartVerdict, "action" | "confidence">): string | null {
  if (part.action === "ok" || part.action === "not_tested") return null;
  if (part.confidence === "high") return "Likely";
  if (part.confidence === "medium") return "Possibly";
  return "Not certain";
}

/** The worst action decides the colour of the top of the page. */
export function toneOf(action: PartAction | undefined): Group["tone"] {
  switch (action) {
    case "replace":
      return "replace";
    case "repair":
      return "repair";
    case "update":
    case "settings":
      return "update";
    case "ok":
      return "ok";
    default:
      return "untested";
  }
}

const ACTION_WORD: Record<PartAction, string> = {
  replace: "Replace",
  repair: "Repair",
  update: "Update",
  settings: "Change a setting",
  ok: "Working",
  not_tested: "Not tested",
};

export function actionWord(action: PartAction): string {
  return ACTION_WORD[action] ?? action;
}

const TEST_WORD: Record<string, string> = {
  check: "the PC check",
  disk_test: "the disk test",
  network_test: "the network test",
  memory_test: "the memory test",
  cpu_test: "the CPU load test",
  stress: "the CPU load test",
  power_test: "the power test",
  battery: "Windows' battery report",
  battery_report: "Windows' battery report",
  capture: "the game capture",
};

/** "the PC check and the disk test" */
export function testedByText(tests: string[]): string {
  const words = [...new Set(tests.map((test) => TEST_WORD[test] ?? test.replace(/_/g, " ")))];
  if (words.length <= 1) return words[0] ?? "";
  return `${words.slice(0, -1).join(", ")} and ${words[words.length - 1]}`;
}

/** What would test a part nobody has tested yet. */
export type MissingTest =
  | { type: "bench"; kind: BenchKind; options: BenchOptions; label: string }
  | { type: "page"; to: string; label: string; masterOnly: boolean };

export function testFor(part: string): MissingTest {
  const [family, which = ""] = part.split(":", 2);
  switch (family) {
    case "storage": {
      const letter = /^[A-Za-z]$/.test(which) ? which.toUpperCase() : "C";
      return { type: "bench", kind: "disk", options: { ...defaultOptions("disk"), drive: letter }, label: "Run the disk test" };
    }
    case "memory":
      return { type: "bench", kind: "memory", options: defaultOptions("memory"), label: "Run the memory test" };
    case "cpu":
    case "cooling":
      return { type: "bench", kind: "cpu", options: defaultOptions("cpu"), label: "Run the CPU load test" };
    case "power_supply":
      return { type: "bench", kind: "power", options: defaultOptions("power"), label: "Run the power test" };
    case "network_adapter":
      return { type: "bench", kind: "network", options: defaultOptions("network"), label: "Run the network test" };
    case "gpu":
      return { type: "page", to: "/live", label: "Open the graphics load test", masterOnly: true };
    case "display":
      return { type: "page", to: "/device-tests", label: "Test the screen", masterOnly: false };
    default:
      return { type: "bench", kind: "check", options: defaultOptions("check"), label: "Run Check this PC" };
  }
}

/** The tests a full workup would run for the untested parts, in workup order. */
export function missingSteps(parts: PartVerdict[]): ("check" | "disk" | "network" | "cpu" | "memory")[] {
  const order = ["check", "disk", "network", "cpu", "memory"] as const;
  const kinds = new Set(
    parts
      .filter((part) => part.action === "not_tested")
      .map((part) => testFor(part.part))
      .flatMap((test) => (test.type === "bench" ? [test.kind] : [])),
  );
  return order.filter((kind) => kinds.has(kind));
}

/** How a result the summary is built from is named in its list: the label,
 *  else its kind (a guest's list has no labels, and a diagnosis sends five
 *  results that are not all checks). */
const RUN_NAME: Record<string, string> = {
  capture: "Game capture",
  disk_test: "Disk test",
  network_test: "Network test",
  stress: "CPU load test",
  memory_test: "Memory test",
};

export function runName(run: Pick<VerdictRun, "label" | "mode">): string {
  return run.label || RUN_NAME[run.mode] || "Check";
}

/** Where a part's "Details" link goes: its first finding on a run page.
 *  A private link opens only its own run, so there the link is given only
 *  for a finding that run has (`sharedCodes`, its findings' codes): a part
 *  another step of a diagnosis found is not on it. */
export function detailsLink(
  part: PartVerdict,
  base: { runId?: string; shareKey?: string; sharedCodes?: ReadonlySet<string> },
): string | null {
  if (base.shareKey) {
    const shown = part.finding_codes.find((item) => base.sharedCodes?.has(item));
    return shown ? `/r/${encodeURIComponent(base.shareKey)}#${findingAnchor(shown)}` : null;
  }
  const code = part.finding_codes[0];
  const anchor = code ? `#${findingAnchor(code)}` : "";
  const runId = part.run_ids.find((id) => /^[A-Za-z0-9_-]+$/.test(id)) ?? base.runId;
  if (!runId || !/^[A-Za-z0-9_-]+$/.test(runId)) return null;
  return `/runs/${runId}${anchor}`;
}

/** The id of a finding on the run page. */
export function findingAnchor(code: string): string {
  return `finding-${code.replace(/[^A-Za-z0-9_-]/g, "-")}`;
}

/** A verdict that is not the expected shape (an older server, a bad reply)
 *  becomes an empty one rather than a crash. */
export function cleanVerdict(raw: unknown): VerdictResponse {
  const body = (raw ?? {}) as Partial<VerdictResponse>;
  const verdict = (body.verdict ?? {}) as Partial<HealthVerdict>;
  const parts = Array.isArray(verdict.parts)
    ? verdict.parts.filter(
        (part): part is PartVerdict =>
          Boolean(part) && typeof part.part === "string" && ACTION_ORDER.includes(part.action as PartAction),
      )
    : [];
  return {
    verdict: {
      headline: typeof verdict.headline === "string" ? verdict.headline : "",
      summary: typeof verdict.summary === "string" ? verdict.summary : "",
      worst_action: ACTION_ORDER.includes(verdict.worst_action as PartAction)
        ? (verdict.worst_action as PartAction)
        : (parts.map((part) => part.action).sort((a, b) => ACTION_ORDER.indexOf(a) - ACTION_ORDER.indexOf(b))[0] ??
          "not_tested"),
      counts: verdict.counts ?? {},
      parts: parts.map((part) => ({
        ...part,
        label: part.label || part.part,
        why: part.why ?? "",
        steps: Array.isArray(part.steps) ? part.steps : [],
        finding_codes: Array.isArray(part.finding_codes) ? part.finding_codes : [],
        run_ids: Array.isArray(part.run_ids) ? part.run_ids : [],
        tested_by: Array.isArray(part.tested_by) ? part.tested_by : [],
        confidence: part.confidence in RANK ? part.confidence : "low",
      })),
    },
    runs: Array.isArray(body.runs) ? body.runs.filter((run) => run && typeof run.id === "string") : [],
  };
}
