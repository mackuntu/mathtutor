"""Lenient answer matching: every rule from the photo-grader spec."""

import pytest

from src.grader.matching import match_answer


def cases(mark, pairs):
    return [
        pytest.param(kid, key, mark, id=f"{kid!r}-vs-{key!r}") for kid, key in pairs
    ]


RIGHT = cases(
    "right",
    [
        # Spaces, case, leading zeros, thousands commas.
        ("12", "12"),
        (" 12 ", "12"),
        ("012", "12"),
        ("1,234", "1234"),
        ("1234", "1,234"),
        ("12.0", "12"),
        ("-3", "-3"),
        ("−3", "-3"),
        # Times.
        ("3:05", "3:05"),
        ("3.05", "3:05"),
        ("3:5", "3:05"),
        ("305", "3:05"),
        ("3 05", "3:05"),
        ("9.00", "9:00"),  # spike: punctuation-only miss
        ("9:00 am", "9:00"),
        ("10.50", "10:50"),
        ("1050", "10:50"),
        # Money and decimals.
        ("1.5", "$1.50"),
        ("1.50", "$1.50"),
        ("$1.50", "$1.50"),
        ("$1.5", "$1.50"),
        ("5¢", "$0.05"),
        ("45c", "$0.45"),
        (".45", "$0.45"),
        ("$8", "$8.00"),
        ("1", "1.0"),
        ("0.625", "0.625"),
        # Fractions.
        ("1/2", "1/2"),
        ("½", "1/2"),
        ("1 / 2", "1/2"),
        ("1⁄2", "1/2"),
        ("4/4", "4/4"),
        ("⅝", "5/8"),
        # Remainders.
        ("7 R2", "7 R2"),
        ("7r2", "7 R2"),
        ("7 r 2", "7 R2"),
        ("7R2", "7 R2"),
        ("7 rem 2", "7 R2"),
        ("6", "6 R0"),
        # Roman numerals, letters, words, comparisons.
        ("vii", "VII"),
        ("VII", "VII"),
        ("b", "B"),
        ("(B)", "B"),
        ("Pentagon", "pentagon"),
        ("pentagon.", "pentagon"),
        ("<", "<"),
        (">", ">"),
        ("==", "="),
    ],
)

WRONG = cases(
    "wrong",
    [
        ("13", "12"),
        ("8:85", "8:05"),  # spike: a real misread stays wrong
        ("3:50", "3:05"),
        ("4:05", "3:05"),
        ("2", "3:00"),
        ("$1.05", "$1.50"),
        ("1.6", "$1.50"),
        ("0.61", "0.625"),
        ("1/3", "1/2"),
        ("3/4", "4/4"),
        ("7 R3", "7 R2"),
        ("8 R2", "7 R2"),
        ("7", "7 R2"),
        ("VI", "VII"),
        ("7", "VII"),
        ("A", "B"),
        ("hexagon", "pentagon"),
        (">", "<"),
        ("=", "<"),
        ("0.4", "0.333"),
    ],
)

CHECK = cases(
    "check",
    [
        # Equivalent value, different form: owner decides.
        ("2/4", "1/2"),
        ("0.5", "1/2"),
        ("1", "4/4"),
        ("1 1/2", "3/2"),
        ("1½", "3/2"),
        ("24/2", "12"),
        ("1/3", "0.333"),
        ("0.33", "0.333"),
        ("0.63", "0.625"),
        ("0.62", "0.625"),
        ("7.5", "7 R1"),
        # Unreadable for the key's type.
        ("abc", "12"),
        ("?", "1/2"),
        ("x", "3:05"),
        ("less", "<"),
        ("1,5", "1.5"),
        ("--", "VII"),
    ],
)


@pytest.mark.parametrize("kid, key, mark", RIGHT + WRONG + CHECK)
def test_match_answer(kid, key, mark):
    assert match_answer(kid, key) == mark


@pytest.mark.parametrize("kid", [None, "", "   "])
def test_blank_answer_is_check(kid):
    assert match_answer(kid, "12") == "check"


@pytest.mark.parametrize("key", ["12", "3:05", "1/2", "7 R2", "0.5", "<"])
def test_superscript_digit_is_check(key):
    """str.isdigit() is true for a superscript digit, which int() can't parse."""
    assert match_answer("²", key) == "check"


@pytest.mark.parametrize("key", [None, "", " "])
def test_missing_key_is_check(key):
    assert match_answer("12", key) == "check"


@pytest.mark.parametrize("confidence", ["low", "medium", ""])
def test_low_confidence_is_check_even_when_value_matches(confidence):
    assert match_answer("12", "12", confidence=confidence) == "check"


def test_low_confidence_wrong_answer_is_check_not_wrong():
    assert match_answer("13", "12", confidence="low") == "check"


def test_non_string_key_is_accepted():
    # Older rows may hold numeric keys.
    assert match_answer("12", 12) == "right"


def test_every_generated_answer_matches_itself():
    """Each key the generator produces is right against its own text."""
    import logging

    from src.problem_generator import ProblemGenerator

    logging.disable(logging.CRITICAL)
    try:
        generator = ProblemGenerator()
        for age in range(5, 13):
            for difficulty in (0.1, 0.5, 0.9):
                _, answers = generator.generate_math_problems(
                    age=age, count=50, difficulty=difficulty
                )
                for answer in answers:
                    assert match_answer(str(answer), answer) == "right", answer
    finally:
        logging.disable(logging.NOTSET)
