import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { BenchInfo } from "../api";
import { ADMIN, CHECK, CPU, CPU_HOT, DISK, DONE, IDLE, MEMORY, MONITOR, NETWORK, UNAVAILABLE, WORKUP, WORKUP_ADMIN, WORKUP_DONE } from "../benchFixtures";
import { BenchPage, forgetLiveHistory } from "./BenchPage";

type Call = { url: string; method: string; body: unknown };

const ACCEPTED = () => new Response(JSON.stringify({ accepted: true, request_id: "b7c1" }), { status: 202 });

function serve(replies: BenchInfo[], post: (url: string) => Response = ACCEPTED) {
  const calls: Call[] = [];
  let index = 0;
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      const method = init?.method ?? "GET";
      calls.push({ url, method, body: init?.body ? JSON.parse(String(init.body)) : null });
      if (url.includes("/api/meta")) return new Response(JSON.stringify({ limits: { cpu_temp_warn_c: 90, cpu_temp_crit_c: 100 } }));
      if (method === "POST") return post(url);
      const reply = replies[Math.min(index, replies.length - 1)];
      index += 1;
      return new Response(JSON.stringify(reply));
    }),
  );
  return calls;
}

function show(state?: unknown) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[{ pathname: "/bench", state }]}>
        <Routes>
          <Route path="/bench" element={<BenchPage />} />
          <Route path="/runs/:id" element={<p>Run page</p>} />
          <Route path="/runs/:id/health" element={<p>Health page</p>} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
  return client;
}

const card = (title: string) => screen.getByRole("heading", { name: title, level: 3 }).closest("article") as HTMLElement;
const figure = (label: string) => screen.getByText(label, { selector: ".bench-figure-label" }).closest(".bench-figure") as HTMLElement;

describe("BenchPage", () => {
  beforeEach(() => forgetLiveHistory());
  afterEach(() => vi.unstubAllGlobals());

  it("lists every test with its time, and the history with links", async () => {
    serve([IDLE]);
    show();
    expect(await screen.findByRole("heading", { name: "Test center" })).toBeInTheDocument();
    for (const title of ["Check this PC", "Full bench workup", "CPU load test", "Power test", "Memory test", "Disk test", "Network test", "Monitor"]) {
      expect(card(title)).toBeInTheDocument();
    }
    expect(within(card("Memory test")).getByText("About 4 minutes")).toBeInTheDocument();
    expect(within(card("Monitor")).getByText("Runs until you stop it")).toBeInTheDocument();
    expect(screen.getByText("Ready")).toBeInTheDocument();
    const history = screen.getByRole("heading", { name: "Recent tests" }).closest("section") as HTMLElement;
    expect(within(history).getAllByRole("link", { name: "Open the result" }).map((a) => a.getAttribute("href"))).toEqual(["/runs/abc123/health", "/runs/mem7/health"]);
    expect(within(history).getByText("No result")).toBeInTheDocument();
  });

  it("starts a test with the chosen options", async () => {
    const calls = serve([IDLE]);
    show();
    const box = (await screen.findByRole("heading", { name: "Disk test", level: 3 })).closest("article") as HTMLElement;
    fireEvent.change(within(box).getByRole("textbox"), { target: { value: "d" } });
    fireEvent.click(within(box).getByLabelText("4 GB"));
    expect(within(box).getByText("About 5 minutes")).toBeInTheDocument();
    fireEvent.click(within(box).getByRole("button", { name: "Start" }));
    await vi.waitFor(() => expect(calls.some((c) => c.method === "POST")).toBe(true));
    const start = calls.find((c) => c.method === "POST");
    expect(start?.url).toBe("/api/bench/start");
    expect(start?.body).toEqual({ kind: "disk", options: { drive: "D", size_mb: 4096 } });
  });

  it("shows a started test within a second or two, not at the next idle poll", async () => {
    const running = { ...CPU, status: CPU.status && { ...CPU.status, job: CPU.status.job && { ...CPU.status.job, id: "b7c1" } } };
    serve([IDLE, IDLE, IDLE, running]);
    show();
    fireEvent.click(within((await screen.findByRole("heading", { name: "Check this PC", level: 3 })).closest("article") as HTMLElement).getByRole("button", { name: "Start" }));
    expect(await screen.findByRole("progressbar", {}, { timeout: 3500 })).toBeInTheDocument();
  });

  it("opens the result of a test it started even if it ended between two polls", async () => {
    const done = { ...DONE, status: DONE.status && { ...DONE.status, job: DONE.status.job && { ...DONE.status.job, id: "b7c1" } } };
    serve([IDLE, IDLE, done]);
    show();
    fireEvent.click(within((await screen.findByRole("heading", { name: "Check this PC", level: 3 })).closest("article") as HTMLElement).getByRole("button", { name: "Start" }));
    expect(await screen.findByText(/Opening the result in/, {}, { timeout: 3500 })).toBeInTheDocument();
  });

  it("refuses a bad drive letter and a workup with no steps before asking", async () => {
    serve([IDLE]);
    show();
    const box = (await screen.findByRole("heading", { name: "Disk test", level: 3 })).closest("article") as HTMLElement;
    fireEvent.change(within(box).getByRole("textbox"), { target: { value: "7" } });
    expect(within(box).getByRole("button", { name: "Start" })).toBeDisabled();
    expect(within(box).getByText("Type one drive letter, for example C.")).toBeInTheDocument();
    const workup = card("Full bench workup");
    for (const name of ["Check this PC", "Disk", "Network", "CPU load", "Memory"]) fireEvent.click(within(workup).getByLabelText(name));
    expect(within(workup).getByRole("button", { name: "Start" })).toBeDisabled();
    expect(within(workup).getByText("Tick at least one step.")).toBeInTheDocument();
  });

  it.each([
    [409, "A test is already running."],
    [503, "The PC Doctor window is not running."],
  ])("shows the server's refusal (%s) under the card", async (code, detail) => {
    serve([IDLE], () => new Response(JSON.stringify({ detail }), { status: code }));
    show();
    const box = (await screen.findByRole("heading", { name: "Check this PC", level: 3 })).closest("article") as HTMLElement;
    fireEvent.click(within(box).getByRole("button", { name: "Start" }));
    expect(await within(box).findByText(detail)).toBeInTheDocument();
  });

  it("shows a running CPU test: percent, clock, big numbers, and blocks other starts", async () => {
    serve([CPU]);
    show();
    expect(await screen.findByRole("progressbar", { name: "CPU load test progress" })).toHaveAttribute("aria-valuenow", "41");
    expect(screen.getByText("Full load on every thread")).toBeInTheDocument();
    expect(screen.getByText("2:03")).toBeInTheDocument();
    expect(within(figure("CPU temperature")).getByText("78")).toBeInTheDocument();
    expect(within(figure("CPU power")).getByText("143")).toBeInTheDocument();
    expect(within(figure("CPU clock")).getByText("4.85")).toBeInTheDocument();
    expect(within(figure("Work done")).getByText("51,234")).toBeInTheDocument();
    expect(within(figure("Errors")).getByText("None so far")).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Other tests" })).toBeInTheDocument();
    expect(within(card("Memory test")).getByRole("button", { name: "Start" })).toBeDisabled();
    expect(screen.getAllByText("Wait for the running test to finish.").length).toBeGreaterThan(0);
  });

  it("marks a hot CPU and calculation errors", async () => {
    serve([CPU_HOT]);
    show();
    await screen.findByRole("progressbar");
    expect(figure("CPU temperature")).toHaveClass("warning");
    expect(figure("Errors")).toHaveClass("critical");
    expect(within(figure("Errors")).getByText("Stop and look: this should be 0")).toBeInTheDocument();
  });

  it("shows memory passes and speed", async () => {
    serve([MEMORY]);
    show();
    expect(await screen.findByText("2 of 3")).toBeInTheDocument();
    expect(within(figure("Speed")).getByText("18.4")).toBeInTheDocument();
  });

  it.each([
    ["disk", DISK, "Random read, 32 at once", "471,800"],
    ["network", NETWORK, "Internet 8.8.8.8", "No reply"],
    ["monitor", MONITOR, "Until you stop it", "46"],
  ])("shows the live block of the %s test", async (_kind, reply, a, b) => {
    serve([reply]);
    show();
    expect(await screen.findByText(a)).toBeInTheDocument();
    expect(screen.getByText(b)).toBeInTheDocument();
  });

  it("judges network loss and Wi-Fi signal", async () => {
    serve([NETWORK]);
    show();
    await screen.findByText("Router");
    expect(figure("Internet 8.8.8.8")).toHaveClass("critical");
    expect(figure("Router")).toHaveClass("ok");
    expect(figure("Wi-Fi signal")).toHaveClass("warning");
    expect(screen.getByText("Weak: move closer or use a cable")).toBeInTheDocument();
  });

  it("shows what Check this PC is reading", async () => {
    serve([CHECK]);
    show();
    const now = await screen.findByText("Event log");
    expect(now.closest("li")).toHaveClass("now");
    expect(screen.getByText("Specs").closest("li")).toHaveClass("done");
    expect(screen.getByText("Drives").closest("li")).toHaveClass("next");
  });

  it("waits for Windows' prompt", async () => {
    serve([ADMIN]);
    show();
    expect(await screen.findByText("Waiting for Windows to allow it")).toBeInTheDocument();
    expect(screen.queryByRole("progressbar")).not.toBeInTheDocument();
  });

  it("shows the workup's steps and the running step's numbers", async () => {
    serve([WORKUP]);
    show();
    const steps = await screen.findByRole("list", { name: "Workup steps" });
    const items = within(steps).getAllByRole("listitem");
    expect(items.map((li) => li.className)).toEqual(["passed", "passed", "running", "pending"]);
    expect(within(items[2] as HTMLElement).getByText("Running · 50%")).toBeInTheDocument();
    expect(screen.getByRole("progressbar")).toHaveAttribute("aria-valuenow", "63");
    expect(within(figure("CPU temperature")).getByText("81")).toBeInTheDocument();
  });

  it("shows a workup waiting for Windows with its steps", async () => {
    serve([WORKUP_ADMIN]);
    show();
    expect(await screen.findByText("Waiting for Windows to allow it")).toBeInTheDocument();
    expect(within(screen.getByRole("list", { name: "Workup steps" })).getAllByRole("listitem")).toHaveLength(2);
  });

  it("stops only after a second click", async () => {
    const calls = serve([CPU]);
    show();
    fireEvent.click(await screen.findByRole("button", { name: "Stop" }));
    expect(calls.some((c) => c.method === "POST")).toBe(false);
    fireEvent.click(screen.getByRole("button", { name: "Keep going" }));
    fireEvent.click(screen.getByRole("button", { name: "Stop" }));
    fireEvent.click(screen.getByRole("button", { name: "Yes, stop it" }));
    await vi.waitFor(() => expect(calls.find((c) => c.method === "POST")?.url).toBe("/api/bench/stop"));
    expect(calls.find((c) => c.method === "POST")?.body).toEqual({});
  });

  it("opens the result 3 seconds after a watched test finishes", async () => {
    serve([CPU, DONE]);
    const client = show();
    await screen.findByRole("progressbar");
    await act(() => client.refetchQueries({ queryKey: ["bench"] }));
    expect(await screen.findByRole("heading", { name: "Finished" })).toBeInTheDocument();
    expect(screen.getByText("5 minutes at full load, no calculation errors.")).toBeInTheDocument();
    const done = screen.getByRole("heading", { name: "Finished" }).closest("section") as HTMLElement;
    expect(within(done).getByRole("link", { name: "Open the result" })).toHaveAttribute("href", "/runs/run42/health");
    expect(within(done).getByRole("link", { name: "All details" })).toHaveAttribute("href", "/runs/run42");
    expect(screen.getByText(/Opening the result in 3 s/)).toBeInTheDocument();
    expect(await screen.findByText("Health page", {}, { timeout: 4500 })).toBeInTheDocument();
  });

  it("watches a test started from the health page and opens its result", async () => {
    serve([DONE]);
    show({ started: DONE.status!.job!.id });
    expect(await screen.findByText(/Opening the result in 3 s/)).toBeInTheDocument();
    expect(await screen.findByText("Health page", {}, { timeout: 4500 })).toBeInTheDocument();
  });

  it("stays when asked, and goes back to the cards", async () => {
    serve([CPU, DONE]);
    const client = show();
    await screen.findByRole("progressbar");
    await act(() => client.refetchQueries({ queryKey: ["bench"] }));
    fireEvent.click(await screen.findByRole("button", { name: "Stay here" }));
    expect(screen.queryByText(/Opening the result/)).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Start another test" }));
    expect(screen.queryByRole("heading", { name: "Finished" })).not.toBeInTheDocument();
    expect(within(card("Check this PC")).getByRole("button", { name: "Start" })).toBeEnabled();
  });

  it("does not jump away for a test that finished before the page opened", async () => {
    serve([DONE]);
    show();
    expect(await screen.findByRole("heading", { name: "Finished" })).toBeInTheDocument();
    expect(screen.queryByText(/Opening the result/)).not.toBeInTheDocument();
  });

  it("lists each workup step's result", async () => {
    serve([WORKUP_DONE]);
    show();
    expect(await screen.findByRole("heading", { name: "Finished, with a failed step" })).toBeInTheDocument();
    expect(screen.getAllByRole("link", { name: "Open" }).map((a) => a.getAttribute("href"))).toEqual(["/runs/r1", "/runs/r2", "/runs/r3"]);
  });

  it("explains when the window is not running", async () => {
    serve([UNAVAILABLE]);
    show();
    expect(await screen.findByText(/needs the PC Doctor window running on this PC/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Start" })).not.toBeInTheDocument();
  });

  it("from another PC (can_start false): watch only, no Start or Stop", async () => {
    serve([{ ...CPU, can_start: false }]);
    show();
    expect(await screen.findByText(/You are on another PC/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Stop" })).not.toBeInTheDocument();
    expect(within(card("Check this PC")).getByRole("button", { name: "Start" })).toBeDisabled();
    expect(screen.getAllByText("Start it on the PC being tested.").length).toBeGreaterThan(0);
  });
});
