import { fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

const scene = vi.hoisted(() => ({
  make: null as null | (() => unknown),
}));

vi.mock("../gpuScene", () => ({
  webgl2Available: () => true,
  createScene: () => {
    if (scene.make) return scene.make();
    throw new Error("no graphics in tests");
  },
}));

import { GpuLoadTest } from "./GpuLoadTest";

function motion(reduce: boolean) {
  vi.stubGlobal("matchMedia", (query: string) => ({ matches: reduce && query.includes("reduce"), media: query }));
}

describe("GpuLoadTest", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
    scene.make = null;
  });

  it("warns in plain words before it starts, with a choice of length", () => {
    motion(false);
    render(<GpuLoadTest />);
    fireEvent.click(screen.getByRole("button", { name: "Graphics load test" }));
    expect(screen.getByText(/loads the graphics card fully/)).toBeInTheDocument();
    expect(screen.getByText(/Watch the GPU temperature/)).toBeInTheDocument();
    expect(screen.getAllByRole("radio").map((radio) => radio.parentElement?.textContent)).toEqual([
      "1 min",
      "3 min",
      "5 min",
      "10 min",
    ]);
    expect(screen.getByRole("button", { name: "Start the test" })).toBeInTheDocument();
    expect(screen.getByText(/CPU load test in the PC Doctor window/)).toBeInTheDocument();
  });

  it("asks first when the computer is set to reduce motion", () => {
    motion(true);
    render(<GpuLoadTest />);
    fireEvent.click(screen.getByRole("button", { name: "Graphics load test" }));
    expect(screen.getByText(/set to reduce motion/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Start anyway" })).toBeInTheDocument();
  });

  it("says what went wrong when the scene cannot be built", () => {
    motion(false);
    render(<GpuLoadTest />);
    fireEvent.click(screen.getByRole("button", { name: "Graphics load test" }));
    fireEvent.click(screen.getByRole("button", { name: "Start the test" }));
    expect(screen.getByRole("alert")).toHaveTextContent("no graphics in tests");
  });

  it("gives the graphics context back at once when stopped or left", () => {
    motion(false);
    const dispose = vi.fn();
    scene.make = () => ({ frame: vi.fn(), ready: () => true, finish: vi.fn(), dispose, renderer: "Test card" });
    vi.stubGlobal("requestAnimationFrame", () => 1);
    vi.stubGlobal("cancelAnimationFrame", () => undefined);
    const { unmount } = render(<GpuLoadTest />);
    fireEvent.click(screen.getByRole("button", { name: "Graphics load test" }));
    fireEvent.click(screen.getByRole("button", { name: "Start the test" }));
    fireEvent.click(screen.getByRole("button", { name: "Stop" }));
    expect(dispose).toHaveBeenCalledWith(true);
    // The keyboard lands on the result, not at the top of the page.
    expect(screen.getByRole("heading", { name: "Stopped early" })).toHaveFocus();

    dispose.mockClear();
    fireEvent.click(screen.getByRole("button", { name: "Run it again" }));
    fireEvent.click(screen.getByRole("button", { name: "Start the test" }));
    unmount();
    expect(dispose).toHaveBeenCalledWith(true);
  });
});
