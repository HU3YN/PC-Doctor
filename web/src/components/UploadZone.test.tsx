import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { myChecks } from "../myChecks";
import { UploadZone } from "./UploadZone";

afterEach(() => {
  vi.unstubAllGlobals();
  window.localStorage.clear();
});

describe("UploadZone", () => {
  it("keeps the files stored before one that fails", async () => {
    // Two files dropped at once, the second one refused: the first is stored
    // on the server, so the runs list must refresh and a guest must keep its link.
    let posts = 0;
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => {
        posts += 1;
        if (posts === 1) {
          return new Response(
            JSON.stringify({
              run: { id: "r1", created_at: "2026-12-16T10:00:00Z", captured_at: null },
              duplicate: false,
              share_key: "key-1",
            }),
            { status: 201 },
          );
        }
        return new Response(JSON.stringify({ detail: "This is not a PC Doctor run." }), { status: 400 });
      }),
    );
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    const invalidate = vi.spyOn(client, "invalidateQueries");
    const { container } = render(
      <QueryClientProvider client={client}>
        <MemoryRouter>
          <UploadZone />
        </MemoryRouter>
      </QueryClientProvider>,
    );
    const input = container.querySelector("input[type=file]") as HTMLInputElement;
    fireEvent.change(input, {
      target: { files: [new File(["a"], "good.zip"), new File(["b"], "bad.zip")] },
    });
    expect(await screen.findByText("This is not a PC Doctor run.")).toBeInTheDocument();
    await waitFor(() => expect(invalidate).toHaveBeenCalledWith({ queryKey: ["runs"] }));
    expect(myChecks().map((check) => check.key)).toEqual(["key-1"]);
  });
});
