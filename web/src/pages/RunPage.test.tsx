import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { RunPage } from "./RunPage";

const RUN = {
  id: "r1",
  created_at: "2026-12-10T10:00:00Z",
  captured_at: null,
  label: "Bench 3",
  mode: "quick",
  verdict: "ok",
  headline: "No faults found in 2 checks",
  critical_count: 0,
  warning_count: 0,
  info_count: 0,
  findings: [],
  checks: [],
  device: {},
  frame_stats: null,
  sensor_stats: {},
  work_log: [],
  similar_cases: [],
  analysis_notes: [],
  capture_facts: null,
};

afterEach(() => vi.unstubAllGlobals());

describe("RunPage", () => {
  it("gives the focus back to Rename after saving or cancelling", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string, init?: RequestInit) => {
        if (url.startsWith("/api/runs/r1") && !url.includes("/", "/api/runs/r1".length)) {
          const body = init?.method === "PATCH" ? { ...RUN, label: "Bench 4" } : RUN;
          return new Response(JSON.stringify(body), { status: 200 });
        }
        return new Response(JSON.stringify({ detail: "Not found." }), { status: 404 });
      }),
    );
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={["/runs/r1"]}>
          <Routes>
            <Route path="/runs/:id" element={<RunPage />} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );
    const user = userEvent.setup();
    await user.click(await screen.findByRole("button", { name: "Rename" }));
    await user.click(screen.getByRole("button", { name: "Cancel" }));
    expect(screen.getByRole("button", { name: "Rename" })).toHaveFocus();

    await user.click(screen.getByRole("button", { name: "Rename" }));
    await user.clear(screen.getByLabelText("Run label"));
    await user.type(screen.getByLabelText("Run label"), "Bench 4{Enter}");
    expect(await screen.findByRole("heading", { name: "Bench 4" })).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole("button", { name: "Rename" })).toHaveFocus());
  });
});
