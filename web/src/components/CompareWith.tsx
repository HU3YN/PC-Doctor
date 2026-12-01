// "Compare with..." on a run page (master only): pick another run and open
// the side-by-side comparison with this run as A.
import { useQuery } from "@tanstack/react-query";
import { useNavigate } from "react-router-dom";

import { api, type RunSummary } from "../api";
import { formatDateTime } from "../format";

const when = (run: RunSummary) => run.captured_at ?? run.created_at;

/** "GTA V uncapped · 1 Dec 2026, 14:02", newest first. */
export function runChoices(runs: RunSummary[], exclude: string): { id: string; text: string }[] {
  return runs
    .filter((run) => run.id !== exclude)
    .sort((x, y) => when(y).localeCompare(when(x)))
    .map((run) => ({ id: run.id, text: `${run.label || run.headline || "Unlabelled run"} · ${formatDateTime(when(run))}` }));
}

export function CompareWith({ runId }: { runId: string }) {
  const navigate = useNavigate();
  const runs = useQuery({ queryKey: ["runs"], queryFn: api.runs });
  const choices = runChoices(runs.data?.items ?? [], runId);
  if (choices.length === 0) return null;
  return (
    <select
      className="w-auto compare-with"
      aria-label="Compare this run with another run"
      value=""
      onChange={(event) => {
        if (event.target.value) navigate(`/compare?a=${encodeURIComponent(runId)}&b=${encodeURIComponent(event.target.value)}`);
      }}
    >
      <option value="">Compare with...</option>
      {choices.map((choice) => (
        <option key={choice.id} value={choice.id}>
          {choice.text}
        </option>
      ))}
    </select>
  );
}
