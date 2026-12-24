// Everything the dashboard asks the API, with the shapes it gets back.
// The shapes mirror api/pcdoctor_api/schemas.py.

export type Severity = "critical" | "warning" | "info";
export type Verdict = "critical" | "warning" | "ok";

export interface Finding {
  code: string;
  category: string;
  severity: Severity;
  title: string;
  summary: string;
  next_checks: string[];
  evidence: Record<string, unknown>;
  error_codes: string[];
}

export interface Troubleshooting {
  likely_cause: string;
  category: string;
  confidence: "low" | "medium" | "high";
  because: { finding: string; why: string }[];
  steps: string[];
  rule_out: string[];
  missing: string[];
}

export interface RunSummary {
  id: string;
  created_at: string;
  captured_at: string | null;
  label: string;
  mode: string;
  verdict: Verdict;
  headline: string;
  critical_count: number;
  warning_count: number;
  info_count: number;
  cpu: string | null;
  gpu: string | null;
  ram_gb: number | null;
  avg_fps: number | null;
  fps_1pct_low: number | null;
  is_demo: boolean;
  rules_version: string;
}

export interface WorkLogBrief {
  id: number;
  occurred_on: string;
  title: string;
  status: string;
  category: string;
  device_type: string;
  device: string;
  root_cause: string;
  fix: string;
  components: string[];
  error_codes: string[];
  is_demo: boolean;
  run_id: string | null;
  /** Where the machine is in the shop (the job board). Older servers leave it out. */
  stage?: string;
  stage_since?: string | null;
}

/** One job on the board. Never the customer's name. */
export interface BoardCard {
  id: number;
  title: string;
  device: string;
  reference: string;
  occurred_on: string;
  status: string;
  stage: string;
  stage_since: string | null;
  age_days: number;
  days_in_stage: number;
  stuck: boolean;
  is_demo: boolean;
  run_id: string | null;
  run_label: string | null;
  run_verdict: string | null;
}

export interface Board {
  /** In board order, key to name. */
  stages: Record<string, string>;
  stuck_days: number;
  picked_up_shown_days: number;
  cards: BoardCard[];
}

export interface WorkLogEntry extends WorkLogBrief {
  created_at: string;
  updated_at: string;
  symptoms: string;
  steps: string;
  reference: string;
  minutes_spent: number | null;
  run_label: string | null;
  privacy_warnings: string[];
  /** From a saved service report only; never exported. */
  customer?: string;
  customer_note?: string;
}

/** What the service report page saves with a work-log entry (any subset). */
export interface ServiceReportInput {
  customer?: string;
  device?: string;
  /** The work done: the entry's fix. */
  fix?: string;
  customer_note?: string;
}

/** The shop's details at the top of a service report (master only). */
export interface ShopSettings {
  name: string;
  contact: string;
  footer: string;
}

/** What the create / edit form sends. */
export interface WorkLogInput {
  title: string;
  occurred_on: string | null;
  status: string;
  category: string;
  device_type: string;
  device: string;
  symptoms: string;
  steps: string;
  root_cause: string;
  fix: string;
  components: string[];
  error_codes: string[];
  reference: string;
  minutes_spent: number | null;
  run_id: string | null;
  /** Left out: an edit keeps the stage the entry has. */
  stage?: string;
}

export interface SimilarCase {
  entry: WorkLogBrief;
  score: number;
  reasons: string[];
}

export interface Check {
  code: string;
  category: string;
  title: string;
  status: "found" | "passed" | "no_data" | "error";
}

export interface SensorStat {
  label: string;
  unit: string;
  min: number;
  avg: number;
  p95: number;
  max: number;
  samples: number;
}

export interface FrameStats {
  application: string;
  frames: number;
  duration_s: number;
  avg_fps: number;
  fps_1pct_low: number;
  fps_01pct_low: number;
  frame_time_median_ms: number;
  frame_time_p99_ms: number;
  frame_time_max_ms: number;
  spike_count: number;
  spikes_per_min: number;
  hitch_count: number;
  enough_frames: boolean;
  /** Frames over a second apart (alt-tab, loading screen): every number above
   *  leaves them out. When each one ended, in seconds from the first frame,
   *  and how long it was. Older results lack them. */
  long_gap_count?: number;
  long_gap_at_s?: number[];
  long_gap_ms_list?: number[];
}

export interface DisplayInfo {
  adapter?: string | null;
  resolution?: string | null;
  refresh_hz?: number | null;
  max_refresh_hz_at_resolution?: number | null;
  max_refresh_hz?: number | null;
  monitor?: string | null;
  monitor_max_refresh_hz?: number | null;
}

export interface OverheadProcess {
  cpu_seconds?: number | null;
  avg_core_pct?: number | null;
  avg_total_pct?: number | null;
  peak_working_set_mb?: number | null;
}

/** One period of the battery report's capacity history (mWh). */
export interface BatteryPeriod {
  start?: string | null;
  end?: string | null;
  design_capacity_mwh?: number | null;
  full_charge_capacity_mwh?: number | null;
}

/** Windows' battery life estimates, in seconds. */
export interface BatteryEstimate {
  active_seconds_full_charge?: number | null;
  active_seconds_design?: number | null;
  standby_seconds_full_charge?: number | null;
  standby_seconds_design?: number | null;
  period_end?: string | null;
}

/** specs.json battery_report (collector 1.0.9): Windows' own battery report. */
export interface BatteryReport {
  error?: string | null;
  report_time?: string | null;
  design_capacity_mwh?: number | null;
  full_charge_capacity_mwh?: number | null;
  cycle_count?: number | null;
  chemistry?: string | null;
  capacity_history_periods?: number | null;
  batteries?: {
    model?: string | null;
    manufacturer?: string | null;
    chemistry?: string | null;
    design_capacity_mwh?: number | null;
    full_charge_capacity_mwh?: number | null;
    cycle_count?: number | null;
  }[];
  capacity_history?: BatteryPeriod[];
  capacity_history_first?: BatteryPeriod | null;
  life_estimate?: BatteryEstimate | null;
  life_estimate_since_install?: BatteryEstimate | null;
  recent_usage?: {
    entries?: number | null;
    on_battery?: number | null;
    on_ac?: number | null;
    active?: number | null;
    active_on_battery?: number | null;
    sleep?: number | null;
    other?: number | null;
    first_day?: string | null;
    last_day?: string | null;
  } | null;
}

/** One timed test of the PC Doctor disk test. */
export interface DiskTestResult {
  block_bytes?: number | null;
  queue_depth?: number | null;
  seconds?: number | null;
  mb_per_s?: number | null;
  iops?: number | null;
  latency_median_ms?: number | null;
  latency_p99_ms?: number | null;
  completed?: boolean | null;
}

/** The tested drive's BitLocker state at the start or end of the disk test. */
export interface DiskTestBitLocker {
  protection?: string | null;
  conversion?: string | null;
  percent_encrypted?: number | null;
}

/** The PC Doctor disk test (manifest disk_test, collector 1.0.9). */
export interface DiskTestFacts {
  drive_letter?: string | null;
  file_bytes?: number | null;
  seconds_per_test?: number | null;
  media_type?: string | null;
  bus_type?: string | null;
  disk_name?: string | null;
  file_system?: string | null;
  prepare_mb_per_s?: number | null;
  verify_errors?: number | null;
  stop_reason?: string | null;
  cleaned_up?: boolean | null;
  bitlocker_start?: DiskTestBitLocker | null;
  bitlocker_end?: DiskTestBitLocker | null;
  results?: Record<string, DiskTestResult>;
  io_error?: { test?: string | null; code?: number | null; message?: string | null } | null;
  health?: {
    health_status?: string | null;
    temperature_c?: number | null;
    wear_pct?: number | null;
    read_errors_uncorrected?: number | null;
    write_errors_uncorrected?: number | null;
    power_on_hours?: number | null;
  } | null;
}

/** Optional facts from the collector's manifest and specs; old runs lack them. */
export interface CaptureFacts {
  disk_test?: DiskTestFacts;
  displays?: DisplayInfo[];
  /** Laptops, collector 1.0.9 and later. */
  battery?: BatteryReport;
  overhead?: {
    seconds?: number | null;
    logical_processors?: number | null;
    total_avg_total_pct?: number | null;
    collector?: OverheadProcess | null;
    presentmon?: OverheadProcess | null;
    temperature_reader?: OverheadProcess | null;
  };
  temperature_driver?: {
    name?: string | null;
    version?: string | null;
    already_installed?: boolean | null;
    asked?: boolean | null;
    installed_by_collector?: boolean | null;
    removed?: boolean | null;
    files_fetched?: boolean | null;
  };
  load_at_start?: {
    busy?: boolean | null;
    gpu_load_pct?: number | null;
    cpu_load_pct?: number | null;
    waited_seconds?: number | null;
    drawing_process?: string | null;
    drawing_3d_pct?: number | null;
    game_in_front?: boolean | null;
  };
  sensors_source?: string;
  frames_from?: {
    program?: string | null;
    frames?: number | null;
    gpu_busy_seconds?: number | null;
    other_processes_removed?: number | null;
    /** Collector 1.0.1 and later; null for older runs. */
    other_programs?: OtherProgram[] | null;
    /** Collector 1.0.2 and later: how the program was chosen. */
    picked_by?: "named" | "gpu_time" | "frames" | string | null;
    /** Collector 1.0.2 and later: a candidate that drew more frames than the one kept. */
    more_frames_elsewhere?: { name?: string | null; frames?: number | null } | null;
  };
  /** A network test run's numbers. */
  network_test?: NetworkTestFacts;
  /** Collector 1.0.9 quick check and capture: what to know before working on the PC. */
  safety?: SafetyFacts;
  /** What starts with Windows and the busiest programs (collector 1.0.9). */
  startup?: StartupFacts;
}

/** One fixed drive's encryption (specs.json safety.bitlocker). */
export interface SafetyDrive {
  drive: string;
  system?: boolean | null;
  encrypted?: boolean | null;
  /** "on", "off", "suspended" or "locked"; null when not read. */
  protection?: string | null;
  conversion?: string | null;
  percent_encrypted?: number | null;
}

/** Repair safety facts (specs.json safety, collector 1.0.9). */
export interface SafetyFacts {
  elevated?: boolean | null;
  bitlocker?: { source?: "wmi" | "shell" | string | null; drives: SafetyDrive[] } | null;
  tpm?: { present?: boolean | null; ready?: boolean | null; version?: string | null } | null;
  firmware?: "uefi" | "legacy" | string | null;
  secure_boot?: boolean | null;
  activation?: {
    /** licensed, unlicensed, grace, notification or non_genuine. */
    status?: string | null;
    grace_days?: number | null;
    edition?: string | null;
  } | null;
  system_restore?: {
    enabled?: boolean | null;
    points_read?: boolean | null;
    restore_points?: number | null;
    newest_age_days?: number | null;
  } | null;
  system_drive?: { drive?: string | null; free_bytes?: number | null; size_bytes?: number | null } | null;
}

/** One thing that starts with Windows. File name only: no folder is kept. */
export interface StartupItem {
  name?: string | null;
  source?: "run" | "run_once" | "startup_folder" | "task" | "service" | string | null;
  scope?: "machine" | "user" | null;
  enabled?: boolean | null;
  file?: string | null;
  /** temp, windows, program_files, programdata, appdata, user_folder, other or unknown. */
  folder?: string | null;
  found?: boolean | null;
  publisher?: string | null;
  signature?: "valid" | "none" | "invalid" | null;
  microsoft?: boolean | null;
  /** Why it stands out, in plain words (empty when nothing does). */
  look?: string[];
}

/** One program among the busiest at the time of the check, copies added up. */
export interface StartupProcess {
  name?: string | null;
  instances?: number | null;
  cpu_pct?: number | null;
  memory_mb?: number | null;
}

/** specs.json startup, as the run page gets it. */
export interface StartupFacts {
  error?: string | null;
  items_total?: number | null;
  truncated?: boolean | null;
  items?: StartupItem[];
  processes?: {
    sample_seconds?: number | null;
    logical_processors?: number | null;
    process_count?: number | null;
    top?: StartupProcess[];
  } | null;
}

/** One ping target of a network test: the router or a public host. */
export interface NetworkTarget {
  name?: string | null;
  kind?: "gateway" | "internet" | string | null;
  sent?: number | null;
  lost?: number | null;
  loss_pct?: number | null;
  min_ms?: number | null;
  median_ms?: number | null;
  p95_ms?: number | null;
  max_ms?: number | null;
  jitter_ms?: number | null;
  loss_bursts?: number | null;
  longest_loss_burst?: number | null;
}

/** The network test's numbers (collector Test-PCDoctorNetwork.ps1). */
export interface NetworkTestFacts {
  seconds?: number | null;
  stopped_early?: boolean | null;
  gateway_found?: boolean | null;
  targets?: NetworkTarget[];
  dns?: {
    name?: string | null;
    server?: string | null;
    lookups?: number | null;
    failed?: number | null;
    min_ms?: number | null;
    median_ms?: number | null;
    max_ms?: number | null;
  } | null;
  adapter?: {
    kind?: string | null;
    description?: string | null;
    link_speed_mbps?: number | null;
    driver_version?: string | null;
    driver_date?: string | null;
    driver_provider?: string | null;
  } | null;
  wifi?: {
    read?: boolean | null;
    not_read_reason?: string | null;
    language?: string | null;
    signal_pct?: number | null;
    signal_pct_min?: number | null;
    signal_pct_avg?: number | null;
    rssi_dbm?: number | null;
    rssi_dbm_min?: number | null;
    band?: string | null;
    channel?: number | null;
    radio_type?: string | null;
    receive_rate_mbps?: number | null;
    transmit_rate_mbps?: number | null;
    roams?: number | null;
    samples_not_connected?: number | null;
  } | null;
}

/** A program whose frame rows the collector removed (collector 1.0.1+). */
export interface OtherProgram {
  name?: string | null;
  frames?: number | null;
  gpu_busy_seconds?: number | null;
}

/** One event of events_all.json, as GET .../events gives it. */
export interface LoggedEvent {
  time: string;
  log: string;
  provider: string;
  id: number | null;
  level: string;
  message: string;
  /** A plain line for events the analysis knows, else null. */
  meaning: string | null;
  /** The checks of this run's diagnosis that used this event. */
  used_by: string[];
}

export interface EventLog {
  available: boolean;
  window_days?: number | null;
  collected_at?: string | null;
  truncated?: boolean;
  events?: LoggedEvent[];
  errors?: string[];
}

export interface RunDetail extends RunSummary {
  notes: string;
  collector_version: string;
  file_bytes: number;
  rules_outdated: boolean;
  findings: Finding[];
  checks: Check[];
  device: Record<string, string | number | null>;
  frame_stats: FrameStats | null;
  sensor_stats: Record<string, SensorStat>;
  analysis_notes: string[];
  has_frames: boolean;
  has_sensors: boolean;
  similar_cases: SimilarCase[];
  work_log: WorkLogBrief[];
  capture_facts?: CaptureFacts;
  /** The run has events_all.json (collector -AllEvents): show the Event log. */
  has_event_log?: boolean;
}

export interface Series {
  frames?: { t: number[]; avg_ms: number[]; max_ms: number[] };
  sensors?: { t: number[] } & Record<string, (number | null)[]>;
}

export interface Rule {
  code: string;
  category: string;
  title: string;
  detects: string;
  needs: string;
}

export interface Meta {
  version: string;
  /** Started by a Windows launcher, whose PC Doctor window has "Check this PC". */
  launcher?: boolean;
  rules_version: string;
  categories: Record<string, string>;
  statuses: Record<string, string>;
  /** Job board stages, in order (older servers leave them out). */
  stages?: Record<string, string>;
  stuck_days?: number;
  device_types: Record<string, string>;
  /** The analyzer's limits, by Thresholds field name (cpu_temp_warn_c ...). */
  limits?: Record<string, number>;
  rules: Rule[];
}

export interface StopCode {
  code: number;
  hex: string;
  name: string;
  category: string;
  meaning: string;
  causes: string[];
  checks: string[];
  hardware_likely: boolean;
  cases?: SimilarCase[];
}

export interface Stats {
  runs: number;
  work_log_entries: number;
  demo_runs: number;
  demo_work_log: number;
  fault_types_detectable: number;
}

export interface NoBootSymptom {
  key: string;
  title: string;
  meaning: string;
  category: string;
  causes: string[];
  checks: string[];
  /** Positions of the checks that need the case open, parts handled or repair commands. */
  technician?: number[];
}

export interface PhotoReading {
  text: string;
  is_blue_screen: boolean;
  stop_codes: StopCode[];
  unknown_codes: string[];
  drivers: string[];
  cases: SimilarCase[];
}

export interface CollectorInfo {
  available: boolean;
  sha256: string | null;
  includes_presentmon: boolean;
  includes_temperature_tools: boolean;
  lan_addresses: string[];
  photo_reading: boolean;
}

export interface AuthStatus {
  setup_needed: boolean;
  /** False when PC Doctor's own launcher runs it and this is the same PC. */
  setup_code_needed?: boolean;
  signed_in: boolean;
  username: string | null;
  role: "master" | "member" | null;
}

export interface OAuthInfo {
  providers: { name: string; label: string }[];
  signup: boolean;
}

export interface AccountRow {
  id: number;
  username: string;
  role: string;
  created_at: string;
  providers: string[];
}

export interface LinkedIdentity {
  id: number;
  provider: string;
  linked_at: string;
}

export interface PhotoNotes {
  summary: string;
  observations: string[];
  error_codes: string[];
  category: string;
  next_checks: string[];
  uncertain: string[];
}

export interface InboxPhoto {
  id: string;
  created_at: string;
  label: string;
  text: string;
  stop_codes: StopCode[];
  unknown_codes: string[];
  drivers: string[];
  is_blue_screen: boolean;
  ai: PhotoNotes | null;
  work_log_id: number | null;
  cases: SimilarCase[];
}

/** A private link to one run. Only its label and dates: never the key. */
export interface ShareLink {
  id: number;
  label: string;
  created_at: string;
  member: boolean;
}

/** A phone link that still works. Never the token. */
export interface PhotoLinkRow {
  id: number;
  label: string;
  created_at: string;
  expires_at: string;
}

export interface Draft {
  title: string;
  category: string;
  symptoms: string;
  steps: string;
  root_cause: string;
  fix: string;
  error_codes: string[];
  components: string[];
}

/** An error whose message is safe and useful to show to the user. */
export class ApiError extends Error {
  constructor(
    message: string,
    public status: number,
  ) {
    super(message);
  }
}

function describe(detail: unknown, status: number): string {
  if (typeof detail === "string") return detail;
  // FastAPI validation errors: [{loc: ["body", "title"], msg: "..."}]
  if (Array.isArray(detail) && detail.length > 0) {
    return detail
      .map((item: { loc?: unknown[]; msg?: string }) => {
        const field = (item.loc ?? []).filter((part) => part !== "body").join(".");
        return field ? `${field}: ${item.msg}` : (item.msg ?? "invalid");
      })
      .join("; ");
  }
  return fallbackMessage(status);
}

/** What happened and what to do, for errors the server did not explain. */
export function fallbackMessage(status: number): string {
  if (status === 401) return "You are signed out. Sign in again and retry.";
  if (status === 403) return "This account is not allowed to do that. Sign in as the master account.";
  if (status === 404) return "Not found: it was deleted, or the link was revoked. Check the address.";
  if (status === 413) return "The file is too large for this server. Upload the run zip as the collector made it.";
  if (status === 429) return "Too many requests in a short time. Wait a minute and try again.";
  if (status >= 500)
    return `The server failed (error ${status}). Try again; if it keeps failing, check the server's log.`;
  return `The server refused the request (error ${status}).`;
}

export interface LiveSummary {
  id: string;
  label: string;
  created_at: number;
  expires_at: number;
  frames_total: number;
  sensor_rows_total: number;
  last_sample_at: number | null;
  ended: boolean;
}

export interface LiveOpened extends LiveSummary {
  token: string;
  samples_path: string;
}

export interface LiveView extends LiveSummary {
  stats: {
    frames_in_last_10_s: number;
    avg_fps_last_10_s?: number;
    one_pct_low_fps_last_10_s?: number;
    worst_frame_ms_last_10_s?: number;
  };
  frames: { t: number; ms: number }[];
  sensors: { t: number; values: Record<string, number> }[];
  /** Every sensor the PC reads, newest reading (older servers: absent). */
  tree?: LiveTree | null;
  benchmarks?: LiveBenchmark[];
}

export interface LiveTreeSensor {
  name: string;
  type: string;
  value: number;
  unit: string;
  /** Running figures since the session started; null past the server's cap. */
  min: number | null;
  max: number | null;
  avg: number | null;
}

export interface LiveTree {
  t: number;
  hardware: { name: string; kind: string; sensors: LiveTreeSensor[] }[];
}

/** A load test's result (api/pcdoctor_api/services/live.py parse_benchmark). */
export interface LiveBenchmark {
  name: "gpu_webgl" | "cpu";
  version: number;
  seconds: number;
  avg_fps?: number;
  low_1pct_fps?: number;
  score?: number;
  /** Calculation errors in the monitor's CPU load test (any is a fault). */
  errors?: number;
  completed: boolean;
  renderer?: string;
  t_start?: number;
  t_end?: number;
}

export interface CompareMetric {
  key: string;
  label: string;
  unit: string;
  value: number;
  peers: number;
  median: number;
  q1: number;
  q3: number;
  better_than_pct: number;
  higher_is_better: boolean;
}

export interface BuildComparison {
  gpu: string | null;
  cpu: string | null;
  application: string | null;
  minimum: number;
  reason?: string;
  groups: { title: string; runs: number; metrics: CompareMetric[] }[];
}

// ------------------------------------------------------------ test center
// GET /api/bench: what the PC Doctor window on this PC is running. The
// window writes status.json; the API checks every field before passing it on.

export type BenchKind = "check" | "disk" | "network" | "cpu" | "power" | "memory" | "workup" | "monitor";
export type BenchStepId = "check" | "disk" | "network" | "cpu" | "memory";
export type BenchJobState = "waiting_for_admin" | "running" | "uploading" | "done" | "failed" | "stopped";
export type BenchStepState = "pending" | "running" | "passed" | "failed" | "skipped";

/** The live numbers of one test, by the collector's kind. Null or missing when not read. */
export interface BenchLive {
  // check
  step?: "specs" | "safety" | "startup" | "events" | "disks" | "upload" | null;
  // disk
  test?: string | null;
  mb_s?: number | null;
  iops?: number | null;
  // network
  targets?: { name: string; last_ms: number | null; loss_pct: number | null; median_ms: number | null }[] | null;
  wifi_signal_pct?: number | null;
  // memory
  pass?: number | null;
  passes_min?: number | null;
  pattern?: string | null;
  gb_s?: number | null;
  gb_tested?: number | null;
  // cpu (also the monitor and power test)
  threads?: number | null;
  units_per_s?: number | null;
  cpu_temp_c?: number | null;
  cpu_power_w?: number | null;
  cpu_clock_mhz?: number | null;
  load?: string | null;
  // disk, memory, cpu
  errors?: number | null;
}

/** One progress file of a collector script (-ProgressJson). */
export interface BenchProgress {
  v: number;
  kind: "check" | "disk" | "network" | "memory" | "cpu";
  phase: string;
  percent: number | null;
  elapsed_s: number;
  remaining_s: number | null;
  live: BenchLive | null;
  done: boolean;
  outcome?: "ok" | "stopped" | "error" | null;
  message?: string | null;
  zip?: string | null;
}

export interface BenchStep {
  id: BenchStepId;
  label: string;
  state: BenchStepState;
  run_id: string | null;
  progress: BenchProgress | null;
}

export interface BenchJob {
  id: string;
  kind: BenchKind;
  label: string;
  started_at: string;
  state: BenchJobState;
  progress: BenchProgress | null;
  run_id: string | null;
  run_url: string | null;
  error: string | null;
  steps: BenchStep[] | null;
}

export interface BenchHistoryItem {
  id: string;
  kind: BenchKind;
  label: string;
  finished_at: string;
  state: BenchJobState;
  run_id: string | null;
  run_url: string | null;
}

export interface BenchStatus {
  v: number;
  updated_at: string;
  app_version: string;
  busy: boolean;
  job: BenchJob | null;
  history: BenchHistoryItem[];
}

export interface BenchInfo {
  /** False when no PC Doctor window on this PC is writing its status. */
  available: boolean;
  /** False when this page is open on another PC or through a proxy: the
   *  API then refuses start and stop, so the page only watches. */
  can_start: boolean;
  status: BenchStatus | null;
}

/** What start and stop answer (202): the window reuses request_id as the job's id. */
export interface BenchAccepted {
  accepted: boolean;
  request_id: string;
}

/** What a test can be started with: the window refuses anything else. */
export interface BenchOptions {
  drive?: string;
  size_mb?: 1024 | 4096;
  seconds?: number;
  temps?: boolean;
  duration?: "Quick" | "Standard";
  steps?: BenchStepId[];
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  let response: Response;
  try {
    response = await fetch(path, init);
  } catch {
    throw new ApiError("Cannot reach the PC Doctor server. Is it running?", 0);
  }
  if (response.status === 204) return undefined as T;
  const text = await response.text();
  let body: unknown;
  try {
    body = text ? JSON.parse(text) : null;
  } catch {
    body = null; // not JSON (a proxy error page, for example)
  }
  if (!response.ok) {
    const detail = (body as { detail?: unknown } | null)?.detail;
    throw new ApiError(describe(detail, response.status), response.status);
  }
  return body as T;
}

const json = (method: string, data: unknown): RequestInit => ({
  method,
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify(data),
});

function query(params: Record<string, string | number | undefined | null>): string {
  const search = new URLSearchParams();
  for (const [key, value] of Object.entries(params)) {
    if (value !== undefined && value !== null && value !== "") search.set(key, String(value));
  }
  const text = search.toString();
  return text ? `?${text}` : "";
}

// One path segment. Ids come from the page's address, so "../" or "?" in one
// must not reach another API route (security audit, 2026-12-10).
export function part(value: string | number): string {
  return encodeURIComponent(String(value));
}

export const api = {
  meta: () => request<Meta>("/api/meta"),
  stats: () => request<Stats>("/api/stats"),

  runs: () => request<{ items: RunSummary[]; total: number }>("/api/runs?limit=200"),
  run: (id: string) => request<RunDetail>(`/api/runs/${part(id)}`),
  series: (id: string) => request<Series>(`/api/runs/${part(id)}/series`),
  runEvents: (id: string) => request<EventLog>(`/api/runs/${part(id)}/events`),
  myRunEvents: (id: string) => request<EventLog>(`/api/me/runs/${part(id)}/events`),
  sharedEvents: (key: string) => request<EventLog>(`/api/shared/${encodeURIComponent(key)}/events`),
  compare: (id: string) => request<BuildComparison>(`/api/runs/${part(id)}/compare`),
  uploadRun: (file: File) => {
    const form = new FormData();
    form.append("file", file);
    return request<{ run: RunSummary; duplicate: boolean; share_key: string | null }>("/api/runs", {
      method: "POST",
      body: form,
    });
  },
  updateRun: (id: string, patch: { label?: string; notes?: string }) =>
    request<RunDetail>(`/api/runs/${part(id)}`, json("PATCH", patch)),
  reanalyzeRun: (id: string) => request<RunDetail>(`/api/runs/${part(id)}/reanalyze`, { method: "POST" }),
  outdatedRuns: () => request<{ outdated: number; rules_version: string }>("/api/runs/reanalysis"),
  reanalyzeOutdated: () =>
    request<{ done: number; failed: number; missing: number; remaining: number }>("/api/runs/reanalysis", {
      method: "POST",
    }),
  deleteRun: (id: string, extra?: RequestInit) => request<void>(`/api/runs/${part(id)}`, { method: "DELETE", ...extra }),
  runLinks: (id: string) => request<ShareLink[]>(`/api/runs/${part(id)}/links`),
  revokeRunLink: (id: string, linkId: number) =>
    request<void>(`/api/runs/${part(id)}/links/${part(linkId)}`, { method: "DELETE" }),

  workLog: (filters: { q?: string; category?: string; status?: string }) =>
    request<{ items: WorkLogEntry[]; total: number }>(`/api/worklog${query({ ...filters, limit: 500 })}`),
  entry: (id: number) => request<WorkLogEntry>(`/api/worklog/${part(id)}`),
  saveReport: (id: number, input: ServiceReportInput) =>
    request<WorkLogEntry>(`/api/worklog/${part(id)}/report`, json("PATCH", input)),
  board: () => request<Board>("/api/worklog/board"),
  moveStage: (id: number, stage: string) =>
    request<WorkLogEntry>(`/api/worklog/${part(id)}/stage`, json("PATCH", { stage })),
  shopSettings: () => request<ShopSettings>("/api/settings/shop"),
  saveShopSettings: (input: ShopSettings) => request<ShopSettings>("/api/settings/shop", json("PUT", input)),
  createEntry: (input: WorkLogInput) => request<WorkLogEntry>("/api/worklog", json("POST", input)),
  updateEntry: (id: number, input: WorkLogInput) =>
    request<WorkLogEntry>(`/api/worklog/${part(id)}`, json("PUT", input)),
  deleteEntry: (id: number, extra?: RequestInit) => request<void>(`/api/worklog/${part(id)}`, { method: "DELETE", ...extra }),
  similar: (body: {
    text?: string;
    codes?: string[];
    category?: string | null;
    parts?: string[];
    exclude_id?: number | null;
    limit?: number;
  }) => request<SimilarCase[]>("/api/worklog/similar", json("POST", body)),
  importWorkLog: (document: unknown) =>
    request<{ imported: number; skipped: number }>("/api/worklog/import", json("POST", document)),

  stopCodes: (q: string) => request<StopCode[]>(`/api/stopcodes${query({ q, limit: 12 })}`),
  stopCode: (code: string) => request<StopCode>(`/api/stopcodes/${encodeURIComponent(code)}`),

  authStatus: () => request<AuthStatus>("/api/auth/status"),
  setup: (body: { username: string; password: string; setup_code: string }) =>
    request<AuthStatus>("/api/auth/setup", json("POST", body)),
  login: (body: { username: string; password: string }) =>
    request<AuthStatus>("/api/auth/login", json("POST", body)),
  logout: () => request<AuthStatus>("/api/auth/logout", { method: "POST" }),
  logoutEverywhere: () =>
    request<{ signed_in: boolean; sessions_ended: number }>("/api/auth/logout-everywhere", { method: "POST" }),
  changePassword: (body: { current_password: string; new_password: string }) =>
    request<AuthStatus>("/api/auth/password", json("POST", body)),

  oauth: () => request<OAuthInfo>("/api/auth/oauth"),
  identities: () => request<LinkedIdentity[]>("/api/auth/identities"),
  unlinkIdentity: (id: number) => request<void>(`/api/auth/identities/${part(id)}`, { method: "DELETE" }),
  accounts: () => request<AccountRow[]>("/api/accounts"),
  removeAccount: (id: number) => request<void>(`/api/accounts/${part(id)}`, { method: "DELETE" }),
  myRuns: () => request<{ items: RunSummary[]; total: number }>("/api/me/runs"),
  myRun: (id: string) => request<RunDetail>(`/api/me/runs/${part(id)}`),
  mySeries: (id: string) => request<Series>(`/api/me/runs/${part(id)}/series`),
  deleteMyRun: (id: string, extra?: RequestInit) => request<void>(`/api/me/runs/${part(id)}`, { method: "DELETE", ...extra }),

  sharedRun: (key: string) => request<RunDetail>(`/api/shared/${encodeURIComponent(key)}`),
  sharedSeries: (key: string) => request<Series>(`/api/shared/${encodeURIComponent(key)}/series`),

  // The health page (health.ts): what to replace, repair or update, from
  // this run and the same PC's runs around it. Shapes in health.ts.
  runVerdict: (id: string) => request<unknown>(`/api/runs/${part(id)}/verdict`),
  myRunVerdict: (id: string) =>
    request<unknown>(`/api/me/runs/${part(id)}/verdict`).catch((error: unknown) => {
      // A server that serves members' runs on the master's path.
      if (error instanceof ApiError && (error.status === 404 || error.status === 405))
        return request<unknown>(`/api/runs/${part(id)}/verdict`);
      throw error;
    }),
  sharedVerdict: (key: string) =>
    request<unknown>(`/api/shared/${encodeURIComponent(key)}/verdict`).catch((error: unknown) => {
      // A server that names share links /api/r/{key}.
      if (error instanceof ApiError && (error.status === 404 || error.status === 405))
        return request<unknown>(`/api/r/${encodeURIComponent(key)}/verdict`);
      throw error;
    }),

  createPhotoLink: (label: string) =>
    request<{ token: string; path: string; label: string; expires_at: string }>(
      "/api/photo-links",
      json("POST", { label }),
    ),
  photoLinks: () => request<PhotoLinkRow[]>("/api/photo-links"),
  revokePhotoLink: (id: number) => request<void>(`/api/photo-links/${part(id)}`, { method: "DELETE" }),
  photoLink: (token: string) =>
    request<{ label: string; expires_at: string }>(`/api/photo-links/${encodeURIComponent(token)}`),
  sendPhoto: (token: string, file: File) => {
    const form = new FormData();
    form.append("file", file);
    return request<{ received: boolean }>(`/api/photo-links/${encodeURIComponent(token)}/photos`, {
      method: "POST",
      body: form,
    });
  },
  inbox: () => request<{ items: InboxPhoto[]; waiting: number }>("/api/inbox"),
  describePhoto: (id: string) => request<InboxPhoto>(`/api/inbox/${part(id)}/describe`, { method: "POST" }),
  linkPhoto: (id: string, workLogId: number | null) =>
    request<InboxPhoto>(`/api/inbox/${part(id)}`, json("PATCH", { work_log_id: workLogId })),
  deletePhoto: (id: string, extra?: RequestInit) => request<void>(`/api/inbox/${part(id)}`, { method: "DELETE", ...extra }),

  liveSessions: () => request<LiveSummary[]>("/api/live"),
  openLive: (label: string) => request<LiveOpened>("/api/live", json("POST", { label })),
  live: (id: string) => request<LiveView>(`/api/live/${encodeURIComponent(id)}`),
  addLiveBenchmark: (id: string, result: LiveBenchmark) =>
    request<LiveBenchmark>(`/api/live/${encodeURIComponent(id)}/benchmark`, json("POST", result)),
  closeLive: (id: string) => request<void>(`/api/live/${encodeURIComponent(id)}`, { method: "DELETE" }),

  assist: () => request<{ available: boolean; model: string }>("/api/assist"),
  draft: (body: { run_id?: string | null; photo_id?: string | null; notes?: string }) =>
    request<Draft>("/api/assist/draft", json("POST", body)),

  troubleshoot: (runId: string, question: string) =>
    request<Troubleshooting>("/api/assist/troubleshoot", json("POST", { run_id: runId, question })),

  collector: () => request<CollectorInfo>("/api/collector"),
  noBoot: () => request<NoBootSymptom[]>("/api/noboot"),
  readPhoto: (file: File) => {
    const form = new FormData();
    form.append("file", file);
    return request<PhotoReading>("/api/photos", { method: "POST", body: form });
  },

  bench: () => request<BenchInfo>("/api/bench"),
  startBench: (kind: BenchKind, options: BenchOptions) =>
    request<BenchAccepted>("/api/bench/start", json("POST", { kind, options })),
  stopBench: () => request<BenchAccepted>("/api/bench/stop", json("POST", {})),

  loadDemo: () => request<{ runs: number; work_log: number }>("/api/demo", { method: "POST" }),
  clearDemo: () => request<{ runs: number; work_log: number }>("/api/demo", { method: "DELETE" }),
};
