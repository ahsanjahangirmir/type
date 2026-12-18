#!/bin/zsh
# build-perf-app.sh <name> [--source <dir>] [--ref <git-ref>] [--derived-data <dir>]
#
# Exports or copies a Type worktree / git ref into a fresh per-invocation staging
# directory under /tmp/type-perf-build (NEVER mutating the caller's checkout),
# injects PerfDriver.swift + its two hooks, rewrites the bundle ID to
# com.ajm.type.perf.<name>, strips CFBundleDocumentTypes, builds Release into
# /tmp/type-perf-dd/<name> under the shared lock, verifies Info.plist and the
# executable, and prints the built .app path on stdout.

set -euo pipefail

HERE="${0:A:h}"
REPO_ROOT="${HERE:h:h}"

NAME=""
SOURCE="$REPO_ROOT"
GIT_REF=""
DD=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name) NAME="${2:?missing value for --name}"; shift 2 ;;
    --source) SOURCE="${2:?missing value for --source}"; shift 2 ;;
    --ref) GIT_REF="${2:?missing value for --ref}"; shift 2 ;;
    --derived-data) DD="${2:?missing value for --derived-data}"; shift 2 ;;
    -h|--help)
      sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*)
      echo "unknown option: $1" >&2
      exit 2
      ;;
    *)
      if [[ -z "$NAME" ]]; then
        NAME="$1"
        shift
      else
        echo "unexpected argument: $1" >&2
        exit 2
      fi
      ;;
  esac
done

if [[ -z "$NAME" ]]; then
  echo "usage: build-perf-app.sh <name> [--source <dir>] [--ref <git-ref>] [--derived-data <dir>]" >&2
  exit 2
fi

NAME="$(python3 "$HERE/safety.py" name -- "$NAME")"
BID="$(python3 "$HERE/safety.py" bundle-id -- "com.ajm.type.perf.$NAME")"
DD="${DD:-/tmp/type-perf-dd/$NAME}"
DD="$(python3 "$HERE/safety.py" derived-data -- "$DD")"

BUILD_ROOT="/tmp/type-perf-build"
mkdir -p "$BUILD_ROOT" "${DD:h}"
# Everything below is written or removed by this script, so it must be ours and not a link elsewhere.
for owned in "$BUILD_ROOT" "$DD"; do
  if [[ -L "$owned" || ( -e "$owned" && ( ! -d "$owned" || ! -O "$owned" ) ) ]]; then
    echo "SAFETY REFUSAL: $owned is a symlink, not a directory, or not owned by you" >&2
    exit 2
  fi
done
STAGING="$(mktemp -d "$BUILD_ROOT/${NAME}.XXXXXX")"
STAGING="$(python3 "$HERE/safety.py" removable-scratch-dir "$STAGING" --label "build staging dir")"

CLEANED_STAGING=0
cleanup_staging() {
  if [[ "$CLEANED_STAGING" -eq 0 && -n "${STAGING:-}" && -d "$STAGING" && ! -L "$STAGING" ]]; then
    CLEANED_STAGING=1
    rm -rf "$STAGING"
  fi
}
trap cleanup_staging EXIT
trap "trap '' INT TERM HUP; cleanup_staging; exit 130" INT
trap "trap '' INT TERM HUP; cleanup_staging; exit 143" TERM HUP

if [[ -n "$GIT_REF" ]]; then
  echo "Exporting git ref $GIT_REF from $SOURCE into $STAGING..." >&2
  git -C "$SOURCE" archive "$GIT_REF" | tar -x -C "$STAGING"
else
  echo "Copying source tree $SOURCE into $STAGING (excluding .git and build dirs)..." >&2
  rsync -a \
    --exclude='.git' \
    --exclude='build/' \
    --exclude='build-release/' \
    --exclude='.build/' \
    --exclude='DerivedData/' \
    "$SOURCE/" "$STAGING/"
fi

# Double-check staging has no .git before invoking install-driver.py.
rm -rf "$STAGING/.git"

python3 "$HERE/install-driver.py" "$STAGING" "$NAME"

LOG="$DD.log"
echo "Building Release ($BID) into $DD..." >&2
if ! (
  cd "$STAGING" && \
  python3 "$HERE/lock.py" shared --timeout 7200 -- \
    xcodebuild \
      -project Type.xcodeproj \
      -scheme Type \
      -configuration Release \
      -derivedDataPath "$DD" \
      -destination 'platform=macOS,arch=arm64' \
      ARCHS=arm64 \
      build > "$LOG" 2>&1
); then
  echo "xcodebuild failed (see $LOG):" >&2
  grep -E 'error:' "$LOG" | sort -u | head -n 20 >&2 || true
  exit 1
fi

APP="$DD/Build/Products/Release/Type.app"
APP="$(python3 "$HERE/safety.py" app-path "$APP" --verify-executable)"

PLIST="$APP/Contents/Info.plist"
BUILT_BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
if [[ "$BUILT_BID" != "$BID" ]]; then
  echo "SAFETY REFUSAL: built CFBundleIdentifier is '$BUILT_BID', expected '$BID'" >&2
  exit 2
fi

echo "$APP"
