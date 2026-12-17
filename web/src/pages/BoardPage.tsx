// The job board: every machine in the shop by stage, from checked in to
// picked up. Built on the work log (each card is an entry). Cards move with
// buttons, or with the left and right arrow keys when a card has the focus;
// there is no dragging to learn. On a phone the columns stack into one list,
// grouped by stage. The customer's name is never on the board.
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useState, type KeyboardEvent } from "react";
import { Link } from "react-router-dom";

import { api, type Board, type BoardCard } from "../api";
import { ageText, columns, DEFAULT_STAGES, jobNumber, nextStage, waitingText } from "../board";
import { ErrorNotice, Icon, Loading, SeverityBadge } from "../components/Bits";

interface Move {
  card: BoardCard;
  stage: string;
}

function JobCard({
  card,
  stages,
  onMove,
  busy,
}: {
  card: BoardCard;
  stages: Record<string, string>;
  onMove: (move: Move) => void;
  busy: boolean;
}) {
  const back = nextStage(stages, card.stage, -1);
  const forward = nextStage(stages, card.stage, 1);
  const waiting = waitingText(card);
  const keys = (event: KeyboardEvent<HTMLLIElement>) => {
    // Only when the card itself has the focus, not one of its buttons.
    if (event.target !== event.currentTarget || busy) return;
    const to = event.key === "ArrowLeft" ? back : event.key === "ArrowRight" ? forward : null;
    if (to) {
      event.preventDefault();
      onMove({ card, stage: to });
    }
  };
  return (
    <li
      id={`job-${card.id}`}
      className={`job-card${card.stuck ? " stuck" : ""}`}
      tabIndex={0}
      aria-label={`${card.title}, ${jobNumber(card)}, ${stages[card.stage] ?? card.stage}${card.stuck ? `, ${waiting}` : ""}`}
      aria-keyshortcuts="ArrowLeft ArrowRight"
      onKeyDown={keys}
    >
      <div className="job-top">
        <span className="mono small">{jobNumber(card)}</span>
        {card.run_verdict && (
          <Link to={`/runs/${card.run_id}`} className="job-run" title={card.run_label ?? "The linked run"}>
            <SeverityBadge level={card.run_verdict} />
          </Link>
        )}
      </div>
      <Link className="row-title" to={`/worklog/${card.id}`}>
        {card.title}
      </Link>
      {(card.device || card.is_demo) && (
        <div className="cell-sub">{[card.device, card.is_demo ? "Demo" : ""].filter(Boolean).join(" · ")}</div>
      )}
      <div className="job-meta small">
        <span>{ageText(card)}</span>
        {waiting && (
          <span className={card.stuck ? "job-stuck" : "muted"}>
            {card.stuck && <Icon name="warning" />}
            {waiting}
          </span>
        )}
      </div>
      <div className="job-moves">
        {back && (
          <button
            className="btn small quiet"
            disabled={busy}
            aria-label={`Move back to ${stages[back]}`}
            onClick={() => onMove({ card, stage: back })}
          >
            <span aria-hidden="true">&larr;</span> Back
          </button>
        )}
        {forward && (
          <button
            className="btn small"
            disabled={busy}
            aria-label={`Move to ${stages[forward]}`}
            onClick={() => onMove({ card, stage: forward })}
          >
            {stages[forward]} <span aria-hidden="true">&rarr;</span>
          </button>
        )}
        <Link className="btn small quiet" to={`/worklog/${card.id}/tag`}>
          Tag
        </Link>
      </div>
    </li>
  );
}

export function BoardPage() {
  const client = useQueryClient();
  const board = useQuery({ queryKey: ["board"], queryFn: api.board, refetchInterval: 60000 });
  const [focusId, setFocusId] = useState<number | null>(null);
  const [said, setSaid] = useState("");
  const move = useMutation({
    mutationFn: ({ card, stage }: Move) => api.moveStage(card.id, stage),
    // Move the card at once; put it back if the server says no.
    onMutate: async ({ card, stage }: Move) => {
      await client.cancelQueries({ queryKey: ["board"] });
      const before = client.getQueryData<Board>(["board"]);
      if (before) {
        client.setQueryData<Board>(["board"], {
          ...before,
          cards: before.cards.map((c) => (c.id === card.id ? { ...c, stage, days_in_stage: 0, stuck: false } : c)),
        });
      }
      return { before };
    },
    onSuccess: (_entry, { card, stage }) => {
      const stages = board.data?.stages ?? DEFAULT_STAGES;
      setSaid(`Moved ${card.title} to ${stages[stage] ?? stage}.`);
    },
    onError: (_error, _move, context) => {
      if (context?.before) client.setQueryData(["board"], context.before);
    },
    onSettled: (_entry, _error, { card }) => {
      void client.invalidateQueries({ queryKey: ["board"] });
      void client.invalidateQueries({ queryKey: ["worklog"] });
      void client.invalidateQueries({ queryKey: ["entry", card.id] });
    },
  });
  // The moved card keeps the focus in its new column, so the arrow keys can
  // carry it on. Only when the move lost the focus (the card was redrawn in
  // its new column): a later refresh never pulls it away from where the
  // technician has gone since.
  useEffect(() => {
    if (focusId === null) return;
    const active = document.activeElement;
    if (active && active !== document.body) return;
    document.getElementById(`job-${focusId}`)?.focus();
  }, [focusId, board.data]);

  const onMove = (next: Move) => {
    setFocusId(next.card.id);
    move.mutate(next);
  };

  if (board.isLoading) return <Loading what="Loading the board" />;
  const data = board.data;
  const stages = data?.stages ?? DEFAULT_STAGES;
  const cols = columns(stages, data?.cards ?? []);
  const stuck = (data?.cards ?? []).filter((card) => card.stuck).length;
  const inShop = (data?.cards ?? []).filter((card) => card.stage !== "picked_up").length;

  return (
    <div className="stack-24">
      <div className="page-head">
        <div>
          <h1>Job board</h1>
          <p className="sub">
            Every machine in the shop by stage. Move a job with its buttons, or select it and use the left and right
            arrow keys.
          </p>
        </div>
        <div className="row">
          <Link className="btn quiet" to="/worklog">
            Work log
          </Link>
          <Link className="btn primary" to="/worklog/new">
            + Check in a job
          </Link>
        </div>
      </div>

      <ErrorNotice error={board.error ?? move.error} />
      <p className="sr-only" role="status" aria-live="polite">
        {said}
      </p>
      {data && (
        <p className="muted small">
          {inShop} {inShop === 1 ? "job" : "jobs"} in the shop
          {stuck > 0 ? ` · ${stuck} in one stage more than ${data.stuck_days} days` : ""} · picked-up jobs stay here{" "}
          {data.picked_up_shown_days} days, then only the work log has them.
        </p>
      )}

      {data && data.cards.length === 0 ? (
        <div className="empty">
          <h2>No jobs on the board</h2>
          <p>Check in a job and it appears here. Open jobs from the work log are on the board too.</p>
        </div>
      ) : (
        <div className="board">
          {cols.map((col) => (
            <section
              key={col.stage}
              className={`board-col${col.cards.length === 0 ? " empty-col" : ""}`}
              aria-labelledby={`stage-${col.stage}`}
            >
              <h2 id={`stage-${col.stage}`} className="board-col-title">
                {col.name} <span className="muted">{col.cards.length}</span>
              </h2>
              {col.cards.length > 0 ? (
                <ul className="board-cards">
                  {col.cards.map((card) => (
                    <JobCard
                      key={card.id}
                      card={card}
                      stages={stages}
                      onMove={onMove}
                      busy={move.isPending && move.variables?.card.id === card.id}
                    />
                  ))}
                </ul>
              ) : (
                <p className="muted small">None</p>
              )}
            </section>
          ))}
        </div>
      )}
    </div>
  );
}
