//! Live streaming: send frame times and sensor readings to PC Doctor while
//! the capture runs, so the master's Live page can show them.
//!
//! About once a second, everything new is POSTed to the session's samples
//! address as NDJSON, one JSON object per line:
//!
//! ```text
//! {"type":"frame","t":12.34,"ms":7.1}
//! {"type":"sensor","t":12.0,"values":{"cpu_temp_c":71.5}}
//! {"type":"end"}
//! ```
//!
//! Streaming is best effort. The run on disk is the record: if the server
//! cannot be reached, lines wait (up to a limit) and the capture carries on.
//! Only frame times and sensor values are sent - never program names, paths
//! or anything else from the PC.

use std::collections::VecDeque;
use std::net::IpAddr;
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use crate::sensors::{Column, Sample};

/// How often a batch goes out.
pub const SEND_EVERY: Duration = Duration::from_secs(1);
/// Lines kept while the server cannot be reached; the oldest go first.
const MAX_PENDING: usize = 20_000;
/// The server takes at most 5000 lines in one batch.
const MAX_BATCH_LINES: usize = 4_000;

/// Refuse a samples address that would send data in the clear across the
/// internet. Plain HTTP is allowed only to this PC or a private network.
/// The address is parsed the way the HTTP client parses it (the `url`
/// crate), so the host checked is the host connected to.
pub fn check_url(url: &str) -> Result<(), String> {
    let parsed = url::Url::parse(url.trim()).map_err(|e| format!("not a valid address ({e})"))?;
    let scheme = parsed.scheme();
    if scheme != "https" && scheme != "http" {
        return Err(
            "the live address must start with https:// (or http:// on your own network)".into(),
        );
    }
    // http://192.168.1.10:80@evil.example/ is a user name and a password for
    // evil.example. The samples address never carries either.
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err("the live address must not contain a user name or password".into());
    }
    let local = match parsed.host() {
        None => return Err("the live address has no host".into()),
        Some(url::Host::Domain(name)) => name == "localhost",
        Some(url::Host::Ipv4(ip)) => is_local_ip(IpAddr::V4(ip)),
        Some(url::Host::Ipv6(ip)) => is_local_ip(IpAddr::V6(ip)),
    };
    if scheme == "https" || local {
        Ok(())
    } else {
        Err(format!(
            "plain http:// is only allowed to this PC or a private network address, not \"{}\": use https://",
            parsed.host_str().unwrap_or("")
        ))
    }
}

fn is_local_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => ip.is_loopback() || ip.is_private() || ip.is_link_local(),
        // ::1, or a unique local address (fc00::/7).
        IpAddr::V6(ip) => ip.is_loopback() || (ip.segments()[0] & 0xfe00) == 0xfc00,
    }
}

/// Reads frame times out of the target's PresentMon rows.
#[derive(Debug, Default)]
pub struct FrameTimes {
    time_index: Option<usize>,
    ms_index: Option<usize>,
    /// Without a TimeInSeconds column, time is the running sum of frame times.
    running_seconds: f64,
}

impl FrameTimes {
    pub fn from_header(header: &str) -> Self {
        let columns: Vec<&str> = header
            .trim_start_matches('\u{feff}')
            .split(',')
            .map(str::trim)
            .collect();
        let find = |names: &[&str]| {
            names
                .iter()
                .find_map(|name| columns.iter().position(|c| c.eq_ignore_ascii_case(name)))
        };
        Self {
            time_index: find(&["TimeInSeconds"]),
            ms_index: find(&["MsBetweenPresents", "FrameTime"]),
            running_seconds: 0.0,
        }
    }

    /// `(seconds, frame time in ms)` for one kept row, if it has a usable one.
    pub fn read(&mut self, row: &str) -> Option<(f64, f64)> {
        let fields: Vec<&str> = row.split(',').collect();
        let ms: f64 = fields.get(self.ms_index?)?.trim().parse().ok()?;
        if !ms.is_finite() || ms <= 0.0 || ms > 3_600_000.0 {
            return None;
        }
        self.running_seconds += ms / 1000.0;
        let seconds = match self.time_index {
            Some(index) => fields.get(index)?.trim().parse().ok()?,
            None => self.running_seconds,
        };
        (0.0..86_400.0).contains(&seconds).then_some((seconds, ms))
    }
}

/// One line of the batch format.
fn frame_line(seconds: f64, ms: f64) -> String {
    format!(r#"{{"type":"frame","t":{seconds:.4},"ms":{ms:.4}}}"#)
}

fn sensor_line(seconds: f64, sample: &Sample) -> Option<String> {
    let values: Vec<String> = Column::ALL
        .iter()
        .filter_map(|column| {
            sample
                .get(*column)
                .map(|value| format!(r#""{}":{value:.2}"#, column.name()))
        })
        .collect();
    if values.is_empty() {
        return None;
    }
    Some(format!(
        r#"{{"type":"sensor","t":{seconds:.2},"values":{{{}}}}}"#,
        values.join(",")
    ))
}

/// What happened to one attempt to send.
#[derive(Debug, PartialEq, Eq)]
pub enum Sent {
    Nothing,
    Lines(usize),
    /// The server is unreachable or busy; the lines wait for the next try.
    Later(String),
    /// The session is gone (closed, expired, or a wrong address): stop.
    Stopped(String),
}

/// How long one request may take.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(3);
/// How long [`LiveSender::finish`] may take in all.
pub const FINISH_DEADLINE: Duration = Duration::from_secs(3);
/// While finishing, the pause before trying again after a failure.
const FINISH_RETRY_PAUSE: Duration = Duration::from_millis(500);
/// Outcomes kept for [`LiveSender::poll`]; more are not needed to warn once.
const MAX_EVENTS: usize = 64;

/// Add a line at the back; when the queue is full, drop the oldest first.
/// Returns true when a line was dropped.
fn push_bounded(queue: &mut VecDeque<String>, line: String, max: usize) -> bool {
    let dropped = queue.len() >= max;
    if dropped {
        queue.pop_front();
    }
    queue.push_back(line);
    dropped
}

/// The state the capture thread and the sending thread share.
#[derive(Default)]
struct State {
    lines: VecDeque<String>,
    /// The end line is queued: send the rest without waiting a second.
    finishing: bool,
    deadline: Option<Instant>,
    /// The capture side has gone or given up: the sending thread ends.
    closed: bool,
    stopped: bool,
    /// The sending thread has ended.
    done: bool,
    /// Lines in the request being sent now.
    in_flight: usize,
    /// `finish` ran out of time and counted every line not yet delivered,
    /// the request in flight included.
    given_up: bool,
    events: Vec<Sent>,
    lines_sent: u64,
    lines_dropped: u64,
    failures: u64,
}

impl State {
    fn event(&mut self, sent: Sent) {
        if self.events.len() < MAX_EVENTS {
            self.events.push(sent);
        }
    }
}

struct Shared {
    state: Mutex<State>,
    wake: Condvar,
}

impl Shared {
    fn lock(&self) -> MutexGuard<'_, State> {
        // A panic on the other thread must not stop the capture.
        self.state
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// Streams lines to the live session from a background thread, so the
/// capture loop never waits on the network. The capture thread only puts
/// lines in a bounded queue (the oldest go when it is full).
pub struct LiveSender {
    shared: Arc<Shared>,
}

impl LiveSender {
    pub fn new(url: &str) -> Result<Self, String> {
        check_url(url)?;
        let agent = ureq::AgentBuilder::new()
            .timeout(REQUEST_TIMEOUT)
            .redirects(0) // a redirect could carry the samples somewhere else
            .build();
        let shared = Arc::new(Shared {
            state: Mutex::new(State::default()),
            wake: Condvar::new(),
        });
        let worker = Arc::clone(&shared);
        let url = url.trim().to_string();
        std::thread::Builder::new()
            .name("live-sender".into())
            .spawn(move || run(&worker, &agent, &url))
            .map_err(|e| format!("cannot start the live view ({})", e.kind()))?;
        Ok(Self { shared })
    }

    pub fn is_stopped(&self) -> bool {
        self.shared.lock().stopped
    }

    pub fn lines_sent(&self) -> u64 {
        self.shared.lock().lines_sent
    }

    pub fn lines_dropped(&self) -> u64 {
        self.shared.lock().lines_dropped
    }

    pub fn failures(&self) -> u64 {
        self.shared.lock().failures
    }

    /// Lines waiting to be sent.
    pub fn pending(&self) -> usize {
        self.shared.lock().lines.len()
    }

    fn push(&self, line: String) {
        let mut state = self.shared.lock();
        if state.stopped || state.closed {
            return;
        }
        let was_empty = state.lines.is_empty();
        if push_bounded(&mut state.lines, line, MAX_PENDING) {
            state.lines_dropped += 1;
        }
        if was_empty {
            // Only on the first line: the sending thread need not wake for
            // every frame.
            self.shared.wake.notify_all();
        }
    }

    pub fn frame(&self, seconds: f64, ms: f64) {
        self.push(frame_line(seconds, ms));
    }

    pub fn sensors(&self, seconds: f64, sample: &Sample) {
        if let Some(line) = sensor_line(seconds, sample) {
            self.push(line);
        }
    }

    /// What the sending thread did since the last call. Never waits.
    pub fn poll(&self) -> Vec<Sent> {
        std::mem::take(&mut self.shared.lock().events)
    }

    /// Mark the end and send everything left, waiting at most `deadline` in
    /// all. Lines still waiting then are counted as not delivered. Returns
    /// the stop reason if the session ended, the last failure if lines were
    /// left, or the lines sent since the last [`poll`](Self::poll).
    pub fn finish(&self, deadline: Duration) -> Sent {
        let end = Instant::now() + deadline;
        let mut state = self.shared.lock();
        if !state.stopped && !state.closed {
            push_bounded(
                &mut state.lines,
                r#"{"type":"end"}"#.to_string(),
                MAX_PENDING,
            );
            state.finishing = true;
            state.deadline = Some(end);
            self.shared.wake.notify_all();
        }
        while !state.done {
            let now = Instant::now();
            if now >= end {
                break;
            }
            state = self
                .shared
                .wake
                .wait_timeout(state, end - now)
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .0;
        }
        // Give up on what is left, the request in flight included (if it
        // gets through after all, the sending thread corrects the counts).
        let left = (state.lines.len() + state.in_flight) as u64;
        state.lines_dropped += left;
        state.lines.clear();
        state.closed = true;
        state.given_up = true;
        self.shared.wake.notify_all();
        let events = std::mem::take(&mut state.events);
        let mut sent = 0;
        let mut last_failure = None;
        for event in events {
            match event {
                Sent::Stopped(reason) => return Sent::Stopped(reason),
                Sent::Lines(count) => sent += count,
                Sent::Later(reason) => last_failure = Some(reason),
                Sent::Nothing => {}
            }
        }
        if left > 0 || !state.done {
            let reason = last_failure.unwrap_or_else(|| {
                format!(
                    "no answer within {} s at the end",
                    deadline.as_secs_f64().round()
                )
            });
            return Sent::Later(reason);
        }
        if sent > 0 {
            Sent::Lines(sent)
        } else {
            Sent::Nothing
        }
    }
}

impl Drop for LiveSender {
    fn drop(&mut self) {
        // Ends the sending thread without waiting for it.
        self.shared.lock().closed = true;
        self.shared.wake.notify_all();
    }
}

/// What one request gave.
enum Outcome {
    Delivered,
    /// The session has ended or the address is wrong.
    Gone(u16),
    /// The server could not use this batch at all: do not resend it.
    Refused,
    /// Unreachable or busy: try again later.
    Retry(String),
}

fn post(agent: &ureq::Agent, url: &str, lines: &[String], timeout: Duration) -> Outcome {
    let answer = agent
        .post(url)
        .timeout(timeout)
        .set("Content-Type", "application/x-ndjson")
        .send_string(&lines.join("\n"));
    match answer {
        Ok(_) => Outcome::Delivered,
        Err(ureq::Error::Status(code @ (404 | 401 | 403), _)) => Outcome::Gone(code),
        Err(ureq::Error::Status(400, _)) => Outcome::Refused,
        Err(ureq::Error::Status(code, _)) => Outcome::Retry(format!("HTTP {code}")),
        Err(ureq::Error::Transport(transport)) => Outcome::Retry(format!("{:?}", transport.kind())),
    }
}

/// The sending thread: about once a second, take up to a batch of lines off
/// the queue and POST them. Ends when the session is gone, when everything
/// is sent after `finish`, or when the capture side closes it.
fn run(shared: &Shared, agent: &ureq::Agent, url: &str) {
    let mut last_attempt: Option<Instant> = None;
    let mut last_ok = true;
    loop {
        let (batch, timeout) = {
            let mut state = shared.lock();
            loop {
                let now = Instant::now();
                let past_deadline = state.deadline.is_some_and(|d| now >= d);
                if state.closed
                    || state.stopped
                    || (state.finishing && (state.lines.is_empty() || past_deadline))
                {
                    state.done = true;
                    shared.wake.notify_all();
                    return;
                }
                let pause = match (state.finishing, last_ok) {
                    (false, _) => SEND_EVERY,
                    (true, true) => Duration::ZERO,
                    (true, false) => FINISH_RETRY_PAUSE,
                };
                let next_try = last_attempt.map_or(now, |last| last + pause);
                if !state.lines.is_empty() && now >= next_try {
                    break;
                }
                let mut wait = if state.lines.is_empty() {
                    SEND_EVERY
                } else {
                    next_try.saturating_duration_since(now)
                };
                if let Some(deadline) = state.deadline {
                    wait = wait.min(deadline.saturating_duration_since(now));
                }
                state = shared
                    .wake
                    .wait_timeout(state, wait)
                    .unwrap_or_else(|poisoned| poisoned.into_inner())
                    .0;
            }
            let count = state.lines.len().min(MAX_BATCH_LINES);
            let batch: Vec<String> = state.lines.drain(..count).collect();
            state.in_flight = count;
            let timeout = state.deadline.map_or(REQUEST_TIMEOUT, |deadline| {
                deadline
                    .saturating_duration_since(Instant::now())
                    .clamp(Duration::from_millis(1), REQUEST_TIMEOUT)
            });
            (batch, timeout)
        };
        last_attempt = Some(Instant::now());
        let outcome = post(agent, url, &batch, timeout);
        let mut state = shared.lock();
        let count = batch.len();
        state.in_flight = 0;
        last_ok = matches!(outcome, Outcome::Delivered);
        if state.given_up {
            // `finish` has counted these as not delivered already.
            if last_ok {
                state.lines_dropped -= count as u64;
                state.lines_sent += count as u64;
            }
            state.done = true;
            shared.wake.notify_all();
            return;
        }
        match outcome {
            Outcome::Delivered => {
                state.lines_sent += count as u64;
                state.event(Sent::Lines(count));
            }
            Outcome::Gone(code) => {
                state.stopped = true;
                state.lines_dropped += (count + state.lines.len()) as u64;
                state.lines.clear();
                state.event(Sent::Stopped(format!(
                    "the live session answered HTTP {code}: it has ended or the address is wrong"
                )));
            }
            Outcome::Refused => {
                state.lines_dropped += count as u64;
                state.failures += 1;
                state.event(Sent::Later("the server refused one batch".into()));
            }
            Outcome::Retry(reason) => {
                state.failures += 1;
                if state.closed {
                    // The capture side is gone (dropped without finish).
                    state.lines_dropped += count as u64;
                } else {
                    // Back at the front, in order; if new lines filled the
                    // queue meanwhile, the oldest (these) go first.
                    for line in batch.into_iter().rev() {
                        state.lines.push_front(line);
                    }
                    while state.lines.len() > MAX_PENDING {
                        state.lines.pop_front();
                        state.lines_dropped += 1;
                    }
                }
                state.event(Sent::Later(reason));
            }
        }
        shared.wake.notify_all();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::sync::mpsc;

    #[test]
    fn https_anywhere_http_only_nearby() {
        for ok in [
            "https://pcdoctor.example.com/api/live/k/samples",
            "http://localhost:8080/api/live/k/samples",
            "http://127.0.0.1:8080/x",
            "http://192.168.1.20:8080/x",
            "http://10.0.0.5/x",
            "http://172.16.4.2/x",
            "http://[::1]:8080/x",
            "HTTP://LOCALHOST/x",
            "http://[fd00::5]/x",
            "  https://pcdoctor.example.com/x  ",
        ] {
            assert!(check_url(ok).is_ok(), "{ok}");
        }
        for bad in [
            "http://pcdoctor.example.com/x",
            "http://8.8.8.8/x",
            "http://172.32.0.1/x",
            "ftp://localhost/x",
            "localhost:8080/x",
            "http://localhost.evil.example/x",
            // User info: the host connected to is the one after the '@'.
            "http://192.168.1.10:80@evil.example/x",
            "http://localhost@evil.example/x",
            "http://user:pass@192.168.1.10/x",
            "https://user@pcdoctor.example.com/x",
            "http:///x",
            "not a url",
        ] {
            assert!(check_url(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn frame_times_from_each_header_style() {
        let mut v2 = FrameTimes::from_header(
            "Application,ProcessID,TimeInSeconds,MsBetweenPresents,MsBetweenDisplayChange",
        );
        assert_eq!(v2.read("Game.exe,1,12.5,7.25,7.0"), Some((12.5, 7.25)));
        let mut v1 = FrameTimes::from_header("Application,TimeInSeconds,msBetweenPresents");
        assert_eq!(v1.read("Game.exe,3.0,16.6"), Some((3.0, 16.6)));
        // --v2_metrics has no TimeInSeconds: time is the running sum.
        let mut metrics = FrameTimes::from_header("\u{feff}Application,CPUStartTime,FrameTime");
        assert_eq!(metrics.read("Game.exe,100,10"), Some((0.01, 10.0)));
        assert_eq!(metrics.read("Game.exe,110,20"), Some((0.03, 20.0)));
    }

    #[test]
    fn unusable_rows_are_skipped() {
        let mut times = FrameTimes::from_header("Application,TimeInSeconds,MsBetweenPresents");
        for row in [
            "Game.exe,1.0,NA",
            "Game.exe,1.0,-3",
            "Game.exe,1.0,0",
            "Game.exe,1.0,inf",
            "Game.exe,1.0",
            "Game.exe,x,5",
        ] {
            assert_eq!(times.read(row), None, "{row}");
        }
        let mut unknown = FrameTimes::from_header("Application,Something");
        assert_eq!(unknown.read("Game.exe,5"), None);
    }

    #[test]
    fn sensor_lines_hold_only_readings() {
        let mut sample = Sample::default();
        assert_eq!(sensor_line(1.0, &sample), None);
        sample.set(Column::CpuTemp, Some(71.456));
        sample.set(Column::GpuLoad, Some(98.0));
        let line = sensor_line(2.5, &sample).unwrap();
        let parsed: serde_json::Value = serde_json::from_str(&line).unwrap();
        assert_eq!(parsed["type"], "sensor");
        assert_eq!(parsed["t"], 2.5);
        assert_eq!(parsed["values"]["cpu_temp_c"], 71.46);
        assert_eq!(parsed["values"]["gpu_load_pct"], 98.0);
        assert_eq!(parsed["values"].as_object().unwrap().len(), 2);
    }

    /// A one-shot HTTP server that answers each request with the next status
    /// and hands the request bodies to the test.
    fn server(statuses: Vec<u16>) -> (String, mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!(
            "http://{}/api/live/token/samples",
            listener.local_addr().unwrap()
        );
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for status in statuses {
                let (stream, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(stream);
                let mut length = 0usize;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line.trim().is_empty() {
                        break;
                    }
                    if let Some(value) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                        length = value.trim().parse().unwrap();
                    }
                }
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                tx.send(String::from_utf8(body).unwrap()).unwrap();
                let mut stream = reader.into_inner();
                let answer = format!(
                    "HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{{}}"
                );
                stream.write_all(answer.as_bytes()).unwrap();
            }
        });
        (url, rx)
    }

    /// Poll the sender until `done` says so, or fail after a few seconds.
    fn wait_for(sender: &LiveSender, mut done: impl FnMut(&[Sent]) -> bool) -> Vec<Sent> {
        let start = Instant::now();
        let mut seen = Vec::new();
        while start.elapsed() < Duration::from_secs(8) {
            seen.extend(sender.poll());
            if done(&seen) {
                return seen;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        panic!("timed out; saw {seen:?}");
    }

    #[test]
    fn sends_batches_and_ends() {
        let (url, bodies) = server(vec![200, 200, 200]);
        let sender = LiveSender::new(&url).unwrap();
        sender.frame(0.5, 7.0);
        sender.frame(0.51, 8.0);
        wait_for(&sender, |seen| {
            seen.iter().any(|s| matches!(s, Sent::Lines(_)))
        });
        sender.frame(0.52, 9.0);
        assert!(matches!(sender.finish(FINISH_DEADLINE), Sent::Lines(_)));
        let mut lines = Vec::new();
        while let Ok(body) = bodies.recv_timeout(Duration::from_millis(500)) {
            lines.extend(body.lines().map(str::to_string));
        }
        assert_eq!(lines.len(), 4, "{lines:?}");
        assert_eq!(lines[0], r#"{"type":"frame","t":0.5000,"ms":7.0000}"#);
        assert_eq!(lines[2], r#"{"type":"frame","t":0.5200,"ms":9.0000}"#);
        assert_eq!(lines[3], r#"{"type":"end"}"#);
        assert_eq!(sender.lines_sent(), 4);
        assert_eq!(sender.lines_dropped(), 0);
    }

    #[test]
    fn keeps_lines_while_the_server_is_busy_and_stops_when_the_session_is_gone() {
        let (url, bodies) = server(vec![503, 200, 404]);
        let sender = LiveSender::new(&url).unwrap();
        sender.frame(1.0, 7.0);
        let seen = wait_for(&sender, |seen| {
            seen.iter().any(|s| matches!(s, Sent::Lines(_)))
        });
        assert!(matches!(seen[0], Sent::Later(_)), "{seen:?}");
        assert_eq!(seen[1], Sent::Lines(1)); // the same line, resent
        sender.frame(2.0, 7.0);
        wait_for(&sender, |seen| {
            seen.iter().any(|s| matches!(s, Sent::Stopped(_)))
        });
        assert!(sender.is_stopped());
        sender.frame(3.0, 7.0); // ignored once stopped
        assert_eq!(sender.pending(), 0);
        assert_eq!(sender.finish(FINISH_DEADLINE), Sent::Nothing);
        let bodies: Vec<String> = bodies.iter().take(3).collect();
        assert_eq!(bodies[0], bodies[1]);
        assert_eq!(sender.failures(), 1);
    }

    #[test]
    fn a_server_that_never_answers_does_not_hold_up_the_capture() {
        // Accepts connections (the kernel completes them) but never replies.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!(
            "http://{}/api/live/token/samples",
            listener.local_addr().unwrap()
        );
        let sender = LiveSender::new(&url).unwrap();
        let start = Instant::now();
        let mut slowest = Duration::ZERO;
        let mut count = 0u64;
        while start.elapsed() < Duration::from_millis(1500) {
            let before = Instant::now();
            sender.frame(count as f64 / 1000.0, 7.0);
            slowest = slowest.max(before.elapsed());
            count += 1;
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(slowest < Duration::from_millis(100), "{slowest:?}");
        let before = Instant::now();
        let end = sender.finish(FINISH_DEADLINE);
        let took = before.elapsed();
        assert!(matches!(end, Sent::Later(_)), "{end:?}");
        assert!(
            took < FINISH_DEADLINE + Duration::from_millis(500),
            "{took:?}"
        );
        assert_eq!(sender.lines_sent(), 0);
        // Every line, the end line included, is counted as not delivered.
        assert_eq!(sender.lines_dropped(), count + 1);
        drop(listener);
    }

    #[test]
    fn a_full_queue_drops_the_oldest_lines() {
        let mut queue = VecDeque::new();
        for n in 0..3 {
            assert!(!push_bounded(&mut queue, n.to_string(), 3));
        }
        assert!(push_bounded(&mut queue, "3".into(), 3));
        assert!(push_bounded(&mut queue, "4".into(), 3));
        assert_eq!(queue, ["2", "3", "4"]);
    }

    #[test]
    fn plain_http_to_the_internet_is_refused_up_front() {
        assert!(LiveSender::new("http://pcdoctor.example.com/api/live/k/samples").is_err());
    }
}
