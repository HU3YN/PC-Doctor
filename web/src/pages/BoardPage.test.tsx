import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { DEFAULT_STAGES } from "../board";
import { BoardPage } from "./BoardPage";

const BOARD = {
  stages: DEFAULT_STAGES,
  stuck_days: 3,
  picked_up_shown_days: 7,
  cards: [
    {
      id: 1,
      title: "Restarts under load",
      device: "Ryzen 5 / RTX 3060",
      reference: "J-7",
      occurred_on: "2026-12-10",
      status: "open",
      stage: "waiting_parts",
      stage_since: "2026-12-11T10:00:00Z",
      age_days: 6,
      days_in_stage: 5,
      stuck: true,
      is_demo: false,
      run_id: "r1",
      run_label: "Bench run",
      run_verdict: "critical",
    },
    {
      id: 2,
      title: "Screen flickers",
      device: "",
      reference: "",
      occurred_on: "2026-12-16",
      status: "open",
      stage: "checked_in",
      stage_since: "2026-12-16T10:00:00Z",
      age_days: 0,
      days_in_stage: 0,
      stuck: false,
      is_demo: false,
      run_id: null,
      run_label: null,
      run_verdict: null,
    },
  ],
};

let board: typeof BOARD = BOARD;
let client: QueryClient;

function setup() {
  board = BOARD;
  const calls: { url: string; method: string; body: unknown }[] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      calls.push({ url, method: init?.method ?? "GET", body: init?.body ? JSON.parse(String(init.body)) : null });
      if (url.startsWith("/api/worklog/board")) return new Response(JSON.stringify(board), { status: 200 });
      return new Response(JSON.stringify({ id: 1 }), { status: 200 });
    }),
  );
  client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <BoardPage />
      </MemoryRouter>
    </QueryClientProvider>,
  );
  return calls;
}

const moves = (calls: { method: string }[]) => calls.filter((c) => c.method === "PATCH");

afterEach(() => {
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

describe("BoardPage", () => {
  it("shows a column per stage with each job, its age and its run", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date(2026, 11, 16, 12, 0));
    setup();
    const parts = await screen.findByRole("region", { name: /Waiting for parts/ });
    const job = within(parts).getByRole("listitem");
    expect(within(job).getByRole("link", { name: "Restarts under load" })).toHaveAttribute("href", "/worklog/1");
    expect(within(job).getByText("J-7")).toBeInTheDocument();
    expect(within(job).getByText("Ryzen 5 / RTX 3060")).toBeInTheDocument();
    expect(within(job).getByText("In for 6 days")).toBeInTheDocument();
    expect(within(job).getByText("Critical")).toBeInTheDocument();
    expect(screen.getAllByRole("region")).toHaveLength(6);
    expect(within(screen.getByRole("region", { name: /Checked in/ })).getByText("#2")).toBeInTheDocument();
  });

  it("marks a job stuck in one stage too long, in words", async () => {
    setup();
    const parts = await screen.findByRole("region", { name: /Waiting for parts/ });
    const job = within(parts).getByRole("listitem");
    expect(job).toHaveClass("stuck");
    expect(within(job).getByText("5 days in this stage")).toHaveClass("job-stuck");
    expect(screen.getByText(/1 in one stage more than 3 days/)).toBeInTheDocument();
  });

  it("moves a job forward and back with its buttons", async () => {
    const calls = setup();
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: "Move to Waiting for the customer" }));
    await waitFor(() => expect(moves(calls)).toHaveLength(1));
    expect(moves(calls)[0]).toMatchObject({ url: "/api/worklog/1/stage", body: { stage: "waiting_customer" } });
    await user.click(screen.getByRole("button", { name: "Move back to Diagnosing" }));
    await waitFor(() => expect(moves(calls)).toHaveLength(2));
    expect(moves(calls)[1]).toMatchObject({ url: "/api/worklog/1/stage", body: { stage: "diagnosing" } });
  });

  it("moves the focused job with the arrow keys", async () => {
    const calls = setup();
    const user = userEvent.setup();
    const first = (await screen.findByRole("region", { name: /Checked in/ })).querySelector("li")!;
    first.focus();
    await user.keyboard("{ArrowLeft}"); // nothing before checked in
    await user.keyboard("{ArrowRight}");
    await waitFor(() => expect(moves(calls)).toHaveLength(1));
    expect(moves(calls)[0]).toMatchObject({ url: "/api/worklog/2/stage", body: { stage: "diagnosing" } });
  });

  it("links each job to its claim tag", async () => {
    setup();
    const tags = await screen.findAllByRole("link", { name: "Tag" });
    expect(tags.map((t) => t.getAttribute("href"))).toEqual(["/worklog/2/tag", "/worklog/1/tag"]);
  });

  it("does not pull the focus back to a moved job when the board refreshes later", async () => {
    const calls = setup();
    const user = userEvent.setup();
    const first = (await screen.findByRole("region", { name: /Checked in/ })).querySelector("li")!;
    first.focus();
    await user.keyboard("{ArrowRight}");
    await waitFor(() => expect(moves(calls)).toHaveLength(1));
    await waitFor(() => expect(document.activeElement?.id).toBe("job-2"));
    // The technician goes on to something else on the page...
    const workLog = screen.getByRole("link", { name: "Work log" });
    workLog.focus();
    // ...and the board refreshes with news from another tab.
    board = { ...BOARD, cards: BOARD.cards.map((c) => (c.id === 1 ? { ...c, stage: "ready" } : c)) };
    await client.invalidateQueries({ queryKey: ["board"] });
    await screen.findByRole("button", { name: "Move to Picked up" });
    expect(document.activeElement).toBe(workLog);
  });
});
