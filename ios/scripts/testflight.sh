#!/usr/bin/env bash
# Archive, export, check and upload MathTutor Grader to TestFlight from this Mac.
#
# Local port of the OmniCoach TestFlight pipeline, trimmed for a plain SwiftUI app.
# Runs only on a developer Mac, never in GitHub Actions: this repository is public.
#
# The archive is built unsigned; the app-store-connect export does all the signing with
# Apple's cloud-managed distribution certificate, so no signing key is needed in any local
# keychain. That needs a Team API key with the Admin role (App Manager is refused).
# The export runs with HOME set to an empty folder, so Xcode sees no keychain search list
# and cannot pick a local distribution identity (for example another app's CI keychain).
# The real user's keychain search list is never changed; the script checks that.
#
# Credentials (an App Store Connect API key) come from the environment:
#   ASC_KEY_ID      key ID; optional if ~/.appstoreconnect/private_keys holds exactly one AuthKey_<ID>.p8
#   ASC_ISSUER_ID   issuer ID; or put it on one line in ~/.appstoreconnect/issuer_id
#   ASC_KEY_PATH    path to the .p8; default ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8
# Options:
#   BUILD_NUMBER    CFBundleVersion; default the UTC time as YYYYMMDD.HHMM, which always goes up
#   SKIP_UPLOAD=1   check and validate the signed IPA with App Store Connect, but do not upload
#
# The script never prints the key, key ID or issuer ID, and always deletes its work folder
# (key copy, archive, IPA, derived data).
set -euo pipefail
umask 077
exec 3>&2

TEAM_ID=MN3X4YXNG7
BUNDLE_ID=com.mackuntu.mathtutor.grader
SCHEME=MathTutorGrader
IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEYS_DIR="$HOME/.appstoreconnect/private_keys"

die() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }

# --- Credentials -------------------------------------------------------------
if [ -z "${ASC_KEY_ID:-}" ]; then
  shopt -s nullglob
  keys=("$KEYS_DIR"/AuthKey_*.p8)
  shopt -u nullglob
  [ "${#keys[@]}" -eq 1 ] || die "ASC_KEY_ID is not set, and $KEYS_DIR does not hold exactly one AuthKey_<ID>.p8 (found ${#keys[@]}). See ios/README.md, \"Release to TestFlight\"."
  ASC_KEY_ID="$(basename "${keys[0]}" .p8)"
  ASC_KEY_ID="${ASC_KEY_ID#AuthKey_}"
fi
if [ -z "${ASC_ISSUER_ID:-}" ] && [ -f "$HOME/.appstoreconnect/issuer_id" ]; then
  ASC_ISSUER_ID="$(tr -d '[:space:]' < "$HOME/.appstoreconnect/issuer_id")"
fi
[ -n "${ASC_ISSUER_ID:-}" ] || die "ASC_ISSUER_ID is not set and ~/.appstoreconnect/issuer_id is missing. See ios/README.md, \"Release to TestFlight\"."
[[ "$ASC_KEY_ID" =~ ^[A-Z0-9]{8,12}$ ]] || die "ASC_KEY_ID does not look like an App Store Connect key ID (value not shown)."
[[ "$ASC_ISSUER_ID" =~ ^[0-9a-fA-F-]{36}$ ]] || die "ASC_ISSUER_ID does not look like an issuer UUID (value not shown)."
ASC_KEY_PATH="${ASC_KEY_PATH:-$KEYS_DIR/AuthKey_$ASC_KEY_ID.p8}"
[ -f "$ASC_KEY_PATH" ] || die "API key file not found (ASC_KEY_PATH or $KEYS_DIR/AuthKey_<ASC_KEY_ID>.p8)."
grep -q 'BEGIN PRIVATE KEY' "$ASC_KEY_PATH" || die "API key file is not a .p8 private key."

# Hide the IDs in anything Apple's tools print.
redact() { sed -e "s/$ASC_KEY_ID/<key-id>/g" -e "s/$ASC_ISSUER_ID/<issuer-id>/g"; }

# --- Preflight ---------------------------------------------------------------
BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d.%H%M)}"
[[ "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || die "BUILD_NUMBER must be one to three dot-separated integers, got '$BUILD_NUMBER'."
if pgrep -qx xcodebuild; then
  die "another xcodebuild is running; wait for it (it may be another app's signing job) and retry."
fi
VERSION="$(xcodebuild -project "$IOS_DIR/$SCHEME.xcodeproj" -scheme "$SCHEME" -configuration Release \
  -showBuildSettings 2>/dev/null | awk -F' = ' '/ MARKETING_VERSION = /{print $2; exit}')"
[ -n "$VERSION" ] || die "could not read MARKETING_VERSION from the project."

# --- Private work folder, always deleted -------------------------------------
REAL_KEYCHAINS="$(security list-keychains -d user)"
keychains_unchanged() { [ "$(security list-keychains -d user)" = "$REAL_KEYCHAINS" ]; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}"/mathtutor-testflight.XXXXXX)"
WORK="$(cd "$WORK" && pwd -P)"   # real path: /var is a symlink to /private/var

# xcodebuild and altool start `log stream` helpers that detach and outlive them. While the
# script runs, a watcher records each such helper that is ours: its parent chain reaches
# this script, or its parent is a service started for us (Xcode starts its helper from an
# XPC service, whose launchd record carries our environment, including TMPDIR=$WORK/tmp).
# Cleanup stops exactly those, never another job's.
watch_own_log_streams() {
  set +e +o pipefail   # a failed lookup must not end the watcher
  local pid parent ours
  while :; do
    ours="$(ps -A -o pid=,ppid= | awk -v root="$$" '
      { parent[$1] = $2 }
      END { for (p in parent) { a = p
              while (a > 1 && (a in parent)) { a = parent[a]; if (a == root) { print p; break } } } }')"
    for pid in $(pgrep -f '^/usr/bin/log stream'); do
      grep -qx "$pid" "$WORK/own-log-pids" 2>/dev/null && continue
      parent="$(ps -o ppid= -p "$pid" | tr -d ' ')"
      if grep -qx "$pid" <<< "$ours" \
         || { [ -n "$parent" ] && [ "$parent" -gt 1 ] && launchctl print "pid/$parent" 2>/dev/null | grep -qF "$WORK/"; }; then
        echo "$pid" >> "$WORK/own-log-pids"
      fi
    done
    sleep 1
  done
}
stop_own_log_streams() {
  local pid
  [ -f "$WORK/own-log-pids" ] || return 0
  sort -u "$WORK/own-log-pids" | while read -r pid; do
    case "$(ps -o command= -p "$pid" 2>/dev/null)" in
      "/usr/bin/log stream"*) if kill "$pid" 2>/dev/null; then echo "stopped log stream helper $pid"; fi ;;
    esac
  done
}
# Xcode writes its .xcdistributionlogs to the per-user temp folder whatever TMPDIR says;
# remove the one this run's export names in its log.
remove_own_distribution_logs() {
  local path
  [ -f "$WORK/export.log" ] || return 0
  path="$(sed -n 's/.*Created bundle at path "\(.*\.xcdistributionlogs\)".*/\1/p' "$WORK/export.log" | head -1)"
  case "$path" in */"$SCHEME"_*.xcdistributionlogs) rm -rf "$path" ;; esac
}
cleanup() {
  set +e   # finish every step, whatever fails
  cd /
  [ -n "${WATCHER:-}" ] && kill "$WATCHER" 2>/dev/null
  stop_own_log_streams
  remove_own_distribution_logs
  rm -rf "$WORK"
  keychains_unchanged || echo "error: THE USER KEYCHAIN SEARCH LIST CHANGED during this run; it was: $REAL_KEYCHAINS" >&2
}
trap cleanup EXIT
trap 'exit 130' INT TERM
watch_own_log_streams & WATCHER=$!
mkdir "$WORK/tmp"
export TMPDIR="$WORK/tmp"
cd "$WORK"

mkdir "$WORK/private_keys"
cp "$ASC_KEY_PATH" "$WORK/private_keys/AuthKey_$ASC_KEY_ID.p8"
chmod 600 "$WORK/private_keys/AuthKey_$ASC_KEY_ID.p8"
AUTH=(-allowProvisioningUpdates
      -authenticationKeyPath "$WORK/private_keys/AuthKey_$ASC_KEY_ID.p8"
      -authenticationKeyID "$ASC_KEY_ID"
      -authenticationKeyIssuerID "$ASC_ISSUER_ID")

# Signing HOME: empty, so its keychain search list is empty.
SIGN_HOME="$WORK/home"
mkdir -p "$SIGN_HOME/Library/Keychains" "$SIGN_HOME/Library/Preferences"
if HOME="$SIGN_HOME" security find-identity -v -p codesigning | grep -q '"'; then
  die "the signing HOME still sees a local signing identity; Xcode could sign with it instead of Apple's cloud-managed certificate."
fi

# Run a command in its own process group with a time limit, and stop it early if macOS shows
# a new password prompt: this script must never need one. Only the group it started is killed.
run_limited() {
  local limit="$1"; shift
  local before; before="$(pgrep -x SecurityAgent | sort || true)"
  perl -e 'setpgrp(0, 0); exec @ARGV or die "exec: $!"' -- "$@" & local pid=$! waited=0 why=""
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$(pgrep -x SecurityAgent | sort || true)" != "$before" ] && pgrep -qx SecurityAgent; then
      why="macOS asked for a keychain password"
    elif [ "$waited" -ge "$limit" ]; then
      why="it took longer than ${limit}s (possibly waiting on a locked keychain)"
    fi
    if [ -n "$why" ]; then
      kill -TERM -- "-$pid" 2>/dev/null || true; sleep 2; kill -KILL -- "-$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      die "stopped $1: $why. Signing must happen in the cloud, not with a local key." 2>&3
    fi
    sleep 1; waited=$((waited + 1))
  done
  wait "$pid"
}

# --- Archive (unsigned) ------------------------------------------------------
step "Archive $BUNDLE_ID $VERSION ($BUILD_NUMBER), unsigned"
xcodebuild -project "$IOS_DIR/$SCHEME.xcodeproj" -scheme "$SCHEME" \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$WORK/$SCHEME.xcarchive" -derivedDataPath "$WORK/DerivedData" \
  -resultBundlePath "$WORK/archive.xcresult" \
  DEVELOPMENT_TEAM="$TEAM_ID" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" CODE_SIGNING_ALLOWED=NO \
  archive > "$WORK/archive.log" 2>&1 || { redact < "$WORK/archive.log" | tail -40 >&2; die "archive failed."; }

INFO="$WORK/$SCHEME.xcarchive/Products/Applications/$SCHEME.app/Info.plist"
[ "$(plutil -extract CFBundleIdentifier raw "$INFO")" = "$BUNDLE_ID" ] || die "archived bundle ID is not $BUNDLE_ID."
[ "$(plutil -extract CFBundleVersion raw "$INFO")" = "$BUILD_NUMBER" ] || die "archived build number is not $BUILD_NUMBER."

# --- Export ------------------------------------------------------------------
step "Export IPA signed by Apple cloud-managed distribution (app-store-connect)"
HOME="$SIGN_HOME" run_limited 300 xcodebuild -exportArchive -archivePath "$WORK/$SCHEME.xcarchive" \
  -exportOptionsPlist "$IOS_DIR/ExportOptions.plist" -exportPath "$WORK/export" \
  "${AUTH[@]}" > "$WORK/export.log" 2>&1 || { redact < "$WORK/export.log" | tail -40 >&2; die "export failed."; }
keychains_unchanged || die "the user keychain search list changed during the export."

shopt -s nullglob
ipas=("$WORK"/export/*.ipa)
shopt -u nullglob
[ "${#ipas[@]}" -eq 1 ] || die "expected exactly one exported IPA, found ${#ipas[@]}."
IPA="${ipas[0]}"

# --- Check the exported app --------------------------------------------------
step "Check signer, entitlements and contents"
mkdir "$WORK/ipa"
ditto -x -k "$IPA" "$WORK/ipa"
APP="$WORK/ipa/Payload/$SCHEME.app"
[ -d "$APP" ] || die "IPA does not contain Payload/$SCHEME.app."
codesign --verify --strict --deep "$APP" || die "codesign verification failed."
SIGNATURE="$(codesign -d --verbose=2 "$APP" 2>&1)"
AUTHORITY="$(sed -n 's/^Authority=//p' <<< "$SIGNATURE" | head -1)"
SIGNED_TEAM="$(sed -n 's/^TeamIdentifier=//p' <<< "$SIGNATURE")"
case "$AUTHORITY" in
  "Apple Distribution"*|"iPhone Distribution"*|"iOS Distribution"*|"Cloud Managed Apple Distribution"*) ;;
  *) die "IPA is signed by '$AUTHORITY', not a distribution certificate." ;;
esac
[ "$SIGNED_TEAM" = "$TEAM_ID" ] || die "IPA is signed for team '$SIGNED_TEAM', not $TEAM_ID."
# The export summary must name Apple's cloud-managed certificate, and the app's leaf
# certificate must be that one.
(cd "$WORK" && codesign -d --extract-certificates=leaf- "$APP" 2>/dev/null)
LEAF_SHA1="$(shasum -a 1 "$WORK/leaf-0" | awk '{print toupper($1)}')"
CERT_TYPE="$(/usr/libexec/PlistBuddy -c "Print :$(basename "$IPA"):0:certificate:type" "$WORK/export/DistributionSummary.plist" 2>/dev/null || true)"
CERT_SHA1="$(/usr/libexec/PlistBuddy -c "Print :$(basename "$IPA"):0:certificate:SHA1" "$WORK/export/DistributionSummary.plist" 2>/dev/null | tr -d ': ' | tr '[:lower:]' '[:upper:]' || true)"
[ "$CERT_TYPE" = "Cloud Managed Apple Distribution" ] || die "export summary names certificate type '$CERT_TYPE', not Cloud Managed Apple Distribution."
[ "$CERT_SHA1" = "$LEAF_SHA1" ] || die "the app's signing certificate ($LEAF_SHA1) is not the one in the export summary ($CERT_SHA1)."
security cms -D -i "$APP/embedded.mobileprovision" -o "$WORK/profile.plist" 2>/dev/null \
  || die "could not read the embedded provisioning profile."
plutil -extract ProvisionedDevices raw "$WORK/profile.plist" >/dev/null 2>&1 \
  && die "embedded profile lists devices: not an App Store profile."
[ "$(plutil -extract Entitlements.get-task-allow raw "$WORK/profile.plist" 2>/dev/null || echo false)" = false ] \
  || die "embedded profile allows debugging: not an App Store profile."
# An unsigned archive carries no entitlements, so check what the export signed in.
codesign -d --entitlements - --xml "$APP" > "$WORK/entitlements.plist" 2>/dev/null \
  || die "could not read the app's signed entitlements."
echo "entitlements: $(plutil -convert json -o - "$WORK/entitlements.plist")"
echo "profile entitlements: $(plutil -extract Entitlements json -o - "$WORK/profile.plist")"
ent() { /usr/libexec/PlistBuddy -c "Print :$1" "$WORK/entitlements.plist" 2>/dev/null || echo "<missing>"; }
[ "$(ent application-identifier)" = "$TEAM_ID.$BUNDLE_ID" ] || die "entitlement application-identifier is '$(ent application-identifier)'."
[ "$(ent com.apple.developer.team-identifier)" = "$TEAM_ID" ] || die "entitlement team-identifier is '$(ent com.apple.developer.team-identifier)'."
[ "$(ent get-task-allow)" = false ] || die "entitlement get-task-allow is '$(ent get-task-allow)', expected false."
[ "$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist")" = "$BUNDLE_ID" ] || die "exported bundle ID is not $BUNDLE_ID."
[ "$(plutil -extract CFBundleVersion raw "$APP/Info.plist")" = "$BUILD_NUMBER" ] || die "exported build number is not $BUILD_NUMBER."
plutil -lint -s "$APP/PrivacyInfo.xcprivacy" || die "PrivacyInfo.xcprivacy is missing or invalid in the app."
[ -f "$APP/Assets.car" ] && [ -f "$APP/AppIcon60x60@2x.png" ] || die "app icon is missing from the app."
echo "signed by: $AUTHORITY, $CERT_TYPE, SHA-1 $LEAF_SHA1 (team $SIGNED_TEAM), profile: $(plutil -extract Name raw "$WORK/profile.plist")"

altool() {
  API_PRIVATE_KEYS_DIR="$WORK/private_keys" xcrun altool "$@" -f "$IPA" -t ios \
    --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" 2>&1 | redact
}

if [ "${SKIP_UPLOAD:-}" = 1 ]; then
  step "SKIP_UPLOAD=1: validate with App Store Connect, do not upload"
  altool --validate-app || die "validation failed."
  step "Validated $BUNDLE_ID $VERSION ($BUILD_NUMBER); not uploaded."
  exit 0
fi

# --- Upload ------------------------------------------------------------------
step "Upload to App Store Connect"
altool --upload-app || die "upload failed."
step "Uploaded $BUNDLE_ID $VERSION ($BUILD_NUMBER). Processing takes 5 to 30 minutes; then it appears in TestFlight."
