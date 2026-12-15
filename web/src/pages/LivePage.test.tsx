import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { LivePage } from "./LivePage";

const VIEW = {
  id: "s1",
  label: "Bench 2",
  created_at: 0,
  expires_at: 0,
  frames_total: 0,
  sensor_rows_total: 2,
  last_sample_at: null,
  ended: false,
  stats: { frames_in_last_10_s: 0 },
  frames: [],
  sensors: [
    { t: 1, values: { cpu_temp_c: 60, gpu_temp_c: 70, cpu_power_w: 100, gpu_power_w: 200 } },
    { t: 2, values: { cpu_temp_c: 92, gpu_temp_c: 96, cpu_power_w: 110, gpu_power_w: 210 } },
  ],
  tree: {
    t: 2,
    hardware: [
      {
        name: "Board chip",
        kind: "SuperIO",
        sensors: [
          { name: "+12V", type: "Voltage", value: 12.1, unit: "V", min: 12, max: 12.2, avg: 12.1 },
          { name: "CPU Fan", type: "Fan", value: 900, unit: "RPM", min: 800, max: 1000, avg: 900 },
        ],
      },
    ],
  },
  benchmarks: [],
};

function show(view: object = VIEW) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input);
      const body = url.includes("/api/meta") ? { limits: { cpu_temp_warn_c: 90, cpu_temp_crit_c: 100 } } : view;
      return new Response(JSON.stringify(body), { status: 200 });
    }),
  );
  render(
    <QueryClientProvider client={new QueryClient()}>
      <MemoryRouter initialEntries={["/live/s1"]}>
        <Routes>
          <Route path="/live/:id" element={<LivePage />} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

const tile = (label: string) => screen.getByText(label, { selector: ".readout .label" }).closest(".readout") as HTMLElement;

describe("LivePage", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("shows tiles with their state, low and high, and missing readings as not read", async () => {
    show();
    await screen.findByText("Bench 2");
    const cpu = tile("CPU temperature");
    expect(cpu).toHaveClass("warning");
    expect(within(cpu).getByText("low 60 · high 92")).toBeInTheDocument();
    expect(tile("GPU temperature")).toHaveClass("critical"); // the fallback limit, 95
    expect(within(tile("GPU fan")).getByText("Not read on this PC")).toBeInTheDocument();
    expect(within(tile("CPU + GPU power")).getByText("320")).toBeInTheDocument();
  });

  it("lists the monitor's CPU load test with its errors", async () => {
    show({
      ...VIEW,
      benchmarks: [{ name: "cpu", version: 1, seconds: 300, score: 812, errors: 3, completed: true }],
    });
    const row = (await screen.findByText("CPU load test")).closest("tr") as HTMLElement;
    expect(within(row).getByText("3 (unstable)")).toBeInTheDocument();
    expect(within(row).getByText("812")).toBeInTheDocument();
  });

  it("lists every sensor and filters them", async () => {
    show();
    await screen.findByText("All sensors");
    expect(screen.getByText("+12V")).toBeInTheDocument();
    fireEvent.change(screen.getByRole("combobox", { name: "Type" }), { target: { value: "fan" } });
    expect(screen.queryByText("+12V")).not.toBeInTheDocument();
    expect(screen.getByText("CPU Fan")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: /Board chip/ }));
    expect(screen.queryByText("CPU Fan")).not.toBeInTheDocument();
  });

  it("says plainly when WebGL2 is missing", async () => {
    show();
    await screen.findByText("Bench 2");
    // jsdom has no WebGL2: the page says so plainly.
    expect(screen.getByText(/WebGL2 is not available here/)).toBeInTheDocument();
  });
});
