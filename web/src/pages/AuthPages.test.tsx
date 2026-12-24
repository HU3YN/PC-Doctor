import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

import { SetupPage } from "./AuthPages";

afterEach(() => vi.unstubAllGlobals());

function renderSetup(codeNeeded: boolean, path = "/") {
  const calls: { url: string; body: unknown }[] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init?: RequestInit) => {
      if (url.startsWith("/api/auth/status"))
        return new Response(
          JSON.stringify({ setup_needed: true, setup_code_needed: codeNeeded, signed_in: false, username: null, role: null }),
          { status: 200 },
        );
      if (url.startsWith("/api/auth/setup")) {
        calls.push({ url, body: JSON.parse(String(init?.body)) });
        return new Response(JSON.stringify({ signed_in: true, username: "shop", role: "master" }), { status: 200 });
      }
      return new Response(JSON.stringify({ detail: "Not found." }), { status: 404 });
    }),
  );
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[path]}>
        <SetupPage />
      </MemoryRouter>
    </QueryClientProvider>,
  );
  return calls;
}

describe("SetupPage", () => {
  it("asks only for a name and a password on this same PC", async () => {
    const calls = renderSetup(false);
    const user = userEvent.setup();
    const name = await screen.findByLabelText(/Your name/);
    await vi.waitFor(() => expect(screen.queryByLabelText(/Setup code/)).not.toBeInTheDocument());
    await user.type(name, "shop");
    await user.type(screen.getByLabelText(/^Password/), "correct horse battery");
    await user.click(screen.getByRole("button", { name: "Get started" }));
    await vi.waitFor(() => expect(calls).toHaveLength(1));
    expect(calls[0]?.body).toEqual({ username: "shop", password: "correct horse battery", setup_code: "" });
  });

  it("asks for the setup code from another computer", async () => {
    renderSetup(true);
    expect(await screen.findByLabelText(/Setup code/)).toBeInTheDocument();
    expect(screen.getByText(/setup-code\.txt/)).toBeInTheDocument();
  });

  it("says a diagnosis started by the PC Doctor window already runs", async () => {
    renderSetup(false, "/bench?diagnosing=1");
    expect(await screen.findByText(/already diagnosing this PC/)).toBeInTheDocument();
    expect(screen.getByRole("status")).toHaveTextContent(/Make your account below to watch it in the Test center/);
  });

  it("says nothing about a diagnosis otherwise", async () => {
    renderSetup(false, "/bench");
    await screen.findByLabelText(/Your name/);
    expect(screen.queryByText(/already diagnosing/)).not.toBeInTheDocument();
  });

  it("can show the password, so a typo is seen without a second box", async () => {
    renderSetup(false);
    const user = userEvent.setup();
    const password = await screen.findByLabelText(/^Password/);
    expect(password).toHaveAttribute("type", "password");
    await user.click(screen.getByLabelText("Show the password"));
    expect(password).toHaveAttribute("type", "text");
  });
});
