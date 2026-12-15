"""Sign-in with Discord or Google, and the accounts that come from it."""

from __future__ import annotations

import hmac
import secrets
from typing import Annotated, Any

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import RedirectResponse
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, selectinload

from ..config import Settings, get_settings
from ..db import get_db
from ..deps import DbId, Master, MaybeAccount, SignedIn
from ..models import Account, Identity
from ..services import auth
from ..services import oauth as oauth_service
from .auth import set_cookie

router = APIRouter(prefix="/api", tags=["auth"])

Db = Annotated[Session, Depends(get_db)]
Config = Annotated[Settings, Depends(get_settings)]

FLOW_COOKIE = "pcdoctor_oauth"
FLOW_SECONDS = 600
FLOW_PATH = "/api/auth/oauth"
# Longer than any real state or code; a longer one is not ours.
MAX_PARAM_LENGTH = 2048
# Sec-Fetch-Site values a browser sends for a click on our own page, or for an
# address typed in by hand. Anything else means another site sent the browser.
_OWN_SITE = ("same-origin", "none")


def back(settings: Settings, problem: str = "") -> RedirectResponse:
    """Send the browser back to the dashboard, with a short reason if it failed."""
    target = settings.public_url.rstrip("/") + ("/login?problem=" + problem if problem else "/")
    response = RedirectResponse(target, status_code=303)
    response.delete_cookie(FLOW_COOKIE, path=FLOW_PATH)
    return response


@router.get("/auth/oauth")
def providers(settings: Config) -> dict[str, Any]:
    return {
        "providers": [
            {"name": p.name, "label": p.label} for p in oauth_service.configured(settings)
        ],
        "signup": settings.oauth_signup,
    }


@router.get("/auth/oauth/{name}/start")
def start(
    name: str,
    request: Request,
    settings: Config,
    account: MaybeAccount,
    intent: Annotated[str, Query(pattern="^(login|link)$")] = "login",
) -> RedirectResponse:
    try:
        provider = oauth_service.get_provider(settings, name)
    except oauth_service.OAuthError as error:
        raise HTTPException(status_code=404, detail=str(error)) from None
    if intent == "link":
        if account is None:
            raise HTTPException(status_code=401, detail="Sign in first, then link.")
        # Linking changes the account, and this is a GET: another site could
        # send a signed-in browser here, and a provider that skips its consent
        # screen for a returning person (Google does) would link their identity
        # without a click. Browsers say where a navigation came from; only our
        # own page may start a link. (Review 2026-12-15.)
        fetch_site = request.headers.get("sec-fetch-site")
        if fetch_site is not None and fetch_site not in _OWN_SITE:
            raise HTTPException(status_code=403, detail="Start linking from the dashboard.")
    state, verifier = secrets.token_urlsafe(24), oauth_service.new_verifier()
    response = RedirectResponse(
        oauth_service.authorize_url(settings, provider, state, verifier), status_code=303
    )
    # The flow is tied to this provider and, for a link, to the account that
    # started it: the callback checks both.
    started_by = str(account.id) if intent == "link" and account is not None else ""
    response.set_cookie(
        FLOW_COOKIE,
        f"{state}.{verifier}.{intent}.{provider.name}.{started_by}",
        max_age=FLOW_SECONDS,
        httponly=True,
        samesite="lax",  # must survive the provider sending the browser back
        secure=settings.public_url.startswith("https://"),
        path=FLOW_PATH,
    )
    return response


def member_for(db: Session, provider: str, subject: str) -> Account:
    """A new member account. Its name is ours, not the person's."""
    account = Account(
        username=f"{provider}-{secrets.token_hex(4)}",
        password_hash="oauth-only",  # not a valid hash, so no password ever matches
        role="member",
    )
    account.identities.append(Identity(provider=provider, subject=subject))
    db.add(account)
    db.commit()
    return account


def find_identity(db: Session, provider: str, subject: str) -> Identity | None:
    return db.scalar(
        select(Identity).where(Identity.provider == provider, Identity.subject == subject)
    )


@router.get("/auth/oauth/{name}/callback")
def callback(
    name: str,
    request: Request,
    db: Db,
    settings: Config,
    account: MaybeAccount,
    code: str = "",
    state: str = "",
) -> RedirectResponse:
    try:
        provider = oauth_service.get_provider(settings, name)
    except oauth_service.OAuthError as error:
        raise HTTPException(status_code=404, detail=str(error)) from None
    parts = request.cookies.get(FLOW_COOKIE, "").split(".")
    if len(parts) != 5 or not code or not state:
        return back(settings, "expired")
    if len(code) > MAX_PARAM_LENGTH or len(state) > MAX_PARAM_LENGTH:
        return back(settings, "expired")
    expected_state, verifier, intent, started_with, started_by = parts
    if not hmac.compare_digest(state.encode(), expected_state.encode()):
        return back(settings, "expired")  # not the sign-in this browser started
    if started_with != provider.name or intent not in ("login", "link"):
        return back(settings, "expired")  # started with another provider
    if intent == "link" and (account is None or str(account.id) != started_by):
        # Signed out, or now signed in as someone else, since the link began.
        return back(settings, "expired")
    try:
        subject = oauth_service.fetch_subject(settings, provider, code, verifier)
    except oauth_service.OAuthError:
        return back(settings, "provider")

    identity = find_identity(db, provider.name, subject)
    if intent == "link":
        assert account is not None
        if identity is not None and identity.account_id != account.id:
            return back(settings, "taken")
        if identity is None:
            db.add(Identity(account_id=account.id, provider=provider.name, subject=subject))
            try:
                db.commit()
            except IntegrityError:
                # The same identity was linked or signed up at the same moment.
                db.rollback()
                return back(settings, "taken")
        return back(settings)

    if identity is not None:
        target = identity.account
    elif settings.oauth_signup and auth.master_exists(db):
        try:
            target = member_for(db, provider.name, subject)
        except IntegrityError:
            # Two callbacks for one new person at once: the other one won.
            db.rollback()
            identity = find_identity(db, provider.name, subject)
            if identity is None:
                return back(settings, "provider")
            target = identity.account
    else:
        return back(settings, "not_linked")
    response = back(settings)
    set_cookie(response, request, auth.create_session(db, target))
    return response


@router.get("/accounts")
def list_accounts(db: Db, _: Master) -> list[dict[str, Any]]:
    accounts = db.scalars(
        select(Account).options(selectinload(Account.identities)).order_by(Account.id)
    )
    return [
        {
            "id": a.id,
            "username": a.username,
            "role": a.role,
            "created_at": a.created_at,
            "providers": sorted({i.provider for i in a.identities}),
        }
        for a in accounts
    ]


@router.delete("/accounts/{account_id}", status_code=204)
def remove_account(account_id: DbId, db: Db, master: Master) -> None:
    """Remove a member. Their runs stay (the master can still see them)."""
    account = db.get(Account, account_id)
    if account is None:
        raise HTTPException(status_code=404, detail="Account not found.")
    if account.id == master.id or account.role == "master":
        raise HTTPException(status_code=409, detail="The master account cannot be removed.")
    db.delete(account)
    db.commit()


@router.get("/auth/identities")
def my_identities(account: SignedIn) -> list[dict[str, Any]]:
    return [
        {"id": i.id, "provider": i.provider, "linked_at": i.created_at} for i in account.identities
    ]


@router.delete("/auth/identities/{identity_id}", status_code=204)
def unlink(identity_id: DbId, db: Db, account: SignedIn) -> None:
    identity = db.get(Identity, identity_id)
    if identity is None or identity.account_id != account.id:
        raise HTTPException(status_code=404, detail="Not found.")
    if account.role != "master" and len(account.identities) == 1:
        raise HTTPException(
            status_code=409, detail="This is your only way to sign in, so it cannot be unlinked."
        )
    db.delete(identity)
    db.commit()
