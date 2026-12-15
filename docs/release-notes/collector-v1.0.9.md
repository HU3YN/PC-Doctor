# Collector v1.0.9 - release notes

The release workflow appends this file, below the line, to the notes it
writes (SHA-256, verify command, bundled tools).

---

## What changed since 1.0.8

Fixes from an independent review of 1.0.8 (2026-12-15).

- Event messages keep no file names. A file-system corruption event (Ntfs
  55) can name the damaged file, for example
  `"\Users\John\Documents\Tax 2025.pdf"`, without a drive letter or as
  `\Device\HarddiskVolume3\...`, which the scrub missed: it removed only user
  folders that start with a drive letter. Now every file or folder path in
  text taken from Windows becomes `<path>` (quoted or not, UNC and `\\?\`
  paths too), and the rest of the message stays. Disk and device names such
  as `\Device\Harddisk1\DR1`, which the diagnosis reads the disk number
  from, drive roots, volume names and System32 paths are kept.
- As administrator, PowerShell modules load only from Windows' own folder
  and Program Files. Before, the first place Windows PowerShell looked was
  the user's `Documents\WindowsPowerShell\Modules`, so a module put there by
  a program running without administrator rights, named like one the
  collector uses, could have loaded into the elevated collector. The usual
  module path is put back before the script ends.
- Sending a run to an https dashboard works on Windows PowerShell 5.1
  without the PC's strong-crypto setting: the upload now offers TLS 1.2 (and
  TLS 1.3 on Windows 11 and Server 2022). Before, it could offer only SSL 3
  and TLS 1.0, which servers refuse.
- The signature check on programs run as administrator (PresentMon,
  nvidia-smi, the PawnIO installer) compares the certificate's CN and O
  fields exactly, with case. Before, a pattern over the whole subject could
  also match inside another quoted field, such as
  `O="Foo, CN=Intel Corporation"`.
- Not in the collector zip, the PC Doctor window of the portable dashboard:
  Quit and the switch to the local network no longer fail when the server
  process has already ended.
