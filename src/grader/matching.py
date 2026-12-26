"""Lenient matching of a kid's transcribed answer against the answer key.

Value matters, format doesn't: ``9.00`` and ``9:00`` are the same time,
``½`` and ``1/2`` the same fraction, ``7r2`` and ``7 R2`` the same quotient.
Three marks:

- ``right``: same value, in any accepted spelling of the key's form.
- ``wrong``: a readable answer with a different value.
- ``check``: blank, unreadable, low model confidence, or the same value in a
  different form (``2/4`` for ``1/2``) that the owner should judge.

The answer type is inferred from the key's format. The model never sees the
key; this module is the only place right/wrong is decided.
"""

import re
from decimal import Decimal, InvalidOperation
from fractions import Fraction
from typing import Literal, Optional

Mark = Literal["right", "wrong", "check"]
RIGHT: Mark = "right"
WRONG: Mark = "wrong"
CHECK: Mark = "check"

_VULGAR_FRACTIONS = {
    "½": "1/2",
    "⅓": "1/3",
    "⅔": "2/3",
    "¼": "1/4",
    "¾": "3/4",
    "⅕": "1/5",
    "⅖": "2/5",
    "⅗": "3/5",
    "⅘": "4/5",
    "⅙": "1/6",
    "⅚": "5/6",
    "⅐": "1/7",
    "⅛": "1/8",
    "⅜": "3/8",
    "⅝": "5/8",
    "⅞": "7/8",
    "⅑": "1/9",
    "⅒": "1/10",
}

_TIME_KEY = re.compile(r"^(\d{1,2}):(\d{2})$")
_TIME_KID = re.compile(r"^(\d{1,2})[:.;,](\d{1,2})$")
_REMAINDER_KEY = re.compile(r"^(\d+)r(\d+)$")
_REMAINDER_KID = re.compile(r"^(\d+)(?:r|rem|remainder)(\d+)$")
_INTEGER = re.compile(r"^[-+]?\d+$")
_DECIMAL = re.compile(r"^[-+]?(\d+\.\d*|\.\d+)$")
_FRACTION = re.compile(r"^([-+]?\d+)/(\d+)$")
_MIXED = re.compile(r"^(\d+)\+(\d+)/(\d+)$")  # "1 1/2" after spaces become "+"
_THOUSANDS = re.compile(r"^[-+]?\d{1,3}(,\d{3})+(\.\d+)?$")
_COMPARISONS = {"<", ">", "="}


def _clean(text: str) -> str:
    """Lowercase, unify symbols, drop spaces (a space inside a fraction such as
    ``1 1/2`` becomes ``+`` so mixed numbers stay distinguishable)."""
    text = text.strip().lower()
    for vulgar, plain in _VULGAR_FRACTIONS.items():
        # "1½" is a mixed number: keep a separator before the fraction.
        text = re.sub(rf"(\d)\s*{vulgar}", rf"\1 {plain}", text)
        text = text.replace(vulgar, plain)
    text = (
        text.replace("⁄", "/")
        .replace("÷", "/")
        .replace("−", "-")
        .replace("–", "-")
        .replace("＄", "$")
    )
    text = re.sub(r"\s*/\s*", "/", text)
    text = re.sub(r"(\d)\s+(\d+/\d)", r"\1+\2", text)
    return re.sub(r"\s+", "", text)


def _number(text: str) -> Optional[Fraction]:
    """Parse an integer, decimal, fraction, mixed number or money amount."""
    text = text.rstrip(".")  # a trailing full stop is not a decimal point
    cents = text.endswith("¢") or text.endswith("c")
    text = text.removesuffix("¢").removesuffix("c") if cents else text
    text = text.replace("$", "", 1) if text.startswith(("$", "-$")) else text
    if _THOUSANDS.match(text):
        text = text.replace(",", "")
    value: Optional[Fraction] = None
    if _INTEGER.match(text) or _DECIMAL.match(text):
        try:
            value = Fraction(Decimal(text))
        except InvalidOperation:
            return None
    elif m := _FRACTION.match(text):
        if int(m.group(2)) == 0:
            return None
        value = Fraction(int(m.group(1)), int(m.group(2)))
    elif m := _MIXED.match(text):
        if int(m.group(3)) == 0:
            return None
        value = int(m.group(1)) + Fraction(int(m.group(2)), int(m.group(3)))
    if value is None:
        return None
    return value / 100 if cents else value


def _decimal_places(text: str) -> int:
    match = re.search(r"\.(\d+)", text)
    return len(match.group(1)) if match else 0


def _match_time(kid: str, hour: int, minute: int) -> Mark:
    kid = re.sub(r"(am|pm|o'?clock)$", "", kid)
    if m := _TIME_KID.match(kid):
        h, mm = int(m.group(1)), int(m.group(2))
    elif kid.isdecimal() and len(kid) in (3, 4):
        h, mm = int(kid[:-2]), int(kid[-2:])
    elif kid.isdecimal() and len(kid) <= 2:
        # A bare hour ("3") only means 3:00.
        h, mm = int(kid), 0
    else:
        return CHECK
    return RIGHT if (h, mm) == (hour, minute) else WRONG


def _match_remainder(kid: str, quotient: int, remainder: int) -> Mark:
    if m := _REMAINDER_KID.match(kid):
        same = (int(m.group(1)), int(m.group(2))) == (quotient, remainder)
        return RIGHT if same else WRONG
    if _INTEGER.match(kid):
        # "7" is only complete when nothing is left over.
        return RIGHT if remainder == 0 and int(kid) == quotient else WRONG
    # A decimal or fraction might be the same quotient; the owner decides.
    return CHECK


def _match_fraction(kid: str, numerator: int, denominator: int) -> Mark:
    if m := _FRACTION.match(kid):
        if (int(m.group(1)), int(m.group(2))) == (numerator, denominator):
            return RIGHT
    value = _number(kid)
    if value is None:
        return CHECK
    if value == Fraction(numerator, denominator):
        return CHECK  # equivalent, different form: may need simplest form
    return WRONG


def _match_decimal(kid: str, key_text: str, key: Fraction) -> Mark:
    value = _number(kid)
    if value is None:
        return CHECK
    if value == key:
        return RIGHT
    if _FRACTION.match(kid) or _MIXED.match(kid):
        # e.g. "1/3" for a key of 0.333: same quantity, different form.
        return CHECK if abs(value - key) < Fraction(1, 1000) else WRONG
    places = _decimal_places(kid)
    if places < _decimal_places(key_text):
        # The kid rounded to fewer places than the key (0.33 for 0.333).
        if abs(value - key) <= Fraction(1, 2 * 10**places):
            return CHECK
    return WRONG


def _match_integer(kid: str, key: int) -> Mark:
    value = _number(kid)
    if value is None:
        return CHECK
    if value != key:
        return WRONG
    # "12", "012", "12.0" and "1,2"-free spellings are format; "24/2" is a form.
    return CHECK if _FRACTION.match(kid) or _MIXED.match(kid) else RIGHT


def _match_text(kid: str, key: str) -> Mark:
    def letters(text: str) -> str:
        return re.sub(r"[^0-9a-z]", "", text)

    kid_letters = letters(kid)
    if not kid_letters:
        return CHECK
    return RIGHT if kid_letters == letters(key) else WRONG


def match_answer(
    kid_answer: Optional[str], correct: Optional[str], confidence: str = "high"
) -> Mark:
    """Mark one transcribed answer against the key (see module docstring)."""
    if kid_answer is None or correct is None:
        return CHECK
    kid, key = _clean(str(kid_answer)), _clean(str(correct))
    if not kid or not key or confidence != "high":
        return CHECK

    if key in _COMPARISONS:
        kid = {"==": "="}.get(kid, kid)
        if kid in _COMPARISONS:
            return RIGHT if kid == key else WRONG
        return CHECK
    if m := _TIME_KEY.match(key):
        return _match_time(kid, int(m.group(1)), int(m.group(2)))
    if m := _REMAINDER_KEY.match(key):
        return _match_remainder(kid, int(m.group(1)), int(m.group(2)))
    if m := _FRACTION.match(key):
        return _match_fraction(kid, int(m.group(1)), int(m.group(2)))
    key_value = _number(key)
    if key_value is not None and _INTEGER.match(key.replace(",", "")):
        return _match_integer(kid, int(key_value))
    if key_value is not None:
        return _match_decimal(kid, key.replace("$", ""), key_value)
    return _match_text(kid, key)
