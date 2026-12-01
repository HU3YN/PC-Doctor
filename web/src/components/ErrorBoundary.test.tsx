import { render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { ErrorBoundary } from "./ErrorBoundary";

function Throws({ message }: { message: string }): never {
  throw new Error(message);
}

describe("ErrorBoundary", () => {
  beforeEach(() => {
    // React and the boundary both log the caught error; keep the output clean.
    vi.spyOn(console, "error").mockImplementation(() => {});
  });
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it("asks for a reload when a page's file is gone after an update", () => {
    render(
      <ErrorBoundary>
        <Throws message="Failed to fetch dynamically imported module: /assets/RunPage-abc123.js" />
      </ErrorBoundary>,
    );
    expect(screen.getByText(/PC Doctor was probably updated while it was open/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Reload" })).toBeInTheDocument();
    expect(screen.queryByText("Something went wrong showing this page.")).not.toBeInTheDocument();
    expect(console.error).toHaveBeenCalled();
  });

  it("shows the error for any other failure", () => {
    render(
      <ErrorBoundary>
        <Throws message="cannot read properties of undefined" />
      </ErrorBoundary>,
    );
    expect(screen.getByText("Something went wrong showing this page.")).toBeInTheDocument();
    expect(screen.getByText("cannot read properties of undefined")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Reload" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Back to the runs list" })).toHaveAttribute("href", "/");
  });

  it("renders its children when nothing fails", () => {
    render(
      <ErrorBoundary>
        <p>All good</p>
      </ErrorBoundary>,
    );
    expect(screen.getByText("All good")).toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });
});
