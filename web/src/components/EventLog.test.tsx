import { fireEvent, render, screen, within } from "@testing-library/react";
import { describe, expect, it } from "vitest";

import type { EventLog as Data, LoggedEvent } from "../api";
import { EventLogBody, NO_FILTERS, filterEvents, groupEvents } from "./EventLog";

function event(extra: Partial<LoggedEvent>): LoggedEvent {
  return {
    time: "2026-12-10T12:00:00Z",
    log: "System",
    provider: "disk",
    id: 7,
    level: "Error",
    message: "The device, \\Device\\Harddisk1\\DR1, has a bad block.",
    meaning: "Disk or file system: a bad block on the disk.",
    used_by: [],
    ...extra,
  };
}

const events: LoggedEvent[] = [
  event({ time: "2026-12-12T08:00:00Z", used_by: ["storage.io_errors"] }),
  event({ time: "2026-12-11T08:00:00Z" }),
  event({
    time: "2026-12-05T08:00:00Z",
    log: "Application",
    provider: "Application Error",
    id: 1000,
    message: "Faulting application name: game.exe",
    meaning: null,
  }),
  event({
    time: "2026-12-01T08:00:00Z",
    provider: "Service Control Manager",
    id: 7000,
    level: "Warning",
    message: "The Example service failed to start.",
    meaning: null,
  }),
];

describe("filterEvents", () => {
  it("filters by level, log, source, id, text and dates", () => {
    expect(filterEvents(events, NO_FILTERS)).toHaveLength(4);
    expect(filterEvents(events, { ...NO_FILTERS, level: "Warning" })).toHaveLength(1);
    expect(filterEvents(events, { ...NO_FILTERS, log: "Application" })[0]?.id).toBe(1000);
    expect(filterEvents(events, { ...NO_FILTERS, provider: "disk", id: 7 })).toHaveLength(2);
    expect(filterEvents(events, { ...NO_FILTERS, text: "GAME faulting" })).toHaveLength(1);
    // The plain meaning is searched too.
    expect(filterEvents(events, { ...NO_FILTERS, text: "bad block" })).toHaveLength(2);
    expect(filterEvents(events, { ...NO_FILTERS, from: "2026-12-05", to: "2026-12-11" })).toHaveLength(2);
    expect(filterEvents(events, { ...NO_FILTERS, usedOnly: true })).toHaveLength(1);
  });
});

describe("groupEvents", () => {
  it("counts each source and id, most frequent first, and marks the used ones", () => {
    const groups = groupEvents(events);
    expect(groups[0]).toMatchObject({ provider: "disk", id: 7, count: 2, used: true, last: "2026-12-12T08:00:00Z" });
    expect(groups).toHaveLength(3);
  });
});

describe("EventLogBody", () => {
  const data: Data = { available: true, window_days: 30, truncated: true, events, errors: ["Could not read the Setup log: access denied"] };

  it("lists the events with their meaning and marks the ones the diagnosis used", () => {
    render(<EventLogBody data={data} findingTitles={{ "storage.io_errors": "Disk errors on Disk 1" }} />);
    expect(screen.getByText("4 of 4 events")).toBeInTheDocument();
    expect(screen.getByText("Used in the diagnosis: Disk errors on Disk 1")).toBeInTheDocument();
    expect(screen.getAllByText("Disk or file system: a bad block on the disk.").length).toBeGreaterThan(0);
    expect(screen.getByText(/only the newest 4 were kept/)).toBeInTheDocument();
    expect(screen.getByText("Could not read the Setup log: access denied")).toBeInTheDocument();
    expect(screen.getByText(/1 of them were used in the diagnosis/)).toBeInTheDocument();
  });

  it("filters from the controls and clears again", () => {
    render(<EventLogBody data={data} findingTitles={{}} />);
    fireEvent.change(screen.getByLabelText("Level"), { target: { value: "Warning" } });
    expect(screen.getByText(/^1 of 4 events/)).toBeInTheDocument();
    const list = screen.getByRole("list", { name: "Events, newest first" });
    expect(within(list).getByText("The Example service failed to start.")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Clear the filters" }));
    expect(screen.getByText("4 of 4 events")).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("Search the events"), { target: { value: "nothing like this" } });
    expect(screen.getByText("No events match these filters.")).toBeInTheDocument();
  });

  it("picks one source and id from the counts", () => {
    render(<EventLogBody data={data} findingTitles={{}} />);
    fireEvent.click(screen.getByRole("button", { name: "Show only disk 7" }));
    expect(screen.getByText(/^2 of 4 events \(only disk 7\)/)).toBeInTheDocument();
  });

  it("says so when the run has no list", () => {
    render(<EventLogBody data={{ available: false }} findingTitles={{}} />);
    expect(screen.getByText("This run has no saved event list.")).toBeInTheDocument();
  });
});
