import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { RunsPage } from "./RunsPage";

afterEach(() => vi.unstubAllGlobals());

function renderEmpty(launcher: boolean) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string) => {
      if (url.startsWith("/api/runs/reanalysis")) return new Response(JSON.stringify({ outdated: 0, rules_version: "x" }), { status: 200 });
      if (url.startsWith("/api/runs")) return new Response(JSON.stringify({ items: [], total: 0 }), { status: 200 });
      if (url.startsWith("/api/meta")) return new Response(JSON.stringify({ version: "1", launcher, rules_version: "x", categories: {}, rules: [] }), { status: 200 });
      return new Response(JSON.stringify({ detail: "Not found." }), { status: 404 });
    }),
  );
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <RunsPage />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

describe("RunsPage with no runs", () => {
  it("puts checking this PC first under PC Doctor's window, and other PCs after it", async () => {
    renderEmpty(true);
    expect(await screen.findByText("To check this PC:")).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "To check another PC" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Download the collector" })).toHaveAttribute("href", "/api/collector.zip");
  });

  it("shows only the collector steps on a server without the window", async () => {
    renderEmpty(false);
    expect(await screen.findByRole("link", { name: "Download the collector" })).toBeInTheDocument();
    expect(screen.queryByText("To check this PC:")).not.toBeInTheDocument();
    expect(screen.queryByRole("heading", { name: "To check another PC" })).not.toBeInTheDocument();
  });
});
