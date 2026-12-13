// Small shared pieces: icons, status labels, notices.
import { useEffect, useRef, useState, type ReactNode } from "react";
import { Link } from "react-router-dom";

import type { SimilarCase, WorkLogBrief } from "../api";
import { formatDate } from "../format";

// Own 16px icons. The shapes differ, not just the colours: triangle =
// critical, circle with ! = warning, check = ok, dash = not checked.
const PATHS: Record<string, ReactNode> = {
  critical: <path d="M8 1.5 15 14H1L8 1.5Zm0 4.2v4.1m0 1.9v.4" />,
  warning: <path d="M8 1.6a6.4 6.4 0 1 0 0 12.8A6.4 6.4 0 0 0 8 1.6Zm0 3.2v4m0 2v.4" />,
  info: <path d="M8 1.6a6.4 6.4 0 1 0 0 12.8A6.4 6.4 0 0 0 8 1.6Zm0 5.6v4m0-6.4v.4" />,
  ok: <path pathLength={1} d="M8 1.6a6.4 6.4 0 1 0 0 12.8A6.4 6.4 0 0 0 8 1.6Zm-3 6.6 2.1 2.1L11 6.4" />,
  open: <path d="M8 1.6a6.4 6.4 0 1 0 0 12.8A6.4 6.4 0 0 0 8 1.6Zm0 3V8l2.4 1.6" />,
  no: <path d="M8 1.6a6.4 6.4 0 1 0 0 12.8A6.4 6.4 0 0 0 8 1.6Zm-2.4 4 4.8 4.8m0-4.8-4.8 4.8" />,
  dash: <path d="M4 8h8" />,
};

export function Icon({ name }: { name: string }) {
  return (
    <svg
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.6"
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      {PATHS[name] ?? PATHS.info}
    </svg>
  );
}

const SEVERITY_WORD: Record<string, string> = {
  critical: "Critical",
  warning: "Warning",
  info: "Note",
  ok: "No faults",
  passed: "OK",
  dash: "Not judged",
};

/** A status is always an icon plus a word - never colour alone. */
// What each word means, on hover (the "Start here" block says it in full).
const SEVERITY_HINT: Record<string, string> = {
  critical: "Failing or unstable: deal with it now",
  warning: "Worth fixing soon; safe to keep using the PC",
  info: "Worth knowing, not a fault",
  ok: "Nothing wrong found",
};

export function SeverityBadge({ level, word }: { level: string; word?: string }) {
  return (
    <span className={`badge ${level}`} title={SEVERITY_HINT[level]}>
      <Icon name={level === "passed" ? "ok" : level} />
      {word ?? SEVERITY_WORD[level] ?? level}
    </span>
  );
}

const STATUS: Record<string, { word: string; icon: string; tone: string }> = {
  open: { word: "Open", icon: "open", tone: "warning" },
  fixed: { word: "Fixed", icon: "ok", tone: "fixed" },
  not_fixed: { word: "Not fixed", icon: "no", tone: "critical" },
};

export function StatusBadge({ status }: { status: string }) {
  const item = STATUS[status] ?? { word: status, icon: "info", tone: "info" };
  return (
    <span className={`badge ${item.tone}`}>
      <Icon name={item.icon} />
      {item.word}
    </span>
  );
}

export function ErrorNotice({ error }: { error: unknown }) {
  if (!error) return null;
  const message = error instanceof Error ? error.message : String(error);
  return (
    <div className="notice error" role="alert">
      <Icon name="critical" />
      <span className="grow">{message}</span>
    </div>
  );
}

/** Nothing to show here: a page that does not exist, a run that was
 *  deleted, a private link that no longer works. One panel, centred, with
 *  what happened and the one way back. */
export function Gone({ title, text, back, backLabel }: { title: string; text: string; back: string; backLabel: string }) {
  return (
    <div className="gone" role="alert">
      <h1>{title}</h1>
      <p>{text}</p>
      <Link className="btn primary" to={back}>
        {backLabel}
      </Link>
    </div>
  );
}

/** "Loading the run" - shown only when the wait passes 300 ms, so quick
 *  loads do not flash a message. */
/** The run page's shape while it loads: the header, the verdict panel and
 *  four reading tiles as soft blocks, so the page does not jump when the
 *  run arrives. Shown after a short pause, like Loading. */
export function RunSkeleton() {
  return (
    <div className="skeleton" role="status" aria-label="Loading the run">
      <div className="bone" style={{ width: 90, height: 14 }} />
      <div className="bone" style={{ width: "min(420px, 80%)", height: 36 }} />
      <div className="bone" style={{ width: "min(300px, 60%)", height: 14 }} />
      <div className="bone panel" />
      <div className="bones">
        {[0, 1, 2, 3].map((n) => (
          <div key={n} className="bone tile" />
        ))}
      </div>
    </div>
  );
}

export function Loading({ what = "Loading" }: { what?: string }) {
  const [shown, setShown] = useState(false);
  useEffect(() => {
    const timer = window.setTimeout(() => setShown(true), 300);
    return () => window.clearTimeout(timer);
  }, []);
  return (
    <p className="loading" role="status" aria-live="polite">
      {shown ? `${what}...` : ""}
    </p>
  );
}

/** Codes or tags as plain text: mono for codes, muted for words. */
export function Chips({ items, code = false }: { items: string[]; code?: boolean }) {
  if (items.length === 0) return null;
  return (
    <span className="chips">
      {items.map((item) => (
        <span key={item} className={code ? "chip code" : "chip"}>
          {item}
        </span>
      ))}
    </span>
  );
}

/** One earlier work-log case, with why it matched and what fixed it. */
export function CaseCard({ entry, reasons }: { entry: WorkLogBrief; reasons?: string[] }) {
  return (
    <div className="case">
      <div className="row">
        <StatusBadge status={entry.status} />
        <Link className="row-title grow" to={`/worklog/${entry.id}`}>
          {entry.title}
        </Link>
      </div>
      <div className="muted small">
        {formatDate(entry.occurred_on)}
        {entry.device ? ` · ${entry.device}` : ""}
      </div>
      {reasons && reasons.length > 0 && <div className="why">Matches: {reasons.join("; ")}</div>}
      {entry.root_cause && (
        <p className="fix">
          <b>Cause:</b> {entry.root_cause}
        </p>
      )}
      {entry.fix && (
        <p className="fix">
          <b>Fix:</b> {entry.fix}
        </p>
      )}
    </div>
  );
}

export function SimilarCases({ cases, empty }: { cases: SimilarCase[]; empty?: string }) {
  if (cases.length === 0) return empty ? <p className="muted small">{empty}</p> : null;
  return (
    <div className="stack-8">
      {cases.map((item) => (
        <CaseCard key={item.entry.id} entry={item.entry} reasons={item.reasons} />
      ))}
    </div>
  );
}

/** A table box that scrolls sideways on narrow screens. While it actually
 *  scrolls it is a named, focusable region, so keyboard users can reach the
 *  hidden columns with the arrow keys (WCAG 2.1.1); otherwise it is not a tab
 *  stop. */
export function TableWrap({ label, className, children }: { label: string; className?: string; children: ReactNode }) {
  const box = useRef<HTMLDivElement>(null);
  const [scrolls, setScrolls] = useState(false);
  // Which sides still hide columns, for the faded edges.
  const [more, setMore] = useState({ left: false, right: false });
  useEffect(() => {
    const element = box.current;
    if (!element || typeof ResizeObserver === "undefined") return;
    const check = () => {
      const wide = element.scrollWidth > element.clientWidth + 1;
      setScrolls(wide);
      const left = wide && element.scrollLeft > 1;
      const right = wide && element.scrollLeft + element.clientWidth < element.scrollWidth - 1;
      setMore((now) => (now.left === left && now.right === right ? now : { left, right }));
    };
    const observer = new ResizeObserver(check);
    observer.observe(element);
    if (element.firstElementChild) observer.observe(element.firstElementChild);
    element.addEventListener("scroll", check, { passive: true });
    check();
    return () => {
      observer.disconnect();
      element.removeEventListener("scroll", check);
    };
  }, []);
  const classes = ["table-wrap", className, more.left && "more-left", more.right && "more-right"].filter(Boolean).join(" ");
  return (
    <div
      ref={box}
      className={classes}
      {...(scrolls ? { tabIndex: 0, role: "region", "aria-label": label } : {})}
    >
      {children}
    </div>
  );
}
