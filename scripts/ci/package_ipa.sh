#!/usr/bin/env bash
# Package the unsigned device archive as a self-signing IPA.
#
# This follows the project's existing distribution model: xcodebuild archive
# with signing disabled, then Payload/LiveStore.app zipped as the IPA.  The
# user's signing flow (SideStore/AltStore-style re-signing) applies the real
# certificate and provisioning profile at install time; no signing identity,
# certificate, or password is present in CI.
set -euo pipefail

ARCHIVE_PATH="${1:-build/LiveStore.xcarchive}"
IPA_PATH="${2:-build/LiveStore.ipa}"
MARKETING_VERSION="${MARKETING_VERSION:-1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}}"
DIAGNOSTICS_DIR="${CI_DIAGNOSTICS_DIR:-build/diagnostics}"

APP_SOURCE="$ARCHIVE_PATH/Products/Applications/LiveStore.app"
if [[ ! -d "$APP_SOURCE" ]]; then
  echo "error: archived app not found at $APP_SOURCE" >&2
  find "$ARCHIVE_PATH" -maxdepth 4 -print >&2 2>/dev/null || true
  exit 1
fi

# An IPA contains exactly one top-level app.  Fail loudly if the archive
# layout ever changes instead of silently shipping extra apps.
APP_COUNT="$(find "$ARCHIVE_PATH/Products/Applications" -maxdepth 1 -name '*.app' | wc -l | tr -d ' ')"
if [[ "$APP_COUNT" != "1" ]]; then
  echo "error: expected exactly one archived .app, found $APP_COUNT" >&2
  find "$ARCHIVE_PATH/Products/Applications" -maxdepth 1 -name '*.app' >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/livestore-ipa.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir -p "$STAGE_DIR/Payload" "$(dirname "$IPA_PATH")" "$DIAGNOSTICS_DIR"
ditto "$APP_SOURCE" "$STAGE_DIR/Payload/LiveStore.app"

# Version scheme carried over from the combined app: marketing version stays
# 1.0 and the build number is the workflow run number, so every published
# IPA is distinguishable and traceable to one Actions run.
stamp_version() {
  local plist="$1"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MARKETING_VERSION" "$plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $MARKETING_VERSION" "$plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $BUILD_NUMBER" "$plist"
}

stamp_version "$STAGE_DIR/Payload/LiveStore.app/Info.plist"
# Embedded extensions must carry the same version/build as the app, or
# verify_ipa.py (and iOS) sees a mismatched bundle. Stamp every appex,
# not just the widget, so a future extension cannot reintroduce this.
for appex in "$STAGE_DIR/Payload/LiveStore.app/PlugIns"/*.appex; do
  [[ -d "$appex" ]] || continue
  stamp_version "$appex/Info.plist"
done

rm -f "$IPA_PATH"
# ditto preserves symlinks and bundle structure; --keepParent keeps the
# Payload directory as the single top-level entry an IPA requires.
ditto -c -k --keepParent "$STAGE_DIR/Payload" "$IPA_PATH"

IPA_SHA256="$(shasum -a 256 "$IPA_PATH" | awk '{print $1}')"
IPA_SIZE="$(stat -f %z "$IPA_PATH")"
printf '%s  %s\n' "$IPA_SHA256" "$(basename "$IPA_PATH")" > "$IPA_PATH.sha256"
{
  echo "ipa_path=$IPA_PATH"
  echo "ipa_size_bytes=$IPA_SIZE"
  echo "ipa_sha256=$IPA_SHA256"
  echo "marketing_version=$MARKETING_VERSION"
  echo "build_number=$BUILD_NUMBER"
  echo "commit=${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
} | tee "$DIAGNOSTICS_DIR/ipa.txt"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo
    echo "## IPA"
    echo
    echo "| Item | Value |"
    echo "| --- | --- |"
    echo "| File | \`$(basename "$IPA_PATH")\` |"
    echo "| Version | ${MARKETING_VERSION} (${BUILD_NUMBER}) |"
    echo "| Size | ${IPA_SIZE} bytes |"
    echo "| SHA-256 | \`${IPA_SHA256}\` |"
    echo "| Signing | unsigned; re-sign at install time |"
  } >> "$GITHUB_STEP_SUMMARY"
fi
