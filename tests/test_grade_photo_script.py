"""The accuracy-check script's scoring (no API call)."""

import importlib.util
from pathlib import Path

from src.grader.reader import ReadAnswer, Transcription

_PATH = Path(__file__).resolve().parent.parent / "scripts" / "grade_photo.py"
_spec = importlib.util.spec_from_file_location("grade_photo", _PATH)
grade_photo = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(grade_photo)


def test_score_counts_agreement_and_false_rights():
    transcription = Transcription(
        serial="WS-1a2b3c4d",
        answers=[
            ReadAnswer(1, "5", "high", None),
            ReadAnswer(2, "8:05", "high", None),  # misread of 8:85: marked right
            ReadAnswer(3, "1/2", "low", None),  # check, truth says right
        ],
    )
    case = {"key": ["5", "8:05", "1/2", "7"], "truth": ["5", "8:85", "1/2", ""]}

    rows, agree, false_right = grade_photo.score(transcription, case)

    assert [r[4] for r in rows] == ["right", "right", "check", "check"]
    assert [r[5] for r in rows] == ["right", "wrong", "right", "check"]
    assert (agree, false_right) == (2, 1)
