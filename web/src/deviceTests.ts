// The logic behind the Device tests page (pages/DeviceTestsPage.tsx): the
// keyboard layout, which keys have been pressed, mouse buttons, the screen
// steps and the results as text. Everything here is pure and tested; the page
// only wires it to the browser.

/** One key on the on-screen keyboard: its KeyboardEvent.code, what is
 *  printed on it and its width in key units (1 = a letter key). */
export interface KeySpec {
  code: string;
  label: string;
  width?: number;
}

const letters = (codes: string): KeySpec[] => [...codes].map((c) => ({ code: `Key${c}`, label: c }));

/** A US (ANSI) laptop keyboard: the function row, the main block, and the
 *  arrows. Keys beyond it (a number pad, media keys) are listed under
 *  "Other keys" when pressed. */
export const KEYBOARD_ROWS: KeySpec[][] = [
  [
    { code: "Escape", label: "Esc" },
    ...Array.from({ length: 12 }, (_, i) => ({ code: `F${i + 1}`, label: `F${i + 1}` })),
    { code: "Delete", label: "Del" },
  ],
  [
    { code: "Backquote", label: "`" },
    ...Array.from({ length: 9 }, (_, i) => ({ code: `Digit${i + 1}`, label: String(i + 1) })),
    { code: "Digit0", label: "0" },
    { code: "Minus", label: "-" },
    { code: "Equal", label: "=" },
    { code: "Backspace", label: "Backspace", width: 2 },
  ],
  [
    { code: "Tab", label: "Tab", width: 1.5 },
    ...letters("QWERTYUIOP"),
    { code: "BracketLeft", label: "[" },
    { code: "BracketRight", label: "]" },
    { code: "Backslash", label: "\\", width: 1.5 },
  ],
  [
    { code: "CapsLock", label: "Caps", width: 1.75 },
    ...letters("ASDFGHJKL"),
    { code: "Semicolon", label: ";" },
    { code: "Quote", label: "'" },
    { code: "Enter", label: "Enter", width: 2.25 },
  ],
  [
    { code: "ShiftLeft", label: "Shift", width: 2.25 },
    ...letters("ZXCVBNM"),
    { code: "Comma", label: "," },
    { code: "Period", label: "." },
    { code: "Slash", label: "/" },
    { code: "ShiftRight", label: "Shift", width: 2.75 },
  ],
  [
    { code: "ControlLeft", label: "Ctrl", width: 1.5 },
    { code: "MetaLeft", label: "Win", width: 1.25 },
    { code: "AltLeft", label: "Alt", width: 1.25 },
    { code: "Space", label: "Space", width: 5.5 },
    { code: "AltRight", label: "Alt", width: 1.25 },
    { code: "ControlRight", label: "Ctrl", width: 1.25 },
    { code: "ArrowLeft", label: "←" },
    { code: "ArrowUp", label: "↑" },
    { code: "ArrowDown", label: "↓" },
    { code: "ArrowRight", label: "→" },
  ],
];

/** Insert, Home and the rest: many laptops have them, some only through Fn. */
export const EXTRA_KEYS: KeySpec[] = [
  { code: "Insert", label: "Ins" },
  { code: "Home", label: "Home" },
  { code: "End", label: "End" },
  { code: "PageUp", label: "PgUp" },
  { code: "PageDown", label: "PgDn" },
  { code: "PrintScreen", label: "PrtSc" },
  { code: "ContextMenu", label: "Menu" },
];

export const LAYOUT_CODES: string[] = KEYBOARD_ROWS.flat().map((key) => key.code);
const ALL_LABELS = new Map([...KEYBOARD_ROWS.flat(), ...EXTRA_KEYS].map((key) => [key.code, key.label]));

/** A key held this long with no release is shown as stuck. */
export const STUCK_MS = 1500;
/** A second press this soon after a release counts as a double press (a
 *  worn switch that bounces). Fast typists press the same key no faster
 *  than about 60 ms apart. */
export const BOUNCE_MS = 35;

export interface KeyState {
  /** Every code seen at least once, in the order first seen. */
  seen: string[];
  /** Codes down now, with when they went down (ms). */
  down: Record<string, number>;
  /** Auto-repeat events per code (Windows repeats a held key). */
  repeats: Record<string, number>;
  /** Presses that came within BOUNCE_MS of the same key's release. */
  bounces: Record<string, number>;
  /** When each code was last released (ms). */
  lastUp: Record<string, number>;
  /** Total presses, not counting auto-repeat. */
  presses: number;
  /** The codes of the latest presses, newest last (at most 8). */
  recent: string[];
}

export const EMPTY_KEYS: KeyState = { seen: [], down: {}, repeats: {}, bounces: {}, lastUp: {}, presses: 0, recent: [] };

const bump = (counts: Record<string, number>, code: string) => ({ ...counts, [code]: (counts[code] ?? 0) + 1 });
const remember = (seen: string[], code: string) => (seen.includes(code) ? seen : [...seen, code]);

export function keyDown(state: KeyState, code: string, repeat: boolean, now: number): KeyState {
  if (!code) return state; // some IME and virtual keyboards send no code
  if (repeat) return { ...state, seen: remember(state.seen, code), repeats: bump(state.repeats, code) };
  const last = state.lastUp[code];
  const bounced = last !== undefined && now - last >= 0 && now - last < BOUNCE_MS;
  return {
    ...state,
    seen: remember(state.seen, code),
    down: { ...state.down, [code]: state.down[code] ?? now },
    bounces: bounced ? bump(state.bounces, code) : state.bounces,
    presses: state.presses + 1,
    recent: [...state.recent, code].slice(-8),
  };
}

/** A release. Print Screen on Windows sends only the release, so a release
 *  of a key never seen going down still counts as pressed. */
export function keyUp(state: KeyState, code: string, now: number): KeyState {
  if (!code) return state;
  const down = { ...state.down };
  delete down[code];
  const known = state.seen.includes(code);
  return {
    ...state,
    seen: remember(state.seen, code),
    down,
    lastUp: { ...state.lastUp, [code]: now },
    presses: known ? state.presses : state.presses + 1,
    recent: known ? state.recent : [...state.recent, code].slice(-8),
  };
}

/** The window lost focus (Alt+Tab, the Windows key): no release will come
 *  for the keys that were down, so forget them rather than show them stuck. */
export function releaseAll(state: KeyState): KeyState {
  return Object.keys(state.down).length === 0 ? state : { ...state, down: {} };
}

/** Keys down for longer than STUCK_MS at `now`. */
export function stuckKeys(state: KeyState, now: number): string[] {
  return Object.entries(state.down)
    .filter(([, since]) => now - since >= STUCK_MS)
    .map(([code]) => code);
}

/** Keys on the layout not pressed yet, in layout order. */
export function untested(state: KeyState, layout: string[] = LAYOUT_CODES): string[] {
  const seen = new Set(state.seen);
  return layout.filter((code) => !seen.has(code));
}

/** Keys pressed that are not on the layout (number pad, media keys). */
export function otherKeys(state: KeyState, layout: string[] = LAYOUT_CODES): string[] {
  const known = new Set(layout);
  return state.seen.filter((code) => !known.has(code));
}

/** "Q", "Left Shift", "F5": the name a technician would write down. */
export function keyName(code: string): string {
  const sides: Record<string, string> = {
    ShiftLeft: "Left Shift",
    ShiftRight: "Right Shift",
    ControlLeft: "Left Ctrl",
    ControlRight: "Right Ctrl",
    AltLeft: "Left Alt",
    AltRight: "Right Alt",
    MetaLeft: "Windows key",
    MetaRight: "Right Windows key",
    ArrowLeft: "Left arrow",
    ArrowRight: "Right arrow",
    ArrowUp: "Up arrow",
    ArrowDown: "Down arrow",
  };
  if (sides[code]) return sides[code];
  if (code.startsWith("Numpad")) return `Num ${code.slice(6)}`;
  return ALL_LABELS.get(code) ?? code;
}

// ------------------------------------------------------------------ mouse

/** MouseEvent.button numbers and their names. */
export const MOUSE_BUTTONS: { button: number; label: string; short: string }[] = [
  { button: 0, label: "Left", short: "left" },
  { button: 1, label: "Middle (wheel click)", short: "middle" },
  { button: 2, label: "Right", short: "right" },
  { button: 3, label: "Back (side)", short: "back" },
  { button: 4, label: "Forward (side)", short: "forward" },
];

/** A second click this soon after the same button's release is a double
 *  click the user did not make (a worn mouse or touchpad switch). */
export const CLICK_BOUNCE_MS = 60;

export interface MouseState {
  clicks: Record<number, number>;
  bounces: Record<number, number>;
  down: number[];
  lastUp: Record<number, number>;
  wheelUp: number;
  wheelDown: number;
  wheelSide: number;
}

export const EMPTY_MOUSE: MouseState = { clicks: {}, bounces: {}, down: [], lastUp: {}, wheelUp: 0, wheelDown: 0, wheelSide: 0 };

export function mouseDown(state: MouseState, button: number, now: number): MouseState {
  const last = state.lastUp[button];
  const bounced = last !== undefined && now - last >= 0 && now - last < CLICK_BOUNCE_MS;
  return {
    ...state,
    clicks: { ...state.clicks, [button]: (state.clicks[button] ?? 0) + 1 },
    bounces: bounced ? { ...state.bounces, [button]: (state.bounces[button] ?? 0) + 1 } : state.bounces,
    down: state.down.includes(button) ? state.down : [...state.down, button],
  };
}

export function mouseUp(state: MouseState, button: number, now: number): MouseState {
  return { ...state, down: state.down.filter((b) => b !== button), lastUp: { ...state.lastUp, [button]: now } };
}

/** One wheel event: up, down or sideways (tilt wheel, two-finger swipe). */
export function wheel(state: MouseState, deltaX: number, deltaY: number): MouseState {
  if (Math.abs(deltaX) > Math.abs(deltaY)) return { ...state, wheelSide: state.wheelSide + 1 };
  if (deltaY < 0) return { ...state, wheelUp: state.wheelUp + 1 };
  if (deltaY > 0) return { ...state, wheelDown: state.wheelDown + 1 };
  return state;
}

// ----------------------------------------------------------------- screen

export interface ScreenStep {
  id: string;
  name: string;
  /** A CSS background, or null for the moving block. */
  background: string | null;
  look: string;
}

export const SCREEN_STEPS: ScreenStep[] = [
  { id: "black", name: "Black", background: "#000", look: "Lit dots (stuck pixels) and light leaking in at the edges (backlight bleed)." },
  { id: "white", name: "White", background: "#fff", look: "Dark dots (dead pixels), yellow patches, uneven brightness." },
  { id: "red", name: "Red", background: "#f00", look: "Dots of another colour: a sub-pixel stuck on or off." },
  { id: "green", name: "Green", background: "#0f0", look: "Dots of another colour: a sub-pixel stuck on or off." },
  { id: "blue", name: "Blue", background: "#00f", look: "Dots of another colour: a sub-pixel stuck on or off." },
  { id: "grey", name: "Grey", background: "#808080", look: "Dirty patches, lines, a tint in one corner." },
  {
    id: "gradient",
    name: "Gradient",
    background: "linear-gradient(to right, #000, #fff)",
    look: "Bands or steps instead of a smooth fade; a colour tint along the way.",
  },
  { id: "motion", name: "Moving block", background: null, look: "A smeared trail or ghost image behind the block." },
];

/** The step at `index`, kept in range. */
export function stepAt(index: number): ScreenStep {
  const last = SCREEN_STEPS.length - 1;
  return SCREEN_STEPS[Math.min(last, Math.max(0, index))] ?? (SCREEN_STEPS[0] as ScreenStep);
}

/** The next step, or -1 when the last one is done (leave full screen). */
export function nextStep(index: number, by: 1 | -1): number {
  const next = index + by;
  if (next < 0) return 0;
  return next >= SCREEN_STEPS.length ? -1 : next;
}

// ---------------------------------------------------------------- results

export type Mark = "pass" | "fail" | "skip";

export const SECTIONS = [
  { id: "screen", name: "Screen" },
  { id: "keyboard", name: "Keyboard" },
  { id: "mouse", name: "Mouse and touchpad" },
  { id: "touch", name: "Touch screen" },
  { id: "speakers", name: "Speakers" },
  { id: "microphone", name: "Microphone" },
  { id: "camera", name: "Camera" },
] as const;

export type SectionId = (typeof SECTIONS)[number]["id"];

export interface Results {
  marks: Partial<Record<SectionId, Mark>>;
  notes: Partial<Record<SectionId, string>>;
  keys?: KeyState;
  mouse?: MouseState;
  /** Largest number of fingers seen on the touch screen at once. */
  touchPoints?: number;
  /** Highest microphone level seen, 0 to 100. */
  micPeak?: number;
  /** The camera's picture size, such as "1280 x 720". */
  camera?: string;
  /** When the summary was made. */
  when?: Date;
}

const MARK_WORDS: Record<Mark, string> = { pass: "Pass", fail: "FAIL", skip: "Skipped" };

const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;

function list(codes: string[], max = 20): string {
  const names = codes.slice(0, max).map(keyName);
  return codes.length > max ? `${names.join(", ")} and ${codes.length - max} more` : names.join(", ");
}

/** What the page measured for a section, in one line, or "". */
export function measured(section: SectionId, results: Results): string {
  if (section === "keyboard" && results.keys && results.keys.presses > 0) {
    const keys = results.keys;
    const missing = untested(keys);
    const parts = [`${LAYOUT_CODES.length - missing.length} of ${LAYOUT_CODES.length} keys pressed`];
    if (missing.length) parts.push(`not pressed: ${list(missing)}`);
    const bounced = Object.keys(keys.bounces);
    if (bounced.length) parts.push(`double presses: ${list(bounced)}`);
    const extra = otherKeys(keys);
    if (extra.length) parts.push(`other keys: ${list(extra, 10)}`);
    return parts.join("; ");
  }
  if (section === "mouse" && results.mouse) {
    const m = results.mouse;
    const buttons = MOUSE_BUTTONS.filter((b) => m.clicks[b.button]).map((b) => b.short);
    const wheelTotal = m.wheelUp + m.wheelDown + m.wheelSide;
    if (!buttons.length && !wheelTotal) return "";
    const parts = [buttons.length ? `buttons that worked: ${buttons.join(", ")}` : "no button clicks"];
    if (wheelTotal) parts.push(`wheel up ${m.wheelUp}, down ${m.wheelDown}${m.wheelSide ? `, sideways ${m.wheelSide}` : ""}`);
    const bounced = MOUSE_BUTTONS.filter((b) => m.bounces[b.button]).map(
      (b) => `${b.short} ${m.bounces[b.button]}`,
    );
    if (bounced.length) parts.push(`double clicks not made by hand: ${bounced.join(", ")}`);
    return parts.join("; ");
  }
  if (section === "touch" && results.touchPoints) return `up to ${plural(results.touchPoints, "finger")} at once`;
  if (section === "microphone" && results.micPeak !== undefined) return `loudest level ${Math.round(results.micPeak)} of 100`;
  if (section === "camera" && results.camera) return `picture ${results.camera}`;
  return "";
}

function stamp(when: Date): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${when.getFullYear()}-${pad(when.getMonth() + 1)}-${pad(when.getDate())} ${pad(when.getHours())}:${pad(when.getMinutes())}`;
}

/** The results as plain text for the clipboard or a run's notes. Sections
 *  not marked and with nothing measured are left out. Device names (a
 *  headset can carry its owner's name) are never part of it. */
export function resultsText(results: Results): string {
  const lines = [`Device tests${results.when ? ` (${stamp(results.when)})` : ""}`];
  let any = false;
  for (const section of SECTIONS) {
    const mark = results.marks[section.id];
    const facts = measured(section.id, results);
    const note = (results.notes[section.id] ?? "").replace(/\s+/g, " ").trim();
    if (!mark && !facts && !note) continue;
    any = true;
    lines.push(`- ${section.name}: ${mark ? MARK_WORDS[mark] : "not marked"}${facts ? `. ${facts}` : ""}${note ? `. Note: ${note}` : ""}`);
  }
  if (!any) lines.push("- Nothing tested yet.");
  const failed = SECTIONS.filter((section) => results.marks[section.id] === "fail").map((section) => section.name);
  if (failed.length) lines.push(`Failed: ${failed.join(", ")}.`);
  return lines.join("\n");
}

/** A run's notes with the results added at the end (the notes field holds
 *  at most 20000 characters). */
export function appendToNotes(notes: string, text: string, max = 20000): string {
  const joined = notes.trim() ? `${notes.trimEnd()}\n\n${text}` : text;
  return joined.length > max ? joined.slice(0, max) : joined;
}

// ------------------------------------------------------------------ sound

/** The slider (0 to 100) as a gain: squared, so the low end is fine-grained,
 *  and at most 0.5 so even 100 is not painful on headphones. */
export function volumeGain(slider: number): number {
  const v = Math.min(100, Math.max(0, slider)) / 100;
  return v * v * 0.5;
}

/** Root mean square of a block of samples (-1 to 1), as 0 to 100 on a
 *  scale that shows quiet speech: 20 * log10 from -60 dB to 0 dB. */
export function levelFromSamples(samples: ArrayLike<number>): number {
  if (samples.length === 0) return 0;
  let sum = 0;
  for (let i = 0; i < samples.length; i++) {
    const sample = samples[i] ?? 0;
    sum += sample * sample;
  }
  const rms = Math.sqrt(sum / samples.length);
  if (rms <= 0) return 0;
  const db = 20 * Math.log10(rms);
  return Math.round(Math.min(100, Math.max(0, ((db + 60) / 60) * 100)));
}
