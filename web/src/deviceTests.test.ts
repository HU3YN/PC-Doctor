import { describe, expect, it } from "vitest";

import {
  BOUNCE_MS,
  CLICK_BOUNCE_MS,
  EMPTY_KEYS,
  EMPTY_MOUSE,
  KEYBOARD_ROWS,
  LAYOUT_CODES,
  SCREEN_STEPS,
  STUCK_MS,
  appendToNotes,
  keyDown,
  keyName,
  keyUp,
  levelFromSamples,
  measured,
  mouseDown,
  mouseUp,
  nextStep,
  otherKeys,
  releaseAll,
  resultsText,
  stepAt,
  stuckKeys,
  untested,
  volumeGain,
  wheel,
  type KeyState,
} from "./deviceTests";

function press(state: KeyState, code: string, at: number, hold = 50): KeyState {
  return keyUp(keyDown(state, code, false, at), code, at + hold);
}

describe("keyboard layout", () => {
  it("is a US laptop keyboard with each code once", () => {
    expect(new Set(LAYOUT_CODES).size).toBe(LAYOUT_CODES.length);
    expect(LAYOUT_CODES).toContain("KeyQ");
    expect(LAYOUT_CODES).toContain("Backslash");
    expect(LAYOUT_CODES).toContain("F12");
    expect(LAYOUT_CODES).toContain("ArrowDown");
    expect(KEYBOARD_ROWS).toHaveLength(6);
    expect(LAYOUT_CODES.length).toBe(77);
  });

  it("names keys the way a technician writes them", () => {
    expect(keyName("KeyJ")).toBe("J");
    expect(keyName("ShiftLeft")).toBe("Left Shift");
    expect(keyName("MetaLeft")).toBe("Windows key");
    expect(keyName("Numpad7")).toBe("Num 7");
    expect(keyName("PageDown")).toBe("PgDn");
    expect(keyName("MediaPlayPause")).toBe("MediaPlayPause");
  });
});

describe("key tracking", () => {
  it("counts each key once and lists the ones not pressed", () => {
    let state = press(EMPTY_KEYS, "KeyA", 0);
    state = press(state, "KeyA", 500);
    state = press(state, "KeyB", 1000);
    expect(state.seen).toEqual(["KeyA", "KeyB"]);
    expect(state.presses).toBe(3);
    const missing = untested(state);
    expect(missing).not.toContain("KeyA");
    expect(missing).toHaveLength(LAYOUT_CODES.length - 2);
    expect(missing[0]).toBe("Escape");
  });

  it("counts auto-repeat apart from presses", () => {
    let state = keyDown(EMPTY_KEYS, "KeyK", false, 0);
    state = keyDown(state, "KeyK", true, 500);
    state = keyDown(state, "KeyK", true, 533);
    expect(state.presses).toBe(1);
    expect(state.repeats).toEqual({ KeyK: 2 });
    expect(state.down.KeyK).toBe(0); // still down since the first press
  });

  it("shows a key held past the limit as stuck, and not after release", () => {
    const state = keyDown(EMPTY_KEYS, "Space", false, 1000);
    expect(stuckKeys(state, 1000 + STUCK_MS - 1)).toEqual([]);
    expect(stuckKeys(state, 1000 + STUCK_MS)).toEqual(["Space"]);
    expect(stuckKeys(keyUp(state, "Space", 3000), 5000)).toEqual([]);
  });

  it("finds a double press from a bouncing switch, not fast typing", () => {
    let state = press(EMPTY_KEYS, "KeyE", 0, 40); // up at 40
    state = press(state, "KeyE", 40 + BOUNCE_MS - 5); // too soon: a bounce
    expect(state.bounces).toEqual({ KeyE: 1 });
    state = press(state, "KeyE", 1000); // normal
    expect(state.bounces).toEqual({ KeyE: 1 });
  });

  it("counts a release with no press (Print Screen on Windows)", () => {
    const state = keyUp(EMPTY_KEYS, "PrintScreen", 10);
    expect(state.seen).toEqual(["PrintScreen"]);
    expect(state.presses).toBe(1);
    expect(otherKeys(state)).toEqual(["PrintScreen"]);
  });

  it("forgets held keys when the window loses focus", () => {
    const state = keyDown(EMPTY_KEYS, "AltLeft", false, 0);
    expect(releaseAll(state).down).toEqual({});
    expect(releaseAll(EMPTY_KEYS)).toBe(EMPTY_KEYS);
  });

  it("ignores events with no code and keeps the last eight", () => {
    expect(keyDown(EMPTY_KEYS, "", false, 0)).toBe(EMPTY_KEYS);
    let state = EMPTY_KEYS;
    for (let i = 0; i < 10; i++) state = press(state, `Digit${i}`, i * 100);
    expect(state.recent).toHaveLength(8);
    expect(state.recent.at(-1)).toBe("Digit9");
  });
});

describe("mouse tracking", () => {
  it("counts clicks per button and wheel directions", () => {
    let state = mouseUp(mouseDown(EMPTY_MOUSE, 0, 0), 0, 80);
    state = mouseUp(mouseDown(state, 2, 200), 2, 260);
    state = wheel(wheel(wheel(state, 0, -100), 0, 100), 50, 2);
    state = wheel(state, 0, 0);
    expect(state.clicks).toEqual({ 0: 1, 2: 1 });
    expect([state.wheelUp, state.wheelDown, state.wheelSide]).toEqual([1, 1, 1]);
    expect(state.down).toEqual([]);
  });

  it("finds a double click the user did not make", () => {
    let state = mouseUp(mouseDown(EMPTY_MOUSE, 0, 0), 0, 50);
    state = mouseDown(state, 0, 50 + CLICK_BOUNCE_MS - 10);
    expect(state.bounces).toEqual({ 0: 1 });
    expect(state.down).toEqual([0]);
  });
});

describe("screen steps", () => {
  it("goes through every colour and ends after the last", () => {
    expect(SCREEN_STEPS.map((step) => step.id)).toEqual(["black", "white", "red", "green", "blue", "grey", "gradient", "motion"]);
    expect(nextStep(0, 1)).toBe(1);
    expect(nextStep(0, -1)).toBe(0);
    expect(nextStep(SCREEN_STEPS.length - 1, 1)).toBe(-1);
    expect(stepAt(99).id).toBe("motion");
    expect(stepAt(-3).id).toBe("black");
  });
});

describe("results text", () => {
  it("says when nothing was tested", () => {
    expect(resultsText({ marks: {}, notes: {} })).toBe("Device tests\n- Nothing tested yet.");
  });

  it("lists the marks, what was measured and the notes, failures last", () => {
    let keys = EMPTY_KEYS;
    for (const code of LAYOUT_CODES.filter((code) => code !== "KeyJ")) keys = press(keys, code, 0);
    keys = press(keys, "NumpadEnter", 0);
    const text = resultsText({
      marks: { screen: "pass", keyboard: "fail", speakers: "skip" },
      notes: { keyboard: "  J needs a\nhard press " },
      keys,
      micPeak: 71.4,
      camera: "1280 x 720",
      when: new Date(2026, 11, 16, 9, 5),
    });
    expect(text.split("\n")).toEqual([
      "Device tests (2026-12-16 09:05)",
      "- Screen: Pass",
      "- Keyboard: FAIL. 76 of 77 keys pressed; not pressed: J; other keys: Num Enter. Note: J needs a hard press",
      "- Speakers: Skipped",
      "- Microphone: not marked. loudest level 71 of 100",
      "- Camera: not marked. picture 1280 x 720",
      "Failed: Keyboard.",
    ]);
  });

  it("shortens a long list of keys not pressed", () => {
    const keys = press(EMPTY_KEYS, "KeyA", 0);
    expect(measured("keyboard", { marks: {}, notes: {}, keys })).toMatch(/not pressed: Esc, F1, .* and 56 more$/);
  });

  it("describes the mouse and touch screen", () => {
    let mouse = mouseUp(mouseDown(EMPTY_MOUSE, 0, 0), 0, 10);
    mouse = mouseDown(mouse, 0, 20);
    mouse = wheel(mouse, 0, -1);
    expect(measured("mouse", { marks: {}, notes: {}, mouse })).toBe(
      "buttons that worked: left; wheel up 1, down 0; double clicks not made by hand: left 1",
    );
    expect(measured("mouse", { marks: {}, notes: {}, mouse: EMPTY_MOUSE })).toBe("");
    expect(measured("touch", { marks: {}, notes: {}, touchPoints: 1 })).toBe("up to 1 finger at once");
    expect(measured("touch", { marks: {}, notes: {}, touchPoints: 5 })).toBe("up to 5 fingers at once");
  });

  it("adds to a run's notes after a blank line, within the limit", () => {
    expect(appendToNotes("", "Device tests")).toBe("Device tests");
    expect(appendToNotes("Fan noisy.\n\n", "Device tests")).toBe("Fan noisy.\n\nDevice tests");
    expect(appendToNotes("x".repeat(10), "y".repeat(10), 15)).toHaveLength(15);
  });
});

describe("sound", () => {
  it("keeps the volume low and fine-grained", () => {
    expect(volumeGain(0)).toBe(0);
    expect(volumeGain(100)).toBe(0.5);
    expect(volumeGain(20)).toBeCloseTo(0.02);
    expect(volumeGain(500)).toBe(0.5);
    expect(volumeGain(-5)).toBe(0);
  });

  it("turns samples into a 0 to 100 level", () => {
    expect(levelFromSamples([])).toBe(0);
    expect(levelFromSamples(new Float32Array(64))).toBe(0);
    expect(levelFromSamples(new Float32Array(64).fill(1))).toBe(100);
    expect(levelFromSamples(new Float32Array(64).fill(0.001))).toBe(0); // -60 dB
    expect(levelFromSamples(new Float32Array(64).fill(0.0316))).toBe(50); // about -30 dB
  });
});
