import { afterEach, describe, expect, it, vi } from "vitest";
import { api, part } from "./api";

describe("API paths", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("keeps an id from the address inside one path segment", async () => {
    // An id like "../demo" must not reach another API route (audit, 2026-12-10).
    expect(part("../demo")).toBe("..%2Fdemo");
    expect(part("a?b#c")).toBe("a%3Fb%23c");
    const seen: string[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (url: string) => {
        seen.push(url);
        return new Response("{}", { status: 200, headers: { "Content-Type": "application/json" } });
      }),
    );
    await api.run("../../api/demo");
    await api.deleteRun("x/../y");
    expect(seen).toEqual(["/api/runs/..%2F..%2Fapi%2Fdemo", "/api/runs/x%2F..%2Fy"]);
  });
});
