// "All sensors": every reading the PC sends in its sensor tree, grouped by
// chip, with the lowest, highest and average this session (worked out by
// the server). A filter box, a type filter, collapsible groups and a
// plain-text copy for a ticket or report.
import { memo, useId, useMemo, useState } from "react";

import type { LiveTree } from "../api";
import { TREE_GROUPS, filterTree, sensorNumber, treeText } from "../monitor";

const KIND_WORD: Record<string, string> = {
  Cpu: "CPU",
  GpuNvidia: "Graphics card",
  GpuAmd: "Graphics card",
  GpuIntel: "Graphics",
  Memory: "Memory",
  Motherboard: "Motherboard",
  SuperIO: "Motherboard chip",
  Storage: "Drive",
  Network: "Network",
  Battery: "Battery",
  Other: "Other",
};

// Redrawn only when a new tree arrives (the page keeps the same object for
// the same tree), not on every poll.
export const SensorTree = memo(function SensorTree({ tree }: { tree: LiveTree }) {
  const [text, setText] = useState("");
  const [group, setGroup] = useState("all");
  const [closed, setClosed] = useState<Set<string>>(() => new Set());
  const [copied, setCopied] = useState<string | null>(null);
  const [fallback, setFallback] = useState<string | null>(null);
  const ids = useId();
  const shown = useMemo(() => filterTree(tree, text, group), [tree, text, group]);
  const count = shown.hardware.reduce((sum, part) => sum + part.sensors.length, 0);
  const total = tree.hardware.reduce((sum, part) => sum + part.sensors.length, 0);

  const toggle = (name: string) =>
    setClosed((now) => {
      const next = new Set(now);
      if (next.has(name)) next.delete(name);
      else next.add(name);
      return next;
    });

  const copy = async () => {
    const snapshot = treeText(shown);
    try {
      await navigator.clipboard.writeText(snapshot);
      setFallback(null);
      setCopied(`Copied ${count} readings as text.`);
    } catch {
      // No clipboard (plain HTTP on another PC): show the text to copy by hand.
      setFallback(snapshot);
      setCopied("The browser did not allow copying. Select the text below and copy it.");
    }
  };

  return (
    <section className="section stack-12" aria-labelledby={`${ids}-title`}>
      <div className="section-title">
        <h2 id={`${ids}-title`}>All sensors</h2>
        <span className="muted small">
          {count === total ? `${total} readings` : `${count} of ${total} readings`} · low, high and average since the
          session started
        </span>
      </div>
      <div className="tree-tools">
        <label className="field">
          Filter
          <input type="search" value={text} placeholder="core, fan, 12V" onChange={(e) => setText(e.target.value)} />
        </label>
        <label className="field">
          Type
          <select value={group} onChange={(e) => setGroup(e.target.value)}>
            {TREE_GROUPS.map((item) => (
              <option key={item.key} value={item.key}>
                {item.label}
              </option>
            ))}
          </select>
        </label>
        <button className="btn" onClick={copy} disabled={count === 0}>
          Copy as text
        </button>
      </div>
      <p className="small muted" role="status">
        {copied}
      </p>
      {fallback && (
        <textarea
          className="mono tree-copy"
          readOnly
          value={fallback}
          aria-label="Sensor readings as text"
          onFocus={(e) => e.currentTarget.select()}
        />
      )}
      {count === 0 ? (
        <p className="muted">No reading matches that filter.</p>
      ) : (
        <div className="tree-scroll" tabIndex={0} role="region" aria-label="All sensor readings">
          <table className="tree-table">
            <thead>
              <tr>
                <th>Sensor</th>
                <th className="num">Current</th>
                <th className="num">Min</th>
                <th className="num">Max</th>
                <th className="num">Average</th>
                <th>Unit</th>
              </tr>
            </thead>
            {shown.hardware.map((part, index) => {
              const open = !closed.has(part.name);
              const body = `${ids}-hw-${index}`;
              return (
                <tbody key={`${part.name}-${index}`} id={body} className={open ? "group" : "group closed"}>
                  <tr className="group-row">
                    <th colSpan={6} scope="rowgroup">
                      <button
                        className="group-toggle"
                        aria-expanded={open}
                        onClick={() => toggle(part.name)}
                      >
                        <span className="caret" aria-hidden="true" />
                        {part.name}
                        <span className="muted small">
                          {" "}
                          · {KIND_WORD[part.kind] ?? part.kind} · {part.sensors.length}
                        </span>
                      </button>
                    </th>
                  </tr>
                  {open &&
                    part.sensors.map((sensor, row) => (
                      <tr key={`${sensor.name}-${sensor.type}-${row}`}>
                        <td data-label="Sensor" className="tree-name">
                          {sensor.name}
                          <span className="muted small">
                            {" "}
                            · {sensor.type}
                            {sensor.unit && <span className="narrow-only">, in {sensor.unit}</span>}
                          </span>
                        </td>
                        <td data-label="Current" className="num">
                          {sensorNumber(sensor.value)}
                        </td>
                        <td data-label="Min" className="num">
                          {sensorNumber(sensor.min)}
                        </td>
                        <td data-label="Max" className="num">
                          {sensorNumber(sensor.max)}
                        </td>
                        <td data-label="Average" className="num">
                          {sensorNumber(sensor.avg)}
                        </td>
                        <td data-label="Unit" className="muted">
                          {sensor.unit}
                        </td>
                      </tr>
                    ))}
                </tbody>
              );
            })}
          </table>
        </div>
      )}
    </section>
  );
});
