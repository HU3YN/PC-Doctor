// The job board's rules, kept apart from the page so they are easy to test:
// which column a job is in, where the move buttons take it, and the words
// for how long it has been waiting.
import type { BoardCard } from "./api";

/** The stages when the server does not send them (it always does today). */
export const DEFAULT_STAGES: Record<string, string> = {
  checked_in: "Checked in",
  diagnosing: "Diagnosing",
  waiting_parts: "Waiting for parts",
  waiting_customer: "Waiting for the customer",
  ready: "Ready for pickup",
  picked_up: "Picked up",
};

export interface Column {
  stage: string;
  name: string;
  cards: BoardCard[];
}

/** One column per stage, in board order, each with its jobs in the order
 *  given (oldest first from the server). A job in a stage this page does not
 *  know goes in the first column, so it never disappears. */
export function columns(stages: Record<string, string>, cards: BoardCard[]): Column[] {
  const keys = Object.keys(stages);
  const out: Column[] = Object.entries(stages).map(([stage, name]) => ({ stage, name, cards: [] }));
  for (const card of cards) {
    const index = keys.indexOf(card.stage);
    out[index >= 0 ? index : 0]?.cards.push(card);
  }
  return out;
}

/** The stage one step back (-1) or forward (+1), or null at either end. */
export function nextStage(stages: Record<string, string>, stage: string, step: -1 | 1): string | null {
  const keys = Object.keys(stages);
  const index = keys.indexOf(stage);
  if (index < 0) return null;
  return keys[index + step] ?? null;
}

/** The number written on the tag: the shop's own job number, else the entry's. */
export function jobNumber(job: { id: number; reference?: string }): string {
  return job.reference ? job.reference : `#${job.id}`;
}

export function days(count: number): string {
  if (count <= 0) return "today";
  return count === 1 ? "1 day" : `${count} days`;
}

/** "In since today", "In for 3 days": how long since the job came in. */
export function ageText(card: Pick<BoardCard, "age_days">): string {
  return card.age_days <= 0 ? "In since today" : `In for ${days(card.age_days)}`;
}

/** How long in this stage, said only once it is a day or more. */
export function waitingText(card: Pick<BoardCard, "days_in_stage">): string {
  return card.days_in_stage <= 0 ? "" : `${days(card.days_in_stage)} in this stage`;
}
