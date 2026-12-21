"""Grade a worksheet photo: transcribe, find the worksheet, match, save.

One grading result per worksheet; the latest write wins. Photo grading writes
the same score fields as manual web grading (``incorrect_problems`` as 0-based
indices, ``completed``). While any mark is ``check`` the sheet is not
``completed``: it shows as "needs review" and is not scored.
"""

import logging
from typing import Callable, Optional

from ..database import PostgresRepository
from ..database.models import Child, Model, Worksheet
from . import reader
from .matching import CHECK, WRONG, match_answer

logger = logging.getLogger(__name__)

MARKS = ("right", "wrong", "check")
MAX_PHOTO_BYTES = 4 * 1024 * 1024

# ReaderError.code -> (HTTP status, API error code)
_READER_ERRORS = {
    "not_configured": (503, "reader_unavailable"),
    "unavailable": (503, "reader_unavailable"),
    "refused": (422, "not_a_worksheet"),
    "not_worksheet": (422, "not_a_worksheet"),
    "truncated": (502, "reader_failed"),
    "failed": (502, "reader_failed"),
}


class GradeError(Exception):
    """A grading failure the app can show: HTTP ``status`` and ``code``."""

    def __init__(self, status: int, code: str, message: str, **extra):
        super().__init__(message)
        self.status, self.code, self.message, self.extra = status, code, message, extra

    def body(self) -> dict:
        return {"error": self.code, "message": self.message, **self.extra}


def _owned(
    repository: PostgresRepository, worksheet: Optional[Worksheet], owner_email: str
):
    """(worksheet, child) if the owner's child has this worksheet, else None."""
    if worksheet is None:
        return None
    child = repository.get_child_by_id(worksheet.child_id)
    if child is None or child.parent_email != owner_email:
        return None
    return worksheet, child


def _not_found() -> GradeError:
    return GradeError(404, "not_found", "Worksheet not found.")


def _key(worksheet: Worksheet, number: int) -> Optional[str]:
    answers = worksheet.correct_answers or []
    if number > len(answers) or answers[number - 1] is None:
        return None
    return str(answers[number - 1])


def _apply_score(worksheet: Worksheet) -> None:
    """Derive the shared score fields from the current marks."""
    problems = worksheet.grading["problems"]
    worksheet.incorrect_problems = [
        p["number"] - 1 for p in problems if p["mark"] == WRONG
    ]
    worksheet.completed = all(p["mark"] != CHECK for p in problems)


def build_result(worksheet: Worksheet, child: Child) -> dict:
    """The GradeResult the app shows (see the photo-grader plan)."""
    grading = worksheet.grading
    problems = [
        {
            "number": p["number"],
            "kid_answer": p["kid_answer"],
            "correct_answer": _key(worksheet, p["number"]) or "",
            "mark": p["mark"],
            "box": p["box"],
        }
        for p in grading["problems"]
    ]
    return {
        "worksheet_id": worksheet.id,
        "serial": worksheet.serial_number,
        "child_name": child.name,
        "graded_at": grading["graded_at"],
        "tally": {m: sum(p["mark"] == m for p in problems) for m in MARKS},
        "problems": problems,
    }


def _find_by_serial(repository, serial: Optional[str], owner_email: str):
    if serial is None:
        raise GradeError(
            422, "serial_unreadable", "Couldn't read the serial. Pick the worksheet."
        )
    owned = [
        found
        for w in repository.get_worksheets_by_serial(serial)
        if (found := _owned(repository, w, owner_email))
    ]
    if len(owned) != 1:
        raise GradeError(
            422,
            "unknown_serial",
            f"No single worksheet matches {serial}. Pick the worksheet.",
            serial=serial,
        )
    return owned[0]


def grade_photo(
    jpeg: bytes,
    owner_email: str,
    worksheet_id: Optional[str] = None,
    transcribe: Optional[Callable[[bytes], reader.Transcription]] = None,
) -> dict:
    """Transcribe a photo, mark it against the key, save it, return GradeResult."""
    if len(jpeg) > MAX_PHOTO_BYTES:
        raise GradeError(413, "image_too_large", "Photo is larger than 4 MB.")
    try:
        reader.jpeg_size(jpeg)
    except ValueError:
        raise GradeError(400, "bad_image", "The photo must be a JPEG.")

    repository = PostgresRepository()
    found = None
    if worksheet_id:  # Check before paying for a Claude call.
        found = _owned(repository, repository.get_worksheet(worksheet_id), owner_email)
        if found is None:
            raise _not_found()

    try:
        transcription = (transcribe or reader.transcribe)(jpeg)
    except reader.ReaderError as e:
        status, code = _READER_ERRORS.get(e.code, (502, "reader_failed"))
        raise GradeError(status, code, e.message)

    if found is None:
        found = _find_by_serial(repository, transcription.serial, owner_email)
    worksheet, child = found

    read = {a.number: a for a in transcription.answers}
    extra = sorted(set(read) - set(range(1, worksheet.problem_count + 1)))
    if extra:
        logger.info("Ignoring answers beyond the sheet's problems: %s", extra)
    problems = []
    for number in range(1, worksheet.problem_count + 1):
        answer = read.get(number)
        kid = answer.answer if answer else None
        confidence = answer.confidence if answer else "low"
        mark = match_answer(kid, _key(worksheet, number), confidence)
        problems.append(
            {
                "number": number,
                "kid_answer": kid,
                "confidence": confidence,
                "box": answer.box if answer else None,
                "auto_mark": mark,
                "mark": mark,
            }
        )
    worksheet.grading = {
        "version": 1,
        "source": "photo",
        "model": reader.MODEL,
        "graded_at": Model.utc_now(),
        "serial_read": transcription.serial,
        "problems": problems,
    }
    _apply_score(worksheet)
    repository.update_worksheet(worksheet)
    return build_result(worksheet, child)


def parse_marks(body) -> dict:
    """Validate a PATCH body ``{"marks": {"<number>": mark}}`` -> {int: mark}."""
    marks = body.get("marks") if isinstance(body, dict) else None
    if not isinstance(marks, dict) or not marks:
        raise GradeError(400, "bad_marks", 'Send {"marks": {"<number>": "<mark>"}}.')
    parsed = {}
    for number, mark in marks.items():
        if not str(number).isdigit() or mark not in MARKS:
            raise GradeError(400, "bad_marks", f"Invalid mark {number!r}: {mark!r}.")
        parsed[int(number)] = mark
    return parsed


def apply_marks(worksheet_id: str, owner_email: str, marks: dict) -> dict:
    """Owner flips marks on a photo-graded sheet; saves and returns GradeResult."""
    repository = PostgresRepository()
    found = _owned(repository, repository.get_worksheet(worksheet_id), owner_email)
    if found is None or found[0].grading is None:
        raise _not_found()
    worksheet, child = found
    by_number = {p["number"]: p for p in worksheet.grading["problems"]}
    unknown = sorted(set(marks) - set(by_number))
    if unknown:
        raise GradeError(400, "bad_marks", f"No problem numbered {unknown[0]}.")
    for number, mark in marks.items():
        by_number[number]["mark"] = mark
    _apply_score(worksheet)
    repository.update_worksheet(worksheet)
    return build_result(worksheet, child)
