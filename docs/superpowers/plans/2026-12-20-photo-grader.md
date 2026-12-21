# Photo Grader (iOS) Implementation Plan

**Goal:** The owner snaps one photo of a filled-in MathTutor worksheet on their iPhone and sees ✓ / ✗ / ? drawn on each answer, plus a tally. Results are saved to the worksheet's history on the site.

**Spec:** `docs/superpowers/specs/2026-11-08-photo-grader-design.md`

**Architecture:** The iPhone app (SwiftUI, `ios/`) uploads one downscaled JPEG to `POST /api/grade` on the Flask app. The server asks Claude Sonnet 5.5 to *transcribe* the serial and each answer with its box; the answer key is never sent. Plain, unit-tested Python matches each transcription against the stored key with lenient rules, saves the result on the worksheet row and returns marks and boxes. The owner can flip a mark in the app (`PATCH /api/grade/<id>`).

**Tech stack:** Flask 3.1, psycopg 3, Postgres (Neon on Vercel), `anthropic` Python SDK, pytest on real Postgres; SwiftUI (iOS 17+), XCTest, Xcode project in `ios/`.

## Global constraints

- Never change the layout of `src/templates/problem_grid.html` or the printed worksheet.
- The model only transcribes. The prompt and request never contain the answer key or the problems. Right/wrong is decided only in `src/grader/matching.py`.
- Model: `claude-sonnet-5-5` as one named constant. No model switching and no `fallbacks` parameter (owner decision in the spec). A refusal is reported to the app as an error.
- `ANTHROPIC_API_KEY` lives only in server env vars. Never logged, never returned, never in the app.
- `/api/*` endpoints use the existing `require_api_auth` (device bearer token or owner session). State-changing endpoints are `POST`/`PATCH`, never `GET`.
- A worksheet is reachable only through a child whose `parent_email` is the authenticated owner; any other id answers 404.
- Photos are not stored (spec: "Not the photo").
- Site tests: real Postgres, `pytest tests/ -W error`; the Claude call is always faked in tests (no network, no cost).
- Each PR ≤ 1,500 changed lines (excluding lockfiles, generated code) and ≤ 50 files.

## Decisions taken where the spec is open (safe option, recorded)

| Area | Decision | Why |
|---|---|---|
| Storage | One nullable `grading JSONB` column on `worksheets` (additive `ALTER TABLE … ADD COLUMN IF NOT EXISTS`) | One result per worksheet, latest write wins; no new table, no data migration |
| Score fields | Photo grading writes the same `incorrect_problems` (0-based indices, as manual grading does) and `completed` | Spec: one result, same fields |
| Needs review | `completed = false` while any mark is `check`; history shows "Needs review" for `grading IS NOT NULL AND NOT completed` | Spec: not scored until all marks are ✓/✗ |
| Manual web grading | Stays. It writes `incorrect_problems`/`completed` and leaves `grading` untouched (later photo or PATCH wins again) | Spec leaves it to the builder; keeping it removes nothing the owner uses today |
| Image size | App sends a JPEG no larger than Claude's high-resolution limit (long edge ≤ 2576 px, ≤ 4784 visual tokens, about 1650×2210 for a 3:4 photo), quality 0.8, under 4 MB | Sonnet 5.5 is on the high-resolution tier; sending at that size means no server-side resize, so model pixel coordinates map 1:1 |
| Boxes | Model returns absolute pixel boxes. Server reads the JPEG size from its header (no Pillow), computes the size Claude processed (`resized_size` from the vision-coordinates docs) and returns boxes normalized to 0–1 of the uploaded image | Docs: models do poorly with normalized coordinates; normalize in code |
| Problem numbers | 1-based, in printed reading order (5 columns, left to right, top to bottom) | Matches the grid; manual grading uses the same order (0-based index = number − 1) |
| Request limits | `MAX_CONTENT_LENGTH` 4.5 MB on the app; `/api/grade` rejects non-JPEG and > 4 MB with clear JSON errors | Vercel body limit is 4.5 MB |
| Claude call | Non-streaming `messages.create`, `max_tokens=16000`, adaptive thinking (default), `effort: "high"` (Sonnet 5.5 default, set explicitly), structured output `output_config.format` json_schema, SDK `timeout=120`, `max_retries=1` | Fits Vercel's default Fluid `maxDuration` (300 s); refusals and `max_tokens` map to app errors |
| Low confidence | The model returns `confidence: "high" | "low"` per answer; `low` always gives `check` | Spec: check when confidence low |
| iOS project | Hand-written `.xcodeproj` using Xcode 16 synchronized folders (no XcodeGen), app + unit-test target, built in CI on a macOS runner | No extra tool for the owner; the repo is public so macOS minutes are free |
| Token entry | Settings screen with server URL and a paste field; token stored in Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) | Spec |
| Marks placement | Mark drawn just right of the answer box, sized to the box height | Spec leaves it to the builder; beside the answer keeps the kid's writing visible |
| Stacked PRs | All PRs stack linearly on the plan PR. The plan PR drops the `branches` filter on `pull_request` in `tests.yml` so stacked PRs get CI | Stacked PRs target non-`main` bases |
| Accuracy check | Script `scripts/grade_photo.py` (Part 4) runs the real pipeline on local photos. Running it needs the owner's photos and an API key (paid), so it is an owner action; result goes in Review below | Spec marks it informational; not a gate for iOS work |

## Contracts

### DB schema and migration order

Appended to `src/database/schema.sql` (applied idempotently on each process's first DB use, so Neon prod and previews pick it up on deploy):

```sql
ALTER TABLE worksheets ADD COLUMN IF NOT EXISTS grading JSONB;
```

Order: Part 2 adds the column and the model field before any code writes it (Parts 4+). Additive and nullable: old code ignores it, rollback needs no down migration.

`grading` JSON (version 1):

```json
{
  "version": 1,
  "source": "photo",
  "model": "claude-sonnet-5-5",
  "graded_at": 1766200000,
  "serial_read": "WS-1a2b3c4d",
  "problems": [
    {"number": 1, "kid_answer": "3:05", "confidence": "high",
     "box": {"x0": 0.12, "y0": 0.20, "x1": 0.18, "y1": 0.23},
     "auto_mark": "right", "mark": "right"}
  ]
}
```

`mark != auto_mark` means the owner corrected it. `box` may be `null` (answer not found).

### Python signatures

```python
# src/grader/matching.py  (Part 1)
Mark = Literal["right", "wrong", "check"]
def match_answer(kid_answer: str | None, correct: str, confidence: str = "high") -> Mark

# src/database/models.py  (Part 2)
class Worksheet:
    grading: dict | None
    @property
    def needs_review(self) -> bool   # grading is not None and not completed

# src/database/repository.py  (Part 2)
def get_recent_worksheets_for_parent(self, parent_email: str, limit: int) -> list[tuple[Worksheet, Child]]
# update_worksheet() also persists `grading`

# src/grader/reader.py  (Part 3)
MODEL = "claude-sonnet-5-5"
@dataclass(frozen=True)
class ReadAnswer: number: int; answer: str | None; confidence: str; box: dict | None  # box normalized 0-1
@dataclass(frozen=True)
class Transcription: serial: str | None; answers: list[ReadAnswer]
class ReaderError(Exception): code: str   # "not_configured" | "unavailable" | "refused" | "not_worksheet" | "truncated" | "failed"
def jpeg_size(data: bytes) -> tuple[int, int]          # raises ValueError if not a JPEG
def resized_size(w: int, h: int) -> tuple[int, int]    # the size Claude processes (high-res tier)
def transcribe(jpeg: bytes, client: anthropic.Anthropic | None = None) -> Transcription

# src/grader/service.py  (Part 4)
def grade_photo(jpeg: bytes, owner_email: str, worksheet_id: str | None) -> dict   # GradeResult; raises GradeError(code, status)
def apply_marks(worksheet_id: str, owner_email: str, marks: dict[int, str]) -> dict  # GradeResult
def build_result(worksheet: Worksheet, child: Child) -> dict
```

### HTTP API (all under `require_api_auth`)

`POST /api/grade` — multipart: `photo` (JPEG, required), `worksheet_id` (optional, skips serial lookup). `200` body = **GradeResult**:

```json
{
  "worksheet_id": "1a2b3c4d-…", "serial": "WS-1a2b3c4d", "child_name": "Ada",
  "graded_at": 1766200000,
  "tally": {"right": 46, "wrong": 2, "check": 2},
  "problems": [
    {"number": 1, "kid_answer": "3:05", "correct_answer": "3:05", "mark": "right",
     "box": {"x0": 0.12, "y0": 0.20, "x1": 0.18, "y1": 0.23}}
  ]
}
```

`PATCH /api/grade/<worksheet_id>` — JSON `{"marks": {"7": "wrong", "12": "right"}}` (keys are problem numbers). `200` GradeResult. Only problems listed change.

`GET /api/worksheets/recent?limit=20` (limit 1–50, default 20) — `200`:

```json
{"worksheets": [{"id": "…", "serial": "WS-…", "child_name": "Ada", "created_at": 1766100000,
                 "problem_count": 50, "status": "ungraded" | "needs_review" | "graded"}]}
```

Errors are `{"error": "<code>", "message": "<human text>"}`:

| Status | `error` | When |
|---|---|---|
| 400 | `missing_photo`, `bad_image` | no `photo` part; not a JPEG |
| 400 | `bad_marks` | PATCH body invalid (unknown number or mark) |
| 401 | `unauthorized` | existing auth |
| 404 | `not_found` | worksheet id unknown / not owner's / PATCH on a sheet never photo-graded |
| 413 | `image_too_large` | photo > 4 MB |
| 422 | `serial_unreadable` | no serial read and no `worksheet_id` → app shows picker |
| 422 | `unknown_serial` | serial read but no (unique) owner worksheet → picker; body also has `serial` |
| 422 | `not_a_worksheet` | model refused or found no answers |
| 502 | `reader_failed` | Claude error, truncation or bad output |
| 503 | `reader_unavailable` | `ANTHROPIC_API_KEY` missing, or Claude overloaded / rate limited |

### iOS (Swift) contracts

```swift
struct Box: Codable { let x0, y0, x1, y1: Double }
enum Mark: String, Codable { case right, wrong, check; var next: Mark }   // right→wrong→check→right
struct GradedProblem: Codable, Identifiable { let number: Int; let kidAnswer: String?; let correctAnswer: String; var mark: Mark; let box: Box? }
struct Tally: Codable { let right, wrong, check: Int }
struct GradeResult: Codable { let worksheetId, serial: String; let childName: String?; let gradedAt: Int; let tally: Tally; var problems: [GradedProblem] }
struct RecentWorksheet: Codable, Identifiable { let id, serial: String; let childName: String; let createdAt: Int; let problemCount: Int; let status: String }
struct APIErrorBody: Codable { let error: String; let message: String?; let serial: String? }

protocol GraderAPI {
  func ping() async throws
  func grade(jpeg: Data, worksheetId: String?) async throws -> GradeResult
  func setMarks(worksheetId: String, marks: [Int: Mark]) async throws -> GradeResult
  func recentWorksheets() async throws -> [RecentWorksheet]
}
enum APIError: Error { case notConfigured, offline, unauthorized, needsPicker(serial: String?), server(code: String, message: String) }
enum ImagePrep { static func jpegForUpload(_ image: UIImage) -> Data }   // high-res-tier size, q 0.8, orientation baked
```

JSON uses snake_case on the wire (`JSONDecoder.keyDecodingStrategy = .convertFromSnakeCase`).

## Matching rules (Part 1, all unit-tested)

Normalize both sides: trim, lowercase, drop spaces, drop thousands commas in numbers, map `½ ¼ ¾ ⅓ ⅔ ⅛ …` to `n/d`, `÷`/`⁄` to `/`. Then by the key's format:

| Key looks like | Kid equivalent → right | → check | else |
|---|---|---|---|
| time `h:mm` | `3:05`, `3.05`, `3:5`, `305`, `3 05` | — | wrong |
| money `$x.yy` / decimal | `1.5` ≡ `1.50` ≡ `$1.50`; numeric equality | — | wrong |
| fraction `a/b` | same numerator and denominator (`1/2`, `½`) | equal value, different form (`2/4`, `0.5`, `1` for `4/4`) | wrong |
| remainder `q R r` | `7r2`, `7 R 2`, `7R2` | — | wrong |
| integer | numeric equality, leading zeros ignored (`007`) | — | wrong |
| comparison `<`, `>`, `=` | exact | — | wrong |
| word / letter / Roman numeral | case-insensitive exact | — | wrong |

Always `check`: kid answer blank or `None`, confidence `low`, key missing. Spike cases (`8:85` vs `8:05` → wrong; `9.00` vs `9:00` → right) are tests.

## PRs (in order; each stacks on the previous)

| Part | Branch | Scope | Contract | Depends on | Est. lines / files |
|---|---|---|---|---|---|
| 0 | `photo-grader/plan` | This plan; `tests.yml` runs on PRs to any base | — | — | ~300 / 2 |
| 1 | `photo-grader/matching` | `src/grader/__init__.py`, `src/grader/matching.py`, `tests/test_matching.py` | `match_answer` | 0 | ~550 / 3 |
| 2 | `photo-grader/db` | `grading` column, `Worksheet.grading`/`needs_review`, repo persist + `get_recent_worksheets_for_parent`, `GET /api/worksheets/recent`, "Needs review" in history, sparkline counts only completed sheets; tests | DB schema, recent API | 1 | ~450 / 9 |
| 3 | `photo-grader/reader` | `src/grader/reader.py` (prompt, JSON schema, JPEG size, resize math, box normalization, stop-reason/error mapping); `anthropic` dep; tests with a fake client | `transcribe`, `ReaderError` | 2 | ~650 / 5 |
| 4 | `photo-grader/api` | `src/grader/service.py`, `POST /api/grade`, `PATCH /api/grade/<id>`, `MAX_CONTENT_LENGTH`, `scripts/grade_photo.py`, `DEPLOYMENT.md` (`ANTHROPIC_API_KEY`), `.env.example`; tests (Claude faked) | HTTP API | 1–3 | ~900 / 9 |
| 5 | `photo-grader/ios-core` | Xcode project, app shell, DTOs, `APIClient`, Keychain store, Settings screen, `ImagePrep`; XCTests (decoding, errors, request building, sizing); CI `ios` job | Swift contracts | 4 (wire contract) | ~1,200 / 20 |
| 6 | `photo-grader/ios-screens` | Capture (camera + library), loading, Result overlay (marks, tally, pinch zoom, tap to cycle → PATCH), Pick worksheet, error states; `ios/README.md` (install via Xcode); XCTests for view models | — | 5 | ~1,200 / 14 |

If any part grows past the cap, it is split before opening (e.g. Part 6 → screens and README separately).

## Review focus

1. Answer key never reaches the model (Part 3 test asserts the request contains no key strings; reader has no access to the worksheet).
2. Format-only differences never wrong; equivalent-but-different forms are `check`; real misreads are `wrong` (Part 1).
3. Marks land in the right place: pixel → normalized conversion uses the processed size, including a resized image (Part 3).
4. Another owner's or unknown worksheet id → 404; ambiguous serial → picker (Part 4).
5. A sheet with any `check` is "needs review" and not scored; manual grading and PATCH still produce a score (Parts 2, 4).
6. Claude refusal, `max_tokens`, API errors and a missing key each give a distinct, clear app error, never a 500 (Parts 3–4).

## Owner actions

1. Set `ANTHROPIC_API_KEY` on Vercel (Production and Preview).
2. Accuracy check: photograph ≥ 3 filled sheets, run `scripts/grade_photo.py`, confirm truth (~4¢ per sheet).
3. Open `ios/MathTutorGrader.xcodeproj`, pick the signing team, run on the iPhone; create a device token at `/settings/devices` and paste it in Settings.

## Review

Parts 0–6 opened as stacked PRs #9–#15 (2026-12-20); none merged or deployed by the builder.

- Server: 338 tests pass (`pytest tests/ -q -W error`), Claude always faked. Matching has ~100 rule cases plus a property test over every generated answer.
- iOS: 32 XCTests pass on the simulator and in CI (`ios` job, macos-15 / Xcode 16.4). The app launches; an off-screen render of the result screen shows each mark right of its answer box.
- Deviations from the plan: `ReaderError` gained `not_worksheet`; the grade-page sparkline was left alone (its scores are never rendered); CI keeps ad hoc simulator signing because the Keychain tests need it.
- **Accuracy check: not run.** It needs the owner's photos of ≥ 3 filled sheets and a paid API key (`scripts/grade_photo.py photo.jpg --case case.json`). Target ≥ 98% right marks, zero wrong answers marked ✓.
- Not verified here: camera capture and a real sheet end to end on the owner's iPhone.
