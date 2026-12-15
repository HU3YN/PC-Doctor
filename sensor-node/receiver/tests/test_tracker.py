"""Sequence tracking: loss, duplicates, reordering, wrap-around and reboots."""

from __future__ import annotations

from case_sensor import tracker
from case_sensor.packet import Reading
from case_sensor.tracker import SequenceTracker

NODE = 0xA1B2C3D4


def reading(seq: int, node: int = NODE, uptime_ms: int | None = None) -> Reading:
    if uptime_ms is None:
        uptime_ms = 1000 + 1000 * (seq % 1_000_000)
    return Reading(node, seq, uptime_ms, 2500, 4000)


def feed(t: SequenceTracker, seqs: list[int], node: int = NODE) -> list[str]:
    return [t.handle(reading(s, node), arrival_s=float(i)).kind for i, s in enumerate(seqs)]


def test_clean_run_has_no_loss():
    t = SequenceTracker()
    kinds = feed(t, [0, 1, 2, 3, 4])
    assert kinds == ["first", "next", "next", "next", "next"]
    boot = t.boots[0]
    assert (boot.expected, boot.unique, boot.lost) == (5, 5, 0)


def test_gap_counts_as_loss():
    t = SequenceTracker()
    feed(t, [0, 1, 5, 6])
    result = t.handle(reading(9), 10.0)
    assert result.kind == tracker.GAP
    assert result.missing == 2
    boot = t.boots[0]
    assert boot.expected == 10
    assert boot.lost == 5  # 2, 3, 4, 7, 8


def test_duplicate_is_ignored():
    t = SequenceTracker()
    kinds = feed(t, [0, 1, 1, 2, 0])
    assert kinds == ["first", "next", "duplicate", "next", "duplicate"]
    boot = t.boots[0]
    assert boot.duplicates == 2
    assert boot.unique == 3
    assert boot.lost == 0


def test_late_packet_fills_its_gap():
    t = SequenceTracker()
    kinds = feed(t, [0, 1, 3, 2, 4])
    assert kinds == ["first", "next", "gap", "late", "next"]
    boot = t.boots[0]
    assert boot.reordered == 1
    assert boot.lost == 0


def test_late_packet_before_the_first_one_extends_the_span():
    t = SequenceTracker()
    kinds = feed(t, [10, 11, 9])
    assert kinds == ["first", "next", "late"]
    boot = t.boots[0]
    assert boot.first_seq == 9
    assert (boot.expected, boot.lost) == (3, 0)


def test_wrap_around_is_not_loss_or_reboot():
    top = 2**32 - 1
    t = SequenceTracker()
    kinds = feed(t, [top - 2, top - 1, top, 0, 1, 2])
    assert kinds == ["first", "next", "next", "next", "next", "next"]
    assert len(t.boots) == 1
    boot = t.boots[0]
    assert (boot.expected, boot.lost) == (6, 0)


def test_gap_and_reordering_across_the_wrap():
    top = 2**32 - 1
    t = SequenceTracker()
    kinds = feed(t, [top - 1, 1, top, 0])
    assert kinds == ["first", "gap", "late", "late"]
    boot = t.boots[0]
    assert (boot.expected, boot.unique, boot.lost, boot.reordered) == (4, 4, 0, 2)


def test_duplicate_across_the_wrap():
    top = 2**32 - 1
    t = SequenceTracker()
    assert feed(t, [top, 0, top]) == ["first", "next", "duplicate"]


def test_new_node_id_is_a_new_boot():
    t = SequenceTracker()
    feed(t, [0, 1, 2, 3])
    result = t.handle(reading(0, node=0x11111111), 5.0)
    assert result.kind == tracker.FIRST
    assert len(t.boots) == 2
    # Nothing is counted lost across the restart.
    assert sum(b.lost for b in t.boots) == 0


def test_same_id_restart_detected_by_seq_and_uptime_going_back():
    t = SequenceTracker()
    feed(t, list(range(5000, 5010)))
    result = t.handle(reading(0, uptime_ms=1500), 20.0)
    assert result.kind == tracker.FIRST
    assert len(t.boots) == 2


def test_very_old_packet_without_restart_is_ignored():
    t = SequenceTracker()
    feed(t, list(range(5000, 5010)))
    # Far behind but the node's clock did NOT go back: not a restart.
    result = t.handle(reading(10, uptime_ms=10**9), 20.0)
    assert result.kind == tracker.TOO_OLD
    assert len(t.boots) == 1


def test_sample_interval_uses_the_node_clock():
    t = SequenceTracker()
    for i, seq in enumerate([0, 1, 3, 4]):  # 2 lost
        t.handle(reading(seq, uptime_ms=500 + 250 * seq), arrival_s=float(i) * 7)
    boot = t.boots[0]
    assert boot.intervals == 4
    assert boot.node_elapsed_ms == 1000


def test_long_run_keeps_memory_bounded():
    t = SequenceTracker()
    for seq in range(3 * tracker.WINDOW):
        t.handle(reading(seq), float(seq))
    boot = t.boots[0]
    assert len(boot.seen) <= 2 * tracker.WINDOW
    assert boot.lost == 0


def test_huge_jump_is_held_back_and_does_not_count_as_loss():
    """One forged packet with the real node id and a far-ahead seq must not
    turn everything in between into 'lost'."""
    t = SequenceTracker()
    feed(t, [0, 1, 2, 3])
    result = t.handle(reading(3 + 10_000_000), 5.0)
    assert result.kind == tracker.SUSPICIOUS
    assert t.handle(reading(4), 6.0).kind == tracker.NEXT  # the real node carries on
    boot = t.boots[0]
    assert boot.suspicious == 1
    assert (boot.expected, boot.unique, boot.lost) == (5, 5, 0)
    assert boot.last_arrival_s == 6.0


def test_jump_limit_is_a_day_of_samples_at_the_measured_rate():
    t = SequenceTracker()
    feed(t, [0, 1])  # 1000 ms apart by the node's clock
    day = 24 * 60 * 60
    assert t.boots[0].max_jump() == day
    assert t.handle(reading(1 + day), 2.0).kind == tracker.GAP
    t2 = SequenceTracker()
    feed(t2, [0, 1])
    assert t2.handle(reading(2 + day), 2.0).kind == tracker.SUSPICIOUS


def test_jump_limit_cannot_be_pushed_far_by_a_forged_clock():
    t = SequenceTracker()
    t.handle(reading(0, uptime_ms=0), 0.0)
    t.handle(reading(1, uptime_ms=1), 1.0)  # claims 1 ms per sample
    assert t.boots[0].max_jump() == 24 * 60 * 60 * 1000 // tracker.MIN_INTERVAL_MS
    t.handle(reading(2, uptime_ms=4_000_000_000), 2.0)  # claims ages per sample
    assert t.boots[0].max_jump() == 24 * 60 * 60 * 1000 // tracker.MAX_INTERVAL_MS


def test_long_outage_is_accepted_once_the_stream_continues():
    """A real gap of more than a day: two packets in a row from the far side
    confirm it. Tracking carries on, and the gap is left out of the loss."""
    t = SequenceTracker()
    feed(t, [0, 1, 2])
    far = 2 + 200_000
    assert t.handle(reading(far), 3.0).kind == tracker.SUSPICIOUS
    assert t.handle(reading(far + 2), 4.0).kind == tracker.GAP  # far + 1 lost
    assert t.handle(reading(far + 3), 5.0).kind == tracker.NEXT
    boot = t.boots[0]
    assert boot.skipped == 200_000 - 1
    assert (boot.unique, boot.lost) == (6, 1)


def test_suspicious_packet_not_followed_up_is_forgotten():
    t = SequenceTracker()
    feed(t, [0, 1, 2])
    far = 2 + 200_000
    assert t.handle(reading(far), 3.0).kind == tracker.SUSPICIOUS
    assert t.handle(reading(3), 4.0).kind == tracker.NEXT  # real packet in between
    assert t.handle(reading(far + 1), 5.0).kind == tracker.SUSPICIOUS
    assert t.boots[0].skipped == 0


def test_number_of_boots_is_capped_and_least_recently_used_dropped():
    t = SequenceTracker(max_boots=4)
    t.handle(reading(0), 0.0)  # the real node
    for i in range(1, 100):
        t.handle(reading(0, node=i), float(i))  # forged ids
        t.handle(reading(i), float(i))  # the real node keeps sending
    assert len(t.boots) == 4
    assert t.boots_dropped == 96
    real = [b for b in t.boots if b.node_id == NODE]
    assert len(real) == 1
    assert (real[0].unique, real[0].lost) == (100, 0)


def test_default_boot_cap():
    t = SequenceTracker()
    for i in range(1000):
        t.handle(reading(0, node=i), float(i))
    assert len(t.boots) == tracker.MAX_BOOTS == 16
    assert t.boots_dropped == 1000 - 16
    # A dropped id that comes back starts afresh.
    assert t.handle(reading(1, node=0), 2000.0).kind == tracker.FIRST
