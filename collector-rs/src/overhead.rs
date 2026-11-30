//! `capture.overhead` in the manifest: what the collector itself cost during
//! the capture (docs/run-format.md). The arithmetic and rounding are those of
//! the PowerShell collector's `ConvertTo-PCDoctorOverheadEntry` and
//! `ConvertTo-PCDoctorOverhead`, so both collectors write the same shape.
//!
//! The Rust collector reads no temperature driver process, so
//! `temperature_reader` is always `null`.

use serde::Serialize;

const MEGABYTE: f64 = 1_048_576.0;

/// One process's cost over the capture.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct OverheadEntry {
    pub cpu_seconds: f64,
    /// Average % of one core.
    pub avg_core_pct: f64,
    /// Average % of the whole CPU (all logical processors).
    pub avg_total_pct: f64,
    /// `null` if unreadable.
    pub peak_working_set_mb: Option<f64>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Overhead {
    pub seconds: f64,
    pub logical_processors: u32,
    pub collector: Option<OverheadEntry>,
    pub presentmon: Option<OverheadEntry>,
    pub temperature_reader: Option<OverheadEntry>,
    pub total_avg_total_pct: f64,
}

/// Round to `digits` decimals, halves to even like .NET's `Math.Round`.
fn round_to(value: f64, digits: i32) -> f64 {
    let factor = 10f64.powi(digits);
    (value * factor).round_ties_even() / factor
}

/// One process: CPU seconds at the start (`None` counts as 0) and at the end
/// (`None` gives no entry), over `seconds` of wall time.
pub fn entry(
    start_cpu_seconds: Option<f64>,
    end_cpu_seconds: Option<f64>,
    seconds: f64,
    processors: u32,
    peak_bytes: Option<u64>,
) -> Option<OverheadEntry> {
    let end = end_cpu_seconds?;
    let used = (end - start_cpu_seconds.unwrap_or(0.0)).max(0.0);
    let cores = f64::from(processors.max(1));
    let core_pct = if seconds > 0.0 {
        100.0 * used / seconds
    } else {
        0.0
    };
    let peak_mb = peak_bytes
        .filter(|&b| b > 0)
        .map(|b| round_to(b as f64 / MEGABYTE, 2));
    Some(OverheadEntry {
        cpu_seconds: round_to(used, 2),
        avg_core_pct: round_to(core_pct, 2),
        avg_total_pct: round_to(core_pct / cores, 2),
        peak_working_set_mb: peak_mb,
    })
}

/// The manifest's `capture.overhead` from the per-process entries.
pub fn build(
    seconds: f64,
    processors: u32,
    collector: Option<OverheadEntry>,
    presentmon: Option<OverheadEntry>,
    temperature_reader: Option<OverheadEntry>,
) -> Overhead {
    let total: f64 = [&collector, &presentmon, &temperature_reader]
        .into_iter()
        .flatten()
        .map(|e| e.avg_total_pct)
        // fold, not sum(): an empty f64 sum is -0.0, which prints as "-0".
        .fold(0.0, |a, b| a + b);
    Overhead {
        seconds: round_to(seconds.max(0.0), 1),
        logical_processors: processors.max(1),
        collector,
        presentmon,
        temperature_reader,
        total_avg_total_pct: round_to(total, 2),
    }
}

/// Logical processors, as `[Environment]::ProcessorCount`.
pub fn logical_processors() -> u32 {
    std::thread::available_parallelism()
        .map(|n| u32::try_from(n.get()).unwrap_or(u32::MAX))
        .unwrap_or(1)
}

/// The one-line summary, the same words as the PowerShell collector's.
pub fn summary_line(overhead: &Overhead) -> String {
    format!(
        "PC Doctor itself used about {}% of the CPU during the capture.",
        overhead.total_avg_total_pct
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entry_computes_percentages_and_rounds() {
        // 3 s CPU over 60 s on 8 logical processors.
        let e = entry(Some(1.0), Some(4.0), 60.0, 8, Some(52_428_800)).unwrap();
        assert_eq!(e.cpu_seconds, 3.0);
        assert_eq!(e.avg_core_pct, 5.0);
        assert_eq!(e.avg_total_pct, 0.62); // 0.625 rounds half to even, as .NET does
    }

    #[test]
    fn entry_rounding_and_peak() {
        let e = entry(None, Some(1.23456), 10.0, 4, Some(5_000_000)).unwrap();
        assert_eq!(e.cpu_seconds, 1.23);
        assert_eq!(e.avg_core_pct, 12.35);
        assert_eq!(e.avg_total_pct, 3.09);
        assert_eq!(e.peak_working_set_mb, Some(4.77));
    }

    #[test]
    fn entry_edge_cases() {
        assert!(entry(Some(1.0), None, 10.0, 4, None).is_none());
        // End before start: no negative CPU time.
        let e = entry(Some(5.0), Some(2.0), 10.0, 4, Some(0)).unwrap();
        assert_eq!(e.cpu_seconds, 0.0);
        assert_eq!(e.peak_working_set_mb, None);
        // Zero seconds: no division by zero; zero processors count as one.
        let e = entry(None, Some(2.0), 0.0, 0, None).unwrap();
        assert_eq!(e.avg_core_pct, 0.0);
        let e = entry(None, Some(1.0), 10.0, 0, None).unwrap();
        assert_eq!(e.avg_total_pct, 10.0);
    }

    #[test]
    fn build_adds_only_present_entries() {
        let c = entry(None, Some(3.0), 60.0, 8, Some(10_485_760));
        let p = entry(None, Some(6.0), 60.0, 8, None);
        let o = build(60.04, 8, c, p, None);
        assert_eq!(o.seconds, 60.0);
        assert_eq!(o.logical_processors, 8);
        assert_eq!(o.total_avg_total_pct, 1.87); // 0.62 + 1.25
        assert!(o.temperature_reader.is_none());
        assert_eq!(
            summary_line(&o),
            "PC Doctor itself used about 1.87% of the CPU during the capture."
        );
        let none = build(-1.0, 0, None, None, None);
        assert_eq!((none.seconds, none.logical_processors), (0.0, 1));
        assert!(summary_line(&none).contains("about 0%"));
    }

    #[test]
    fn serializes_with_the_powershell_field_names() {
        let c = entry(None, Some(1.0), 10.0, 2, Some(1_048_576));
        let value = serde_json::to_value(build(10.0, 2, c, None, None)).unwrap();
        for key in [
            "seconds",
            "logical_processors",
            "collector",
            "presentmon",
            "temperature_reader",
            "total_avg_total_pct",
        ] {
            assert!(value.get(key).is_some(), "overhead lacks {key}");
        }
        assert!(value["presentmon"].is_null());
        assert_eq!(value["collector"]["peak_working_set_mb"], 1.0);
        assert_eq!(value["collector"]["avg_core_pct"], 10.0);
    }
}
