"""Request bodies over the limit are refused before anything reads them
(review 2026-12-15)."""

from __future__ import annotations

from pcdoctor_api import bodylimit


def test_a_big_json_body_is_refused_before_sign_in_is_checked(client):
    client.cookies.clear()
    big = b'{"format": "pcdoctor-worklog", "entries": [' + b"1," * (3 * 1024 * 1024) + b"1]}"
    response = client.post(
        "/api/worklog/import", content=big, headers={"Content-Type": "application/json"}
    )
    assert response.status_code == 413
    assert "too large" in response.json()["detail"]


def test_a_body_without_a_length_is_counted_as_it_arrives(client):
    def chunks():
        for _ in range(5):
            yield b" " * (1024 * 1024)

    response = client.post(
        "/api/worklog/import", content=chunks(), headers={"Content-Type": "application/json"}
    )
    assert response.status_code == 413


def test_small_bodies_and_uploads_still_work(client, upload):
    # A small JSON body reaches the route (400: not an export).
    assert client.post("/api/worklog/import", json={"format": "x"}).status_code == 400
    # A run upload is not held to the JSON limit.
    assert upload("healthy")["run"]["id"]


def test_the_upload_routes_are_the_only_ones_left_out():
    for path in ("/api/runs", "/api/photos", "/api/photo-links/abc/photos", "/api/live/t/samples"):
        assert bodylimit.UPLOAD_ROUTES.match(path), path
    for path in ("/api/worklog/import", "/api/runs/abc", "/api/runs/reanalysis", "/api/auth/login"):
        assert not bodylimit.UPLOAD_ROUTES.match(path), path


def _send_upload(app, path: str, megabytes: int, declare: bool = True) -> tuple[int, int]:
    """POST a multipart body of ``megabytes`` straight to the ASGI app, as a
    guest; return the status and how many bytes the app read."""
    import asyncio

    boundary = b"pcdoctor"
    head = (
        b"--" + boundary + b'\r\nContent-Disposition: form-data; name="file"; '
        b'filename="run.zip"\r\nContent-Type: application/zip\r\n\r\n'
    )
    chunk = b"P" * (1024 * 1024)
    parts = [head] + [chunk] * megabytes + [b"\r\n--" + boundary + b"--\r\n"]
    total = sum(len(p) for p in parts)
    read = 0
    status = 0

    async def receive() -> dict:
        nonlocal read
        if not parts:
            return {"type": "http.disconnect"}
        body = parts.pop(0)
        read += len(body)
        return {"type": "http.request", "body": body, "more_body": bool(parts)}

    async def send(message: dict) -> None:
        nonlocal status
        if message["type"] == "http.response.start":
            status = message["status"]

    scope = {
        "type": "http",
        "asgi": {"version": "3.0"},
        "http_version": "1.1",
        "method": "POST",
        "scheme": "http",
        "path": path,
        "raw_path": path.encode(),
        "query_string": b"",
        "root_path": "",
        "headers": [
            (b"host", b"testserver"),
            (b"content-type", b"multipart/form-data; boundary=" + boundary),
        ]
        + ([(b"content-length", str(total).encode())] if declare else []),
        "client": ("203.0.113.9", 5000),
        "server": ("testserver", 80),
    }
    asyncio.run(app(scope, receive, send))
    return status, read


def test_an_upload_far_over_its_limit_is_refused_before_it_is_read(client, monkeypatch):
    """Without nginx in front (the portable launcher), an upload route used
    to read and spool the whole body to disk before its own size check, so
    one request could fill the disk (2026-12-16)."""
    from pcdoctor_api.config import get_settings
    from pcdoctor_api.main import create_app

    monkeypatch.setenv("PCDOCTOR_MAX_UPLOAD_MB", "2")
    get_settings.cache_clear()
    app = create_app()
    for path in ("/api/runs", "/api/photo-links/abc/photos", "/api/photos"):
        # A declared length over the limit: refused before reading anything.
        status, read = _send_upload(app, path, 64)
        assert (status, read) == (413, 0), path
        # No length given: counted as it arrives, and cut off at the limit.
        status, read = _send_upload(app, path, 64, declare=False)
        assert status == 413 and read < 30 * 1024 * 1024, (path, read)
