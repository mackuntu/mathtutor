"""Postgres-backed repository for all MathTutor persistence."""

from collections import defaultdict
from contextlib import contextmanager
from datetime import date
from typing import Dict, Iterator, List, Optional, Tuple

from psycopg.types.json import Jsonb

from .db import get_conn
from .models import Child, ChildTotals, Session, User, Worksheet


def _one(query: str, params: tuple) -> Optional[dict]:
    """Run a parameterized query and return its first row, if any."""
    return get_conn().execute(query, params).fetchone()


def _all(query: str, params: tuple) -> List[dict]:
    """Run a parameterized query and return every row."""
    return get_conn().execute(query, params).fetchall()


def _jsonb_or_none(value):
    """Wrap a value for a JSONB column, keeping SQL NULL for None."""
    return None if value is None else Jsonb(value)


def _child_from_json(data: dict) -> Child:
    """Build a Child from ``row_to_json`` output (dates arrive as strings)."""
    if data.get("birthday"):
        data = {**data, "birthday": date.fromisoformat(data["birthday"])}
    return Child.from_row(data)


class PostgresRepository:
    """Stateless repository; each call uses the app-context connection."""

    # User operations
    def get_user_by_email(self, email: str) -> Optional[User]:
        row = _one("SELECT * FROM users WHERE email = %s", (email,))
        return User.from_row(row) if row else None

    def create_user(self, user: User) -> None:
        get_conn().execute(
            "INSERT INTO users (email, name, picture, created_at, updated_at) "
            "VALUES (%s, %s, %s, %s, %s)",
            (user.email, user.name, user.picture, user.created_at, user.updated_at),
        )

    def create_user_if_absent(self, user: User) -> None:
        """Insert the user unless a row with that email already exists."""
        get_conn().execute(
            "INSERT INTO users (email, name, picture, created_at, updated_at) "
            "VALUES (%s, %s, %s, %s, %s) ON CONFLICT (email) DO NOTHING",
            (user.email, user.name, user.picture, user.created_at, user.updated_at),
        )

    def update_user(self, user: User) -> None:
        user.updated_at = user.utc_now()
        get_conn().execute(
            "UPDATE users SET name = %s, picture = %s, updated_at = %s "
            "WHERE email = %s",
            (user.name, user.picture, user.updated_at, user.email),
        )

    # Child operations
    def get_child_by_id(self, child_id: str) -> Optional[Child]:
        row = _one("SELECT * FROM children WHERE id = %s", (child_id,))
        return Child.from_row(row) if row else None

    def get_children_by_parent(self, parent_email: str) -> List[Child]:
        rows = _all(
            "SELECT * FROM children WHERE parent_email = %s ORDER BY name, id",
            (parent_email,),
        )
        return [Child.from_row(row) for row in rows]

    def get_child_totals(self, parent_email: str) -> Dict[str, ChildTotals]:
        """The running score of each of a parent's children, by child id.

        Uses the same rules as ``Worksheet.score`` and ``needs_review``. Legacy
        rows whose problems are not a JSON array cannot be counted: skipped.
        Any other id gives zeros, such as a child added or deleted meanwhile.
        """
        rows = _all(
            "SELECT c.id, "
            "count(*) FILTER (WHERE w.completed) AS sheets, "
            "COALESCE(sum(GREATEST(0, jsonb_array_length(w.problems) - "
            "jsonb_array_length(w.incorrect_problems))) "
            "FILTER (WHERE w.completed), 0) AS right, "
            "COALESCE(sum(jsonb_array_length(w.problems)) "
            "FILTER (WHERE w.completed), 0) AS problems, "
            "count(*) FILTER (WHERE w.grading IS NOT NULL AND NOT w.completed) "
            "AS needs_review "
            "FROM children c LEFT JOIN worksheets w ON w.child_id = c.id "
            "AND jsonb_typeof(w.problems) = 'array' "
            "AND jsonb_typeof(w.incorrect_problems) = 'array' "
            "WHERE c.parent_email = %s GROUP BY c.id",
            (parent_email,),
        )
        totals = defaultdict(ChildTotals)
        for row in rows:
            totals[row["id"]] = ChildTotals(
                sheets=row["sheets"],
                right=row["right"],
                problems=row["problems"],
                needs_review=row["needs_review"],
            )
        return totals

    def create_child(self, child: Child) -> None:
        get_conn().execute(
            "INSERT INTO children (id, parent_email, name, age, grade, "
            "preferred_color, birthday, created_at, updated_at) "
            "VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)",
            (
                child.id,
                child.parent_email,
                child.name,
                child.age,
                child.grade,
                child.preferred_color,
                child.stored_birthday,
                child.created_at,
                child.updated_at,
            ),
        )

    def update_child(self, child: Child) -> None:
        child.updated_at = child.utc_now()
        get_conn().execute(
            "UPDATE children SET name = %s, age = %s, grade = %s, "
            "preferred_color = %s, birthday = %s, updated_at = %s WHERE id = %s",
            (
                child.name,
                child.age,
                child.grade,
                child.preferred_color,
                child.stored_birthday,
                child.updated_at,
                child.id,
            ),
        )

    def delete_child(self, child_id: str) -> None:
        """Delete a child; its worksheets go with it via ON DELETE CASCADE."""
        get_conn().execute("DELETE FROM children WHERE id = %s", (child_id,))

    # Session operations
    def get_session(self, token: str) -> Optional[Session]:
        row = _one("SELECT * FROM sessions WHERE token = %s", (token,))
        return Session.from_row(row) if row else None

    def create_session(self, session: Session) -> None:
        get_conn().execute(
            "INSERT INTO sessions (token, user_email, expires_at) VALUES (%s, %s, %s)",
            (session.token, session.user_email, session.expires_at),
        )

    def delete_session(self, token: str) -> None:
        get_conn().execute("DELETE FROM sessions WHERE token = %s", (token,))

    def delete_expired_sessions(self, now: int) -> int:
        """Delete sessions that expired before ``now``; return how many."""
        cursor = get_conn().execute(
            "DELETE FROM sessions WHERE expires_at < %s", (now,)
        )
        return cursor.rowcount

    # Worksheet operations
    def get_worksheet(self, worksheet_id: str) -> Optional[Worksheet]:
        row = _one(
            "SELECT * FROM worksheets WHERE id = %s",
            (worksheet_id,),
        )
        return Worksheet.from_row(row) if row else None

    @contextmanager
    def locked_worksheet(self, worksheet_id: str) -> Iterator[Optional[Worksheet]]:
        """The worksheet, for a read-change-write in one transaction.

        The row stays locked until the block ends, so an overlapping edit waits
        and then reads this one's result. An exception rolls everything back.
        """
        with get_conn().transaction():
            row = _one(
                "SELECT * FROM worksheets WHERE id = %s FOR UPDATE",
                (worksheet_id,),
            )
            yield Worksheet.from_row(row) if row else None

    def get_child_worksheets(self, child_id: str) -> List[Worksheet]:
        """All worksheets for a child, newest first."""
        rows = _all(
            "SELECT * FROM worksheets WHERE child_id = %s "
            "ORDER BY created_at DESC, id",
            (child_id,),
        )
        return [Worksheet.from_row(row) for row in rows]

    def get_worksheets_by_serial(self, serial: str) -> List[Worksheet]:
        rows = _all(
            "SELECT * FROM worksheets WHERE serial = %s "
            "ORDER BY created_at DESC, id",
            (serial,),
        )
        return [Worksheet.from_row(row) for row in rows]

    def get_recent_worksheets_for_parent(
        self, parent_email: str, limit: int, child_id: Optional[str] = None
    ) -> List[Tuple[Worksheet, Child]]:
        """A parent's newest worksheets with their child, across all children or
        only ``child_id``'s."""
        rows = _all(
            "SELECT w.*, row_to_json(c.*) AS child_row FROM worksheets w "
            "JOIN children c ON c.id = w.child_id WHERE c.parent_email = %s "
            "AND (%s::text IS NULL OR c.id = %s) "
            "ORDER BY w.created_at DESC, w.id LIMIT %s",
            (parent_email, child_id, child_id, limit),
        )
        return [
            (Worksheet.from_row(row), _child_from_json(row["child_row"]))
            for row in rows
        ]

    def create_worksheet(self, worksheet: Worksheet) -> None:
        get_conn().execute(
            "INSERT INTO worksheets (id, child_id, serial, problems, answers, "
            "completed, incorrect_problems, correct_answers, grading, created_at, "
            "updated_at) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
            (
                worksheet.id,
                worksheet.child_id,
                worksheet.serial,
                Jsonb(worksheet.problems),
                _jsonb_or_none(worksheet.answers),
                worksheet.completed,
                Jsonb(worksheet.incorrect_problems),
                _jsonb_or_none(worksheet.correct_answers),
                _jsonb_or_none(worksheet.grading),
                worksheet.created_at,
                worksheet.updated_at,
            ),
        )

    def update_worksheet(self, worksheet: Worksheet) -> None:
        worksheet.updated_at = worksheet.utc_now()
        get_conn().execute(
            "UPDATE worksheets SET problems = %s, answers = %s, completed = %s, "
            "incorrect_problems = %s, correct_answers = %s, grading = %s, "
            "updated_at = %s WHERE id = %s",
            (
                Jsonb(worksheet.problems),
                _jsonb_or_none(worksheet.answers),
                worksheet.completed,
                Jsonb(worksheet.incorrect_problems),
                _jsonb_or_none(worksheet.correct_answers),
                _jsonb_or_none(worksheet.grading),
                worksheet.updated_at,
                worksheet.id,
            ),
        )

    def delete_worksheet(self, worksheet_id: str) -> None:
        get_conn().execute("DELETE FROM worksheets WHERE id = %s", (worksheet_id,))

    # Device token operations
    def create_device_token(
        self, id: str, name: str, token_hash: str, created_at: int
    ) -> None:
        get_conn().execute(
            "INSERT INTO device_tokens (id, name, token_hash, created_at) "
            "VALUES (%s, %s, %s, %s)",
            (id, name, token_hash, created_at),
        )

    def list_device_tokens(self) -> List[dict]:
        """All tokens, newest first; the hash is never returned."""
        return _all(
            "SELECT id, name, created_at, last_used_at, revoked_at "
            "FROM device_tokens ORDER BY created_at DESC, id DESC",
            (),
        )

    def get_active_device_token_by_hash(self, token_hash: str) -> Optional[dict]:
        return _one(
            "SELECT * FROM device_tokens "
            "WHERE token_hash = %s AND revoked_at IS NULL",
            (token_hash,),
        )

    def touch_device_token(self, id: str, now: int) -> None:
        get_conn().execute(
            "UPDATE device_tokens SET last_used_at = %s WHERE id = %s", (now, id)
        )

    def revoke_device_token(self, id: str, now: int) -> bool:
        """Revoke a token (idempotent); return False if the id is unknown."""
        cursor = get_conn().execute(
            "UPDATE device_tokens SET revoked_at = COALESCE(revoked_at, %s) "
            "WHERE id = %s",
            (now, id),
        )
        return cursor.rowcount > 0

    def get_device_token(self, id: str) -> Optional[dict]:
        """One token by id, without the hash; None if unknown."""
        return _one(
            "SELECT id, name, created_at, last_used_at, revoked_at "
            "FROM device_tokens WHERE id = %s",
            (id,),
        )

    # Device pairing codes (hashed, single-use, short-lived)
    def create_pairing_code(
        self, id: str, code_hash: str, created_at: int, expires_at: int
    ) -> None:
        get_conn().execute(
            "INSERT INTO device_pairing_codes "
            "(id, code_hash, created_at, expires_at) VALUES (%s, %s, %s, %s)",
            (id, code_hash, created_at, expires_at),
        )

    def delete_unclaimed_pairing_codes(self) -> int:
        """Drop every unclaimed pairing code so only one QR can be live."""
        cursor = get_conn().execute(
            "DELETE FROM device_pairing_codes WHERE claimed_at IS NULL"
        )
        return cursor.rowcount

    def get_pairing_code(self, id: str) -> Optional[dict]:
        return _one("SELECT * FROM device_pairing_codes WHERE id = %s", (id,))

    def claim_pairing_code(self, code_hash: str, now: int) -> Optional[dict]:
        """Mark a code claimed only if it is unused and unexpired.

        The UPDATE is the single-use lock: a second claim of the same hash
        matches no row.
        """
        return _one(
            "UPDATE device_pairing_codes SET claimed_at = %s "
            "WHERE code_hash = %s AND claimed_at IS NULL AND expires_at > %s "
            "RETURNING *",
            (now, code_hash, now),
        )

    def set_pairing_device_token(self, pairing_id: str, token_id: str) -> None:
        get_conn().execute(
            "UPDATE device_pairing_codes SET device_token_id = %s WHERE id = %s",
            (token_id, pairing_id),
        )

    def delete_pairing_code(self, id: str) -> bool:
        """Delete an unclaimed pairing code; False if it is missing or claimed."""
        cursor = get_conn().execute(
            "DELETE FROM device_pairing_codes WHERE id = %s AND claimed_at IS NULL",
            (id,),
        )
        return cursor.rowcount > 0
