import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { DiskTestFacts } from "../api";
import { bitLockerBusyText, DiskTest, driveText, msText } from "./DiskTest";

const nvme: DiskTestFacts = {
  drive_letter: "C",
  file_bytes: 1073741824,
  media_type: "SSD",
  bus_type: "NVMe",
  disk_name: "Samsung SSD 980 1TB",
  verify_errors: 0,
  results: {
    seq_read: { mb_per_s: 3104.2, iops: 2960, latency_median_ms: 0.331, latency_p99_ms: 0.61 },
    rand_read_qd1: { mb_per_s: 61.8, iops: 15087.4, latency_median_ms: 0.064, latency_p99_ms: 0.12 },
  },
  health: { health_status: "Healthy", temperature_c: 41, wear_pct: 3, power_on_hours: 912 },
};

describe("DiskTest", () => {
  it("renders nothing without a disk test", () => {
    const { container } = render(<DiskTest test={undefined} />);
    expect(container).toBeEmptyDOMElement();
  });

  it("shows one row per test that ran, in order, with the drive and its health", () => {
    render(<DiskTest test={nvme} />);
    expect(screen.getByRole("heading", { name: "Disk test" })).toBeInTheDocument();
    expect(screen.getByText("C: Samsung SSD 980 1TB, SSD on NVMe, 1 GB test file")).toBeInTheDocument();
    const rows = screen.getAllByRole("row");
    expect(rows).toHaveLength(3); // header + 2
    expect(rows[1]).toHaveTextContent("Sequential read, 1 MiB");
    expect(rows[1]).toHaveTextContent("0.331");
    expect(rows[2]).toHaveTextContent("Random read 4 KiB, QD1");
    expect(rows[2]).toHaveTextContent("0.064");
    expect(screen.queryByText(/Sequential write/)).not.toBeInTheDocument();
    expect(screen.getByText(/Windows says Healthy/)).toHaveTextContent("3% worn");
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  it("says when BitLocker was encrypting or decrypting the drive during the test", () => {
    const decrypting = { protection: "suspended", conversion: "decrypting", percent_encrypted: 36 };
    render(<DiskTest test={{ ...nvme, bitlocker_start: decrypting, bitlocker_end: null }} />);
    expect(screen.getByText(/BitLocker was decrypting C: \(36% still encrypted\)/)).toBeInTheDocument();
    const encrypting = { conversion: "encrypting", percent_encrypted: 40 };
    expect(bitLockerBusyText({ ...nvme, bitlocker_end: encrypting })).toBe("encrypting C: (40% done)");
    const done = { conversion: "encrypted", percent_encrypted: 100 };
    expect(bitLockerBusyText({ ...nvme, bitlocker_start: done })).toBeNull();
    expect(bitLockerBusyText({ ...nvme, bitlocker_start: { conversion: "decrypting" } })).toBe("decrypting C:");
    expect(bitLockerBusyText(nvme)).toBeNull();
  });

  it("says when blocks read back wrong or the drive refused a request", () => {
    render(
      <DiskTest
        test={{ ...nvme, verify_errors: 2, io_error: { test: "seq_read", code: 23, message: "Data error (CRC)" } }}
      />,
    );
    const alerts = screen.getAllByRole("alert");
    expect(alerts[0]).toHaveTextContent("2 block(s) read back with the wrong data.");
    expect(alerts[1]).toHaveTextContent("Data error (CRC)");
  });

  it("does not blame the drive for an error that was not the drive's", () => {
    render(
      <DiskTest
        test={{
          ...nvme,
          stop_reason: "error",
          io_error: { test: "prepare", code: 5, message: "Could not create the test folder: Access is denied." },
        }}
      />,
    );
    const alert = screen.getByRole("alert");
    expect(alert).toHaveTextContent("The test stopped on an error: Could not create the test folder");
    expect(alert).not.toHaveTextContent("The drive refused");
  });

  it("copes with a test where nothing finished", () => {
    render(<DiskTest test={{ drive_letter: "D", results: {} }} />);
    expect(screen.getByText("No speed test finished.")).toBeInTheDocument();
    expect(screen.getByText("D:")).toBeInTheDocument();
  });
});

describe("disk test text", () => {
  it("gives latencies enough digits", () => {
    expect(msText(0.0642)).toMatch(/^0[.,]064$/);
    expect(msText(8.214)).toMatch(/^8[.,]21$/);
    expect(msText(42.06)).toMatch(/^42[.,]1$/);
    expect(msText(null)).toBe("-");
    expect(msText(Number.NaN)).toBe("-");
  });

  it("leaves out an unknown media type", () => {
    expect(driveText({ drive_letter: "E", media_type: "Unspecified", bus_type: "USB" })).toBe("E:, USB");
  });
});
