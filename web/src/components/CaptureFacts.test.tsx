import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { CaptureFacts as Facts } from "../api";
import { readFileSync } from "node:fs";

import { CaptureFacts, SHELL_PROCESSES } from "./CaptureFacts";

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
    rerender(<CaptureFacts facts={{ load_at_start: { busy: false, game_in_front: false, waited_seconds: 180 } }} />);
    expect(screen.getByText("game not in front (waited 3 min)")).toBeInTheDocument();
  });

  it("labels the sensor sources", () => {
    const { rerender } = render(<CaptureFacts facts={{ sensors_source: "windows+nvidia-smi" }} />);
    expect(screen.getByText("Windows and nvidia-smi")).toBeInTheDocument();
    rerender(<CaptureFacts facts={{ sensors_source: "windows" }} />);
    expect(screen.getByText("Windows")).toBeInTheDocument();
    rerender(<CaptureFacts facts={{ sensors_source: "librehardwaremonitor" }} />);
    expect(screen.getByText("LibreHardwareMonitor")).toBeInTheDocument();
  });

  it("names the kept program and the others, and flags a louder one", () => {
    render(
      <CaptureFacts
        facts={{
          frames_from: {
            program: "GTA5.exe",
            frames: 49500,
            gpu_busy_seconds: 121.4,
            other_programs: [
              { name: "chrome.exe", frames: 107982, gpu_busy_seconds: 24.8 },
              { name: "Discord.exe", frames: 900, gpu_busy_seconds: null },
            ],
          },
        }}
      />,
    );
    expect(screen.getByText("GTA5.exe - 49,500 frames, graphics card busy for 121 s")).toBeInTheDocument();
    expect(screen.getByRole("note")).toHaveTextContent("chrome.exe drew more frames.");
    expect(screen.getByText("Other programs drawing (2), their frames removed")).toBeInTheDocument();
    expect(screen.getByText("chrome.exe - 107,982 frames, graphics card busy for 24.8 s")).toBeInTheDocument();
    expect(screen.getByText("Discord.exe - 900 frames")).toBeInTheDocument();
  });

  it("knows the same Windows shell processes as the collector", () => {
    // vitest runs from web/; the collector is beside it.
    const psm1 = readFileSync("../collector/PCDoctorCollector.psm1", "utf8");
    // The list runs to the ")" on a line of its own (a comment inside has one too).
    const block = /\$script:ShellProcesses = @\(([\s\S]*?)\n\)/.exec(psm1)?.[1] ?? "";
    const code = block
      .split("\n")
      .filter((line) => !line.trim().startsWith("#"))
      .join("\n");
    const names = [...code.matchAll(/'([^']+)'/g)].map((m) => (m[1] ?? "").toLowerCase()).sort();
    expect(names.length).toBeGreaterThan(10);
    expect([...SHELL_PROCESSES].sort()).toEqual(names);
  });

  it("never names a Windows shell process, and trusts the collector's own pick reason", () => {
    const { rerender } = render(
      <CaptureFacts
        facts={{ frames_from: { program: "Game.exe", frames: 100, other_programs: [{ name: "dwm.exe", frames: 900 }] } }}
      />,
    );
    expect(screen.queryByRole("note")).toBeNull();
    rerender(
      <CaptureFacts
        facts={{
          frames_from: {
            program: "Game.exe",
            frames: 100,
            picked_by: "frames",
            other_programs: [{ name: "chrome.exe", frames: 900 }],
            more_frames_elsewhere: { name: "chrome.exe", frames: 900 },
          },
        }}
      />,
    );
    expect(screen.queryByRole("note")).toBeNull();
    rerender(
      <CaptureFacts
        facts={{
          frames_from: {
            program: "Game.exe",
            frames: 100,
            picked_by: "gpu_time",
            other_programs: [],
            more_frames_elsewhere: { name: "Other22.exe", frames: 400 },
          },
        }}
      />,
    );
    expect(screen.getByRole("note")).toHaveTextContent("Other22.exe drew more frames.");
  });

  it("shows no warning when the kept program drew the most frames, and no list for old runs", () => {
    render(<CaptureFacts facts={{ frames_from: { program: "Game.exe", frames: 3000, other_programs: null } }} />);
    expect(screen.getByText("Game.exe - 3,000 frames")).toBeInTheDocument();
    expect(screen.queryByRole("note")).toBeNull();
    expect(screen.queryByText(/Other programs drawing/)).toBeNull();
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
