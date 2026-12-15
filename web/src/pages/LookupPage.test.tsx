import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { LookupPage } from "./LookupPage";

function showAsGuest() {
  const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input);
    let body: unknown = [];
    if (url.includes("/api/auth")) body = { setup_needed: false, signed_in: false, username: null, role: null };
    if (url.includes("/api/meta")) body = { categories: {} };
    return new Response(JSON.stringify(body), { status: 200 });
  });
  vi.stubGlobal("fetch", fetchMock);
  render(
    <QueryClientProvider client={new QueryClient()}>
      <MemoryRouter>
        <LookupPage />
      </MemoryRouter>
    </QueryClientProvider>,
  );
  return fetchMock;
}

describe("LookupPage for a guest", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("says the box is for stop codes", async () => {
    showAsGuest();
    expect(await screen.findByText(/Type the stop code from a blue screen/)).toBeInTheDocument();
    expect(document.body.textContent).not.toMatch(/describe the problem/);
  });

  it("points words that match no stop code to Check a PC and Won't start", async () => {
    const fetchMock = showAsGuest();
    fireEvent.change(screen.getByRole("searchbox"), { target: { value: "my computer keeps freezing" } });
    expect(await screen.findByText(/No stop code matches those words/, {}, { timeout: 2000 })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Check a PC" })).toHaveAttribute("href", "/");
    expect(screen.getByRole("link", { name: "Won't start" })).toHaveAttribute("href", "/wont-start");
    expect(document.body.textContent).not.toMatch(/describe what the PC does instead/);
    // A guest has no work log: the page never asks for one.
    expect(fetchMock.mock.calls.some(([url]) => String(url).includes("/api/worklog"))).toBe(false);
  });

  it("asks to check a mistyped code against the screen", async () => {
    showAsGuest();
    fireEvent.change(screen.getByRole("searchbox"), { target: { value: "0xABCDEF" } });
    expect(await screen.findByText(/Check the code against the screen/, {}, { timeout: 2000 })).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Won't start" })).toBeNull();
  });
});
