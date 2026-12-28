"""Tests for shared worksheet generation and printable rendering."""

import json
import re

from src.worksheet_service import generate_for_child, render_printable

PROBLEM_COUNT = 50


def test_generate_for_child_persists_50_problems_with_answers(repository, test_child):
    ws = generate_for_child(test_child)

    saved = repository.get_worksheet(ws.id)
    problems = saved.problems
    if isinstance(problems, str):
        problems = json.loads(problems)
    assert saved is not None and saved.child_id == test_child.id
    assert len(problems) == PROBLEM_COUNT
    assert saved.correct_answers


def test_render_printable_has_serial_and_no_answer_key(app, repository, test_child):
    ws = generate_for_child(test_child)

    with app.test_request_context():
        html = render_printable(ws, test_child)

    assert f"Serial: {ws.serial_number}" in html
    assert "Answer Key" not in html
    assert "MathTutor Worksheet" in html


def name_line(html):
    """The text printed on the sheet's Name line."""
    return re.search(r'Name: <span class="underline">(.*?)</span>', html).group(1)


def test_render_printable_answer_key_has_name_serial_and_answers(
    app, repository, test_child
):
    ws = generate_for_child(test_child)

    with app.test_request_context():
        html = render_printable(ws, test_child, answer_key=True)

    assert "Answer Key" in html
    assert name_line(html) == "Test Child"
    assert f"Serial: {ws.serial_number}" in html
    assert html.count('<span class="answer">') == PROBLEM_COUNT


def test_generate_route_prints_name_and_serial(
    client, repository, test_child, test_session
):
    client.set_cookie("session_token", test_session.token)
    response = client.get(f"/worksheets/generate?child_id={test_child.id}")

    assert response.status_code == 200
    html = response.get_data(as_text=True)
    [worksheet] = repository.get_child_worksheets(test_child.id)
    assert name_line(html) == "Test Child"
    assert f"Serial: {worksheet.serial_number}" in html


def test_generate_both_prints_name_and_serial_on_every_sheet_and_key(
    client, repository, test_child, test_session
):
    client.set_cookie("session_token", test_session.token)
    response = client.post(
        "/worksheets/generate_both",
        data={"child_id": test_child.id, "count": 10, "num_worksheets": 2},
    )

    assert response.status_code == 200
    sheets = response.get_json()["worksheets"]
    assert len(sheets) == 2
    for sheet in sheets:
        for html in (sheet["worksheet"], sheet["answer_key"]):
            assert name_line(html) == "Test Child"
            assert f"Serial: {sheet['serial_number']}" in html
        assert '<span class="answer">' not in sheet["worksheet"]
        assert sheet["answer_key"].count('<span class="answer">') == 10


def test_child_name_is_escaped_on_the_sheet(app, repository, test_child):
    test_child.name = "<b>Zoë</b>"
    ws = generate_for_child(test_child)

    with app.test_request_context():
        html = render_printable(ws, test_child)

    assert name_line(html) == "&lt;b&gt;Zoë&lt;/b&gt;"
