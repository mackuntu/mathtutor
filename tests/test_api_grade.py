"""POST /api/grade and PATCH /api/grade/<id>, with the Claude call faked."""

import io

import pytest

from src.database.models import Child, Worksheet
from src.device_tokens import issue_token
from src.grader import reader
from src.grader.reader import ReadAnswer, ReaderError, Transcription
from tests.conftest import OWNER, bearer
from tests.test_reader import fake_jpeg

KEY = ["5", "3:05", "1/2", "7 R2"]
BOX = {"x0": 0.1, "y0": 0.1, "x1": 0.2, "y1": 0.15}


@pytest.fixture
def token(owner, repository):
    return issue_token("iPhone")


@pytest.fixture
def child(repository, owner):
    child = Child(parent_email=OWNER, name="Ada", age=8, grade=3)
    repository.create_child(child)
    return child


@pytest.fixture
def worksheet(repository, child):
    worksheet = Worksheet(
        child_id=child.id,
        problems=[{"text": t} for t in ("2 + 3", "clock", "half", "23 ÷ 3")],
        correct_answers=KEY,
    )
    repository.create_worksheet(worksheet)
    return worksheet


@pytest.fixture
def other_worksheet(repository, auth_manager):
    auth_manager.get_or_create_user("other@example.com", "Other")
    child = Child(parent_email="other@example.com", name="Eve", age=9, grade=4)
    repository.create_child(child)
    worksheet = Worksheet(
        child_id=child.id, problems=[{"text": "1"}], correct_answers=["1"]
    )
    repository.create_worksheet(worksheet)
    return worksheet


class FakeReader:
    """Stands in for reader.transcribe; records calls."""

    def __init__(self, result=None, error=None):
        self.result, self.error, self.calls = result, error, 0

    def __call__(self, jpeg):
        self.calls += 1
        if self.error:
            raise self.error
        return self.result


@pytest.fixture
def fake_reader(monkeypatch):
    def install(result=None, error=None):
        fake = FakeReader(result, error)
        monkeypatch.setattr(reader, "transcribe", fake)
        return fake

    return install


def read(serial, *answers):
    return Transcription(
        serial=serial,
        answers=[
            ReadAnswer(n, a, conf, BOX) for n, (a, conf) in enumerate(answers, start=1)
        ],
    )


def post_photo(client, token, data=None, **form):
    data = fake_jpeg(1000, 1400) if data is None else data
    return client.post(
        "/api/grade",
        headers=bearer(token),
        data={"photo": (io.BytesIO(data), "sheet.jpg", "image/jpeg"), **form},
        content_type="multipart/form-data",
    )


def test_grade_by_serial_marks_tallies_and_saves(
    client, token, worksheet, repository, fake_reader
):
    fake_reader(
        read(
            worksheet.serial,
            ("5", "high"),
            ("3.05", "high"),  # format-only difference: right
            ("2/4", "high"),  # equivalent form: check
            ("7 R3", "high"),  # wrong
        )
    )

    response = post_photo(client, token)

    assert response.status_code == 200
    body = response.get_json()
    assert body["worksheet_id"] == worksheet.id
    assert body["serial"] == worksheet.serial
    assert body["child_name"] == "Ada"
    assert body["tally"] == {"right": 2, "wrong": 1, "check": 1}
    assert [p["mark"] for p in body["problems"]] == ["right", "right", "check", "wrong"]
    assert body["problems"][3] == {
        "number": 4,
        "kid_answer": "7 R3",
        "correct_answer": "7 R2",
        "mark": "wrong",
        "box": BOX,
    }

    saved = repository.get_worksheet(worksheet.id)
    assert saved.incorrect_problems == [3]
    assert saved.completed is False and saved.needs_review
    assert saved.grading["model"] == "claude-sonnet-5-5"
    assert saved.grading["problems"][2]["auto_mark"] == "check"


def test_all_marks_resolved_completes_and_scores(
    client, token, worksheet, repository, fake_reader
):
    fake_reader(
        read(
            worksheet.serial,
            ("5", "high"),
            ("3:05", "high"),
            ("1/2", "high"),
            ("8", "high"),
        )
    )

    assert post_photo(client, token).status_code == 200

    saved = repository.get_worksheet(worksheet.id)
    assert saved.completed and saved.incorrect_problems == [3]
    assert saved.score == 75.0


def test_missing_and_extra_answers(client, token, worksheet, fake_reader):
    transcription = Transcription(
        serial=worksheet.serial,
        answers=[
            ReadAnswer(1, "5", "high", BOX),
            ReadAnswer(3, "1/2", "low", BOX),  # low confidence: check
            ReadAnswer(9, "99", "high", BOX),  # not on the sheet: ignored
        ],
    )
    fake_reader(transcription)

    body = post_photo(client, token).get_json()

    assert [p["number"] for p in body["problems"]] == [1, 2, 3, 4]
    assert [p["mark"] for p in body["problems"]] == ["right", "check", "check", "check"]
    assert body["problems"][1]["box"] is None
    assert body["problems"][1]["kid_answer"] is None


def test_worksheet_id_skips_serial(client, token, worksheet, fake_reader):
    fake_reader(read(None, ("5", "high")))

    response = post_photo(client, token, worksheet_id=worksheet.id)

    assert response.status_code == 200
    assert response.get_json()["worksheet_id"] == worksheet.id


def test_other_owners_worksheet_id_is_404_without_calling_claude(
    client, token, other_worksheet, fake_reader
):
    fake = fake_reader(read(other_worksheet.serial, ("1", "high")))

    response = post_photo(client, token, worksheet_id=other_worksheet.id)

    assert response.status_code == 404
    assert response.get_json()["error"] == "not_found"
    assert fake.calls == 0


def test_unknown_worksheet_id_is_404(client, token, worksheet, fake_reader):
    fake_reader(read(worksheet.serial, ("5", "high")))
    assert post_photo(client, token, worksheet_id="nope").status_code == 404


def test_unreadable_serial_asks_for_picker(client, token, worksheet, fake_reader):
    fake_reader(read(None, ("5", "high")))

    response = post_photo(client, token)

    assert response.status_code == 422
    assert response.get_json()["error"] == "serial_unreadable"


def test_other_owners_serial_is_unknown(client, token, other_worksheet, fake_reader):
    fake_reader(read(other_worksheet.serial, ("1", "high")))

    response = post_photo(client, token)

    assert response.status_code == 422
    assert response.get_json() == {
        "error": "unknown_serial",
        "message": f"No single worksheet matches {other_worksheet.serial}. "
        "Pick the worksheet.",
        "serial": other_worksheet.serial,
    }
    assert other_worksheet.grading is None


def test_ambiguous_serial_asks_for_picker(
    client, token, worksheet, child, repository, fake_reader
):
    twin = Worksheet(child_id=child.id, problems=[{"text": "1"}], correct_answers=["1"])
    twin.serial = worksheet.serial
    repository.create_worksheet(twin)
    fake_reader(read(worksheet.serial, ("5", "high")))

    response = post_photo(client, token)

    assert response.status_code == 422
    assert response.get_json()["error"] == "unknown_serial"


@pytest.mark.parametrize(
    "code, status, error",
    [
        ("not_configured", 503, "reader_unavailable"),
        ("unavailable", 503, "reader_unavailable"),
        ("refused", 422, "not_a_worksheet"),
        ("not_worksheet", 422, "not_a_worksheet"),
        ("truncated", 502, "reader_failed"),
        ("failed", 502, "reader_failed"),
    ],
)
def test_reader_errors_are_clear_json(
    client, token, worksheet, fake_reader, code, status, error
):
    fake_reader(error=ReaderError(code, "Reader says no."))

    response = post_photo(client, token)

    assert response.status_code == status
    assert response.get_json() == {"error": error, "message": "Reader says no."}


def test_missing_photo_is_400(client, token, db):
    response = client.post("/api/grade", headers=bearer(token), data={})
    assert response.status_code == 400
    assert response.get_json()["error"] == "missing_photo"


def test_non_jpeg_is_400_without_calling_claude(client, token, worksheet, fake_reader):
    fake = fake_reader(read(worksheet.serial, ("5", "high")))

    response = post_photo(client, token, data=b"\x89PNG\r\n\x1a\nnot a jpeg")

    assert response.status_code == 400
    assert response.get_json()["error"] == "bad_image"
    assert fake.calls == 0


def test_photo_over_4mb_is_413_without_calling_claude(worksheet, fake_reader):
    """Service-level: the HTTP test client spools big multipart bodies to temp
    files it never closes, so this check calls the service directly."""
    from src.grader import service

    fake = fake_reader(read(worksheet.serial, ("5", "high")))
    big = fake_jpeg(1000, 1000) + b"\x00" * (4 * 1024 * 1024)

    with pytest.raises(service.GradeError) as e:
        service.grade_photo(big, OWNER)

    assert (e.value.status, e.value.code) == (413, "image_too_large")
    assert fake.calls == 0


def test_body_over_flask_limit_is_json_413(client, token, db):
    """Bodies over MAX_CONTENT_LENGTH are refused before parsing, as JSON."""
    response = client.post(
        "/api/grade",
        headers=bearer(token),
        data=b"\x00" * 4_600_000,
        content_type="multipart/form-data; boundary=x",
    )
    assert response.status_code == 413
    assert response.get_json()["error"] == "image_too_large"


def test_grade_requires_auth(client, db):
    response = client.post("/api/grade", data={})
    assert response.status_code == 401


def test_grade_is_post_only(client, token, db):
    assert client.get("/api/grade", headers=bearer(token)).status_code == 405


# --- PATCH -----------------------------------------------------------------


@pytest.fixture
def graded(client, token, worksheet, fake_reader):
    fake_reader(
        read(
            worksheet.serial,
            ("5", "high"),
            ("3:05", "high"),
            ("2/4", "high"),
            ("8", "high"),
        )
    )
    assert post_photo(client, token).status_code == 200
    return worksheet


def patch(client, token, worksheet_id, body):
    return client.patch(f"/api/grade/{worksheet_id}", headers=bearer(token), json=body)


def test_patch_flips_marks_and_completes(client, token, graded, repository):
    response = patch(client, token, graded.id, {"marks": {"3": "right"}})

    assert response.status_code == 200
    body = response.get_json()
    assert body["tally"] == {"right": 3, "wrong": 1, "check": 0}
    saved = repository.get_worksheet(graded.id)
    assert saved.completed and saved.incorrect_problems == [3]
    problem = saved.grading["problems"][2]
    assert (problem["auto_mark"], problem["mark"]) == ("check", "right")


def test_patch_back_to_check_reopens_review(client, token, graded, repository):
    patch(client, token, graded.id, {"marks": {"3": "right"}})
    patch(client, token, graded.id, {"marks": {"4": "check", "1": "wrong"}})

    saved = repository.get_worksheet(graded.id)
    assert not saved.completed and saved.needs_review
    assert saved.incorrect_problems == [0]


@pytest.mark.parametrize(
    "body",
    [
        None,
        {},
        {"marks": {}},
        {"marks": {"3": "maybe"}},
        {"marks": {"x": "right"}},
        {"marks": {"99": "right"}},
        {"marks": ["right"]},
    ],
)
def test_patch_rejects_bad_marks(client, token, graded, body):
    response = patch(client, token, graded.id, body)
    assert response.status_code == 400
    assert response.get_json()["error"] == "bad_marks"


def test_patch_never_photographed_is_404(client, token, worksheet):
    response = patch(client, token, worksheet.id, {"marks": {"1": "right"}})
    assert response.status_code == 404


def test_patch_other_owner_is_404(client, token, other_worksheet, repository):
    other_worksheet.grading = {"problems": [{"number": 1, "mark": "check"}]}
    repository.update_worksheet(other_worksheet)

    response = patch(client, token, other_worksheet.id, {"marks": {"1": "right"}})

    assert response.status_code == 404
    assert (
        repository.get_worksheet(other_worksheet.id).grading["problems"][0]["mark"]
        == "check"
    )


def test_session_cookie_can_patch(logged_in, graded):
    response = logged_in.patch(
        f"/api/grade/{graded.id}", json={"marks": {"3": "wrong"}}
    )
    assert response.status_code == 200
