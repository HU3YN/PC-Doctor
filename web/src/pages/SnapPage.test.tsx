import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { SnapPage } from "./SnapPage";

afterEach(() => vi.unstubAllGlobals());

describe("SnapPage", () => {
  it("says which photos arrived when a later one fails", async () => {
    let sends = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (_url: string, init?: RequestInit) => {
        if (init?.method !== "POST") return new Response(JSON.stringify({ label: "bench 2" }), { status: 200 });
        sends += 1;
        if (sends === 1) return new Response(JSON.stringify({ id: "p1" }), { status: 201 });
        return new Response(JSON.stringify({ detail: "The photo is too large." }), { status: 413 });
      }),
    );
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    const { container } = render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={["/snap/t1"]}>
          <Routes>
            <Route path="/snap/:token" element={<SnapPage />} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );
    await screen.findByText("Send a photo to PC Doctor");
    const input = container.querySelector("input[type=file]") as HTMLInputElement;
    fireEvent.change(input, { target: { files: [new File(["a"], "a.jpg"), new File(["b"], "b.jpg")] } });
    expect(await screen.findByText("The photo is too large.")).toBeInTheDocument();
    expect(screen.getByText(/1 photo sent/)).toBeInTheDocument();
  });
});
