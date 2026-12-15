import { describe, expect, it } from "vitest";

import { installSentence } from "./collectorText";

describe("installSentence", () => {
  it("offers the temperature driver only when the zip has it", () => {
    expect(installSentence({ available: true, includes_temperature_tools: true })).toContain("temporary temperature driver");
  });
  it("says it installs nothing when the zip has no temperature tools", () => {
    const text = installSentence({ available: true, includes_temperature_tools: false });
    expect(text).toContain("installs nothing");
    expect(text).toContain("LibreHardwareMonitor");
    expect(text).not.toContain("driver");
  });
  it("says nothing until the server has answered, or when there is no zip", () => {
    expect(installSentence(undefined)).toBeNull();
    expect(installSentence({ available: false, includes_temperature_tools: false })).toBeNull();
  });
});
