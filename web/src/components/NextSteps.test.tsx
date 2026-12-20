import { render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { describe, expect, it } from "vitest";

import type { Finding, RunDetail } from "../api";
import { NextSteps } from "./NextSteps";

const finding = (severity: Finding["severity"]): Finding => ({
  code: `x.${severity}`,
  category: "other",
  severity,
  title: severity,
  summary: "",
  next_checks: [],
  evidence: {},
  error_codes: [],
});

const run = (findings: Finding[]) => ({ id: "r1", findings }) as unknown as RunDetail;

function show(findings: Finding[], view: "master" | "shared" | "mine") {
  render(
    <MemoryRouter>
      <NextSteps run={run(findings)} view={view} shareKey="a/b" />
    </MemoryRouter>,
  );
}

describe("NextSteps", () => {
  it("leads with the fix steps when something is wrong", () => {
    show([finding("critical"), finding("warning"), finding("info")], "master");
    expect(screen.getByRole("link", { name: "Fix it: see the steps" })).toHaveClass("primary");
    expect(screen.getByText(/the 2 problems below/)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Print for the customer" })).toHaveAttribute("href", "/runs/r1/report");
    expect(screen.getByRole("link", { name: "Log this job" })).toHaveAttribute("href", "/worklog/new?run=r1");
  });

  it("offers printing first when nothing needs fixing", () => {
    show([finding("info")], "master");
    expect(screen.queryByRole("link", { name: "Fix it: see the steps" })).not.toBeInTheDocument();
    expect(screen.getByText(/Nothing needs fixing/)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Print for the customer" })).toHaveClass("primary");
  });

  it("gives a private link its own report and check-again steps", () => {
    show([finding("warning")], "shared");
    expect(screen.getByRole("link", { name: "Print this result" })).toHaveAttribute("href", "/r/a%2Fb/report");
    expect(screen.getByRole("link", { name: "Check again after a fix" })).toHaveAttribute("href", "#check-again");
    expect(screen.queryByRole("link", { name: "Log this job" })).not.toBeInTheDocument();
  });

  it("lets a member print their own run", () => {
    show([], "mine");
    expect(screen.getByRole("button", { name: "Print" })).toHaveClass("primary");
  });
});
