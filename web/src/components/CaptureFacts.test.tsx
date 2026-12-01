import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { CaptureFacts as Facts } from "../api";
import { CaptureFacts } from "./CaptureFacts";

const full: Facts = {
  displays: [
    {
      adapter: "NVIDIA RTX 4070",
      resolution: "2560x1440",
      refresh_hz: 59,
      max_refresh_hz_at_resolution: 143,
      max_refresh_hz: 239,
      monitor: "DELL G2724D",
      monitor_max_refresh_hz: null,
    },
  ],
  overhead: {
    total_avg_total_pct: 1.4,
    collector: { avg_total_pct: 0.2, avg_core_pct: 3.1, cpu_seconds: 4, peak_working_set_mb: 80 },
    presentmon: { avg_total_pct: 1.2, avg_core_pct: 19, cpu_seconds: 20, peak_working_set_mb: null },
    temperature_reader: null,
  },
  temperature_driver: { name: "PawnIO", version: "2.2.0.0", installed_by_collector: true, removed: true },
  load_at_start: { busy: true, drawing_process: "GTA5.exe", gpu_load_pct: 9, cpu_load_pct: 12 },
  sensors_source: "librehardwaremonitorlib",
};

describe("CaptureFacts", () => {
  it("shows every piece when present", () => {
    render(<CaptureFacts facts={full} />);
    expect(screen.getByText("60 Hz")).toBeInTheDocument();
    expect(screen.getByText("144 Hz")).toBeInTheDocument();
    expect(screen.getByText("240 Hz")).toBeInTheDocument();
    expect(screen.getByText("DELL G2724D")).toBeInTheDocument();
    expect(screen.getByText("About 1.4% of the CPU")).toBeInTheDocument();
    expect(screen.getByText("PresentMon")).toBeInTheDocument();
    expect(
      screen.getByText("PawnIO 2.2.0.0 - installed for this capture and removed afterwards"),
    ).toBeInTheDocument();
    expect(screen.getByText("GTA5.exe drawing, GPU 9%, CPU 12%")).toBeInTheDocument();
    expect(screen.getByText("LibreHardwareMonitorLib through PawnIO")).toBeInTheDocument();
  });

  it("hides a screen-listed maximum below what Windows offers", () => {
    const row = (offered: number) => ({
      adapter: "NVIDIA GeForce RTX 5080",
      resolution: "2560x1440",
      refresh_hz: offered,
      max_refresh_hz_at_resolution: offered,
      max_refresh_hz: offered,
      monitor: "XG27ACDNG",
      monitor_max_refresh_hz: 75,
    });
    const { rerender } = render(<CaptureFacts facts={{ displays: [row(360)] }} />);
    expect(screen.getByText("Listed by the screen")).toBeInTheDocument();
    expect(screen.queryByText("75 Hz")).not.toBeInTheDocument();
    expect(screen.getAllByText("360 Hz")).toHaveLength(3);
    rerender(<CaptureFacts facts={{ displays: [row(60)] }} />);
    expect(screen.getByText("75 Hz")).toBeInTheDocument();
  });

  it("words the other driver outcomes and an idle start", () => {
    const { rerender } = render(<CaptureFacts facts={{ temperature_driver: { name: "PawnIO", already_installed: true } }} />);
    expect(screen.getByText("PawnIO - already installed, left in place")).toBeInTheDocument();
    rerender(<CaptureFacts facts={{ temperature_driver: { name: "PawnIO", asked: true } }} />);
    expect(screen.getByText(/offered, not allowed/)).toBeInTheDocument();
    rerender(<CaptureFacts facts={{ temperature_driver: { installed_by_collector: true, removed: false } }} />);
    expect(screen.getByText(/could not be removed - see the notes/)).toBeInTheDocument();
    rerender(<CaptureFacts facts={{ load_at_start: { busy: false, waited_seconds: 180 } }} />);
    expect(screen.getByText("idle (waited 3 min)")).toBeInTheDocument();
  });

  it("labels the sensor sources", () => {
    const { rerender } = render(<CaptureFacts facts={{ sensors_source: "windows+nvidia-smi" }} />);
    expect(screen.getByText("Windows and nvidia-smi")).toBeInTheDocument();
    rerender(<CaptureFacts facts={{ sensors_source: "windows" }} />);
    expect(screen.getByText("Windows")).toBeInTheDocument();
    rerender(<CaptureFacts facts={{ sensors_source: "librehardwaremonitor" }} />);
    expect(screen.getByText("LibreHardwareMonitor")).toBeInTheDocument();
  });

  it("renders nothing without facts", () => {
    const { container, rerender } = render(<CaptureFacts facts={undefined} />);
    expect(container).toBeEmptyDOMElement();
    rerender(<CaptureFacts facts={{}} />);
    expect(container).toBeEmptyDOMElement();
    rerender(<CaptureFacts facts={{ displays: [], overhead: {}, temperature_driver: {}, load_at_start: {} }} />);
    expect(container).toBeEmptyDOMElement();
  });
});
