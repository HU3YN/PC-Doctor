// The customer's words for the service report (pages/ReportPage.tsx). The
// technician's findings are written for the technician: drive letters, QD1,
// IOPS, jitter. Here each one gets a line a customer can follow, the bench
// tests get one line each, and the exact numbers move to a "Details" part.
// Rule: nothing here says more than the finding's own text or evidence
// does. A finding without its own customer wording keeps its title and the
// first sentence of its summary, and the words on it are explained.
import type { Finding, NetworkTarget, NetworkTestFacts, RunDetail } from "./api";
import { formatDuration, formatNumber } from "./format";
import { firstSentence, reportChanges, reportGroups } from "./report";

function num(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) ? value : null;
}

function str(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" ? value.trim() : null;
}

function rec(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value) ? (value as Record<string, unknown>) : null;
}

function plural(count: number, one: string, many = `${one}s`): string {
  return `${formatNumber(count)} ${count === 1 ? one : many}`;
}

function whole(value: number): string {
  return formatNumber(value >= 100 ? Math.round(value) : value);
}

/** "6 years" from months, or "8 months" under two years. */
function age(months: number): string {
  return months >= 24 ? plural(Math.floor(months / 12), "year") : plural(Math.round(months), "month");
}

export interface CustomerFinding {
  /** The line the customer reads first. */
  title: string;
  /** What it means for them, one or two short sentences. */
  means: string;
  /** Something the customer can do themselves, for "What we recommend". */
  action?: string;
}

type Wording = (finding: Finding) => Partial<CustomerFinding> | null;

/** Customer wording for the fault types a shop sees most. Each one restates
 *  the finding's own summary in plainer words; the fallback covers the rest. */
const WORDING: Record<string, Wording> = {
  "storage.io_errors": (f) => {
    const count = num(f.evidence.count);
    const days = num(f.evidence.newest_age_days);
    const removable = f.evidence.removable_only === true;
    const absent = f.evidence.absent_only === true;
    const when = days !== null ? `, the newest ${plural(days, "day")} ago` : "";
    const what = count !== null ? `${plural(count, "drive error")} in the last 30 days${when}` : "drive errors";
    let means = `Windows recorded ${what}. `;
    if (absent) means += "The drive involved is not connected now: often a USB drive or card reader.";
    else if (removable) means += "They were on a USB drive or memory card, not a drive inside the PC.";
    else means += "This can mean a failing drive, a loose cable or a power problem.";
    return { title: removable ? "A USB drive or memory card reported errors" : "A drive reported errors", means };
  },
  "storage.slow_disk": (f) =>
    f.severity === "info"
      ? null
      : {
          title: "A drive is much slower than it should be",
          means: "The disk test measured it far below what a working drive of its kind does.",
        },
  "storage.disk_test_errors": () => ({
    title: "The disk test found errors on a drive",
    means: "The drive gave back data that was not written to it, or refused to read or write.",
  }),
  "memory.test_errors": (f) => {
    const errors = num(f.evidence.errors_total);
    if (f.severity === "info" || !errors) return null;
    return {
      title: `The memory test found ${plural(errors, "error")}`,
      means: "The PC's memory (RAM) gave back wrong data. Memory errors cause crashes and can damage files.",
    };
  },
  "cpu.stress_errors": (f) => {
    const errors = num(f.evidence.errors);
    if (f.severity === "info" || !errors) return null;
    return {
      title: `The processor made ${plural(errors, "calculation error")} under load`,
      means:
        "A working processor makes none. The cause can be the processor or its settings, the memory or the power supply.",
    };
  },
  "network.packet_loss": (f) => {
    if (f.severity === "info") return null;
    if (/router/.test(f.title)) {
      return {
        title: "The connection to your router dropped data",
        means: "The router is in the house, so the cause is local: the Wi-Fi signal, a cable, or the network adapter.",
      };
    }
    return { title: "The internet connection dropped data during the test" };
  },
  "network.weak_wifi": () => ({
    title: "The Wi-Fi signal is weak",
    means: "A weak signal makes the connection slow and drop out, whatever internet plan you have.",
  }),
  "network.old_adapter_driver": (f) => {
    const months = num(f.evidence.age_months);
    const wifi = f.evidence.kind === "wifi";
    const old = months !== null ? `${age(months)} old` : "old";
    return {
      title: `The ${wifi ? "Wi-Fi" : "network"} driver is ${old}`,
      ...(wifi
        ? { means: "Old Wi-Fi drivers often drop the connection or connect slowly, especially with newer routers." }
        : {}),
    };
  },
  "driver.gpu_old": (f) => {
    const months = num(f.evidence.age_months);
    return {
      title: `The graphics driver is ${months !== null ? `${age(months)} old` : "old"}`,
      means: "This matters mainly for newer games. On a PC that works well for what you use it for, it can stay as it is.",
    };
  },
  "cpu.firmware_speed_limit": (f) =>
    f.evidence.laptop === true && f.severity === "info"
      ? {
          title: "The laptop slows its processor to save power",
          means: "This is usually normal power saving on a laptop, for example on battery.",
        }
      : null,
  "safety.no_restore_point": (f) =>
    f.evidence.enabled === false
      ? { means: "Windows cannot be put back to an earlier state if an update or a driver goes wrong." }
      : null,
  "safety.bitlocker_on": () => ({
    title: "The drive is encrypted (BitLocker)",
    means: "Your files are locked to this PC. If Windows ever asks for the recovery key, they cannot be opened without it.",
    action: "Keep your BitLocker recovery key somewhere safe, away from the PC.",
  }),
  "os.many_startup_items": (f) => {
    const count = num(f.evidence.sign_in_items_on);
    return {
      title: count !== null ? `${formatNumber(count)} programs start with Windows` : "Many programs start with Windows",
      means: "A long list makes the PC slower to start and slower for the first few minutes.",
    };
  },
  "os.startup_missing_file": (f) => {
    const items = Array.isArray(f.evidence.items) ? f.evidence.items.length : 0;
    return {
      title: items > 0 ? `${plural(items, "leftover startup entry", "leftover startup entries")}` : "Leftover startup entries",
      means:
        "Windows tries to start programs that are no longer there. It does no harm beyond that, but it can show an error message at sign-in.",
    };
  },
  "os.restart_pending": () => ({
    means: "Some Windows updates finish installing only when the PC restarts.",
    action: "Restart the PC (Start, Power, Restart) to finish the Windows updates.",
  }),
  "os.long_uptime": () => ({
    action: "Use Restart now and then, not only Shut down: only Restart starts Windows fresh.",
  }),
  "memory.slow_speed": () => ({
    title: "The memory runs slower than it is rated for",
    means: "Its faster setting (XMP or EXPO) is probably switched off in the BIOS.",
  }),
  "thermal.cpu_hot": (f) => ({ title: f.title.replace(/^CPU\b/, "The processor (CPU)") }),
  "thermal.gpu_hot": (f) => ({ title: f.title.replace(/^GPU\b/, "The graphics card (GPU)") }),
  "hardware.whea_fatal": () => ({ title: "The hardware reported an error it could not recover from" }),
  "hardware.whea_corrected": () => ({ title: "The hardware keeps correcting its own errors" }),
};

/** A finding in the customer's words. */
export function customerFinding(finding: Finding): CustomerFinding {
  const own = WORDING[finding.code]?.(finding) ?? {};
  return {
    title: own.title ?? finding.title,
    means: own.means ?? firstSentence(finding.summary),
    ...(own.action ? { action: own.action } : {}),
  };
}

/** Findings that are a bench test's own result when nothing is wrong. They
 *  go in "Test results", not in "Worth knowing". */
const TEST_RESULT_CODES = new Set(["storage.slow_disk", "memory.test_errors", "cpu.stress_errors", "network.packet_loss"]);

export function isTestResult(finding: Finding): boolean {
  return finding.severity === "info" && TEST_RESULT_CODES.has(finding.code);
}

export interface TestLine {
  /** "Storage", "Memory", "Processor", "Power", "Network". */
  area: string;
  /** The result in plain words, with the main numbers. */
  text: string;
  /** true: normal; false: a problem (it is also under "Needs attention");
   *  null: measured, not judged. */
  ok: boolean | null;
}

function findingOf(run: RunDetail, code: string): Finding | undefined {
  return run.findings.find((finding) => finding.code === code);
}

function diskTest(run: RunDetail): Record<string, unknown> | null {
  const facts = rec(run.capture_facts?.disk_test);
  if (facts) return facts;
  return rec(findingOf(run, "storage.slow_disk")?.evidence) ?? null;
}

function diskResult(test: Record<string, unknown>, name: string): Record<string, unknown> | null {
  return rec(rec(test.results)?.[name]);
}

function storageLine(run: RunDetail): TestLine | null {
  const test = diskTest(run);
  if (!test && run.mode !== "disk_test") return null;
  const slow = findingOf(run, "storage.slow_disk");
  const errorsFinding = findingOf(run, "storage.disk_test_errors");
  const letter = str(test?.drive_letter);
  const name = str(test?.disk_name);
  const read = num(diskResult(test ?? {}, "seq_read")?.mb_per_s);
  const write = num(diskResult(test ?? {}, "seq_write")?.mb_per_s);
  const errors = num(test?.verify_errors);
  const drive = [letter ? `drive ${letter}:` : null, name ? `(${name})` : null].filter(Boolean).join(" ");
  const parts: string[] = [];
  if (read !== null) parts.push(`reads ${whole(read)} MB/s`);
  if (write !== null) parts.push(`writes ${whole(write)} MB/s`);
  if (errors !== null) parts.push(errors === 0 ? "no errors" : plural(errors, "data error"));
  let text = `Storage${drive ? `, ${drive}` : ""}${parts.length ? `: ${parts.join(", ")}` : ""}.`;
  let ok: boolean | null = null;
  if ((errors !== null && errors > 0) || (errorsFinding && errorsFinding.severity !== "info")) {
    ok = false;
    if (errors === null || errors === 0) text += " The disk test found errors.";
  } else if (slow && slow.severity !== "info") {
    ok = false;
    text += " Much slower than a working drive of this kind.";
  } else if (slow && rec(slow.evidence.bitlocker)) {
    text += " Measured while Windows was encrypting the drive, so the speed was not judged.";
  } else if (slow && rec(slow.evidence.floors) && !slow.evidence.slow) {
    ok = true;
    text += " Normal speed for this kind of drive.";
  }
  return { area: "Storage", text, ok };
}

function memoryLine(run: RunDetail): TestLine | null {
  const memory = findingOf(run, "memory.test_errors");
  if (!memory) return null;
  const gb = num(memory.evidence.gb_tested);
  const passes = num(memory.evidence.passes_completed);
  const seconds = num(memory.evidence.duration_seconds);
  const errors = num(memory.evidence.errors_total);
  if (errors === 0 && memory.severity !== "info") {
    return { area: "Memory", text: `${memory.title}.`, ok: null };
  }
  const parts: string[] = [];
  let tested = gb !== null ? `${formatNumber(gb)} GB tested` : "tested";
  if (passes !== null) tested += passes === 1 ? " once" : ` ${formatNumber(passes)} times`;
  if (seconds !== null) tested += ` over ${formatDuration(seconds)}`;
  parts.push(tested);
  if (errors !== null) parts.push(errors === 0 ? "no errors" : `${plural(errors, "error")} (working memory has none)`);
  return { area: "Memory", text: `Memory: ${parts.join(", ")}.`, ok: errors === null ? null : errors === 0 };
}

function processorLine(run: RunDetail): TestLine | null {
  const stress = findingOf(run, "cpu.stress_errors");
  if (!stress) return null;
  const power = stress.evidence.kind === "power";
  const seconds = num(stress.evidence.seconds);
  const errors = num(stress.evidence.errors);
  const threads = num(stress.evidence.threads);
  const parts: string[] = [];
  const load = power ? "processor and graphics card at full load" : "full load";
  parts.push(seconds !== null ? `${formatDuration(seconds)} at ${load}` : load);
  if (threads !== null && !power) parts[0] += ` on all ${formatNumber(threads)} threads`;
  if (errors !== null) {
    parts.push(errors === 0 ? "no calculation errors" : `${plural(errors, "calculation error")} (a working processor makes none)`);
  }
  if (stress.evidence.stopped_early === true) parts.push("stopped early");
  return {
    area: power ? "Power" : "Processor",
    text: `${power ? "Power test" : "Processor"}: ${parts.join(", ")}.`,
    ok: errors === null ? null : errors === 0,
  };
}

/** The network test's targets, from the facts or, for older runs, from the
 *  finding's evidence (an object keyed by target name). */
function networkTargets(run: RunDetail): NetworkTarget[] {
  const facts = run.capture_facts?.network_test;
  if (facts?.targets?.length) return facts.targets;
  const targets = rec(findingOf(run, "network.packet_loss")?.evidence.targets);
  if (!targets) return [];
  return Object.entries(targets).map(([name, value]) => ({
    name,
    kind: name === "router" ? "gateway" : "internet",
    ...(rec(value) ?? {}),
  })) as NetworkTarget[];
}

function networkLine(run: RunDetail): TestLine | null {
  const facts: NetworkTestFacts | undefined = run.capture_facts?.network_test;
  const targets = networkTargets(run);
  if (!facts && !targets.length && run.mode !== "network_test") return null;
  const seconds = num(facts?.seconds);
  const sent = targets.reduce((sum, t) => sum + (num(t.sent) ?? 0), 0);
  const lost = targets.reduce((sum, t) => sum + (num(t.lost) ?? 0), 0);
  const internet = targets
    .filter((t) => t.kind !== "gateway")
    .map((t) => num(t.median_ms))
    .filter((v): v is number => v !== null);
  const parts: string[] = [];
  if (sent > 0) parts.push(lost === 0 ? "no pings lost" : `${formatNumber(lost)} of ${formatNumber(sent)} pings lost`);
  if (internet.length) parts.push(`replies from the internet in ${whole(Math.min(...internet))} ms`);
  const signal = num(facts?.wifi?.signal_pct_avg) ?? num(facts?.wifi?.signal_pct);
  if (signal !== null) parts.push(`Wi-Fi signal ${formatNumber(signal)}%`);
  const head = `Network${seconds !== null ? `, ${formatDuration(seconds)}` : ""}`;
  let text = `${head}${parts.length ? `: ${parts.join(", ")}` : ""}.`;
  const problems = run.findings.filter(
    (f) => ["network.packet_loss", "network.high_latency", "network.weak_wifi"].includes(f.code) && f.severity !== "info",
  );
  let ok: boolean | null = null;
  if (problems.length) ok = false;
  else if (findingOf(run, "network.packet_loss")) {
    ok = true;
    text += " The connection was steady while it was tested.";
  }
  return { area: "Network", text, ok };
}

/** One plain line per bench test in the run. */
export function testLines(run: RunDetail): TestLine[] {
  return [processorLine(run), memoryLine(run), storageLine(run), networkLine(run)].filter(
    (line): line is TestLine => line !== null,
  );
}

export interface DetailGroup {
  title: string;
  rows: [string, string][];
  /** What the short words in the rows mean. */
  note?: string;
}

function ms(value: unknown): string | null {
  const n = num(value);
  return n === null ? null : `${n < 1 ? n.toFixed(2) : whole(n)} ms`;
}

const DISK_ROWS: [string, string][] = [
  ["seq_read", "Reading large files"],
  ["seq_write", "Writing large files"],
  ["rand_read_qd1", "Small reads, one at a time (QD1)"],
  ["rand_write_qd1", "Small writes, one at a time (QD1)"],
  ["rand_read_qd32", "Small reads, 32 at once (QD32)"],
  ["rand_write_qd32", "Small writes, 32 at once (QD32)"],
];

function storageDetails(run: RunDetail): DetailGroup | null {
  const test = diskTest(run);
  if (!test) return null;
  const rows: [string, string][] = [];
  for (const [key, label] of DISK_ROWS) {
    const result = diskResult(test, key);
    const mb = num(result?.mb_per_s);
    if (!result || mb === null) continue;
    const parts = [`${whole(mb)} MB/s`];
    const iops = num(result.iops);
    if (iops !== null && key.startsWith("rand")) parts.push(`${whole(iops)} IOPS`);
    const median = ms(result.latency_median_ms);
    const p99 = ms(result.latency_p99_ms);
    if (median && key.endsWith("qd1")) parts.push(`typical ${median}`);
    if (p99 && key.endsWith("qd1")) parts.push(`slowest 1 in 100: ${p99}`);
    rows.push([label, parts.join(", ")]);
  }
  const errors = num(test.verify_errors);
  if (errors !== null) rows.push(["Data read back and checked", errors === 0 ? "no errors" : plural(errors, "error")]);
  const health = rec(test.health);
  const wear = num(health?.wear_pct);
  const temp = num(health?.temperature_c);
  if (wear !== null) rows.push(["Wear", `${formatNumber(wear)}% of its rated life used`]);
  if (temp !== null) rows.push(["Drive temperature", `${formatNumber(temp)} °C`]);
  if (!rows.length) return null;
  const letter = str(test.drive_letter);
  return {
    title: `Storage test${letter ? `, drive ${letter}:` : ""}`,
    rows,
    note: "MB/s: megabytes per second. IOPS: reads or writes per second. QD (queue depth): how many requests are sent at once. ms: thousandths of a second.",
  };
}

function networkDetails(run: RunDetail): DetailGroup | null {
  const facts = run.capture_facts?.network_test;
  const targets = networkTargets(run);
  if (!targets.length && !facts) return null;
  const rows: [string, string][] = [];
  for (const target of targets) {
    const name = target.kind === "gateway" || target.name === "router" ? "Your router" : `Internet (${target.name ?? "server"})`;
    const parts: string[] = [];
    const sent = num(target.sent);
    const lost = num(target.lost);
    if (sent !== null && lost !== null) parts.push(`${formatNumber(lost)} of ${formatNumber(sent)} lost`);
    const median = ms(target.median_ms);
    if (median) parts.push(`typical ${median}`);
    const p95 = ms(target.p95_ms);
    if (p95) parts.push(`slowest 1 in 20: ${p95}`);
    const jitter = ms(target.jitter_ms);
    if (jitter) parts.push(`jitter ${jitter}`);
    rows.push([name, parts.join(", ")]);
  }
  const dns = facts?.dns;
  if (dns && num(dns.lookups) !== null) {
    const failed = num(dns.failed) ?? 0;
    const median = ms(dns.median_ms);
    rows.push([
      "Name lookups (DNS)",
      [`${formatNumber(dns.lookups)} done`, failed === 0 ? "none failed" : `${formatNumber(failed)} failed`, median ? `typical ${median}` : null]
        .filter(Boolean)
        .join(", "),
    ]);
  }
  const wifi = facts?.wifi;
  if (wifi?.read) {
    const signal = num(wifi.signal_pct_avg) ?? num(wifi.signal_pct);
    const low = num(wifi.signal_pct_min);
    const parts = [signal !== null ? `signal ${formatNumber(signal)}%` : null, low !== null && low !== signal ? `lowest ${formatNumber(low)}%` : null, str(wifi.band)];
    rows.push(["Wi-Fi", parts.filter(Boolean).join(", ")]);
  }
  const adapter = facts?.adapter;
  if (adapter?.description) {
    rows.push(["Network adapter", [adapter.description, adapter.driver_date ? `driver dated ${adapter.driver_date}` : null].filter(Boolean).join(", ")]);
  }
  const seconds = num(facts?.seconds);
  return {
    title: `Network test${seconds !== null ? `, ${formatDuration(seconds)}` : ""}`,
    rows,
    note: "A ping is a tiny message that should come straight back. ms: thousandths of a second. Jitter: how much the reply time varies; lower is steadier.",
  };
}

function processorDetails(run: RunDetail): DetailGroup | null {
  const stress = findingOf(run, "cpu.stress_errors");
  if (!stress) return null;
  const e = stress.evidence;
  const rows: [string, string][] = [];
  const seconds = num(e.seconds);
  if (seconds !== null) rows.push(["Time at full load", formatDuration(seconds)]);
  const threads = num(e.threads);
  const bad = num(e.threads_with_errors);
  if (threads !== null) rows.push(["Threads tested", `${formatNumber(threads)}${bad ? `, ${formatNumber(bad)} with errors` : ""}`]);
  const errors = num(e.errors);
  if (errors !== null) rows.push(["Calculation errors", formatNumber(errors)]);
  const cpuW = num(e.peak_cpu_power_w);
  if (cpuW !== null) rows.push(["Processor power, highest", `${formatNumber(cpuW)} W`]);
  const gpuW = num(e.peak_gpu_power_w);
  if (gpuW !== null) rows.push(["Graphics card power, highest", `${formatNumber(gpuW)} W`]);
  if (!rows.length) return null;
  return { title: e.kind === "power" ? "Power test" : "Processor load test", rows };
}

function memoryDetails(run: RunDetail): DetailGroup | null {
  const memory = findingOf(run, "memory.test_errors");
  if (!memory) return null;
  const e = memory.evidence;
  const rows: [string, string][] = [];
  const gb = num(e.gb_tested);
  if (gb !== null) rows.push(["Memory tested", `${formatNumber(gb)} GB`]);
  const passes = num(e.passes_completed);
  if (passes !== null) rows.push(["Full passes", formatNumber(passes)]);
  const seconds = num(e.duration_seconds);
  if (seconds !== null) rows.push(["Time", formatDuration(seconds)]);
  const errors = num(e.errors_total);
  if (errors !== null) rows.push(["Errors", formatNumber(errors)]);
  const stop = str(e.stop_reason);
  if (stop) rows.push(["Stopped because", stop]);
  if (!rows.length) return null;
  return { title: "Memory test", rows };
}

/** The bench tests' exact numbers, for the "Details" part. */
export function testDetails(run: RunDetail): DetailGroup[] {
  return [processorDetails(run), memoryDetails(run), storageDetails(run), networkDetails(run)].filter(
    (group): group is DetailGroup => group !== null,
  );
}

/** Short names of what was run, for "What we did". */
export function testNames(run: RunDetail): string[] {
  const names: string[] = [];
  if (run.mode === "quick") names.push("a health check (Windows, drives, drivers, event logs)");
  else if (run.mode === "capture" && run.frame_stats) names.push("a game capture with temperatures and loads");
  else if (run.mode === "capture") names.push("a check of temperatures and loads while the PC was in use");
  const stress = findingOf(run, "cpu.stress_errors");
  if (stress) {
    const seconds = num(stress.evidence.seconds);
    const long = seconds !== null ? `${formatDuration(seconds)} ` : "";
    names.push(stress.evidence.kind === "power" ? `a ${long}power test` : `a ${long}processor load test`);
  }
  if (findingOf(run, "memory.test_errors")) names.push("a memory test");
  if (run.mode === "disk_test" || run.capture_facts?.disk_test) names.push("a storage speed and error test");
  if (run.mode === "network_test" || run.capture_facts?.network_test) names.push("a network test");
  if (run.capture_facts?.safety) names.push("the before-repair checks (encryption, activation, System Restore)");
  return names;
}

function listWords(items: string[]): string {
  if (items.length <= 1) return items.join("");
  return `${items.slice(0, -1).join(", ")} and ${items[items.length - 1]}`;
}

export interface CustomerSummary {
  /** "No faults found", "Worth a look", "Needs attention". */
  verdict: string;
  found: string;
  did: string;
  recommend: string;
}

export interface SummaryInput {
  before?: RunDetail | null;
  /** What the technician typed as the work done; may be empty. */
  work?: string;
  /** What the technician typed as notes; may be empty. */
  notes?: string;
  /** A guest's printout: no shop, so no "ask us". */
  simple?: boolean;
}

/** The three short paragraphs at the top of the report, from the findings'
 *  severities and what the technician typed. */
export function customerSummary(run: RunDetail, input: SummaryInput = {}): CustomerSummary {
  const groups = reportGroups(run);
  const needs = groups.needsFixing;
  const notes = groups.worthKnowing.filter((f) => !isTestResult(f));
  const lines = testLines(run);
  const critical = needs.filter((f) => f.severity === "critical").length;

  let found: string;
  if (needs.length === 0) {
    const passed = lines.filter((line) => line.ok === true).map((line) => line.area.toLowerCase());
    found = "We found no faults.";
    if (passed.length && passed.length === lines.length) {
      found = `We found no faults: the ${listWords(passed)} ${passed.length === 1 ? "test" : "tests"} came out normal.`;
    }
    if (notes.length) found += ` ${notes.length === 1 ? "One small thing is" : `${plural(notes.length, "small thing")} are`} under "Worth knowing".`;
  } else {
    const titles = needs.slice(0, 3).map((f) => customerFinding(f).title);
    const more = needs.length > 3 ? `; and ${needs.length - 3} more` : "";
    let urgent = "";
    if (critical && needs.length === 1) urgent = ", and it is urgent";
    else if (critical && critical === needs.length) urgent = ", all urgent";
    else if (critical) urgent = `, ${critical} of them urgent`;
    found = `We found ${plural(needs.length, "thing")} that ${needs.length === 1 ? "needs" : "need"} attention${urgent}: ${titles.join("; ")}${more}.`;
  }
  if (input.before) {
    const gone = reportChanges(input.before, run).fixed.length;
    if (gone) found = `${plural(gone, "thing")} found in the first check ${gone === 1 ? "is" : "are"} gone. ${found}`;
  }

  const names = testNames(run);
  let did = names.length ? `We ran ${listWords(names)}.` : "We checked the PC with PC Doctor.";
  const work = input.work?.trim() ?? "";
  if (work) did += ` ${work.replace(/\s+/g, " ")}`;

  let recommend: string;
  const typedNotes = input.notes?.trim() ?? "";
  if (typedNotes) {
    recommend = typedNotes.replace(/\s+/g, " ");
  } else {
    const parts: string[] = [];
    if (needs.length) {
      const which = critical ? "the urgent items first" : needs.length === 1 ? "the item under \"Needs attention\"" : "the items under \"Needs attention\"";
      if (input.simple) parts.push(critical ? "Have the urgent items fixed first." : `Have ${which} fixed.`);
      else parts.push(`We recommend fixing ${which}; ask us if you would like us to do it.`);
      const drive = needs.some(
        (f) => f.category === "storage" && !(f.code === "storage.io_errors" && (f.evidence.absent_only === true || f.evidence.removable_only === true)),
      );
      if (drive) parts.push("Back up your important files, since a drive problem can lose data.");
    }
    for (const finding of run.findings) {
      const action = customerFinding(finding).action;
      if (action && !parts.includes(action)) parts.push(action);
    }
    if (!parts.length) parts.push("Nothing needs fixing.");
    recommend = parts.join(" ");
  }

  const verdict = run.verdict === "critical" ? "Needs attention" : run.verdict === "warning" ? "Worth a look" : "No faults found";
  return { verdict, found, did, recommend };
}
