# MathTutor Grader (iOS)

SwiftUI iPhone app: photograph a filled-in MathTutor worksheet and see ✓ / ✗ / ? beside
each answer, with a tally and the child's running score. The site does the reading (Claude Sonnet 5.5) and the marking;
the app never holds the Claude API key. Design: `docs/superpowers/specs/2026-11-08-photo-grader-design.md`
and `docs/superpowers/specs/2026-12-26-scores-and-corrections-design.md`.

## Install on your iPhone

1. On the site, open **Settings → Devices** and create a token named "iPhone". Copy it.
2. Open `ios/MathTutorGrader.xcodeproj` in Xcode (16 or later).
3. Select the **MathTutorGrader** target → **Signing & Capabilities** → choose your team.
   If the bundle id `com.mackuntu.mathtutor.grader` is taken, change it to one of yours.
4. Plug in the iPhone (Developer Mode on), pick it as the run destination, press Run.
5. In the app, Settings opens on first launch: paste the token, keep the server
   `https://mathtutor.mackuntu.com`, tap **Save and test connection**.

For TestFlight instead, use **Product → Archive** and upload from the Organizer.

## Use

- **Take photo** (or **Choose from library**). Keep the whole sheet, including the serial
  at the top right, in the frame.
- Wait about 15 seconds; you can look at **Scores** meanwhile. The result shows the photo
  with marks, a tally such as `46 ✓ · 2 ✗ · 2 ?`, and the child's running score, such as
  "Ada in all: 540 of 600 right (90%) · 12 sheets". `?` means blank, unclear, or the same
  value in a different form (for example `2/4` for `1/2`).
- **Photo** shows the right answer beside each ✗ that has room for it; zoom in to see the
  others. Pinch to zoom, drag to pan, double-tap to reset. **Answers** lists every problem
  with what the child wrote and the right answer, grouped Wrong, To check, Right.
- Tap a mark or an answer to correct it. The editor shows the handwriting up close. If the
  reader misread it, type what the child wrote and tap **Mark this answer**: the site marks it
  with the same rules. Or set the mark yourself with **✓ Right**, **✗ Wrong** or **? Unsure**
  (for a blank, tap ✗). Each change is saved right away; if saving fails, nothing changes and
  the editor says why.
- "3 to check before this sheet counts" opens the first `?`. After you resolve one, the editor
  moves to the next. An answer you typed can stay `?` when it has the right value in a
  different form; then choose ✓ or ✗.
- If the serial can't be read or matched, pick the worksheet from the recent list.
- If grading fails, **Grade** says why until you dismiss it or send another photo. While you
  are in **Scores**, a "!" on the Grade tab tells you; nothing you are typing is lost.
- The result appears in the worksheet's history on the site. A sheet with any `?` shows
  as "Needs review" and isn't scored until every mark is ✓ or ✗.
- **Scores** lists each child's percentage, problems right, sheets counted, and how many
  sheets still need review. Pull down to reload. Tap a child for their sheets, newest first.
  A sheet graded from a photo opens with its answers, so you can still correct it; photos
  are not stored, so none is shown. Sheets graded only on the site count but don't open here.
- Scores needs a site version that adds them up. With an older one it says "The site needs
  updating"; grading still works.

## Develop

```bash
cd ios
xcodebuild test -project MathTutorGrader.xcodeproj -scheme MathTutorGrader \
  -destination 'platform=iOS Simulator,name=iPhone 17e'
```

To point the app at a local server, use a token created on that server and set the URL
in Settings. In the simulator, `http://127.0.0.1:8080` works. On an iPhone, expose the
server over HTTPS (for example with a tunnel): App Transport Security blocks plain
`http://` LAN addresses, and the app adds no exception. Local grading needs
`ANTHROPIC_API_KEY` in `.env`.
