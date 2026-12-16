import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { ReportPage } from "./ReportPage";

const RUN = {
  id: "r1",
  created_at: "2026-12-10T10:00:00Z",
  captured_at: "2026-12-10T09:55:00Z",
  label: "",
  mode: "quick",
  verdict: "warning",
  headline: "The CPU ran hot",
  critical_count: 0,
  warning_count: 1,
  info_count: 0,
  cpu: "Ryzen 5 5600",
  gpu: null,
  ram_gb: 16,
  rules_version: "2026.12.13",
  findings: [
    {
      code: "thermal.cpu_hot",
      category: "thermal",
      severity: "warning",
      title: "CPU runs hot",
      summary: "The CPU reached 96 °C. Clean the cooler.",
      next_checks: [],
      evidence: {},
      error_codes: [],
    },
  ],
  checks: [{ code: "disk", category: "storage", title: "Disk health", status: "passed" }],
  device: { cpu: "Ryzen 5 5600" },
  frame_stats: null,
  sensor_stats: {},
  work_log: [],
};

function page(path: string, routes: React.ReactNode, responses: Record<string, unknown>) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string) => {
      const body = Object.entries(responses).find(([prefix]) => url.startsWith(prefix))?.[1];
      return new Response(JSON.stringify(body ?? {}), { status: body ? 200 : 404 });
    }),
  );
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[path]}>
        <Routes>{routes}</Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => vi.unstubAllGlobals());

describe("ReportPage", () => {
  it("shows a guest the result without shop details or notes", async () => {
    page("/r/k1/report", <Route path="/r/:key/report" element={<ReportPage shared />} />, { "/api/shared/k1": RUN });
    expect(await screen.findByRole("heading", { name: "PC check result" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Print this result" })).toBeInTheDocument();
    expect(screen.getByText("The CPU reached 96 °C.")).toBeInTheDocument();
    expect(screen.queryByText(/Clean the cooler/)).not.toBeInTheDocument();
    expect(screen.queryByLabelText("Customer")).not.toBeInTheDocument();
    expect(screen.queryByText(/Work done/)).not.toBeInTheDocument();
  });

  it("gives the master the shop's details and fields to type in", async () => {
    page("/runs/r1/report", <Route path="/runs/:id/report" element={<ReportPage />} />, {
      "/api/runs/r1": RUN,
      "/api/settings/shop": { name: "Bench Shop", contact: "1 Main Street\n555 0100", footer: "90 days on parts" },
      "/api/meta": { categories: { thermal: "Heat" } },
    });
    expect(await screen.findByRole("heading", { name: "Service report" })).toBeInTheDocument();
    expect(await screen.findByText("Bench Shop")).toBeInTheDocument();
    expect(screen.getByText("90 days on parts")).toBeInTheDocument();
    expect(screen.getByLabelText("Customer")).toBeInTheDocument();
    expect(screen.getByLabelText("Work done")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Save as a new work-log entry" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Print or save as PDF" })).toBeInTheDocument();
    expect(screen.getByText("Disk health")).toBeInTheDocument();
  });
});
