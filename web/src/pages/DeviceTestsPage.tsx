// Device tests: quick checks of a laptop's parts in the browser, opened on
// the customer's PC. Screen colours, keyboard, mouse and touchpad, touch
// screen, speakers, microphone and camera, each marked Pass / Fail / Skip by
// the technician, then copied as text or added to a run's notes. Nothing is
// recorded or sent: the microphone and camera are only shown on this screen.
// The logic is in deviceTests.ts.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useCallback, useEffect, useId, useRef, useState, type PointerEvent as ReactPointerEvent, type ReactNode } from "react";
import { Link, useSearchParams } from "react-router-dom";

import { api } from "../api";
import { ErrorNotice, Icon } from "../components/Bits";
import {
  EMPTY_KEYS,
  EMPTY_MOUSE,
  EXTRA_KEYS,
  KEYBOARD_ROWS,
  LAYOUT_CODES,
  MOUSE_BUTTONS,
  SCREEN_STEPS,
  appendToNotes,
  keyDown,
  keyName,
  keyUp,
  levelFromSamples,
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
  type KeySpec,
  type KeyState,
  type Mark,
  type MouseState,
  type SectionId,
} from "../deviceTests";
import "./DeviceTestsPage.css";

const STORE = "pcdoctor.device-tests";

function reducedMotion(): boolean {
  return typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
}

interface Saved {
  marks: Partial<Record<SectionId, Mark>>;
  notes: Partial<Record<SectionId, string>>;
}

function loadSaved(): Saved {
  try {
    const raw = window.sessionStorage.getItem(STORE);
    if (raw) {
      const value = JSON.parse(raw) as Saved;
      if (value && typeof value === "object") return { marks: value.marks ?? {}, notes: value.notes ?? {} };
    }
  } catch {
    // No storage (private window): the marks last until the page is left.
  }
  return { marks: {}, notes: {} };
}

// ----------------------------------------------------------------- marks

function MarkPicker({
  section,
  title,
  mark,
  note,
  onMark,
  onNote,
}: {
  section: SectionId;
  title: string;
  mark: Mark | undefined;
  note: string;
  onMark: (mark: Mark | undefined) => void;
  onNote: (note: string) => void;
}) {
  const id = useId();
  return (
    <div className="dt-mark">
      <fieldset className="choice-row">
        <legend>Result for {title.toLowerCase()}</legend>
        {(["pass", "fail", "skip"] as const).map((value) => (
          <label key={value} className={`choice dt-${value}`}>
            <input
              type="radio"
              name={`${id}-${section}`}
              value={value}
              checked={mark === value}
              onChange={() => onMark(value)}
            />
            {value === "pass" ? "Pass" : value === "fail" ? "Fail" : "Skip"}
          </label>
        ))}
        {mark && (
          <button type="button" className="btn quiet small" onClick={() => onMark(undefined)}>
            Clear
          </button>
        )}
      </fieldset>
      <label className="field dt-note">
        Note (optional)
        <input
          type="text"
          value={note}
          maxLength={300}
          placeholder={section === "keyboard" ? "J and K need a hard press" : "what you saw"}
          onChange={(event) => onNote(event.target.value)}
        />
      </label>
    </div>
  );
}

function Section({
  id,
  title,
  aside,
  children,
  marks,
}: {
  id: string;
  title: string;
  aside?: ReactNode;
  children: ReactNode;
  marks: ReactNode;
}) {
  return (
    <section className="section stack-12 dt-section" aria-labelledby={`dt-${id}`}>
      <div className="section-title">
        <h2 id={`dt-${id}`}>{title}</h2>
        {aside && <span className="muted small">{aside}</span>}
      </div>
      {children}
      {marks}
    </section>
  );
}

// ---------------------------------------------------------------- screen

function ScreenOverlay({ onClose }: { onClose: () => void }) {
  const [step, setStep] = useState(0);
  const [hint, setHint] = useState(true);
  const reduce = reducedMotion();
  const [moving, setMoving] = useState(!reduce);
  const box = useRef<HTMLDivElement>(null);
  const block = useRef<HTMLDivElement>(null);
  const current = stepAt(step);

  const go = useCallback(
    (by: 1 | -1) => {
      const next = nextStep(step, by);
      if (next < 0) onClose();
      else {
        setStep(next);
        setHint(true);
      }
    },
    [step, onClose],
  );

  // Full screen if the browser allows it; leaving full screen (Esc, F11)
  // ends the test, as Esc does not reach the page in full screen.
  useEffect(() => {
    const element = box.current;
    element?.focus();
    let entered = false;
    const changed = () => {
      if (document.fullscreenElement) entered = true;
      else if (entered) onClose();
    };
    document.addEventListener("fullscreenchange", changed);
    element?.requestFullscreen?.().catch(() => undefined);
    return () => {
      document.removeEventListener("fullscreenchange", changed);
      if (document.fullscreenElement) document.exitFullscreen?.().catch(() => undefined);
    };
  }, [onClose]);

  useEffect(() => {
    const timer = window.setTimeout(() => setHint(false), 2500);
    return () => window.clearTimeout(timer);
  }, [step, hint]);

  // The moving block, time-based so it moves at the same speed at any
  // refresh rate.
  useEffect(() => {
    if (current.id !== "motion" || !moving) return;
    let frame = 0;
    const started = performance.now();
    const tick = (now: number) => {
      const element = block.current;
      if (element) {
        const width = window.innerWidth + 160;
        const x = (((now - started) * 0.8) % width) - 160;
        element.style.transform = `translateX(${x}px)`;
      }
      frame = requestAnimationFrame(tick);
    };
    frame = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(frame);
  }, [current.id, moving]);

  return (
    <div
      ref={box}
      className="dt-screen"
      role="dialog"
      aria-modal="true"
      aria-label={`Screen test, ${current.name}, step ${step + 1} of ${SCREEN_STEPS.length}`}
      tabIndex={-1}
      style={{ background: current.background ?? "#2a2a2a" }}
      onClick={() => go(1)}
      onContextMenu={(event) => {
        event.preventDefault();
        go(-1);
      }}
      onKeyDown={(event) => {
        if (event.key === "Escape") onClose();
        else if (event.key === "Tab") {
          // Nothing to move to: keep the focus here so the keys keep working.
        } else if (event.key === "ArrowRight" || event.key === " " || event.key === "Enter" || event.key === "PageDown") go(1);
        else if (event.key === "ArrowLeft" || event.key === "Backspace" || event.key === "PageUp") go(-1);
        else if (event.key.toLowerCase() === "p" && current.id === "motion") setMoving((now) => !now);
        else if (event.key.toLowerCase() === "h") setHint(true);
        else return;
        event.preventDefault();
      }}
    >
      {current.id === "motion" && <div ref={block} className="dt-block" aria-hidden="true" />}
      {(hint || (current.id === "motion" && !moving)) && (
        <div className={reduce ? "dt-hint still" : "dt-hint"} role="status">
          <b>
            {step + 1} of {SCREEN_STEPS.length}: {current.name}.
          </b>{" "}
          {current.look}
          {current.id === "motion" && !moving && " Reduced motion is on, so the block is still: press P to move it."}
          <br />
          <span className="dt-hint-keys">Click or → for the next, right-click or ← to go back, Esc to leave, H for this help.</span>
        </div>
      )}
    </div>
  );
}

function ScreenTest() {
  const [open, setOpen] = useState(false);
  const opener = useRef<HTMLButtonElement>(null);
  const close = useCallback(() => {
    setOpen(false);
    window.setTimeout(() => opener.current?.focus(), 0);
  }, []);
  return (
    <>
      <p>
        Fills the screen with black, white, red, green, blue and grey, then a gradient and a moving block. Look closely
        at each one, at the edges as well as the middle. Dust looks like a dead pixel: wipe the screen first.
      </p>
      <div className="row">
        <button ref={opener} className="btn primary" onClick={() => setOpen(true)}>
          Start the screen test
        </button>
        <span className="muted small">Click or → for the next colour, Esc to leave.</span>
      </div>
      {open && <ScreenOverlay onClose={close} />}
    </>
  );
}

// -------------------------------------------------------------- keyboard

function KeyCap({ spec, keys, stuck }: { spec: KeySpec; keys: KeyState; stuck: Set<string> }) {
  const state = stuck.has(spec.code)
    ? "stuck"
    : keys.down[spec.code] !== undefined
      ? "down"
      : keys.bounces[spec.code]
        ? "bounced"
        : keys.seen.includes(spec.code)
          ? "seen"
          : "";
  return (
    <span className={`dt-key ${state}`} style={{ flexGrow: spec.width ?? 1, flexBasis: 0 }} data-code={spec.code}>
      {spec.label}
    </span>
  );
}

function KeyboardTest({ keys, setKeys }: { keys: KeyState; setKeys: (update: (now: KeyState) => KeyState) => void }) {
  const [active, setActive] = useState(false);
  const [now, setNow] = useState(() => performance.now());
  const lastEsc = useRef(Number.NEGATIVE_INFINITY);
  const button = useRef<HTMLButtonElement>(null);

  const stop = useCallback(() => {
    setActive(false);
    // A key still down when the test stops (held while clicking Stop) would
    // never see its release and show as stuck for good.
    setKeys(releaseAll);
    window.setTimeout(() => button.current?.focus(), 0);
  }, [setKeys]);

  useEffect(() => {
    if (!active) return;
    // Keys pressed in the full-screen colour test are its own (arrows, Esc).
    const forScreen = (event: KeyboardEvent) => event.target instanceof Element && !!event.target.closest(".dt-screen");
    const down = (event: KeyboardEvent) => {
      if (forScreen(event)) return;
      event.preventDefault();
      event.stopPropagation();
      const time = performance.now();
      // The second Esc of a quick pair ends the test and is not counted, so
      // it never shows as a double press.
      if (event.code === "Escape" && !event.repeat) {
        const pair = time - lastEsc.current < 800;
        lastEsc.current = pair ? Number.NEGATIVE_INFINITY : time;
        if (pair) {
          stop();
          return;
        }
      }
      setKeys((state) => keyDown(state, event.code, event.repeat, time));
    };
    const up = (event: KeyboardEvent) => {
      if (forScreen(event)) return;
      event.preventDefault();
      const time = performance.now();
      setKeys((state) => keyUp(state, event.code, time));
    };
    const blur = () => setKeys(releaseAll);
    window.addEventListener("keydown", down, true);
    window.addEventListener("keyup", up, true);
    window.addEventListener("blur", blur);
    return () => {
      window.removeEventListener("keydown", down, true);
      window.removeEventListener("keyup", up, true);
      window.removeEventListener("blur", blur);
    };
  }, [active, setKeys, stop]);

  // While a key is down, look again twice a second to show it as stuck.
  const anyDown = Object.keys(keys.down).length > 0;
  useEffect(() => {
    if (!anyDown) return;
    const timer = window.setInterval(() => setNow(performance.now()), 500);
    return () => window.clearInterval(timer);
  }, [anyDown]);

  const stuck = new Set(anyDown ? stuckKeys(keys, now) : []);
  const missing = untested(keys);
  const extra = otherKeys(keys);
  const repeated = Object.entries(keys.repeats).filter(([, count]) => count > 0);
  const bounced = Object.keys(keys.bounces);

  return (
    <>
      <p>
        Press every key once. Each one lights up when Windows sees it. A key that stays lit after you let go is stuck;
        an orange key went down twice from one press (a worn switch). The layout is a US keyboard; keys in other
        places on a UK or other layout still count.
      </p>
      <div className="row">
        {active ? (
          <button ref={button} className="btn primary" onClick={stop}>
            Stop the keyboard test
          </button>
        ) : (
          <button ref={button} className="btn primary" onClick={() => setActive(true)}>
            Start the keyboard test
          </button>
        )}
        <button className="btn quiet" onClick={() => setKeys(() => EMPTY_KEYS)} disabled={keys.presses === 0}>
          Clear the keys
        </button>
      </div>
      <p className={active ? "notice dt-live" : "muted small"} role="status">
        {active
          ? "Listening to the keyboard: every key goes to the test, Tab and Esc too. Press Esc twice quickly, or click Stop, to finish."
          : "Start it first: then Tab, F-keys and the arrows go to the test instead of the page."}
      </p>
      <div className="dt-keyboard" aria-hidden="true">
        {KEYBOARD_ROWS.map((row, index) => (
          <div className="dt-keyrow" key={index}>
            {row.map((spec) => (
              <KeyCap key={spec.code} spec={spec} keys={keys} stuck={stuck} />
            ))}
          </div>
        ))}
        <div className="dt-keyrow extra">
          {EXTRA_KEYS.map((spec) => (
            <KeyCap key={spec.code} spec={spec} keys={keys} stuck={stuck} />
          ))}
        </div>
      </div>
      <dl className="kv dt-facts">
        <dt>Pressed</dt>
        <dd>
          {LAYOUT_CODES.length - missing.length} of {LAYOUT_CODES.length} keys
          {keys.presses > 0 ? ` (${keys.presses} presses)` : ""}
        </dd>
        <dt>Not pressed yet</dt>
        <dd>{missing.length === 0 ? "none" : missing.map(keyName).join(", ")}</dd>
        {stuck.size > 0 && (
          <>
            <dt>Held down now</dt>
            <dd className="dt-bad">{[...stuck].map(keyName).join(", ")}</dd>
          </>
        )}
        {bounced.length > 0 && (
          <>
            <dt>Double presses</dt>
            <dd className="dt-bad">{bounced.map((code) => `${keyName(code)} (${keys.bounces[code]})`).join(", ")}</dd>
          </>
        )}
        {repeated.length > 0 && (
          <>
            <dt>Repeated while held</dt>
            <dd>{repeated.map(([code, count]) => `${keyName(code)} ${count}`).join(", ")}</dd>
          </>
        )}
        {extra.length > 0 && (
          <>
            <dt>Other keys</dt>
            <dd>{extra.map(keyName).join(", ")}</dd>
          </>
        )}
        <dt>Last pressed</dt>
        <dd className="mono">{keys.recent.length ? keys.recent.map(keyName).join("  ") : "-"}</dd>
      </dl>
      <p className="muted small">
        Fn never reaches the browser. The Windows key opens Start and Print Screen may take a screenshot: if they work,
        Windows shows it. Brightness, volume and other Fn keys work in Windows itself, not here.
      </p>
    </>
  );
}

// ----------------------------------------------------------------- mouse

function MouseTest({ mouse, setMouse }: { mouse: MouseState; setMouse: (update: (now: MouseState) => MouseState) => void }) {
  const pad = useRef<HTMLDivElement>(null);
  // Wheel events need a listener that is not passive, so the page does not
  // scroll while the wheel is tested.
  useEffect(() => {
    const element = pad.current;
    if (!element) return;
    const onWheel = (event: WheelEvent) => {
      event.preventDefault();
      setMouse((state) => wheel(state, event.deltaX, event.deltaY));
    };
    element.addEventListener("wheel", onWheel, { passive: false });
    return () => element.removeEventListener("wheel", onWheel);
  }, [setMouse]);

  return (
    <>
      <p>
        Click each button inside the box, roll the wheel both ways, and on a touchpad tap, two-finger scroll and press
        its corners. A count under &quot;double clicks&quot; that you did not make means a worn switch.
      </p>
      <div
        ref={pad}
        className="dt-pad"
        onMouseDown={(event) => {
          event.preventDefault();
          const time = performance.now();
          setMouse((state) => mouseDown(state, event.button, time));
        }}
        onMouseUp={(event) => {
          const time = performance.now();
          setMouse((state) => mouseUp(state, event.button, time));
        }}
        onMouseLeave={() => setMouse((state) => (state.down.length ? { ...state, down: [] } : state))}
        onContextMenu={(event) => event.preventDefault()}
        onAuxClick={(event) => event.preventDefault()}
      >
        <span className="muted">Click, scroll and press the side buttons here</span>
      </div>
      <ul className="dt-buttons" aria-label="Mouse buttons">
        {MOUSE_BUTTONS.map((item) => {
          const count = mouse.clicks[item.button] ?? 0;
          const bounces = mouse.bounces[item.button] ?? 0;
          const state = mouse.down.includes(item.button) ? "down" : bounces ? "bounced" : count ? "seen" : "";
          return (
            <li key={item.button} className={`dt-button ${state}`}>
              <b>{item.label}</b>
              <span>
                {count ? `${count} ${count === 1 ? "click" : "clicks"}` : "not clicked"}
                {bounces ? `, ${bounces} double` : ""}
              </span>
            </li>
          );
        })}
        <li className={`dt-button ${mouse.wheelUp + mouse.wheelDown ? "seen" : ""}`}>
          <b>Wheel</b>
          <span>
            up {mouse.wheelUp}, down {mouse.wheelDown}
            {mouse.wheelSide ? `, sideways ${mouse.wheelSide}` : ""}
          </span>
        </li>
      </ul>
      <div className="row">
        <button className="btn quiet" onClick={() => setMouse(() => EMPTY_MOUSE)}>
          Clear the counts
        </button>
      </div>
    </>
  );
}

function TouchTest({ points, setPoints }: { points: number; setPoints: (n: number) => void }) {
  const [dots, setDots] = useState<Record<number, { x: number; y: number }>>({});
  const supported = typeof navigator !== "undefined" && (navigator.maxTouchPoints ?? 0) > 0;
  const update = (event: ReactPointerEvent<HTMLDivElement>, remove: boolean) => {
    if (event.pointerType !== "touch") return;
    const rect = event.currentTarget.getBoundingClientRect();
    const next = { ...dots };
    if (remove) delete next[event.pointerId];
    else next[event.pointerId] = { x: event.clientX - rect.left, y: event.clientY - rect.top };
    setDots(next);
    const count = Object.keys(next).length;
    if (count > points) setPoints(count);
  };
  if (!supported) {
    return <p className="muted">This PC does not report a touch screen. Mark it Skip, or Fail if it should have one.</p>;
  }
  return (
    <>
      <p>
        Drag a finger over the whole box, into the corners, then put several fingers down at once. Every finger shows a
        dot. A patch where the dot stops following means a dead area of the touch screen. Windows reports up to{" "}
        {navigator.maxTouchPoints} fingers.
      </p>
      <div
        className="dt-touch"
        onPointerDown={(event) => update(event, false)}
        onPointerMove={(event) => update(event, false)}
        onPointerUp={(event) => update(event, true)}
        onPointerCancel={(event) => update(event, true)}
      >
        {Object.entries(dots).map(([id, dot]) => (
          <span key={id} className="dt-dot" style={{ transform: `translate(${dot.x - 22}px, ${dot.y - 22}px)` }} />
        ))}
      </div>
      <p className="small">Most fingers at once: {points}</p>
    </>
  );
}

// --------------------------------------------------------------- speakers

type AudioWindow = Window & { webkitAudioContext?: typeof AudioContext };

function newAudioContext(): AudioContext | null {
  const Ctor = window.AudioContext ?? (window as AudioWindow).webkitAudioContext;
  return Ctor ? new Ctor() : null;
}

const SOUNDS = [
  { id: "left", label: "Left only", pan: -1, sweep: false },
  { id: "right", label: "Right only", pan: 1, sweep: false },
  { id: "both", label: "Both", pan: 0, sweep: false },
  { id: "sweep", label: "Sweep (low to high)", pan: 0, sweep: true },
] as const;

function SpeakerTest() {
  const [volume, setVolume] = useState(20);
  const [playing, setPlaying] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const context = useRef<AudioContext | null>(null);
  const gain = useRef<GainNode | null>(null);
  const source = useRef<OscillatorNode | null>(null);

  const stop = useCallback(() => {
    try {
      source.current?.stop();
    } catch {
      // already stopped
    }
    source.current = null;
    setPlaying(null);
  }, []);

  useEffect(
    () => () => {
      try {
        source.current?.stop();
      } catch {
        // already stopped
      }
      void context.current?.close().catch(() => undefined);
    },
    [],
  );

  useEffect(() => {
    if (gain.current && context.current) gain.current.gain.setTargetAtTime(volumeGain(volume), context.current.currentTime, 0.02);
  }, [volume]);

  const play = (sound: (typeof SOUNDS)[number]) => {
    setError(null);
    stop();
    if (!context.current) context.current = newAudioContext();
    const ctx = context.current;
    if (!ctx) {
      setError("This browser cannot make sounds (no Web Audio). Play a sound from Windows Settings > System > Sound.");
      return;
    }
    void ctx.resume?.();
    const length = sound.sweep ? 8 : 2;
    const start = ctx.currentTime + 0.02;
    const osc = ctx.createOscillator();
    osc.type = "sine";
    if (sound.sweep) {
      osc.frequency.setValueAtTime(50, start);
      osc.frequency.exponentialRampToValueAtTime(15000, start + length);
    } else osc.frequency.setValueAtTime(440, start);
    const level = ctx.createGain();
    const fade = ctx.createGain(); // a short fade in and out: no clicks
    fade.gain.setValueAtTime(0, start);
    fade.gain.linearRampToValueAtTime(1, start + 0.05);
    fade.gain.setValueAtTime(1, start + length - 0.08);
    fade.gain.linearRampToValueAtTime(0, start + length);
    level.gain.value = volumeGain(volume);
    let last: AudioNode = osc.connect(fade).connect(level);
    if (sound.pan !== 0 && typeof ctx.createStereoPanner === "function") {
      const panner = ctx.createStereoPanner();
      panner.pan.value = sound.pan;
      last = last.connect(panner);
    }
    last.connect(ctx.destination);
    gain.current = level;
    source.current = osc;
    osc.onended = () => {
      if (source.current === osc) {
        source.current = null;
        setPlaying(null);
      }
    };
    osc.start(start);
    osc.stop(start + length);
    setPlaying(sound.id);
  };

  const now = SOUNDS.find((sound) => sound.id === playing);
  return (
    <>
      <p>
        Plays a tone from the left speaker, the right, both, then a sweep from deep to high. Listen for the wrong side,
        one side silent, crackling or a buzz at some point in the sweep (a loose part or a torn speaker). Start quiet
        and turn it up.
      </p>
      <label className="field dt-volume">
        Volume: {volume}%
        <input type="range" min={0} max={100} step={5} value={volume} onChange={(e) => setVolume(Number(e.target.value))} />
      </label>
      <div className="row">
        {SOUNDS.map((sound) => (
          <button
            key={sound.id}
            className={playing === sound.id ? "btn primary" : "btn"}
            aria-pressed={playing === sound.id}
            onClick={() => (playing === sound.id ? stop() : play(sound))}
          >
            {sound.label}
          </button>
        ))}
        <button className="btn quiet" onClick={stop} disabled={!playing}>
          Stop
        </button>
      </div>
      <p className="small" role="status">
        {now ? `Playing: ${now.label.toLowerCase()}.` : ""}
      </p>
      <ErrorNotice error={error} />
      <p className="muted small">
        No sound at all? Check the output device in the speaker icon on the taskbar, and that it is not muted.
      </p>
    </>
  );
}

// ------------------------------------------------------- microphone, camera

function mediaAvailable(): boolean {
  return typeof window !== "undefined" && window.isSecureContext && !!navigator.mediaDevices?.getUserMedia;
}

function mediaProblem(error: unknown, what: "microphone" | "camera"): string {
  const name = error instanceof Error || (error && typeof error === "object" && "name" in error) ? (error as Error).name : "";
  const privacy = what === "camera" ? "Camera" : "Microphone";
  if (name === "NotAllowedError" || name === "SecurityError")
    return `The ${what} was not allowed. Allow it from the icon in the address bar, and check Windows Settings > Privacy & security > ${privacy}.`;
  if (name === "NotFoundError" || name === "OverconstrainedError")
    return `No ${what} found. Look in Device Manager for a missing or disabled device, and check a privacy switch or key on the laptop.`;
  if (name === "NotReadableError" || name === "AbortError")
    return `Windows could not start the ${what}. Another app may be using it (close Teams, Zoom, the Camera app), or the driver failed.`;
  return `Could not start the ${what}.`;
}

function NotHere({ what }: { what: string }) {
  return (
    <div className="notice">
      <Icon name="info" />
      <span className="grow">
        The browser lets a page use the {what} only on a secure address, or on the PC running PC Doctor at{" "}
        <code>localhost</code>. Test it on this PC with the Windows {what === "camera" ? "Camera app" : "sound settings (Input)"}{" "}
        instead.
      </span>
    </div>
  );
}

function stopStream(stream: MediaStream | null) {
  stream?.getTracks().forEach((track) => track.stop());
}

function MicTest({ peak, setPeak }: { peak: number | undefined; setPeak: (n: number) => void }) {
  const [on, setOn] = useState(false);
  const [level, setLevel] = useState(0);
  const [device, setDevice] = useState("");
  const [error, setError] = useState<string | null>(null);
  const stream = useRef<MediaStream | null>(null);
  const context = useRef<AudioContext | null>(null);
  const frame = useRef(0);
  const peakRef = useRef(peak ?? 0);
  // Counts stops: a microphone granted after a stop (a second click while
  // Windows was still asking, or leaving the page) is stopped at once.
  const generation = useRef(0);
  const starting = useRef(false);

  // "Start again" clears the loudest level: measure afresh.
  useEffect(() => {
    if (peak === undefined) peakRef.current = 0;
  }, [peak]);

  const stop = useCallback(() => {
    generation.current++;
    cancelAnimationFrame(frame.current);
    stopStream(stream.current);
    stream.current = null;
    void context.current?.close().catch(() => undefined);
    context.current = null;
    setOn(false);
    setLevel(0);
  }, []);
  useEffect(() => stop, [stop]);

  const start = async () => {
    if (starting.current) return;
    starting.current = true;
    setError(null);
    const mine = generation.current;
    try {
      const media = await navigator.mediaDevices.getUserMedia({ audio: true, video: false });
      if (mine !== generation.current) {
        stopStream(media);
        return;
      }
      stream.current = media;
      setDevice(media.getAudioTracks()[0]?.label ?? "");
      const ctx = newAudioContext();
      if (!ctx) throw new Error("no Web Audio");
      context.current = ctx;
      const analyser = ctx.createAnalyser();
      analyser.fftSize = 2048;
      ctx.createMediaStreamSource(media).connect(analyser); // to the analyser only: never played or kept
      const samples = new Float32Array(analyser.fftSize);
      let lastShown = 0;
      const tick = (time: number) => {
        analyser.getFloatTimeDomainData(samples);
        const value = levelFromSamples(samples);
        if (value > peakRef.current) {
          peakRef.current = value;
          setPeak(value);
        }
        if (time - lastShown > 60) {
          lastShown = time;
          setLevel(value);
        }
        frame.current = requestAnimationFrame(tick);
      };
      frame.current = requestAnimationFrame(tick);
      setOn(true);
    } catch (problem) {
      stop();
      setError(mediaProblem(problem, "microphone"));
    } finally {
      starting.current = false;
    }
  };

  if (!mediaAvailable()) return <NotHere what="microphone" />;
  return (
    <>
      <p>
        Shows how loud the microphone hears. Speak, tap near it, then stay quiet: the bar should jump and fall back.
        Nothing is recorded or sent; the sound goes to the bar only.
      </p>
      <div className="row">
        {on ? (
          <button className="btn primary" onClick={stop}>
            Stop the microphone
          </button>
        ) : (
          <button className="btn primary" onClick={() => void start()}>
            Start the microphone
          </button>
        )}
      </div>
      <ErrorNotice error={error} />
      {on && (
        <div className="stack-8">
          <div
            className="dt-meter"
            role="meter"
            aria-label="Microphone level"
            aria-valuemin={0}
            aria-valuemax={100}
            aria-valuenow={level}
          >
            <span style={{ transform: `scaleX(${level / 100})` }} />
          </div>
          <p className="small">
            Level {level} · loudest {Math.round(peakRef.current)}
            {device ? ` · ${device}` : ""}
          </p>
        </div>
      )}
      {!on && peak !== undefined && <p className="small">Loudest level heard: {Math.round(peak)} of 100.</p>}
    </>
  );
}

function CameraTest({ setInfo }: { setInfo: (text: string) => void }) {
  const [on, setOn] = useState(false);
  const [size, setSize] = useState("");
  const [error, setError] = useState<string | null>(null);
  const video = useRef<HTMLVideoElement>(null);
  const stream = useRef<MediaStream | null>(null);
  // As for the microphone: a camera granted after a stop is stopped at once.
  const generation = useRef(0);
  const starting = useRef(false);

  const stop = useCallback(() => {
    generation.current++;
    stopStream(stream.current);
    stream.current = null;
    if (video.current) video.current.srcObject = null;
    setOn(false);
  }, []);
  useEffect(() => stop, [stop]);
  // Leaving the tab stops the camera too, so its light does not stay on.
  useEffect(() => {
    const hidden = () => {
      if (document.visibilityState === "hidden") stop();
    };
    document.addEventListener("visibilitychange", hidden);
    return () => document.removeEventListener("visibilitychange", hidden);
  }, [stop]);

  const start = async () => {
    if (starting.current) return;
    starting.current = true;
    setError(null);
    const mine = generation.current;
    try {
      const media = await navigator.mediaDevices.getUserMedia({ video: true, audio: false });
      if (mine !== generation.current) {
        stopStream(media);
        return;
      }
      stream.current = media;
      const track = media.getVideoTracks()[0];
      track?.addEventListener("ended", () => {
        stop();
        setError("The camera stopped: unplugged, switched off, or taken by another app.");
      });
      setOn(true);
      if (video.current) {
        video.current.srcObject = media;
        await video.current.play().catch(() => undefined);
      }
      const settings = track?.getSettings?.() ?? {};
      if (settings.width && settings.height) {
        const text = `${settings.width} x ${settings.height}`;
        setSize(text);
        setInfo(text);
      }
    } catch (problem) {
      stop();
      setError(mediaProblem(problem, "camera"));
    } finally {
      starting.current = false;
    }
  };

  if (!mediaAvailable()) return <NotHere what="camera" />;
  return (
    <>
      <p>
        Shows the camera picture here only: nothing is recorded or sent, and it stops when you click Stop or leave the
        page. Check focus, colour, dark spots and that the camera light comes on.
      </p>
      <div className="row">
        {on ? (
          <button className="btn primary" onClick={stop}>
            Stop the camera
          </button>
        ) : (
          <button className="btn primary" onClick={() => void start()}>
            Start the camera
          </button>
        )}
        {on && size && <span className="small">Picture {size}</span>}
      </div>
      <ErrorNotice error={error} />
      <video ref={video} className="dt-video" hidden={!on} muted playsInline aria-label="Camera picture" />
    </>
  );
}

// ---------------------------------------------------------------- summary

function Summary({ text, runId, master }: { text: string; runId: string | null; master: boolean }) {
  const [copied, setCopied] = useState<string | null>(null);
  const [fallback, setFallback] = useState(false);
  const client = useQueryClient();
  const run = useQuery({
    queryKey: ["run", runId],
    queryFn: () => api.run(runId as string),
    enabled: master && !!runId,
  });
  const save = useMutation({
    mutationFn: async () => {
      const fresh = await api.run(runId as string);
      const notes = appendToNotes(fresh.notes, text);
      // The notes hold 20000 characters: never cut the results off and say
      // they were added.
      if (!notes.endsWith(text)) throw new Error("The run's notes are too long to add the results. Copy them instead.");
      return api.updateRun(runId as string, { notes });
    },
    onSuccess: () => client.invalidateQueries({ queryKey: ["run", runId] }),
  });

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(text);
      setFallback(false);
      setCopied("Copied the results as text.");
    } catch {
      setFallback(true);
      setCopied("The browser did not allow copying. Select the text below and copy it.");
    }
  };

  return (
    <section className="section stack-12" aria-labelledby="dt-summary">
      <div className="section-title">
        <h2 id="dt-summary">Results</h2>
        <span className="muted small">to paste into a job note or a message</span>
      </div>
      {fallback ? (
        <textarea className="dt-text" readOnly value={text} rows={Math.min(12, text.split("\n").length + 1)} aria-label="Results as text" />
      ) : (
        <pre className="dt-text">{text}</pre>
      )}
      <div className="row">
        <button className="btn primary" onClick={() => void copy()}>
          Copy results as text
        </button>
        {master && runId && (
          <button className="btn" onClick={() => save.mutate()} disabled={save.isPending || !run.data}>
            Add to the run&apos;s notes
          </button>
        )}
        {master && runId && run.data && (
          <Link to={`/runs/${encodeURIComponent(runId)}`}>Back to the run{run.data.label ? `: ${run.data.label}` : ""}</Link>
        )}
      </div>
      <p className="small" role="status">
        {save.isSuccess ? "Added to the run's notes." : copied}
      </p>
      <ErrorNotice error={save.error ?? run.error} />
    </section>
  );
}

// ------------------------------------------------------------------- page

export function DeviceTestsPage({ master = false }: { master?: boolean }) {
  const [params] = useSearchParams();
  const runId = params.get("run");
  const [saved, setSaved] = useState<Saved>(loadSaved);
  const [keys, setKeysState] = useState<KeyState>(EMPTY_KEYS);
  const [mouse, setMouseState] = useState<MouseState>(EMPTY_MOUSE);
  const [touchPoints, setTouchPoints] = useState(0);
  const [micPeak, setMicPeak] = useState<number | undefined>(undefined);
  const [camera, setCamera] = useState<string | undefined>(undefined);
  const [opened] = useState(() => new Date());

  const setKeys = useCallback((update: (now: KeyState) => KeyState) => setKeysState(update), []);
  const setMouse = useCallback((update: (now: MouseState) => MouseState) => setMouseState(update), []);

  useEffect(() => {
    try {
      window.sessionStorage.setItem(STORE, JSON.stringify(saved));
    } catch {
      // no storage: nothing to keep
    }
  }, [saved]);

  const marks = (section: SectionId, title: string) => (
    <MarkPicker
      section={section}
      title={title}
      mark={saved.marks[section]}
      note={saved.notes[section] ?? ""}
      onMark={(mark) => setSaved((now) => ({ ...now, marks: { ...now.marks, [section]: mark } }))}
      onNote={(note) => setSaved((now) => ({ ...now, notes: { ...now.notes, [section]: note } }))}
    />
  );

  const text = resultsText({
    marks: saved.marks,
    notes: saved.notes,
    keys,
    mouse,
    touchPoints,
    micPeak,
    camera,
    when: opened,
  });

  const clearAll = () => {
    setSaved({ marks: {}, notes: {} });
    setKeysState(EMPTY_KEYS);
    setMouseState(EMPTY_MOUSE);
    setTouchPoints(0);
    setMicPeak(undefined);
    setCamera(undefined);
  };

  return (
    <div className="stack-24 dt-page">
      <div className="page-head">
        <div>
          <h1>Device tests</h1>
          <p className="sub">
            Check a laptop&apos;s screen, keyboard, touchpad, speakers, microphone and camera from this browser. Open
            this page on the PC being checked, try each part, and mark it Pass, Fail or Skip.
          </p>
        </div>
        <button className="btn quiet" onClick={clearAll}>
          Start again
        </button>
      </div>

      <Section id="screen" title="Screen" aside="dead and stuck pixels, bleed, banding, ghosting" marks={marks("screen", "Screen")}>
        <ScreenTest />
      </Section>
      <Section id="keyboard" title="Keyboard" aside="US layout shown" marks={marks("keyboard", "Keyboard")}>
        <KeyboardTest keys={keys} setKeys={setKeys} />
      </Section>
      <Section id="mouse" title="Mouse and touchpad" marks={marks("mouse", "Mouse and touchpad")}>
        <MouseTest mouse={mouse} setMouse={setMouse} />
      </Section>
      <Section id="touch" title="Touch screen" marks={marks("touch", "Touch screen")}>
        <TouchTest points={touchPoints} setPoints={setTouchPoints} />
      </Section>
      <Section id="speakers" title="Speakers" aside="starts at a low volume" marks={marks("speakers", "Speakers")}>
        <SpeakerTest />
      </Section>
      <Section id="microphone" title="Microphone" aside="asks first; nothing is recorded" marks={marks("microphone", "Microphone")}>
        <MicTest peak={micPeak} setPeak={setMicPeak} />
      </Section>
      <Section id="camera" title="Camera" aside="asks first; nothing is recorded" marks={marks("camera", "Camera")}>
        <CameraTest setInfo={setCamera} />
      </Section>
      <Summary text={text} runId={runId} master={master} />
    </div>
  );
}
