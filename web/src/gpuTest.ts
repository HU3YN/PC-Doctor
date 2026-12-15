// The graphics load test's numbers: its fixed load steps, frame statistics,
// score, and the results this browser keeps. The drawing is in
// components/GpuLoadTest.tsx; everything here is pure and tested.

/** Bump when the scene, the steps or the score change: scores of different
 *  versions cannot be compared. */
export const TEST_VERSION = 1;

/** The scene is always drawn at this size, whatever the window, so a score
 *  does not depend on how big the browser was. */
export const RENDER_WIDTH = 1280;
export const RENDER_HEIGHT = 720;

/** How many times each frame draws the whole scene, step by step. The test's
 *  time is split evenly between the steps; the load never adapts. */
export const STEPS = [1, 2, 3, 4, 6, 8, 10, 12];

export const DURATIONS_MIN = [1, 3, 5, 10];

/** Which step runs `elapsed` seconds into a test of `total` seconds. */
export function stepAt(elapsed: number, total: number): number {
  if (total <= 0) return 0;
  const index = Math.floor((Math.max(0, elapsed) / total) * STEPS.length);
  return Math.min(STEPS.length - 1, index);
}

export interface Frame {
  /** Seconds since the test started, when the frame was shown. */
  at: number;
  /** How long it took since the one before, in ms. */
  ms: number;
  /** Scene draws in this frame (the step's load). */
  draws: number;
}

export interface Summary {
  seconds: number;
  frames: number;
  avgFps: number;
  /** The average FPS of the slowest 1% of frames (at least one frame). */
  low1Fps: number;
  /** Scene draws per second over the whole test, rounded. */
  score: number;
  perSecond: { t: number; fps: number; step: number }[];
}

/** Average and 1% low the same way as the live page's frame numbers
 *  (api/pcdoctor_api/services/live.py view). */
export function fpsStats(ms: number[]): { avgFps: number; low1Fps: number } {
  const good = ms.filter((value) => Number.isFinite(value) && value > 0);
  if (good.length === 0) return { avgFps: 0, low1Fps: 0 };
  const total = good.reduce((sum, value) => sum + value, 0);
  const ordered = [...good].sort((a, b) => a - b);
  const slowest = ordered.slice(-Math.max(1, Math.floor(ordered.length / 100)));
  const slowAvg = slowest.reduce((sum, value) => sum + value, 0) / slowest.length;
  return { avgFps: round1((1000 * good.length) / total), low1Fps: round1(1000 / slowAvg) };
}

/** The score: how many times the scene was drawn per second, on average,
 *  over the whole test. Higher is faster. It only compares runs of this same
 *  test version (the scene and steps are fixed per version). */
export function score(frames: Frame[], seconds: number): number {
  if (seconds <= 0) return 0;
  const draws = frames.reduce((sum, frame) => sum + frame.draws, 0);
  return Math.round(draws / seconds);
}

/** Frames per second for each whole second of the test. */
export function perSecond(frames: Frame[], total: number): Summary["perSecond"] {
  const counts = new Map<number, number>();
  for (const frame of frames) {
    const second = Math.floor(frame.at);
    counts.set(second, (counts.get(second) ?? 0) + 1);
  }
  const last = frames.length > 0 ? Math.floor(frames[frames.length - 1]!.at) : -1;
  const out: Summary["perSecond"] = [];
  // The last second is usually cut short by the end: left out.
  for (let second = 0; second < last; second += 1) {
    out.push({ t: second, fps: counts.get(second) ?? 0, step: stepAt(second, total) + 1 });
  }
  return out;
}

export function summarize(frames: Frame[], seconds: number, total = seconds): Summary {
  const stats = fpsStats(frames.map((frame) => frame.ms));
  return {
    seconds: round1(seconds),
    frames: frames.length,
    ...stats,
    score: score(frames, seconds),
    perSecond: perSecond(frames, total),
  };
}

function round1(value: number): number {
  return Math.round(value * 10) / 10;
}

// ------------------------------------------------------- kept results

export interface SavedResult {
  /** When it finished, ISO 8601. */
  at: string;
  version: number;
  /** The chosen length, in minutes. */
  minutes: number;
  seconds: number;
  avgFps: number;
  low1Fps: number;
  score: number;
  /** False when it was stopped early: its score is not comparable. */
  completed: boolean;
  renderer: string;
}

const STORE = "pcdoctor.gpuTest";
const KEEP = 10;

function valid(item: unknown): item is SavedResult {
  if (typeof item !== "object" || item === null) return false;
  const r = item as Record<string, unknown>;
  return (
    typeof r.at === "string" &&
    typeof r.version === "number" &&
    typeof r.score === "number" &&
    typeof r.avgFps === "number" &&
    typeof r.low1Fps === "number" &&
    typeof r.seconds === "number" &&
    typeof r.minutes === "number" &&
    typeof r.completed === "boolean" &&
    typeof r.renderer === "string"
  );
}

/** The newest results first. Storage can be missing or blocked. */
export function savedResults(): SavedResult[] {
  try {
    const parsed: unknown = JSON.parse(window.localStorage.getItem(STORE) ?? "[]");
    return Array.isArray(parsed) ? parsed.filter(valid).slice(0, KEEP) : [];
  } catch {
    return [];
  }
}

export function saveResult(result: SavedResult): SavedResult[] {
  const list = [result, ...savedResults()].slice(0, KEEP);
  try {
    window.localStorage.setItem(STORE, JSON.stringify(list));
  } catch {
    // Blocked or full: the result is still shown, just not kept.
  }
  return list;
}

export function clearResults(): void {
  try {
    window.localStorage.removeItem(STORE);
  } catch {
    // Nothing to do.
  }
}
