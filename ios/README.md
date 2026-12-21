# MathTutor Grader (iOS)

SwiftUI iPhone app: photograph a filled-in MathTutor worksheet and see ✓ / ✗ / ? beside
each answer, with a tally. The site does the reading (Claude Sonnet 5.5) and the marking;
the app never holds the Claude API key. Design: `docs/superpowers/specs/2026-11-08-photo-grader-design.md`.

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
- Wait about 15 seconds. The result shows the photo with marks and a tally such as
  `46 ✓ · 2 ✗ · 2 ?`. `?` means blank, unclear, or the same value in a different form
  (for example `2/4` for `1/2`).
- Tap a mark to cycle ✓ → ✗ → ? (saved right away). Pinch to zoom, drag to pan,
  double-tap to reset.
- If the serial can't be read or matched, pick the worksheet from the recent list.
- The result appears in the worksheet's history on the site. A sheet with any `?` shows
  as "Needs review" and isn't scored until every mark is ✓ or ✗.

## Develop

```bash
cd ios
xcodebuild test -project MathTutorGrader.xcodeproj -scheme MathTutorGrader \
  -destination 'platform=iOS Simulator,name=iPhone 17e'
```

To point the app at a local server, expose it over HTTPS (for example with a tunnel)
and set that URL in Settings, with a token created on that server: iOS App Transport
Security blocks plain `http://` servers, and the app adds no exception. Local grading
needs `ANTHROPIC_API_KEY` in `.env`.
