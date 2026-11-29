//! NVIDIA card readings from `nvidia-smi`, for when LibreHardwareMonitor is
//! not running: temperature, load, power and video memory - the same as the
//! PowerShell collector's fallback (`Get-PCDoctorWindowsSample`).
//!
//! Only `System32\nvidia-smi.exe` or the driver store's copy is used (only
//! administrators can change those folders), and only if it carries a valid
//! Authenticode signature from NVIDIA Corporation, or from Microsoft Windows
//! Hardware Compatibility Publisher (WHQL) with CompanyName NVIDIA Corporation. The signature is
//! checked by Windows PowerShell's `Get-AuthenticodeSignature`, the same
//! check the PowerShell collector makes (see `signature`).

use std::path::{Path, PathBuf};
use std::process::Command;

use crate::sensors::{Column, Sample};
use crate::signature::signed_by_or_whql_company;

/// The query asked of nvidia-smi, and the order of the answer's fields.
pub const QUERY: &str =
    "--query-gpu=temperature.gpu,utilization.gpu,power.draw,memory.used,memory.total";

/// Read the first GPU's line of `nvidia-smi --query-gpu=... --format=csv,noheader,nounits`.
/// "[N/A]" or "[Not Supported]" fields stay empty.
pub fn parse_line(output: &str) -> Sample {
    let mut sample = Sample::default();
    let Some(line) = output.lines().map(str::trim).find(|line| !line.is_empty()) else {
        return sample;
    };
    let fields: Vec<Option<f64>> = line
        .split(',')
        .map(|field| field.trim().parse::<f64>().ok().filter(|v| v.is_finite()))
        .collect();
    if fields.len() < 5 {
        return sample;
    }
    sample.set(Column::GpuTemp, fields[0]);
    sample.set(
        Column::GpuLoad,
        fields[1].map(|load| load.clamp(0.0, 100.0)),
    );
    sample.set(Column::GpuPower, fields[2]);
    if let (Some(used), Some(total)) = (fields[3], fields[4]) {
        if total > 0.0 {
            sample.set(Column::GpuVramUsed, Some((100.0 * used / total).min(100.0)));
        }
    }
    sample
}

/// Where nvidia-smi may be, best first: System32, then the driver store's
/// `nv_dispi.inf_*` folders, newest (by name, as the PowerShell collector
/// sorts them) first. Only files that exist are returned.
pub fn candidates(system_root: &Path) -> Vec<PathBuf> {
    let system32 = system_root.join("System32");
    let mut found = vec![system32.join("nvidia-smi.exe")];
    let store = system32.join("DriverStore").join("FileRepository");
    let mut folders: Vec<PathBuf> = std::fs::read_dir(store)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|entry| {
            entry
                .file_name()
                .to_string_lossy()
                .to_ascii_lowercase()
                .starts_with("nv_dispi.inf_")
        })
        .map(|entry| entry.path())
        .collect();
    folders.sort_by(|a, b| b.file_name().cmp(&a.file_name()));
    found.extend(folders.into_iter().map(|f| f.join("nvidia-smi.exe")));
    found.retain(|path| path.is_file());
    found
}

/// The first candidate signed by NVIDIA, or WHQL-signed (current DCH
/// drivers) with CompanyName "NVIDIA Corporation". Never searches PATH.
pub fn find() -> Option<PathBuf> {
    let root = PathBuf::from(std::env::var_os("SystemRoot")?);
    candidates(&root)
        .into_iter()
        .find(|path| signed_by_or_whql_company(path, "NVIDIA Corporation", "NVIDIA Corporation"))
}

/// One reading. Any failure is an empty sample: the capture carries on.
pub fn read(nvidia_smi: &Path) -> Sample {
    match Command::new(nvidia_smi)
        .args([QUERY, "--format=csv,noheader,nounits"])
        .output()
    {
        Ok(output) if output.status.success() => {
            parse_line(&String::from_utf8_lossy(&output.stdout))
        }
        _ => Sample::default(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn candidates_are_system32_then_newest_driver_store_first() {
        let root = tempfile::tempdir().unwrap();
        let sys = root.path().join("System32");
        let store = sys.join("DriverStore").join("FileRepository");
        let put = |dir: &Path| {
            std::fs::create_dir_all(dir).unwrap();
            std::fs::write(dir.join("nvidia-smi.exe"), b"x").unwrap();
        };
        put(&sys);
        put(&store.join("nv_dispi.inf_amd64_aaa"));
        put(&store.join("nv_dispi.inf_amd64_zzz"));
        put(&store.join("other.inf_amd64_zzz"));
        std::fs::create_dir_all(store.join("nv_dispi.inf_amd64_empty")).unwrap();
        assert_eq!(
            candidates(root.path()),
            vec![
                sys.join("nvidia-smi.exe"),
                store.join("nv_dispi.inf_amd64_zzz").join("nvidia-smi.exe"),
                store.join("nv_dispi.inf_amd64_aaa").join("nvidia-smi.exe"),
            ]
        );
        assert!(candidates(&root.path().join("nope")).is_empty());
    }

    #[test]
    fn reads_the_first_gpu_line() {
        let sample = parse_line("67, 98, 201.35, 6144, 8192\n55, 3, 20.1, 100, 8192\n");
        assert_eq!(sample.get(Column::GpuTemp), Some(67.0));
        assert_eq!(sample.get(Column::GpuLoad), Some(98.0));
        assert_eq!(sample.get(Column::GpuPower), Some(201.35));
        assert_eq!(sample.get(Column::GpuVramUsed), Some(75.0));
    }

    #[test]
    fn missing_fields_stay_empty() {
        let sample = parse_line("61, 40, [N/A], 512, 0");
        assert_eq!(sample.get(Column::GpuTemp), Some(61.0));
        assert_eq!(sample.get(Column::GpuPower), None);
        assert_eq!(sample.get(Column::GpuVramUsed), None); // total 0
        assert!(parse_line("").is_empty());
        assert!(parse_line("NVIDIA-SMI has failed").is_empty());
    }
}
