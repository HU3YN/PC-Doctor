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
/// `nv_dispi.inf_*` folders, newest first by last-write time (as the
/// PowerShell collector sorts them; the folder name is a hash, not a date),
/// with the name as tie-breaker. Only files that exist are returned.
pub fn candidates(system_root: &Path) -> Vec<PathBuf> {
    let system32 = system_root.join("System32");
    let mut found = vec![system32.join("nvidia-smi.exe")];
    let store = system32.join("DriverStore").join("FileRepository");
    let mut folders: Vec<(Option<std::time::SystemTime>, PathBuf)> = std::fs::read_dir(store)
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
        .map(|entry| {
            (
                entry.metadata().and_then(|m| m.modified()).ok(),
                entry.path(),
            )
        })
        .collect();
    // `None` (unknown time) sorts oldest.
    folders.sort_by(|a, b| {
        b.0.cmp(&a.0)
            .then_with(|| b.1.file_name().cmp(&a.1.file_name()))
    });
    found.extend(folders.into_iter().map(|(_, f)| f.join("nvidia-smi.exe")));
    found.retain(|path| path.is_file());
    found
}

/// The first candidate that is signed by NVIDIA, or WHQL-signed (current DCH
/// drivers) with CompanyName "NVIDIA Corporation", AND answers a quick GPU
/// name query (an old driver-store copy fails with "Driver/library version
/// mismatch" and is skipped). Never searches PATH.
pub fn find() -> Option<PathBuf> {
    let root = PathBuf::from(std::env::var_os("SystemRoot")?);
    first_working(
        candidates(&root),
        &|path| signed_by_or_whql_company(path, "NVIDIA Corporation", "NVIDIA Corporation"),
        &answers,
    )
}

/// The first of `paths` that `is_trusted` accepts and `works` confirms.
fn first_working(
    paths: Vec<PathBuf>,
    is_trusted: &dyn Fn(&Path) -> bool,
    works: &dyn Fn(&Path) -> bool,
) -> Option<PathBuf> {
    paths
        .into_iter()
        .find(|path| is_trusted(path) && works(path))
}

/// Does this nvidia-smi answer `--query-gpu=name` with a non-empty line?
fn answers(nvidia_smi: &Path) -> bool {
    match Command::new(nvidia_smi)
        .args(["--query-gpu=name", "--format=csv,noheader"])
        .output()
    {
        Ok(output) if output.status.success() => String::from_utf8_lossy(&output.stdout)
            .lines()
            .any(|line| !line.trim().is_empty()),
        _ => false,
    }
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

    /// A folder opened so its times can be set. Windows needs
    /// FILE_FLAG_BACKUP_SEMANTICS to open a folder at all, and
    /// FILE_WRITE_ATTRIBUTES to change its times (CI on Windows, 2026-11-30:
    /// a plain File::open was refused).
    fn open_dir_for_times(dir: &Path) -> std::fs::File {
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            const FILE_WRITE_ATTRIBUTES: u32 = 0x0100;
            const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x0200_0000;
            std::fs::OpenOptions::new()
                .access_mode(FILE_WRITE_ATTRIBUTES)
                .custom_flags(FILE_FLAG_BACKUP_SEMANTICS)
                .open(dir)
                .unwrap()
        }
        #[cfg(not(windows))]
        {
            std::fs::File::open(dir).unwrap()
        }
    }

    #[test]
    fn driver_store_is_sorted_by_modified_time_not_name() {
        let root = tempfile::tempdir().unwrap();
        let store = root
            .path()
            .join("System32")
            .join("DriverStore")
            .join("FileRepository");
        let base =
            std::time::SystemTime::UNIX_EPOCH + std::time::Duration::from_secs(1_700_000_000);
        let mut made = Vec::new();
        for (name, age_days) in [
            ("zzz_old", 30u64),
            ("aaa_new", 0),
            ("mmm_mid", 10),
            ("bbb_tie", 10),
        ] {
            let dir = store.join(format!("nv_dispi.inf_amd64_{name}"));
            std::fs::create_dir_all(&dir).unwrap();
            std::fs::write(dir.join("nvidia-smi.exe"), b"x").unwrap();
            made.push((dir, age_days));
        }
        for (dir, age_days) in made {
            let when = base - std::time::Duration::from_secs(age_days * 86_400);
            open_dir_for_times(&dir).set_modified(when).unwrap();
        }
        let names: Vec<String> = candidates(root.path())
            .iter()
            .map(|p| {
                p.parent()
                    .unwrap()
                    .file_name()
                    .unwrap()
                    .to_string_lossy()
                    .replace("nv_dispi.inf_amd64_", "")
            })
            .collect();
        assert_eq!(names, ["aaa_new", "mmm_mid", "bbb_tie", "zzz_old"]);
    }

    #[test]
    fn first_working_skips_untrusted_and_failing_candidates() {
        let paths: Vec<PathBuf> = ["a", "b", "c", "d"].iter().map(PathBuf::from).collect();
        let trusted = |p: &Path| p != Path::new("a");
        let works = |p: &Path| p != Path::new("b");
        assert_eq!(
            first_working(paths.clone(), &trusted, &works),
            Some(PathBuf::from("c"))
        );
        assert_eq!(first_working(paths, &|_| false, &|_| true), None);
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
