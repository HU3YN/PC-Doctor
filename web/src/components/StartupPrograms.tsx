import { useMemo, useState } from "react";

import type { StartupFacts, StartupItem, StartupProcess } from "../api";
import { formatNumber } from "../format";
import { TableWrap } from "./Bits";

const SOURCE_NAMES: Record<string, string> = {
  run: "Run key",
  run_once: "RunOnce key",
  startup_folder: "Startup folder",
  task: "Scheduled task",
  service: "Service",
};

/** Where an item starts from, in plain words. */
export function sourceLabel(item: StartupItem): string {
  const base = SOURCE_NAMES[item.source ?? ""] ?? "Other";
  if (item.source === "service") return base;
  return item.scope === "user" ? `${base} (this user)` : item.scope === "machine" ? `${base} (all users)` : base;
}

/** On, off or not known. */
export function stateLabel(item: StartupItem): string {
  if (item.source === "service") return "Running";
  if (item.enabled === false) return "Off";
  return "On";
}

function signatureLabel(item: StartupItem): string {
  if (item.signature === "valid") return "signed";
  if (item.signature === "none") return "not signed";
  if (item.signature === "invalid") return "signature does not check out";
  return "";
}

type Direction = "asc" | "desc";
type Sort<K extends string> = { key: K; dir: Direction };

/** Sort rows by a key; empty values always go last. */
export function sortRows<T>(rows: T[], value: (row: T) => string | number | null | undefined, dir: Direction): T[] {
  const sign = dir === "asc" ? 1 : -1;
  return rows
    .map((row, index) => ({ row, index, v: value(row) }))
    .sort((a, b) => {
      const empty = (v: unknown) => v === null || v === undefined || v === "";
      if (empty(a.v) || empty(b.v)) return empty(a.v) === empty(b.v) ? a.index - b.index : empty(a.v) ? 1 : -1;
      const order =
        typeof a.v === "number" && typeof b.v === "number"
          ? a.v - b.v
          : String(a.v).localeCompare(String(b.v), undefined, { sensitivity: "base", numeric: true });
      return order === 0 ? a.index - b.index : order * sign;
    })
    .map((entry) => entry.row);
}

function SortHeader<K extends string>({
  label,
  column,
  sort,
  setSort,
  numeric,
  firstDir = "asc",
}: {
  label: string;
  column: K;
  sort: Sort<K>;
  setSort: (sort: Sort<K>) => void;
  numeric?: boolean;
  firstDir?: Direction;
}) {
  const active = sort.key === column;
  const next: Direction = active ? (sort.dir === "asc" ? "desc" : "asc") : firstDir;
  return (
    <th className={numeric ? "num" : undefined} aria-sort={active ? (sort.dir === "asc" ? "ascending" : "descending") : "none"}>
      <button type="button" className="sort-button" onClick={() => setSort({ key: column, dir: next })}>
        {label}
        <span aria-hidden="true" className="sort-mark">
          {active ? (sort.dir === "asc" ? " \u25B2" : " \u25BC") : ""}
        </span>
      </button>
    </th>
  );
}

type ItemKey = "name" | "source" | "state" | "publisher" | "look";
type ProcessKey = "name" | "instances" | "cpu" | "memory";

function itemValue(item: StartupItem, key: ItemKey): string | number | null | undefined {
  switch (key) {
    case "name":
      return item.name || item.file;
    case "source":
      return sourceLabel(item);
    case "state":
      return stateLabel(item);
    case "publisher":
      return item.publisher;
    case "look":
      // Most reasons first when sorted high to low.
      return item.look?.length ?? 0;
  }
}

function processValue(process: StartupProcess, key: ProcessKey): string | number | null | undefined {
  switch (key) {
    case "name":
      return process.name;
    case "instances":
      return process.instances;
    case "cpu":
      return process.cpu_pct;
    case "memory":
      return process.memory_mb;
  }
}

/** Startup programs and the busiest programs at the time of the check, on
 *  the run page. Renders nothing for runs without them. */
export function StartupPrograms({ startup }: { startup?: StartupFacts | null }) {
  const [itemSort, setItemSort] = useState<Sort<ItemKey>>({ key: "look", dir: "desc" });
  const [processSort, setProcessSort] = useState<Sort<ProcessKey>>({ key: "cpu", dir: "desc" });
  const [onlyLook, setOnlyLook] = useState(false);
  const [showMicrosoft, setShowMicrosoft] = useState(false);
  const items = useMemo(() => startup?.items ?? [], [startup]);
  const shown = useMemo(() => {
    const filtered = items.filter(
      (item) =>
        (!onlyLook || (item.look?.length ?? 0) > 0) &&
        (showMicrosoft || (item.look?.length ?? 0) > 0 || !(item.microsoft || item.folder === "windows")),
    );
    return sortRows(filtered, (item) => itemValue(item, itemSort.key), itemSort.dir);
  }, [items, onlyLook, showMicrosoft, itemSort]);
  const processes = useMemo(
    () => sortRows(startup?.processes?.top ?? [], (p) => processValue(p, processSort.key), processSort.dir),
    [startup, processSort],
  );
  if (!startup || (items.length === 0 && processes.length === 0)) return null;

  const signIn = items.filter((item) => item.source !== "service");
  const on = signIn.filter((item) => item.enabled !== false).length;
  const services = items.length - signIn.length;
  const worth = items.filter((item) => (item.look?.length ?? 0) > 0).length;
  const hidden = items.filter((item) => (item.look?.length ?? 0) === 0 && (item.microsoft || item.folder === "windows")).length;
  const cpus = startup.processes?.logical_processors;

  return (
    <section className="section" aria-labelledby="startup-programs">
      <div className="section-title">
        <h2 id="startup-programs">Startup programs</h2>
        <span className="muted">
          {on} of {signIn.length} on at sign-in, {services} {services === 1 ? "service" : "services"} from other publishers
          {worth > 0 ? `, ${worth} worth a look` : ""}
        </span>
      </div>
      {items.length > 0 && (
        <>
          <div className="row wrap small startup-filters">
            <label>
              <input type="checkbox" checked={onlyLook} onChange={(event) => setOnlyLook(event.target.checked)} /> Only those worth a look
            </label>
            {hidden > 0 && (
              <label>
                <input type="checkbox" checked={showMicrosoft} onChange={(event) => setShowMicrosoft(event.target.checked)} /> Show
                Windows and Microsoft ({hidden})
              </label>
            )}
          </div>
          <TableWrap label="Startup programs">
            <table className="startup-table">
              <thead>
                <tr>
                  <SortHeader label="Program" column="name" sort={itemSort} setSort={setItemSort} />
                  <SortHeader label="Starts from" column="source" sort={itemSort} setSort={setItemSort} />
                  <SortHeader label="State" column="state" sort={itemSort} setSort={setItemSort} />
                  <SortHeader label="Publisher" column="publisher" sort={itemSort} setSort={setItemSort} />
                </tr>
              </thead>
              <tbody>
                {shown.map((item, index) => (
                  <tr key={index}>
                    <td>
                      <b>{item.name || item.file || "(no name)"}</b>
                      {item.file && item.file !== item.name && <div className="muted small">{item.file}</div>}
                      {(item.look ?? []).map((reason) => (
                        <div key={reason} className="small startup-look">
                          Worth a look: {reason}
                        </div>
                      ))}
                    </td>
                    <td>{sourceLabel(item)}</td>
                    <td>{stateLabel(item)}</td>
                    <td>
                      {item.publisher || "-"}
                      {signatureLabel(item) && <div className="muted small">{signatureLabel(item)}</div>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
          {shown.length === 0 && <p className="muted small">Nothing to show with these filters.</p>}
          {startup.truncated && startup.items_total != null && (
            <p className="muted small prose">
              The PC had {formatNumber(startup.items_total)} startup items; the first {items.length} are listed.
            </p>
          )}
          <p className="muted small prose">
            "Worth a look" is not a verdict: it says why an item stands out. To stop one starting with Windows, use Task Manager &gt;
            Startup apps; it stays installed.
          </p>
        </>
      )}
      {processes.length > 0 && (
        <>
          <h3 className="startup-subhead">Busiest programs at the time of the check</h3>
          <TableWrap label="Busiest programs">
            <table>
              <thead>
                <tr>
                  <SortHeader label="Program" column="name" sort={processSort} setSort={setProcessSort} />
                  <SortHeader label="Copies" column="instances" sort={processSort} setSort={setProcessSort} numeric firstDir="desc" />
                  <SortHeader label="CPU" column="cpu" sort={processSort} setSort={setProcessSort} numeric firstDir="desc" />
                  <SortHeader label="Memory" column="memory" sort={processSort} setSort={setProcessSort} numeric firstDir="desc" />
                </tr>
              </thead>
              <tbody>
                {processes.map((process, index) => (
                  <tr key={index}>
                    <td>{process.name}</td>
                    <td className="num">{formatNumber(process.instances)}</td>
                    <td className="num">{process.cpu_pct == null ? "-" : `${formatNumber(process.cpu_pct)}%`}</td>
                    <td className="num">{formatNumber(process.memory_mb, "MB")}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
          <p className="muted small prose">
            CPU is the share of the whole processor{cpus ? ` (${cpus} threads)` : ""} over about one second while PC Doctor was
            reading the PC, so PC Doctor's own work can show up too. Memory is what each program holds, all copies added up.
          </p>
        </>
      )}
    </section>
  );
}
