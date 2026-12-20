import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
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

  it("puts a plain summary first and the technician's words in Details", async () => {
    page("/r/k1/report", <Route path="/r/:key/report" element={<ReportPage shared />} />, { "/api/shared/k1": RUN });
    const summary = await screen.findByRole("region", { name: /Summary/ });
    expect(within(summary).getByText("Worth a look")).toBeInTheDocument();
    expect(within(summary).getByText("We found 1 thing that needs attention: The processor (CPU) runs hot.")).toBeInTheDocument();
    expect(within(summary).getByText("We ran a health check (Windows, drives, drivers, event logs).")).toBeInTheDocument();
    expect(within(summary).getByText('Have the item under "Needs attention" fixed.')).toBeInTheDocument();
    const details = screen.getByRole("region", { name: "Details" });
    expect(within(details).getByText("Warning: CPU runs hot")).toBeInTheDocument();
    expect(within(details).getByText(/Result: The CPU ran hot/)).toBeInTheDocument();
    expect(within(details).getByText("Disk health")).toBeInTheDocument();
  });

  it("shows a disk test as one plain line, with the exact numbers in Details", async () => {
    const results = {
      seq_read: { mb_per_s: 2677.2 },
      seq_write: { mb_per_s: 1452.4 },
      rand_read_qd1: { mb_per_s: 42.4, iops: 10347, latency_median_ms: 0.088, latency_p99_ms: 0.174 },
    };
    const disk = {
      ...RUN,
      mode: "disk_test",
      verdict: "ok",
      headline: "No faults found in 20 checks",
      findings: [
        {
          code: "storage.slow_disk",
          category: "storage",
          severity: "info",
          title: "Disk test of C: (Samsung SSD 970 EVO Plus 2TB): normal speed for an NVMe SSD",
          summary: "PC Doctor's disk test measured C: random 4 KiB read (QD1) 42 MB/s (10347 IOPS). Nothing is slow.",
          next_checks: [],
          evidence: { floors: { seq_read_mb_s: 800 }, results },
          error_codes: [],
        },
      ],
      capture_facts: { disk_test: { drive_letter: "C", disk_name: "Samsung SSD 970 EVO Plus 2TB", verify_errors: 0, results } },
    };
    page("/r/k2/report", <Route path="/r/:key/report" element={<ReportPage shared />} />, { "/api/shared/k2": disk });
    const tests = await screen.findByRole("region", { name: "Test results" });
    expect(
      within(tests).getByText(/Storage, drive C: \(Samsung SSD 970 EVO Plus 2TB\): reads 2,677 MB\/s, writes 1,452 MB\/s, no errors. Normal speed/),
    ).toBeInTheDocument();
    expect(within(tests).getByText("Normal")).toBeInTheDocument();
    // A clean test result is not repeated under "Worth knowing", and QD1 is not in the customer's part.
    expect(screen.queryByRole("region", { name: "Worth knowing" })).not.toBeInTheDocument();
    expect(screen.queryByRole("region", { name: "Needs attention" })).not.toBeInTheDocument();
    const details = screen.getByRole("region", { name: "Details" });
    expect(within(details).getByText("Small reads, one at a time (QD1)")).toBeInTheDocument();
    expect(within(details).getByText("42.4 MB/s, 10,347 IOPS, typical 0.09 ms, slowest 1 in 100: 0.17 ms")).toBeInTheDocument();
  });

  it("puts notes under Worth knowing, after what needs attention", async () => {
    const mixed = {
      ...RUN,
      findings: [
        { ...RUN.findings[0], code: "os.many_startup_items", severity: "info", title: "15 programs start with Windows", evidence: { sign_in_items_on: 15 } },
        ...RUN.findings,
      ],
    };
    page("/r/k3/report", <Route path="/r/:key/report" element={<ReportPage shared />} />, { "/api/shared/k3": mixed });
    const needs = await screen.findByRole("region", { name: "Needs attention" });
    const worth = screen.getByRole("region", { name: "Worth knowing" });
    expect(within(needs).getByText("The processor (CPU) runs hot")).toBeInTheDocument();
    expect(within(worth).getByText("15 programs start with Windows.")).toBeInTheDocument();
    expect(needs.compareDocumentPosition(worth) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
  });

  it("writes the work done and notes into the master's summary as they are typed", async () => {
    page("/runs/r1/report", <Route path="/runs/:id/report" element={<ReportPage />} />, {
      "/api/runs/r1": RUN,
      "/api/settings/shop": { name: "Bench Shop", contact: "", footer: "" },
      "/api/meta": { categories: { thermal: "Heat" } },
    });
    const summary = await screen.findByRole("region", { name: /Summary/ });
    expect(within(summary).getByText(/ask us if you would like us to do it/)).toBeInTheDocument();
    await userEvent.type(screen.getByLabelText("Work done"), "Cleaned the cooler.");
    await userEvent.type(screen.getByLabelText("Technician's notes"), "Keep the vents clear.");
    expect(within(summary).getByText("We ran a health check (Windows, drives, drivers, event logs). Cleaned the cooler.")).toBeInTheDocument();
    expect(within(summary).getByText("Keep the vents clear.")).toBeInTheDocument();
  });
});
