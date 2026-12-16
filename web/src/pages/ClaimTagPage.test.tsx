import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { ClaimTagPage } from "./ClaimTagPage";

const ENTRY = {
  id: 12,
  occurred_on: "2026-12-14",
  title: "No display after a storm",
  status: "open",
  category: "gpu",
  device_type: "gaming_pc",
  device: "Ryzen 5 / RTX 3060",
  root_cause: "",
  fix: "",
  components: [],
  error_codes: [],
  is_demo: false,
  run_id: null,
  stage: "checked_in",
  stage_since: "2026-12-14T10:00:00Z",
  created_at: "2026-12-14T10:00:00Z",
  updated_at: "2026-12-14T10:00:00Z",
  symptoms: "Fans spin, no picture on either port.",
  steps: "",
  reference: "J-0012",
  minutes_spent: null,
  run_label: null,
  privacy_warnings: [],
  customer: "",
  customer_note: "",
};

function page(entry: object, shop: object) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string) => {
      const body = url.startsWith("/api/worklog/12")
        ? entry
        : url.startsWith("/api/settings/shop")
          ? shop
          : url.startsWith("/api/meta")
            ? { device_types: { gaming_pc: "Gaming PC" }, stages: { checked_in: "Checked in" } }
            : null;
      return new Response(JSON.stringify(body ?? {}), { status: body ? 200 : 404 });
    }),
  );
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={["/worklog/12/tag"]}>
        <Routes>
          <Route path="/worklog/:id/tag" element={<ClaimTagPage />} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => vi.unstubAllGlobals());

describe("ClaimTagPage", () => {
  it("prints the job number, date in, machine, symptoms and shop", async () => {
    page(ENTRY, { name: "Bench Shop", contact: "1 Main Street", footer: "Machines left 60 days are recycled" });
    expect(await screen.findByRole("heading", { name: "Check-in slip" })).toBeInTheDocument();
    expect(screen.getAllByText("J-0012")).toHaveLength(2); // the slip and the tag
    expect(screen.getAllByText("Gaming PC: Ryzen 5 / RTX 3060")).toHaveLength(2);
    expect(screen.getByText("Fans spin, no picture on either port.")).toBeInTheDocument();
    expect(await screen.findByText("Bench Shop")).toBeInTheDocument();
    expect(screen.getByText("Machines left 60 days are recycled")).toBeInTheDocument();
    expect(screen.getByText("Customer signature")).toBeInTheDocument();
    expect(screen.getByText("Claim tag")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Print the slip" })).toBeInTheDocument();
  });

  it("uses the entry number without a job number and the saved customer only", async () => {
    page({ ...ENTRY, reference: "", customer: "Pat Example" }, { name: "", contact: "", footer: "" });
    expect(await screen.findByRole("heading", { name: "Check-in slip" })).toBeInTheDocument();
    expect(screen.getAllByText("#12")).toHaveLength(2);
    expect(screen.getByText("Pat Example")).toBeInTheDocument();
    expect(await screen.findByText(/shop's name and contact details are not set/)).toBeInTheDocument();
  });

  it("says when the job is gone", async () => {
    page(null as unknown as object, {});
    expect(await screen.findByRole("heading", { name: "Job not found" })).toBeInTheDocument();
  });
});
