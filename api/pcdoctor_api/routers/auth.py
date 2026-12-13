"""Sign-in endpoints."""

from __future__ import annotations

import hmac
import ipaddress
from typing import Annotated, Any

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel, Field
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from ..config import Settings, get_settings
from ..db import get_db
from ..deps import ClientKey, Master, MaybeAccount, SignedIn
from ..models import Account
from ..services import auth

router = APIRouter(prefix="/api/auth", tags=["auth"])

Db = Annotated[Session, Depends(get_db)]
Config = Annotated[Settings, Depends(get_settings)]


class Credentials(BaseModel):
    username: str = Field(min_length=1, max_length=64)
    password: str = Field(min_length=1, max_length=200)


class Setup(Credentials):
    # Not needed for a set-up from this same PC under a launcher (code_needed).
    setup_code: str = Field(default="", max_length=64)


_PROXY_HEADERS = ("x-forwarded-for", "x-real-ip", "forwarded", "x-forwarded-host")


def code_needed(request: Request, settings: Settings) -> bool:
    """Whether making the first account needs the setup code. Not when a
    launcher runs the server with nothing in front of it (local_setup) and
    the request comes straight from this PC: no proxy trusted, no proxy
    headers, a loopback address."""
    if not settings.local_setup or settings.trust_proxy:
        return True
    if any(request.headers.get(name) for name in _PROXY_HEADERS):
        return True
    host = request.client.host if request.client else ""
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        return True
    if isinstance(address, ipaddress.IPv6Address) and address.ipv4_mapped:
        address = address.ipv4_mapped
    return not address.is_loopback


def set_cookie(response: Response, request: Request, token: str) -> None:
    https = request.url.scheme == "https" or request.headers.get("x-forwarded-proto") == "https"
    response.set_cookie(
        auth.COOKIE,
        token,
        max_age=auth.SESSION_DAYS * 24 * 3600,
        httponly=True,  # scripts on the page cannot read it
        samesite="lax",  # other sites cannot make signed-in requests
        secure=https,
        path="/",
    )


@router.get("/status")
def status(request: Request, db: Db, account: MaybeAccount, settings: Config) -> dict[str, Any]:
    return {
        "setup_needed": not auth.master_exists(db),
        "setup_code_needed": code_needed(request, settings),
        "signed_in": account is not None,
        "username": account.username if account else None,
        "role": account.role if account else None,
    }


@router.post("/setup")
def setup(
    body: Setup, request: Request, response: Response, db: Db, settings: Config, key: ClientKey
) -> dict[str, Any]:
    """Create the master account. Works once; needs the server's setup code
    unless it comes from this same PC under a launcher (code_needed)."""
    if auth.master_exists(db):
        raise HTTPException(status_code=409, detail="The master account already exists.")
    if not auth.login_attempts.allow(f"setup:{key}"):
        raise HTTPException(
            status_code=429, detail="Too many attempts. Wait 15 minutes and try again."
        )
    if code_needed(request, settings):
        expected = auth.setup_code(settings.data_dir)
        # Bytes, not str: compare_digest raises TypeError on non-ASCII str.
        if not hmac.compare_digest(body.setup_code.strip().lower().encode(), expected.encode()):
            raise HTTPException(status_code=403, detail="That setup code is not right.")
    if len(body.password) < auth.MIN_PASSWORD_LENGTH:
        raise HTTPException(
            status_code=422,
            detail=f"Use a password of at least {auth.MIN_PASSWORD_LENGTH} characters.",
        )
    account = Account(
        username=body.username.strip(), password_hash=auth.hash_password(body.password)
    )
    db.add(account)
    try:
        db.commit()
    except IntegrityError:
        # Two set-ups at the same moment: the database allows one master.
        db.rollback()
        raise HTTPException(status_code=409, detail="The master account already exists.") from None
    (settings.data_dir / "setup-code.txt").unlink(missing_ok=True)
    set_cookie(response, request, auth.create_session(db, account))
    return {"signed_in": True, "username": account.username, "role": account.role}


@router.post("/login")
def login(
    body: Credentials, request: Request, response: Response, db: Db, key: ClientKey
) -> dict[str, Any]:
    if not auth.login_attempts.allow(key):
        raise HTTPException(
            status_code=429, detail="Too many attempts. Wait 15 minutes and try again."
        )
    account = db.scalar(select(Account).where(Account.username == body.username.strip()))
    # Check a password even for an unknown user, so both cases take the same time.
    stored = account.password_hash if account else auth.hash_password("not the password")
    if not auth.verify_password(body.password, stored) or account is None:
        raise HTTPException(status_code=401, detail="Wrong username or password.")
    set_cookie(response, request, auth.create_session(db, account))
    return {"signed_in": True, "username": account.username, "role": account.role}


@router.post("/logout")
def logout(request: Request, response: Response, db: Db) -> dict[str, bool]:
    auth.end_session(db, request.cookies.get(auth.COOKIE))
    response.delete_cookie(auth.COOKIE, path="/")
    return {"signed_in": False}


@router.post("/logout-everywhere")
def logout_everywhere(response: Response, db: Db, account: SignedIn) -> dict[str, Any]:
    """Sign this account out on every browser, this one included - for a lost
    phone or a session cookie that may have leaked."""
    ended = auth.end_all_sessions(db, account.id)
    response.delete_cookie(auth.COOKIE, path="/")
    return {"signed_in": False, "sessions_ended": ended}


class PasswordChange(BaseModel):
    current_password: str = Field(min_length=1, max_length=200)
    new_password: str = Field(min_length=1, max_length=200)


@router.post("/password")
def change_password(
    body: PasswordChange,
    request: Request,
    response: Response,
    db: Db,
    account: Master,
    key: ClientKey,
) -> dict[str, Any]:
    """Change the master's password. Every other browser is signed out; this
    one gets a fresh session."""
    if not auth.login_attempts.allow(f"password:{key}"):
        raise HTTPException(
            status_code=429, detail="Too many attempts. Wait 15 minutes and try again."
        )
    if not auth.verify_password(body.current_password, account.password_hash):
        raise HTTPException(status_code=403, detail="The current password is not right.")
    if len(body.new_password) < auth.MIN_PASSWORD_LENGTH:
        raise HTTPException(
            status_code=422,
            detail=f"Use a password of at least {auth.MIN_PASSWORD_LENGTH} characters.",
        )
    account.password_hash = auth.hash_password(body.new_password)
    db.commit()
    auth.end_all_sessions(db, account.id)
    set_cookie(response, request, auth.create_session(db, account))
    return {"signed_in": True, "username": account.username, "role": account.role}
