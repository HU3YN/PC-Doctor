import { describe, expect, it } from "vitest";

import { onWindows } from "./platform";

describe("onWindows", () => {
  it("knows Windows browsers", () => {
    expect(onWindows("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0 Safari/537.36")).toBe(true);
    expect(onWindows("Mozilla/5.0 (Windows NT 10.0; ARM64) Edge/131.0")).toBe(true);
  });
  it("knows phones and Macs are not", () => {
    expect(onWindows("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148")).toBe(false);
    expect(onWindows("Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 Chrome/131.0 Mobile Safari/537.36")).toBe(false);
    expect(onWindows("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15")).toBe(false);
  });
});
