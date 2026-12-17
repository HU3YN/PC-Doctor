import { render, screen } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { SafetyFacts } from "../api";
import {
  activationRow,
  BeforeYouStart,
  encryptionRow,
  firmwareRow,
  restoreRow,
  safetyRows,
  spaceRow,
  tpmRow,
} from "./BeforeYouStart";

const GB = 1024 ** 3;

const laptop: SafetyFacts = {
  elevated: true,
  bitlocker: {
    source: "wmi",
    drives: [
      { drive: "C:", system: true, encrypted: true, protection: "on", conversion: "encrypted" },
      { drive: "D:", system: false, encrypted: false, protection: "off", conversion: "decrypted" },
    ],
  },
  tpm: { present: true, ready: true, version: "2.0" },
  firmware: "uefi",
  secure_boot: true,
  activation: { status: "licensed", grace_days: null, edition: "Core" },
  system_restore: { enabled: true, points_read: true, restore_points: 3, newest_age_days: 6.2 },
  system_drive: { drive: "C:", free_bytes: 120 * GB, size_bytes: 476 * GB },
};

describe("BeforeYouStart", () => {
  it("puts the recovery key first when a drive is encrypted, then a row per fact", () => {
    render(<BeforeYouStart safety={laptop} />);
    expect(screen.getByRole("heading", { name: "Before you start" })).toBeInTheDocument();
    expect(screen.getByText("Get the BitLocker recovery key first.")).toBeInTheDocument();
    expect(screen.getByText(/C: is encrypted\. Make sure the customer has the recovery key before a BIOS/)).toBeInTheDocument();
    expect(screen.getByText("BitLocker on for C:")).toBeInTheDocument();
    expect(screen.getByText("TPM 2.0, ready")).toBeInTheDocument();
    expect(screen.getByText("UEFI, Secure Boot on")).toBeInTheDocument();
    expect(screen.getByText("Activated (Windows Home)")).toBeInTheDocument();
    expect(screen.getByText("On, 3 restore points, newest 6 days old")).toBeInTheDocument();
    expect(screen.getByText("120 GB of 476 GB")).toBeInTheDocument();
    expect(screen.queryByText(/without administrator rights/)).not.toBeInTheDocument();
  });

  it("has no key notice when nothing is encrypted, and says when it ran without administrator rights", () => {
    const plain: SafetyFacts = {
      ...laptop,
      elevated: false,
      bitlocker: { source: "shell", drives: [{ drive: "C:", encrypted: false, protection: "off" }] },
    };
    render(<BeforeYouStart safety={plain} />);
    expect(screen.queryByText("Get the BitLocker recovery key first.")).not.toBeInTheDocument();
    expect(screen.getByText("Off on every fixed drive")).toBeInTheDocument();
    expect(screen.getByText(/without administrator rights/)).toBeInTheDocument();
  });

  it("renders nothing for runs without the facts", () => {
    const { container } = render(<BeforeYouStart safety={undefined} />);
    expect(container).toBeEmptyDOMElement();
  });

  it("survives every fact missing", () => {
    render(<BeforeYouStart safety={{}} />);
    expect(screen.getAllByText("Not read")).toHaveLength(5);
  });
});

describe("safety rows", () => {
  it("reads drive encryption, suspended and unknown drives", () => {
    const suspended = encryptionRow({
      bitlocker: {
        drives: [
          { drive: "C:", encrypted: true, protection: "suspended" },
          { drive: "D:", encrypted: true, protection: "on" },
          { drive: "E:", encrypted: null, protection: null },
        ],
      },
    });
    expect(suspended.value).toBe("BitLocker on for C: and D: (suspended on C:; it can come back on by itself); not read for E:");
    expect(suspended.tone).toBe("warn");
    const mixed = encryptionRow({
      bitlocker: { drives: [{ drive: "C:", encrypted: false, protection: "off" }, { drive: "D:", encrypted: null }] },
    });
    expect(mixed.value).toBe("Off on the other drives; not read for D:");
    expect(mixed.tone).toBe("plain");
    expect(encryptionRow({ bitlocker: { drives: [{ drive: "C:" }] } }).value).toBe("Not read for C:");
    expect(encryptionRow({ bitlocker: null }).value).toBe("Not read");
    // A locked data drive whose encryption Windows could not read still needs its key.
    const lockedDrive = encryptionRow({
      bitlocker: { drives: [{ drive: "C:", encrypted: false, protection: "off" }, { drive: "D:", encrypted: null, protection: "locked" }] },
    });
    expect(lockedDrive.value).toBe("BitLocker on for D:");
    expect(lockedDrive.tone).toBe("warn");
    // Encrypted with protection off (decrypting, or a clear key): no key needed.
    expect(encryptionRow({ bitlocker: { drives: [{ drive: "C:", encrypted: true, protection: "off" }] } }).tone).toBe("ok");
  });

  it("reads the TPM and the firmware", () => {
    expect(tpmRow({ tpm: { present: true, ready: null, version: "2.0" } }).value).toBe(
      "TPM 2.0 (readiness needs administrator rights)",
    );
    expect(tpmRow({ tpm: { present: true, ready: false, version: null } })).toEqual({
      label: "TPM",
      value: "Present, not ready",
      tone: "warn",
    });
    expect(tpmRow({ tpm: { present: false } }).value).toMatch(/^None found/);
    expect(tpmRow({ tpm: null }).value).toBe("Not read");
    expect(firmwareRow({ firmware: "legacy", secure_boot: false }).value).toBe("Legacy BIOS (CSM), Secure Boot off");
    expect(firmwareRow({ firmware: null, secure_boot: null }).value).toBe("Not read");
  });

  it("reads activation", () => {
    expect(activationRow({ activation: { status: "notification", edition: "Professional" } })).toEqual({
      label: "Windows activation",
      value: "Not activated (Windows Pro)",
      tone: "warn",
    });
    expect(activationRow({ activation: { status: "grace", grace_days: 29.6 } }).value).toBe("Grace period, about 30 days left");
    // Under a day left is not "about 0 days".
    expect(activationRow({ activation: { status: "grace", grace_days: 0.3 } }).value).toBe(
      "Grace period, less than a day left",
    );
    expect(activationRow({ activation: { status: "non_genuine" } }).value).toBe("Not genuine");
    expect(activationRow({ activation: { status: null, edition: "ServerStandard" } }).value).toBe(
      "Not read (Windows ServerStandard)",
    );
    expect(activationRow({}).value).toBe("Not read");
  });

  it("reads System Restore", () => {
    expect(restoreRow({ system_restore: { enabled: false } }).tone).toBe("warn");
    expect(restoreRow({ system_restore: { enabled: true, points_read: false } }).value).toBe(
      "On (listing restore points needs administrator rights)",
    );
    expect(restoreRow({ system_restore: { enabled: true, points_read: true, restore_points: 0 } }).value).toBe(
      "On, but no restore point",
    );
    const old = restoreRow({ system_restore: { enabled: true, points_read: true, restore_points: 1, newest_age_days: 44.6 } });
    expect(old).toEqual({ label: "System Restore", value: "On, 1 restore point, newest 45 days old", tone: "warn" });
    expect(
      restoreRow({ system_restore: { enabled: true, points_read: true, restore_points: 2, newest_age_days: 0.2 } }).value,
    ).toBe("On, 2 restore points, newest today");
    expect(restoreRow({ system_restore: null }).value).toBe("Not read");
  });

  it("reads free space and flags a nearly full Windows drive", () => {
    expect(spaceRow({ system_drive: { drive: "C:", free_bytes: 8 * GB, size_bytes: 256 * GB } })).toEqual({
      label: "Free space on C:",
      value: "8 GB of 256 GB: little room for updates and restore points",
      tone: "warn",
    });
    expect(spaceRow({ system_drive: { drive: null, free_bytes: 40 * GB, size_bytes: 2000 * GB } })?.tone).toBe("warn");
    expect(spaceRow({ system_drive: { drive: "C:", free_bytes: null } })).toBeNull();
    expect(spaceRow({})).toBeNull();
    expect(safetyRows({}).map((row) => row.label)).toEqual([
      "Drive encryption",
      "TPM",
      "Firmware",
      "Windows activation",
      "System Restore",
    ]);
  });
});
