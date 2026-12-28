"""Grade a worksheet photo: transcribe, find the worksheet, match, save.

One grading result per worksheet; the latest write wins. Photo grading writes
the same score fields as manual web grading (``incorrect_problems`` as 0-based
indices, ``completed``), and manual grading rewrites the photo marks to match.
While any mark is ``check`` the sheet is not ``completed``: it shows as "needs
review" and is not scored.
"""

import logging
import re
from typing import Callable, Optional

from ..database import PostgresRepository
from ..database.models import Child, Model, Worksheet
from . import reader
from .matching import CHECK, RIGHT, WRONG, match_answer

logger = logging.getLogger(__name__)

MARKS = ("right", "wrong", "check")
MAX_PHOTO_BYTES = 4 * 1024 * 1024
MAX_ANSWER_LENGTH = 40

# A 1-based problem number as a JSON key. Not str.isdigit(): that accepts "²".
_NUMBER = re.compile(r"[1-9][0-9]{0,3}")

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


def _owned_photo_graded(
    repository: PostgresRepository, worksheet: Optional[Worksheet], owner_email: str
):
    """(worksheet, child) if the owner's child has this sheet and it was graded
    from a photo, else 404."""
    found = _owned(repository, worksheet, owner_email)
    if found is None or found[0].grading is None:
        raise _not_found()
    return found


def _key(worksheet: Worksheet, number: int) -> Optional[str]:
    answers = worksheet.correct_answers or []
    if number > len(answers) or answers[number - 1] is None:
        return None
    return str(answers[number - 1])


def _text(worksheet: Worksheet, number: int) -> str:
    """The problem as printed: its text and prompt, whichever it has."""
    if number > worksheet.problem_count:
        return ""
    problem = worksheet.problems[number - 1]
    if not isinstance(problem, dict):  # Older worksheets stored bare strings.
        return str(problem)
    return " · ".join(filter(None, (problem.get("text"), problem.get("prompt"))))


def _apply_score(worksheet: Worksheet) -> None:
    """Derive the shared score fields from the current marks."""
    problems = worksheet.grading["problems"]
    worksheet.incorrect_problems = [
        p["number"] - 1 for p in problems if p["mark"] == WRONG
    ]
    worksheet.completed = all(p["mark"] != CHECK for p in problems)


def build_result(worksheet: Worksheet, child: Child) -> dict:
    """The GradeResult the app shows (see the scores-and-corrections plan).

    Call it after saving: the child's totals are read from the database.
    """
    grading = worksheet.grading
    totals = PostgresRepository().get_child_totals(child.parent_email)
    if child.id not in totals:  # Deleted, with its sheets, during the read.
        raise _not_found()
    problems = [
        {
            "number": p["number"],
            "kid_answer": p["kid_answer"],
            "correct_answer": _key(worksheet, p["number"]) or "",
            "mark": p["mark"],
            "box": p["box"],
            "text": _text(worksheet, p["number"]),
            # Stored only once the owner has typed an answer over the reader's.
            "read_answer": p.get("read_answer", p["kid_answer"]),
            "corrected": "read_answer" in p,
        }
        for p in grading["problems"]
    ]
    return {
        "worksheet_id": worksheet.id,
        "serial": worksheet.serial_number,
        "child_id": child.id,
        "child_name": child.name,
        "child_totals": totals[child.id].to_dict(),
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


def stored_result(worksheet_id: str, owner_email: str) -> dict:
    """The saved GradeResult of a photo-graded sheet, to open it again."""
    repository = PostgresRepository()
    worksheet = repository.get_worksheet(worksheet_id)
    return build_result(*_owned_photo_graded(repository, worksheet, owner_email))


def _valid_mark(mark) -> Optional[str]:
    return mark if mark in MARKS else None


def _valid_answer(answer) -> Optional[str]:
    """The trimmed text, or None unless it is 1 to 40 printable characters."""
    text = answer.strip() if isinstance(answer, str) else ""
    return text if text.isprintable() and 0 < len(text) <= MAX_ANSWER_LENGTH else None


def _parse_entries(entries, error: str, valid: Callable) -> dict:
    """``{"<number>": value}`` -> ``{int: valid(value)}``; None means not sent."""
    if entries is None:
        return {}
    if not isinstance(entries, dict):
        raise GradeError(400, error, "Send an object keyed by problem number.")
    parsed = {}
    for number, sent in entries.items():
        value = valid(sent)
        if value is None or not _NUMBER.fullmatch(number):
            raise GradeError(400, error, f"Invalid entry {number!r}: {sent!r}.")
        parsed[int(number)] = value
    return parsed


def parse_edits(body) -> tuple[dict, dict]:
    """Validate a PATCH body and return its (marks, answers), keyed by number.

    ``{"marks": {"<number>": mark}, "answers": {"<number>": text}}``; at least
    one entry is required.
    """
    body = body if isinstance(body, dict) else {}
    marks = _parse_entries(body.get("marks"), "bad_marks", _valid_mark)
    answers = _parse_entries(body.get("answers"), "bad_answers", _valid_answer)
    if not marks and not answers:
        only_answers = "answers" in body and "marks" not in body
        raise GradeError(
            400,
            "bad_answers" if only_answers else "bad_marks",
            'Send {"marks": {"<number>": "<mark>"}, "answers": {"<number>": "<text>"}}.',
        )
    return marks, answers


def apply_edits(
    worksheet_id: str, owner_email: str, marks: dict, answers: dict
) -> dict:
    """Owner corrects a photo-graded sheet; saves and returns GradeResult.

    A typed answer is marked like a read one; an explicit mark then wins.
    """
    repository = PostgresRepository()
    with repository.locked_worksheet(worksheet_id) as locked:
        worksheet, child = _owned_photo_graded(repository, locked, owner_email)
        by_number = {p["number"]: p for p in worksheet.grading["problems"]}
        for edits, error in ((marks, "bad_marks"), (answers, "bad_answers")):
            unknown = sorted(set(edits) - set(by_number))
            if unknown:
                raise GradeError(400, error, f"No problem numbered {unknown[0]}.")
        for number, text in answers.items():
            problem = by_number[number]
            problem.setdefault("read_answer", problem["kid_answer"])
            problem["kid_answer"] = text
            problem["mark"] = match_answer(text, _key(worksheet, number), "high")
        for number, mark in marks.items():
            by_number[number]["mark"] = mark
        _apply_score(worksheet)
        repository.update_worksheet(worksheet)
    return build_result(worksheet, child)


def apply_manual_grades(worksheet: Worksheet, incorrect: list) -> None:
    """Grade by hand: the 0-based ``incorrect`` problems are wrong, the rest right.

    Photo marks, if any, are rewritten to match so none is left to check.
    """
    if worksheet.grading is not None:
        for p in worksheet.grading["problems"]:
            p["mark"] = WRONG if p["number"] - 1 in incorrect else RIGHT
    worksheet.incorrect_problems = incorrect
    worksheet.completed = True
