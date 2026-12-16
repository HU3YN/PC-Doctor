import { fireEvent, render, screen, within } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { StartupFacts } from "../api";
import { sortRows, sourceLabel, StartupPrograms, stateLabel } from "./StartupPrograms";

const startup: StartupFacts = {
  error: null,
  items_total: 4,
  truncated: false,
  items: [
    { name: "SecurityHealth", source: "run", scope: "machine", enabled: true, file: "SecurityHealthSystray.exe", folder: "windows", publisher: "Microsoft Corporation", microsoft: true, look: [] },
    { name: "Steam", source: "run", scope: "user", enabled: false, file: "steam.exe", folder: "program_files", publisher: "Valve", signature: "valid", look: ["Often not needed at start-up: a game store"] },
    { name: "Helper", source: "run", scope: "user", enabled: true, file: "setup_helper.exe", folder: "temp", signature: "none", look: ["Starts from a Temp folder, where installed programs do not live", "Not signed by its publisher"] },
    { name: "Contoso Service", source: "service", scope: "machine", enabled: true, file: "contososvc.exe", folder: "program_files", publisher: "Contoso", signature: "valid", look: [] },
  ],
  processes: {
    sample_seconds: 1,
    logical_processors: 8,
    process_count: 150,
    top: [
      { name: "chrome", instances: 22, cpu_pct: 3.5, memory_mb: 2100 },
      { name: "Updater", instances: 1, cpu_pct: 12, memory_mb: 40 },
      { name: "protected", instances: 1, cpu_pct: null, memory_mb: 900 },
    ],
  },
};

function bodyRows(table: HTMLElement): HTMLTableRowElement[] {
  return within(table).getAllByRole("row").slice(1) as HTMLTableRowElement[];
}

describe("StartupPrograms", () => {
  it("lists what starts with Windows, worth-a-look first, and hides Windows' own by default", () => {
    render(<StartupPrograms startup={startup} />);
    expect(screen.getByRole("heading", { name: "Startup programs" })).toBeInTheDocument();
    expect(screen.getByText(/2 of 3 on at sign-in, 1 service from other publishers, 2 worth a look/)).toBeInTheDocument();
    const table = screen.getAllByRole("table")[0]!;
    const rows = bodyRows(table);
    expect(rows).toHaveLength(3);
    expect(rows[0]).toHaveTextContent("Helper");
    expect(rows[0]).toHaveTextContent("Worth a look: Starts from a Temp folder");
    expect(rows[0]).toHaveTextContent("not signed");
    expect(screen.queryByText("SecurityHealth")).not.toBeInTheDocument();
    fireEvent.click(screen.getByLabelText(/Show Windows and Microsoft \(1\)/));
    expect(screen.getByText("SecurityHealth")).toBeInTheDocument();
    fireEvent.click(screen.getByLabelText(/Only those worth a look/));
    expect(bodyRows(table)).toHaveLength(2);
  });

  it("sorts by a column header and says how", () => {
    render(<StartupPrograms startup={startup} />);
    const table = screen.getAllByRole("table")[0]!;
    const header = within(table).getByRole("button", { name: /Program/ });
    fireEvent.click(header);
    expect(header.closest("th")).toHaveAttribute("aria-sort", "ascending");
    expect(bodyRows(table).map((row) => row.querySelector("b")?.textContent)).toEqual(["Contoso Service", "Helper", "Steam"]);
    fireEvent.click(header);
    expect(header.closest("th")).toHaveAttribute("aria-sort", "descending");
    expect(bodyRows(table)[0]).toHaveTextContent("Steam");
  });

  it("shows the busiest programs, busiest first, sortable by memory", () => {
    render(<StartupPrograms startup={startup} />);
    const table = screen.getAllByRole("table")[1]!;
    expect(bodyRows(table).map((row) => row.cells[0]?.textContent)).toEqual(["Updater", "chrome", "protected"]);
    expect(within(table).getByText("2,100 MB")).toBeInTheDocument();
    fireEvent.click(within(table).getByRole("button", { name: /Memory/ }));
    expect(bodyRows(table).map((row) => row.cells[0]?.textContent)).toEqual(["chrome", "protected", "Updater"]);
    expect(screen.getByText(/8 threads/)).toBeInTheDocument();
  });

  it("renders nothing for runs without a startup reading", () => {
    expect(render(<StartupPrograms startup={undefined} />).container).toBeEmptyDOMElement();
    expect(render(<StartupPrograms startup={{ items: [], processes: null }} />).container).toBeEmptyDOMElement();
  });

  it("labels sources and states in plain words", () => {
    expect(sourceLabel({ source: "task", scope: "machine" })).toBe("Scheduled task (all users)");
    expect(sourceLabel({ source: "service" })).toBe("Service");
    expect(sourceLabel({ source: "weird" })).toBe("Other");
    expect(stateLabel({ source: "run", enabled: null })).toBe("On");
    expect(stateLabel({ source: "run", enabled: false })).toBe("Off");
  });

  it("puts empty values last whichever way it sorts", () => {
    const rows = [{ v: 2 }, { v: null }, { v: 10 }];
    expect(sortRows(rows, (r) => r.v, "asc").map((r) => r.v)).toEqual([2, 10, null]);
    expect(sortRows(rows, (r) => r.v, "desc").map((r) => r.v)).toEqual([10, 2, null]);
  });
});
