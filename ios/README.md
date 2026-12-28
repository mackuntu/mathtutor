# MathTutor Grader (iOS)

SwiftUI iPhone app: photograph a filled-in MathTutor worksheet and see ✓ / ✗ / ? beside
each answer, with a tally and the child's running score. The site does the reading (Claude Sonnet 5.5) and the marking;
the app never holds the Claude API key. Design: `docs/superpowers/specs/2026-11-08-photo-grader-design.md`
and `docs/superpowers/specs/2026-12-26-scores-and-corrections-design.md`.

## Install on your iPhone

1. Open `ios/MathTutorGrader.xcodeproj` in Xcode (16 or later).
2. Select the **MathTutorGrader** target → **Signing & Capabilities** → choose your team.
   If the bundle id `com.mackuntu.mathtutor.grader` is taken, change it to one of yours.
3. Plug in the iPhone (Developer Mode on), pick it as the run destination, press Run.
4. On the computer, open **Settings → Devices** and tap **Pair iPhone**.
5. In Grader, tap **Scan QR code** and point the camera at the QR. If Devices is open
   on the iPhone itself, tap **Open in Grader app** instead.
6. Manual setup (server URL + token) stays under Settings for a Raspberry Pi or as a fallback.
    In Manual setup, **Save and test connection** and **Done** both save the URL and token.

For TestFlight instead, see [Release to TestFlight](#release-to-testflight).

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

## Release to TestFlight

`scripts/testflight.sh` archives the app unsigned (Release, team `MN3X4YXNG7`), exports an
App Store IPA that Apple signs with the team's cloud-managed distribution certificate, checks
the signer, entitlements (`application-identifier`, team identifier, `get-task-allow` false),
bundle ID, privacy manifest and icon, and uploads it with `xcrun altool`. No signing key is
needed in a local keychain. It runs on a Mac only, never in GitHub Actions: this repository is public,
so a workflow with signing access could be triggered by a fork.

It needs an App Store Connect Team API key with the **Admin** role: App Manager keys are
refused cloud-managed distribution signing. If more than one key is in
`~/.appstoreconnect/private_keys`, set `ASC_KEY_ID`.

- `ASC_KEY_ID`: the key ID. Optional when `~/.appstoreconnect/private_keys` holds exactly one
  `AuthKey_<ID>.p8`.
- `ASC_ISSUER_ID`: the issuer ID, or put it on one line in `~/.appstoreconnect/issuer_id`.
- `ASC_KEY_PATH`: the `.p8` file. Default `~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8`.

The app record for `com.mackuntu.mathtutor.grader` must already exist in App Store Connect
(**Apps → + → New App**); the API cannot create it.

```bash
ios/scripts/testflight.sh                    # archive, export, check, upload
SKIP_UPLOAD=1 ios/scripts/testflight.sh      # check and validate the signed IPA, no upload
BUILD_NUMBER=20270101.1200 ios/scripts/testflight.sh
```

- The build number defaults to the UTC time as `YYYYMMDD.HHMM`, so it always goes up. Raise
  `MARKETING_VERSION` in the project for a new version.
- The export runs with `HOME` set to an empty folder inside the work folder, so Xcode sees an
  empty keychain search list and cannot pick a local distribution identity (for example one in
  another app's CI keychain) over the cloud certificate. The script checks that this HOME sees
  no signing identity, that the export summary names a "Cloud Managed Apple Distribution"
  certificate matching the app's signature, and that the real user's keychain search list is
  the same before and after; it never changes that list.
- The export has a 5-minute limit and stops if macOS shows a new password prompt; only the
  processes the script started are killed. If macOS asks for a keychain password, cancel and
  find out why rather than typing it.
- The script stops if another `xcodebuild` is running (on a shared Mac this may be another
  app's signing job).
- It never prints the key, key ID or issuer ID, and it always deletes its work folder (key
  copy, archive, IPA, derived data) and the export's `.xcdistributionlogs`. altool and Xcode
  start detached `log stream` helpers that outlive them; the script records the ones started
  for its own run and stops only those when it exits.
- `SKIP_UPLOAD=1` validates the signed IPA with App Store Connect (`altool --validate-app`)
  and stops there.
- After the upload, Apple processes the build (5 to 30 minutes). It then appears under
  **TestFlight**; internal testers get it once they are in an internal group with access to all builds.

Export compliance is declared in the project (`ITSAppUsesNonExemptEncryption = NO`: the app
uses only HTTPS and the Keychain). `MathTutorGrader/PrivacyInfo.xcprivacy` declares the
UserDefaults use (reason `CA92.1`) and the worksheet photos sent to the site.
