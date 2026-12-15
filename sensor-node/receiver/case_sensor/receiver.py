"""Listen for case-sensor packets, write them to CSV, and keep the score.

The work is split in two so it can be tested without a network:

* Receiver.handle_datagram() takes the bytes of one datagram and the time it
  arrived, and does everything: check, track, write the CSV row.
* listen() is the thin loop that reads datagrams off a UDP socket and hands
  them over.
"""

from __future__ import annotations

import csv
import errno
import socket
import threading
import time
from collections import Counter
from dataclasses import dataclass
from typing import TextIO

from . import tracker
from .packet import PacketError, Reading, decode

# node_id is last so a reader that goes by column position still finds the
# first three where they always were.
CSV_HEADER = ["elapsed_s", "case_temp_c", "case_humidity_pct", "node_id"]

# What the firmware can send. Its SHT31 conversion maps the sensor's 16-bit
# raw values onto exactly -45..130 degC and 0..100 %RH (the datasheet
# formulas), so anything outside is not from our node and is rejected.
TEMP_RANGE_CENTI_C = (-4500, 13000)
HUMIDITY_RANGE_CENTI_PCT = (0, 10000)

# Big enough for any UDP datagram. With a smaller buffer Windows raises an
# error for a datagram that does not fit (WinError 10040) instead of cutting
# it short as Linux does.
RECV_BUFFER = 65535

# WSAEMSGSIZE: the Windows error for "datagram bigger than the buffer".
_WSAEMSGSIZE = 10040


@dataclass(frozen=True)
class Summary:
    """The numbers printed at the end of a run."""

    duration_s: float
    packets: int  # valid packets, duplicates included
    unique: int  # distinct samples received
    duplicates: int
    reordered: int
    too_old: int
    expected: int  # samples the node took, judging by the sequence numbers
    lost: int
    rejected: dict[str, int]  # reason -> count
    boots: int  # distinct node runs (a restart picks a new node id)
    boots_dropped: int  # boots forgotten to keep the number tracked bounded
    suspicious: int  # jumps of more than a day ahead, held back
    skipped: int  # samples in confirmed long jumps, left out of the loss figure
    sample_interval_ms: float | None  # by the node's own clock
    arrival_span_s: float  # first to last packet of each boot, added up

    @property
    def loss_pct(self) -> float | None:
        if self.expected == 0:
            return None
        return 100.0 * self.lost / self.expected

    @property
    def sample_rate_hz(self) -> float | None:
        if not self.sample_interval_ms:
            return None
        return 1000.0 / self.sample_interval_ms

    @property
    def receive_rate_hz(self) -> float | None:
        """Packets that got through per second, by this computer's clock,
        between the first and last packet (so time spent waiting before the
        node started does not count). Roughly sample rate x (1 - loss)."""
        if self.arrival_span_s <= 0:
            return None
        return (self.unique - self.boots) / self.arrival_span_s

    def format(self) -> str:
        def maybe(value: float | None, fmt: str) -> str:
            return "n/a" if value is None else format(value, fmt)

        rejected = sum(self.rejected.values())
        reasons = ", ".join(f"{k} {v}" for k, v in sorted(self.rejected.items()))
        lines = [
            "Summary",
            f"  listened for       {self.duration_s:.1f} s",
            f"  packets            {self.packets} ({self.unique} unique samples)",
            f"  expected samples   {self.expected}",
            f"  lost               {self.lost}",
            f"  loss               {maybe(self.loss_pct, '.2f')} %",
            f"  duplicates         {self.duplicates}",
            f"  reordered          {self.reordered}",
            f"  rejected           {rejected}" + (f" ({reasons})" if reasons else ""),
            f"  node boots seen    {self.boots}",
            f"  sample rate        {maybe(self.sample_rate_hz, '.3f')} Hz (node clock)",
            f"  receive rate       {maybe(self.receive_rate_hz, '.3f')} Hz (this computer)",
        ]
        if self.too_old:
            lines.append(f"  too late to place  {self.too_old}")
        if self.suspicious:
            lines.append(f"  suspicious jumps   {self.suspicious} (held back, not counted as loss)")
        if self.skipped:
            lines.append(f"  long-gap samples   {self.skipped} (not counted either way)")
        if self.boots_dropped:
            lines.append(
                f"  boots dropped      {self.boots_dropped} (over {tracker.MAX_BOOTS}; "
                "their numbers are not in this summary)"
            )
        return "\n".join(lines)


class Receiver:
    """Checks, tracks and records datagrams. Not tied to a socket."""

    def __init__(
        self,
        csv_file: TextIO | None,
        start_s: float,
        allow_from: str | None = None,
        node_id: int | None = None,
    ) -> None:
        self.start_s = start_s
        self.allow_from = allow_from  # only accept datagrams from this address
        self.node_id = node_id  # only accept packets with this node id
        self.tracker = tracker.SequenceTracker()
        self.rejected: Counter[str] = Counter()
        self.packets = 0
        self._writer = None
        if csv_file is not None:
            self._writer = csv.writer(csv_file)
            self._writer.writerow(CSV_HEADER)

    def handle_datagram(self, data: bytes, arrival_s: float, sender: str | None = None) -> str:
        """Processes one datagram and returns a one-line description of it.
        `sender` is the source IP address, checked against allow_from."""
        if self.allow_from is not None and sender != self.allow_from:
            self.rejected["sender"] += 1
            return f"rejected (sender): not from {self.allow_from}"
        try:
            reading = decode(data)
        except PacketError as error:
            self.rejected[error.reason] += 1
            return f"rejected ({error.reason}): {error}"
        if self.node_id is not None and reading.node_id != self.node_id:
            self.rejected["node_id"] += 1
            return f"rejected (node_id): node {reading.node_id:08x}, want {self.node_id:08x}"
        problem = out_of_range(reading)
        if problem:
            self.rejected["range"] += 1
            return f"rejected (range): {problem}"

        self.packets += 1
        result = self.tracker.handle(reading, arrival_s)
        if result.kind == tracker.SUSPICIOUS:
            return (
                f"seq={reading.seq} jumps {result.missing + 1} ahead, more than a day "
                "of samples: held back, ignored"
            )
        if result.kind in (tracker.DUPLICATE, tracker.TOO_OLD):
            return f"seq={reading.seq} {result.kind}, ignored"

        elapsed_s = arrival_s - self.start_s
        self._write_row(elapsed_s, reading)
        return describe(reading, result)

    def _write_row(self, elapsed_s: float, reading: Reading) -> None:
        if self._writer is None:
            return
        temp = reading.temp_c
        humidity = reading.humidity_pct
        # A failed sensor read leaves the field empty rather than writing 0,
        # which would look like a real (and alarming) reading.
        self._writer.writerow(
            [
                f"{elapsed_s:.3f}",
                "" if temp is None else f"{temp:.2f}",
                "" if humidity is None else f"{humidity:.2f}",
                f"{reading.node_id:08x}",
            ]
        )

    def summary(self, now_s: float) -> Summary:
        boots = self.tracker.boots
        # Sample interval by the node's clock: all the time covered, divided
        # by all the intervals covered, over every boot together.
        intervals = sum(b.intervals for b in boots)
        node_ms = sum(b.node_elapsed_ms for b in boots)
        interval_ms = node_ms / intervals if intervals else None
        return Summary(
            duration_s=now_s - self.start_s,
            packets=self.packets,
            unique=sum(b.unique for b in boots),
            duplicates=sum(b.duplicates for b in boots),
            reordered=sum(b.reordered for b in boots),
            too_old=sum(b.too_old for b in boots),
            suspicious=sum(b.suspicious for b in boots),
            skipped=sum(b.skipped for b in boots),
            expected=sum(b.expected for b in boots),
            lost=sum(b.lost for b in boots),
            rejected=dict(self.rejected),
            boots=len(boots),
            boots_dropped=self.tracker.boots_dropped,
            sample_interval_ms=interval_ms,
            arrival_span_s=sum(b.last_arrival_s - b.first_arrival_s for b in boots),
        )


def out_of_range(reading: Reading) -> str | None:
    """Why a valid-looking packet holds a value the node cannot send, or None.
    Only fields flagged as real are checked; a failed read sends 0."""
    if reading.temp_c is not None:
        low, high = TEMP_RANGE_CENTI_C
        if not low <= reading.temp_centi_c <= high:
            return f"temperature {reading.temp_c:.2f} C is outside -45..130 C"
    if reading.humidity_pct is not None:
        low, high = HUMIDITY_RANGE_CENTI_PCT
        if not low <= reading.humidity_centi_pct <= high:
            return f"humidity {reading.humidity_pct:.2f} % is outside 0..100 %"
    return None


def describe(reading: Reading, result: tracker.Result) -> str:
    """One line for the console, e.g. 'node 1a2b3c4d seq=12 31.25 C 40.10 %'."""
    temp = "no temp" if reading.temp_c is None else f"{reading.temp_c:.2f} C"
    humidity = "no humidity" if reading.humidity_pct is None else f"{reading.humidity_pct:.2f} %"
    line = f"node {reading.node_id:08x} seq={reading.seq} {temp} {humidity}"
    if result.kind == tracker.FIRST:
        line += "  <- new boot"
        if reading.seq != 0:
            line += f" (joined at seq {reading.seq}; earlier samples are not counted)"
    elif result.kind == tracker.GAP:
        line += f"  <- {result.missing} missing before this"
    elif result.kind == tracker.LATE:
        line += "  <- arrived late (reordered)"
    return line


def listen(
    host: str,
    port: int,
    csv_file: TextIO | None,
    duration_s: float | None = None,
    quiet: bool = False,
    ready: threading.Event | None = None,
    allow_from: str | None = None,
    node_id: int | None = None,
    sock: socket.socket | None = None,
) -> Summary:
    """Receives until duration_s has passed or Ctrl+C, then returns the summary.

    `ready`, if given, is set once the socket is bound (the tests use it to
    know when to start sending). `allow_from` and `node_id` are optional
    filters (see Receiver). `sock` lets a test hand in a stand-in socket.
    """
    if sock is None:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.bind((host, port))
        # Wake up twice a second even with no traffic, so a duration limit
        # is noticed and Ctrl+C works promptly on every OS.
        sock.settimeout(0.5)
        start = time.monotonic()
        receiver = Receiver(csv_file, start, allow_from=allow_from, node_id=node_id)
        if ready is not None:
            ready.set()
        if not quiet:
            print(f"Listening on UDP {host}:{port} - Ctrl+C to stop")
        try:
            while duration_s is None or time.monotonic() - start < duration_s:
                try:
                    data, (sender, _port) = sock.recvfrom(RECV_BUFFER)
                except TimeoutError:
                    continue
                except OSError as error:
                    if not is_too_big(error):
                        raise
                    # Windows: a datagram bigger than the buffer. Not ours
                    # (ours are 22 bytes), so count it and carry on.
                    receiver.rejected["length"] += 1
                    if not quiet:
                        print("rejected (length): datagram bigger than the receive buffer")
                    continue
                line = receiver.handle_datagram(data, time.monotonic(), sender)
                if csv_file is not None:
                    csv_file.flush()  # so a crash or Ctrl+C loses nothing
                if not quiet:
                    print(f"{sender}: {line}")
        except KeyboardInterrupt:
            pass
        return receiver.summary(time.monotonic())
    finally:
        sock.close()


def is_too_big(error: OSError) -> bool:
    """True for "datagram bigger than the buffer" on any OS."""
    return error.errno == errno.EMSGSIZE or getattr(error, "winerror", None) == _WSAEMSGSIZE
