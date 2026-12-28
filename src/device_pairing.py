"""Short-lived, single-use codes that pair the Grader iPhone app."""

import re
import secrets
from urllib.parse import quote

import segno
from flask import request
from markupsafe import Markup

from .database import get_repository
from .database.db import get_conn
from .database.models import Model
from .device_tokens import hash_token, issue_token_with_id

PAIR_PREFIX = "pair_"
PAIR_TTL_SECONDS = 5 * 60
PAIR_SCHEME = "mathtutor-grader"
DEFAULT_DEVICE_NAME = "iPhone"
MAX_NAME_LENGTH = 50


def hash_code(raw: str) -> str:
    """SHA-256 of a pairing code, same pattern as device tokens."""
    return hash_token(raw)


def new_pairing_code() -> str:
    """A 128-bit single-use code. The QR never contains the long-lived token."""
    return PAIR_PREFIX + secrets.token_urlsafe(16)


def normalize_device_name(name) -> str:
    """Trimmed device name, max 50 chars; empty falls back to iPhone."""
    if not isinstance(name, str):
        return DEFAULT_DEVICE_NAME
    trimmed = name.strip()
    if not trimmed:
        return DEFAULT_DEVICE_NAME
    return trimmed[:MAX_NAME_LENGTH]


def request_server_url() -> str:
    """Public origin of this request, honoring the reverse-proxy headers."""
    proto = request.headers.get("X-Forwarded-Proto") or request.scheme or "https"
    proto = proto.split(",")[0].strip() or "https"
    host = request.headers.get("X-Forwarded-Host") or request.host
    host = host.split(",")[0].strip()
    return f"{proto}://{host}"


def pairing_link(server: str, code: str) -> str:
    """Custom-scheme URL encoded in the QR and the same-device link."""
    return (
        f"{PAIR_SCHEME}://pair?server={quote(server, safe='')}"
        f"&code={quote(code, safe='')}"
    )


def pairing_qr_svg(link: str) -> Markup:
    """Inline SVG QR with a white quiet zone; safe to drop into the template.

    Segno emits width/height but no viewBox. The Devices page scales the SVG
    to ~196 px, so a viewBox is required or the code is clipped and unscannable.
    """
    qr = segno.make(link, error="m")
    svg = qr.svg_inline(scale=6, border=2, dark="#111", light="#fff")
    if "viewBox" not in svg:
        match = re.search(
            r'<svg\b[^>]*\bwidth="([\d.]+)"[^>]*\bheight="([\d.]+)"', svg
        )
        if match:
            width, height = match.group(1), match.group(2)
            svg = svg.replace("<svg ", f'<svg viewBox="0 0 {width} {height}" ', 1)
    return Markup(svg)


def start_pairing() -> dict:
    """Create a 5-minute code and invalidate any previous unclaimed one.

    Returns the pairing id, raw code (shown only in the QR / link), expiry,
    and the custom-scheme URL. Only the hash is stored.
    """
    repository = get_repository()
    now = Model.utc_now()
    raw = new_pairing_code()
    pairing_id = Model.generate_id()
    expires_at = now + PAIR_TTL_SECONDS
    with get_conn().transaction():
        repository.delete_unclaimed_pairing_codes()
        repository.create_pairing_code(pairing_id, hash_code(raw), now, expires_at)
    server = request_server_url()
    link = pairing_link(server, raw)
    return {
        "id": pairing_id,
        "code": raw,
        "expires_at": expires_at,
        "server": server,
        "link": link,
        "qr_svg": pairing_qr_svg(link),
    }


def pairing_status(pairing_id: str) -> dict:
    """``waiting``, ``connected``, or ``expired`` for the Devices page poller."""
    row = get_repository().get_pairing_code(pairing_id)
    if row is None:
        return {"state": "expired", "device_name": None}
    if row["claimed_at"] is not None:
        name = DEFAULT_DEVICE_NAME
        token_id = row.get("device_token_id")
        if token_id:
            token = get_repository().get_device_token(token_id)
            if token and token.get("name"):
                name = token["name"]
        return {"state": "connected", "device_name": name}
    if row["expires_at"] <= Model.utc_now():
        return {"state": "expired", "device_name": None}
    return {"state": "waiting", "device_name": None}


def cancel_pairing(pairing_id: str) -> bool:
    """Delete an unclaimed code. Claimed codes stay so status can say connected."""
    return get_repository().delete_pairing_code(pairing_id)


def claim_pairing(code: str, device_name) -> dict | None:
    """Burn a live code and issue a device token, or return None if it cannot.

    The claim UPDATE and token insert run in one transaction so two phones
    cannot both succeed with the same QR.
    """
    if not isinstance(code, str) or not code.startswith(PAIR_PREFIX):
        return None
    name = normalize_device_name(device_name)
    now = Model.utc_now()
    repository = get_repository()
    with get_conn().transaction():
        row = repository.claim_pairing_code(hash_code(code), now)
        if row is None:
            return None
        raw, token_id = issue_token_with_id(name)
        repository.set_pairing_device_token(row["id"], token_id)
    return {
        "token": raw,
        "device_name": name,
        "server": request_server_url(),
    }
