import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { BatteryReport as Report } from "../api";
import { BatteryReport, batteryRows, healthPct, periodLabel, runtimeLine, runtimeText, usageLine } from "./BatteryReport";

const report: Report = {
  error: null,
  design_capacity_mwh: 57000,
  full_charge_capacity_mwh: 41000,
  cycle_count: 412,
  chemistry: "LiP",
  batteries: [{ model: "DELL 1VX1H93", manufacturer: "SMP", design_capacity_mwh: 57000 }],
  capacity_history_first: { start: "2026-06-01", design_capacity_mwh: 57000, full_charge_capacity_mwh: 57000 },
  capacity_history: [
    { start: "2026-08-24", design_capacity_mwh: 57000, full_charge_capacity_mwh: 42500 },
    { start: "2026-08-31", design_capacity_mwh: 57000, full_charge_capacity_mwh: 41000 },
  ],
  life_estimate: { active_seconds_full_charge: 7800, active_seconds_design: 10800 },
  recent_usage: { entries: 5, on_battery: 3, on_ac: 2, sleep: 2, first_day: "2026-12-12", last_day: "2026-12-15" },
};

describe("battery report helpers", () => {
  it("builds the chart rows, oldest first, in Wh", () => {
    const rows = batteryRows(report);
    expect(rows).toHaveLength(3);
    expect(rows[0]).toEqual({ label: "1 Jun", full: 57, design: 57, first: true });
    expect(rows[2]).toEqual({ label: "31 Aug", full: 41, design: 57 });
  });

  it("drops periods without readings and copes with odd dates", () => {
    expect(batteryRows({ capacity_history: [{ start: "x" }] })).toEqual([]);
    expect(periodLabel(null)).toBe("?");
    expect(periodLabel("soon")).toBe("soon");
  });

  it("works out health, run time and recent use", () => {
    expect(healthPct(report)).toBe(72);
    expect(healthPct({ design_capacity_mwh: 0, full_charge_capacity_mwh: 1 })).toBeNull();
    expect(runtimeText(7800)).toBe("2 h 10 min");
    expect(runtimeText(10800)).toBe("3 h");
    expect(runtimeText(0)).toBeNull();
    expect(runtimeLine(report)).toBe("about 2 h 10 min now, 3 h when new (screen on)");
    expect(runtimeLine({ life_estimate_since_install: { active_seconds_full_charge: 3000 } })).toBe("about 50 min (screen on)");
    expect(usageLine(report)).toBe("5 entries from 2026-12-12 to 2026-12-15: 3 on battery, 2 on the charger, 2 asleep");
  });
});

describe("BatteryReport", () => {
  it("shows the facts and the table", () => {
    render(<BatteryReport report={report} />);
    expect(screen.getByRole("heading", { name: "Battery" })).toBeInTheDocument();
    expect(screen.getByText(/72% of its design capacity/)).toBeInTheDocument();
    expect(screen.getByText("412")).toBeInTheDocument();
    expect(screen.getByText("SMP DELL 1VX1H93 (LiP)")).toBeInTheDocument();
    expect(screen.getByText("Capacity by period as a table")).toBeInTheDocument();
    expect(screen.getAllByText("72%").length).toBeGreaterThan(0);
  });

  it("says why when the report could not be read", () => {
    render(<BatteryReport report={{ error: "powercfg wrote no battery report" }} />);
    expect(screen.getByText(/could not be read: powercfg wrote no battery report/)).toBeInTheDocument();
  });

  it("renders nothing without a report", () => {
    const { container } = render(<BatteryReport report={undefined} />);
    expect(container).toBeEmptyDOMElement();
  });
});
