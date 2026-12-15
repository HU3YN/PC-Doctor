//! Following a file while another program writes to it.
//!
//! PresentMon appends rows to its CSV as frames happen. We read whatever is new
//! every few hundred milliseconds. A read can end in the middle of a line (the
//! writer has not finished it yet), so bytes are kept in [`LineBuffer`] until
//! their newline arrives.

use std::fs::File;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

/// The longest line kept. PresentMon's rows are a few hundred bytes; a
/// longer "line" is not a row (a file with no newlines, say), so it is
/// dropped and counted instead of growing without limit.
pub const MAX_LINE_BYTES: usize = 64 * 1024;

/// Turns chunks of bytes into complete lines, holding back an unfinished one.
/// Each byte is looked at once, however the chunks are cut.
#[derive(Debug, Default)]
pub struct LineBuffer {
    /// The start of a line whose newline has not arrived yet.
    pending: Vec<u8>,
    /// The current line was too long: skip bytes until its newline.
    skipping: bool,
    /// Lines dropped for being longer than [`MAX_LINE_BYTES`].
    too_long: u64,
}

impl LineBuffer {
    pub fn new() -> Self {
        Self::default()
    }

    /// Add bytes; return every line they complete (without `\n` or `\r\n`).
    pub fn push(&mut self, mut bytes: &[u8]) -> Vec<String> {
        let mut lines = Vec::new();
        while let Some(newline) = bytes.iter().position(|&b| b == b'\n') {
            let piece = &bytes[..newline];
            bytes = &bytes[newline + 1..];
            if std::mem::take(&mut self.skipping) {
                continue; // the end of a line already dropped
            }
            if self.pending.len() + piece.len() > MAX_LINE_BYTES {
                self.too_long += 1;
                self.pending.clear();
                continue;
            }
            // Blank lines carry nothing, so they are skipped.
            let line = if self.pending.is_empty() {
                decode_line(piece)
            } else {
                self.pending.extend_from_slice(piece);
                let line = decode_line(&self.pending);
                self.pending.clear();
                line
            };
            if !line.is_empty() {
                lines.push(line);
            }
        }
        // What is left has no newline yet: keep it for the next push.
        if !self.skipping && !bytes.is_empty() {
            if self.pending.len() + bytes.len() > MAX_LINE_BYTES {
                self.too_long += 1;
                self.pending = Vec::new(); // give the memory back
                self.skipping = true;
            } else {
                self.pending.extend_from_slice(bytes);
            }
        }
        lines
    }

    /// True when bytes are waiting for their newline.
    pub fn has_partial(&self) -> bool {
        !self.pending.is_empty()
    }

    /// Lines dropped so far for being longer than [`MAX_LINE_BYTES`].
    pub fn too_long(&self) -> u64 {
        self.too_long
    }

    /// Take the unfinished last line, if any. Only call this once the writer
    /// has stopped: a line without a newline is then complete, just unterminated.
    pub fn take_partial(&mut self) -> Option<String> {
        self.skipping = false;
        if self.pending.is_empty() {
            return None;
        }
        let raw = std::mem::take(&mut self.pending);
        Some(decode_line(&raw)).filter(|line| !line.is_empty())
    }
}

/// Bytes -> text. PresentMon writes ASCII (or UTF-8); a stray invalid byte
/// becomes U+FFFD instead of failing the whole capture.
fn decode_line(raw: &[u8]) -> String {
    let raw = raw.strip_suffix(b"\r").unwrap_or(raw);
    String::from_utf8_lossy(raw).into_owned()
}

/// Reads new lines from a file that may not exist yet and may still grow.
#[derive(Debug)]
pub struct FileTail {
    path: PathBuf,
    file: Option<File>,
    buffer: LineBuffer,
    /// The last reason the file could not be opened, for the final report.
    last_open_error: Option<io::Error>,
}

impl FileTail {
    pub fn new(path: impl AsRef<Path>) -> Self {
        Self {
            path: path.as_ref().to_path_buf(),
            file: None,
            buffer: LineBuffer::new(),
            last_open_error: None,
        }
    }

    /// Read everything appended since the last call and return the complete
    /// lines. A file that cannot be opened yet gives no lines, not an error:
    /// PresentMon creates its file a moment after it starts, and on Windows the
    /// writer may hold it without read sharing until it exits (not verified on
    /// a real PC - see README), in which case everything is read at the end.
    pub fn poll(&mut self) -> io::Result<Vec<String>> {
        if self.file.is_none() {
            match File::open(&self.path) {
                Ok(file) => {
                    self.file = Some(file);
                    self.last_open_error = None;
                }
                Err(error) => {
                    self.last_open_error = Some(error);
                    return Ok(Vec::new());
                }
            }
        }
        let mut chunk = Vec::new();
        if let Some(file) = self.file.as_mut() {
            // read_to_end continues from where the previous read stopped, so
            // each byte is read exactly once.
            file.read_to_end(&mut chunk)?;
        }
        Ok(self.buffer.push(&chunk))
    }

    /// The last read. With `writer_finished`, an unterminated last line is
    /// returned too; without it (the file may still be written), it is dropped,
    /// because a half-written row would carry a truncated number.
    /// Fails if the file never could be opened.
    pub fn finish(&mut self, writer_finished: bool) -> io::Result<Vec<String>> {
        let mut lines = self.poll()?;
        if self.file.is_none() {
            return Err(self
                .last_open_error
                .take()
                .unwrap_or_else(|| io::Error::new(io::ErrorKind::NotFound, "file not found")));
        }
        if writer_finished {
            lines.extend(self.buffer.take_partial());
        }
        Ok(lines)
    }

    /// True once the file has been opened at least once.
    pub fn is_open(&self) -> bool {
        self.file.is_some()
    }

    /// True when an unfinished line is being held back.
    pub fn has_partial(&self) -> bool {
        self.buffer.has_partial()
    }

    /// Lines dropped for being longer than [`MAX_LINE_BYTES`].
    pub fn too_long(&self) -> u64 {
        self.buffer.too_long()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn holds_back_a_partial_line_until_its_newline() {
        let mut buffer = LineBuffer::new();
        assert_eq!(buffer.push(b"Application,Ms"), Vec::<String>::new());
        assert!(buffer.has_partial());
        assert_eq!(
            buffer.push(b"BetweenPresents\r\nGame.exe,7.1\r\nGa"),
            vec!["Application,MsBetweenPresents", "Game.exe,7.1"]
        );
        assert_eq!(buffer.push(b"me.exe,7.2\n"), vec!["Game.exe,7.2"]);
        assert!(!buffer.has_partial());
    }

    #[test]
    fn skips_empty_lines_and_handles_invalid_utf8() {
        let mut buffer = LineBuffer::new();
        let lines = buffer.push(b"a\n\n\r\nb\xff\n");
        assert_eq!(lines, vec!["a", "b\u{fffd}"]);
    }

    #[test]
    fn take_partial_returns_the_unterminated_tail_once() {
        let mut buffer = LineBuffer::new();
        buffer.push(b"x\nlast,7.5");
        assert_eq!(buffer.take_partial().as_deref(), Some("last,7.5"));
        assert_eq!(buffer.take_partial(), None);
    }

    #[test]
    fn an_overlong_line_is_dropped_and_counted() {
        let mut buffer = LineBuffer::new();
        let chunk = vec![b'x'; 10_000];
        // A line with no newline, arriving in pieces: held only up to the cap.
        for _ in 0..20 {
            assert!(buffer.push(&chunk).is_empty());
            assert!(buffer.pending.len() <= MAX_LINE_BYTES);
        }
        assert_eq!(buffer.too_long(), 1);
        assert!(!buffer.has_partial());
        // Its end is skipped; the lines after it come through.
        assert_eq!(buffer.push(b"xxx\nGame.exe,7.1\n"), vec!["Game.exe,7.1"]);
        // A too-long line inside one chunk is dropped too.
        let mut long = vec![b'y'; MAX_LINE_BYTES + 1];
        long.extend_from_slice(b"\nok\n");
        assert_eq!(buffer.push(&long), vec!["ok"]);
        assert_eq!(buffer.too_long(), 2);
        // Exactly the cap is still a line.
        let mut fits = vec![b'z'; MAX_LINE_BYTES];
        fits.push(b'\n');
        assert_eq!(buffer.push(&fits)[0].len(), MAX_LINE_BYTES);
        // The unterminated tail of a dropped line is not returned at the end.
        buffer.push(&vec![b'w'; MAX_LINE_BYTES + 1]);
        assert_eq!(buffer.take_partial(), None);
        assert_eq!(buffer.too_long(), 3);
    }

    #[test]
    fn many_small_pushes_without_a_newline_stay_linear() {
        // One byte at a time up to the cap: each push looks only at its own
        // byte (before, every push rescanned all the bytes held back).
        let mut buffer = LineBuffer::new();
        let start = std::time::Instant::now();
        for _ in 0..MAX_LINE_BYTES {
            assert!(buffer.push(b"a").is_empty());
        }
        assert_eq!(buffer.push(b"\n")[0].len(), MAX_LINE_BYTES);
        assert!(start.elapsed() < std::time::Duration::from_secs(2));
    }

    #[test]
    fn tails_a_growing_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("pm.csv");
        let mut tail = FileTail::new(&path);

        // Not created yet: no lines, no error.
        assert!(tail.poll().unwrap().is_empty());
        assert!(!tail.is_open());

        let mut writer = File::create(&path).unwrap();
        writer
            .write_all(b"Application,MsBetweenPresents\nGame.exe,7.")
            .unwrap();
        writer.flush().unwrap();
        assert_eq!(tail.poll().unwrap(), vec!["Application,MsBetweenPresents"]);
        assert!(tail.has_partial());

        writer.write_all(b"1\nGame.exe,7.3").unwrap();
        writer.flush().unwrap();
        assert_eq!(tail.poll().unwrap(), vec!["Game.exe,7.1"]);

        // The writer may still be busy: the half row is dropped...
        let mut copy = FileTail::new(&path);
        assert_eq!(copy.finish(false).unwrap().len(), 2);
        // ...but once it has exited, the unterminated row is complete data.
        assert_eq!(tail.finish(true).unwrap(), vec!["Game.exe,7.3"]);
    }

    #[test]
    fn finish_reports_a_file_that_never_appeared() {
        let dir = tempfile::tempdir().unwrap();
        let mut tail = FileTail::new(dir.path().join("missing.csv"));
        assert!(tail.finish(true).is_err());
    }
}
