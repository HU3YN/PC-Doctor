"""A size limit for request bodies, checked before anything reads them.

FastAPI reads and parses a whole JSON body before it runs a route's
dependencies, sign-in checks included. Without a limit, anyone could make the
server hold and parse a body of any size on any route and only then get a 401
(review 2026-12-15: a 48 MB body cost about 570 MB of memory). The upload
routes take large files and check their own size while reading; every other
request body is held to BODY_LIMIT_BYTES.
"""

from __future__ import annotations

import json
import re
from typing import Any

# The routes that take files. Each one limits what it reads itself.
UPLOAD_ROUTES = re.compile(r"^/api/(runs|photos|photo-links/[^/]+/photos|live/[^/]+/samples)/?$")
BODY_LIMIT_BYTES = 4 * 1024 * 1024  # a work-log import of thousands of entries fits


class BodyLimit:
    """Pure ASGI middleware: refuse a body over the limit with 413."""

    def __init__(
        self, app: Any, limit: int = BODY_LIMIT_BYTES, upload_limit: int | None = None
    ) -> None:
        self.app = app
        self.limit = limit
        # The upload routes check a file's size only once the form parser has
        # spooled all of it to disk. Without nginx in front (the portable
        # launcher) a body of any size was read and stored first, so the
        # upload routes get this larger, outer limit (2026-12-16).
        self.upload_limit = upload_limit

    async def __call__(self, scope: dict, receive: Any, send: Any) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        limit = self.limit
        if scope["method"] == "POST" and UPLOAD_ROUTES.match(scope["path"]):
            if self.upload_limit is None:
                await self.app(scope, receive, send)
                return
            limit = self.upload_limit
        for name, value in scope.get("headers", []):
            if name == b"content-length":
                try:
                    declared = int(value)
                except ValueError:
                    declared = 0
                if declared > limit:
                    await self._refuse(send, limit)
                    return
        seen = 0
        over = False
        refused = False

        async def counted_receive() -> dict:
            nonlocal seen, over
            if over:
                return {"type": "http.request", "body": b"", "more_body": False}
            message = await receive()
            if message["type"] == "http.request":
                seen += len(message.get("body", b""))
                if seen > limit:
                    # Stop here: the app sees a cut-off body and answers,
                    # and that answer is replaced with 413 below. (FastAPI
                    # turns an error raised while reading into a 400.)
                    over = True
                    return {"type": "http.request", "body": b"", "more_body": False}
            return message

        async def watched_send(message: dict) -> None:
            nonlocal refused
            if over:
                if not refused:
                    refused = True
                    await self._refuse(send, limit)
                return
            await send(message)

        await self.app(scope, counted_receive, watched_send)

    async def _refuse(self, send: Any, limit: int) -> None:
        body = json.dumps(
            {"detail": f"The request is too large (over {limit // (1024 * 1024)} MB)."}
        ).encode()
        await send(
            {
                "type": "http.response.start",
                "status": 413,
                "headers": [
                    (b"content-type", b"application/json"),
                    (b"content-length", str(len(body)).encode()),
                ],
            }
        )
        await send({"type": "http.response.body", "body": body})
