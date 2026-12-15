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
