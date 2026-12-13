import { describe, expect, it } from "vitest";

import { sendsBack } from "./sendsBack";

describe("sendsBack", () => {
  it("is false where the address only works on this PC", () => {
    for (const host of ["localhost", "127.0.0.1", "127.1.2.3", "[::1]", "pc.localhost"]) expect(sendsBack(host)).toBe(false);
  });
  it("is true for a network address", () => {
    for (const host of ["192.168.1.20", "pcdoctor.example.org", "[fe80::1]"]) expect(sendsBack(host)).toBe(true);
  });
});
