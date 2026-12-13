// Delete with undo. A delete hides the item at once and shows "Deleted ·
// Undo" for a few seconds; only then is it sent to the server. Undo (the
// button, or Ctrl+Z) brings it back as if nothing happened. If the page is
// closed while a delete is waiting, it is sent right away (keepalive), so
// what the user deleted stays deleted. If the server refuses, the item comes
// back and the bar says why.
import { useEffect, useSyncExternalStore } from "react";

import { Swap } from "./Motion";

export const UNDO_SECONDS = 8;

interface Waiting {
  key: string;
  text: string;
  /** Sends the delete. `keepalive` when the page is closing. */
  commit: (keepalive: boolean) => Promise<void>;
  /** After a refused delete: show the item again. */
  restore: () => void;
  timer: number;
}

interface State {
  waiting: Waiting[];
  /** Sent, not yet confirmed: still hidden, no longer undoable. */
  sending: string[];
  failure: string | null;
}
let state: State = { waiting: [], sending: [], failure: null };
const listeners = new Set<() => void>();
function update(change: Partial<State>) {
  state = { ...state, ...change };
  listeners.forEach((listener) => listener());
}

function send(item: Waiting, keepalive: boolean) {
  update({ waiting: state.waiting.filter((other) => other !== item), sending: [...state.sending, item.key] });
  const done = (failure: string | null) =>
    update({ sending: state.sending.filter((key) => key !== item.key), ...(failure ? { failure } : {}) });
  item.commit(keepalive).then(
    () => done(null),
    (error: unknown) => {
      item.restore();
      done(`Not deleted: ${error instanceof Error ? error.message : String(error)}`);
    },
  );
}

/** Hide `key` now, and send `commit` after UNDO_SECONDS unless undone.
 *  `commit` should resolve once the lists are refreshed without the item. */
export function deleteLater(options: { key: string; text: string; commit: Waiting["commit"]; restore: () => void }) {
  if (state.waiting.some((item) => item.key === options.key) || state.sending.includes(options.key)) return;
  const item: Waiting = { ...options, timer: 0 };
  item.timer = window.setTimeout(() => send(item, false), UNDO_SECONDS * 1000);
  update({ waiting: [...state.waiting, item], failure: null });
}

export function undo(key: string) {
  const item = state.waiting.find((other) => other.key === key);
  if (!item) return;
  window.clearTimeout(item.timer);
  update({ waiting: state.waiting.filter((other) => other !== item) });
}

if (typeof window !== "undefined") {
  // Closing or leaving the page: send what is waiting now.
  window.addEventListener("pagehide", () => {
    for (const item of [...state.waiting]) {
      window.clearTimeout(item.timer);
      send(item, true);
    }
  });
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}
const snapshot = () => state;

/** The keys waiting to be deleted (or being deleted), so lists leave them out. */
export function useHidden(): Set<string> {
  const now = useSyncExternalStore(subscribe, snapshot, snapshot);
  return new Set([...now.waiting.map((item) => item.key), ...now.sending]);
}

/** The bar at the bottom of the screen: one line per waiting delete, each
 *  with Undo and a thin line running down the time left. */
export function UndoBar() {
  const now = useSyncExternalStore(subscribe, snapshot, snapshot);
  const items = now.waiting;
  const problem = now.failure;

  useEffect(() => {
    // Ctrl+Z / Cmd+Z undoes the latest delete, unless the user is typing.
    const onKey = (event: KeyboardEvent) => {
      if (!(event.ctrlKey || event.metaKey) || event.key.toLowerCase() !== "z" || event.shiftKey) return;
      const typing = (event.target as HTMLElement | null)?.closest("input, textarea, select, [contenteditable]");
      const last = state.waiting[state.waiting.length - 1];
      if (typing || !last) return;
      event.preventDefault();
      undo(last.key);
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, []);

  if (!items.length && !problem) return null;
  return (
    <div className="undo-bar" role="status" aria-live="polite">
      {items.map((item) => (
        <div key={item.key} className="undo-item" style={{ ["--undo-time" as string]: `${UNDO_SECONDS}s` }}>
          <span className="grow">
            <Swap>{item.text}</Swap>
          </span>
          <button type="button" className="btn small" onClick={() => undo(item.key)}>
            Undo
          </button>
        </div>
      ))}
      {problem && !items.length && (
        <div className="undo-item failed">
          <span className="grow">{problem}</span>
          <button
            type="button"
            className="btn small quiet"
            onClick={() => update({ failure: null })}
          >
            Close
          </button>
        </div>
      )}
    </div>
  );
}
