"""Getting a PC's problem into the system when the usual route does not apply:

* the collector, downloaded from this server onto a USB stick
* a photo of an error screen, read by OCR
* a guided checklist for a PC that will not start at all
"""

from __future__ import annotations

import hashlib
import ipaddress
import re
import socket
from pathlib import Path
from typing import Annotated, Any

from fastapi import APIRouter, Depends, File, HTTPException, Request, UploadFile
from fastapi.responses import Response
from pcdoctor_analysis.errortext import interpret
from pcdoctor_analysis.noboot import SYMPTOMS
from sqlalchemy import select
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

from ..config import Settings, get_settings
from ..db import get_db
from ..deps import Master
from ..models import WorkLogEntry
from ..schemas import SimilarCase, WorkLogBrief
from ..services import collector_build
from ..services import photo as photo_service
from ..services.similarity import Query as SimilarityQuery
from ..services.similarity import find_similar
from .runs import read_limited

router = APIRouter(prefix="/api", tags=["intake"])

Db = Annotated[Session, Depends(get_db)]
Config = Annotated[Settings, Depends(get_settings)]

MAX_PHOTO_MB = 25
# Exactly what goes on the USB stick. Tests and the tools folder's other
# contents stay behind.


def collector_dir(settings: Settings) -> Path | None:
    folder = settings.collector_dir
    if folder is None:
        folder = Path(__file__).resolve().parents[3] / "collector"  # running from a checkout
    return folder if (folder / "Collect-PCDoctor.ps1").is_file() else None


def lan_addresses() -> list[str]:
    """This computer's addresses on the local network (best effort, no traffic sent)."""
    if Path("/.dockerenv").exists():
        return []  # inside a container the address is the container's, not the PC's
    found: list[str] = []
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect(("10.255.255.255", 1))  # UDP: nothing is actually sent
            found.append(probe.getsockname()[0])
    except OSError:
        pass
    return [a for a in found if not a.startswith("127.")]


@router.get("/collector")
def collector_info(settings: Config) -> dict[str, Any]:
    folder = collector_dir(settings)
    zipped = collector_build.collector_zip(folder) if folder else b""
    return {
        "available": folder is not None,
        # Compare with the release on GitHub, or check its attestation:
        # gh attestation verify PCDoctor-collector.zip --repo HU3YN/PC-Doctor
        "sha256": hashlib.sha256(zipped).hexdigest() if folder else None,
        # True when the pinned PresentMon is inside that zip (frame times work
        # straight away); otherwise the collector fetches it on the PC.
        "includes_presentmon": bool(folder and collector_build.trusted_tools(folder)),
        # True when PawnIO's installer and LibreHardwareMonitorLib with its
        # libraries are inside, all pinned (CPU temperature needs no download).
        "includes_temperature_tools": bool(
            folder and collector_build.trusted_temperature_tools(folder)
        ),
        "lan_addresses": lan_addresses(),
        "photo_reading": photo_service.available(),
    }


def _zip_response(data: bytes, filename: str) -> Response:
    return Response(
        data,
        media_type="application/zip",
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )


# An address the collector accepts in send-to.txt: http(s), a host and an
# optional port, no path (Get-PCDoctorSendTo checks the same shape).
_SEND_TO = re.compile(r"https?://[A-Za-z0-9.:\[\]-]{1,190}")
_PROXY_HEADERS = ("x-forwarded-for", "x-real-ip", "forwarded", "x-forwarded-host")


def _local_only(host: str) -> bool:
    """Whether a Host header names an address that does not reach this PC
    from another one: localhost, a loopback or unspecified address, or a
    number Windows would read as an address but is not written as one
    ("127.1", "2130706433": review 2026-12-14). Those get no send-to.txt."""
    if host.startswith("["):
        name = host[1 : host.find("]")] if "]" in host else host[1:]
    else:
        name = host.rsplit(":", 1)[0]
    name = name.lower().rstrip(".")
    if name == "localhost" or name.endswith(".localhost") or not name:
        return True
    try:
        address = ipaddress.ip_address(name)
    except ValueError:
        # Digits and dots only, but not a dotted IPv4 address: a shorthand.
        return all(part.isdigit() for part in name.split("."))
    return address.is_loopback or address.is_unspecified


def send_to_address(request: Request, settings: Settings) -> str | None:
    """Where a collector downloaded with this request should send its result:
    the public address when one is set; otherwise the address the browser
    used, unless that only works on this PC (localhost) or a proxy is in the
    way (then the address the browser used is not known for sure)."""
    if settings.public_url:
        url = settings.public_url.rstrip("/")
    else:
        if settings.trust_proxy or any(h in request.headers for h in _PROXY_HEADERS):
            return None
        host = request.headers.get("host", "")
        if not host or _local_only(host):
            return None
        url = f"{request.url.scheme}://{host}"
    return url if _SEND_TO.fullmatch(url) else None


@router.get("/collector.zip")
def collector_zip(request: Request, settings: Config, plain: bool = False) -> Response:
    """The collector as one zip: unpack it onto a USB stick and double-click PCDoctor.cmd.
    Intel's PresentMon is inside (tools/) when this server has the pinned file,
    and so are PawnIO's installer and LibreHardwareMonitorLib (tools/lhm/) when
    it has every pinned temperature file.

    Built reproducibly (services/collector_build.py): the same commit gives the
    same bytes as the attested GitHub release.

    Downloaded from another PC, it also holds send-to.txt with this server's
    address, so the collector offers to send its result here; that copy is
    not byte for byte the release. ?plain=1 gives the release bytes."""
    folder = collector_dir(settings)
    if folder is None:
        raise HTTPException(status_code=404, detail="The collector is not on this server.")
    data = collector_build.collector_zip_cached(folder)
    address = None if plain else send_to_address(request, settings)
    if not address:
        return _zip_response(data, "PCDoctor-collector.zip")
    response = _zip_response(collector_build.with_send_to(data, address), "PCDoctor-collector.zip")
    # This copy names the address it was asked for: no cache may keep it
    # and hand it to someone who asked another way (review 2026-12-14).
    response.headers["Cache-Control"] = "no-store"
    response.headers["Vary"] = "Host"
    return response


@router.get("/noboot")
def no_boot_guide() -> list[dict[str, Any]]:
    return [symptom.to_dict() for symptom in SYMPTOMS]


@router.post("/photos")
async def read_photo(
    db: Db,
    _: Master,
    file: Annotated[UploadFile, File(description="A photo of the error screen (JPG or PNG)")],
) -> dict[str, Any]:
    """Read an error photo: the text on it, any stop codes, and earlier jobs with them.

    The photo is not stored.
    """
    data = await read_limited(file, MAX_PHOTO_MB * 1024 * 1024)
    if not data:
        raise HTTPException(status_code=400, detail="The uploaded file is empty.")
    try:
        # OCR takes a while: on a thread, so other requests are not held up.
        text = await run_in_threadpool(photo_service.read_text, data)
    except photo_service.OcrUnavailable as error:
        raise HTTPException(status_code=503, detail=str(error)) from None
    except photo_service.PhotoError as error:
        raise HTTPException(status_code=400, detail=str(error)) from None

    reading = interpret(text)
    codes = [entry.hex for entry in reading.stop_codes] + reading.unknown_codes
    cases: list[SimilarCase] = []
    if codes or reading.drivers:
        matches = find_similar(
            list(db.scalars(select(WorkLogEntry))),
            SimilarityQuery(codes=codes, text=" ".join(reading.drivers)),
            limit=5,
        )
        cases = [
            SimilarCase(
                entry=WorkLogBrief.model_validate(m.entry), score=m.score, reasons=m.reasons
            )
            for m in matches
        ]
    return {
        "text": text[:4000],
        "is_blue_screen": reading.is_blue_screen,
        "stop_codes": [entry.to_dict() for entry in reading.stop_codes],
        "unknown_codes": reading.unknown_codes,
        "drivers": reading.drivers,
        "cases": [case.model_dump(mode="json") for case in cases],
    }
