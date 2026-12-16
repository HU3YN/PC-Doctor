import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { NetworkTestFacts } from "../api";
import { NetworkTest, wifiRows } from "./NetworkTest";

const wifiTest: NetworkTestFacts = {
  seconds: 120.4,
  stopped_early: false,
  gateway_found: true,
  targets: [
    { name: "router", kind: "gateway", sent: 120, lost: 6, loss_pct: 5, min_ms: 1, median_ms: 3, p95_ms: 9, max_ms: 40, jitter_ms: 1.5, longest_loss_burst: 4 },
    { name: "1.1.1.1", kind: "internet", sent: 120, lost: 0, loss_pct: 0, min_ms: 10, median_ms: 14, p95_ms: 22, max_ms: 60, jitter_ms: 2.5, longest_loss_burst: 0 },
  ],
  dns: { name: "www.msftconnecttest.com", server: "router", lookups: 5, failed: 1, min_ms: 9, median_ms: 11, max_ms: 30 },
  adapter: { kind: "wifi", description: "Intel(R) Wi-Fi 6 AX201 160MHz", link_speed_mbps: 866.7, driver_version: "22.250.1.2", driver_date: "2024-01-10", driver_provider: "Intel" },
  wifi: { read: true, language: "english", signal_pct_avg: 35, signal_pct_min: 20, rssi_dbm: -72, band: "2.4 GHz", channel: 6, radio_type: "802.11n", roams: 1 },
};

describe("NetworkTest", () => {
  it("shows a row per target, the DNS times, the adapter and the Wi-Fi facts", () => {
    render(<NetworkTest test={wifiTest} />);
    expect(screen.getByRole("heading", { name: "Network test" })).toBeInTheDocument();
    expect(screen.getByText("Router")).toBeInTheDocument();
    expect(screen.getByText("Internet (1.1.1.1)")).toBeInTheDocument();
    expect(screen.getByText("6 of 120")).toBeInTheDocument();
    expect(screen.getByText("4 s")).toBeInTheDocument();
    expect(screen.getByText(/4 of 5 answered, median 11 ms/)).toBeInTheDocument();
    expect(screen.getByText(/Wi-Fi, Intel\(R\) Wi-Fi 6 AX201 160MHz, 867 Mbit\/s link/)).toBeInTheDocument();
    expect(screen.getByText("35% on average (lowest 20%)")).toBeInTheDocument();
    expect(screen.getByText("2.4 GHz, channel 6")).toBeInTheDocument();
    expect(screen.getByText("1 time")).toBeInTheDocument();
  });

  it("renders nothing for other runs", () => {
    const { container } = render(<NetworkTest test={undefined} />);
    expect(container).toBeEmptyDOMElement();
    const empty = render(<NetworkTest test={{ targets: [] }} />);
    expect(empty.container).toBeEmptyDOMElement();
  });

  it("explains a Wi-Fi signal that was not read, and hides Wi-Fi on a cable", () => {
    render(<NetworkTest test={{ ...wifiTest, wifi: { read: false, not_read_reason: "location_off" } }} />);
    expect(screen.getByText(/allowed to use the location/)).toBeInTheDocument();
  });

  it("hides the Wi-Fi facts for an Ethernet adapter and says when no router was found", () => {
    render(
      <NetworkTest
        test={{ ...wifiTest, gateway_found: false, targets: wifiTest.targets?.slice(1), adapter: { kind: "ethernet", description: "Realtek PCIe GbE" } }}
      />,
    );
    expect(screen.queryByText("Signal")).not.toBeInTheDocument();
    expect(screen.getByText(/No router \(default gateway\) was found/)).toBeInTheDocument();
  });

  it("leaves out empty Wi-Fi values", () => {
    expect(wifiRows({ read: true, signal_pct: 50 })).toEqual([["Signal", "50%"]]);
  });
});
