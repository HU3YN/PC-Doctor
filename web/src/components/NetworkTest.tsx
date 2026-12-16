import type { NetworkTarget, NetworkTestFacts } from "../api";
import { formatNumber } from "../format";
import { TableWrap } from "./Bits";

type Wifi = NonNullable<NetworkTestFacts["wifi"]>;

function ms(value?: number | null): string {
  return value == null ? "-" : formatNumber(value, "ms");
}

export function targetLabel(target: NetworkTarget): string {
  if (target.kind === "gateway") return "Router";
  return `Internet (${target.name || "public host"})`;
}

/** Why the Wi-Fi signal was not read, in plain words. */
export function wifiNotRead(reason?: string | null): string {
  switch (reason) {
    case "location_off":
      return "Not read: Windows only shows Wi-Fi details to programs allowed to use the location (Settings > Privacy & security > Location).";
    case "service_off":
      return "Not read: the WLAN AutoConfig service was not running.";
    case "no_interface":
      return "Not read: Windows listed no Wi-Fi interface.";
    default:
      return "Not read.";
  }
}

/** The Wi-Fi facts as label/value pairs; empty values are left out. */
export function wifiRows(wifi: Wifi): [string, string][] {
  const rows: [string, string][] = [];
  if (wifi.signal_pct_avg != null) {
    const lowest = wifi.signal_pct_min != null ? ` (lowest ${formatNumber(wifi.signal_pct_min)}%)` : "";
    rows.push(["Signal", `${formatNumber(wifi.signal_pct_avg)}% on average${lowest}`]);
  } else if (wifi.signal_pct != null) {
    rows.push(["Signal", `${formatNumber(wifi.signal_pct)}%`]);
  }
  if (wifi.rssi_dbm != null) {
    const lowest = wifi.rssi_dbm_min != null ? ` (lowest ${formatNumber(wifi.rssi_dbm_min)} dBm)` : "";
    rows.push(["RSSI", `${formatNumber(wifi.rssi_dbm)} dBm${lowest}`]);
  }
  const where = [wifi.band, wifi.channel != null ? `channel ${wifi.channel}` : null].filter(Boolean).join(", ");
  if (where) rows.push(["Band", where]);
  if (wifi.radio_type) rows.push(["Radio type", wifi.radio_type]);
  if (wifi.receive_rate_mbps != null || wifi.transmit_rate_mbps != null) {
    rows.push([
      "Link rate",
      `${formatNumber(wifi.receive_rate_mbps)} down / ${formatNumber(wifi.transmit_rate_mbps)} up Mbit/s`,
    ]);
  }
  if (wifi.roams) rows.push(["Changed access point", `${wifi.roams} time${wifi.roams === 1 ? "" : "s"}`]);
  if (wifi.samples_not_connected) {
    rows.push(["Seen disconnected", `${wifi.samples_not_connected} of the Wi-Fi readings`]);
  }
  return rows;
}

/** The network test's numbers on the run page: a small table per ping
 *  target, the DNS times, the adapter and the Wi-Fi facts. Renders nothing
 *  for runs that are not network tests. */
export function NetworkTest({ test }: { test?: NetworkTestFacts | null }) {
  if (!test || !test.targets || test.targets.length === 0) return null;
  const adapter = test.adapter;
  const wifi = adapter?.kind === "wifi" ? test.wifi : null;
  const dns = test.dns;
  const kind = adapter?.kind === "wifi" ? "Wi-Fi" : adapter?.kind === "ethernet" ? "Ethernet (cable)" : null;
  return (
    <section className="section" aria-labelledby="network-test">
      <div className="section-title">
        <h2 id="network-test">Network test</h2>
        {test.seconds != null && (
          <span className="muted">
            {formatNumber(Math.round(test.seconds))} s, one ping a second{test.stopped_early ? ", stopped early" : ""}
          </span>
        )}
      </div>
      <TableWrap label="Ping results">
        <table>
          <thead>
            <tr>
              <th>To</th>
              <th className="num">Lost</th>
              <th className="num">Min</th>
              <th className="num">Median</th>
              <th className="num">95% under</th>
              <th className="num">Max</th>
              <th className="num">Jitter</th>
              <th className="num">Longest drop</th>
            </tr>
          </thead>
          <tbody>
            {test.targets.map((t, i) => (
              <tr key={i}>
                <td>{targetLabel(t)}</td>
                <td className="num">
                  <b>
                    {formatNumber(t.lost)} of {formatNumber(t.sent)}
                  </b>
                  {t.loss_pct != null && ` (${formatNumber(t.loss_pct)}%)`}
                </td>
                <td className="num">{ms(t.min_ms)}</td>
                <td className="num">{ms(t.median_ms)}</td>
                <td className="num">{ms(t.p95_ms)}</td>
                <td className="num">{ms(t.max_ms)}</td>
                <td className="num">{ms(t.jitter_ms)}</td>
                <td className="num">{t.longest_loss_burst ? `${t.longest_loss_burst} s` : "-"}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </TableWrap>
      {test.gateway_found === false && (
        <p className="muted small prose">
          No router (default gateway) was found, so the local network could not be tested on its own.
        </p>
      )}
      <dl className="kv">
        {dns && dns.lookups != null && dns.lookups > 0 && (
          <>
            <dt>DNS lookups</dt>
            <dd>
              {formatNumber(dns.lookups - (dns.failed ?? 0))} of {formatNumber(dns.lookups)} answered, median{" "}
              {ms(dns.median_ms)} (fastest {ms(dns.min_ms)}, slowest {ms(dns.max_ms)})
              {dns.server === "router" ? ", through the router" : ""}
              {dns.name ? ` - ${dns.name}` : ""}
            </dd>
          </>
        )}
        {adapter && (adapter.description || kind) && (
          <>
            <dt>Adapter</dt>
            <dd>
              {[
                kind,
                adapter.description,
                adapter.link_speed_mbps != null ? `${formatNumber(adapter.link_speed_mbps)} Mbit/s link` : null,
              ]
                .filter(Boolean)
                .join(", ")}
            </dd>
          </>
        )}
        {adapter && (adapter.driver_version || adapter.driver_date) && (
          <>
            <dt>Driver</dt>
            <dd>
              {[adapter.driver_version, adapter.driver_date ? `dated ${adapter.driver_date}` : null, adapter.driver_provider]
                .filter(Boolean)
                .join(", ")}
            </dd>
          </>
        )}
        {wifi &&
          (wifi.read
            ? wifiRows(wifi).map(([label, value]) => (
                <div key={label} className="contents">
                  <dt>{label}</dt>
                  <dd>{value}</dd>
                </div>
              ))
            : (
                <>
                  <dt>Wi-Fi</dt>
                  <dd>{wifiNotRead(wifi.not_read_reason)}</dd>
                </>
              ))}
      </dl>
      {wifi?.read && wifi.language === "other" && (
        <p className="muted small prose">
          Windows is not in English, so only the Wi-Fi signal could be read; band, channel and radio type were not read.
        </p>
      )}
    </section>
  );
}
