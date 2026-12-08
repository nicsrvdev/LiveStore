#!/usr/bin/env bash
# Select and verify the exact toolchain used by CI.
#
# The project is currently validated with Xcode 16.4 / iOS 18.5 SDK and an
# iOS 17.5 deployment target.  Do not silently fall back to whatever Xcode a
# runner image happens to make the default: a different SDK changes the
# symbol surface (for example the iOS 26 glass symbols are compiler-guarded)
# and turns a toolchain drift into a misleading source failure.
set -euo pipefail

EXPECTED_XCODE_VERSION="${XCODE_VERSION:-16.4}"
EXPECTED_IOS_SDK_VERSION="${IOS_SDK_VERSION:-18.5}"
EXPECTED_DEPLOYMENT_TARGET="${DEPLOYMENT_TARGET:-17.5}"
DIAGNOSTICS_DIR="${CI_DIAGNOSTICS_DIR:-build/diagnostics}"
mkdir -p "$DIAGNOSTICS_DIR"
REPORT="$DIAGNOSTICS_DIR/toolchain.txt"

fail() {
  echo "error: $*" >&2
  {
    echo
    echo "## Toolchain verification failed"
    echo
    echo "$*"
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}" 2>/dev/null || true
  exit 1
}

XCODE_APP="/Applications/Xcode_${EXPECTED_XCODE_VERSION}.app"
if [[ ! -d "$XCODE_APP" ]]; then
  echo "Installed Xcode applications:" >&2
  ls -d /Applications/Xcode*.app 2>/dev/null >&2 || true
  fail "required Xcode ${EXPECTED_XCODE_VERSION} is not installed at ${XCODE_APP}; update the pinned toolchain deliberately instead of using the runner default"
fi

# GitHub-hosted macOS runners provide passwordless sudo.  Exporting
# DEVELOPER_DIR also makes every later step use the same Xcode even if a
# future image changes the system-wide default.
sudo xcode-select -s "$XCODE_APP/Contents/Developer"
export DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "DEVELOPER_DIR=$DEVELOPER_DIR" >> "$GITHUB_ENV"
fi

XCODE_VERSION_OUTPUT="$(xcodebuild -version)"
XCODE_VERSION_ACTUAL="$(printf '%s\n' "$XCODE_VERSION_OUTPUT" | sed -n '1s/^Xcode //p')"
XCODE_BUILD="$(printf '%s\n' "$XCODE_VERSION_OUTPUT" | sed -n '2s/^Build version //p')"
SWIFT_VERSION_OUTPUT="$(swift --version 2>&1 | head -n 1)"
IOS_SDK_ACTUAL="$(xcrun --sdk iphoneos --show-sdk-version)"
IOS_SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
SIMULATOR_SDK_ACTUAL="$(xcrun --sdk iphonesimulator --show-sdk-version)"
MACOS_VERSION="$(sw_vers -productVersion)"
MACOS_BUILD="$(sw_vers -buildVersion)"
RUNNER_ARCH="$(uname -m)"
RUNNER_IMAGE_OS="${ImageOS:-unknown}"
RUNNER_IMAGE_VERSION="${ImageVersion:-unknown}"

[[ "$XCODE_VERSION_ACTUAL" == "$EXPECTED_XCODE_VERSION" ]] || \
  fail "Xcode version mismatch: expected ${EXPECTED_XCODE_VERSION}, got ${XCODE_VERSION_ACTUAL:-unknown}"
[[ "$IOS_SDK_ACTUAL" == "$EXPECTED_IOS_SDK_VERSION" ]] || \
  fail "iOS SDK mismatch: expected ${EXPECTED_IOS_SDK_VERSION}, got ${IOS_SDK_ACTUAL:-unknown}"
[[ "$SIMULATOR_SDK_ACTUAL" == "$EXPECTED_IOS_SDK_VERSION" ]] || \
  fail "iOS Simulator SDK mismatch: expected ${EXPECTED_IOS_SDK_VERSION}, got ${SIMULATOR_SDK_ACTUAL:-unknown}"

# Every target in the project must agree on the deployment target.  Checking
# the project file here is cheap and catches a target drifting to a newer OS
# before an expensive macOS build starts.
DEPLOYMENT_TARGETS="$(
  grep -Eo 'IPHONEOS_DEPLOYMENT_TARGET = [0-9]+(\.[0-9]+)*' \
    LiveStore.xcodeproj/project.pbxproj \
    | awk '{print $3}' | sort -u | paste -sd, -
)"
[[ "$DEPLOYMENT_TARGETS" == "$EXPECTED_DEPLOYMENT_TARGET" ]] || \
  fail "deployment target mismatch: expected only ${EXPECTED_DEPLOYMENT_TARGET}, found ${DEPLOYMENT_TARGETS:-none}"

{
  echo "commit=${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
  echo "runner_label=${RUNNER_LABEL:-macos-15}"
  echo "runner_image_os=$RUNNER_IMAGE_OS"
  echo "runner_image_version=$RUNNER_IMAGE_VERSION"
  echo "macos_version=$MACOS_VERSION"
  echo "macos_build=$MACOS_BUILD"
  echo "runner_arch=$RUNNER_ARCH"
  echo "developer_dir=$DEVELOPER_DIR"
  echo "xcode_version=$XCODE_VERSION_ACTUAL"
  echo "xcode_build=$XCODE_BUILD"
  echo "swift_version=$SWIFT_VERSION_OUTPUT"
  echo "ios_sdk_version=$IOS_SDK_ACTUAL"
  echo "ios_sdk_path=$IOS_SDK_PATH"
  echo "ios_simulator_sdk_version=$SIMULATOR_SDK_ACTUAL"
  echo "deployment_target=$DEPLOYMENT_TARGETS"
} | tee "$REPORT"

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "## Toolchain"
    echo
    echo "| Item | Value |"
    echo "| --- | --- |"
    echo "| Commit | \`${GITHUB_SHA:-unknown}\` |"
    echo "| Runner | \`macos-15\` (${RUNNER_ARCH}), image ${RUNNER_IMAGE_OS} ${RUNNER_IMAGE_VERSION} |"
    echo "| macOS | ${MACOS_VERSION} (${MACOS_BUILD}) |"
    echo "| Xcode | ${XCODE_VERSION_ACTUAL} (${XCODE_BUILD}) |"
    echo "| Swift | ${SWIFT_VERSION_OUTPUT} |"
    echo "| iOS SDK | ${IOS_SDK_ACTUAL} |"
    echo "| iOS Simulator SDK | ${SIMULATOR_SDK_ACTUAL} |"
    echo "| Deployment target | iOS ${DEPLOYMENT_TARGETS} |"
  } >> "$GITHUB_STEP_SUMMARY"
fi
