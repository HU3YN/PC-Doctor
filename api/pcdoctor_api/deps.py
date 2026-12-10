"""Shared request dependencies: who is asking."""

from __future__ import annotations

import ipaddress
from typing import Annotated

from fastapi import Depends, HTTPException, Path, Request
from sqlalchemy.orm import Session

from .config import Settings, get_settings
from .db import get_db
from .models import Account
from .services import auth


def current_account(request: Request, db: Annotated[Session, Depends(get_db)]) -> Account | None:
    return auth.account_for(db, request.cookies.get(auth.COOKIE))


def require_account(account: Annotated[Account | None, Depends(current_account)]) -> Account:
    if account is None:
        raise HTTPException(status_code=401, detail="Sign in to do this.")
    return account


def require_master(account: Annotated[Account, Depends(require_account)]) -> Account:
    # Being signed in is not enough: members see only their own runs.
    if account.role != "master":
        raise HTTPException(status_code=403, detail="Only the master account can do this.")
    return account


def rate_limit_address(address: str) -> str:
    """The part of an address that names one caller for rate limits.

    An IPv6 home or cloud connection is handed a whole /64 (2^64 addresses),
    so counting single IPv6 addresses would let one caller pick a fresh one
    for every request. An IPv4 address, or one mapped into IPv6, counts as is.
    """
    try:
        parsed = ipaddress.ip_address(address.strip())
    except ValueError:
        return address
    if isinstance(parsed, ipaddress.IPv6Address):
        if parsed.ipv4_mapped is not None:
            return str(parsed.ipv4_mapped)
        return str(ipaddress.IPv6Network((int(parsed), 64), strict=False))
    return str(parsed)


def client_key(request: Request, settings: Annotated[Settings, Depends(get_settings)]) -> str:
    """Who to count a request against for rate limits: the caller's address
    (its /64 for IPv6)."""
    if settings.trust_proxy:
        forwarded = [part.strip() for part in request.headers.get("x-forwarded-for", "").split(",")]
        forwarded = [part for part in forwarded if part]
        if forwarded:
            # Each of our proxies appended the address it saw. Counting from
            # the right skips our own proxies; never read further left than
            # that, because the caller can write whatever it likes there.
            return rate_limit_address(forwarded[-min(settings.proxy_hops, len(forwarded))])
    return rate_limit_address(request.client.host) if request.client else "unknown"


Master = Annotated[Account, Depends(require_master)]
SignedIn = Annotated[Account, Depends(require_account)]
MaybeAccount = Annotated[Account | None, Depends(current_account)]
ClientKey = Annotated[str, Depends(client_key)]

# The largest value of a PostgreSQL INTEGER column, where the ids are stored.
# An id from a request above it (or above SQLite's 2**63 - 1) made the query
# itself fail, a 500 instead of a 404 (found by schemathesis, 2026-12-10).
MAX_DB_INT = 2_147_483_647
DbId = Annotated[int, Path(ge=1, le=MAX_DB_INT)]
