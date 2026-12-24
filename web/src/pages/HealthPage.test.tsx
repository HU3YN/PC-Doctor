import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { ALL_GOOD, DESKTOP_CONFLICT, FAILING_DRIVE, LAPTOP_WIFI } from "../healthFixtures";
import type { VerdictResponse } from "../health";
import { HealthPage } from "./HealthPage";

const MASTER = { setup_needed: false, signed_in: true, username: "shop", role: "master" };
const GUEST = { setup_needed: false, signed_in: false, username: null, role: null };
const READY = { available: true, can_start: true, status: { busy: false, job: null, history: [], app_version: "1.9.0" } };

interface Call {
  url: string;
  method: string;
  body: unknown;
}

function serve({
  verdict,
  auth = MASTER,
  bench = READY,
  routes = {},
}: {
  verdict?: VerdictResponse;
  auth?: unknown;
  bench?: unknown;
  routes?: Record<string, VerdictResponse>;
}) {
  const calls: Call[] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      const method = init?.method ?? "GET";
      calls.push({ url, method, body: init?.body ? JSON.parse(String(init.body)) : null });
      const ok = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status });
      if (url === "/api/auth/status") return ok(auth);
      if (url === "/api/bench") return (auth as { role: unknown }).role === "master" ? ok(bench) : ok({ detail: "Sign in." }, 401);
      if (url === "/api/bench/start") return ok({ accepted: true, request_id: "req-1" }, 202);
      if (routes[url]) return ok(routes[url]);
      if (verdict && url.endsWith("/verdict") && (url.startsWith("/api/runs/") || url.startsWith("/api/shared/"))) return ok(verdict);
      return ok({ detail: "Not Found" }, 404);
    }),
  );
  return calls;
}

function Where() {
  const location = useLocation();
  return <p>at {location.pathname} {JSON.stringify(location.state)}</p>;
}

function show(path: string) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route path="/runs/:id/health" element={<HealthPage />} />
          <Route path="/me/:id/health" element={<HealthPage mine />} />
          <Route path="/r/:key/health" element={<HealthPage shared />} />
          <Route path="*" element={<Where />} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

const group = (name: string) => screen.getByRole("heading", { name: new RegExp(`^${name}`), level: 2 }).closest("section") as HTMLElement;

describe("HealthPage", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("leads with the headline and says when the tests disagree", async () => {
    const calls = serve({ verdict: DESKTOP_CONFLICT });
    show("/runs/run-check/health");
    expect(await screen.findByRole("heading", { name: "1 part needs a closer look: drive C:" })).toBeInTheDocument();
    expect(calls.some((c) => c.url === "/api/runs/run-check/verdict")).toBe(true);
    expect(screen.getByText(/but the disk test passed/)).toBeInTheDocument();
    expect(document.querySelector(".health-top")).toHaveClass("repair");

    const repair = group("Repair");
    const disk = within(repair).getByRole("heading", { name: "Drive C: Samsung SSD 970 EVO Plus 2TB" }).closest("li") as HTMLElement;
    expect(within(disk).getByText("Not certain: repair")).toBeInTheDocument();
    expect(within(disk).getByText("Checked by the PC check and the disk test.")).toBeInTheDocument();
    expect(within(disk).getAllByRole("listitem")).toHaveLength(3);
    expect(within(disk).getByRole("link", { name: /Details/ })).toHaveAttribute("href", "/runs/run-check#finding-storage-disk_errors");

    const update = group("Update or change a setting");
    expect(within(update).getByText("Possibly: update")).toBeInTheDocument();
    expect(within(update).getByText("Likely: change a setting")).toBeInTheDocument();
    expect(within(group("Working")).getAllByRole("heading", { level: 3 })).toHaveLength(4);

    expect(screen.getByRole("link", { name: "All details" })).toHaveAttribute("href", "/runs/run-check");
    expect(screen.getByRole("link", { name: "Print for the customer" })).toHaveAttribute("href", "/runs/run-check/report");
  });

  it("starts a missing test and hands it to the Test center", async () => {
    const calls = serve({ verdict: FAILING_DRIVE });
    show("/runs/run-check/health");
    const untested = await vi.waitFor(() => group("Not tested"));
    fireEvent.click(await within(untested).findByRole("button", { name: "Run the memory test" }));
    expect(await screen.findByText(/at \/bench/)).toHaveTextContent('{"started":"req-1"}');
    expect(calls.find((c) => c.method === "POST")).toMatchObject({ url: "/api/bench/start", body: { kind: "memory", options: { duration: "Quick" } } });
  });

  it("runs all the missing tests in one workup", async () => {
    const calls = serve({ verdict: LAPTOP_WIFI });
    show("/runs/run-check/health");
    fireEvent.click(await screen.findByRole("button", { name: "Run the missing tests" }));
    await screen.findByText(/at \/bench/);
    expect(calls.find((c) => c.method === "POST")?.body).toEqual({ kind: "workup", options: { steps: ["disk", "network", "memory"], temps: true } });
  });

  it("does not offer to start a test while one runs, or on another PC", async () => {
    serve({ verdict: LAPTOP_WIFI, bench: { ...READY, status: { ...READY.status, busy: true } } });
    show("/runs/run-check/health");
    expect(await screen.findByRole("button", { name: "Run the missing tests" })).toBeDisabled();
    vi.unstubAllGlobals();
    document.body.innerHTML = "";
    serve({ verdict: LAPTOP_WIFI, bench: { ...READY, can_start: false } });
    show("/runs/run-check/health");
    await screen.findByRole("heading", { name: /1 driver needs an update/ });
    expect(screen.queryByRole("button", { name: /Run the/ })).not.toBeInTheDocument();
  });

  it("shows a guest the result of their link, with no test buttons", async () => {
    const calls = serve({ verdict: FAILING_DRIVE, auth: GUEST });
    show("/r/key1/health");
    expect(await screen.findByRole("heading", { name: "1 part likely needs replacing: drive D:" })).toBeInTheDocument();
    expect(calls.some((c) => c.url === "/api/shared/key1/verdict")).toBe(true);
    expect(calls.some((c) => c.url === "/api/bench")).toBe(false);
    expect(document.querySelector(".health-top")).toHaveClass("replace");
    expect(within(group("Replace")).getByText("Likely: replace")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "All details" })).toHaveAttribute("href", "/r/key1");
    expect(screen.getByRole("link", { name: "Print for the customer" })).toHaveAttribute("href", "/r/key1/report");
    expect(screen.queryByRole("link", { name: /All runs/ })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Run the/ })).not.toBeInTheDocument();
  });

  it("falls back to the other share-link path an older or newer server uses", async () => {
    const calls = serve({ auth: GUEST, routes: { "/api/r/key2/verdict": ALL_GOOD } });
    show("/r/key2/health");
    expect(await screen.findByRole("heading", { name: "Nothing wrong found" })).toBeInTheDocument();
    expect(calls.map((c) => c.url)).toContain("/api/shared/key2/verdict");
    expect(document.querySelector(".health-top")).toHaveClass("ok");
  });

  it("asks a member's own run on the member path, and prints instead of the report", async () => {
    const calls = serve({ auth: { ...MASTER, role: "member" }, routes: { "/api/me/runs/m1/verdict": ALL_GOOD } });
    show("/me/m1/health");
    expect(await screen.findByRole("heading", { name: "Nothing wrong found" })).toBeInTheDocument();
    expect(calls.map((c) => c.url)).toContain("/api/me/runs/m1/verdict");
    expect(screen.getByRole("button", { name: "Print" })).toBeInTheDocument();
    expect(screen.queryByRole("heading", { name: /Not tested/ })).not.toBeInTheDocument();
  });

  it("says so when the run is gone", async () => {
    serve({});
    show("/runs/nope/health");
    expect(await screen.findByRole("heading", { name: "Run not found" })).toBeInTheDocument();
  });
});
