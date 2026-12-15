//! The run folder, its files and the zip.
//!
//! Same conventions as the PowerShell collector: a folder named
//! `PCDoctor-run-yyyyMMdd-HHmmss` (local time) with the files at its top
//! level, and a zip of the same name next to it with the files at the zip's
//! top level. Text is UTF-8 without a byte-order mark.

use std::fs::{self, File};
use std::io::{self, BufWriter, Write};
use std::path::{Path, PathBuf};

use chrono::{DateTime, Local, Utc};
use serde::Serialize;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

/// Every file a run may contain (docs/run-format.md). The zip holds only
/// these, so a stray file in the folder (PresentMon's unfiltered CSV, say)
/// can never be uploaded by mistake.
pub const RUN_FILES: [&str; 9] = [
    "manifest.json",
    "specs.json",
    "events.json",
    "events_all.json",
    "disks.json",
    "presentmon.csv",
    "sensors.csv",
    "sensors_raw.json",
    "collector.log",
];

/// `PCDoctor-run-20261114-180000` for a run started at 18:00:00 local time.
pub fn run_name(started: &DateTime<Local>) -> String {
    format!("PCDoctor-run-{}", started.format("%Y%m%d-%H%M%S"))
}

/// `2026-11-14T17:00:00Z`: UTC, ISO 8601, to the second.
pub fn iso_utc(time: &DateTime<Utc>) -> String {
    time.format("%Y-%m-%dT%H:%M:%SZ").to_string()
}

/// Pretty JSON, UTF-8 without a byte-order mark.
pub fn write_json<T: Serialize>(path: &Path, value: &T) -> io::Result<()> {
    let mut writer = BufWriter::new(File::create(path)?);
    serde_json::to_writer_pretty(&mut writer, value)?;
    writer.write_all(b"\n")?;
    writer.flush()
}

/// Lines, each ended with a newline.
pub fn write_lines(path: &Path, lines: &[String]) -> io::Result<()> {
    let mut writer = BufWriter::new(File::create(path)?);
    for line in lines {
        writeln!(writer, "{line}")?;
    }
    writer.flush()
}

/// Zip the known run files found in `run_dir` into `zip_path`. Returns the
/// names that went in, in [`RUN_FILES`] order.
///
/// The zip is written as `<name>.zip.partial` and renamed when complete, so
/// a `.zip` is never a half-written one; on any error the partial file is
/// deleted.
pub fn zip_run(run_dir: &Path, zip_path: &Path) -> io::Result<Vec<String>> {
    let mut partial = zip_path.as_os_str().to_owned();
    partial.push(".partial");
    let partial = PathBuf::from(partial);
    let result = write_zip(run_dir, &partial).and_then(|added| {
        fs::rename(&partial, zip_path)?;
        Ok(added)
    });
    if result.is_err() {
        let _ = remove_if_exists(&partial);
    }
    result
}

fn write_zip(run_dir: &Path, zip_path: &Path) -> io::Result<Vec<String>> {
    let mut zip = ZipWriter::new(File::create(zip_path)?);
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
    let mut added = Vec::new();
    for name in RUN_FILES {
        let path = run_dir.join(name);
        if !path.is_file() {
            continue;
        }
        // Only the bare file name goes into the zip, never a folder path.
        zip.start_file(name, options).map_err(io::Error::other)?;
        io::copy(&mut File::open(&path)?, &mut zip)?;
        added.push(name.to_string());
    }
    zip.finish().map_err(io::Error::other)?.sync_all()?;
    Ok(added)
}

/// Remove a file if it exists; a missing file is not an error.
pub fn remove_if_exists(path: &Path) -> io::Result<()> {
    match fs::remove_file(path) {
        Err(error) if error.kind() != io::ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;
    use std::io::Read;

    #[test]
    fn names_and_times_follow_the_powershell_collector() {
        let local = Local.with_ymd_and_hms(2026, 11, 14, 18, 5, 9).unwrap();
        assert_eq!(run_name(&local), "PCDoctor-run-20261114-180509");
        let utc = Utc.with_ymd_and_hms(2026, 11, 14, 17, 5, 9).unwrap();
        assert_eq!(iso_utc(&utc), "2026-11-14T17:05:09Z");
    }

    #[test]
    fn zips_only_known_files_at_the_top_level() {
        let dir = tempfile::tempdir().unwrap();
        let run = dir.path().join("PCDoctor-run-20261114-180509");
        fs::create_dir(&run).unwrap();
        write_json(
            &run.join("manifest.json"),
            &serde_json::json!({"schema_version": 1}),
        )
        .unwrap();
        write_lines(&run.join("sensors.csv"), &["elapsed_s".to_string()]).unwrap();
        fs::write(run.join("presentmon_raw.csv"), "Application\nchrome.exe\n").unwrap();

        let zip_path = dir.path().join("PCDoctor-run-20261114-180509.zip");
        let added = zip_run(&run, &zip_path).unwrap();
        assert_eq!(added, vec!["manifest.json", "sensors.csv"]);

        let mut archive = zip::ZipArchive::new(File::open(&zip_path).unwrap()).unwrap();
        let names: Vec<String> = archive
            .file_names()
            .map(|n| n.unwrap().to_string())
            .collect();
        assert_eq!(names.len(), 2);
        assert!(!names.iter().any(|n| n.contains('/') || n.contains("raw")));
        let mut text = String::new();
        archive
            .by_name("manifest.json")
            .unwrap()
            .read_to_string(&mut text)
            .unwrap();
        assert!(!text.starts_with('\u{feff}'));
        assert!(text.contains("\"schema_version\": 1"));
    }

    #[test]
    fn a_failed_zip_leaves_no_zip_and_no_partial_file() {
        let dir = tempfile::tempdir().unwrap();
        let run = dir.path().join("run");
        fs::create_dir(&run).unwrap();
        write_lines(&run.join("collector.log"), &["x".to_string()]).unwrap();
        // The zip's name is taken by a folder with something in it, so the
        // final rename fails after the zip was written.
        let zip_path = dir.path().join("run.zip");
        fs::create_dir(&zip_path).unwrap();
        fs::write(zip_path.join("keep"), "x").unwrap();
        assert!(zip_run(&run, &zip_path).is_err());
        assert!(!dir.path().join("run.zip.partial").exists());
        assert!(zip_path.join("keep").exists());
        // A folder that cannot be written to at all: nothing is left either.
        let nowhere = dir.path().join("missing").join("run.zip");
        assert!(zip_run(&run, &nowhere).is_err());
        assert!(!dir.path().join("missing").exists());
    }

    /// A file that is listed but cannot be read fails the zip part-way.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_read_error_part_way_removes_the_partial_zip() {
        let dir = tempfile::tempdir().unwrap();
        let run = dir.path().join("run");
        fs::create_dir(&run).unwrap();
        write_lines(&run.join("manifest.json"), &["{}".to_string()]).unwrap();
        // Reading /proc/self/mem from offset 0 fails (nothing is mapped there).
        std::os::unix::fs::symlink("/proc/self/mem", run.join("sensors.csv")).unwrap();
        let zip_path = dir.path().join("run.zip");
        assert!(zip_run(&run, &zip_path).is_err());
        assert!(!zip_path.exists());
        assert!(!dir.path().join("run.zip.partial").exists());
    }

    #[test]
    fn a_zip_replaces_no_partial_file_on_success() {
        let dir = tempfile::tempdir().unwrap();
        let run = dir.path().join("run");
        fs::create_dir(&run).unwrap();
        write_lines(&run.join("collector.log"), &["x".to_string()]).unwrap();
        let zip_path = dir.path().join("run.zip");
        assert_eq!(zip_run(&run, &zip_path).unwrap(), vec!["collector.log"]);
        assert!(zip_path.is_file());
        assert!(!dir.path().join("run.zip.partial").exists());
    }

    #[test]
    fn removing_a_missing_file_is_fine() {
        let dir = tempfile::tempdir().unwrap();
        remove_if_exists(&dir.path().join("nothing")).unwrap();
    }
}
