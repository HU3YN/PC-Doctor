// The graphics load test: our own WebGL2 scene whose load rises in fixed
// steps for a chosen time, with the frame rate measured every second. While
// it runs, the live tiles above keep updating from the session, so the
// technician sees the graphics card's temperature, clock and fan under load.
import { useEffect, useId, useRef, useState, type ReactNode } from "react";

import type { LiveBenchmark } from "../api";
import { formatDuration, formatNumber } from "../format";
import { createScene, webgl2Available, type Scene } from "../gpuScene";
import {
  DURATIONS_MIN,
  RENDER_HEIGHT,
  RENDER_WIDTH,
  STEPS,
  TEST_VERSION,
  clearResults,
  saveResult,
  savedResults,
  stepAt,
  summarize,
  type Frame,
  type SavedResult,
  type Summary,
} from "../gpuTest";
import { ErrorNotice, Icon, TableWrap } from "./Bits";
import { TimeChart } from "./Charts";

type Phase = "idle" | "setup" | "running" | "done";

interface Running {
  elapsed: number;
  step: number;
  fps: number;
}

function reducedMotion(): boolean {
  return typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
}

export interface GpuLoadTestProps {
  /** The newest sensor time of the live session, to mark the test on its charts. */
  sensorClock?: () => number | null;
  /** Keeps the result with the live session (when one is open). */
  onResult?: (result: LiveBenchmark) => Promise<unknown>;
  /** Shown beside the scene while it runs: the readings to watch. */
  watch?: ReactNode;
  /** Where the CPU load test starts: the Test center link when it is there. */
  cpuTestPlace?: ReactNode;
}

export function GpuLoadTest({ sensorClock, onResult, watch, cpuTestPlace = "the PC Doctor window" }: GpuLoadTestProps) {
  const [phase, setPhase] = useState<Phase>("idle");
  const [minutes, setMinutes] = useState(3);
  const [supported] = useState(() => webgl2Available());
  const [error, setError] = useState<string | null>(null);
  const [running, setRunning] = useState<Running | null>(null);
  const [summary, setSummary] = useState<(Summary & { completed: boolean; why?: string }) | null>(null);
  const [saved, setSaved] = useState<SavedResult[]>(() => savedResults());
  const [sent, setSent] = useState<"no" | "sending" | "yes" | "failed">("no");
  const canvas = useRef<HTMLCanvasElement>(null);
  const stopRef = useRef<((why?: string) => void) | null>(null);
  const stopButton = useRef<HTMLButtonElement>(null);
  const name = useId();
  const reduce = reducedMotion();

  // Leaving the page stops the test at once.
  useEffect(() => () => stopRef.current?.("left"), []);

  useEffect(() => {
    if (phase !== "running" || !canvas.current) return;
    let scene: Scene;
    try {
      scene = createScene(canvas.current);
    } catch (problem) {
      setError(problem instanceof Error ? problem.message : String(problem));
      setPhase("setup");
      return;
    }
    const total = minutes * 60;
    const frames: Frame[] = [];
    const tStart = sensorClock?.() ?? undefined;
    let frameId = 0;
    let begun = 0;
    let previous = 0;
    let lastShown = -1;
    let over = false;

    const end = (completed: boolean, why?: string) => {
      if (over) return;
      over = true;
      cancelAnimationFrame(frameId);
      document.removeEventListener("visibilitychange", hidden);
      canvas.current?.removeEventListener("webglcontextlost", lost);
      stopRef.current = null;
      const seconds = begun ? Math.min(total, (performance.now() - begun) / 1000) : 0;
      // Free everything and give the context back at once: the canvas
      // leaving the page frees it only when the browser next cleans up, and
      // browsers allow only about 16 contexts at a time.
      scene.dispose(true);
      if (why === "left") return;
      const result = summarize(frames, seconds, total);
      setSummary({ ...result, completed, why });
      setPhase("done");
      setRunning(null);
      if (frames.length === 0) return;
      setSaved(
        saveResult({
          at: new Date().toISOString(),
          version: TEST_VERSION,
          minutes,
          seconds: result.seconds,
          avgFps: result.avgFps,
          low1Fps: result.low1Fps,
          score: result.score,
          completed,
          renderer: scene.renderer,
        }),
      );
      if (onResult) {
        const tEnd = sensorClock?.() ?? undefined;
        setSent("sending");
        onResult({
          name: "gpu_webgl",
          version: TEST_VERSION,
          seconds: result.seconds,
          avg_fps: result.avgFps,
          low_1pct_fps: result.low1Fps,
          score: result.score,
          completed,
          renderer: scene.renderer || undefined,
          t_start: tStart,
          t_end: tEnd,
        }).then(
          () => setSent("yes"),
          () => setSent("failed"),
        );
      }
    };
    const hidden = () => {
      if (document.visibilityState === "hidden") end(false, "The test stopped because this tab was hidden.");
    };
    const lost = (event: Event) => {
      event.preventDefault();
      end(false, "The graphics card stopped answering the browser (the WebGL context was lost). The driver may have reset.");
    };
    stopRef.current = (why) => end(false, why);
    document.addEventListener("visibilitychange", hidden);
    canvas.current.addEventListener("webglcontextlost", lost);
    stopButton.current?.focus();

    const tick = (now: number) => {
      if (over) return;
      const at = begun ? (now - begun) / 1000 : 0;
      if (begun && at >= total) {
        end(true);
        return;
      }
      if (begun && second(at)) {
        const recent = frames.filter((frame) => frame.at >= at - 1).length;
        setRunning({ elapsed: at, step: stepAt(at, total), fps: recent });
      }
      // The card is still busy: look again at the next screen refresh.
      if (scene.ready()) {
        if (!begun) {
          begun = now;
        } else {
          frames.push({ at, ms: now - previous, draws: STEPS[stepAt(at, total)]! });
        }
        previous = now;
        scene.frame(at, STEPS[stepAt(at, total)]!);
      }
      frameId = requestAnimationFrame(tick);
    };
    const second = (at: number) => {
      const whole = Math.floor(at);
      if (whole === lastShown) return false;
      lastShown = whole;
      return true;
    };
    // Build everything and wait for it before the clock starts, so shader
    // compiling is not counted.
    scene.frame(0, 1);
    scene.finish();
    frameId = requestAnimationFrame(tick);
    return () => end(false, "left");
    // The test runs once per start; later prop changes must not restart it.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [phase]);

  if (!supported) {
    return (
      <section className="section stack-12" aria-labelledby="gpu-test">
        <h2 id="gpu-test">Graphics load test</h2>
        <div className="notice warn">
          <Icon name="warning" />
          <p>
            This browser cannot run the graphics load test: WebGL2 is not available here (it may be turned off, or
            the graphics driver is missing or blocked). Try another browser, or update the graphics driver.
          </p>
        </div>
      </section>
    );
  }

  return (
    <section className="section stack-12" aria-labelledby="gpu-test">
      <div className="section-title">
        <h2 id="gpu-test">Graphics load test</h2>
        {phase === "idle" || phase === "done" ? (
          <button className="btn" onClick={() => setPhase("setup")}>
            {phase === "done" ? "Run it again" : "Graphics load test"}
          </button>
        ) : null}
      </div>
      <p className="muted small prose">
        For a full power test, start the CPU load test in {cpuTestPlace} at the same time, then watch the
        CPU + GPU power tile.
      </p>
      {phase === "setup" && (
        <div className="card stack-12">
          <div className="notice warn">
            <Icon name="warning" />
            <div className="stack-8">
              <p>
                This test loads the graphics card fully for the whole time you choose. Watch the GPU temperature and
                hot spot above while it runs, and press Stop if they go into warning or the PC misbehaves.
              </p>
              {reduce && (
                <p>
                  This computer is set to reduce motion. The test shows a moving 3D scene for the whole time. Start it
                  only if that is all right for you.
                </p>
              )}
            </div>
          </div>
          <fieldset className="choice-row">
            <legend>How long</legend>
            {DURATIONS_MIN.map((value) => (
              <label key={value} className="choice">
                <input
                  type="radio"
                  name={name}
                  value={value}
                  checked={minutes === value}
                  onChange={() => setMinutes(value)}
                />
                {value} min
              </label>
            ))}
          </fieldset>
          <ErrorNotice error={error} />
          <div className="row">
            <button
              className="btn primary"
              onClick={() => {
                setError(null);
                setSummary(null);
                setSent("no");
                setRunning({ elapsed: 0, step: 0, fps: 0 });
                setPhase("running");
              }}
            >
              {reduce ? "Start anyway" : "Start the test"}
            </button>
            <button className="btn quiet" onClick={() => setPhase(summary ? "done" : "idle")}>
              Cancel
            </button>
          </div>
        </div>
      )}
      {phase === "running" && (
        <div className="gpu-run">
          <div className="gpu-stage">
            <canvas
              ref={canvas}
              width={RENDER_WIDTH}
              height={RENDER_HEIGHT}
              className="gpu-canvas"
              aria-label="The graphics load test's moving scene"
              role="img"
            />
          </div>
          <div className="gpu-side stack-12">
            <button ref={stopButton} className="btn danger big" onClick={() => stopRef.current?.()}>
              Stop
            </button>
            <dl className="gpu-figures" aria-live="off">
              <div>
                <dt>Time</dt>
                <dd>
                  {formatDuration(running?.elapsed ?? 0)} of {minutes} min
                </dd>
              </div>
              <div>
                <dt>Load step</dt>
                <dd>
                  {(running?.step ?? 0) + 1} of {STEPS.length}
                </dd>
              </div>
              <div>
                <dt>Frames per second</dt>
                <dd>{running && running.elapsed >= 1 ? formatNumber(running.fps) : "-"}</dd>
              </div>
            </dl>
            {watch}
          </div>
        </div>
      )}
      {phase === "done" && summary && <Result summary={summary} sent={sent} />}
      {saved.length > 0 && (
        <details className="stack-8">
          <summary>Earlier results in this browser ({saved.length})</summary>
          <TableWrap label="Earlier graphics load test results">
            <table>
              <thead>
                <tr>
                  <th>When</th>
                  <th>Graphics card (as the browser names it)</th>
                  <th className="num">Length</th>
                  <th className="num">Average FPS</th>
                  <th className="num">1% low FPS</th>
                  <th className="num">Score</th>
                </tr>
              </thead>
              <tbody>
                {saved.map((item) => (
                  <tr key={item.at}>
                    <td>{new Date(item.at).toLocaleString()}</td>
                    <td className="wrap-anywhere">{item.renderer || "-"}</td>
                    <td className="num">{formatDuration(item.seconds)}</td>
                    <td className="num">{formatNumber(item.avgFps)}</td>
                    <td className="num">{formatNumber(item.low1Fps)}</td>
                    <td className="num">
                      {formatNumber(item.score)}
                      {item.version !== TEST_VERSION ? ` (test v${item.version})` : ""}
                      {item.completed ? "" : " (stopped early)"}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
          <button
            className="btn quiet small"
            onClick={() => {
              clearResults();
              setSaved([]);
            }}
          >
            Forget these results
          </button>
        </details>
      )}
    </section>
  );
}

function Result({ summary, sent }: { summary: Summary & { completed: boolean; why?: string }; sent: string }) {
  // The Stop button the keyboard was on is gone: move to the result instead
  // of dropping focus to the top of the page.
  const heading = useRef<HTMLHeadingElement>(null);
  useEffect(() => heading.current?.focus(), []);
  return (
    <div className="card stack-12">
      <h3 ref={heading} tabIndex={-1}>
        {summary.completed ? "Result" : "Stopped early"}
      </h3>
      {summary.why && <p>{summary.why}</p>}
      {summary.frames === 0 ? (
        <p className="muted">It stopped before the first frame was measured, so there is no result.</p>
      ) : (
        <>
          <div className="cluster">
            <Figure label="Average FPS" value={formatNumber(summary.avgFps)} />
            <Figure label="1% low FPS" value={formatNumber(summary.low1Fps)} />
            <Figure label="Score" value={formatNumber(summary.score)} />
            <Figure label="Ran for" value={formatDuration(summary.seconds)} />
          </div>
          <p className="muted small prose">
            The score is how many times the scene was drawn per second, on average. It can only be compared with
            other runs of this same test (version {TEST_VERSION}) for the same length on a screen with the same
            refresh rate (60 Hz, 144 Hz...), not with any other benchmark or game.{summary.completed ? "" : " This run was stopped early, so its score is not comparable."} The
            frame rate cannot go above the screen&apos;s refresh rate, so on a fast card the first steps all show
            the same FPS; the heavier steps tell cards apart.
          </p>
          {summary.perSecond.length > 1 && (
            <TimeChart
              title="Frames per second"
              unit="FPS"
              zeroBased
              rows={summary.perSecond.map((row) => ({ t: row.t, fps: row.fps }))}
              series={[{ key: "fps", label: "Frames per second", color: "var(--series-2)" }]}
              note={`The load rises in ${STEPS.length} equal steps, so the line steps down as the test goes on.`}
            />
          )}
          <p className="small muted">
            {sent === "sending"
              ? "Saving the result with the live session..."
              : sent === "yes"
                ? "Saved in this browser and with the live session."
                : sent === "failed"
                  ? "Saved in this browser. It could not be saved with the live session (it may have ended)."
                  : "Saved in this browser."}
          </p>
        </>
      )}
    </div>
  );
}

function Figure({ label, value }: { label: string; value: string }) {
  return (
    <div className="readout plain">
      <div className="label">{label}</div>
      <div className="value">{value}</div>
    </div>
  );
}
