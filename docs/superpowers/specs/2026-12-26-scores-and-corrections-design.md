# Names, Corrections and Running Scores: Design

Builds on the photo grader (`2026-11-08-photo-grader-design.md`).

Owner's request (2026-12-26): "when generating worksheets for a child the sheet should have the name filled in. When grading with the iOS app, we should show on each sheet correct / wrong answers, and allow inputs to correct the grader in case the CV made any mistake. finally, the scores should tally for each child as they advance and do more."

## Problem

1. **Blank name.** `worksheet.html` prints the child's name only when the route passes `child`. The home page's "generate" route (`POST /worksheets/generate_both`) loads the child but does not pass it, so those sheets print an empty Name line. Each route assembles the template context by hand, so each can forget a field: `GET /worksheets/generate` forgets the serial, which the photo grader needs.
2. **Marks without reasons.** The app draws ✓ / ✗ / ? on the photo. What the reader read and what the right answer is are only in the VoiceOver label. When the reader misreads (`10.30` for `10:30`), the owner can flip the mark but cannot fix the answer.
3. **No running score.** Each sheet has its own percentage. Nothing adds up a child's sheets, on the site or in the app.

Two existing defects matter once scores add up:

- Two quick edits to one sheet can overlap. Each reads the whole `grading` JSON and writes it back, so the second write drops the first edit.
- Manual grading on the site changes the score but leaves the photo marks as they were. The next edit in the app would bring back the old score.

## End state

- Every sheet and answer key, from any route, prints the child's name and the serial.
- After grading, the app shows the photo with ✓ / ✗ / ? and, beside each ✗, the right answer. An **Answers** view lists every problem with what was read and the right answer, grouped Wrong, To check, Right.
- Tapping an answer opens an editor with a close-up of the handwriting, the problem, what was read and the right answer. The owner can set ✓ / ✗ / ? or type what the child wrote. The server marks the typed answer with the same rules as a read one.
- Each child has a running total of sheets done, problems right out of problems done, and a percentage. It appears after each grading, in a **Scores** tab, and on the site's Children and Past Worksheets pages.
- From the Scores tab the owner can reopen any photo-graded sheet and fix its marks later. No photo is shown then, because photos are not stored.

## Proposal

1. **One render path.** `worksheet_service` gets the only `render_template("worksheet.html", …)` call for generated sheets. It takes a `Worksheet` and a `Child`, so name and serial cannot be left out. All generating routes use it.
2. **Corrections on the server.** `PATCH /api/grade/<id>` also accepts `answers`. A typed answer replaces `kid_answer` and is marked by `match_answer` at high confidence. The reader's original stays in `read_answer` and `auto_mark`, so accuracy can still be measured. Edits run in a transaction holding a row lock.
3. **Manual grading keeps photo marks in step.** `submit_grades` rewrites the stored marks to match, so both views agree and the latest write wins.
4. **Totals are computed, never stored.** One SQL aggregate over the child's completed sheets. Re-grading replaces a sheet's score, deleting a sheet removes it, and nothing can be counted twice or drift. No schema change.
5. **App.** The result screen gets Photo and Answers views and the editor. A tab bar adds Scores.

## Decisions (safe option, recorded)

| Area | Decision | Why |
|---|---|---|
| Which sheets count | Only completed ones. A sheet with any `?` counts once its last `?` is resolved | Same rule as the per-sheet score; a half-checked sheet would understate the child |
| Sheets waiting | Shown as "N to review" beside the total | Explains why a sheet is not counted yet |
| Tapping a mark | Opens the editor; no longer cycles ✓ → ✗ → ? | A cycle cannot take input and changes a score by accident; the editor sets any mark in one more tap |
| Several `?` | After resolving one `?`, the editor moves to the next | Finishing a sheet is quick, so sheets get counted |
| Left blank | The owner taps ✗. An empty typed answer is rejected | Blank is not an answer to match |
| Typed answer in another form (`2/4` for `1/2`) | Stays `?`; the owner picks ✓ or ✗ | Same rule as the reader |
| `marks` and `answers` for one problem | `marks` wins | The explicit decision is final |
| Percentage | Problems right ÷ problems done, over all counted sheets | A 20-problem sheet should not weigh as much as a 50-problem one |

## Risks

- **Name in the photo.** The printed name is now on every photo sent to the Claude API. Sheets printed by the Pi already carry it. The prompt does not ask for the name and the server does not store what the reader sees there.
- **Long names** could push the Name / Date / Score row. Checked with a long name in the generated PDF; `problem_grid.html` is not touched.
- **App and server versions.** New response fields are optional in the app, so it still works against the current server. Corrections need the new server: deploy before installing the new app.
- **Legacy rows** may hold `problems` as a JSON string. The aggregate skips rows whose `problems` is not an array instead of failing.

## Alternatives considered

- **Store totals on `children`.** Faster reads, but every grade, re-grade, manual grade and delete must adjust it, and one miss is permanent. The aggregate is cheap at this size.
- **Client-side re-marking of typed answers.** Needs a second copy of the matching rules in Swift. The server stays the only judge.
- **Keep photos so old sheets can be reviewed on the image.** The photo grader spec decided against storing photos; unchanged.
- **Pass `child=child` in the one route that misses it.** Fixes the symptom, but the next route can forget it again.
