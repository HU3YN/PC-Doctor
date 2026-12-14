"""The collector zip a dashboard hands to another PC carries send-to.txt with
the dashboard's address, so the collector can offer to send its result back."""

from __future__ import annotations

import io
import zipfile

import pytest

from pcdoctor_api.config import get_settings

SEND_TO = "PCDoctor-collector/send-to.txt"


def entries(data: bytes) -> dict[str, bytes]:
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        return {name: archive.read(name) for name in archive.namelist()}


def test_a_download_from_another_pc_names_this_server(client):
    response = client.get("/api/collector.zip", headers={"host": "192.168.1.20:8080"})
    # This copy names an address: no cache may keep it for someone else.
    assert response.headers["cache-control"] == "no-store"
    served = entries(response.content)
    plain = entries(client.get("/api/collector.zip?plain=1").content)
    assert served[SEND_TO] == b"http://192.168.1.20:8080\r\n"
    # Everything else is the release's bytes.
    assert {k: v for k, v in served.items() if k != SEND_TO} == plain
    assert SEND_TO not in plain


@pytest.mark.parametrize(
    "headers",
    [
        {"host": "localhost:8080"},
        {"host": "127.0.0.1:8080"},
        {"host": "[::1]:8080"},
        {"host": "pc.localhost"},
        {"host": "192.168.1.20:8080", "x-forwarded-for": "10.0.0.5"},
        {"host": "192.168.1.20:8080", "forwarded": "for=10.0.0.5"},
        {"host": "evil.example@attacker"},
        {"host": "localhost.:8080"},
        {"host": "127.1:8080"},
        {"host": "2130706433"},
        {"host": "0.0.0.0:8080"},
        {"host": "[::]:8080"},
        {"host": "192.168.1.20:8080", "x-real-ip": "10.0.0.5"},
        {"host": "192.168.1.20:8080", "x-forwarded-host": "pc"},
    ],
)
def test_no_address_when_it_would_not_work_or_is_not_known(client, headers):
    assert SEND_TO not in entries(client.get("/api/collector.zip", headers=headers).content)


def test_the_public_address_wins(client, monkeypatch):
    monkeypatch.setenv("PCDOCTOR_PUBLIC_URL", "https://pcdoctor.example.org/")
    get_settings.cache_clear()
    data = entries(client.get("/api/collector.zip", headers={"host": "localhost:8080"}).content)
    assert data[SEND_TO] == b"https://pcdoctor.example.org\r\n"


def test_a_public_address_with_a_path_is_not_used(client, monkeypatch):
    # The collector only accepts a server address without a path.
    monkeypatch.setenv("PCDOCTOR_PUBLIC_URL", "https://example.org/pcdoctor")
    get_settings.cache_clear()
    assert SEND_TO not in entries(client.get("/api/collector.zip").content)


def test_a_proxy_that_is_trusted_gives_no_address(client, monkeypatch):
    monkeypatch.setenv("PCDOCTOR_TRUST_PROXY", "true")
    get_settings.cache_clear()
    assert SEND_TO not in entries(
        client.get("/api/collector.zip", headers={"host": "pc:8080"}).content
    )
