# Names, Corrections and Running Scores: Plan

**Design:** `docs/superpowers/specs/2026-12-26-scores-and-corrections-design.md`

## Constraints

- Never change `src/templates/problem_grid.html`.
- The model only transcribes. Right or wrong is decided only in `src/grader/matching.py`.
- A worksheet or child is reachable only by its owner; any other id answers 404 (or is absent from lists).
- State changes are `POST`/`PATCH`, never `GET`.
- Site tests use real Postgres: `pytest tests/ -W error`. The Claude call is always faked.
- No schema change, no new dependency.
- Each PR is at most 1,500 changed lines and 50 files.

## Contracts

### `PATCH /api/grade/<worksheet_id>`

```json
{"marks": {"7": "wrong"}, "answers": {"9": "10:30"}}
```

At least one of `marks` and `answers` must be a non-empty object. Problem numbers are 1-based.

- `answers` values are strings, 1 to 40 printable characters after trimming.
- For each answer: `kid_answer` becomes the text, `mark` becomes `match_answer(text, key, "high")`.
- `marks` are applied after `answers`.
- All or nothing: any invalid entry changes nothing.
- 400 `bad_marks` or `bad_answers`; 404 `not_found` for an unknown, foreign or never photographed sheet.
- 200 returns a GradeResult.

### GradeResult (additions in **bold**)

| Field | Type | Part |
|---|---|---|
| `worksheet_id`, `serial`, `child_name`, `graded_at`, `tally` | as today | |
| **`child_id`** | string | 4 |
| **`child_totals`** | ChildTotals, after this change | 4 |
| `problems[].number`, `kid_answer`, `correct_answer`, `mark`, `box` | as today | |
| **`problems[].text`** | string: the problem as printed, its text and prompt joined by ` · `; `""` if neither exists | 3 |
| **`problems[].read_answer`** | string or null: what the reader read | 3 |
| **`problems[].corrected`** | bool: the owner typed an answer | 3 |

Stored `grading.problems[]` gains `read_answer` only when the owner corrects an answer (first correction keeps the original; later ones do not overwrite it). `corrected` is "`read_answer` is stored". `version` stays 1.

### ChildTotals

```json
{"sheets": 12, "right": 540, "problems": 600, "percent": 90.0, "needs_review": 1}
```

Counts completed sheets only; `needs_review` counts photo-graded sheets with a `?` left. `percent` has one decimal and is `null` when `problems` is 0.

Repository: `get_child_totals(parent_email) -> dict[str, ChildTotals]`, one query, an entry for every child of the parent (zeros when nothing is graded). `ChildTotals` is a frozen dataclass in `models.py` with a `percent` property and `to_dict()`.

### Other endpoints (Part 4)

- `GET /api/children`: each child gains `totals` (ChildTotals).
- `GET /api/worksheets/recent?child_id=<id>&limit=<n>`: optional filter by child. A foreign child gives an empty list. Rows gain `child_id`, `right` (int, or null unless graded) and `has_marks` (bool: opens in the app).
- `GET /api/grade/<worksheet_id>`: the stored GradeResult; 404 as for PATCH.
- A value Postgres cannot store or compare, such as an id with a NUL, is 400 `bad_request` on every `/api` route.

### Swift

```swift
struct GradeEdits: Equatable {
    var marks: [Int: Mark] = [:]
    var answers: [Int: String] = [:]
}

protocol GraderAPI {
    func ping() async throws
    func grade(jpeg: Data, worksheetId: String?) async throws -> GradeResult
    func edit(worksheetId: String, edits: GradeEdits) async throws -> GradeResult   // Part 5, replaces setMarks
    func recentWorksheets(childId: String?) async throws -> [RecentWorksheet]       // childId: Part 7
    func result(worksheetId: String) async throws -> GradeResult                    // Part 7
    func children() async throws -> [ChildSummary]                                  // Part 7
}
```

`ResultEditor` (`@MainActor ObservableObject`, Part 5) owns one `GradeResult` and saves edits one at a time. The photo flow and the reopened sheet (Part 7) both use it with the same `ResultView(photo: UIImage?, editor:)`. Fields added to existing responses are optional in Swift.

## PRs, in order

Stacked linearly. Parts 3–4 (server) and 5–7 (app) touch different files and are built in parallel against the contracts above.

| Part | Branch | Scope | Depends on | Estimate |
|---|---|---|---|---|
| 1 | `scores/plan` | This design and plan; the `ios/README.md` note that missed PR #15 | | 250 lines, 3 files |
| 2 | `scores/name-on-sheet` | One render path; name and serial on every generated sheet and key | 1 | 150 lines, 4 files |
| 3 | `scores/corrections-api` | `answers` in PATCH, `text` / `read_answer` / `corrected`, row lock, manual grading keeps marks in step | 2 | 400 lines, 6 files |
| 4 | `scores/totals` | Totals query, API fields, `GET /api/grade/<id>`, totals on the Children and Past Worksheets pages | 3 | 450 lines, 9 files |
| 5 | `scores/ios-corrections` | Photo and Answers views, right answer beside ✗, editor with typed answer | contract of 3 | 900 lines, 12 files |
| 6 | `scores/ios-marks` | Taps open the right problem; right-answer labels stay clear of everything else. Split from Part 5 for the line cap | 5 | 700 lines, 6 files |
| 7 | `scores/ios-scores` | Scores tab, child's sheets, reopening a sheet, running total after grading | 6, contract of 4 | 1,000 lines, 17 files |

Merging deploys the site (Vercel, from `main`). Merge 1 to 7 in order, then install the app.

## Verification

- `pytest tests/ -W error`, `pytest pi/tests -W error`, `xcodebuild test`.
- The generated PDF opened and looked at, with a normal and a very long name.
- End to end on a local server with a stand-in reader: generate, photo, correct, totals in the app's client code and on the site.
- App screens rendered in the simulator and looked at, in light and dark mode.

## Review

Built as seven PRs, #16 to #22. The app part was split in two (Parts 5 and 6) to stay under the line cap.

**Checked.**

- Server tests pass on every server PR (416 on Part 4), and so do the Pi tests (113) and the app's unit tests (80 on Part 7).
- The tests for the blank name, the lost edits and the wrong taps fail without their fixes.
- Generated PDFs were opened and looked at. A 52-character name wraps and the sheet stays on one page.
- On a local server with a stand-in reader: names, a typed correction, five edits at once, totals before and after, manual grading and deletion. The app's own client code ran the same flow against that server. The site and the app showed the same totals.
- The app was driven in the simulator with real taps, zoom, VoiceOver activation, failed uploads and a photo that loads late.
- Label placement was checked on 180 sheets printed from the site's templates (10 to 50 problems), straight, tilted up to 15 degrees, turned, and with answers missing.

**Found in review and fixed.**

- Grading by hand on the site left the photo's marks out of date (Part 3).
- Malformed ids or JSON, and a child deleted during a read, gave a 500 (Parts 3 and 4).
- A tap could open the problem in the row below; a right-answer label could cover the next problem or its + sign (Part 6).
- A failed upload closed an open correction. A photo that loaded late could replace the sheet on screen, or end up with another sheet's marks (Part 7).

**Not checked.** A real iPhone (camera, touch, VoiceOver speech), and real handwriting read by Claude with these features.

**Known limits.** At normal zoom, a right-answer label that would touch something else is left out until you zoom in; a sideways photo has none. If a tilted photo had few answers located, a label can still touch the next problem. The Answers list always shows them. The app lists a child's newest 50 sheets.
