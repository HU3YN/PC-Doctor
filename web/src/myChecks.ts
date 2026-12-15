/** Checks uploaded from this browser (not links merely opened in it), so a
 *  guest who fixed something and checks again can compare before and after.
 *  Only uploads (the drop box, or the collector that sent it and opens its
 *  link once with ?sent=1): on a shared browser (a shop's front desk) a link someone
 *  else opened must not be offered to the next person (review 2026-12-14). Only the private link keys
 *  and a date are kept, in this browser's storage; nothing is sent anywhere.
 *  Storage can be missing or blocked, so every call is wrapped. */

export interface MyCheck {
  key: string;
  /** When the run was collected (or uploaded), ISO 8601. */
  at: string;
}

const STORE = "pcdoctor.myChecks";
const KEEP = 10;

function valid(item: unknown): item is MyCheck {
  if (typeof item !== "object" || item === null) return false;
  const { key, at } = item as Record<string, unknown>;
  return typeof key === "string" && key.length > 0 && typeof at === "string" && !Number.isNaN(Date.parse(at));
}

export function myChecks(): MyCheck[] {
  try {
    const parsed: unknown = JSON.parse(window.localStorage.getItem(STORE) ?? "[]");
    return Array.isArray(parsed) ? parsed.filter(valid) : [];
  } catch {
    return [];
  }
}

export function rememberCheck(check: MyCheck): void {
  try {
    const list = [check, ...myChecks().filter((item) => item.key !== check.key)].slice(0, KEEP);
    window.localStorage.setItem(STORE, JSON.stringify(list));
  } catch {
    // Storage is blocked or full: the page works without it.
  }
}

export function forgetChecks(): void {
  try {
    window.localStorage.removeItem(STORE);
  } catch {
    // Nothing kept, or storage blocked: nothing to forget.
  }
}

/** The newest check from this browser made before `at`, other than `key`. */
export function earlierCheck(key: string, at: string): MyCheck | undefined {
  const when = Date.parse(at);
  return myChecks()
    .filter((item) => item.key !== key && Date.parse(item.at) < when)
    .sort((x, y) => Date.parse(y.at) - Date.parse(x.at))[0];
}
