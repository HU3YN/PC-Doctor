"""The customer service report: the shop's details and what the report page
saves with a work-log entry. The customer's name stays in this database."""

from __future__ import annotations

from .conftest import entry


def test_shop_settings_start_empty_and_are_saved_tidied(client):
    assert client.get("/api/settings/shop").json() == {"name": "", "contact": "", "footer": ""}
    saved = client.put(
        "/api/settings/shop",
        json={
            "name": "  KT   Electronics ",
            "contact": " 12 High Street \n\n  01234 567890  ",
            "footer": "Parts carry a 90-day warranty.",
        },
    )
    assert saved.status_code == 200
    assert saved.json() == {
        "name": "KT Electronics",
        "contact": "12 High Street\n\n01234 567890",
        "footer": "Parts carry a 90-day warranty.",
    }
    assert client.get("/api/settings/shop").json() == saved.json()
    # Saving again replaces the row rather than adding one.
    client.put("/api/settings/shop", json={"name": "Shop"})
    assert client.get("/api/settings/shop").json()["name"] == "Shop"


def test_shop_settings_are_checked(client):
    for body in (
        {"name": "x" * 121},
        {"contact": "x" * 501},
        {"contact": "\n".join(["line"] * 7)},
        {"footer": 5},
    ):
        assert client.put("/api/settings/shop", json=body).status_code == 422, body


def test_the_report_saves_only_what_was_sent(client):
    made = client.post(
        "/api/worklog", json=entry(device="Ryzen 5 build", fix="Old fix", steps="Checked PSU")
    ).json()
    assert made["customer"] == "" and made["customer_note"] == ""
    saved = client.patch(
        f"/api/worklog/{made['id']}/report",
        json={"customer": "  Sam   Jones ", "customer_note": "  Keep the vents clear.  "},
    )
    assert saved.status_code == 200
    body = saved.json()
    assert body["customer"] == "Sam Jones"
    assert body["customer_note"] == "Keep the vents clear."
    assert body["fix"] == "Old fix" and body["device"] == "Ryzen 5 build"  # not sent: kept
    assert body["steps"] == "Checked PSU"
    # A name in its own field is expected: no "customer data" warning for it.
    assert body["privacy_warnings"] == []

    body = client.patch(
        f"/api/worklog/{made['id']}/report", json={"fix": "Replaced the PSU", "device": "HP desk"}
    ).json()
    assert (body["fix"], body["device"], body["customer"]) == (
        "Replaced the PSU",
        "HP desk",
        "Sam Jones",
    )
    assert client.get(f"/api/worklog/{made['id']}").json()["customer"] == "Sam Jones"


def test_editing_the_entry_keeps_the_report_fields(client):
    made = client.post("/api/worklog", json=entry()).json()
    client.patch(f"/api/worklog/{made['id']}/report", json={"customer": "Sam"})
    edited = client.put(f"/api/worklog/{made['id']}", json=entry(status="fixed")).json()
    assert edited["customer"] == "Sam"


def test_report_fields_are_checked(client):
    made = client.post("/api/worklog", json=entry()).json()
    for body in ({"customer": "x" * 201}, {"customer_note": "x" * 5001}, {"fix": 3}):
        assert client.patch(f"/api/worklog/{made['id']}/report", json=body).status_code == 422
    assert client.patch("/api/worklog/999/report", json={"customer": "x"}).status_code == 404


def test_the_customer_never_leaves_the_database(client):
    made = client.post("/api/worklog", json=entry(title="Overheats")).json()
    client.patch(
        f"/api/worklog/{made['id']}/report",
        json={"customer": "Zebedee Quux", "customer_note": "Call before 5"},
    )
    for fmt in ("json", "csv", "md"):
        exported = client.get(f"/api/worklog/export?format={fmt}").text
        assert "Zebedee" not in exported and "Call before 5" not in exported, fmt
    # Not searchable, and not a reason for "similar jobs".
    assert client.get("/api/worklog?q=zebedee").json()["total"] == 0
    similar = client.post("/api/worklog/similar", json={"text": "Zebedee Quux"}).json()
    assert similar == []


def test_unknown_fields_are_refused_not_dropped(client):
    client.put("/api/settings/shop", json={"name": "KT Electronics", "contact": "01234 567890"})
    # A misspelt name used to save an empty shop over the real one.
    assert client.put("/api/settings/shop", json={"nmae": "Shop"}).status_code == 422
    assert client.get("/api/settings/shop").json()["name"] == "KT Electronics"
    made = client.post("/api/worklog", json=entry()).json()
    for body in ({"customr": "Sam"}, {"title": "Renamed"}, {"customer": "Sam", "notes": "x"}):
        assert client.patch(f"/api/worklog/{made['id']}/report", json=body).status_code == 422
    after = client.get(f"/api/worklog/{made['id']}").json()
    assert after["customer"] == "" and after["title"] == made["title"]


def test_a_nul_character_is_dropped_not_a_server_error(client):
    # PostgreSQL refuses NUL in text and JSON: the save failed with a 500 there.
    made = client.post("/api/worklog", json=entry()).json()
    saved = client.patch(
        f"/api/worklog/{made['id']}/report",
        json={
            "customer": "Sam\x00",
            "customer_note": "Call\x00 back",
            "fix": "\x00Fan",
            "device": "HP\x00",
        },
    )
    assert saved.status_code == 200
    body = saved.json()
    assert (body["customer"], body["customer_note"], body["fix"], body["device"]) == (
        "Sam",
        "Call back",
        "Fan",
        "HP",
    )
    shop = client.put(
        "/api/settings/shop", json={"name": "KT\x00", "contact": "a\x00\nb", "footer": "\x00"}
    )
    assert shop.status_code == 200
    assert shop.json() == {"name": "KT", "contact": "a\nb", "footer": ""}
    assert client.get("/api/settings/shop").json() == shop.json()
