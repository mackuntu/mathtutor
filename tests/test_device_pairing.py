"""Tests for QR pairing codes, claim, status polling, and the Devices page."""

import hashlib
import re
import threading

import pytest

from src.database.db import get_conn
from src.database.models import Model
from src.device_pairing import (
    PAIR_PREFIX,
    PAIR_TTL_SECONDS,
    hash_code,
    pairing_link,
)
from src.device_tokens import issue_token
from tests.conftest import bearer


@pytest.fixture(autouse=True)
def _owner_configured(owner_env):
    """Every test in this module runs with the owner configured."""


def _pair(logged_in):
    response = logged_in.post("/settings/devices/pair")
    assert response.status_code == 200
    html = response.get_data(as_text=True)
    match = re.search(r"pair_[A-Za-z0-9_-]+", html)
    assert match, html
    pairing_id = re.search(r'data-pairing-id="([^"]+)"', html).group(1)
    return response, html, match.group(0), pairing_id


def test_pair_requires_login(client, db):
    assert client.post("/settings/devices/pair").status_code == 302
    assert client.get("/settings/devices/pair/abc/status").status_code == 302
    assert client.post("/settings/devices/pair/abc/cancel").status_code == 302


def test_devices_page_offers_pair_iphone_and_collapsed_manual_setup(logged_in):
    html = logged_in.get("/settings/devices").get_data(as_text=True)
    assert "Connect the Grader iPhone app, or a Raspberry Pi" in html
    assert "Pair iPhone" in html
    assert "Connect the Grader app on your iPhone." in html
    assert "<details" in html
    assert "Manual setup" in html
    assert "Create token" in html
    assert "Scan with Grader on your iPhone" not in html


def test_pair_creates_hashed_five_minute_code_and_qr(logged_in, repository):
    before = Model.utc_now()
    response, html, raw, pairing_id = _pair(logged_in)
    after = Model.utc_now()

    assert raw.startswith(PAIR_PREFIX)
    assert "Scan with Grader on your iPhone" in html
    assert "Waiting for scan" in html
    assert "Open in Grader app" in html
    assert "<svg" in html
    assert "viewBox=" in html
    assert "mt_" not in html
    assert "no-store" in response.headers["Cache-Control"]

    stored = get_conn().execute("SELECT * FROM device_pairing_codes").fetchall()
    assert len(stored) == 1
    row = stored[0]
    assert row["id"] == pairing_id
    assert raw not in "".join(str(v) for v in row.values())
    assert row["code_hash"] == hashlib.sha256(raw.encode()).hexdigest()
    assert row["code_hash"] == hash_code(raw)
    assert row["claimed_at"] is None
    assert before + PAIR_TTL_SECONDS <= row["expires_at"] <= after + PAIR_TTL_SECONDS
    assert pairing_link("http://localhost", raw) in html or raw in html


def test_new_pairing_invalidates_previous_unclaimed_code(logged_in, repository):
    _response, _html, first, first_id = _pair(logged_in)
    _response, _html, second, second_id = _pair(logged_in)
    assert first != second
    assert first_id != second_id

    status = logged_in.get(f"/settings/devices/pair/{first_id}/status").get_json()
    assert status["state"] == "expired"

    claim_first = logged_in.post(
        "/api/devices/pair/claim", json={"code": first, "device_name": "iPhone"}
    )
    assert claim_first.status_code == 410

    claim_second = logged_in.post(
        "/api/devices/pair/claim", json={"code": second, "device_name": "iPhone"}
    )
    assert claim_second.status_code == 200


def test_status_waiting_then_connected(logged_in, repository):
    _response, _html, raw, pairing_id = _pair(logged_in)

    waiting = logged_in.get(f"/settings/devices/pair/{pairing_id}/status")
    assert waiting.status_code == 200
    assert waiting.get_json() == {"state": "waiting", "device_name": None}
    assert "no-store" in waiting.headers["Cache-Control"]

    claim = logged_in.post(
        "/api/devices/pair/claim", json={"code": raw, "device_name": "iPhone"}
    )
    assert claim.status_code == 200
    body = claim.get_json()
    assert body["token"].startswith("mt_")
    assert body["device_name"] == "iPhone"
    assert body["server"]
    assert "no-store" in claim.headers["Cache-Control"]

    connected = logged_in.get(f"/settings/devices/pair/{pairing_id}/status").get_json()
    assert connected == {"state": "connected", "device_name": "iPhone"}

    ping = logged_in.get("/api/ping", headers=bearer(body["token"]))
    assert ping.status_code == 200
    names = [t["name"] for t in repository.list_device_tokens()]
    assert "iPhone" in names


def test_claim_needs_no_session_or_bearer(client, logged_in, repository):
    _response, _html, raw, _pairing_id = _pair(logged_in)
    # Fresh client: the pairing code is the only credential.
    bare = client.application.test_client()
    response = bare.post(
        "/api/devices/pair/claim", json={"code": raw, "device_name": "Kitchen"}
    )
    assert response.status_code == 200
    token = response.get_json()["token"]
    assert bare.get("/api/ping", headers=bearer(token)).status_code == 200


def test_claim_is_single_use(logged_in, repository):
    _response, _html, raw, pairing_id = _pair(logged_in)
    first = logged_in.post(
        "/api/devices/pair/claim", json={"code": raw, "device_name": "iPhone"}
    )
    assert first.status_code == 200
    second = logged_in.post(
        "/api/devices/pair/claim", json={"code": raw, "device_name": "iPhone"}
    )
    assert second.status_code == 410
    assert second.get_json() == {"error": "pairing_expired"}
    assert len(repository.list_device_tokens()) == 1
    stored = (
        get_conn()
        .execute(
            "SELECT claimed_at, device_token_id FROM device_pairing_codes WHERE id = %s",
            (pairing_id,),
        )
        .fetchone()
    )
    assert stored["claimed_at"] is not None
    assert stored["device_token_id"] is not None


def test_expired_code_is_rejected(logged_in, repository):
    _response, _html, raw, pairing_id = _pair(logged_in)
    get_conn().execute(
        "UPDATE device_pairing_codes SET expires_at = %s WHERE id = %s",
        (Model.utc_now() - 1, pairing_id),
    )

    status = logged_in.get(f"/settings/devices/pair/{pairing_id}/status").get_json()
    assert status["state"] == "expired"

    claim = logged_in.post(
        "/api/devices/pair/claim", json={"code": raw, "device_name": "iPhone"}
    )
    assert claim.status_code == 410
    assert claim.get_json() == {"error": "pairing_expired"}
    assert repository.list_device_tokens() == []


@pytest.mark.parametrize(
    "payload",
    [
        {},
        {"code": ""},
        {"code": "mt_not_a_pairing_code"},
        {"code": "pair_totally-wrong"},
        {"code": None},
    ],
)
def test_invalid_code_rejected(logged_in, repository, payload):
    _pair(logged_in)
    response = logged_in.post("/api/devices/pair/claim", json=payload)
    assert response.status_code == 410
    assert response.get_json() == {"error": "pairing_expired"}
    assert repository.list_device_tokens() == []


def test_claim_rejects_non_json(client, db):
    response = client.post("/api/devices/pair/claim", data="nope")
    assert response.status_code == 400


def test_empty_device_name_falls_back_to_iphone(logged_in, repository):
    _response, _html, raw, _pairing_id = _pair(logged_in)
    response = logged_in.post(
        "/api/devices/pair/claim", json={"code": raw, "device_name": "   "}
    )
    assert response.status_code == 200
    assert response.get_json()["device_name"] == "iPhone"
    assert repository.list_device_tokens()[0]["name"] == "iPhone"


def test_device_name_is_trimmed_and_capped(logged_in, repository):
    _response, _html, raw, _pairing_id = _pair(logged_in)
    long_name = "  " + ("N" * 60) + "  "
    response = logged_in.post(
        "/api/devices/pair/claim", json={"code": raw, "device_name": long_name}
    )
    assert response.status_code == 200
    assert response.get_json()["device_name"] == "N" * 50


def test_cancel_deletes_unused_code(logged_in, repository):
    _response, _html, raw, pairing_id = _pair(logged_in)
    cancel = logged_in.post(f"/settings/devices/pair/{pairing_id}/cancel")
    assert cancel.status_code == 302

    status = logged_in.get(f"/settings/devices/pair/{pairing_id}/status").get_json()
    assert status["state"] == "expired"

    claim = logged_in.post(
        "/api/devices/pair/claim", json={"code": raw, "device_name": "iPhone"}
    )
    assert claim.status_code == 410
    assert repository.list_device_tokens() == []


def test_claim_is_atomic_under_concurrency(app, logged_in, repository):
    _response, _html, raw, _pairing_id = _pair(logged_in)
    results = []

    def worker():
        client = app.test_client()
        response = client.post(
            "/api/devices/pair/claim", json={"code": raw, "device_name": "iPhone"}
        )
        results.append(response.status_code)

    threads = [threading.Thread(target=worker) for _ in range(8)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()

    assert results.count(200) == 1
    assert results.count(410) == 7
    assert len(repository.list_device_tokens()) == 1


def test_manual_token_create_still_works_with_pairing_ui(logged_in, repository):
    response = logged_in.post("/settings/devices", data={"name": "Kitchen Pi"})
    assert response.status_code == 200
    html = response.get_data(as_text=True)
    raw = re.search(r"mt_[A-Za-z0-9_-]+", html).group(0)
    assert "Kitchen Pi" in html
    assert logged_in.get("/api/ping", headers=bearer(raw)).status_code == 200
    # After creating a token the Manual setup disclosure is open so the secret is visible.
    assert "open" in html


def test_existing_token_unaffected_by_pairing(logged_in, repository):
    raw_token = issue_token("Pi")
    _response, _html, code, _pairing_id = _pair(logged_in)
    logged_in.post(
        "/api/devices/pair/claim", json={"code": code, "device_name": "iPhone"}
    )
    assert logged_in.get("/api/ping", headers=bearer(raw_token)).status_code == 200
