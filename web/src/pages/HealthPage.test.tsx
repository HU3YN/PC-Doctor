import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { ALL_GOOD, DESKTOP_CONFLICT, FAILING_DRIVE, LAPTOP_WIFI } from "../healthFixtures";
import { myChecks } from "../myChecks";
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
  routes?: Record<string, unknown>;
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

  it("shows labels, reasons and steps from an upload as text, and gives a guest no links to other runs", async () => {
    const evil = '<img src=x onerror="window.pwned=1">';
    const hostile: VerdictResponse = {
      runs: [
        { id: "run-check", mode: "check", started_at: "2026-12-24T10:00:00Z", label: evil },
        { id: "javascript:alert(1)", mode: "check", started_at: "2026-12-24T11:00:00Z", label: "" },
      ],
      verdict: {
        ...FAILING_DRIVE.verdict,
        headline: evil,
        parts: [{ ...FAILING_DRIVE.verdict.parts[0]!, label: `Drive D: ${evil}`, why: evil, steps: [evil], run_ids: ["javascript:alert(1)"] }],
      },
    };
    serve({ verdict: hostile, auth: GUEST });
    show("/r/key1/health");
    expect(await screen.findByRole("heading", { name: evil })).toBeInTheDocument();
    expect(document.querySelector("img")).toBeNull();
    expect(screen.getByRole("heading", { name: `Drive D: ${evil}` })).toBeInTheDocument();
    expect(screen.getAllByText(evil).length).toBeGreaterThanOrEqual(3);
    for (const link of screen.getAllByRole("link")) {
      expect(link.getAttribute("href")).toMatch(/^\/r\/key1/);
    }
    vi.unstubAllGlobals();
    document.body.innerHTML = "";
    serve({ verdict: hostile });
    show("/runs/run-check/health");
    await screen.findByRole("heading", { name: evil });
    const hrefs = screen.getAllByRole("link").map((link) => link.getAttribute("href") ?? "");
    expect(hrefs.some((href) => href.includes("javascript"))).toBe(false);
  });

  it("says so when the run is gone", async () => {
    serve({});
    show("/runs/nope/health");
    expect(await screen.findByRole("heading", { name: "Run not found" })).toBeInTheDocument();
  });
});

// A diagnosis as a guest's link sees it (real runs, 2026-12-19): five
// results without labels, a part only the network test found and one the
// check found. The window's link is the check's.
const DIAGNOSIS: VerdictResponse = {
  runs: [
    { id: "run-check", mode: "quick", started_at: "2026-12-20T00:03:24Z", label: "" },
    { id: "run-disk", mode: "disk_test", started_at: "2026-12-20T00:03:48Z", label: "" },
    { id: "run-net", mode: "network_test", started_at: "2026-12-20T00:04:57Z", label: "" },
    { id: "run-cpu", mode: "stress", started_at: "2026-12-20T00:07:26Z", label: "" },
    { id: "run-mem", mode: "memory_test", started_at: "2026-12-20T00:12:45Z", label: "" },
  ],
  verdict: {
    headline: "No broken parts found. 1 thing to update or change",
    summary: "1 part tested fine.",
    worst_action: "update",
    counts: { update: 1, ok: 1 },
    parts: [
      { part: "network_adapter", label: "Network: Intel Wi-Fi 6 AX201", action: "update", confidence: "medium", why: "Network driver is 6 years old.", steps: [], finding_codes: ["network.old_adapter_driver"], run_ids: ["run-net"], tested_by: ["network_test"] },
      { part: "windows", label: "Windows 11 Pro", action: "ok", confidence: "high", why: "Activated.", steps: [], finding_codes: ["safety.no_restore_point"], run_ids: ["run-check"], tested_by: ["check"] },
    ],
  },
};
const CHECK_RUN = { id: "run-check", captured_at: "2026-12-20T00:03:24Z", created_at: "2026-12-25T10:00:00Z", findings: [{ code: "safety.no_restore_point" }] };

describe("HealthPage after a diagnosis", () => {
  beforeEach(() => window.localStorage.clear());
  afterEach(() => vi.unstubAllGlobals());

  it("names each step's result, and links Details only to findings the guest's own run has", async () => {
    serve({ auth: GUEST, routes: { "/api/shared/key3/verdict": DIAGNOSIS, "/api/shared/key3": CHECK_RUN } });
    show("/r/key3/health");
    expect(await screen.findByRole("heading", { name: DIAGNOSIS.verdict.headline })).toBeInTheDocument();
    const used = within(document.querySelector(".health-runs") as HTMLElement);
    for (const name of ["Check", "Disk test", "Network test", "CPU load test", "Memory test"]) {
      expect(used.getByText(name)).toBeInTheDocument();
    }
    expect(await screen.findByRole("link", { name: /Details\s*about Windows 11 Pro/ })).toHaveAttribute("href", "/r/key3#finding-safety-no_restore_point");
    // The network test's finding is not on the check's run: no dead link.
    expect(screen.queryByRole("link", { name: /Details\s*about Network/ })).not.toBeInTheDocument();
  });

  it("remembers the window's ?sent=1 link as this browser's check and drops the marker", async () => {
    serve({ auth: GUEST, routes: { "/api/shared/key3/verdict": DIAGNOSIS, "/api/shared/key3": CHECK_RUN } });
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    function Address() {
      const location = useLocation();
      return <p data-testid="address">{location.pathname + location.search}</p>;
    }
    render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={["/r/key3/health?sent=1"]}>
          <Routes>
            <Route path="/r/:key/health" element={<><HealthPage shared /><Address /></>} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );
    expect(await screen.findByRole("heading", { name: DIAGNOSIS.verdict.headline })).toBeInTheDocument();
    await vi.waitFor(() => expect(screen.getByTestId("address")).toHaveTextContent(/^\/r\/key3\/health$/));
    expect(myChecks()).toEqual([{ key: "key3", at: "2026-12-20T00:03:24Z" }]);
  });

  it("sends the signed-in technician from the window's link to the full run's summary", async () => {
    const calls = serve({ auth: MASTER, routes: { "/api/shared/key3/verdict": DIAGNOSIS, "/api/shared/key3": CHECK_RUN, "/api/runs/run-check/verdict": DIAGNOSIS } });
    show("/r/key3/health?sent=1");
    expect(await screen.findByRole("link", { name: /All runs/ })).toBeInTheDocument();
    expect(calls.map((c) => c.url)).toContain("/api/runs/run-check/verdict");
    expect(myChecks()).toEqual([]);
  });
});
