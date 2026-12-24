// Verdicts as GET /api/runs/{id}/verdict returns them, for the tests and
// the screenshots: a desktop whose drive logged errors but passed the disk
// test, a laptop with an old Wi-Fi driver, a PC with a failing drive and a
// PC with nothing wrong.

import type { PartVerdict, VerdictResponse } from "./health";

function part(extra: Partial<PartVerdict> & Pick<PartVerdict, "part" | "label" | "action">): PartVerdict {
  return { confidence: "high", why: "", steps: [], finding_codes: [], run_ids: ["run-check"], tested_by: ["check"], ...extra };
}

const RUNS = [
  { id: "run-check", mode: "quick", started_at: "2026-12-24T09:02:00Z", label: "Check this PC" },
  { id: "run-disk", mode: "quick", started_at: "2026-12-24T09:06:00Z", label: "Disk test (C:, 1 GB)" },
  { id: "run-cpu", mode: "quick", started_at: "2026-12-24T09:09:00Z", label: "CPU load test (5 minutes)" },
];

const WORKING = (tested: string[] = ["check"]) => [
  part({ part: "windows", label: "Windows 11 Pro 24H2", action: "ok", why: "Up to date, no crashes in the last 30 days.", tested_by: tested }),
  part({ part: "startup_software", label: "Startup programs", action: "ok", why: "9 programs start with Windows; none slow it down.", tested_by: tested }),
];

export const DESKTOP_CONFLICT: VerdictResponse = {
  runs: RUNS,
  verdict: {
    headline: "1 part needs a closer look: drive C:",
    summary:
      "Windows logged 4 disk errors on drive C:, but the disk test passed. Check the cable and the connection before buying a new drive.",
    worst_action: "repair",
    counts: { replace: 0, repair: 1, update: 1, settings: 1, ok: 4, not_tested: 2 },
    parts: [
      part({
        part: "storage:C",
        label: "Drive C: Samsung SSD 970 EVO Plus 2TB",
        action: "repair",
        confidence: "low",
        why: "Windows logged 4 disk errors (event 7 and 153) in the last week, but the disk test read and wrote 1 GB with no errors. The two disagree, so the drive may be fine.",
        steps: [
          "Back up anything you cannot lose.",
          "Reseat the drive in its slot, or replace the SATA cable.",
          "Run the disk test again with 4 GB.",
        ],
        finding_codes: ["storage.disk_errors"],
        run_ids: ["run-check", "run-disk"],
        tested_by: ["check", "disk_test"],
      }),
      part({
        part: "motherboard_bios",
        label: "ASUS ROG STRIX B550-F GAMING, BIOS 2803",
        action: "update",
        confidence: "medium",
        why: "The BIOS is from 2021; newer versions fix memory and drive stability problems on this board.",
        steps: ["Download the latest BIOS from ASUS for this board.", "Install it with EZ Flash from a USB stick."],
        finding_codes: ["firmware.bios_old"],
      }),
      part({
        part: "memory",
        label: "Memory: 32 GB (2 x 16 GB) DDR4",
        action: "settings",
        confidence: "high",
        why: "The memory runs at 2133 MT/s; it is rated for 3600 MT/s. XMP (DOCP) is off in the BIOS.",
        steps: ["Turn on DOCP in the BIOS (AI Tweaker page).", "Run the memory test after the change."],
        finding_codes: ["memory.xmp_off"],
      }),
      part({ part: "cpu", label: "AMD Ryzen 7 5800X", action: "ok", why: "5 minutes at full load: no calculation errors, peak 78 °C.", run_ids: ["run-cpu"], tested_by: ["cpu_test"] }),
      part({ part: "cooling", label: "CPU cooling", action: "ok", why: "Peak 78 °C under full load, well below the 90 °C limit.", run_ids: ["run-cpu"], tested_by: ["cpu_test"] }),
      ...WORKING(),
      part({ part: "network_adapter", label: "Intel I225-V Ethernet", action: "not_tested", why: "No network test has run on this PC.", tested_by: [] }),
      part({ part: "gpu", label: "NVIDIA GeForce RTX 3070", action: "not_tested", why: "The graphics card has not been put under load.", tested_by: [] }),
    ],
  },
};

export const LAPTOP_WIFI: VerdictResponse = {
  runs: [RUNS[0]!],
  verdict: {
    headline: "Nothing to replace: 1 driver needs an update",
    summary: "The Wi-Fi drops are most likely the 2019 Wi-Fi driver. Update it from the laptop maker's site.",
    worst_action: "update",
    counts: { update: 1, ok: 3, not_tested: 3 },
    parts: [
      part({
        part: "drivers",
        label: "Wi-Fi driver: Intel Wi-Fi 6 AX201 (21.40.5, 2019)",
        action: "update",
        confidence: "high",
        why: "The Wi-Fi driver is from 2019, and Windows logged the adapter resetting 14 times this week.",
        steps: ["Download the latest Wi-Fi driver from the laptop maker's support page.", "Restart, then use the Wi-Fi for a day."],
        finding_codes: ["drivers.wifi_old"],
      }),
      part({ part: "battery", label: "Battery: 52 Wh (88% of new)", action: "ok", why: "Holds 88% of its design capacity.", tested_by: ["battery"] }),
      ...WORKING(),
      part({ part: "storage:C", label: "Drive C: SK hynix PC711 512GB", action: "not_tested", why: "The drive reports healthy, but no disk test has run.", tested_by: [] }),
      part({ part: "memory", label: "Memory: 16 GB LPDDR4X", action: "not_tested", why: "No memory test has run.", tested_by: [] }),
      part({ part: "network_adapter", label: "Intel Wi-Fi 6 AX201", action: "not_tested", why: "No network test has run.", tested_by: [] }),
    ],
  },
};

export const FAILING_DRIVE: VerdictResponse = {
  runs: RUNS.slice(0, 2),
  verdict: {
    headline: "1 part likely needs replacing: drive D:",
    summary: "Drive D: is failing its own health check and has unreadable sectors. Copy what you need from it now, then replace it.",
    worst_action: "replace",
    counts: { replace: 1, ok: 3, not_tested: 1 },
    parts: [
      part({
        part: "storage:D",
        label: "Drive D: WDC WD20EZRZ 2TB (hard drive)",
        action: "replace",
        confidence: "high",
        why: "The drive's SMART status is failing: 312 reallocated and 48 pending sectors. Every day it runs, more data can be lost.",
        steps: [
          "Copy everything you need from drive D: to another drive now.",
          "Replace the drive. A 2 TB SSD or hard drive of the same size fits.",
          "Do not run long tests on it before the copy is done.",
        ],
        finding_codes: ["storage.smart_failing", "storage.pending_sectors"],
        run_ids: ["run-check"],
      }),
      part({ part: "storage:C", label: "Drive C: Crucial MX500 500GB", action: "ok", why: "Disk test: 1 GB read and written, no errors.", run_ids: ["run-disk"], tested_by: ["check", "disk_test"] }),
      ...WORKING(),
      part({ part: "memory", label: "Memory: 16 GB DDR4", action: "not_tested", why: "No memory test has run.", tested_by: [] }),
    ],
  },
};

export const ALL_GOOD: VerdictResponse = {
  runs: RUNS,
  verdict: {
    headline: "Nothing wrong found",
    summary: "Every part that was tested works. Nothing needs replacing or repairing.",
    worst_action: "ok",
    counts: { ok: 6 },
    parts: [
      part({ part: "storage:C", label: "Drive C: Samsung SSD 980 1TB", action: "ok", why: "Disk test: no errors; the drive reports 2% wear.", tested_by: ["check", "disk_test"] }),
      part({ part: "memory", label: "Memory: 32 GB DDR5", action: "ok", why: "Memory test: 3 passes, no errors.", tested_by: ["memory_test"] }),
      part({ part: "cpu", label: "Intel Core i5-13600K", action: "ok", why: "5 minutes at full load: no calculation errors.", tested_by: ["cpu_test"] }),
      part({ part: "cooling", label: "CPU cooling", action: "ok", why: "Peak 81 °C under full load.", tested_by: ["cpu_test"] }),
      part({ part: "network_adapter", label: "Realtek 2.5GbE", action: "ok", why: "2 minutes of pings: no loss, steady times.", tested_by: ["network_test"] }),
      ...WORKING(),
    ],
  },
};
