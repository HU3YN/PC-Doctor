// The test center: every test the PC Doctor window can run, started from
// here and watched live here. The window does the work in hidden processes
// and writes its status every second; this page reads it through
// GET /api/bench and asks the window to start or stop through the API.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useId, useMemo, useState, type CSSProperties, type ReactNode } from "react";
import { Link, useLocation, useNavigate } from "react-router-dom";

import {
  api,
  type BenchHistoryItem,
  type BenchInfo,
  type BenchJob,
  type BenchKind,
  type BenchOptions,
  type BenchProgress,
  type BenchStep,
  type BenchStepId,
} from "../api";
import {
  CHECK_STEPS,
  DISK_SIZES,
  EMPTY_LIVE_HISTORY,
  JOB_STATE_WORD,
  KIND_TITLE,
  LOAD_SECONDS,
  MEMORY_DURATIONS,
  NETWORK_SECONDS,
  STEP_STATE_WORD,
  TARGET_NAMES,
  TESTS,
  WORKUP_STEPS,
  aboutTime,
  addSample,
  clock,
  currentProgress,
  defaultOptions,
  estimateSeconds,
  figureText,
  figures,
  isThisPc,
  optionsFor,
  outcomeOf,
  pageMode,
  pollEvery,
  safeRunUrl,
  smooth,
  workupPercent,
  type Asked,
  type Figure,
  type LiveHistory,
  type OptionChoice,
  type TestDefinition,
} from "../bench";
import { ErrorNotice, Icon, Loading } from "../components/Bits";
import { formatDateTime } from "../format";
import "./BenchPage.css";

// ----------------------------------------------------------------- glyphs

const GLYPHS: Record<BenchKind, ReactNode> = {
  check: (
    <>
      <rect x="5" y="3.5" width="14" height="18" rx="2.5" />
      <path d="M9 3.5h6v2.5H9zM8.5 13l2.4 2.4 4.6-4.8" />
    </>
  ),
  workup: (
    <>
      <path d="M4 6h3M4 12h3M4 18h3" />
      <rect x="9.5" y="4" width="10.5" height="4" rx="1.5" />
      <rect x="9.5" y="10" width="7.5" height="4" rx="1.5" />
      <rect x="9.5" y="16" width="5" height="4" rx="1.5" />
    </>
  ),
  cpu: (
    <>
      <rect x="6" y="6" width="12" height="12" rx="2" />
      <rect x="9.5" y="9.5" width="5" height="5" rx="1" />
      <path d="M9 3v3M15 3v3M9 18v3M15 18v3M3 9h3M3 15h3M18 9h3M18 15h3" />
    </>
  ),
  power: <path d="M13.5 2.5 5.5 13.5h6l-1 8 8-11h-6l1-8Z" />,
  memory: (
    <>
      <rect x="2.5" y="7" width="19" height="9" rx="1.5" />
      <path d="M6 10v3M9.5 10v3M13 10v3M16.5 10v3M5 16v2.5M19 16v2.5" />
    </>
  ),
  disk: (
    <>
      <rect x="3" y="5" width="18" height="14" rx="2.5" />
      <circle cx="10" cy="12" r="3.5" />
      <path d="M17 9v.01M17 15h.01" />
    </>
  ),
  network: <path d="M3 9.5a13 13 0 0 1 18 0M6 13a8.5 8.5 0 0 1 12 0M9 16.5a4 4 0 0 1 6 0M12 20h.01" />,
  monitor: <path d="M2.5 12.5h4l2.5-6 4 11 2.5-5h6" />,
};

function Glyph({ kind }: { kind: BenchKind }) {
  return (
    <span className="bench-glyph" aria-hidden="true">
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round">
        {GLYPHS[kind]}
      </svg>
    </span>
  );
}

// ----------------------------------------------------------- data + time

// The last few minutes of live numbers, by job, kept while the app is open
// so leaving the page and coming back keeps the charts.
let kept: LiveHistory = EMPTY_LIVE_HISTORY;

function historyKey(info: BenchInfo): { key: string; progress: BenchProgress | null } {
  const job = info.status?.job;
  if (!job) return { key: "", progress: null };
  const { progress, step } = currentProgress(job);
  return { key: `${job.id}:${step ?? ""}`, progress };
}

/** Exported for tests: forget the kept charts. */
export function forgetLiveHistory() {
  kept = EMPTY_LIVE_HISTORY;
}

function useBench(asked: Asked | null) {
  return useQuery({
    queryKey: ["bench"],
    queryFn: async () => {
      const info = await api.bench();
      const { key, progress } = historyKey(info);
      kept = addSample(kept, key, progress);
      return { info, history: kept };
    },
    // react-query does not poll a hidden tab (refetchIntervalInBackground is
    // off), so this is "1 s busy, 5 s idle, paused while hidden".
    // Right after a start, every second until the window shows it.
    refetchInterval: (query) => pollEvery(query.state.data?.info, typeof document !== "undefined" && document.hidden, asked),
    retry: false,
  });
}

/** A clock that ticks four times a second while `on`, for the smooth timer and bar. */
function useNow(on: boolean): number {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (!on) return;
    const timer = window.setInterval(() => setNow(Date.now()), 250);
    return () => window.clearInterval(timer);
  }, [on]);
  return now;
}

// --------------------------------------------------------------- options

function Choices<T extends string | number>({
  legend,
  name,
  choices,
  value,
  onChange,
  disabled,
}: {
  legend: string;
  name: string;
  choices: OptionChoice<T>[];
  value: T | undefined;
  onChange: (value: T) => void;
  disabled: boolean;
}) {
  return (
    <fieldset className="bench-choices" disabled={disabled}>
      <legend>{legend}</legend>
      <div className="bench-choice-row">
        {choices.map((choice) => (
          <label key={String(choice.value)} className="bench-choice">
            <input
              type="radio"
              name={name}
              checked={value === choice.value}
              onChange={() => onChange(choice.value)}
            />
            {choice.label}
          </label>
        ))}
      </div>
    </fieldset>
  );
}

function Toggle({
  label,
  checked,
  onChange,
  disabled,
}: {
  label: string;
  checked: boolean;
  onChange: (on: boolean) => void;
  disabled: boolean;
}) {
  return (
    <label className="bench-toggle">
      <input type="checkbox" checked={checked} onChange={(event) => onChange(event.target.checked)} disabled={disabled} />
      <span className="bench-switch" aria-hidden="true" />
      {label}
    </label>
  );
}

function Options({
  kind,
  options,
  set,
  disabled,
}: {
  kind: BenchKind;
  options: BenchOptions;
  set: (patch: BenchOptions) => void;
  disabled: boolean;
}) {
  const id = useId();
  switch (kind) {
    case "disk":
      return (
        <div className="bench-options">
          <label className="bench-drive">
            <span>Drive</span>
            <input
              value={options.drive ?? ""}
              onChange={(event) => set({ drive: event.target.value.slice(0, 2) })}
              maxLength={2}
              disabled={disabled}
              autoComplete="off"
              spellCheck={false}
              aria-describedby={`${id}-drive`}
            />
            <span id={`${id}-drive`} className="muted small">
              letter
            </span>
          </label>
          <Choices legend="Test file" name={`${id}-size`} choices={DISK_SIZES} value={options.size_mb} onChange={(size_mb) => set({ size_mb })} disabled={disabled} />
        </div>
      );
    case "network":
      return (
        <div className="bench-options">
          <Choices legend="Length" name={`${id}-sec`} choices={NETWORK_SECONDS} value={options.seconds} onChange={(seconds) => set({ seconds })} disabled={disabled} />
        </div>
      );
    case "cpu":
    case "power":
      return (
        <div className="bench-options">
          <Choices legend="Length" name={`${id}-sec`} choices={LOAD_SECONDS} value={options.seconds} onChange={(seconds) => set({ seconds })} disabled={disabled} />
          <Toggle label="Read temperatures (installs a sensor driver while it runs)" checked={options.temps ?? true} onChange={(temps) => set({ temps })} disabled={disabled} />
        </div>
      );
    case "memory":
      return (
        <div className="bench-options">
          <Choices legend="Length" name={`${id}-dur`} choices={MEMORY_DURATIONS} value={options.duration} onChange={(duration) => set({ duration })} disabled={disabled} />
        </div>
      );
    case "workup": {
      const steps = options.steps ?? [];
      const flip = (step: BenchStepId, on: boolean) =>
        set({ steps: on ? WORKUP_STEPS.map((c) => c.value).filter((s) => s === step || steps.includes(s)) : steps.filter((s) => s !== step) });
      return (
        <div className="bench-options">
          <fieldset className="bench-choices" disabled={disabled}>
            <legend>Steps</legend>
            <div className="bench-choice-row">
              {WORKUP_STEPS.map((choice) => (
                <label key={choice.value} className="bench-choice">
                  <input type="checkbox" checked={steps.includes(choice.value)} onChange={(event) => flip(choice.value, event.target.checked)} />
                  {choice.label}
                </label>
              ))}
            </div>
          </fieldset>
          <Toggle label="Read temperatures in the CPU step" checked={options.temps ?? true} onChange={(temps) => set({ temps })} disabled={disabled} />
        </div>
      );
    }
    default:
      return null;
  }
}

function TestCard({
  test,
  lead,
  blocked,
  why,
  onStarted,
}: {
  test: TestDefinition;
  lead: boolean;
  blocked: boolean;
  why: string | null;
  onStarted: (id: string) => void;
}) {
  const client = useQueryClient();
  const [options, setOptions] = useState<BenchOptions>(() => defaultOptions(test.kind));
  const clean = optionsFor(test.kind, options);
  const start = useMutation({
    mutationFn: () => api.startBench(test.kind, clean ?? {}),
    onSuccess: (accepted) => {
      onStarted(accepted.request_id);
      return client.invalidateQueries({ queryKey: ["bench"] });
    },
  });
  const titleId = useId();
  const problem =
    clean === null ? (test.kind === "disk" ? "Type one drive letter, for example C." : "Tick at least one step.") : null;
  return (
    <article className={lead ? "bench-card lead" : "bench-card"} aria-labelledby={titleId}>
      <div className="bench-card-top">
        <Glyph kind={test.kind} />
        <div className="grow stack-4">
          <h3 id={titleId}>{test.title}</h3>
          <span className="bench-estimate">{aboutTime(estimateSeconds(test.kind, clean ?? options))}</span>
        </div>
      </div>
      <p className="bench-blurb">{test.blurb}</p>
      <p className="bench-watch">{test.watch}</p>
      <Options kind={test.kind} options={options} set={(patch) => setOptions((now) => ({ ...now, ...patch }))} disabled={blocked || start.isPending} />
      <div className="bench-card-foot">
        <button
          className={lead ? "btn primary big" : "btn big"}
          onClick={() => start.mutate()}
          disabled={blocked || start.isPending || clean === null}
        >
          {start.isPending ? "Asking the window..." : "Start"}
        </button>
        {(problem || why) && <span className="muted small">{problem ?? why}</span>}
      </div>
      <ErrorNotice error={start.error} />
    </article>
  );
}

// ------------------------------------------------------------ live panel

function Spark({ values, tone }: { values: number[] | undefined; tone: string }) {
  if (!values || values.length < 2) return <div className="bench-spark empty" aria-hidden="true" />;
  const min = Math.min(...values);
  const max = Math.max(...values);
  const span = max - min || Math.abs(max) * 0.1 || 1;
  const low = min - span * 0.15;
  const high = max + span * 0.15;
  const step = 100 / (values.length - 1);
  const y = (v: number) => 30 - ((v - low) / (high - low)) * 30;
  const line = values.map((v, i) => `${(i * step).toFixed(2)},${y(v).toFixed(2)}`).join(" ");
  return (
    <svg className={`bench-spark ${tone}`} viewBox="0 0 100 30" preserveAspectRatio="none" aria-hidden="true">
      <polygon points={`0,30 ${line} 100,30`} className="area" />
      <polyline points={line} className="line" vectorEffect="non-scaling-stroke" />
    </svg>
  );
}

function BigFigure({ figure, history }: { figure: Figure; history: number[] | undefined }) {
  const text = figure.text ?? figureText(figure.value, figure.digits);
  const missing = figure.text === undefined && figure.value === null;
  return (
    <div className={`bench-figure ${figure.tone}`}>
      <span className="bench-figure-label">
        {figure.key === "errors" && figure.value !== null && <Icon name={figure.value > 0 ? "critical" : "ok"} />}
        {figure.label}
      </span>
      <span className={missing ? "bench-figure-value missing" : figure.text ? "bench-figure-value words" : "bench-figure-value"}>
        {missing ? "Not read" : text}
        {!missing && figure.unit && !figure.text && <span className="unit">{figure.unit}</span>}
      </span>
      {figure.chart ? <Spark values={history} tone={figure.tone} /> : <div className="bench-spark empty" aria-hidden="true" />}
      {figure.sub && <span className="bench-figure-sub">{figure.sub}</span>}
    </div>
  );
}

function NetworkFigures({ progress, history }: { progress: BenchProgress; history: LiveHistory }) {
  const live = progress.live;
  const targets = live?.targets ?? [];
  const signal = live?.wifi_signal_pct ?? null;
  return (
    <div className="bench-figures network">
      {targets.map((target) => {
        const loss = target.loss_pct ?? null;
        const tone = loss !== null && loss >= 5 ? "critical" : loss !== null && loss >= 1 ? "warning" : "ok";
        return (
          <div key={target.name} className={`bench-figure ${tone}`}>
            <span className="bench-figure-label">{TARGET_NAMES[target.name] ?? target.name}</span>
            <span className={target.last_ms === null ? "bench-figure-value missing" : "bench-figure-value"}>
              {target.last_ms === null ? "No reply" : figureText(target.last_ms, target.last_ms < 10 ? 1 : 0)}
              {target.last_ms !== null && <span className="unit">ms</span>}
            </span>
            <Spark values={history.series[`ping:${target.name}`]} tone={tone} />
            <span className="bench-figure-sub">
              {loss === null ? "Loss -" : `Loss ${figureText(loss, loss > 0 && loss < 10 ? 1 : 0)}%`}
              {target.median_ms !== null && ` · middle ${figureText(target.median_ms, target.median_ms < 10 ? 1 : 0)} ms`}
            </span>
          </div>
        );
      })}
      <div className={`bench-figure ${signal === null ? "plain" : signal < 40 ? "warning" : "ok"}`}>
        <span className="bench-figure-label">Wi-Fi signal</span>
        <span className={signal === null ? "bench-figure-value missing" : "bench-figure-value"}>
          {signal === null ? "Wired" : figureText(signal, 0)}
          {signal !== null && <span className="unit">%</span>}
        </span>
        <Spark values={history.series.wifi_signal_pct} tone="plain" />
        <span className="bench-figure-sub">{signal === null ? "No Wi-Fi in use" : signal < 40 ? "Weak: move closer or use a cable" : "Good enough"}</span>
      </div>
    </div>
  );
}

function CheckSteps({ progress }: { progress: BenchProgress }) {
  const current = CHECK_STEPS.findIndex((step) => step.id === progress.live?.step);
  return (
    <ol className="bench-checklist">
      {CHECK_STEPS.map((step, index) => {
        const state = progress.done || index < current ? "done" : index === current ? "now" : "next";
        return (
          <li key={step.id} className={state}>
            <span className="dot" aria-hidden="true">
              {state === "done" && <Icon name="ok" />}
            </span>
            {step.label}
            <span className="sr-only">{state === "done" ? ", done" : state === "now" ? ", reading now" : ""}</span>
          </li>
        );
      })}
    </ol>
  );
}

function LiveNumbers({ progress, history, limits }: { progress: BenchProgress; history: LiveHistory; limits: { cpuWarn: number; cpuCrit: number } }) {
  if (progress.kind === "network") return <NetworkFigures progress={progress} history={history} />;
  if (progress.kind === "check") return <CheckSteps progress={progress} />;
  const list = figures(progress.kind, progress.live, limits);
  if (list.length === 0) return null;
  // One size for the whole row, small enough for its longest number.
  const longest = Math.max(
    3,
    ...list.filter((f) => f.text === undefined && f.value !== null).map((f) => figureText(f.value, f.digits).length + f.unit.length * 0.4),
  );
  return (
    <div className={`bench-figures n${list.length}`} style={{ "--chars": longest } as CSSProperties}>
      {list.map((figure) => (
        <BigFigure key={figure.key} figure={figure} history={history.series[figure.key]} />
      ))}
    </div>
  );
}

function Stepper({ steps }: { steps: BenchStep[] }) {
  return (
    <ol className="bench-stepper" aria-label="Workup steps">
      {steps.map((step, index) => (
        <li key={step.id} className={step.state}>
          <span className="bench-step-dot" aria-hidden="true">
            {step.state === "passed" ? <Icon name="ok" /> : step.state === "failed" ? <Icon name="critical" /> : step.state === "skipped" ? <Icon name="dash" /> : index + 1}
          </span>
          <span className="bench-step-text">
            <span className="bench-step-label">{step.label}</span>
            <span className="bench-step-state">
              {STEP_STATE_WORD[step.state] ?? step.state}
              {step.state === "running" && step.progress?.percent != null && ` · ${Math.round(step.progress.percent)}%`}
            </span>
          </span>
        </li>
      ))}
    </ol>
  );
}

function StopButton({ disabled }: { disabled: boolean }) {
  const client = useQueryClient();
  const [asking, setAsking] = useState(false);
  const stop = useMutation({
    mutationFn: api.stopBench,
    onSuccess: () => {
      setAsking(false);
      return client.invalidateQueries({ queryKey: ["bench"] });
    },
  });
  if (disabled) return null;
  return (
    <div className="bench-stop">
      {asking ? (
        <div className="bench-stop-ask" role="group" aria-label="Stop the test?">
          <span>Stop now? What it measured so far is kept.</span>
          <button className="btn danger" onClick={() => stop.mutate()} disabled={stop.isPending} autoFocus>
            {stop.isPending ? "Stopping..." : "Yes, stop it"}
          </button>
          <button className="btn quiet" onClick={() => setAsking(false)}>
            Keep going
          </button>
        </div>
      ) : (
        <button className="btn danger big" onClick={() => setAsking(true)}>
          <span className="bench-stop-square" aria-hidden="true" />
          Stop
        </button>
      )}
      <ErrorNotice error={stop.error} />
    </div>
  );
}

function ActivePanel({ job, history, updatedAt, thisPc, limits }: { job: BenchJob; history: LiveHistory; updatedAt: number; thisPc: boolean; limits: { cpuWarn: number; cpuCrit: number } }) {
  const now = useNow(true);
  const { progress } = currentProgress(job);
  const timing = smooth(progress, now - updatedAt);
  const overall = job.steps?.length ? workupPercent(job) : timing.percent;
  const waiting = job.state === "waiting_for_admin";
  const uploading = job.state === "uploading";
  const title = job.label || KIND_TITLE[job.kind] || "Test";
  const shown = overall === null ? null : Math.round(overall);
  return (
    <section className={`bench-live ${job.state}`} aria-labelledby="bench-live-title">
      <div className="bench-live-head">
        <div className="bench-live-title">
          <Glyph kind={job.kind} />
          <div className="stack-4">
            <span className="bench-state" aria-live="polite">
              <span className="bench-light" aria-hidden="true" />
              {JOB_STATE_WORD[job.state] ?? job.state}
            </span>
            <h2 id="bench-live-title">{title}</h2>
          </div>
        </div>
        <StopButton disabled={!thisPc} />
      </div>

      {job.steps && job.steps.length > 0 && <Stepper steps={job.steps} />}

      {waiting ? (
        <div className="bench-admin">
          <span className="bench-shield" aria-hidden="true">
            <svg viewBox="0 0 48 48" fill="none" stroke="currentColor" strokeWidth="2.4" strokeLinecap="round" strokeLinejoin="round">
              <path d="M24 5 9 11v11c0 10 6.5 17.5 15 21 8.5-3.5 15-11 15-21V11L24 5Z" />
              <path d="M24 17v9m0 6v.5" />
            </svg>
          </span>
          <div className="stack-8">
            <p className="bench-admin-big">Waiting for Windows to allow it</p>
            <p className="muted">
              Click <b>Yes</b> on the Windows prompt on this PC. It may be behind other windows: look for the flashing
              shield on the taskbar. If you clicked No, start the test again.
            </p>
          </div>
        </div>
      ) : (
        <>
          <div className="bench-progress">
            <div className="bench-percent" aria-hidden="true">
              {shown === null ? "--" : shown}
              <span className="unit">%</span>
            </div>
            <div className="bench-progress-main">
              <p className="bench-phase">{uploading ? "Sending the result to PC Doctor" : progress?.phase || "Starting"}</p>
              <div
                className={overall === null ? "bench-bar unknown" : "bench-bar"}
                role="progressbar"
                aria-label={`${title} progress`}
                aria-valuemin={0}
                aria-valuemax={100}
                aria-valuenow={shown ?? undefined}
                aria-valuetext={shown === null ? "Running" : `${shown}%`}
              >
                <span className="fill" style={{ width: `${overall ?? 100}%` }} />
              </div>
              <div className="bench-times">
                <span>
                  <span className="bench-time-label">Elapsed</span>
                  <span className="bench-time">{clock(timing.elapsed)}</span>
                </span>
                <span>
                  <span className="bench-time-label">Left</span>
                  <span className="bench-time">{job.kind === "monitor" ? "Until you stop it" : timing.remaining === null ? "Working it out" : clock(timing.remaining)}</span>
                </span>
                {job.steps && job.steps.length > 0 && (
                  <span>
                    <span className="bench-time-label">This step</span>
                    <span className="bench-time">{timing.percent === null ? "-" : `${Math.round(timing.percent)}%`}</span>
                  </span>
                )}
              </div>
            </div>
          </div>
          {progress && <LiveNumbers progress={progress} history={history} limits={limits} />}
          {(job.kind === "monitor" || job.kind === "power") && (
            <p className="bench-aside">
              {job.kind === "power"
                ? "Start the graphics load test on the Monitor page now, so the graphics card and the CPU draw full power together. "
                : "The full sensor list, fans and graphics card are on the Monitor page. "}
              <Link to="/live">Open the Monitor page</Link>
            </p>
          )}
        </>
      )}
      {job.error && <p className="notice error">{job.error}</p>}
    </section>
  );
}

// ------------------------------------------------------------ finished

function StepResults({ steps }: { steps: BenchStep[] }) {
  return (
    <ul className="bench-step-results">
      {steps.map((step) => {
        const url = step.run_id && /^[A-Za-z0-9_-]+$/.test(step.run_id) ? `/runs/${step.run_id}` : null;
        return (
          <li key={step.id} className={step.state}>
            <Icon name={step.state === "passed" ? "ok" : step.state === "failed" ? "critical" : "dash"} />
            <span className="grow">{step.label}</span>
            <span className="muted small">{STEP_STATE_WORD[step.state]}</span>
            {url ? <Link to={url}>Open</Link> : <span className="muted small">No result</span>}
          </li>
        );
      })}
    </ul>
  );
}

function FinishedPanel({ job, autoOpen, onDismiss }: { job: BenchJob; autoOpen: boolean; onDismiss: () => void }) {
  const navigate = useNavigate();
  const outcome = outcomeOf(job);
  const runUrl = safeRunUrl(job.run_url);
  // The result opens on the plain health summary; the run is "All details".
  const url = runUrl ? `${runUrl}/health` : null;
  const [cancelled, setCancelled] = useState(false);
  const counting = autoOpen && url !== null && !cancelled;
  const [left, setLeft] = useState(3);
  useEffect(() => {
    if (!counting) return;
    const timer = window.setInterval(() => setLeft((n) => n - 1), 1000);
    return () => window.clearInterval(timer);
  }, [counting]);
  useEffect(() => {
    if (counting && left <= 0 && url) navigate(url);
  }, [counting, left, url, navigate]);
  const message = job.progress?.message || job.error;
  return (
    <section className={`bench-done ${outcome.tone}`} aria-labelledby="bench-done-title">
      <div className="bench-done-mark" aria-hidden="true">
        <Icon name={outcome.icon} />
      </div>
      <div className="bench-done-body">
        <span className="bench-done-kind">{job.label || KIND_TITLE[job.kind]}</span>
        <h2 id="bench-done-title">{outcome.word}</h2>
        {message && <p className="bench-done-message">{message}</p>}
        {job.steps && job.steps.length > 0 && <StepResults steps={job.steps} />}
        <div className="row-12 mt-16">
          {url && (
            <Link className="btn primary big" to={url}>
              Open the result
            </Link>
          )}
          {runUrl && (
            <Link className="btn big" to={runUrl}>
              All details
            </Link>
          )}
          <button className="btn big" onClick={onDismiss}>
            Start another test
          </button>
        </div>
        {counting && (
          <p className="bench-countdown" role="status">
            Opening the result in {Math.max(left, 0)} s.{" "}
            <button className="bench-link-button" onClick={() => setCancelled(true)}>
              Stay here
            </button>
          </p>
        )}
      </div>
    </section>
  );
}

// -------------------------------------------------------------- history

function History({ items }: { items: BenchHistoryItem[] }) {
  if (items.length === 0) return null;
  return (
    <section className="section" aria-labelledby="bench-history">
      <h2 id="bench-history">Recent tests</h2>
      <ul className="bench-history">
        {items.map((item) => {
          const url = safeRunUrl(item.run_url);
          const tone = item.state === "done" ? "ok" : item.state === "stopped" ? "warning" : "critical";
          return (
            <li key={item.id}>
              <Glyph kind={item.kind} />
              <span className="grow stack-4">
                <span className="bench-history-label">{item.label || KIND_TITLE[item.kind]}</span>
                <span className="muted small">{formatDateTime(item.finished_at)}</span>
              </span>
              <span className={`badge ${tone === "ok" ? "passed" : tone}`}>
                <Icon name={tone === "ok" ? "ok" : tone} />
                {JOB_STATE_WORD[item.state] ?? item.state}
              </span>
              {url ? <Link to={`${url}/health`}>Open the result</Link> : <span className="muted small bench-history-none">No result</span>}
            </li>
          );
        })}
      </ul>
    </section>
  );
}

// ----------------------------------------------------------------- page

export function BenchPage({ hostname }: { hostname?: string }) {
  // The start this page asked for: polled fast until the window shows it,
  // and its result opens by itself even if it ended between two polls.
  // A test started from the health page ("Run the memory test") arrives
  // with its request id, so it is watched and opens its result the same way.
  const started = (useLocation().state as { started?: unknown } | null)?.started;
  const startedId = typeof started === "string" ? started : null;
  const [asked, setAsked] = useState<Asked | null>(() => (startedId ? { id: startedId, at: Date.now() } : null));
  const bench = useBench(asked);
  const meta = useQuery({ queryKey: ["meta"], queryFn: api.meta, staleTime: Infinity });
  const limits = useMemo(
    () => ({ cpuWarn: meta.data?.limits?.cpu_temp_warn_c ?? 90, cpuCrit: meta.data?.limits?.cpu_temp_crit_c ?? 100 }),
    [meta.data?.limits],
  );
  const info = bench.data?.info;
  // The API says whether it would accept a start from this browser; an older
  // reply without can_start falls back to the page's own address.
  const thisPc = info?.can_start ?? isThisPc(hostname ?? window.location.hostname);
  const [dismissed, setDismissed] = useState<string | null>(null);
  // Jobs this page watched run: only those open their result by themselves,
  // not one that finished before the page was opened.
  const [watched, setWatched] = useState<Set<string>>(() => new Set(startedId ? [startedId] : []));
  const mode = pageMode(info, dismissed);
  const job = info?.status?.job ?? null;
  const jobId = job?.id;
  useEffect(() => {
    if (mode === "active" && jobId && !watched.has(jobId)) setWatched((now) => new Set(now).add(jobId));
  }, [mode, jobId, watched]);

  if (bench.isLoading) return <Loading what="Asking the PC Doctor window" />;

  const status = info?.status ?? null;
  const busy = mode === "active";
  const why = !thisPc ? "Start it on the PC being tested." : busy ? "Wait for the running test to finish." : null;

  return (
    <div className="stack-24 bench-page">
      <div className="page-head">
        <div>
          <h1>Test center</h1>
          <p className="sub">Start a test on this PC and watch it here. Each result opens as a run when it is done.</p>
        </div>
        {mode !== "unavailable" && (
          <span className={`bench-ready ${busy ? "busy" : ""}`}>
            <span className="bench-light" aria-hidden="true" />
            {busy ? "Testing" : "Ready"}
            {status?.app_version ? <span className="muted"> · PC Doctor {status.app_version}</span> : null}
          </span>
        )}
      </div>

      <ErrorNotice error={bench.error} />

      {mode === "unavailable" && !bench.error && (
        <div className="notice">
          <Icon name="info" />
          <span className="grow">
            The test center needs the PC Doctor window running on this PC. Start PC Doctor from its desktop icon, then
            open this page again from its window ("Open the Test center").
          </span>
        </div>
      )}

      {mode !== "unavailable" && !thisPc && (
        <div className="notice">
          <Icon name="info" />
          <span className="grow">
            You are on another PC. Tests start from the PC Doctor on the PC being tested; from here you can watch them
            and open the results.
          </span>
        </div>
      )}

      {mode === "active" && job && (
        <ActivePanel job={job} history={bench.data?.history ?? EMPTY_LIVE_HISTORY} updatedAt={bench.dataUpdatedAt} thisPc={thisPc} limits={limits} />
      )}
      {mode === "finished" && job && (
        <FinishedPanel key={job.id} job={job} autoOpen={watched.has(job.id)} onDismiss={() => setDismissed(job.id)} />
      )}

      {mode !== "unavailable" && (
        <section aria-labelledby="bench-tests" className="stack">
          <div className="section-title">
            <h2 id="bench-tests" className="bench-section-title">
              {busy ? "Other tests" : "Tests"}
            </h2>
            <span className="muted small">Windows asks once to allow each test that needs administrator rights.</span>
          </div>
          <div className="bench-grid">
            {TESTS.map((test) => (
              <TestCard
                key={test.kind}
                test={test}
                lead={test.kind === "check"}
                blocked={!thisPc || busy}
                why={why}
                onStarted={(id) => {
                  setAsked({ id, at: Date.now() });
                  setWatched((now) => new Set(now).add(id));
                }}
              />
            ))}
          </div>
        </section>
      )}

      {status && <History items={status.history} />}
    </div>
  );
}

