import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { myChecks } from "../myChecks";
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

  it("sends the signed-in technician from the window's link to the health summary", async () => {
    const shared = { ...RUN, id: "r9", label: "" };
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string) => {
        if (url.startsWith("/api/shared/k1")) return new Response(JSON.stringify(shared), { status: 200 });
        if (url.startsWith("/api/auth/status"))
          return new Response(JSON.stringify({ setup_needed: false, signed_in: true, username: "shop", role: "master" }), { status: 200 });
        if (url.startsWith("/api/runs/r9")) return new Response(JSON.stringify({ ...shared, label: "Full run" }), { status: 200 });
        return new Response(JSON.stringify({ detail: "Not found." }), { status: 404 });
      }),
    );
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={["/r/k1?sent=1"]}>
          <Routes>
            <Route path="/r/:key" element={<RunPage shared />} />
            <Route path="/runs/:id/health" element={<p>health of the full run</p>} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );
    expect(await screen.findByText("health of the full run")).toBeInTheDocument();
  });

  it("opens the full run from a health page link with the finding marked", async () => {
    const run = {
      ...RUN,
      findings: [
        { code: "storage.low_space", category: "storage", severity: "warning", title: "Drive C: is almost full", summary: "", next_checks: [], evidence: {}, error_codes: [] },
      ],
    };
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string) => {
        if (url === "/api/runs/r1") return new Response(JSON.stringify(run), { status: 200 });
        return new Response(JSON.stringify({ detail: "Not found." }), { status: 404 });
      }),
    );
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={["/runs/r1#finding-storage-low_space"]}>
          <Routes>
            <Route path="/runs/:id" element={<RunPage />} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );
    expect(await screen.findByRole("link", { name: "Health summary" })).toHaveAttribute("href", "/runs/r1/health");
    const row = screen.getByRole("heading", { name: "Drive C: is almost full" }).closest("li") as HTMLElement;
    expect(row).toHaveAttribute("id", "finding-storage-low_space");
    await waitFor(() => expect(row).toHaveClass("finding-picked"));
  });

  it("keeps a guest on the private link, with its own next steps", async () => {
    const shared = {
      ...RUN,
      verdict: "warning",
      findings: [
        { code: "storage.low_space", category: "storage", severity: "warning", title: "Drive C: is almost full", summary: "", next_checks: ["Run Disk Cleanup."], evidence: {}, error_codes: [] },
      ],
    };
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string) => {
        if (url.startsWith("/api/shared/k1")) return new Response(JSON.stringify(shared), { status: 200 });
        if (url.startsWith("/api/auth/status"))
          return new Response(JSON.stringify({ setup_needed: false, signed_in: false, username: null, role: null }), { status: 200 });
        return new Response(JSON.stringify({ detail: "Not found." }), { status: 404 });
      }),
    );
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={["/r/k1?sent=1"]}>
          <Routes>
            <Route path="/r/:key" element={<RunPage shared />} />
            <Route path="/r/:key/health" element={<p>guest health</p>} />
            <Route path="/runs/:id" element={<p>full run</p>} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );
    // The window's link lands on the health summary, remembered as this browser's check.
    expect(await screen.findByText("guest health")).toBeInTheDocument();
    expect(JSON.stringify(myChecks())).toContain("k1");
    cleanup();
    render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={["/r/k1"]}>
          <Routes>
            <Route path="/r/:key" element={<RunPage shared />} />
            <Route path="/runs/:id" element={<p>full run</p>} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );
    expect(await screen.findByRole("heading", { name: "Your PC's diagnosis" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Health summary" })).toHaveAttribute("href", "/r/k1/health");
    expect(screen.getByRole("link", { name: "Fix it: see the steps" })).toHaveAttribute("href", "#problems");
    expect(screen.getByRole("link", { name: "Check again after a fix" })).toHaveAttribute("href", "#check-again");
    expect(screen.queryByText("full run")).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Open the full run" })).not.toBeInTheDocument();
  });
});
