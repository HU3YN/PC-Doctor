"""The PC Doctor network test (collector/Test-PCDoctorNetwork.ps1).

Its result is the manifest's optional ``network_test`` field
(docs/run-format.md): pings to the router (the default gateway) and to two
public hosts by IP address (1.1.1.1 and 8.8.8.8), once a second each; a few
DNS lookups; the adapter; and, for Wi-Fi, the signal read from netsh.

The key idea a technician uses: loss or delay to the router is a problem
inside the house (Wi-Fi signal, a cable, the adapter or its driver), while a
clean router with loss or delay to the internet points beyond it (the modem,
the line, the ISP). Every value is checked before use: a run is untrusted.

The thresholds are deliberately conservative, so a finding means something a
customer would notice. They are starting values from common practice, not
tuned against measured cases yet.
"""

from __future__ import annotations

import math
from typing import Any

from ..loader import RunData, parse_time
from ..model import Finding, Severity, Thresholds
from . import rule

# --- how much data a judgement needs
# At least half a minute of pings before loss is judged: one lost ping in 10
# is 10% and means nothing.
MIN_SENT = 30
# Replies needed before times and jitter are judged.
MIN_RECEIVED = 20

# --- packet loss (percent of pings sent)
# A healthy wired or Wi-Fi link loses no pings to the router, and at most a
# stray one to the internet. 2% is where video calls start to break up and
# games rubber-band; 10% makes most things feel broken.
LOSS_WARN_PCT = 2.0
LOSS_CRITICAL_PCT = 10.0

# --- latency (milliseconds)
# The router answers in 1-5 ms over a cable and usually under 10 ms over
# Wi-Fi. A median of 30 ms, or 1 ping in 20 over 100 ms, to a box in the same
# room means the Wi-Fi is congested or interfered with.
ROUTER_MEDIAN_MS = 30.0
ROUTER_P95_MS = 100.0
# Fibre and cable reach 1.1.1.1 and 8.8.8.8 in 5-30 ms, DSL and 4G in 20-60.
# A median of 100 ms on the better of the two (with a clean router) is a slow
# or overloaded line; a 95th percentile of 300 ms means regular spikes
# (often a full upload: "bufferbloat").
INTERNET_MEDIAN_MS = 100.0
INTERNET_P95_MS = 300.0

# --- jitter (average change between one reply and the next, ms)
# Calls and games want under about 30 ms of jitter; the router should stay
# far below that.
ROUTER_JITTER_MS = 20.0
INTERNET_JITTER_MS = 30.0

# --- Wi-Fi signal
# Windows' signal percentage under 40% (roughly -80 dBm and below) or an RSSI
# under -70 dBm is where speeds fall and connections drop.
WEAK_SIGNAL_PCT = 40.0
WEAK_RSSI_DBM = -70.0

# --- driver age
# Network drivers matter less than graphics drivers, so only a driver four
# years old or more is called out.
DRIVER_OLD_MONTHS = 48
# Every driver that ships inside Windows carries this date, whatever its age.
INBOX_DRIVER_DATE = (2006, 6, 21)

UPDATE_DRIVER = (
    "Update the network adapter's driver from the maker of the adapter or of the PC "
    "(Intel, Realtek, Killer, MediaTek, Qualcomm, or the laptop's support page), not "
    "only from Windows Update."
)
WIFI_SIGNAL_STEPS = [
    "Test again next to the router. If the problem goes away there, it is the distance "
    "or walls: move the router to a central, open spot, or add a mesh point or access "
    "point (an extender halves the speed).",
    "5 GHz is faster but reaches less far through walls; 2.4 GHz reaches further but is "
    "slower and more crowded. Near the router use 5 GHz; far away 2.4 GHz may hold the "
    "connection better.",
]
CABLE_STEP = (
    "Try an Ethernet cable from the PC to the router. If the problem goes away on the "
    "cable, it is the Wi-Fi (signal, interference or the adapter), not the line."
)


def _number(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    try:
        value = float(value)
    except OverflowError:
        return None
    return value if math.isfinite(value) else None


def _count(value: Any) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int) or not 0 <= value <= 10**9:
        return None
    return value


def _text(value: Any, limit: int = 120) -> str | None:
    return value[:limit] if isinstance(value, str) and value.strip() else None


def _ms(value: float | None) -> str:
    if value is None:
        return "unknown"
    return f"{value:.0f} ms" if value >= 10 else f"{value:.1f} ms"


def read_network_test(run: RunData) -> dict[str, Any] | None:
    test = run.manifest.get("network_test") if run.manifest else None
    return test if isinstance(test, dict) else None


def _targets(test: dict[str, Any]) -> list[dict[str, Any]]:
    """The ping targets with clean numbers: name, kind ('gateway' or
    'internet'), sent, received, lost, loss_pct and the times."""
    out: list[dict[str, Any]] = []
    raw = test.get("targets")
    for entry in raw[:8] if isinstance(raw, list) else []:
        if not isinstance(entry, dict):
            continue
        kind = entry.get("kind")
        sent = _count(entry.get("sent"))
        lost = _count(entry.get("lost"))
        if kind not in ("gateway", "internet") or sent is None or lost is None or lost > sent:
            continue
        target: dict[str, Any] = {
            "name": _text(entry.get("name"), 40) or kind,
            "kind": kind,
            "sent": sent,
            "lost": lost,
            "received": sent - lost,
            "loss_pct": round(lost * 100 / sent, 1) if sent else None,
        }
        for key in ("min_ms", "median_ms", "p95_ms", "max_ms", "jitter_ms"):
            number = _number(entry.get(key))
            target[key] = number if number is not None and number >= 0 else None
        target["longest_loss_burst"] = _count(entry.get("longest_loss_burst"))
        out.append(target)
    return out


def _router(targets: list[dict[str, Any]]) -> dict[str, Any] | None:
    return next((t for t in targets if t["kind"] == "gateway"), None)


def _internet(targets: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [t for t in targets if t["kind"] == "internet"]


def _adapter(test: dict[str, Any]) -> dict[str, Any]:
    adapter = test.get("adapter")
    return adapter if isinstance(adapter, dict) else {}


def _wifi(test: dict[str, Any]) -> dict[str, Any] | None:
    wifi = test.get("wifi")
    if _adapter(test).get("kind") != "wifi" or not isinstance(wifi, dict):
        return None
    return wifi


def _is_wifi(test: dict[str, Any]) -> bool:
    return _adapter(test).get("kind") == "wifi"


def _summary_line(target: dict[str, Any]) -> str:
    label = "the router" if target["kind"] == "gateway" else target["name"]
    return (
        f"{label}: {target['lost']} of {target['sent']} lost ({target['loss_pct']}%), "
        f"median {_ms(target['median_ms'])}"
    )


def _numbers(targets: list[dict[str, Any]]) -> dict[str, Any]:
    return {
        t["name"]: {
            "sent": t["sent"],
            "lost": t["lost"],
            "loss_pct": t["loss_pct"],
            "median_ms": t["median_ms"],
            "p95_ms": t["p95_ms"],
            "jitter_ms": t["jitter_ms"],
        }
        for t in targets
    }


def _local_steps(test: dict[str, Any]) -> list[str]:
    if _is_wifi(test):
        return [
            *WIFI_SIGNAL_STEPS,
            CABLE_STEP,
            UPDATE_DRIVER,
            "Restart the router (power off for 30 seconds); a router that has run "
            "for months can drop Wi-Fi clients.",
        ]
    return [
        "Try another Ethernet cable and another port on the router; check the port "
        "lights on both ends.",
        UPDATE_DRIVER,
        "Restart the router (power off for 30 seconds).",
        "If it goes on, test with another PC on the same cable: if that one is fine, "
        "the PC's network adapter is the suspect.",
    ]


def _isp_steps(test: dict[str, Any]) -> list[str]:
    return [
        "Restart the modem and the router (power both off for 30 seconds, modem first "
        "back on), then test again.",
        "Check the modem's status lights (DSL/online/signal) and its cable to the wall; "
        "a loose or damaged line cable causes exactly this.",
        "If it goes on, call the ISP with these numbers: the loss and times to 1.1.1.1 "
        "and 8.8.8.8 against a clean router, the time of day, and how long the test "
        "ran. Ask them to check the line.",
    ]


@rule(
    "network.packet_loss",
    "network",
    "Network test: lost pings",
    "Pings are lost to the router (a problem inside the house: Wi-Fi signal, a cable, "
    "the adapter or its driver) or only to the internet (the modem, the line or the ISP). "
    "A clean test is a note with the numbers.",
    "a PC Doctor network test run",
)
def packet_loss(run: RunData, t: Thresholds) -> list[Finding] | None:
    test = read_network_test(run)
    if test is None:
        return None
    targets = _targets(test)
    router = _router(targets)
    internet = [x for x in _internet(targets) if x["sent"] >= MIN_SENT]
    if router is not None and router["sent"] < MIN_SENT:
        router = None
    # Some routers never answer pings. Not one reply from the router while
    # the internet beyond it answers means that, not a broken link.
    router_silent = (
        router is not None and router["received"] == 0 and any(x["received"] > 0 for x in internet)
    )
    if router_silent:
        router = None
    if router is None and not internet:
        return None
    judged = ([router] if router else []) + internet
    evidence: dict[str, Any] = {"targets": _numbers(judged)}
    if router_silent:
        evidence["router_answers_pings"] = False
    # Nothing answered at all: the PC was not online during the test.
    if all(x["received"] == 0 for x in judged):
        return [
            Finding(
                code="network.packet_loss",
                category="network",
                severity=Severity.CRITICAL,
                title="Nothing answered during the network test",
                summary=(
                    "Not one ping came back"
                    + (" - not even from the router" if router else "")
                    + ". The PC had no working connection while the test ran"
                    + ("" if router else " (no router was found at all)")
                    + "."
                ),
                next_checks=[
                    "Check that the PC is connected (Wi-Fi joined, or the cable's port "
                    "lights on), then test again.",
                    "Restart the router and the modem (power off for 30 seconds).",
                    UPDATE_DRIVER,
                    "Try another device on the same network: if it works, the PC is the "
                    "suspect; if not, the router, modem or ISP.",
                ],
                evidence=evidence,
            )
        ]
    # The better public host decides: one host that drops pings while the
    # other answers is that host's own limit, not the line.
    internet_loss = min((x["loss_pct"] or 0.0 for x in internet), default=None)
    router_loss = router["loss_pct"] if router else None
    # A little loss to the router cannot explain far more loss beyond it (the
    # internet down while the router answers): then the line is the bigger
    # problem and is reported instead.
    mostly_beyond = (
        router_loss is not None
        and internet_loss is not None
        and internet_loss - router_loss >= LOSS_CRITICAL_PCT
    )
    if router_loss is not None and router_loss >= LOSS_WARN_PCT and not mostly_beyond:
        severity = Severity.CRITICAL if router_loss >= LOSS_CRITICAL_PCT else Severity.WARNING
        burst = router.get("longest_loss_burst") if router else None
        where = "Wi-Fi" if _is_wifi(test) else "local network"
        return [
            Finding(
                code="network.packet_loss",
                category="network",
                severity=severity,
                title=f"{router_loss}% of pings to the router were lost",
                summary=(
                    f"The router itself lost {router['lost']} of {router['sent']} pings. "
                    "The router is in the same house, so this is a local problem: "
                    + (
                        "the Wi-Fi signal or interference, or the Wi-Fi adapter or its driver"
                        if _is_wifi(test)
                        else "a cable, a port, or the network adapter or its driver"
                    )
                    + ". Everything beyond the router suffers from it too, so fix this "
                    "first and test again before blaming the ISP."
                    + (
                        f" The longest run of lost pings was {burst} seconds, which feels "
                        "like the connection dropping."
                        if burst and burst >= 5
                        else ""
                    )
                ),
                next_checks=_local_steps(test),
                evidence={**evidence, "where": where},
            )
        ]
    if internet_loss is not None and internet_loss >= LOSS_WARN_PCT:
        severity = Severity.CRITICAL if internet_loss >= LOSS_CRITICAL_PCT else Severity.WARNING
        if router is not None:
            summary = (
                f"Pings to the router came back ({router['lost']} of {router['sent']} lost), "
                f"but at least {internet_loss}% of pings to the internet were lost ("
                + "; ".join(_summary_line(x) for x in internet)
                + (
                    "). Most of the loss is beyond the router: the modem, the line to the "
                    "house or the ISP. The router's own smaller loss (Wi-Fi or cable) is "
                    "worth a look after that."
                    if router_loss is not None and router_loss >= LOSS_WARN_PCT
                    else "). The PC and the Wi-Fi or cable are fine; the loss is beyond the "
                    "router: the modem, the line to the house or the ISP."
                )
            )
            steps = _isp_steps(test)
        else:
            summary = (
                f"At least {internet_loss}% of pings to the internet were lost ("
                + "; ".join(_summary_line(x) for x in internet)
                + "). "
                + (
                    "The router does not answer pings (some are set that way)"
                    if router_silent
                    else "No router was found to test on its own"
                )
                + ", so the loss could be inside the house or beyond it."
            )
            steps = [CABLE_STEP, *_isp_steps(test)]
        return [
            Finding(
                code="network.packet_loss",
                category="network",
                severity=severity,
                title=f"{internet_loss}% of pings to the internet were lost",
                summary=summary,
                next_checks=steps,
                evidence={**evidence, "where": "internet" if router else "unknown"},
            )
        ]
    # Clean: a note with the numbers, so the technician can show them.
    best = min(
        (x for x in internet if x["median_ms"] is not None),
        key=lambda x: x["median_ms"],
        default=None,
    )
    parts = []
    if router and router["median_ms"] is not None:
        parts.append(f"router {_ms(router['median_ms'])}")
    if best:
        parts.append(f"internet {_ms(best['median_ms'])}")
    seconds = _number(test.get("seconds"))
    return [
        Finding(
            code="network.packet_loss",
            category="network",
            severity=Severity.INFO,
            title="The network test lost no pings that matter"
            + (f" ({', '.join(parts)})" if parts else ""),
            summary=(
                "Over "
                + (f"{seconds:.0f} seconds" if seconds else "the test")
                + ", "
                + "; ".join(_summary_line(x) for x in judged)
                + ". The connection held while the test ran. If the customer's problem "
                "comes and goes, run the 30-minute test at the time it usually happens."
            ),
            next_checks=[
                "If the internet still feels slow, compare a speed test with the speed the "
                "customer pays for; a clean test with a slow speed is the plan or the line.",
            ],
            evidence=evidence,
        )
    ]


@rule(
    "network.high_latency",
    "network",
    "Network test: delay and jitter",
    "Pings take long or vary a lot: to the router (busy or interfered Wi-Fi), or only to "
    "the internet (a slow or overloaded line). Calls break up and games lag.",
    "a PC Doctor network test run",
)
def high_latency(run: RunData, t: Thresholds) -> list[Finding] | None:
    test = read_network_test(run)
    if test is None:
        return None
    all_targets = _targets(test)
    targets = [x for x in all_targets if x["received"] >= MIN_RECEIVED]
    if not targets:
        return None
    router = _router(targets)
    router_tested = _router(all_targets) is not None
    internet = _internet(targets)
    evidence: dict[str, Any] = {"targets": _numbers(targets)}
    router_problems: list[str] = []
    if router:
        if router["median_ms"] is not None and router["median_ms"] >= ROUTER_MEDIAN_MS:
            router_problems.append(f"median {_ms(router['median_ms'])}")
        if router["p95_ms"] is not None and router["p95_ms"] >= ROUTER_P95_MS:
            router_problems.append(f"1 in 20 over {_ms(router['p95_ms'])}")
        if router["jitter_ms"] is not None and router["jitter_ms"] >= ROUTER_JITTER_MS:
            router_problems.append(f"jitter {_ms(router['jitter_ms'])}")
    if router_problems:
        return [
            Finding(
                code="network.high_latency",
                category="network",
                severity=Severity.WARNING,
                title="Slow or uneven replies from the router: " + ", ".join(router_problems),
                summary=(
                    "The router should answer in a few milliseconds, every time. These "
                    f"replies ({', '.join(router_problems)}) mean the link inside the house "
                    "is the bottleneck: "
                    + (
                        "Wi-Fi that is weak, crowded by neighbours' networks, or shared with "
                        "a device that is uploading or streaming"
                        if _is_wifi(test)
                        else "a device on the network that is busy uploading, or a faulty "
                        "cable or adapter"
                    )
                    + ". Video calls and games feel it as lag and stutter."
                ),
                next_checks=_local_steps(test)
                + [
                    "Pause big uploads and downloads on other devices (cloud backup, game "
                    "updates, cameras) and test again."
                ],
                evidence={**evidence, "where": "local"},
            )
        ]
    if not internet:
        return []
    # The better public host decides, as for loss.
    best = min(
        (x for x in internet if x["median_ms"] is not None),
        key=lambda x: x["median_ms"],
        default=None,
    )
    if best is None:
        return []
    problems: list[str] = []
    if best["median_ms"] >= INTERNET_MEDIAN_MS:
        problems.append(f"median {_ms(best['median_ms'])}")
    if best["p95_ms"] is not None and best["p95_ms"] >= INTERNET_P95_MS:
        problems.append(f"1 in 20 over {_ms(best['p95_ms'])}")
    jitters = [x["jitter_ms"] for x in internet if x["jitter_ms"] is not None]
    if jitters and min(jitters) >= INTERNET_JITTER_MS:
        problems.append(f"jitter {_ms(min(jitters))}")
    if not problems:
        return []
    clean_router = router is not None
    return [
        Finding(
            code="network.high_latency",
            category="network",
            severity=Severity.WARNING,
            title="Slow or uneven replies from the internet: " + ", ".join(problems),
            summary=(
                f"The best of the public hosts ({best['name']}) answered with "
                f"{', '.join(problems)}. "
                + (
                    "The router answered quickly, so the delay is beyond it: the modem, "
                    "the line or the ISP. Regular spikes while someone uploads are often "
                    '"bufferbloat" in the modem or router.'
                    if clean_router
                    else (
                        "The router answered too few pings to test it on its own"
                        if router_tested
                        else "No router was found to test on its own"
                    )
                    + ", so the delay could be inside the house or beyond it."
                )
            ),
            next_checks=[
                "Test again with nothing else using the internet. If it is fine then, the "
                "line is simply full at busy times: turn on the router's QoS or SQM (smart "
                "queue) setting if it has one, or a faster plan.",
                *_isp_steps(test),
            ],
            evidence={**evidence, "where": "internet" if clean_router else "unknown"},
        )
    ]


@rule(
    "network.weak_wifi",
    "network",
    "Network test: Wi-Fi signal",
    "The Wi-Fi signal was weak during the network test (under about 40%, or an RSSI under "
    "-70 dBm): slow speeds and dropped connections.",
    "a PC Doctor network test run on Wi-Fi, with the signal read from netsh",
)
def weak_wifi(run: RunData, t: Thresholds) -> list[Finding] | None:
    test = read_network_test(run)
    if test is None:
        return None
    wifi = _wifi(test)
    if wifi is None or wifi.get("read") is not True:
        return None
    signal = _number(wifi.get("signal_pct_avg"))
    if signal is None:
        signal = _number(wifi.get("signal_pct"))
    rssi = _number(wifi.get("rssi_dbm_avg"))
    if rssi is None:
        rssi = _number(wifi.get("rssi_dbm"))
    if signal is not None and not 0 <= signal <= 100:
        signal = None
    if rssi is not None and not -120 <= rssi <= 0:
        rssi = None
    if signal is None and rssi is None:
        return None
    lowest = _number(wifi.get("signal_pct_min"))
    band = _text(wifi.get("band"), 10)
    channel = _count(wifi.get("channel"))
    radio = _text(wifi.get("radio_type"), 20)
    evidence = {
        "signal_pct_avg": signal,
        "signal_pct_min": lowest,
        "rssi_dbm": rssi,
        "band": band,
        "channel": channel,
        "radio_type": radio,
        "receive_rate_mbps": _number(wifi.get("receive_rate_mbps")),
        "roams": _count(wifi.get("roams")),
        "netsh_language": _text(wifi.get("language"), 10),
    }
    weak_signal = signal is not None and signal < WEAK_SIGNAL_PCT
    weak_rssi = rssi is not None and rssi < WEAK_RSSI_DBM
    if not (weak_signal or weak_rssi):
        return []
    measured = []
    if signal is not None:
        measured.append(f"{signal:.0f}% signal")
    if rssi is not None:
        measured.append(f"{rssi:.0f} dBm")
    on_band = f" on {band}" + (f" channel {channel}" if channel else "") if band else ""
    steps = list(WIFI_SIGNAL_STEPS)
    if band == "2.4 GHz":
        steps.insert(
            1,
            "The PC is on 2.4 GHz. If it is close enough to the router, joining the 5 GHz "
            "network (often a second name ending in 5G) is much faster.",
        )
    steps += [
        "On a desktop, check that the Wi-Fi antennas are screwed onto the card at the back, "
        "or use a USB adapter on a short extension cable placed up high.",
        UPDATE_DRIVER,
        CABLE_STEP,
    ]
    return [
        Finding(
            code="network.weak_wifi",
            category="network",
            severity=Severity.WARNING,
            title=f"Weak Wi-Fi signal ({', '.join(measured)}{on_band})",
            summary=(
                f"The Wi-Fi signal averaged {', '.join(measured)}{on_band} during the test"
                + (f" (lowest {lowest:.0f}%)" if lowest is not None else "")
                + ". Under about 40% (or -70 dBm) the speed falls a long way and the "
                "connection can drop, whatever the internet plan. This is the distance, "
                "walls or the antenna, not the ISP."
            ),
            next_checks=steps,
            evidence=evidence,
        )
    ]


@rule(
    "network.old_adapter_driver",
    "driver",
    "Network adapter driver age",
    "The network adapter's driver is four years old or more; old Wi-Fi drivers are a "
    "common cause of drops and slow speeds.",
    "a PC Doctor network test run (the adapter's driver date)",
)
def old_adapter_driver(run: RunData, t: Thresholds) -> list[Finding] | None:
    test = read_network_test(run)
    if test is None:
        return None
    adapter = _adapter(test)
    when = parse_time(adapter.get("driver_date"))
    now = run.captured_at
    if when is None or now is None:
        return None
    provider = _text(adapter.get("driver_provider"), 60)
    if (when.year, when.month, when.day) == INBOX_DRIVER_DATE:
        return None
    months = (now.year - when.year) * 12 + (now.month - when.month)
    if months < DRIVER_OLD_MONTHS:
        return []
    wifi = adapter.get("kind") == "wifi"
    name = _text(adapter.get("description")) or "the network adapter"
    return [
        Finding(
            code="network.old_adapter_driver",
            category="driver",
            # Wi-Fi drivers get many fixes for drops and new routers; a wired
            # adapter's old driver is usually fine.
            severity=Severity.WARNING if wifi else Severity.INFO,
            title=f"Network driver is {months // 12} years old: {name}",
            summary=(
                f"The driver for {name} is dated {when.date().isoformat()} (version "
                f"{_text(adapter.get('driver_version'), 40) or 'unknown'}"
                + (f", from {provider}" if provider else "")
                + "). "
                + (
                    "Wi-Fi drivers this old often drop the connection or connect slowly, "
                    "especially with newer routers."
                    if wifi
                    else "It is not a fault by itself, but a newer one is worth installing "
                    "if the connection misbehaves."
                )
            ),
            next_checks=[
                UPDATE_DRIVER,
                "If problems started after a driver update instead, roll back one version "
                "(Device Manager > the adapter > Driver > Roll Back Driver).",
            ],
            evidence={
                "adapter": name,
                "kind": _text(adapter.get("kind"), 10),
                "driver_version": _text(adapter.get("driver_version"), 40),
                "driver_date": when.date().isoformat(),
                "driver_provider": provider,
                "age_months": months,
            },
        )
    ]
