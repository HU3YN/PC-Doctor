//! Is a program signed by the publisher it should be? Asked before this
//! collector runs, as administrator, a program that lives where others could
//! replace it (nvidia-smi, PresentMon).
//!
//! The signature is checked by Windows PowerShell's `Get-AuthenticodeSignature`,
//! the same check the PowerShell collector makes: it understands both embedded
//! and catalog signatures, which a hand-written WinVerifyTrust call easily gets
//! wrong. The file's path reaches PowerShell through an environment variable,
//! never inside the command text.

use std::path::{Path, PathBuf};
use std::process::Command;

/// True when a certificate subject (as `Get-AuthenticodeSignature` prints it)
/// names the publisher as its CN or O. "CN=NVIDIA Corporation, O=NVIDIA
/// Corporation, L=Santa Clara, ..." matches "NVIDIA Corporation"; a subject
/// that merely contains the words elsewhere does not.
pub fn subject_names(subject: &str, publisher: &str) -> bool {
    subject.split(',').map(str::trim).any(|part| {
        part.split_once('=').is_some_and(|(key, value)| {
            matches!(key.trim(), "CN" | "O") && value.trim().trim_matches('"') == publisher
        })
    })
}

/// The subject of the Microsoft certificate that signs WHQL-certified
/// drivers and their files (current NVIDIA drivers' nvidia-smi.exe).
pub const WHQL_PUBLISHER: &str = "Microsoft Windows Hardware Compatibility Publisher";

/// What the check script answered: "Status|Subject|Company". An older answer
/// without the company field still parses, with an empty company.
#[derive(Debug, PartialEq, Eq)]
pub struct Answer<'a> {
    pub status: &'a str,
    pub subject: &'a str,
    pub company: &'a str,
}

/// Split the three-field answer. Only the first line counts; the subject
/// holds commas but never a '|'. None when there is no '|' at all.
pub fn parse_answer(answer: &str) -> Option<Answer<'_>> {
    let line = answer.lines().next()?.trim();
    let (status, rest) = line.split_once('|')?;
    let (subject, company) = rest.split_once('|').unwrap_or((rest, ""));
    Some(Answer {
        status: status.trim(),
        subject: subject.trim(),
        company: company.trim(),
    })
}

/// The signature check's answer: "Valid|<subject>[|<company>]" or something else.
pub fn signature_ok(answer: &str, publisher: &str) -> bool {
    parse_answer(answer).is_some_and(|a| a.status == "Valid" && subject_names(a.subject, publisher))
}

/// Valid signature by `publisher`, or a valid WHQL (Microsoft Windows
/// Hardware Compatibility Publisher) signature on a file whose version
/// resource names exactly `company`.
pub fn signature_ok_or_whql(answer: &str, publisher: &str, company: &str) -> bool {
    let Some(a) = parse_answer(answer) else {
        return false;
    };
    a.status == "Valid"
        && (subject_names(a.subject, publisher)
            || (subject_names(a.subject, WHQL_PUBLISHER) && a.company == company))
}

const CHECK_SCRIPT: &str = "$s = Get-AuthenticodeSignature -LiteralPath $env:PCDOCTOR_CHECK_FILE; \
     $subject = ''; if ($s.SignerCertificate) { $subject = $s.SignerCertificate.Subject }; \
     $company = ''; try { $company = (Get-Item -LiteralPath $env:PCDOCTOR_CHECK_FILE).VersionInfo.CompanyName } catch { }; \
     Write-Output ('{0}|{1}|{2}' -f $s.Status, $subject, $company)";

/// Windows PowerShell's answer about `file`: "Valid|<subject>|<company>", or the
/// reason it could not answer.
pub fn signature_answer(file: &Path) -> String {
    let Some(root) = std::env::var_os("SystemRoot") else {
        return "no SystemRoot".into();
    };
    let powershell = PathBuf::from(root).join(r"System32\WindowsPowerShell\v1.0\powershell.exe");
    let output = Command::new(powershell)
        .args(["-NoProfile", "-NonInteractive", "-Command", CHECK_SCRIPT])
        .env("PCDOCTOR_CHECK_FILE", file)
        // Started from PowerShell 7, Windows PowerShell would inherit its
        // module path, load 7's security module, fail, and answer nothing.
        // Without it, 5.1 uses its own modules.
        .env_remove("PSModulePath")
        .output();
    match output {
        Ok(output) if !output.stdout.is_empty() => String::from_utf8_lossy(&output.stdout).into(),
        Ok(output) => format!("no answer: {}", String::from_utf8_lossy(&output.stderr)),
        Err(error) => format!("could not start PowerShell: {error}"),
    }
}

/// Ask Windows PowerShell whether `file` has a valid signature from `publisher`.
pub fn signed_by(file: &Path, publisher: &str) -> bool {
    signature_ok(&signature_answer(file), publisher)
}

/// Like `signed_by`, but also accepts the WHQL publisher when the file's
/// CompanyName is exactly `company`.
pub fn signed_by_or_whql_company(file: &Path, publisher: &str, company: &str) -> bool {
    signature_ok_or_whql(&signature_answer(file), publisher, company)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NVIDIA: &str = "CN=NVIDIA Corporation, O=NVIDIA Corporation, L=Santa Clara, C=US";
    const WHQL: &str = "CN=Microsoft Windows Hardware Compatibility Publisher, O=Microsoft Corporation, L=Redmond, C=US";

    #[test]
    fn three_field_answers_and_whql() {
        let ok = |a: &str| signature_ok_or_whql(a, "NVIDIA Corporation", "NVIDIA Corporation");
        assert!(ok(&format!("Valid|{NVIDIA}|NVIDIA Corporation\r\n")));
        assert!(ok(&format!("Valid|{NVIDIA}|")));
        assert!(ok(&format!("Valid|{WHQL}|NVIDIA Corporation")));
        assert!(!ok(&format!("Valid|{WHQL}|Evil Inc")));
        assert!(!ok(&format!("Valid|{WHQL}|")));
        assert!(!ok(&format!("Valid|{WHQL}")));
        assert!(!ok(&format!("Valid|{WHQL}|NVIDIA Corporation Ltd")));
        assert!(!ok("NotSigned||NVIDIA Corporation"));
        assert!(!ok(&format!("HashMismatch|{WHQL}|NVIDIA Corporation")));
        assert!(!ok("garbage"));
        // Plain publisher check ignores the company; WHQL alone is not enough.
        assert!(signature_ok(
            &format!("Valid|{NVIDIA}|x"),
            "NVIDIA Corporation"
        ));
        assert!(!signature_ok(
            &format!("Valid|{WHQL}|NVIDIA Corporation"),
            "NVIDIA Corporation"
        ));
        // Old two-field answer still parses.
        assert_eq!(
            parse_answer("Valid|CN=A, O=B").unwrap(),
            Answer {
                status: "Valid",
                subject: "CN=A, O=B",
                company: ""
            }
        );
    }

    #[test]
    fn only_a_valid_signature_from_the_publisher_counts() {
        let nvidia =
            "CN=NVIDIA Corporation, O=NVIDIA Corporation, L=Santa Clara, S=California, C=US";
        assert!(signature_ok(
            &format!("Valid|{nvidia}\r\n"),
            "NVIDIA Corporation"
        ));
        assert!(!signature_ok(
            &format!("HashMismatch|{nvidia}"),
            "NVIDIA Corporation"
        ));
        assert!(!signature_ok("NotSigned|", "NVIDIA Corporation"));
        assert!(!signature_ok(
            "Valid|CN=Not NVIDIA Corporation Ltd",
            "NVIDIA Corporation"
        ));
        assert!(!signature_ok(
            "Valid|CN=Evil, OU=NVIDIA Corporation",
            "NVIDIA Corporation"
        ));
        assert!(!signature_ok("garbage", "NVIDIA Corporation"));
        assert!(subject_names(
            r#"CN="NVIDIA Corporation", C=US"#,
            "NVIDIA Corporation"
        ));
    }

    // The real check, on the Windows CI runner: a catalog-signed system file
    // (notepad.exe is signed through a Windows catalog, as nvidia-smi.exe in
    // System32 may be) passes for its publisher and fails for any other, and
    // an unsigned file fails.
    #[cfg(windows)]
    #[test]
    fn windows_checks_real_signatures() {
        let notepad =
            PathBuf::from(std::env::var_os("SystemRoot").unwrap()).join(r"System32\notepad.exe");
        let answer = signature_answer(&notepad);
        assert!(
            signed_by(&notepad, "Microsoft Corporation"),
            "PowerShell said: {answer:?}"
        );
        assert!(!signed_by(&notepad, "NVIDIA Corporation"));
        let folder = tempfile::tempdir().unwrap();
        let unsigned = folder.path().join("nvidia-smi.exe");
        std::fs::write(&unsigned, b"not a program").unwrap();
        assert!(!signed_by(&unsigned, "NVIDIA Corporation"));
        // A path with a quote and a $ cannot break out of the check.
        let odd = folder.path().join("a'b$c.exe");
        std::fs::write(&odd, b"x").unwrap();
        assert!(!signed_by(&odd, "Microsoft Corporation"));
    }
}
