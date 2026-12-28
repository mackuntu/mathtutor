"""Photo-grader storage: grading column, needs-review state, recent-worksheets API."""

import pytest

from src.database.models import Child, Worksheet
from src.device_tokens import issue_token
from tests.conftest import OWNER, bearer

GRADING = {
    "version": 1,
    "source": "photo",
    "model": "claude-sonnet-5-5",
    "graded_at": 1766200000,
    "serial_read": "WS-1a2b3c4d",
    "problems": [
        {
            "number": 1,
            "kid_answer": "3:05",
            "confidence": "high",
            "box": {"x0": 0.1, "y0": 0.2, "x1": 0.15, "y1": 0.22},
            "auto_mark": "right",
            "mark": "right",
        }
    ],
}


@pytest.fixture
def token(owner, repository):
    return issue_token("iPhone")


def make_child(repository, parent, name):
    child = Child(parent_email=parent, name=name, age=8, grade=3)
    repository.create_child(child)
    return child


def make_worksheet(repository, child, created_at, **fields):
    worksheet = Worksheet(child_id=child.id, problems=[{"text": "1 + 1"}], **fields)
    worksheet.created_at = created_at
    repository.create_worksheet(worksheet)
    return worksheet


def test_schema_has_grading_column_and_is_idempotent(repository):
    from src.database.db import ensure_schema, get_conn

    ensure_schema(get_conn())
    ensure_schema(get_conn())
    row = (
        get_conn()
        .execute(
            "SELECT data_type FROM information_schema.columns "
            "WHERE table_name = 'worksheets' AND column_name = 'grading'"
        )
        .fetchone()
    )
    assert row == {"data_type": "jsonb"}


def test_grading_roundtrip_on_create_and_update(repository, test_child):
    worksheet = Worksheet(child_id=test_child.id, problems=[{"text": "1 + 1"}])
    repository.create_worksheet(worksheet)
    assert repository.get_worksheet(worksheet.id).grading is None

    worksheet.grading = GRADING
    repository.update_worksheet(worksheet)
    assert repository.get_worksheet(worksheet.id).grading == GRADING


def test_updating_the_score_keeps_photo_result(repository, test_child):
    """The repository stores the score fields and `grading` independently."""
    worksheet = Worksheet(child_id=test_child.id, problems=[{"text": "1 + 1"}])
    worksheet.grading = GRADING
    repository.create_worksheet(worksheet)

    loaded = repository.get_worksheet(worksheet.id)
    loaded.incorrect_problems, loaded.completed = [0], True
    repository.update_worksheet(loaded)

    again = repository.get_worksheet(worksheet.id)
    assert again.grading == GRADING
    assert again.completed and again.incorrect_problems == [0]


@pytest.mark.parametrize(
    "grading, completed, needs_review, status",
    [
        (None, False, False, "ungraded"),
        (GRADING, False, True, "needs_review"),
        (GRADING, True, False, "graded"),
        (None, True, False, "graded"),
    ],
)
def test_needs_review_and_status(grading, completed, needs_review, status):
    worksheet = Worksheet(child_id="c", grading=grading, completed=completed)
    assert worksheet.needs_review is needs_review
    assert worksheet.grading_status == status


def test_history_shows_needs_review_and_not_a_score(logged_in, repository, owner):
    child = make_child(repository, OWNER, "Ada")
    make_worksheet(repository, child, 100, grading=GRADING, completed=False)

    html = logged_in.get(f"/worksheets/past/{child.id}").get_data(as_text=True)

    assert "Needs review" in html
    assert "0.0%" not in html


def test_history_shows_not_graded_for_untouched_sheet(logged_in, repository, owner):
    child = make_child(repository, OWNER, "Ada")
    make_worksheet(repository, child, 100)

    html = logged_in.get(f"/worksheets/past/{child.id}").get_data(as_text=True)

    assert "Not graded" in html
    assert "Needs review" not in html


def test_recent_worksheets_newest_first_owner_only(
    client, token, repository, auth_manager
):
    ada = make_child(repository, OWNER, "Ada")
    bob = make_child(repository, OWNER, "Bob")
    auth_manager.get_or_create_user("other@example.com", "Other")
    eve = make_child(repository, "other@example.com", "Eve")
    old = make_worksheet(repository, ada, 100)
    new = make_worksheet(repository, bob, 300, grading=GRADING)
    done = make_worksheet(repository, ada, 200, completed=True)
    make_worksheet(repository, eve, 400)

    response = client.get("/api/worksheets/recent", headers=bearer(token))

    assert response.status_code == 200
    body = response.get_json()["worksheets"]
    assert [w["id"] for w in body] == [new.id, done.id, old.id]
    assert body[0] == {
        "id": new.id,
        "serial": new.serial,
        "child_name": "Bob",
        "created_at": 300,
        "problem_count": 1,
        "status": "needs_review",
        "child_id": bob.id,
        "right": None,
        "has_marks": True,
    }
    assert [w["status"] for w in body] == ["needs_review", "graded", "ungraded"]
    assert [w["right"] for w in body] == [None, 1, None]
    assert [w["has_marks"] for w in body] == [True, False, False]


def test_recent_worksheets_of_one_child(client, token, repository, auth_manager):
    ada = make_child(repository, OWNER, "Ada")
    bob = make_child(repository, OWNER, "Bob")
    auth_manager.get_or_create_user("other@example.com", "Other")
    eve = make_child(repository, "other@example.com", "Eve")
    old = make_worksheet(repository, ada, 100)
    new = make_worksheet(repository, ada, 200)
    make_worksheet(repository, bob, 300)
    make_worksheet(repository, eve, 400)

    def ids(query):
        response = client.get(f"/api/worksheets/recent?{query}", headers=bearer(token))
        assert response.status_code == 200
        return [w["id"] for w in response.get_json()["worksheets"]]

    assert ids(f"child_id={ada.id}") == [new.id, old.id]
    assert ids(f"child_id={ada.id}&limit=1") == [new.id]
    assert ids(f"child_id={eve.id}") == []
    assert ids("child_id=nope") == []


@pytest.mark.parametrize("limit, expected", [("1", 1), ("0", 1), ("999", 3), ("x", 3)])
def test_recent_worksheets_limit_is_clamped(client, token, repository, limit, expected):
    ada = make_child(repository, OWNER, "Ada")
    for created_at in (1, 2, 3):
        make_worksheet(repository, ada, created_at)

    response = client.get(
        f"/api/worksheets/recent?limit={limit}", headers=bearer(token)
    )

    assert len(response.get_json()["worksheets"]) == expected


def test_recent_worksheets_child_with_birthday(client, token, repository):
    """Children rows come back through row_to_json; DATE must still parse."""
    from datetime import datetime

    ada = make_child(repository, OWNER, "Ada")
    ada.birthday = datetime(2017, 3, 4)
    repository.update_child(ada)
    make_worksheet(repository, ada, 1)

    rows = repository.get_recent_worksheets_for_parent(OWNER, 5)

    assert rows[0][1].stored_birthday.isoformat() == "2017-03-04"


def test_recent_worksheets_requires_auth(client, db):
    assert client.get("/api/worksheets/recent").status_code == 401
