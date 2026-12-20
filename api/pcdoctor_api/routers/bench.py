"""The Test center: start and watch the PC Doctor window's tests from the
dashboard (see services/bench.py)."""

from __future__ import annotations

from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel, ConfigDict, Field, StrictBool, field_validator, model_validator
from starlette.concurrency import run_in_threadpool

from ..config import Settings, get_settings
from ..deps import Master
from ..services import auth as auth_service
from ..services import bench
from .live import _from_this_pc

router = APIRouter(prefix="/api/bench", tags=["bench"])

Config = Annotated[Settings, Depends(get_settings)]

# Start and stop together; one technician clicking never gets near it.
request_limit = auth_service.RateLimiter("bench", limit=10, window=60)

NOT_THIS_PC = "Tests can only be started from the PC Doctor on this PC."
NOT_RUNNING = (
    "The PC Doctor window on this PC is not running, so it cannot start tests. "
    "Open PC Doctor and try again."
)


class _Strict(BaseModel):
    """Only the fields named, only their exact types. An option left out is
    left out of the request file too (the window has its defaults); null is
    refused, like any other value outside the list."""

    model_config = ConfigDict(extra="forbid", strict=True)

    @model_validator(mode="before")
    @classmethod
    def _no_fractions(cls, data: Any) -> Any:
        # Strict mode still takes 1024.0 for the whole number 1024.
        if isinstance(data, dict) and any(isinstance(v, float) for v in data.values()):
            raise ValueError("Use whole numbers.")
        return data


class NoOptions(_Strict):
    pass


class DiskOptions(_Strict):
    drive: str = Field(default=None, pattern=r"^[A-Za-z]$")
    size_mb: Literal[1024, 4096] = None

    @field_validator("drive")
    @classmethod
    def _upper(cls, value: str) -> str:
        return value.upper()


class NetworkOptions(_Strict):
    seconds: Literal[120, 600, 1800] = None


class LoadOptions(_Strict):
    seconds: Literal[60, 120, 300, 600, 900, 1800] = None
    temps: StrictBool = None


class MonitorOptions(_Strict):
    # The window's monitor reads temperatures only when asked (it installs
    # the sensor driver while it runs).
    temps: StrictBool = None


class MemoryOptions(_Strict):
    duration: Literal["Quick", "Standard"] = None


WorkupStep = Literal["check", "disk", "network", "cpu", "memory"]


class WorkupOptions(_Strict):
    steps: list[WorkupStep] = Field(default=None, min_length=1, max_length=5)
    temps: StrictBool = None

    @field_validator("steps")
    @classmethod
    def _in_order(cls, value: list[str]) -> list[str]:
        order = list(bench.STEP_IDS)
        positions = [order.index(step) for step in value]
        if positions != sorted(set(positions)):
            raise ValueError(
                "steps must be different and in this order: check, disk, network, cpu, memory"
            )
        return value


class StartCheck(_Strict):
    kind: Literal["check"]
    options: NoOptions = NoOptions()


class StartDisk(_Strict):
    kind: Literal["disk"]
    options: DiskOptions = DiskOptions()


class StartNetwork(_Strict):
    kind: Literal["network"]
    options: NetworkOptions = NetworkOptions()


class StartCpu(_Strict):
    kind: Literal["cpu"]
    options: LoadOptions = LoadOptions()


class StartPower(_Strict):
    kind: Literal["power"]
    options: LoadOptions = LoadOptions()


class StartMemory(_Strict):
    kind: Literal["memory"]
    options: MemoryOptions = MemoryOptions()


class StartWorkup(_Strict):
    kind: Literal["workup"]
    options: WorkupOptions = WorkupOptions()


class StartMonitor(_Strict):
    kind: Literal["monitor"]
    options: MonitorOptions = MonitorOptions()


StartBody = Annotated[
    StartCheck
    | StartDisk
    | StartNetwork
    | StartCpu
    | StartPower
    | StartMemory
    | StartWorkup
    | StartMonitor,
    Field(discriminator="kind"),
]


class StopBody(_Strict):
    pass


def _only_from_this_pc(_: Master, request: Request, settings: Config) -> None:
    """Start and stop: the master, from this PC only (a loopback caller, no
    proxy trusted, no proxy headers, a Host naming this PC). Checked before
    the body, so another PC learns nothing from the answer to a bad body."""
    if not _from_this_pc(request, settings):
        raise HTTPException(status_code=403, detail=NOT_THIS_PC)


ThisPC = Annotated[None, Depends(_only_from_this_pc)]


def _limit(account_id: int) -> None:
    if not request_limit.allow(str(account_id)):
        raise HTTPException(status_code=429, detail="Too many requests. Wait a minute.")


@router.get("")
async def read_bench(request: Request, _: Master, settings: Config) -> dict[str, Any]:
    """What the PC Doctor window is doing. ``available`` is false when it is
    not running (or this server was not started by it); ``can_start`` is
    false when this page is open on another PC (or through a proxy)."""
    status = await run_in_threadpool(bench.read_status, settings.bench_dir)
    return {
        "available": status is not None,
        "can_start": status is not None and _from_this_pc(request, settings),
        "status": status,
    }


@router.post("/start", status_code=202)
async def start_test(
    account: Master, _: ThisPC, body: StartBody, settings: Config
) -> dict[str, Any]:
    _limit(account.id)
    status = await run_in_threadpool(bench.read_status, settings.bench_dir)
    if status is None:
        raise HTTPException(status_code=503, detail=NOT_RUNNING)
    if status["busy"]:
        raise HTTPException(
            status_code=409, detail="A test is already running. Wait for it or stop it first."
        )
    request_file = {
        "action": "start",
        "kind": body.kind,
        "options": body.options.model_dump(exclude_unset=True),
        "requested_at": bench.now_iso(),
    }
    try:
        request_id = await run_in_threadpool(bench.write_request, settings.bench_dir, request_file)
    except bench.NotRunning:
        raise HTTPException(status_code=503, detail=NOT_RUNNING) from None
    except OSError:
        raise HTTPException(
            status_code=503, detail="PC Doctor could not pass the request on. Try again."
        ) from None
    return {"accepted": True, "request_id": request_id}


@router.post("/stop", status_code=202)
async def stop_test(account: Master, _: ThisPC, body: StopBody, settings: Config) -> dict[str, Any]:
    del body  # always empty; extra fields are refused
    _limit(account.id)
    status = await run_in_threadpool(bench.read_status, settings.bench_dir)
    if status is None:
        raise HTTPException(status_code=503, detail=NOT_RUNNING)
    try:
        request_id = await run_in_threadpool(
            bench.write_request, settings.bench_dir, {"action": "stop"}
        )
    except bench.NotRunning:
        raise HTTPException(status_code=503, detail=NOT_RUNNING) from None
    except OSError:
        raise HTTPException(
            status_code=503, detail="PC Doctor could not pass the request on. Try again."
        ) from None
    return {"accepted": True, "request_id": request_id}
