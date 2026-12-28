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

For TestFlight instead, see [Release to TestFlight](#release-to-testflight).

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

## Release to TestFlight

`scripts/testflight.sh` archives the app (Release, team `MN3X4YXNG7`), exports an App Store
IPA, checks that it is signed with a distribution certificate for that team, and uploads it
with `xcrun altool`. It runs on a Mac only, never in GitHub Actions: this repository is public,
so a workflow with signing access could be triggered by a fork.

It needs an App Store Connect API key (role App Manager or Admin) for the team:

- `ASC_KEY_ID`: the key ID. Optional when `~/.appstoreconnect/private_keys` holds exactly one
  `AuthKey_<ID>.p8`.
- `ASC_ISSUER_ID`: the issuer ID, or put it on one line in `~/.appstoreconnect/issuer_id`.
- `ASC_KEY_PATH`: the `.p8` file. Default `~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8`.

The app record for `com.mackuntu.mathtutor.grader` must already exist in App Store Connect
(**Apps → + → New App**); the API cannot create it.

```bash
ios/scripts/testflight.sh                    # archive, export, check, upload
SKIP_UPLOAD=1 ios/scripts/testflight.sh      # stop after the signed IPA passes its checks
BUILD_NUMBER=20270101.1200 ios/scripts/testflight.sh
```

- The build number defaults to the UTC time as `YYYYMMDD.HHMM`, so it always goes up. Raise
  `MARKETING_VERSION` in the project for a new version.
- The script stops if another `xcodebuild` is running (on a shared Mac this may be another app's
  signing job). It never changes the keychain search list. If macOS asks for a keychain
  password, cancel and find out why rather than typing it.
- It never prints the key, key ID or issuer ID, and it always deletes its work folder (key
  copy, archive, IPA, derived data).
- After the upload, Apple processes the build (5 to 30 minutes). It then appears under
  **TestFlight**; internal testers get it once they are in an internal group with access to all builds.

Export compliance is declared in the project (`ITSAppUsesNonExemptEncryption = NO`: the app
uses only HTTPS and the Keychain). `MathTutorGrader/PrivacyInfo.xcprivacy` declares the
UserDefaults use (reason `CA92.1`) and the worksheet photos sent to the site.
