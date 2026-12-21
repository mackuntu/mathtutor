"""Transcribe a worksheet photo with Claude: the serial and each written answer.

The model only reads. It never sees the problems or the answer key, so it
cannot "correct" a kid's answer toward the expected one; matching happens in
``matching.py``. Boxes come back in pixels of the image Claude processed and
are returned normalized (0-1) to the uploaded image.
"""

import base64
import json
import logging
import math
import os
import re
from dataclasses import dataclass
from typing import Optional

import anthropic

logger = logging.getLogger(__name__)

# Owner decision (spec): Sonnet 5.5 only, no model switching or fallback.
MODEL = "claude-sonnet-5-5"
EFFORT = "high"
MAX_TOKENS = 16000
TIMEOUT_SECONDS = 120.0
MAX_RETRIES = 1

# Claude 4.7+ high-resolution vision tier (docs: vision coordinates).
MAX_EDGE = 2576
MAX_VISUAL_TOKENS = 4784
PATCH = 28

_SERIAL = re.compile(r"WS\s*[-–]?\s*([0-9a-z]{8})", re.IGNORECASE)

PROMPT = """\
This is a photo of a printed MathTutor math worksheet that a child filled in by hand.
The image is {width}x{height} pixels.

Transcribe it. Do not solve any problem and do not judge whether answers are right:
write down exactly what the child wrote, even if it looks wrong.

1. The serial number printed at the top right, after "Serial:" (looks like WS-1a2b3c4d).
   Give "" if you cannot read it.
2. Every problem on the sheet. Problems are laid out in a grid of 5 columns.
   Number them 1, 2, 3, ... in reading order: left to right across the first row,
   then the next row, and so on. Include problems the child left blank.

For each problem give:
- "answer": the child's final answer exactly as written, keeping its form: digits,
  ":" or "." in times, "$" and decimals in money, "1/2" for a stacked fraction,
  "R" for a remainder, letters, words, Roman numerals, or <, >, =. If the child
  crossed out an answer and wrote another one (inside, beside or below the box),
  give the one that is not crossed out. Give "" if the answer box is empty.
- "blank": true if nothing is written for this problem.
- "confidence": "low" if the handwriting is ambiguous or you are guessing any
  character, otherwise "high".
- "box": pixel coordinates (x0, y0 top-left; x1, y1 bottom-right, origin at the
  top-left of the image) tightly around the child's final answer. For a blank
  problem, the empty answer box.

Set "is_worksheet" to false if this is not a photo of a printed math worksheet.
"""

_BOX_SCHEMA = {
    "type": "object",
    "properties": {k: {"type": "integer"} for k in ("x0", "y0", "x1", "y1")},
    "required": ["x0", "y0", "x1", "y1"],
    "additionalProperties": False,
}

OUTPUT_SCHEMA = {
    "type": "object",
    "properties": {
        "is_worksheet": {"type": "boolean"},
        "serial": {"type": "string"},
        "problems": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "number": {"type": "integer"},
                    "answer": {"type": "string"},
                    "blank": {"type": "boolean"},
                    "confidence": {"type": "string", "enum": ["high", "low"]},
                    "box": _BOX_SCHEMA,
                },
                "required": ["number", "answer", "blank", "confidence", "box"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["is_worksheet", "serial", "problems"],
    "additionalProperties": False,
}


class ReaderError(Exception):
    """Transcription failed. ``code`` is one of:

    ``not_configured`` (no or rejected API key), ``unavailable`` (overloaded,
    rate limited, network, timeout), ``refused``, ``not_worksheet``,
    ``truncated`` (hit max_tokens), ``failed`` (anything else).
    """

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code
        self.message = message


@dataclass(frozen=True)
class ReadAnswer:
    number: int
    answer: Optional[str]  # None when blank
    confidence: str  # "high" | "low"
    box: Optional[dict]  # {"x0","y0","x1","y1"} normalized 0-1, or None


@dataclass(frozen=True)
class Transcription:
    serial: Optional[str]  # "WS-xxxxxxxx" (lowercase) or None
    answers: list  # list[ReadAnswer], sorted by number, unique numbers


def jpeg_size(data: bytes) -> tuple:
    """Return (width, height) from a JPEG's frame header; ValueError otherwise."""
    if len(data) < 4 or data[:2] != b"\xff\xd8":
        raise ValueError("not a JPEG")
    i = 2
    while i + 4 <= len(data):
        if data[i] != 0xFF:
            raise ValueError("corrupt JPEG")
        marker = data[i + 1]
        if marker == 0xFF:  # fill byte
            i += 1
            continue
        if marker in (0x01, 0xD8) or 0xD0 <= marker <= 0xD7:  # no length
            i += 2
            continue
        length = int.from_bytes(data[i + 2 : i + 4], "big")
        if length < 2:
            raise ValueError("corrupt JPEG")
        is_frame = 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC)
        if is_frame:
            if i + 9 > len(data):
                break
            height = int.from_bytes(data[i + 5 : i + 7], "big")
            width = int.from_bytes(data[i + 7 : i + 9], "big")
            if width == 0 or height == 0:
                raise ValueError("JPEG has no size")
            return width, height
        if marker == 0xDA:  # start of scan before any frame header
            break
        i += 2 + length
    raise ValueError("JPEG size not found")


def resized_size(width: int, height: int) -> tuple:
    """The size Claude resizes an image to before reading it (high-res tier).

    Ported from the vision-coordinates docs; keeps Python's round(), which the
    API matches.
    """

    def fits(w: int, h: int) -> bool:
        return (
            math.ceil(w / PATCH) * PATCH <= MAX_EDGE
            and math.ceil(h / PATCH) * PATCH <= MAX_EDGE
            and math.ceil(w / PATCH) * math.ceil(h / PATCH) <= MAX_VISUAL_TOKENS
        )

    if fits(width, height):
        return width, height
    if height > width:
        h, w = resized_size(height, width)
        return w, h
    aspect = width / height
    lo, hi = 1, width  # lo always fits; hi never fits
    while lo + 1 < hi:
        mid = (lo + hi) // 2
        if fits(mid, max(round(mid / aspect), 1)):
            lo = mid
        else:
            hi = mid
    return lo, max(round(lo / aspect), 1)


def normalize_box(box: dict, width: int, height: int) -> Optional[dict]:
    """Pixel box in a width x height image -> ordered, clamped 0-1 box."""
    try:
        x0, x1 = sorted((float(box["x0"]), float(box["x1"])))
        y0, y1 = sorted((float(box["y0"]), float(box["y1"])))
    except (KeyError, TypeError, ValueError):
        return None

    def clamp(value: float, limit: int) -> float:
        return round(min(max(value, 0.0), limit) / limit, 4)

    out = {
        "x0": clamp(x0, width),
        "y0": clamp(y0, height),
        "x1": clamp(x1, width),
        "y1": clamp(y1, height),
    }
    if out["x1"] <= out["x0"] or out["y1"] <= out["y0"]:
        return None
    return out


def normalize_serial(text: str) -> Optional[str]:
    match = _SERIAL.search(text or "")
    return f"WS-{match.group(1).lower()}" if match else None


def parse_output(data: dict, width: int, height: int) -> Transcription:
    """Turn the model's JSON (pixels of a width x height image) into a Transcription."""
    if not data.get("is_worksheet", True):
        raise ReaderError("not_worksheet", "This doesn't look like a MathTutor sheet.")
    answers = {}
    for item in data.get("problems") or []:
        number = item.get("number")
        if not isinstance(number, int) or number < 1 or number in answers:
            continue
        text = str(item.get("answer") or "").strip()
        blank = bool(item.get("blank")) or not text
        answers[number] = ReadAnswer(
            number=number,
            answer=None if blank else text,
            confidence="high" if item.get("confidence") == "high" else "low",
            box=normalize_box(item.get("box") or {}, width, height),
        )
    if not answers:
        raise ReaderError("not_worksheet", "No answers found on this photo.")
    return Transcription(
        serial=normalize_serial(data.get("serial", "")),
        answers=[answers[n] for n in sorted(answers)],
    )


def _client() -> anthropic.Anthropic:
    if not os.environ.get("ANTHROPIC_API_KEY"):
        raise ReaderError("not_configured", "ANTHROPIC_API_KEY is not set.")
    return anthropic.Anthropic(timeout=TIMEOUT_SECONDS, max_retries=MAX_RETRIES)


def build_request(jpeg: bytes, width: int, height: int) -> dict:
    """The Messages API request (no answer key, no problems: transcription only)."""
    return {
        "model": MODEL,
        "max_tokens": MAX_TOKENS,
        "output_config": {
            "effort": EFFORT,
            "format": {"type": "json_schema", "schema": OUTPUT_SCHEMA},
        },
        "messages": [
            {
                "role": "user",
                "content": [
                    {
                        "type": "image",
                        "source": {
                            "type": "base64",
                            "media_type": "image/jpeg",
                            "data": base64.standard_b64encode(jpeg).decode("ascii"),
                        },
                    },
                    {"type": "text", "text": PROMPT.format(width=width, height=height)},
                ],
            }
        ],
    }


def _call(client: anthropic.Anthropic, request: dict):
    try:
        return client.messages.create(**request)
    except (anthropic.AuthenticationError, anthropic.PermissionDeniedError) as e:
        logger.error("Claude rejected the API key: %s", type(e).__name__)
        raise ReaderError("not_configured", "The server's Claude API key was rejected.")
    except (
        anthropic.RateLimitError,
        anthropic.OverloadedError,
        anthropic.ServiceUnavailableError,
        anthropic.APITimeoutError,
        anthropic.APIConnectionError,
    ) as e:
        logger.warning("Claude unavailable: %s", type(e).__name__)
        raise ReaderError("unavailable", "Claude is busy or unreachable; try again.")
    except anthropic.APIStatusError as e:
        logger.error("Claude API error %s: %s", e.status_code, e.message)
        raise ReaderError("failed", f"Claude API error ({e.status_code}).")
    except anthropic.APIError as e:
        logger.error("Claude API error: %s", type(e).__name__)
        raise ReaderError("failed", "Claude API error.")


def transcribe(
    jpeg: bytes, client: Optional[anthropic.Anthropic] = None
) -> Transcription:
    """Read the serial and every answer from a JPEG photo of a worksheet."""
    width, height = jpeg_size(jpeg)  # ValueError for a non-JPEG: caller's 400
    seen_w, seen_h = resized_size(width, height)
    response = _call(client or _client(), build_request(jpeg, seen_w, seen_h))

    request_id = getattr(response, "_request_id", None)
    if response.stop_reason == "refusal":
        details = getattr(response, "stop_details", None)
        logger.warning(
            "Claude refused (request %s, category %s)",
            request_id,
            getattr(details, "category", None),
        )
        raise ReaderError("refused", "Claude declined to read this photo.")
    if response.stop_reason == "max_tokens":
        logger.error("Claude hit max_tokens (request %s)", request_id)
        raise ReaderError("truncated", "The reading was cut off; try again.")
    text = next((b.text for b in response.content if b.type == "text"), None)
    try:
        data = json.loads(text) if text else None
    except json.JSONDecodeError:
        data = None
    if not isinstance(data, dict):
        logger.error("Claude returned no usable JSON (request %s)", request_id)
        raise ReaderError("failed", "Claude returned an unreadable result.")
    return parse_output(data, seen_w, seen_h)
