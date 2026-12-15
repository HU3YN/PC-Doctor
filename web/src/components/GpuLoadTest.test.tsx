import { fireEvent, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

vi.mock("../gpuScene", () => ({
  webgl2Available: () => true,
  createScene: () => {
    throw new Error("no graphics in tests");
  },
}));

import { GpuLoadTest } from "./GpuLoadTest";

function motion(reduce: boolean) {
  vi.stubGlobal("matchMedia", (query: string) => ({ matches: reduce && query.includes("reduce"), media: query }));
}

describe("GpuLoadTest", () => {
  afterEach(() => vi.unstubAllGlobals());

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
});
