import { useQuery } from "@tanstack/react-query";
import { useMemo, useState } from "react";

import type { EventLog as EventLogData, LoggedEvent } from "../api";
import { formatDateTime, formatNumber } from "../format";
import { ErrorNotice, Loading, SeverityBadge, TableWrap } from "./Bits";
import "./EventLog.css";

export interface EventFilters {
  level: string;
  log: string;
  provider: string;
  id: number | null;
  text: string;
  /** "YYYY-MM-DD" from a date field, local time; "" for no limit. */
  from: string;
  to: string;
  usedOnly: boolean;
}

export const NO_FILTERS: EventFilters = {
  level: "",
  log: "",
  provider: "",
  id: null,
  text: "",
  from: "",
  to: "",
  usedOnly: false,
};

function dayStart(day: string): number {
  const [y, m, d] = day.split("-").map(Number);
  return new Date(y ?? 1970, (m ?? 1) - 1, d ?? 1).getTime();
}

/** The events that pass every filter, in the order given (newest first). */
export function filterEvents(events: LoggedEvent[], f: EventFilters): LoggedEvent[] {
  const words = f.text.trim().toLowerCase().split(/\s+/).filter(Boolean);
  const from = f.from ? dayStart(f.from) : null;
  const to = f.to ? dayStart(f.to) + 24 * 3600 * 1000 : null;
  return events.filter((event) => {
    if (f.level && event.level !== f.level) return false;
    if (f.log && event.log !== f.log) return false;
    if (f.provider && event.provider !== f.provider) return false;
    if (f.id !== null && event.id !== f.id) return false;
    if (f.usedOnly && event.used_by.length === 0) return false;
    if (from !== null || to !== null) {
      const at = Date.parse(event.time);
      if (Number.isNaN(at)) return false;
      if (from !== null && at < from) return false;
      if (to !== null && at >= to) return false;
    }
    if (words.length > 0) {
      const text = `${event.provider} ${event.id ?? ""} ${event.message} ${event.meaning ?? ""}`.toLowerCase();
      if (!words.every((word) => text.includes(word))) return false;
    }
    return true;
  });
}

export interface EventGroup {
  provider: string;
  id: number | null;
  count: number;
  level: string;
  meaning: string | null;
  used: boolean;
  last: string;
}

/** How often each source and id appear, most frequent first. */
export function groupEvents(events: LoggedEvent[]): EventGroup[] {
  const groups = new Map<string, EventGroup>();
  for (const event of events) {
    const key = `${event.provider}\u0000${event.id}`;
    const group = groups.get(key);
    if (group) {
      group.count += 1;
      group.used = group.used || event.used_by.length > 0;
      if (event.time > group.last) group.last = event.time;
    } else {
      groups.set(key, {
        provider: event.provider,
        id: event.id,
        count: 1,
        level: event.level,
        meaning: event.meaning,
        used: event.used_by.length > 0,
        last: event.time,
      });
    }
  }
  return [...groups.values()].sort((a, b) => b.count - a.count || b.last.localeCompare(a.last));
}

const LEVELS = ["Critical", "Error", "Warning", "Information"];

function LevelBadge({ level }: { level: string }) {
  const tone = level === "Warning" ? "warning" : level === "Information" ? "info" : "critical";
  return <SeverityBadge level={tone} word={level || "Unknown"} />;
}

const PAGE = 100;

function EventList({
  events,
  findingTitles,
}: {
  events: LoggedEvent[];
  findingTitles: Record<string, string>;
}) {
  const [shown, setShown] = useState(PAGE);
  if (events.length === 0) return <p className="muted">No events match these filters.</p>;
  return (
    <>
      <ol className="event-list" aria-label="Events, newest first">
        {events.slice(0, shown).map((event, index) => (
          <li key={`${event.time}-${event.provider}-${event.id}-${index}`} className={event.used_by.length ? "used" : ""}>
            <div className="event-head">
              <LevelBadge level={event.level} />
              <span className="event-when">{formatDateTime(event.time) || "time unknown"}</span>
              <span className="chip">{event.log || "log?"}</span>
              <span className="event-source">
                {event.provider || "unknown source"}
                {event.id !== null ? ` ${event.id}` : ""}
              </span>
            </div>
            {event.used_by.length > 0 && (
              <p className="event-used">
                Used in the diagnosis: {event.used_by.map((code) => findingTitles[code] ?? code).join("; ")}
              </p>
            )}
            {event.meaning && <p className="event-meaning">{event.meaning}</p>}
            {event.message && <p className="event-message">{event.message}</p>}
          </li>
        ))}
      </ol>
      {events.length > shown && (
        <button className="btn small" onClick={() => setShown(shown + PAGE)}>
          Show {formatNumber(Math.min(PAGE, events.length - shown))} more of {formatNumber(events.length - shown)}
        </button>
      )}
    </>
  );
}

function Counts({ groups, onPick }: { groups: EventGroup[]; onPick: (group: EventGroup) => void }) {
  const top = groups.slice(0, 15);
  if (top.length === 0) return null;
  return (
    <details>
      <summary>
        Which events repeat ({formatNumber(groups.length)} {groups.length === 1 ? "kind" : "kinds"})
      </summary>
      <TableWrap label="Events by source and id, most frequent first">
        <table>
          <thead>
            <tr>
              <th className="num">Count</th>
              <th>Source, id and what it means</th>
              <th>
                <span className="sr-only">Filter</span>
              </th>
            </tr>
          </thead>
          <tbody>
            {top.map((group) => (
              <tr key={`${group.provider}-${group.id}`}>
                <td className="num">{formatNumber(group.count)}</td>
                <td>
                  <span className="event-source">
                    {group.provider} {group.id ?? ""}
                  </span>
                  {group.used && <span className="chip event-used-chip">used</span>}
                  <span className="event-group-meaning">{group.meaning ?? "Not in PC Doctor's list"}</span>
                </td>
                <td className="num">
                  <button
                    className="btn quiet small"
                    aria-label={`Show only ${group.provider} ${group.id ?? ""}`.trim()}
                    onClick={() => onPick(group)}
                  >
                    Show
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </TableWrap>
      {groups.length > top.length && (
        <p className="muted small">The 15 most frequent of {formatNumber(groups.length)} kinds.</p>
      )}
    </details>
  );
}

export function EventLogBody({
  data,
  findingTitles,
}: {
  data: EventLogData;
  findingTitles: Record<string, string>;
}) {
  const [filters, setFilters] = useState<EventFilters>(NO_FILTERS);
  const events = useMemo(() => data.events ?? [], [data.events]);
  const shown = useMemo(() => filterEvents(events, filters), [events, filters]);
  const groups = useMemo(() => groupEvents(shown), [shown]);
  const logs = useMemo(() => [...new Set(events.map((e) => e.log).filter(Boolean))].sort(), [events]);
  const providers = useMemo(
    () => groupEvents(events).reduce<Map<string, number>>((all, g) => all.set(g.provider, (all.get(g.provider) ?? 0) + g.count), new Map()),
    [events],
  );
  const used = events.filter((e) => e.used_by.length > 0).length;
  const set = (patch: Partial<EventFilters>) => setFilters({ ...filters, ...patch });
  const filtered = JSON.stringify(filters) !== JSON.stringify(NO_FILTERS);

  if (!data.available) {
    return <p className="muted">This run has no saved event list.</p>;
  }
  return (
    <div className="stack-12">
      <p className="muted small prose">
        Every critical, error and warning event from the System, Application and Setup logs
        {data.window_days ? ` of the last ${data.window_days} days` : ""}, newest first, as the collector saved
        them (file paths and names removed). A healthy PC logs plenty of warnings too: look for events that repeat,
        or that line up with when the problem happens.
        {used > 0 ? ` ${formatNumber(used)} of them were used in the diagnosis and are marked.` : ""}
      </p>
      {data.truncated && (
        <p className="muted small">
          There were more: only the newest {formatNumber(events.length)} were kept. The full logs can be saved on
          the PC itself (Save event logs).
        </p>
      )}
      {(data.errors ?? []).map((error) => (
        <p key={error} className="muted small">
          {error}
        </p>
      ))}
      <div className="event-filters" role="group" aria-label="Filter the events">
        <input
          className="search"
          type="search"
          placeholder="Search the messages"
          aria-label="Search the events"
          value={filters.text}
          onChange={(event) => set({ text: event.target.value })}
        />
        <select aria-label="Level" className="w-auto" value={filters.level} onChange={(e) => set({ level: e.target.value })}>
          <option value="">All levels</option>
          {LEVELS.filter((level) => events.some((e) => e.level === level)).map((level) => (
            <option key={level} value={level}>
              {level}
            </option>
          ))}
        </select>
        <select aria-label="Log" className="w-auto" value={filters.log} onChange={(e) => set({ log: e.target.value })}>
          <option value="">All logs</option>
          {logs.map((log) => (
            <option key={log} value={log}>
              {log}
            </option>
          ))}
        </select>
        <select
          aria-label="Source"
          className="w-auto event-source-select"
          value={filters.provider}
          onChange={(e) => set({ provider: e.target.value, id: null })}
        >
          <option value="">All sources</option>
          {[...providers.entries()]
            .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
            .map(([provider, count]) => (
              <option key={provider} value={provider}>
                {provider} ({count})
              </option>
            ))}
        </select>
        <label className="event-date">
          From
          <input type="date" value={filters.from} onChange={(e) => set({ from: e.target.value })} />
        </label>
        <label className="event-date">
          To
          <input type="date" value={filters.to} onChange={(e) => set({ to: e.target.value })} />
        </label>
        {used > 0 && (
          <label className="event-check">
            <input type="checkbox" checked={filters.usedOnly} onChange={(e) => set({ usedOnly: e.target.checked })} />
            Only the ones used in the diagnosis
          </label>
        )}
      </div>
      <p className="muted small" role="status">
        {formatNumber(shown.length)} of {formatNumber(events.length)} events
        {filters.id !== null ? ` (only ${filters.provider} ${filters.id})` : ""}
        {filtered && (
          <>
            {" "}
            <button className="btn quiet small" onClick={() => setFilters(NO_FILTERS)}>
              Clear the filters
            </button>
          </>
        )}
      </p>
      <Counts groups={groups} onPick={(group) => set({ provider: group.provider, id: group.id })} />
      <EventList key={JSON.stringify(filters)} events={shown} findingTitles={findingTitles} />
    </div>
  );
}

/** The run page's "Event log": closed by default, loaded when opened. */
export function EventLog({
  queryKey,
  load,
  findingTitles,
}: {
  queryKey: readonly unknown[];
  load: () => Promise<EventLogData>;
  findingTitles: Record<string, string>;
}) {
  const [open, setOpen] = useState(false);
  const events = useQuery({ queryKey, queryFn: load, enabled: open, staleTime: Infinity });
  return (
    <section className="section" aria-labelledby="event-log">
      <div className="section-title">
        <h2 id="event-log">Event log</h2>
        <span className="muted">every error and warning saved with this check</span>
      </div>
      <details onToggle={(event) => setOpen((event.target as HTMLDetailsElement).open)}>
        <summary>Show the events</summary>
        {events.isLoading && <Loading what="Loading the events" />}
        <ErrorNotice error={events.error} />
        {events.data && <EventLogBody data={events.data} findingTitles={findingTitles} />}
      </details>
    </section>
  );
}
