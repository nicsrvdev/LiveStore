#!/usr/bin/env bash
# Package the device archive as a self-signing IPA.
#
# xcodebuild archives with signing disabled, then this script ad-hoc signs
# the bundle inside-out with the project's entitlements embedded.  The
# ad-hoc signature carries no identity; it exists so the entitlements are
# readable from the Mach-O at install time.  SideStore/AltStore-style
# re-signing reads the app's entitlements from the code signature to decide
# which capabilities and App Groups to register on the portal -- an IPA
# with no signature at all reads as "no entitlements", the provisioning
# profile comes back without an App Group, and the shared container is
# unavailable at runtime (Phase 8 P8-001).  The user's signing flow applies
# the real certificate and provisioning profile at install time; no signing
# identity, certificate, or password is present in CI.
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

# Ad-hoc sign inside-out with entitlements embedded (see header).  The
# .entitlements files contain Xcode build variables; expand them the same
# way Xcode would for the placeholder team in xcconfigs/Global.xcconfig.
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP_BUNDLE="$STAGE_DIR/Payload/LiveStore.app"

expand_entitlements() {
  local source="$1" bundle_id="$2" dest="$3"
  sed \
    -e 's/$(APP_GROUP_LIVESTORE)/group.com.nicsrvdev.livestore/g' \
    -e 's/$(AppIdentifierPrefix)/AAAAA11111./g' \
    -e 's/$(DEVELOPMENT_TEAM)/AAAAA11111/g' \
    -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$bundle_id/g" \
    "$source" > "$dest"
  if grep -q '\$(' "$dest"; then
    echo "error: unexpanded build variable in entitlements from $source" >&2
    grep '\$(' "$dest" >&2
    exit 1
  fi
}

adhoc_sign() {
  local bundle="$1" entitlements_source="$2" bundle_id="$3"
  local expanded="$STAGE_DIR/$(basename "$bundle").entitlements"
  expand_entitlements "$entitlements_source" "$bundle_id" "$expanded"
  codesign --force --sign - --entitlements "$expanded" "$bundle"
  # Fail loudly if the App Group did not make it into the signature --
  # that is exactly the P8-001 failure mode this signing exists to prevent.
  if ! codesign -d --entitlements :- "$bundle" 2>/dev/null \
       | grep -a -q 'group.com.nicsrvdev.livestore'; then
    echo "error: App Group entitlement not embedded in $bundle" >&2
    exit 1
  fi
}

for nested in "$APP_BUNDLE"/Frameworks/*.dylib "$APP_BUNDLE"/Frameworks/*.framework; do
  [[ -e "$nested" ]] || continue
  codesign --force --sign - "$nested"
done

for appex in "$APP_BUNDLE"/PlugIns/*.appex; do
  [[ -d "$appex" ]] || continue
  case "$(basename "$appex")" in
    LiveProcess.appex)
      adhoc_sign "$appex" "$REPO_ROOT/LiveProcess/LiveProcess.entitlements" \
        "com.livestore.app.LiveProcess" ;;
    LiveStoreWidget.appex)
      adhoc_sign "$appex" "$REPO_ROOT/Widget/LiveStoreWidget.entitlements" \
        "com.livestore.app.LiveStoreWidget" ;;
    *)
      echo "error: no entitlements mapping for extension $appex" >&2
      exit 1 ;;
  esac
done

adhoc_sign "$APP_BUNDLE" "$REPO_ROOT/Resources/LiveStore.entitlements" \
  "com.livestore.app"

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
    echo "| Signing | ad-hoc with entitlements; re-sign at install time |"
  } >> "$GITHUB_STEP_SUMMARY"
fi
