"""POST /api/grade, GET and PATCH /api/grade/<id>, with the Claude call faked."""

import io
import threading

import pytest

from src.database import PostgresRepository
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
    assert body["child_id"] == worksheet.child_id
    assert body["tally"] == {"right": 2, "wrong": 1, "check": 1}
    assert [p["mark"] for p in body["problems"]] == ["right", "right", "check", "wrong"]
    assert body["problems"][3] == {
        "number": 4,
        "kid_answer": "7 R3",
        "correct_answer": "7 R2",
        "mark": "wrong",
        "box": BOX,
        "text": "23 ÷ 3",
        "read_answer": "7 R3",
        "corrected": False,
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
        {"marks": {"0": "right"}},
        {"marks": {"²": "right"}},  # str.isdigit() is true, int() fails
        {"marks": {"9" * 5000: "right"}},  # too long for int()
        {"marks": ["right"]},
        {"marks": ["right"], "answers": {"3": "1/2"}},
    ],
)
def test_patch_rejects_bad_marks(client, token, graded, body):
    response = patch(client, token, graded.id, body)
    assert response.status_code == 400
    assert response.get_json()["error"] == "bad_marks"


def test_problem_text_is_the_printed_problem(
    client, token, worksheet, repository, fake_reader
):
    """Text and prompt; a visual has only a prompt and older rows are strings."""
    worksheet.problems = [
        {"text": "1/2 ◯ 1/3", "kind": "expression", "prompt": "Compare (> < =)"},
        {"text": "", "kind": "visual", "svg": "<svg/>", "prompt": "Read the time"},
        "4 + 4",
        {"type": "addition"},
    ]
    repository.update_worksheet(worksheet)
    fake_reader(read(worksheet.serial, ("5", "high")))

    body = post_photo(client, token).get_json()

    assert [p["text"] for p in body["problems"]] == [
        "1/2 ◯ 1/3 · Compare (> < =)",
        "Read the time",
        "4 + 4",
        "",
    ]


def test_typed_answer_is_marked_and_keeps_what_was_read(
    client, token, graded, repository
):
    body = patch(client, token, graded.id, {"answers": {"4": " 7r2 "}}).get_json()

    problem = body["problems"][3]
    assert (problem["kid_answer"], problem["mark"]) == ("7r2", "right")
    assert (problem["read_answer"], problem["corrected"]) == ("8", True)
    assert body["tally"] == {"right": 3, "wrong": 0, "check": 1}
    stored = repository.get_worksheet(graded.id).grading["problems"]
    assert stored[3]["read_answer"] == "8" and stored[3]["auto_mark"] == "wrong"
    assert "read_answer" not in stored[0]

    # A second correction still remembers the reader's answer, not the first one.
    body = patch(client, token, graded.id, {"answers": {"4": "9"}}).get_json()
    problem = body["problems"][3]
    assert (problem["kid_answer"], problem["mark"]) == ("9", "wrong")
    assert problem["read_answer"] == "8"
    assert repository.get_worksheet(graded.id).incorrect_problems == [3]


def test_typed_answer_where_nothing_was_read(client, token, worksheet, fake_reader):
    fake_reader(read(worksheet.serial, ("5", "high")))
    post_photo(client, token)

    body = patch(client, token, worksheet.id, {"answers": {"2": "3:05"}}).get_json()

    problem = body["problems"][1]
    assert (problem["mark"], problem["corrected"]) == ("right", True)
    assert problem["read_answer"] is None


def test_typed_answer_in_another_form_stays_check(client, token, graded):
    body = patch(client, token, graded.id, {"answers": {"3": "3/6"}}).get_json()
    assert body["problems"][2]["mark"] == "check"


def test_marks_win_over_answers_for_one_problem(client, token, graded, repository):
    edits = {"marks": {"3": "right"}, "answers": {"3": "3/6", "4": "7 R2"}}

    body = patch(client, token, graded.id, edits).get_json()

    assert body["tally"] == {"right": 4, "wrong": 0, "check": 0}
    assert body["problems"][2]["kid_answer"] == "3/6"
    assert repository.get_worksheet(graded.id).score == 100.0


@pytest.mark.parametrize(
    "answers",
    [
        {},
        ["5"],
        {"1": ""},
        {"1": "   "},
        {"1": 5},
        {"1": None},
        {"1": "5" * 41},
        {"1": "5\n6"},
        {"1": "5\x00"},
        {"x": "5"},
        {"²": "5"},
        {"99": "5"},
    ],
)
def test_patch_rejects_bad_answers(client, token, graded, answers):
    response = patch(client, token, graded.id, {"answers": answers})
    assert response.status_code == 400
    assert response.get_json()["error"] == "bad_answers"


def test_typed_answer_may_be_40_characters(client, token, graded):
    response = patch(client, token, graded.id, {"answers": {"1": f" {'5' * 40} "}})
    assert response.status_code == 200


@pytest.mark.parametrize(
    "edits, error",
    [
        ({"marks": {"1": "wrong", "99": "right"}, "answers": {"2": "4"}}, "bad_marks"),
        ({"marks": {"1": "wrong"}, "answers": {"2": "4", "99": "4"}}, "bad_answers"),
        ({"marks": {"1": "wrong"}, "answers": {"2": ""}}, "bad_answers"),
    ],
)
def test_one_bad_entry_changes_nothing(client, token, graded, repository, edits, error):
    before = repository.get_worksheet(graded.id)

    response = patch(client, token, graded.id, edits)

    assert response.status_code == 400
    assert response.get_json()["error"] == error
    after = repository.get_worksheet(graded.id)
    assert after.grading == before.grading
    assert after.incorrect_problems == before.incorrect_problems


def overlap(monkeypatch, first, second):
    """Run ``second`` on its own connection between the read and write of ``first``.

    ``second`` gets half a second to finish; if it is waiting for the row lock
    it cannot, and finishes once ``first`` has saved.
    """
    save = PostgresRepository.update_worksheet
    thread = threading.Thread(target=second)

    def save_after_second_starts(repository, worksheet):
        if thread.ident is None:
            thread.start()
            thread.join(timeout=0.5)
        save(repository, worksheet)

    monkeypatch.setattr(
        PostgresRepository, "update_worksheet", save_after_second_starts
    )
    first()
    thread.join()


def test_overlapping_edits_both_survive(
    app, client, token, graded, repository, monkeypatch
):
    overlap(
        monkeypatch,
        lambda: patch(client, token, graded.id, {"marks": {"3": "right"}}),
        lambda: patch(app.test_client(), token, graded.id, {"answers": {"4": "7 R2"}}),
    )

    saved = repository.get_worksheet(graded.id)
    assert [p["mark"] for p in saved.grading["problems"]] == ["right"] * 4
    assert saved.completed and saved.score == 100.0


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


# --- GET ---------------------------------------------------------------------


def get_result(client, token, worksheet_id):
    return client.get(f"/api/grade/{worksheet_id}", headers=bearer(token))


def test_get_returns_the_stored_result(client, token, graded):
    edited = patch(client, token, graded.id, {"answers": {"4": "7 R2"}}).get_json()

    response = get_result(client, token, graded.id)

    assert response.status_code == 200
    assert response.get_json() == edited


def test_get_is_404_without_the_owners_photo_marks(
    client, token, worksheet, other_worksheet, repository
):
    other_worksheet.grading = {"graded_at": 1, "problems": []}
    repository.update_worksheet(other_worksheet)

    for worksheet_id in (worksheet.id, other_worksheet.id, "nope"):
        response = get_result(client, token, worksheet_id)
        assert response.status_code == 404
        assert response.get_json()["error"] == "not_found"


def test_get_requires_auth(client, graded):
    assert client.get(f"/api/grade/{graded.id}").status_code == 401


# --- Running totals ----------------------------------------------------------


def totals(sheets, right, problems, percent, needs_review):
    return {
        "sheets": sheets,
        "right": right,
        "problems": problems,
        "percent": percent,
        "needs_review": needs_review,
    }


def listed_totals(client, token):
    """The only child's totals in GET /api/children."""
    (child,) = client.get("/api/children", headers=bearer(token)).get_json()["children"]
    return child["totals"]


def test_totals_follow_a_sheet_from_review_to_deletion(
    client, token, graded, repository
):
    assert listed_totals(client, token) == totals(0, 0, 0, None, 1)

    body = patch(client, token, graded.id, {"marks": {"3": "right"}}).get_json()
    assert body["child_totals"] == totals(1, 3, 4, 75.0, 0)
    assert listed_totals(client, token) == body["child_totals"]

    body = patch(client, token, graded.id, {"marks": {"1": "check"}}).get_json()
    assert body["child_totals"] == totals(0, 0, 0, None, 1)

    patch(client, token, graded.id, {"marks": {"1": "right"}})
    repository.delete_worksheet(graded.id)
    assert listed_totals(client, token) == totals(0, 0, 0, None, 0)


def test_grading_a_sheet_again_replaces_its_score(
    client, token, worksheet, child, repository, fake_reader
):
    repository.create_worksheet(
        Worksheet(child_id=child.id, problems=["1 + 1"] * 6, completed=True)
    )
    right = [(answer, "high") for answer in KEY]
    fake_reader(read(worksheet.serial, *right[:3], ("8", "high")))
    first = post_photo(client, token).get_json()
    fake_reader(read(worksheet.serial, *right))
    second = post_photo(client, token).get_json()

    assert first["child_totals"] == totals(2, 9, 10, 90.0, 0)
    assert second["child_totals"] == totals(2, 10, 10, 100.0, 0)


# --- Manual grading on the site ----------------------------------------------


def submit_grades(client, worksheet_id, body):
    return client.post(f"/worksheets/{worksheet_id}/submit_grades", json=body)


def test_manual_grading_rewrites_photo_marks(logged_in, graded, repository):
    response = submit_grades(
        logged_in, graded.id, {"incorrect_problems": [0, 2], "completed": True}
    )

    assert response.get_json() == {"success": True}
    saved = repository.get_worksheet(graded.id)
    assert saved.completed and saved.incorrect_problems == [0, 2]
    problems = saved.grading["problems"]
    assert [p["mark"] for p in problems] == ["wrong", "right", "wrong", "right"]
    assert [p["auto_mark"] for p in problems] == ["right", "right", "check", "wrong"]

    # The next edit in the app builds on the manual grades.
    body = logged_in.patch(
        f"/api/grade/{graded.id}", json={"marks": {"1": "right"}}
    ).get_json()
    assert body["tally"] == {"right": 3, "wrong": 1, "check": 0}


def test_manual_grading_waits_for_an_overlapping_edit(
    app, logged_in, token, graded, repository, monkeypatch
):
    def grade_by_hand():
        cookie = logged_in.get_cookie("session_token").value
        site = app.test_client()
        site.set_cookie("session_token", cookie)
        submit_grades(site, graded.id, {"incorrect_problems": [1]})

    overlap(
        monkeypatch,
        lambda: patch(logged_in, token, graded.id, {"answers": {"4": "7 R2"}}),
        grade_by_hand,
    )

    saved = repository.get_worksheet(graded.id)
    assert saved.grading["problems"][3]["kid_answer"] == "7 R2"
    assert saved.incorrect_problems == [1]


def test_manual_grading_without_a_photo(logged_in, worksheet, repository):
    submit_grades(logged_in, worksheet.id, {"incorrect_problems": [1]})

    saved = repository.get_worksheet(worksheet.id)
    assert saved.completed and saved.incorrect_problems == [1]
    assert saved.grading is None and saved.score == 75.0
    (counted,) = repository.get_child_totals(OWNER).values()
    assert counted.to_dict() == totals(1, 3, 4, 75.0, 0)


def test_manual_grading_cleans_the_list(logged_in, worksheet, repository):
    body = {"incorrect_problems": [3, 0, 3, 4, -1]}

    assert submit_grades(logged_in, worksheet.id, body).status_code == 200

    assert repository.get_worksheet(worksheet.id).incorrect_problems == [0, 3]


@pytest.mark.parametrize(
    "body",
    [
        None,
        [],
        {},
        {"incorrect_problems": None},
        {"incorrect_problems": "12"},
        {"incorrect_problems": {"1": True}},
        {"incorrect_problems": [0, "1"]},
        {"incorrect_problems": [1.0]},
        {"incorrect_problems": [True]},
        {"incorrect_problems": [None]},
    ],
)
def test_manual_grading_rejects_a_bad_list(logged_in, graded, repository, body):
    before = repository.get_worksheet(graded.id)

    response = submit_grades(logged_in, graded.id, body)

    assert response.status_code == 400
    assert response.get_json()["success"] is False
    assert response.get_json()["error"]
    after = repository.get_worksheet(graded.id)
    assert after.grading == before.grading and after.completed == before.completed


def test_manual_grading_of_another_owners_sheet_is_refused(
    logged_in, other_worksheet, repository
):
    response = submit_grades(logged_in, other_worksheet.id, {"incorrect_problems": [0]})

    assert response.status_code == 403
    assert repository.get_worksheet(other_worksheet.id).completed is False
    missing = submit_grades(logged_in, "nope", {"incorrect_problems": []})
    assert missing.status_code == 404


def test_session_cookie_can_patch(logged_in, graded):
    response = logged_in.patch(
        f"/api/grade/{graded.id}", json={"marks": {"3": "wrong"}}
    )
    assert response.status_code == 200


def test_submitting_answers_online_rewrites_photo_marks(logged_in, graded, repository):
    response = logged_in.post(f"/worksheets/{graded.id}/submit", data={"answer_0": "5"})

    assert response.status_code == 302
    saved = repository.get_worksheet(graded.id)
    assert saved.completed and saved.incorrect_problems == []
    assert {p["mark"] for p in saved.grading["problems"]} == {"right"}


@pytest.mark.parametrize(
    "method, path, key",
    [
        ("PATCH", "/api/grade/{}", "marks"),
        ("PATCH", "/api/grade/{}", "answers"),
        ("POST", "/worksheets/{}/submit_grades", "incorrect_problems"),
    ],
)
def test_deeply_nested_json_is_400(logged_in, graded, method, path, key):
    depth = 100_000
    body = f'{{"{key}": ' + "[" * depth + "]" * depth + "}"

    response = logged_in.open(
        path.format(graded.id),
        method=method,
        data=body,
        content_type="application/json",
    )

    assert response.status_code == 400
    assert response.get_json()["error"]


def test_child_deleted_while_the_photo_is_read_is_404(
    client, token, worksheet, repository, monkeypatch
):
    def read_slowly(_jpeg):
        repository.delete_child(worksheet.child_id)
        return read(worksheet.serial, ("5", "high"))

    monkeypatch.setattr(reader, "transcribe", read_slowly)

    response = post_photo(client, token, worksheet_id=worksheet.id)

    assert response.status_code == 404
    assert response.get_json()["error"] == "not_found"


@pytest.mark.parametrize(
    "method, path",
    [
        ("GET", "/api/worksheets/recent?child_id=%00"),
        ("GET", "/api/grade/%00"),
        ("PATCH", "/api/grade/%00"),
    ],
)
def test_nul_in_an_id_is_400(client, token, method, path):
    response = client.open(
        path, method=method, headers=bearer(token), json={"marks": {"1": "right"}}
    )

    assert response.status_code == 400
    assert response.get_json()["error"] == "bad_request"
