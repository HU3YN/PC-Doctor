"""network.*: the PC Doctor network test's result in the manifest."""

from __future__ import annotations

import json
from typing import Any

from pcdoctor_analysis.loader import RunData
from pcdoctor_analysis.model import Severity, Thresholds
from pcdoctor_analysis.rules import all_rules, network, run_rules

T = Thresholds()


def target(name: str, kind: str, sent: int = 120, lost: int = 0, **fields: Any) -> dict[str, Any]:
    entry: dict[str, Any] = {
        "name": name,
        "kind": kind,
        "sent": sent,
        "received": sent - lost,
        "lost": lost,
        "loss_pct": round(lost * 100 / sent, 1) if sent else None,
        "min_ms": 1.0,
        "median_ms": 3.0 if kind == "gateway" else 15.0,
        "avg_ms": 4.0,
        "p95_ms": 8.0 if kind == "gateway" else 25.0,
        "max_ms": 20.0,
        "jitter_ms": 1.5 if kind == "gateway" else 3.0,
        "loss_bursts": 1 if lost else 0,
        "longest_loss_burst": lost,
        "lost_at_seconds": list(range(lost))[:100],
    }
    entry.update(fields)
    return entry


def net_run(
    router: dict[str, Any] | None = None,
    internet: list[dict[str, Any]] | None = None,
    adapter: dict[str, Any] | None = None,
    wifi: dict[str, Any] | None = None,
    started_at: str = "2026-12-16T10:00:00Z",
    **fields: Any,
) -> RunData:
    targets = []
    if router is not False:
        targets.append(router or target("router", "gateway"))
    targets += (
        internet
        if internet is not None
        else [
            target("1.1.1.1", "internet"),
            target("8.8.8.8", "internet"),
        ]
    )
    test: dict[str, Any] = {
        "requested_seconds": 120,
        "seconds": 120.4,
        "stopped_early": False,
        "interval_seconds": 1,
        "timeout_ms": 1500,
        "gateway_found": router is not False,
        "targets": targets,
        "dns": {
            "name": "www.msftconnecttest.com",
            "server": "router",
            "lookups": 5,
            "failed": 0,
            "times_ms": [12.0, 9.5, 10.1, 11.0, 9.9],
            "min_ms": 9.5,
            "median_ms": 10.1,
            "max_ms": 12.0,
        },
        "adapter": adapter
        or {
            "kind": "wifi",
            "description": "Intel(R) Wi-Fi 6E AX211 160MHz",
            "link_speed_mbps": 1201.0,
            "driver_version": "23.60.0.10",
            "driver_date": "2025-06-01",
            "driver_provider": "Intel",
            "virtual": False,
        },
        "wifi": wifi
        or {
            "read": True,
            "not_read_reason": None,
            "language": "english",
            "samples": 13,
            "samples_not_connected": 0,
            "signal_pct": 90,
            "signal_pct_min": 85,
            "signal_pct_avg": 88.0,
            "rssi_dbm": -45,
            "rssi_dbm_min": -48,
            "rssi_dbm_avg": -46.0,
            "band": "5 GHz",
            "band_from": "netsh",
            "channel": 44,
            "radio_type": "802.11ax",
            "receive_rate_mbps": 1201.0,
            "transmit_rate_mbps": 1201.0,
            "roams": 0,
        },
    }
    test.update(fields)
    return RunData(
        manifest={
            "schema_version": 1,
            "mode": "network_test",
            "started_at": started_at,
            "network_test": test,
        }
    )


def test_four_rules_are_registered():
    codes = {r.code for r in all_rules()}
    assert {
        "network.packet_loss",
        "network.high_latency",
        "network.weak_wifi",
        "network.old_adapter_driver",
    } <= codes


def test_no_network_test_means_not_checked():
    for function in (
        network.packet_loss,
        network.high_latency,
        network.weak_wifi,
        network.old_adapter_driver,
    ):
        assert function(RunData(), T) is None
        assert function(RunData(manifest={"network_test": [1]}), T) is None
        assert function(RunData(manifest={"network_test": "x"}), T) is None


def test_a_clean_test_is_a_note_with_the_numbers():
    run = net_run()
    (found,) = network.packet_loss(run, T)
    assert found.severity is Severity.INFO
    assert "router 3.0 ms" in found.title and "internet 15 ms" in found.title
    assert "120 seconds" in found.summary
    assert network.high_latency(run, T) == []
    assert network.weak_wifi(run, T) == []
    assert network.old_adapter_driver(run, T) == []


def test_loss_to_the_router_is_a_local_wifi_problem():
    run = net_run(router=target("router", "gateway", lost=6, longest_loss_burst=6))
    (found,) = network.packet_loss(run, T)
    assert found.severity is Severity.WARNING
    assert found.title == "5.0% of pings to the router were lost"
    assert "Wi-Fi signal" in found.summary and "6 seconds" in found.summary
    assert any("5 GHz" in step for step in found.next_checks)
    assert any("Ethernet cable" in step for step in found.next_checks)
    assert found.evidence["where"] == "Wi-Fi"


def test_heavy_loss_to_the_router_on_a_cable_is_critical_with_cable_steps():
    run = net_run(
        router=target("router", "gateway", lost=24),
        adapter={"kind": "ethernet", "description": "Realtek PCIe GbE", "driver_date": None},
    )
    (found,) = network.packet_loss(run, T)
    assert found.severity is Severity.CRITICAL
    assert "a cable" in found.summary
    assert any("another port" in step for step in found.next_checks)


def test_loss_only_to_the_internet_points_at_the_isp():
    run = net_run(
        internet=[target("1.1.1.1", "internet", lost=5), target("8.8.8.8", "internet", lost=4)]
    )
    (found,) = network.packet_loss(run, T)
    assert found.severity is Severity.WARNING
    assert "beyond the router" in found.summary
    assert any("call the ISP" in step for step in found.next_checks)
    assert found.evidence["where"] == "internet"


def test_one_public_host_dropping_pings_is_not_the_line():
    run = net_run(internet=[target("1.1.1.1", "internet", lost=60), target("8.8.8.8", "internet")])
    (found,) = network.packet_loss(run, T)
    assert found.severity is Severity.INFO


def test_no_router_found_says_it_cannot_tell_where():
    run = net_run(
        router=False,
        internet=[target("1.1.1.1", "internet", lost=6), target("8.8.8.8", "internet", lost=6)],
    )
    (found,) = network.packet_loss(run, T)
    assert "No router was found" in found.summary
    assert found.evidence["where"] == "unknown"


def test_nothing_answering_is_critical():
    run = net_run(
        router=target("router", "gateway", lost=120),
        internet=[target("1.1.1.1", "internet", lost=120), target("8.8.8.8", "internet", lost=120)],
    )
    (found,) = network.packet_loss(run, T)
    assert found.severity is Severity.CRITICAL
    assert found.title == "Nothing answered during the network test"


def test_a_short_test_is_not_judged():
    short = [target("1.1.1.1", "internet", sent=10, lost=5), target("8.8.8.8", "internet", sent=10)]
    run = net_run(router=target("router", "gateway", sent=10, lost=5), internet=short)
    assert network.packet_loss(run, T) is None
    assert network.high_latency(run, T) is None


def test_slow_router_replies_are_local():
    run = net_run(router=target("router", "gateway", median_ms=45.0, p95_ms=180.0))
    (found,) = network.high_latency(run, T)
    assert found.severity is Severity.WARNING
    assert "median 45 ms" in found.title and "180 ms" in found.title
    assert found.evidence["where"] == "local"


def test_slow_internet_with_a_quick_router_is_the_line():
    run = net_run(
        internet=[
            target("1.1.1.1", "internet", median_ms=140.0, p95_ms=400.0, jitter_ms=45.0),
            target("8.8.8.8", "internet", median_ms=150.0, p95_ms=420.0, jitter_ms=50.0),
        ]
    )
    (found,) = network.high_latency(run, T)
    assert "median 140 ms" in found.title
    assert "jitter 45 ms" in found.title
    assert "bufferbloat" in found.summary
    assert found.evidence["where"] == "internet"


def test_router_jitter_alone_is_reported():
    run = net_run(router=target("router", "gateway", jitter_ms=25.0))
    (found,) = network.high_latency(run, T)
    assert "jitter 25 ms" in found.title


def test_weak_wifi_by_signal_or_rssi():
    weak = net_run(
        wifi={
            "read": True,
            "signal_pct_avg": 32.0,
            "signal_pct_min": 20,
            "band": "2.4 GHz",
            "channel": 6,
            "language": "english",
        }
    )
    (found,) = network.weak_wifi(weak, T)
    assert found.severity is Severity.WARNING
    assert found.title == "Weak Wi-Fi signal (32% signal on 2.4 GHz channel 6)"
    assert "lowest 20%" in found.summary
    assert any("5G" in step for step in found.next_checks)
    by_rssi = net_run(wifi={"read": True, "signal_pct_avg": 55.0, "rssi_dbm_avg": -74.0})
    (found,) = network.weak_wifi(by_rssi, T)
    assert "-74 dBm" in found.title


def test_weak_wifi_not_checked_without_a_reading_or_on_a_cable():
    assert (
        network.weak_wifi(net_run(wifi={"read": False, "not_read_reason": "location_off"}), T)
        is None
    )
    cable = net_run(adapter={"kind": "ethernet"})
    assert network.weak_wifi(cable, T) is None
    junk = net_run(wifi={"read": True, "signal_pct_avg": 500, "rssi_dbm": "x"})
    assert network.weak_wifi(junk, T) is None


def test_old_wifi_driver_is_a_warning_and_old_ethernet_a_note():
    old = {
        "kind": "wifi",
        "description": "Intel Wireless-AC 9560",
        "driver_date": "2019-03-01",
        "driver_version": "20.70.0.5",
        "driver_provider": "Intel",
    }
    (found,) = network.old_adapter_driver(net_run(adapter=old), T)
    assert found.severity is Severity.WARNING
    assert found.title == "Network driver is 7 years old: Intel Wireless-AC 9560"
    assert found.evidence["age_months"] == 93
    (wired,) = network.old_adapter_driver(net_run(adapter={**old, "kind": "ethernet"}), T)
    assert wired.severity is Severity.INFO


def test_inbox_and_missing_driver_dates_are_not_judged():
    assert (
        network.old_adapter_driver(
            net_run(adapter={"kind": "wifi", "driver_date": "2006-06-21"}), T
        )
        is None
    )
    assert (
        network.old_adapter_driver(net_run(adapter={"kind": "wifi", "driver_date": "soon"}), T)
        is None
    )
    assert network.old_adapter_driver(net_run(started_at=""), T) is None


def test_junk_values_never_crash_and_never_judge():
    for junk in (None, True, "12", -1, 1e999, [1], {"a": 1}):
        router = {**target("router", "gateway"), "sent": junk, "lost": junk, "median_ms": junk}
        run = net_run(
            router=router,
            internet=[{**target("1.1.1.1", "internet"), "sent": junk}],
            seconds=junk,
        )
        assert network.packet_loss(run, T) is None
        assert network.high_latency(run, T) is None
    # lost greater than sent is not a real target
    bad = net_run(router=target("router", "gateway", sent=40, lost=50), internet=[])
    assert network.packet_loss(bad, T) is None


def test_a_full_run_through_the_engine_and_json():
    run = net_run(router=target("router", "gateway", lost=6))
    findings, checks, errors = run_rules(run)
    assert not errors
    codes = {f.code for f in findings}
    assert "network.packet_loss" in codes
    statuses = {c.code: c.status for c in checks}
    assert statuses["network.weak_wifi"] == "passed"
    json.dumps([f.to_dict() for f in findings])


def test_a_router_that_never_answers_pings_is_not_blamed():
    run = net_run(router=target("router", "gateway", lost=120))
    (found,) = network.packet_loss(run, T)
    assert found.severity is Severity.INFO
    assert found.evidence["router_answers_pings"] is False
    assert "router" not in found.evidence["targets"]


def test_the_internet_down_with_a_little_router_loss_is_the_line():
    # 3% lost to the router cannot explain every ping to the internet lost:
    # this was reported as a Wi-Fi warning that said not to blame the ISP.
    run = net_run(
        router=target("router", "gateway", lost=4),
        internet=[target("1.1.1.1", "internet", lost=120), target("8.8.8.8", "internet", lost=120)],
    )
    (found,) = network.packet_loss(run, T)
    assert found.severity is Severity.CRITICAL
    assert found.title == "100.0% of pings to the internet were lost"
    assert "beyond the router" in found.summary and "smaller loss" in found.summary
    assert found.evidence["where"] == "internet"
    # Loss of the same order on both sides is still the local link first.
    run = net_run(
        router=target("router", "gateway", lost=6),
        internet=[target("1.1.1.1", "internet", lost=9), target("8.8.8.8", "internet", lost=9)],
    )
    (found,) = network.packet_loss(run, T)
    assert found.title == "5.0% of pings to the router were lost"


def test_a_router_that_ignores_pings_is_not_called_missing():
    silent = target("router", "gateway", lost=120)
    run = net_run(
        router=silent,
        internet=[target("1.1.1.1", "internet", lost=12), target("8.8.8.8", "internet", lost=12)],
    )
    (found,) = network.packet_loss(run, T)
    assert "No router was found" not in found.summary
    assert "does not answer pings" in found.summary
    run = net_run(
        router=silent,
        internet=[
            target("1.1.1.1", "internet", median_ms=150.0),
            target("8.8.8.8", "internet", median_ms=150.0),
        ],
    )
    (found,) = network.high_latency(run, T)
    assert "No router was found" not in found.summary
    assert "too few pings" in found.summary
