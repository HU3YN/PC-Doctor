"""Sequence-number bookkeeping: what was lost, duplicated or arrived late.

The node numbers every sample it TAKES (seq = 0, 1, 2, ...), whether or not
the packet gets sent, so a gap in the numbers the receiver sees is real lost
data. Four things make this less simple than "count the gaps":

* Wrap-around. seq is a uint32 and goes 4294967295 -> 0. All comparisons are
  done modulo 2**32: "b is ahead of a" means (b - a) % 2**32 is less than
  2**31. That is the usual serial-number trick (RFC 1982).
* Reordering. UDP can deliver 7 before 6. A packet behind the highest seq
  seen so far is a late arrival, not a reset, and it fills its gap back in.
* Duplicates. A network can deliver the same datagram twice. The receiver
  remembers the last WINDOW sequence numbers it saw so it can drop repeats.
* Reboots. The node picks a new random node_id at every boot, so a new id
  starts a new "boot" with its own count. In the 1-in-4-billion case that the
  id repeats, the seq jumping far back while uptime_ms also goes back is
  treated as a restart too.
* Packets that are not from the node. The CRC only catches damage, so any
  host on the network can send a valid-looking packet. Two limits keep that
  from doing much harm: at most MAX_BOOTS boots are tracked (the least
  recently heard one is dropped), and a jump ahead of more than a day of
  samples is held back as suspicious instead of being counted as loss.

Loss is worked out from the span rather than by adding up gaps, so a late
packet automatically stops counting as lost:

    expected = highest_seq - first_seq + 1      (modulo 2**32)
    lost     = expected - unique packets received
"""

from __future__ import annotations

from dataclasses import dataclass, field

from .packet import Reading

SEQ_MOD = 2**32
HALF = 2**31

# How many sequence numbers back we remember. At 1 sample a second this is
# over an hour, far more than any real network delays a packet.
WINDOW = 4096

# At most this many boots are tracked. A forged packet with a new node id
# would otherwise add a Boot that is never removed. A real measurement sees
# one boot, or a few if the node restarts.
MAX_BOOTS = 16

# A jump ahead of more than this much of the node's own time is suspicious:
# one forged packet with the real node id and a huge seq would otherwise make
# everything in between count as lost. A day is far longer than any Wi-Fi
# outage a measurement would sit through, and far shorter than a random
# 32-bit jump (on average about 2**30 samples, decades at 1 Hz).
MAX_JUMP_MS = 24 * 60 * 60 * 1000

# The jump limit uses the boot's sample interval as measured by the node's
# clock, held between these two so that packets with a forged uptime_ms
# cannot move the limit far. 50 ms is the fastest the firmware is meant to
# run (README: "do not go below about 50 ms"); a minute is far slower than
# anyone would set it. Until a boot has two samples, the fastest is assumed.
# So the limit is 1,440 to 1,728,000 samples; 86,400 at the default 1 Hz.
MIN_INTERVAL_MS = 50
MAX_INTERVAL_MS = 60_000

# What happened to one packet. The receiver writes a CSV row for every kind
# except DUPLICATE, TOO_OLD and SUSPICIOUS.
FIRST = "first"  # first packet of a new boot (new node id or restart)
NEXT = "next"  # exactly the next number - the normal case
GAP = "gap"  # ahead of the next number: the ones in between are missing
LATE = "late"  # behind the highest seen, not seen before: reordered
DUPLICATE = "duplicate"  # seen this number already
TOO_OLD = "too_old"  # so far behind that we cannot tell; ignored
SUSPICIOUS = "suspicious"  # jumped more than a day ahead; held back, ignored


def seq_distance(a: int, b: int) -> int:
    """How far b is ahead of a, counting through the wrap: 0 .. 2**32 - 1."""
    return (b - a) % SEQ_MOD


@dataclass
class Boot:
    """Everything known about one run of one node, from power-on to reset."""

    node_id: int
    first_seq: int
    highest_seq: int
    uptime_at_first_ms: int
    uptime_at_highest_ms: int
    first_arrival_s: float
    last_arrival_s: float
    unique: int = 1
    duplicates: int = 0
    reordered: int = 0
    too_old: int = 0
    suspicious: int = 0  # jumps of more than a day, held back
    skipped: int = 0  # samples in confirmed long jumps, not counted as lost
    seen: set[int] = field(default_factory=set)
    # The last suspicious packet (seq, uptime_ms). If the very next packet
    # follows on from it, the jump was real (a long outage) and is accepted.
    pending: tuple[int, int] | None = None
    last_used: int = 0  # tracker tick when this boot last got a packet

    @property
    def expected(self) -> int:
        """How many samples the node took between the first and the highest
        sequence number we received (both included), less any confirmed
        jump of more than a day, which is not counted either way."""
        return seq_distance(self.first_seq, self.highest_seq) + 1 - self.skipped

    @property
    def lost(self) -> int:
        return max(self.expected - self.unique, 0)

    @property
    def intervals(self) -> int:
        """Sample intervals between the first and highest seq: expected - 1."""
        return seq_distance(self.first_seq, self.highest_seq)

    @property
    def node_elapsed_ms(self) -> int:
        """Time between those two samples by the NODE's own clock (uptime_ms),
        so Wi-Fi delays do not affect it. Modulo 2**32 because uptime_ms
        wraps too, after about 49.7 days."""
        return (self.uptime_at_highest_ms - self.uptime_at_first_ms) % SEQ_MOD

    def max_jump(self) -> int:
        """The largest jump ahead that is taken at face value: a day of
        samples at this boot's measured interval, kept between
        MIN_INTERVAL_MS and MAX_INTERVAL_MS."""
        interval_ms = MIN_INTERVAL_MS
        if self.intervals:
            measured = self.node_elapsed_ms / self.intervals
            interval_ms = min(max(measured, MIN_INTERVAL_MS), MAX_INTERVAL_MS)
        return int(MAX_JUMP_MS / interval_ms)


@dataclass(frozen=True)
class Result:
    """What the tracker decided about one packet."""

    kind: str
    boot: Boot
    missing: int = 0  # for GAP and SUSPICIOUS: how many sequence numbers were skipped


class SequenceTracker:
    """Feed it every valid packet with handle(); it keeps one Boot per run."""

    def __init__(self, max_boots: int = MAX_BOOTS) -> None:
        self.boots: list[Boot] = []  # tracked boots, oldest first
        self._current: dict[int, Boot] = {}  # node_id -> its latest boot
        self.max_boots = max_boots
        self.boots_dropped = 0  # boots forgotten to stay under max_boots
        self._tick = 0

    def handle(self, reading: Reading, arrival_s: float) -> Result:
        self._tick += 1
        boot = self._current.get(reading.node_id)
        if boot is None:
            return Result(FIRST, self._start_boot(reading, arrival_s))

        boot.last_used = self._tick
        seq = reading.seq
        ahead = seq_distance(boot.highest_seq, seq)
        pending, boot.pending = boot.pending, None

        if boot.max_jump() < ahead < HALF:
            if pending is not None and 0 < seq_distance(pending[0], seq) < WINDOW:
                # Follows on from the last suspicious packet: the node really
                # was out of touch for that long. Accept both, and leave the
                # samples in between out of the loss figure (they cannot be
                # told apart from a forged jump).
                pending_seq, pending_uptime = pending
                boot.skipped += seq_distance(boot.highest_seq, pending_seq) - 1
                boot.unique += 1
                boot.highest_seq = pending_seq
                boot.uptime_at_highest_ms = pending_uptime
                self._remember(boot, pending_seq)
                ahead = seq_distance(pending_seq, seq)
            else:
                boot.suspicious += 1
                boot.pending = (seq, reading.uptime_ms)
                return Result(SUSPICIOUS, boot, missing=ahead - 1)

        boot.last_arrival_s = arrival_s
        if ahead == 0:
            boot.duplicates += 1
            return Result(DUPLICATE, boot)

        if ahead < HALF:
            # Newer than anything so far. ahead == 1 is the normal case.
            boot.unique += 1
            boot.highest_seq = seq
            boot.uptime_at_highest_ms = reading.uptime_ms
            self._remember(boot, seq)
            if ahead == 1:
                return Result(NEXT, boot)
            return Result(GAP, boot, missing=ahead - 1)

        # Behind the highest seen.
        behind = seq_distance(seq, boot.highest_seq)
        if behind < WINDOW:
            if seq in boot.seen:
                boot.duplicates += 1
                return Result(DUPLICATE, boot)
            boot.unique += 1
            boot.reordered += 1
            self._remember(boot, seq)
            if seq_distance(seq, boot.first_seq) < HALF:
                # Even older than the first packet we got: the span grows.
                boot.first_seq = seq
                boot.uptime_at_first_ms = reading.uptime_ms
            return Result(LATE, boot)

        if reading.uptime_ms < boot.uptime_at_highest_ms:
            # Far behind AND the node's clock went back: it restarted and,
            # against the odds, picked the same id.
            return Result(FIRST, self._start_boot(reading, arrival_s))

        boot.too_old += 1
        return Result(TOO_OLD, boot)

    def _start_boot(self, reading: Reading, arrival_s: float) -> Boot:
        boot = Boot(
            node_id=reading.node_id,
            first_seq=reading.seq,
            highest_seq=reading.seq,
            uptime_at_first_ms=reading.uptime_ms,
            uptime_at_highest_ms=reading.uptime_ms,
            first_arrival_s=arrival_s,
            last_arrival_s=arrival_s,
        )
        boot.seen.add(reading.seq)
        boot.last_used = self._tick
        self.boots.append(boot)
        self._current[reading.node_id] = boot
        while len(self.boots) > self.max_boots:
            self._drop_least_recently_used()
        return boot

    def _drop_least_recently_used(self) -> None:
        oldest = min(self.boots, key=lambda b: b.last_used)
        self.boots.remove(oldest)
        if self._current.get(oldest.node_id) is oldest:
            del self._current[oldest.node_id]
        self.boots_dropped += 1

    @staticmethod
    def _remember(boot: Boot, seq: int) -> None:
        boot.seen.add(seq)
        # Forget numbers that fell out of the window, but only now and then,
        # so this is not a full pass over the set for every packet.
        if len(boot.seen) > 2 * WINDOW:
            boot.seen = {s for s in boot.seen if seq_distance(s, boot.highest_seq) < WINDOW}
