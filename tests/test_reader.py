"""Claude transcription: request shape, size math, parsing and error mapping.

The Claude client is always a fake here: no network, no cost.
"""

import json
from types import SimpleNamespace

import anthropic
import httpx2
import pytest

from src.grader import reader
from src.grader.reader import ReaderError


def fake_jpeg(width, height, padding=b""):
    """Smallest byte string `jpeg_size` accepts: SOI, an APP0 segment, SOF0."""
    app0 = b"\xff\xe0" + (16).to_bytes(2, "big") + b"JFIF\x00" + b"\x00" * 9
    sof = (
        b"\xff\xc0"
        + (17).to_bytes(2, "big")
        + b"\x08"
        + height.to_bytes(2, "big")
        + width.to_bytes(2, "big")
        + b"\x03"
        + b"\x00" * 9
    )
    return b"\xff\xd8" + app0 + padding + sof + b"\xff\xda\x00\x02\xff\xd9"


def output(problems, serial="Serial: WS-1A2B3C4D", is_worksheet=True):
    return {"is_worksheet": is_worksheet, "serial": serial, "problems": problems}


def item(number, answer, box=(10, 20, 60, 40), confidence="high", blank=False):
    x0, y0, x1, y1 = box
    return {
        "number": number,
        "answer": answer,
        "blank": blank,
        "confidence": confidence,
        "box": {"x0": x0, "y0": y0, "x1": x1, "y1": y1},
    }


class FakeMessages:
    def __init__(self, response=None, error=None):
        self.response, self.error, self.requests = response, error, []

    def create(self, **request):
        self.requests.append(request)
        if self.error:
            raise self.error
        return self.response


def fake_client(data=None, stop_reason="end_turn", text=None, error=None):
    if text is None and data is not None:
        text = json.dumps(data)
    content = [SimpleNamespace(type="thinking", thinking="")]
    if text is not None:
        content.append(SimpleNamespace(type="text", text=text))
    response = SimpleNamespace(
        stop_reason=stop_reason,
        stop_details=(
            SimpleNamespace(category="cyber") if stop_reason == "refusal" else None
        ),
        content=content,
        _request_id="req_test",
    )
    return SimpleNamespace(messages=FakeMessages(response, error))


# --- JPEG size and resize math --------------------------------------------


def test_jpeg_size_reads_frame_header_after_other_segments():
    assert reader.jpeg_size(fake_jpeg(1652, 2208)) == (1652, 2208)
    padded = fake_jpeg(800, 600, padding=b"\xff\xe1\x00\x04ab")
    assert reader.jpeg_size(padded) == (800, 600)


@pytest.mark.parametrize(
    "data", [b"", b"\x89PNG\r\n\x1a\n" + b"\x00" * 20, b"\xff\xd8\xff\xda\x00\x02"]
)
def test_jpeg_size_rejects_non_jpeg(data):
    with pytest.raises(ValueError):
        reader.jpeg_size(data)


@pytest.mark.parametrize(
    "size, expected",
    [
        ((1652, 2208), (1652, 2208)),  # already fits: unchanged
        ((1000, 1000), (1000, 1000)),
        ((3024, 4032), (1659, 2212)),  # iPhone 12 MP portrait
        ((4032, 3024), (2212, 1659)),
        ((5000, 1000), (2576, 515)),  # edge limit decides
    ],
)
def test_resized_size_high_res_tier(size, expected):
    w, h = reader.resized_size(*size)
    assert (w, h) == expected
    assert -(-w // 28) * -(-h // 28) <= reader.MAX_VISUAL_TOKENS


def test_normalize_box_orders_clamps_and_rejects_empty():
    assert reader.normalize_box({"x0": 60, "y0": 40, "x1": 10, "y1": 20}, 100, 200) == {
        "x0": 0.1,
        "y0": 0.1,
        "x1": 0.6,
        "y1": 0.2,
    }
    assert (
        reader.normalize_box({"x0": -5, "y0": 0, "x1": 150, "y1": 10}, 100, 100)["x1"]
        == 1.0
    )
    assert reader.normalize_box({"x0": 5, "y0": 5, "x1": 5, "y1": 9}, 100, 100) is None
    assert reader.normalize_box({"x0": 5}, 100, 100) is None


@pytest.mark.parametrize(
    "text, serial",
    [
        ("Serial: WS-1A2B3C4D", "WS-1a2b3c4d"),
        ("WS-1a2b3c4d", "WS-1a2b3c4d"),
        ("ws 1a2b3c4d", "WS-1a2b3c4d"),
        ("", None),
        ("WS-12", None),
    ],
)
def test_normalize_serial(text, serial):
    assert reader.normalize_serial(text) == serial


# --- transcribe --------------------------------------------------------------


def test_request_has_image_schema_model_and_no_answer_key():
    jpeg = fake_jpeg(3024, 4032)
    client = fake_client(output([item(1, "3:05")]))

    reader.transcribe(jpeg, client=client)

    (request,) = client.messages.requests
    assert request["model"] == "claude-sonnet-5-5"
    assert "fallbacks" not in request and "thinking" not in request
    assert request["output_config"]["effort"] == "high"
    assert request["output_config"]["format"]["type"] == "json_schema"
    image, prompt = request["messages"][0]["content"]
    assert image["source"]["media_type"] == "image/jpeg"
    # The prompt states the size Claude processes, not the upload size.
    assert "1659x2212" in prompt["text"]
    # Transcription only: nothing about expected answers.
    assert "answer key" not in prompt["text"].lower()
    assert "correct answer" not in prompt["text"].lower()


def test_transcribe_returns_sorted_unique_answers_with_normalized_boxes():
    data = output(
        [
            item(2, "  7 R2 ", box=(100, 200, 300, 260)),
            item(1, "3:05", confidence="low"),
            item(2, "duplicate"),
            item(0, "bad number"),
            item(3, "", blank=True),
            item(4, "12", blank=True),
        ]
    )
    result = reader.transcribe(fake_jpeg(1000, 1000), client=fake_client(data))

    assert result.serial == "WS-1a2b3c4d"
    assert [a.number for a in result.answers] == [1, 2, 3, 4]
    one, two, three, four = result.answers
    assert (one.answer, one.confidence) == ("3:05", "low")
    assert two.answer == "7 R2"
    assert two.box == {"x0": 0.1, "y0": 0.2, "x1": 0.3, "y1": 0.26}
    assert three.answer is None and four.answer is None


def test_boxes_are_relative_to_processed_size_for_a_resized_photo():
    # 3024x4032 is processed at 1659x2212; a box at the processed center
    # must come back at the center of the uploaded photo.
    data = output([item(1, "5", box=(829, 1105, 830, 1107))])
    result = reader.transcribe(fake_jpeg(3024, 4032), client=fake_client(data))
    box = result.answers[0].box
    assert box["x0"] == pytest.approx(0.4997, abs=1e-3)
    assert box["y1"] == pytest.approx(0.5005, abs=1e-3)


def test_unreadable_serial_is_none():
    data = output([item(1, "5")], serial="")
    assert (
        reader.transcribe(fake_jpeg(100, 100), client=fake_client(data)).serial is None
    )


@pytest.mark.parametrize(
    "data",
    [output([item(1, "5")], is_worksheet=False), output([])],
)
def test_not_a_worksheet(data):
    with pytest.raises(ReaderError) as e:
        reader.transcribe(fake_jpeg(100, 100), client=fake_client(data))
    assert e.value.code == "not_worksheet"


@pytest.mark.parametrize(
    "kwargs, code",
    [
        ({"data": {}, "stop_reason": "refusal"}, "refused"),
        ({"data": {}, "stop_reason": "max_tokens"}, "truncated"),
        ({"text": "not json"}, "failed"),
        ({"text": "[1, 2]"}, "failed"),
        ({}, "failed"),  # no text block at all
    ],
)
def test_stop_reasons_and_bad_output(kwargs, code):
    with pytest.raises(ReaderError) as e:
        reader.transcribe(fake_jpeg(100, 100), client=fake_client(**kwargs))
    assert e.value.code == code


def _status_error(cls, status):
    request = httpx2.Request("POST", "https://api.anthropic.com/v1/messages")
    response = httpx2.Response(status, request=request)
    return cls("boom", response=response, body=None)


@pytest.mark.parametrize(
    "error, code",
    [
        (_status_error(anthropic.AuthenticationError, 401), "not_configured"),
        (_status_error(anthropic.PermissionDeniedError, 403), "not_configured"),
        (_status_error(anthropic.RateLimitError, 429), "unavailable"),
        (_status_error(anthropic.OverloadedError, 529), "unavailable"),
        (_status_error(anthropic.InternalServerError, 500), "failed"),
        (_status_error(anthropic.BadRequestError, 400), "failed"),
        (
            anthropic.APIConnectionError(
                request=httpx2.Request("POST", "https://api.anthropic.com")
            ),
            "unavailable",
        ),
    ],
)
def test_api_errors_map_to_codes(error, code):
    with pytest.raises(ReaderError) as e:
        reader.transcribe(fake_jpeg(100, 100), client=fake_client(error=error))
    assert e.value.code == code


def test_missing_api_key_is_not_configured(monkeypatch):
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    with pytest.raises(ReaderError) as e:
        reader.transcribe(fake_jpeg(100, 100))
    assert e.value.code == "not_configured"


def test_non_jpeg_raises_value_error_before_any_call():
    client = fake_client(output([item(1, "5")]))
    with pytest.raises(ValueError):
        reader.transcribe(b"GIF89a....", client=client)
    assert client.messages.requests == []
