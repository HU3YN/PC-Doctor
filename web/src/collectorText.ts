// What the collector download can install, built from what this server's
// zip holds (GET /api/collector), so the page never promises a driver the
// zip does not have.
import type { CollectorInfo } from "./api";

/** The sentence after "It is a small read-only script." The temperature
 *  driver is the only thing the collector can install, and only when this
 *  server's zip carries the temperature tools; without them it installs
 *  nothing and CPU temperature needs LibreHardwareMonitor started by hand.
 *  Null while the answer is not known yet, so nothing wrong shows meanwhile. */
export function installSentence(info: Pick<CollectorInfo, "available" | "includes_temperature_tools"> | undefined): string | null {
  if (!info || !info.available) return null;
  return info.includes_temperature_tools
    ? "The one thing it can install is a temporary temperature driver, and only if you say yes."
    : "It installs nothing. For the CPU temperature, open LibreHardwareMonitor (a free temperature program) before you run it.";
}
