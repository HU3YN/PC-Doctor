import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { WorkLogFormPage } from "./WorkLogFormPage";

const ENTRY = {
  id: 5,
  occurred_on: "2026-12-14",
  title: "No display after a storm",
  status: "open",
  category: "other",
  device_type: "gaming_pc",
  device: "",
  root_cause: "",
  fix: "",
  components: [],
  error_codes: [],
  is_demo: false,
  run_id: null,
  stage: "diagnosing",
  stage_since: "2026-12-14T10:00:00Z",
  created_at: "2026-12-14T10:00:00Z",
  updated_at: "2026-12-14T10:00:00Z",
  symptoms: "",
  steps: "",
  reference: "",
  minutes_spent: null,
  run_label: null,
  privacy_warnings: [],
  customer: "",
  customer_note: "",
};

function setup() {
  const puts: Record<string, unknown>[] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      if (init?.method === "PUT") {
        puts.push(JSON.parse(String(init.body)));
        return new Response(JSON.stringify(ENTRY), { status: 200 });
      }
      if (url === "/api/worklog/5") return new Response(JSON.stringify(ENTRY), { status: 200 });
      if (url.startsWith("/api/worklog/similar")) return new Response("[]", { status: 200 });
      return new Response("{}", { status: 200 });
    }),
  );
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={["/worklog/5/edit"]}>
        <Routes>
          <Route path="/worklog/:id/edit" element={<WorkLogFormPage />} />
          <Route path="/worklog/:id" element={<p>Saved</p>} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
  return puts;
}

afterEach(() => vi.unstubAllGlobals());

describe("WorkLogFormPage", () => {
  it("leaves the stage alone when it was not changed, so a move from another tab is kept", async () => {
    const puts = setup();
    const user = userEvent.setup();
    const title = await screen.findByDisplayValue("No display after a storm");
    await user.type(title, " (2)");
    await user.click(screen.getByRole("button", { name: /Save/ }));
    await waitFor(() => expect(puts).toHaveLength(1));
    expect(puts[0]).not.toHaveProperty("stage");
  });

  it("sends the stage when it was changed here", async () => {
    const puts = setup();
    const user = userEvent.setup();
    await screen.findByDisplayValue("No display after a storm");
    await user.selectOptions(screen.getByLabelText("Stage"), "ready");
    await user.click(screen.getByRole("button", { name: /Save/ }));
    await waitFor(() => expect(puts).toHaveLength(1));
    expect(puts[0]).toMatchObject({ stage: "ready" });
  });
});
