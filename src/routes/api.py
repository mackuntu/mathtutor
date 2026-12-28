"""JSON API routes for device clients (Raspberry Pi, iOS app)."""

import logging

from flask import Blueprint, g, jsonify, request
from psycopg import DataError
from werkzeug.exceptions import RequestEntityTooLarge

from .. import worksheet_service
from ..grader import service as grader
from ..database import PostgresRepository
from ..device_pairing import claim_pairing
from ..device_tokens import require_api_auth
from .common import json_body

logger = logging.getLogger(__name__)

bp = Blueprint("api", __name__, url_prefix="/api")

RECENT_DEFAULT = 20
RECENT_MAX = 50


def _not_found():
    return jsonify({"error": "not found"}), 404


@bp.route("/ping")
@require_api_auth
def ping():
    """Lets a client verify its credentials."""
    return jsonify({"ok": True})


@bp.route("/devices/pair/claim", methods=["POST"])
def claim_device_pair():
    """Swap a short-lived pairing code for a normal device token.

    The code is the credential: no session or bearer token. Invalid, expired,
    and already-used codes all answer 410 so a scanner cannot probe which.
    """
    body = json_body()
    if not isinstance(body, dict):
        return jsonify({"error": "bad_request", "message": "Send a JSON object."}), 400
    claimed = claim_pairing(body.get("code"), body.get("device_name"))
    if claimed is None:
        return jsonify({"error": "pairing_expired"}), 410
    response = jsonify(claimed)
    response.headers["Cache-Control"] = "no-store"
    response.headers["Pragma"] = "no-cache"
    return response


@bp.route("/children")
@require_api_auth
def list_children():
    """The owner's children, as the minimal fields a device needs."""
    repository = PostgresRepository()
    children = repository.get_children_by_parent(g.user.email)
    totals = repository.get_child_totals(g.user.email)
    return jsonify(
        {
            "children": [
                {
                    "id": c.id,
                    "name": c.name,
                    "age": c.age,
                    "grade": c.grade,
                    "totals": totals[c.id].to_dict(),
                }
                for c in children
            ]
        }
    )


@bp.route("/children/<child_id>/worksheets", methods=["POST"])
@require_api_auth
def new_worksheet(child_id):
    """Generate a new worksheet for a child and return it as printable HTML."""
    child = PostgresRepository().get_child_by_id(child_id)
    if child is None or child.parent_email != g.user.email:
        return _not_found()
    worksheet = worksheet_service.generate_for_child(child)
    html = worksheet_service.render_printable(worksheet, child)
    return (
        jsonify(
            {
                "worksheet_id": worksheet.id,
                "serial": worksheet.serial_number,
                "html": html,
            }
        ),
        201,
    )


@bp.route("/worksheets/recent")
@require_api_auth
def recent_worksheets():
    """The owner's newest worksheets, or only ``child_id``'s: the app's picker when
    a serial can't be used, and its list of a child's sheets."""
    limit = request.args.get("limit", RECENT_DEFAULT, type=int)
    limit = max(1, min(limit, RECENT_MAX))
    rows = PostgresRepository().get_recent_worksheets_for_parent(
        g.user.email, limit, request.args.get("child_id")
    )
    return jsonify(
        {
            "worksheets": [
                {
                    "id": worksheet.id,
                    "serial": worksheet.serial_number,
                    "child_id": child.id,
                    "child_name": child.name,
                    "created_at": worksheet.created_at,
                    "problem_count": worksheet.problem_count,
                    "status": worksheet.grading_status,
                    "right": worksheet.right_count if worksheet.completed else None,
                    "has_marks": worksheet.grading is not None,
                }
                for worksheet, child in rows
            ]
        }
    )


@bp.errorhandler(grader.GradeError)
def _grade_error(error: grader.GradeError):
    return jsonify(error.body()), error.status


@bp.errorhandler(DataError)
def _bad_value(error: DataError):
    """Postgres can't take a value from the request, such as an id with a NUL."""
    logger.warning("Rejected a request value: %s", error)
    return jsonify({"error": "bad_request", "message": "Invalid value."}), 400


@bp.errorhandler(RequestEntityTooLarge)
def _too_large(_error):
    return (
        jsonify({"error": "image_too_large", "message": "Photo is larger than 4 MB."}),
        413,
    )


@bp.route("/grade", methods=["POST"])
@require_api_auth
def grade():
    """Grade a photo (multipart ``photo``; optional ``worksheet_id`` skips the serial)."""
    photo = request.files.get("photo")
    if photo is None:
        raise grader.GradeError(400, "missing_photo", "Attach the photo as 'photo'.")
    worksheet_id = (request.form.get("worksheet_id") or "").strip() or None
    result = grader.grade_photo(photo.read(), g.user.email, worksheet_id)
    return jsonify(result)


@bp.route("/grade/<worksheet_id>")
@require_api_auth
def stored_grade(worksheet_id):
    """The saved result of a photo-graded worksheet, to review it again."""
    return jsonify(grader.stored_result(worksheet_id, g.user.email))


@bp.route("/grade/<worksheet_id>", methods=["PATCH"])
@require_api_auth
def edit_grade(worksheet_id):
    """The owner corrects the grader: ``marks`` (``{"<number>":
    "right"|"wrong"|"check"}``), typed ``answers`` (``{"<number>": "<text>"}``)
    or both."""
    marks, answers = grader.parse_edits(json_body())
    return jsonify(grader.apply_edits(worksheet_id, g.user.email, marks, answers))
